import AppKit
import CryptoKit
import Foundation

// 导入 Word（.docx、.doc）、RTF、OpenDocument 文本（.odt）、网页（.html、.htm、.xhtml）和印象笔记 / Evernote 导出的 .enex。
//
// 做法：先在临时文件夹里转成 Markdown（图片、附件另存成文件，放在旁边的 _media 里），再交给 Markdown 的导入
// （附件检查、建页面、出错回滚都和导入 Markdown 一样）。
//
// 不联网：网页自己解析（不交给 WebKit；网上的图片写成图片链接，和别处一样不自动加载），XML 不加载外部 DTD 和实体
// （.enex 开头写着 evernote.com 的 DTD，不去下载）；Word / RTF 明确按格式读，不会被当成网页打开。
// 网页里指向本机的图片只认和网页同一个文件夹里面的（不跟符号链接、不能有 ..），复制一份再导入。

enum NoteRichImport {
    static let documentTypes: [String: NSAttributedString.DocumentType] = [
        "docx": .officeOpenXML, "doc": .docFormat, "rtf": .rtf, "odt": .openDocument,
    ]
    static let htmlExtensions: Set<String> = ["html", "htm", "xhtml"]

    static func handles(_ ext: String) -> Bool { documentTypes[ext] != nil || htmlExtensions.contains(ext) || ext == "enex" }

    /// 转成 Markdown 再导入。input 是真实路径（选中的链接已经跟过去了）
    static func importItem(_ input: String, ext: String, importer: NoteImporter, parent: String?) throws -> NoteImportReport {
        var st = stat()
        guard lstat(input, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            throw NoteError.invalid(L("读不了这个文件：\(Paths.name(input))"))
        }
        // 网页是纯文本，和 Markdown 一样的上限；Word、.enex 里面带着图片，按附件的上限
        let limit = htmlExtensions.contains(ext) ? importer.maxTextBytes : importer.maxAssetBytes
        guard Int64(st.st_size) <= Int64(limit) else { throw NoteError.invalid(L("文件太大，没有导入：\(Paths.name(input))")) }

        let tmp = Paths.join(NSTemporaryDirectory(), "dafeiyu-import-" + UUID().uuidString)
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        // 临时文件的名字就是原来的名字（导入后的标题、外面包的那一页的名字用它）
        let base = Self.fileBase(input)
        let run = NoteImportRun(importer, parent: parent)

        if ext == "enex" {
            let dir = Paths.join(tmp, base)
            let media = NoteMediaFolder(dir: Paths.join(dir, "_media"), relative: "_media", maxBytes: importer.maxAssetBytes)
            let notes = try NoteENEX.parse(Data(contentsOf: URL(fileURLWithPath: input)))
            guard !notes.isEmpty else { throw NoteError.invalid(L("这个 .enex 文件里没有笔记：\(Paths.name(input))")) }
            for (i, note) in notes.enumerated() {
                // 文件名只管排序（和导出时的顺序一样），标题写在第一行的 “# 标题”
                try write(note.markdown(media: media), to: Paths.join(dir, String(format: "%05d.md", i + 1)))
            }
            var report = try run.importFolder(dir)
            report.skipped += media.skipped
            return report
        }

        let media = NoteMediaFolder(dir: Paths.join(tmp, "_media"), relative: "_media", maxBytes: importer.maxAssetBytes)
        let markdown: String
        if htmlExtensions.contains(ext) {
            let data = try Data(contentsOf: URL(fileURLWithPath: input))
            guard let text = NoteCSV.text(from: data) else { throw NoteError.invalid(L("读不了，或者不是文本文件：\(Paths.name(input))")) }
            markdown = NoteHTMLMarkdown.convert(html: text, localImages: Paths.parent(input), media: media)
        } else if let type = documentTypes[ext] {
            let text: NSAttributedString
            do {
                text = try NSAttributedString(url: URL(fileURLWithPath: input), options: [.documentType: type], documentAttributes: nil)
            } catch {
                throw NoteError.invalid(L("读不了这个文件：\(Paths.name(input))"))
            }
            markdown = NoteRichTextMarkdown.convert(text, media: media)
        } else {
            throw NoteError.invalid(L("不支持这种文件：\(Paths.name(input))"))
        }
        let file = Paths.join(tmp, base + ".md")
        try write(markdown, to: file)
        var report = try run.importMarkdownFile(file)
        report.skipped += media.skipped
        return report
    }

    static func write(_ text: String, to path: String) throws {
        try FileManager.default.createDirectory(atPath: Paths.parent(path), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    /// 文件名去掉扩展名；开头的点、路径分隔符换掉（临时文件夹里当文件名用）
    static func fileBase(_ path: String) -> String {
        var base = (Paths.name(path) as NSString).deletingPathExtension.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        while base.hasPrefix(".") { base.removeFirst() }
        return base.trimmingCharacters(in: .whitespaces).isEmpty ? "Imported" : base  // l10n:keep 临时文件名
    }
}

// MARK: - 图片、附件先放的地方

/// 转换时遇到的图片、附件：存进临时的 _media 文件夹，Markdown 里写相对路径
final class NoteMediaFolder {
    let dir: String
    let relative: String
    let maxBytes: Int
    private(set) var skipped: [NoteImportReport.Skipped] = []
    private var used = Set<String>()
    private var counter = 0

    init(dir: String, relative: String, maxBytes: Int) {
        self.dir = dir
        self.relative = relative
        self.maxBytes = maxBytes
    }

    /// 存一份，返回 Markdown 链接里写的路径（URL 编码过）；太大的跳过（记下来）
    func add(_ data: Data, name: String) -> String? {
        guard data.count <= maxBytes else {
            skipped.append(.init(path: name, reason: L("文件太大，没有导入")))
            return nil
        }
        guard !data.isEmpty else { return nil }
        let file = unique(Self.safeName(name))
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: URL(fileURLWithPath: Paths.join(dir, file)), options: .atomic)
        } catch {
            skipped.append(.init(path: name, reason: L("存不下来：\(error.localizedDescription)")))
            return nil
        }
        return relative + "/" + (file.addingPercentEncoding(withAllowedCharacters: Self.linkCharacters) ?? file)
    }

    /// 网页里写的本机图片：只认相对路径、base 文件夹里面的普通文件（不跟符号链接、不能有 ..），复制一份
    func copy(_ src: String, inside base: String) -> String? {
        var raw = src
        if let q = raw.firstIndex(where: { $0 == "?" || $0 == "#" }) { raw = String(raw[..<q]) }
        raw = raw.removingPercentEncoding ?? raw
        guard !raw.isEmpty else { return nil }
        let parts = raw.split(separator: "/").map(String.init).filter { $0 != "." }
        // 绝对路径、file://、带 .. 的：都算在外面
        guard !raw.hasPrefix("/"), !raw.lowercased().hasPrefix("file:"), !parts.contains(".."), !parts.isEmpty else {
            skipped.append(.init(path: src, reason: L("在网页的文件夹外面，没有导入")))
            return nil
        }
        let root = Paths.realpath(base) ?? base
        let path = Paths.join(root, parts.joined(separator: "/"))
        // 一路上的每一层都不能是符号链接
        var check = root
        for part in parts {
            check = Paths.join(check, part)
            var st = stat()
            guard lstat(check, &st) == 0 else {
                skipped.append(.init(path: src, reason: L("找不到这个文件")))
                return nil
            }
            if st.st_mode & S_IFMT == S_IFLNK {
                skipped.append(.init(path: src, reason: L("是符号链接，没有跟过去")))
                return nil
            }
        }
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        guard Int64(st.st_size) <= Int64(maxBytes) else {
            skipped.append(.init(path: src, reason: L("文件太大，没有导入")))
            return nil
        }
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return add(data, name: Paths.name(path))
    }

    private func unique(_ name: String) -> String {
        var candidate = name
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        while used.contains(candidate.lowercased()) {
            candidate = ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)"
            n += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }

    /// 文件名里只留字母、数字和 . _ -（中文也算字母），别的换成 -
    static func safeName(_ name: String) -> String {
        var out = String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || "._-".unicodeScalars.contains($0) ? Character($0) : "-" })
        while out.hasPrefix(".") || out.hasPrefix("-") { out.removeFirst() }
        if out.count > 80 {
            let ext = (out as NSString).pathExtension
            out = String((out as NSString).deletingPathExtension.prefix(70)) + (ext.isEmpty ? "" : "." + ext.prefix(8))
        }
        return out.isEmpty ? "file" : out  // l10n:keep 文件名
    }

    static let linkCharacters: CharacterSet = {
        var s = CharacterSet.alphanumerics
        s.insert(charactersIn: "-._")
        return s
    }()

    /// MIME 类型对应的扩展名（印象笔记的附件、网页里的 data: 图片）
    static func fileExtension(mime: String) -> String? {
        let m = mime.lowercased().split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let known = ["image/png": "png", "image/jpeg": "jpg", "image/jpg": "jpg", "image/gif": "gif", "image/webp": "webp",
                     "image/heic": "heic", "image/heif": "heif", "image/svg+xml": "svg", "image/bmp": "bmp", "image/tiff": "tiff",
                     "application/pdf": "pdf", "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/wav": "wav", "video/mp4": "mp4",
                     "text/plain": "txt", "application/zip": "zip"]
        return known[m]
    }
}

// MARK: - 网页 → Markdown

/// 网页（还有印象笔记的 ENML）转成 Markdown：标题、段落、列表、待办、引用、代码、分隔线、表格、图片；
/// 脚本、样式、表单这些直接丢掉。只认 Markdown 能表达的，排版样式不管
final class NoteHTMLMarkdown {
    /// 本机图片相对于哪个文件夹（nil：只要网上的和 data: 的）
    let localImages: String?
    let media: NoteMediaFolder
    /// 印象笔记的附件（整理成了 <img src="en-media:hash">）：hash、alt → 一行 Markdown（图片或附件链接）
    var enMedia: ((_ hash: String, _ alt: String) -> String?)?

    private var lines: [String] = []
    /// 正在拼的一段（行内的 Markdown；<br> 是 \n）
    private var paragraph = ""
    /// 这一段前面有勾选框（网页里的 checkbox，印象笔记的 <en-todo> 也整理成了它）：nil 不是待办
    private var paragraphCheck: Bool?
    /// 段落里遇到的图片：这一段写完以后单独成块
    private var pendingImages: [String] = []
    private var indent = 0

    init(localImages: String?, media: NoteMediaFolder) {
        self.localImages = localImages
        self.media = media
    }

    static let ignored: Set<String> = ["head", "script", "style", "noscript", "template", "iframe", "object", "embed", "svg",
                                       "canvas", "form", "button", "select", "textarea", "title", "meta", "link", "map",
                                       "audio", "video", "en-crypt"]
    static let blockish: Set<String> = ["p", "div", "section", "article", "main", "header", "footer", "nav", "aside", "figure",
                                        "figcaption", "address", "center", "body", "html", "en-note", "dl", "dt", "dd",
                                        "fieldset", "details", "summary", "hgroup"]
    /// 列表项里遇到这些，后面的都算这一项下面的内容（缩进一层）
    static let itemBreaks: Set<String> = ["ul", "ol", "pre", "blockquote", "table", "hr", "h1", "h2", "h3", "h4", "h5", "h6"]

    /// 一整个网页：有 <title> 而正文不是以一级标题开头的，<title> 写成第一行的 “# 标题”（导入时当页面标题）
    static func convert(html: String, localImages: String?, media: NoteMediaFolder) -> String {
        guard let doc = try? XMLDocument(xmlString: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]),
              let root = doc.rootElement() else {
            // 解析不了：当纯文本
            return html.components(separatedBy: .newlines).map(NoteMarkdown.escapeLine).joined(separator: "\n")
        }
        let converter = NoteHTMLMarkdown(localImages: localImages, media: media)
        let body = firstElement(named: "body", in: root) ?? root
        var markdown = converter.markdown(of: body)
        let title = firstElement(named: "title", in: root)?.stringValue.map(collapse)?.trimmingCharacters(in: .whitespaces) ?? ""
        if !title.isEmpty, !markdown.hasPrefix("# ") { markdown = "# " + title + "\n\n" + markdown }
        return markdown
    }

    /// 一个元素里面的内容转成 Markdown
    func markdown(of element: XMLNode) -> String {
        lines = []
        walk(element)
        flush()
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }

    static func firstElement(named name: String, in node: XMLNode) -> XMLElement? {
        for child in node.children ?? [] {
            guard let el = child as? XMLElement else { continue }
            if el.name?.lowercased() == name { return el }
            if let found = firstElement(named: name, in: el) { return found }
        }
        return nil
    }

    // MARK: 块

    private func walk(_ node: XMLNode) {
        for child in node.children ?? [] { visit(child) }
    }

    private func visit(_ node: XMLNode) {
        if node.kind == .text {
            paragraph += Self.collapse(node.stringValue ?? "")
            return
        }
        guard let el = node as? XMLElement, let name = el.name?.lowercased() else { return }
        if Self.ignored.contains(name) { return }
        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            flush()
            let level = min(Int(name.dropFirst()) ?? 1, 3)
            let text = Self.oneLine(inline(el))
            if !text.isEmpty { emit(String(repeating: "#", count: level) + " " + text) }
            flushImages()
        case "ul", "ol":
            flush()
            list(el, ordered: name == "ol")
            lines.append("")
        case "li":
            // 不在列表里的 <li>：当项目符号
            flush()
            item(el, marker: "- ")
            lines.append("")
        case "blockquote":
            flush()
            quote(el)
        case "pre":
            flush()
            code(el)
        case "hr":
            flush()
            emit("---")
        case "table":
            flush()
            table(el)
        case "img":
            image(el)
        case "input":
            // 网页解析器有时把后面的内容放进它里面：接着往下走
            paragraph += inlineNode(el)
        case "br":
            paragraph += "\n"
        default:
            if Self.blockish.contains(name) {
                // 印象笔记的代码块：<div style="-en-codeblock:true">
                if name == "div", let style = el.attribute(forName: "style")?.stringValue, style.replacingOccurrences(of: " ", with: "")
                    .contains("-en-codeblock:true") {
                    flush()
                    fence(Self.codeText(el), language: "")
                    return
                }
                flush()
                walk(el)
                flush()
            } else {
                paragraph += inlineNode(el)
            }
        }
    }

    /// 写出正在拼的一段（待办就是 “- [ ] ”）；段落里的图片跟在后面
    private func flush() {
        let parts = paragraph.components(separatedBy: "\n").map { $0.trimmingCharacters(in: Self.spaces) }.filter { !$0.isEmpty }
        let check = paragraphCheck
        paragraph = ""
        paragraphCheck = nil
        if !parts.isEmpty {
            if let check {
                emit(pad() + (check ? "- [x] " : "- [ ] ") + parts.joined(separator: " "))
            } else {
                emit(parts.map { pad() + NoteMarkdown.escapeLine($0) }.joined(separator: "\n"))
            }
        }
        flushImages()
    }

    private func flushImages() {
        for line in pendingImages { emit(pad() + line) }
        pendingImages = []
    }

    private func emit(_ block: String) {
        lines.append(block)
        lines.append("")
    }

    private func pad() -> String { String(repeating: "  ", count: indent) }

    // MARK: 列表

    private func list(_ el: XMLElement, ordered: Bool) {
        var n = Int(el.attribute(forName: "start")?.stringValue ?? "") ?? 1
        for child in el.children ?? [] {
            guard let c = child as? XMLElement, let name = c.name?.lowercased() else {
                if child.kind == .text, !(child.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    lines.append(pad() + "- " + Self.oneLine(Self.collapse(child.stringValue ?? "")))
                }
                continue
            }
            switch name {
            case "li":
                item(c, marker: ordered ? "\(n). " : "- ")
                n += 1
            case "ul", "ol":
                // 列表里直接套列表（不在 <li> 里）：当下一层
                indent += 1
                list(c, ordered: name == "ol")
                indent -= 1
            default:
                if !Self.ignored.contains(name) { item(c, marker: "- ") }
            }
        }
    }

    /// 列表的一项：前面的文字是这一项（里面的勾选框也认），里面的列表是下一层，图片、别的块跟在后面（也缩进一层）
    private func item(_ li: XMLElement, marker: String) {
        let outerCheck = paragraphCheck
        paragraphCheck = nil
        var text = ""
        var rest: [XMLNode] = []
        for child in li.children ?? [] {
            if !rest.isEmpty {
                rest.append(child)
                continue
            }
            if let c = child as? XMLElement, let name = c.name?.lowercased(), Self.itemBreaks.contains(name) {
                rest.append(c)
                continue
            }
            if let c = child as? XMLElement, let name = c.name?.lowercased(), name == "p" || name == "div" {
                text += " " + inline(c)
            } else {
                text += inlineNode(child)
            }
        }
        let check = paragraphCheck
        paragraphCheck = outerCheck
        let line = Self.oneLine(text)
        let mark = check.map { $0 ? "- [x] " : "- [ ] " } ?? marker
        lines.append(pad() + mark + line)
        // 这一项里图片先写出来（缩进一层）
        let images = pendingImages
        pendingImages = []
        indent += 1
        for image in images { lines.append(pad() + image) }
        for node in rest {
            if let c = node as? XMLElement, let name = c.name?.lowercased(), name == "ul" || name == "ol" {
                list(c, ordered: name == "ol")
            } else {
                // 别的块：单独转一遍，每一行缩进
                let sub = NoteHTMLMarkdown(localImages: localImages, media: media)
                sub.enMedia = enMedia
                let wrapper = XMLElement(name: "div")
                wrapper.addChild(node.copy() as! XMLNode)
                for l in sub.markdown(of: wrapper).components(separatedBy: "\n") where !l.isEmpty { lines.append(pad() + l) }
            }
        }
        indent -= 1
    }

    // MARK: 引用、代码、表格、图片

    private func quote(_ el: XMLElement) {
        let sub = NoteHTMLMarkdown(localImages: localImages, media: media)
        sub.enMedia = enMedia
        let inner = sub.markdown(of: el).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // 引用里只留文字（标题、列表的记号去掉），图片放到引用后面
        var text: [String] = []
        for l in inner {
            if l.hasPrefix("![") { pendingImages.append(l); continue }
            var t = l
            for prefix in ["### ", "## ", "# ", "- [ ] ", "- [x] ", "- ", "> ", "\\"] where t.hasPrefix(prefix) { t = String(t.dropFirst(prefix.count)) }
            text.append(t)
        }
        if !text.isEmpty { emit(text.map { pad() + "> " + $0 }.joined(separator: "\n")) }
        flushImages()
    }

    private func code(_ el: XMLElement) {
        var language = ""
        let codeEl = el.elements(forName: "code").first ?? el
        for cls in (codeEl.attribute(forName: "class")?.stringValue ?? "").split(separator: " ") {
            for prefix in ["language-", "lang-"] where cls.hasPrefix(prefix) { language = String(cls.dropFirst(prefix.count)) }
        }
        fence(Self.codeText(el), language: language)
    }

    private func fence(_ text: String, language: String) {
        var t = text
        while t.hasSuffix("\n") { t.removeLast() }
        while t.hasPrefix("\n") { t.removeFirst() }
        guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var ticks = "```"
        while t.contains(ticks) { ticks += "`" }
        let safeLanguage = language.filter { $0.isLetter || $0.isNumber || "+-#._".contains($0) }
        emit(([ticks + safeLanguage] + t.components(separatedBy: "\n") + [ticks]).map { pad() + $0 }.joined(separator: "\n"))
    }

    /// 代码块里的文字：原样（<br> 和 <div> 换行）
    static func codeText(_ node: XMLNode) -> String {
        var out = ""
        for child in node.children ?? [] {
            if child.kind == .text {
                out += child.stringValue ?? ""
            } else if let el = child as? XMLElement, let name = el.name?.lowercased() {
                if name == "br" {
                    out += "\n"
                } else if name == "div" || name == "p" {
                    if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }
                    out += codeText(el)
                    if !out.hasSuffix("\n") { out += "\n" }
                } else if !ignored.contains(name) {
                    out += codeText(el)
                }
            }
        }
        return out.replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    /// 表格：格子里只有文字的写成 Markdown 表格；排版用的表格（格子里有段落、列表、图片）按顺序当正文
    private func table(_ el: XMLElement) {
        let rows = Self.rows(of: el)
        let layout = rows.isEmpty || rows.allSatisfy { $0.count <= 1 } || rows.contains { row in
            row.contains { cell in Self.hasBlocks(cell) }
        }
        if layout {
            for row in rows {
                for cell in row {
                    flush()
                    walk(cell)
                    flush()
                }
            }
            if rows.isEmpty { walk(el) }
            return
        }
        let texts = rows.map { row in row.map { cell in Self.oneLine(inline(cell)).replacingOccurrences(of: "|", with: "\\|") } }
        let width = texts.map(\.count).max() ?? 0
        let padded = texts.map { $0 + Array(repeating: "", count: width - $0.count) }
        guard let header = padded.first else { return }
        var out = ["| " + header.joined(separator: " | ") + " |", "|" + Array(repeating: " --- |", count: width).joined()]
        for row in padded.dropFirst() { out.append("| " + row.joined(separator: " | ") + " |") }
        emit(out.map { pad() + $0 }.joined(separator: "\n"))
        flushImages()
    }

    /// 表格的行（不进到里面套的表格里）
    static func rows(of table: XMLElement) -> [[XMLElement]] {
        var out: [[XMLElement]] = []
        func scan(_ node: XMLElement) {
            for child in node.children ?? [] {
                guard let c = child as? XMLElement, let name = c.name?.lowercased() else { continue }
                if name == "tr" {
                    out.append((c.children ?? []).compactMap { $0 as? XMLElement }.filter { ["td", "th"].contains($0.name?.lowercased() ?? "") })
                } else if ["thead", "tbody", "tfoot"].contains(name) {
                    scan(c)
                }
            }
        }
        scan(table)
        return out.filter { !$0.isEmpty }
    }

    static func hasBlocks(_ node: XMLElement) -> Bool {
        for child in node.children ?? [] {
            guard let c = child as? XMLElement, let name = c.name?.lowercased() else { continue }
            if ["p", "div", "ul", "ol", "table", "img", "pre", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6"].contains(name) { return true }
            if hasBlocks(c) { return true }
        }
        return false
    }

    private func image(_ el: XMLElement) {
        let src = el.attribute(forName: "src")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let alt = Self.oneLine(Self.collapse(el.attribute(forName: "alt")?.stringValue ?? "")).replacingOccurrences(of: "]", with: "")
        guard !src.isEmpty else { return }
        let lower = src.lowercased()
        if lower.hasPrefix("en-media:") {
            if let line = enMedia?(String(src.dropFirst("en-media:".count)), alt) { pendingImages.append(line) }
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            // 网上的图片：只写链接，不下载
            pendingImages.append("![\(alt)](\(Self.linkTarget(src)))")
        } else if lower.hasPrefix("data:") {
            if let (data, ext) = Self.decodeDataURL(src), let path = media.add(data, name: "image.\(ext)") {
                pendingImages.append("![\(alt)](\(path))")
            }
        } else if let base = localImages, !lower.hasPrefix("javascript:"), !src.contains("://") || lower.hasPrefix("file:") {
            if let path = media.copy(src, inside: base) { pendingImages.append("![\(alt)](\(path))") }
        }
    }

    /// data:image/png;base64,…
    static func decodeDataURL(_ s: String) -> (Data, String)? {
        guard let comma = s.firstIndex(of: ",") else { return nil }
        let head = s[s.index(s.startIndex, offsetBy: 5)..<comma].lowercased()
        guard head.contains(";base64") else { return nil }
        let mime = String(head.split(separator: ";").first ?? "")
        guard mime.hasPrefix("image/"), let data = Data(base64Encoded: String(s[s.index(after: comma)...]), options: .ignoreUnknownCharacters)
        else { return nil }
        return (data, NoteMediaFolder.fileExtension(mime: mime) ?? "png")
    }

    // MARK: 行内

    /// 一个元素里面的内容转成行内 Markdown（图片记到 pendingImages，勾选框记到 paragraphCheck）
    private func inline(_ node: XMLNode) -> String {
        (node.children ?? []).map(inlineNode).joined()
    }

    private func inlineNode(_ child: XMLNode) -> String {
        if child.kind == .text { return Self.collapse(child.stringValue ?? "") }
        guard let el = child as? XMLElement, let name = el.name?.lowercased(), !Self.ignored.contains(name) else { return "" }
        switch name {
        case "strong", "b":
            return Self.wrap(inline(el), "**")
        case "em", "i", "cite", "dfn":
            return Self.wrap(inline(el), "*")
        case "s", "strike", "del":
            return Self.wrap(inline(el), "~~")
        case "code", "kbd", "samp", "tt":
            let text = Self.oneLine(el.stringValue ?? "")
            guard !text.isEmpty else { return "" }
            return text.contains("`") ? "`` \(text) ``" : "`\(text)`"
        case "a":
            let label = inline(el)
            let href = el.attribute(forName: "href")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let lower = href.lowercased()
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") else { return label }
            let text = label.trimmingCharacters(in: Self.spaces).isEmpty ? href : label
            guard !text.contains("\n") else { return label }
            return "[\(text.replacingOccurrences(of: "]", with: "\\]"))](\(Self.linkTarget(href)))"
        case "br":
            return "\n"
        case "img":
            image(el)
            return ""
        case "input":
            if el.attribute(forName: "type")?.stringValue?.lowercased() == "checkbox" {
                paragraphCheck = el.attribute(forName: "checked") != nil
            }
            return inline(el)
        case "p", "div", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "pre", "dt", "dd":
            // 行内里套着块（<a><div>…</div></a> 这种）：前后断开
            return "\n" + inline(el) + "\n"
        case "td", "th":
            return " " + inline(el) + " "
        default:
            return inline(el)
        }
    }

    /// 包上 ** 这类记号：前后的空格放到外面（“** 粗体 **”不认）
    static func wrap(_ s: String, _ marker: String) -> String {
        let core = s.trimmingCharacters(in: spaces)
        guard !core.isEmpty else { return s }
        guard !core.contains("\n") else { return s }
        let lead = s.prefix { $0 == " " || $0 == "\t" }
        let trail = String(s.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
        return lead + marker + core + marker + trail
    }

    /// 网页的空白：连着的空格、换行算一个空格（不换行空格也当普通空格）
    static func collapse(_ s: String) -> String {
        var out = ""
        var space = false
        for ch in s {
            if ch == " " || ch == "\n" || ch == "\t" || ch == "\r" || ch == "\r\n" || ch == "\u{00A0}" {
                if !space { out.append(" ") }
                space = true
            } else {
                out.append(ch)
                space = false
            }
        }
        return out
    }

    static func oneLine(_ s: String) -> String {
        s.components(separatedBy: "\n").map { $0.trimmingCharacters(in: spaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    static let spaces = CharacterSet(charactersIn: " \t")

    /// 链接地址里的空格、括号编码掉（Markdown 的 (…) 才不会断）
    static func linkTarget(_ s: String) -> String {
        s.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }
}

// MARK: - 印象笔记 / Evernote 的 .enex

struct NoteENEX {
    struct Resource {
        var data: Data
        var mime: String
        var fileName: String?
    }

    var title: String
    /// ENML（XHTML 的一种）
    var content: String
    /// 按数据的 MD5（ENML 里 <en-media hash="…"> 用它指）
    var resources: [String: Resource]
    /// 没有 hash 对得上的附件按原来的顺序
    var order: [String]
    var tags: [String]
    var sourceURL: String?

    static func parse(_ data: Data) throws -> [NoteENEX] {
        let doc: XMLDocument
        do {
            // 不加载开头写的 DTD（evernote.com 上的），也不展开外部实体
            doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        } catch {
            throw NoteError.invalid(L("不是印象笔记 / Evernote 导出的 .enex 文件"))
        }
        guard let root = doc.rootElement(), root.name == "en-export" else {
            throw NoteError.invalid(L("不是印象笔记 / Evernote 导出的 .enex 文件"))
        }
        return root.elements(forName: "note").map { note in
            func text(_ el: XMLElement, _ name: String) -> String? { el.elements(forName: name).first?.stringValue }
            var resources: [String: Resource] = [:]
            var order: [String] = []
            for res in note.elements(forName: "resource") {
                guard let b64 = text(res, "data"), let bytes = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { continue }
                let hash = Insecure.MD5.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                let attrs = res.elements(forName: "resource-attributes").first
                resources[hash] = Resource(data: bytes, mime: text(res, "mime") ?? "application/octet-stream",
                                           fileName: attrs.flatMap { text($0, "file-name") })
                order.append(hash)
            }
            let attrs = note.elements(forName: "note-attributes").first
            return NoteENEX(title: (text(note, "title") ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                            content: text(note, "content") ?? "", resources: resources, order: order,
                            tags: note.elements(forName: "tag").compactMap { $0.stringValue }.filter { !$0.isEmpty },
                            sourceURL: attrs.flatMap { text($0, "source-url") })
        }
    }

    /// ENML 先整理成普通的网页写法：开头的 XML 声明和 DOCTYPE 去掉；<en-todo> 换成勾选框，<en-media> 换成
    /// <img src="en-media:hash">（网页整理器 Tidy 会把不认识的标签连同属性一起丢掉），加密的内容去掉；
    /// &nbsp; 这类 HTML 实体换成数字写法（不加载 DTD 时 XML 不认识它们，会被丢掉）
    static func prepareENML(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"<\?xml[^>]*\?>"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"<!DOCTYPE[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"<en-crypt\b[^>]*>[\s\S]*?</en-crypt>"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"<en-note\b[^>]*>"#, with: "<div>", options: .regularExpression)
            .replacingOccurrences(of: "</en-note>", with: "</div>")
        t = replace(enTodoRE, in: t) { attrs in
            attrs.range(of: #"checked\s*=\s*["']true["']"#, options: [.regularExpression, .caseInsensitive]) != nil
                ? #"<input type="checkbox" checked="checked"/>"# : #"<input type="checkbox"/>"#
        }.replacingOccurrences(of: "</en-todo>", with: "")
        t = replace(enMediaRE, in: t) { attrs in
            let hash = attribute("hash", in: attrs) ?? ""
            let alt = attribute("alt", in: attrs) ?? ""
            return "<img src=\"en-media:\(hash.filter(\.isHexDigit))\" alt=\"\(NoteMarkdown.escapeHTML(alt))\"/>"
        }.replacingOccurrences(of: "</en-media>", with: "")
        guard t.contains("&") else { return t }
        let ns = t as NSString
        var out = "", last = 0
        for m in entityRE.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            guard let code = htmlEntities[ns.substring(with: m.range(at: 1))] else { continue }
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + "&#\(code);"
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    private static let entityRE = try! NSRegularExpression(pattern: "&([A-Za-z][A-Za-z0-9]{1,8});")
    private static let enTodoRE = try! NSRegularExpression(pattern: #"<en-todo\b([^>]*?)/?>"#)
    private static let enMediaRE = try! NSRegularExpression(pattern: #"<en-media\b([^>]*?)/?>"#)

    /// 正则匹配到的地方换成 transform(第一组)
    static func replace(_ re: NSRegularExpression, in s: String, _ transform: (String) -> String) -> String {
        let ns = s as NSString
        var out = "", last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + transform(ns.substring(with: m.range(at: 1)))
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    /// 标签属性里 name="…" 的值
    static func attribute(_ name: String, in attrs: String) -> String? {
        guard let r = attrs.range(of: name + #"\s*=\s*("[^"]*"|'[^']*')"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let raw = attrs[r]
        guard let eq = raw.firstIndex(of: "=") else { return nil }
        return String(raw[raw.index(after: eq)...].trimmingCharacters(in: .whitespaces).dropFirst().dropLast())
    }
    /// XML 自带的 amp、lt、gt、quot、apos 不用换
    static let htmlEntities: [String: Int] = [
        "nbsp": 160, "iexcl": 161, "cent": 162, "pound": 163, "curren": 164, "yen": 165, "brvbar": 166, "sect": 167, "uml": 168,
        "copy": 169, "ordf": 170, "laquo": 171, "not": 172, "shy": 173, "reg": 174, "macr": 175, "deg": 176, "plusmn": 177,
        "sup2": 178, "sup3": 179, "acute": 180, "micro": 181, "para": 182, "middot": 183, "cedil": 184, "sup1": 185, "ordm": 186,
        "raquo": 187, "frac14": 188, "frac12": 189, "frac34": 190, "iquest": 191, "times": 215, "divide": 247,
        "ensp": 8194, "emsp": 8195, "thinsp": 8201, "zwnj": 8204, "zwj": 8205, "ndash": 8211, "mdash": 8212, "lsquo": 8216,
        "rsquo": 8217, "ldquo": 8220, "rdquo": 8221, "bull": 8226, "hellip": 8230, "euro": 8364, "trade": 8482,
        "larr": 8592, "uarr": 8593, "rarr": 8594, "darr": 8595, "harr": 8596,
    ]

    /// 这条笔记转成 Markdown：第一行 “# 标题”，标签和来源写在最前面，附件存进 media
    func markdown(media: NoteMediaFolder) -> String {
        var used = Set<String>()
        func link(_ hash: String, alt: String) -> String? {
            guard let r = resources[hash] else { return nil }
            used.insert(hash)
            let ext = NoteMediaFolder.fileExtension(mime: r.mime) ?? (r.fileName.map { ($0 as NSString).pathExtension } ?? "")
            var name = r.fileName ?? (r.mime.hasPrefix("image/") ? "image" : "attachment")  // l10n:keep 文件名
            if (name as NSString).pathExtension.isEmpty, !ext.isEmpty { name += "." + ext }
            guard let path = media.add(r.data, name: name) else { return nil }
            if r.mime.lowercased().hasPrefix("image/") { return "![\(alt)](\(path))" }
            return "[\(r.fileName ?? name)](\(path))"
        }
        let converter = NoteHTMLMarkdown(localImages: nil, media: media)
        converter.enMedia = { hash, alt in link(hash.lowercased(), alt: alt) }
        var body = ""
        // 先按 XML 读（ENML 本来就是 XML），读不了再交给网页整理器
        let prepared = Self.prepareENML(content)
        let doc = (try? XMLDocument(xmlString: prepared, options: [.nodeLoadExternalEntitiesNever]))
            ?? (try? XMLDocument(xmlString: prepared, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]))
        if let root = doc?.rootElement() {
            body = converter.markdown(of: NoteHTMLMarkdown.firstElement(named: "body", in: root) ?? root)
        }
        var head: [String] = ["# " + (title.isEmpty ? L("无标题") : title.replacingOccurrences(of: "\n", with: " ")), ""]
        var info: [String] = []
        if !tags.isEmpty { info.append(L("标签：\(tags.joined(separator: L("、")))")) }
        if let url = sourceURL, url.lowercased().hasPrefix("http") { info.append(L("来源：") + "[\(url)](\(NoteHTMLMarkdown.linkTarget(url)))") }
        if !info.isEmpty { head += [info.joined(separator: "\n"), ""] }
        // 正文里没提到的附件放在最后
        var tail: [String] = []
        for hash in order where !used.contains(hash) {
            if let line = link(hash, alt: "") { tail += [line, ""] }
        }
        return (head + [body] + tail).joined(separator: "\n")
    }
}

// MARK: - Word / RTF → Markdown

/// 带格式的文字（Word、RTF、OpenDocument 读出来的）转成 Markdown：
/// 标题按字号认（比正文大很多的短段落）、列表按段落样式里的列表认，粗体、斜体、删除线、等宽字体、链接照着写；图片另存
enum NoteRichTextMarkdown {
    static func convert(_ text: NSAttributedString, media: NoteMediaFolder) -> String {
        let ns = text.string as NSString
        var paragraphs: [NSRange] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
            paragraphs.append(range)
        }
        let body = bodySize(text)
        var lines: [String] = []
        var table: (id: ObjectIdentifier, cells: [Int: [Int: String]])?
        var inList = false

        func flushTable() {
            guard let t = table else { return }
            table = nil
            let rows = t.cells.keys.sorted()
            let width = (t.cells.values.flatMap(\.keys).max() ?? 0) + 1
            var out: [String] = []
            for (i, r) in rows.enumerated() {
                let cells = (0..<width).map { c in (t.cells[r]?[c] ?? "").replacingOccurrences(of: "|", with: "\\|") }
                out.append("| " + cells.joined(separator: " | ") + " |")
                if i == 0 { out.append("|" + Array(repeating: " --- |", count: width).joined()) }
            }
            lines += [out.joined(separator: "\n"), ""]
        }

        for range in paragraphs {
            let style = range.length > 0 ? text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle : nil
            var images: [String] = []
            // 表格里的一格
            if let cell = style?.textBlocks.compactMap({ $0 as? NSTextTableBlock }).last {
                let id = ObjectIdentifier(cell.table)
                if table?.id != id {
                    flushTable()
                    table = (id, [:])
                }
                let content = NoteHTMLMarkdown.oneLine(inline(text, range, media: media, images: &images, plainBold: false))
                let old = table?.cells[cell.startingRow]?[cell.startingColumn] ?? ""
                table?.cells[cell.startingRow, default: [:]][cell.startingColumn] = old.isEmpty ? content : old + " " + content
                continue
            }
            flushTable()
            let lists = style?.textLists ?? []
            if !lists.isEmpty, let list = lists.last {
                // 列表记号（“\t•\t”、“\t1.\t”）是文字的一部分：先跳过去再转
                var itemRange = range
                let raw = ns.substring(with: range)
                if let m = raw.range(of: #"^\t?[^\t\n]{0,12}\t"#, options: .regularExpression) {
                    let skip = (String(raw[m]) as NSString).length
                    itemRange = NSRange(location: range.location + skip, length: range.length - skip)
                }
                let content = inline(text, itemRange, media: media, images: &images, plainBold: false)
                let level = String(repeating: "  ", count: lists.count - 1)
                let marker: String
                switch list.markerFormat {
                case .box: marker = "- [ ] "
                case .check: marker = "- [x] "
                case .disc, .circle, .square, .hyphen, .diamond: marker = "- "
                default: marker = "1. "
                }
                let line = NoteHTMLMarkdown.oneLine(content)
                if !line.isEmpty || !images.isEmpty {
                    lines.append(level + marker + line)
                    for image in images { lines.append(level + "  " + image) }
                    inList = true
                }
                continue
            }
            if inList {
                lines.append("")
                inList = false
            }
            let level = headingLevel(text, range, style: style, body: body)
            let content = inline(text, range, media: media, images: &images, plainBold: level != nil)
            let parts = content.components(separatedBy: "\n").map { $0.trimmingCharacters(in: NoteHTMLMarkdown.spaces) }.filter { !$0.isEmpty }
            if !parts.isEmpty {
                if let level {
                    lines += [String(repeating: "#", count: level) + " " + parts.joined(separator: " "), ""]
                } else {
                    lines += [parts.map(NoteMarkdown.escapeLine).joined(separator: "\n"), ""]
                }
            }
            for image in images { lines += [image, ""] }
        }
        flushTable()
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 正文的字号：字数最多的那个
    static func bodySize(_ text: NSAttributedString) -> CGFloat {
        var counts: [CGFloat: Int] = [:]
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            counts[(font.pointSize * 2).rounded() / 2, default: 0] += range.length
        }
        return counts.max { $0.value < $1.value }?.key ?? 12
    }

    /// 标题：段落样式里写着级别，或者整段字都比正文大（短段落）
    static func headingLevel(_ text: NSAttributedString, _ range: NSRange, style: NSParagraphStyle?, body: CGFloat) -> Int? {
        if let level = style?.headerLevel, level > 0 { return min(level, 3) }
        guard range.length > 0, range.length <= 200 else { return nil }
        var smallest = CGFloat.greatestFiniteMagnitude
        let ns = text.string as NSString
        text.enumerateAttribute(.font, in: range) { value, r, _ in
            guard !ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            smallest = min(smallest, (value as? NSFont)?.pointSize ?? body)
        }
        guard smallest != .greatestFiniteMagnitude else { return nil }
        if smallest >= body * 1.75 { return 1 }
        if smallest >= body * 1.4 { return 2 }
        if smallest >= body * 1.15 { return 3 }
        return nil
    }

    /// 一段里的文字和格式；图片另存，记到 images 里（单独成块）
    static func inline(_ text: NSAttributedString, _ range: NSRange, media: NoteMediaFolder, images: inout [String],
                       plainBold: Bool) -> String {
        struct Run {
            var text: String
            var bold = false, italic = false, strike = false, code = false
            var link: String?
            func same(_ o: Run) -> Bool { bold == o.bold && italic == o.italic && strike == o.strike && code == o.code && link == o.link }
        }
        var runs: [Run] = []
        let ns = text.string as NSString
        var found: [String] = []
        text.enumerateAttributes(in: range) { attrs, r, _ in
            var s = ns.substring(with: r)
            if let attachment = attrs[.attachment] as? NSTextAttachment {
                if let line = save(attachment, media: media) { found.append(line) }
                s = s.replacingOccurrences(of: "\u{FFFC}", with: "")
            }
            s = s.replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{00A0}", with: " ")
            guard !s.isEmpty else { return }
            var run = Run(text: s)
            if let font = attrs[.font] as? NSFont {
                let traits = font.fontDescriptor.symbolicTraits
                run.bold = traits.contains(.bold) && !plainBold
                run.italic = traits.contains(.italic)
                run.code = traits.contains(.monoSpace)
            }
            run.strike = ((attrs[.strikethroughStyle] as? NSNumber)?.intValue ?? 0) != 0
            let url = (attrs[.link] as? URL)?.absoluteString ?? (attrs[.link] as? String)
            if let url, ["http://", "https://", "mailto:"].contains(where: { url.lowercased().hasPrefix($0) }) { run.link = url }
            if let last = runs.last, last.same(run) {
                runs[runs.count - 1].text += s
            } else {
                runs.append(run)
            }
        }
        images += found
        var out = ""
        for run in runs {
            var piece = run.text
            if run.code {
                let t = piece.trimmingCharacters(in: NoteHTMLMarkdown.spaces)
                if !t.isEmpty, !t.contains("\n") { piece = piece.replacingOccurrences(of: t, with: t.contains("`") ? "`` \(t) ``" : "`\(t)`") }
            } else {
                if run.bold && run.italic {
                    piece = NoteHTMLMarkdown.wrap(piece, "***")
                } else if run.bold {
                    piece = NoteHTMLMarkdown.wrap(piece, "**")
                } else if run.italic {
                    piece = NoteHTMLMarkdown.wrap(piece, "*")
                }
                if run.strike { piece = NoteHTMLMarkdown.wrap(piece, "~~") }
            }
            if let link = run.link, !piece.trimmingCharacters(in: .whitespaces).isEmpty {
                piece = "[\(piece)](\(NoteHTMLMarkdown.linkTarget(link)))"
            }
            out += piece
        }
        return out
    }

    /// 文档里的图片：存进 media，返回 “![](…)”
    static func save(_ attachment: NSTextAttachment, media: NoteMediaFolder) -> String? {
        let wrapper = attachment.fileWrapper
        var name = wrapper?.preferredFilename ?? wrapper?.filename ?? "image.png"  // l10n:keep 文件名
        var data = wrapper?.isRegularFile == true ? wrapper?.regularFileContents : nil
        if data == nil { data = attachment.contents }
        if data == nil, let image = attachment.image, let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            data = png
            name = "image.png"  // l10n:keep 文件名
        }
        guard let data, let path = media.add(data, name: name) else { return nil }
        let isImage = NoteImportRun.isImage(name) || NSImage(data: data) != nil
        return isImage ? "![](\(path))" : "[\(name)](\(path))"
    }
}
