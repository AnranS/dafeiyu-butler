import AppKit
import Foundation

// 导出：
// - Markdown：给人看的文件夹。每个页面一个 “标题.md”（不带元数据，第一行是 “# 标题”），下级页面和图片放在旁边同名的文件夹里；
//   数据库是 “标题.md”（说明 + 一张行的表）、“标题.csv” 和放着每一行的同名文件夹，行的页面标题下面先写几行 “字段: 值”。
//   和 Notion 导出的样子差不多，用 NoteImporter 导回来也认
// - HTML：一个自带样式的网页（图片用 file:// 指向笔记附件）
// - PDF：把 HTML 排成 A4 打印成 PDF
//
// 只复制笔记附件文件夹里的图片：正文里写着本机别处路径的（比如导入时没对上的链接）不跟过去，免得把别的文件带进要分享的导出里。

public enum NoteExporter {
    /// 把一个页面（连同下级页面、数据库的行、图片）导出成 Markdown 放进 folder（没有就新建），同名的不覆盖（加编号）。
    /// 返回这个页面的 .md 的路径
    @discardableResult
    public static func exportMarkdown(pageID: String, library: NoteLibrary, store: NoteStore, to folder: String) throws -> String {
        guard library[pageID] != nil else { throw NoteError.notFound(pageID) }
        let run = try NoteMarkdownExport(library: library, store: store, folder: folder)
        run.plan(pageID, in: run.folder, depth: 0)
        try run.write()
        return run.files[pageID] ?? run.folder
    }

    /// 全部页面导出到 folder：每个顶层页面一个 .md（和同名的文件夹）。返回顶层页面的 .md 的路径
    @discardableResult
    public static func exportAll(library: NoteLibrary, store: NoteStore, to folder: String) throws -> [String] {
        let run = try NoteMarkdownExport(library: library, store: store, folder: folder)
        let roots = library.roots
        for page in roots { run.plan(page.id, in: run.folder, depth: 0) }
        try run.write()
        return roots.compactMap { run.files[$0.id] }
    }

    /// 一个页面变成自带样式的 HTML（数据库带上行的表格）
    public static func html(for pageID: String, library: NoteLibrary, store: NoteStore) -> String {
        NoteHTML(library: library, store: store).document(for: pageID)
    }

    /// 一个页面导出成 PDF：用专门给打印排的 HTML（见 NoteHTML.printDocument），只能在主线程上调
    @MainActor
    public static func writePDF(pageID: String, library: NoteLibrary, store: NoteStore, to path: String) throws {
        guard library[pageID] != nil else { throw NoteError.notFound(pageID) }
        try writePDF(html: NoteHTML(library: library, store: store).printDocument(for: pageID), to: path)
    }

    /// 一个页面导出成单独一个 HTML 文件（发给别人直接打开）：本机的图片嵌进文件里，
    /// 指向别的笔记、本机附件的链接写成纯文字（别人那里打不开）。网上的图片还是网址
    public static func writeHTML(pageID: String, library: NoteLibrary, store: NoteStore, to path: String) throws {
        guard library[pageID] != nil else { throw NoteError.notFound(pageID) }
        let html = standalone(NoteHTML(library: library, store: store).document(for: pageID))
        let url = URL(fileURLWithPath: Paths.expand(path))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(html.utf8).write(to: url, options: .atomic)
    }

    /// 本机图片换成 data: 网址；notes://、file:// 的链接只留文字
    static func standalone(_ html: String) -> String {
        let ns = html as NSString
        var out = "", last = 0
        for m in localImageRE.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let src = m.range(at: 1)
            out += ns.substring(with: NSRange(location: last, length: src.location - last))
            let value = ns.substring(with: src)
            if let url = URL(string: NoteHTML.unescape(value)), url.isFileURL, let data = dataURL(url.path) { out += data } else { out += value }
            last = src.location + src.length
        }
        out += ns.substring(from: last)
        return localLinkRE.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length),
                                                    withTemplate: "<span class=\"local-link\">$1</span>")
    }

    static let localLinkRE = try! NSRegularExpression(pattern: #"<a\b[^>]*?\bhref\s*=\s*"(?:notes|file)://[^"]*"[^>]*>(.*?)</a>"#,
                                                       options: [.caseInsensitive])

    /// 一张本机图片变成 data: 网址（只读普通文件、不超过 25 MB）。浏览器不认的格式（HEIC、TIFF…）转成 JPEG
    static func dataURL(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 25 << 20,
              let data = FileManager.default.contents(atPath: path) else { return nil }
        let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
                     "svg": "image/svg+xml"]
        if let type = types[(path as NSString).pathExtension.lowercased()] {
            return "data:\(type);base64," + data.base64EncodedString()
        }
        guard let rep = NSBitmapImageRep(data: data), let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            return nil
        }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }

    /// HTML 排成 A4 存成 PDF（分页）。要用 AppKit 排版，只能在主线程上调。网上的图片不下载，写成链接
    @MainActor
    public static func writePDF(html: String, to path: String) throws {
        let failed = NoteError.invalid(L("生成 PDF 失败"))
        let url = URL(fileURLWithPath: Paths.expand(path))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let info = NSPrintInfo(dictionary: [.jobSavingURL: url])
        info.jobDisposition = .save
        info.paperSize = NSSize(width: 595.28, height: 841.89)  // A4
        info.topMargin = 56
        info.bottomMargin = 56
        info.leftMargin = 56
        info.rightMargin = 56
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        let page = info.paperSize.width - info.leftMargin - info.rightMargin
        guard let (text, width) = printableText(html: html, width: page, baseURL: url.deletingLastPathComponent()) else { throw failed }

        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        view.appearance = NSAppearance(named: .aqua)  // 深色模式下也按浅色排
        view.drawsBackground = false
        view.isEditable = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.textStorage?.setAttributedString(text)
        if let container = view.textContainer, let layout = view.layoutManager {
            container.widthTracksTextView = false
            container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            layout.ensureLayout(for: container)
            view.frame = NSRect(x: 0, y: 0, width: width, height: max(ceil(layout.usedRect(for: container).height), 1))
        }
        try? FileManager.default.removeItem(at: url)
        let op = NSPrintOperation(view: view, printInfo: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        guard op.run() else { throw failed }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        guard (size?.intValue ?? 0) > 0 else { throw failed }
    }

    /// 排版前的准备：HTML 转成带格式的文字，换中文字体、补第一行的缩进、重新分表格的列宽、放进图片。
    /// 返回文字和排版用的宽度（列多的表格排得比版心宽，打印时整体缩到一页宽）
    @MainActor
    static func printableText(html: String, width page: CGFloat, baseURL: URL) -> (text: NSMutableAttributedString, width: CGFloat)? {
        // 本机的图片不交给 HTML 转换器去读：不同版本的 macOS 上读不读得到、读出来是什么样的附件都不一样
        // （有的只剩一个问号，有的干脆没有）。先换成占位的记号，排好再换成这里自己读进来的图
        let (marked, images) = localImagesAsMarkers(remoteImagesAsLinks(html))
        let options: [NSAttributedString.DocumentReadingOptionKey: Any] = [
            .documentType: NSAttributedString.DocumentType.html,
            .characterEncoding: String.Encoding.utf8.rawValue,
            .baseURL: baseURL,
        ]
        guard let data = marked.data(using: .utf8),
              let text = try? NSMutableAttributedString(data: data, options: options, documentAttributes: nil) else { return nil }
        preferCJKFont(in: text)
        indentFirstLines(in: text)
        // 列很多的表格排宽一点，打印时整体缩到一页宽（.fit）
        let width = balanceTables(in: text, width: page)
        insertImages(images, in: text, width: width)
        return (text, width)
    }

    /// <img src="file://…"> 换成一段占位的记号（排好版再换成图，见 insertImages）。记号里带一个随机串，不会和正文撞上
    static func localImagesAsMarkers(_ html: String) -> (html: String, images: [(marker: String, file: String?)]) {
        let ns = html as NSString
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var out = "", last = 0
        var images: [(marker: String, file: String?)] = []
        for m in localImageRE.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let marker = "dfyimg\(nonce)n\(images.count)z"
            let src = URL(string: NoteHTML.unescape(ns.substring(with: m.range(at: 1))))
            images.append((marker, src?.isFileURL == true ? src?.path : nil))
            out += marker
            last = m.range.location + m.range.length
        }
        return (out + ns.substring(from: last), images)
    }

    /// 占位的记号换成图片：比剩下的宽度还宽的缩到一行那么宽（缩进、引用和提示框的框占掉的宽度不算）。
    /// 读不出来的写成 “（图片：文件名）”
    @MainActor
    static func insertImages(_ images: [(marker: String, file: String?)], in text: NSMutableAttributedString, width: CGFloat) {
        for (marker, file) in images {
            let range = (text.string as NSString).range(of: marker)
            guard range.location != NSNotFound else { continue }
            let attributes = text.attributes(at: range.location, effectiveRange: nil)
            let style = attributes[.paragraphStyle] as? NSParagraphStyle
            let replacement: NSMutableAttributedString
            if let file, let image = loadImage(file) {
                var room = width - (style?.headIndent ?? 0) + min(style?.tailIndent ?? 0, 0)
                for block in style?.textBlocks ?? [] {
                    room -= [NSRectEdge.minX, .maxX].reduce(0) {
                        $0 + block.width(for: .padding, edge: $1) + block.width(for: .border, edge: $1) + block.width(for: .margin, edge: $1)
                    }
                }
                room = max(room, 40)
                if image.size.width > room {
                    image.size = NSSize(width: room, height: image.size.height * room / image.size.width)
                }
                let attachment = NSTextAttachment()
                attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
                replacement = NSMutableAttributedString(attachment: attachment)
            } else {
                replacement = NSMutableAttributedString(string: L("（图片：\(Paths.name(file ?? ""))）"))
                if let font = attributes[.font] { replacement.addAttribute(.font, value: font, range: NSRange(location: 0, length: replacement.length)) }
            }
            if let style { replacement.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: replacement.length)) }
            text.replaceCharacters(in: range, with: replacement)
        }
    }

    /// 读一张本机图片：只读普通文件（符号链接不跟），太大的不读
    static func loadImage(_ path: String) -> NSImage? {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 64 << 20,
              let image = NSImage(contentsOfFile: path), image.isValid, image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

    /// <img src="http(s)://…"> 换成写着地址的链接：HTML 转换时不会去下载网上的图片，留着只剩一个问号
    static func remoteImagesAsLinks(_ html: String) -> String {
        let ns = html as NSString
        var out = "", last = 0
        for m in remoteImageRE.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let src = ns.substring(with: m.range(at: 1))  // HTML 里已经转义过
            out += "<a href=\"" + src + "\">" + NoteHTML.escape(L("（网上的图片：\(NoteHTML.unescape(src))）")) + "</a>"
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    static let remoteImageRE = try! NSRegularExpression(pattern: #"<img\b[^>]*?\bsrc\s*=\s*"(https?://[^"]*)"[^>]*>"#,
                                                         options: [.caseInsensitive])

    static let localImageRE = try! NSRegularExpression(pattern: #"<img\b[^>]*?\bsrc\s*=\s*"(file://[^"]*)"[^>]*>"#,
                                                        options: [.caseInsensitive])

    /// 转换器把段落的 margin-left 只记在 headIndent 上（第一行不缩进）：不是列表、不在表格里的段落，第一行也缩进
    @MainActor
    static func indentFirstLines(in text: NSMutableAttributedString) {
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.textLists.isEmpty, style.textBlocks.isEmpty,
                  style.headIndent > style.firstLineHeadIndent,
                  let fixed = style.mutableCopy() as? NSMutableParagraphStyle else { return }
            fixed.firstLineHeadIndent = style.headIndent
            text.addAttribute(.paragraphStyle, value: fixed, range: range)
        }
    }

    /// 苹方等字体里部首（⼀ ⽬ ⻓…）和常用字共用一个字形，TextKit 1 打印成 PDF 时文字层按字形倒查，
    /// “一” 会记成 “⼀”，复制、搜索都对不上。中文先用冬青黑体排，它没有这个问题
    @MainActor
    static func preferCJKFont(in text: NSMutableAttributedString) {
        let regular = NSFontDescriptor(fontAttributes: [.family: "Hiragino Sans GB"])
        let bold = regular.withSymbolicTraits(.bold)
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
            let weight = (traits?[.weight] as? NSNumber)?.doubleValue ?? 0
            let heavy = font.fontDescriptor.symbolicTraits.contains(.bold) || weight >= 0.28
            let descriptor = font.fontDescriptor.addingAttributes([.cascadeList: [heavy ? bold : regular]])
            if let replaced = NSFont(descriptor: descriptor, size: font.pointSize) {
                text.addAttribute(.font, value: replaced, range: range)
            }
        }
    }

    /// HTML 转过来的表格列宽是 WebKit 按很窄的版面算的，中文哪个字后面都能断行，列常被挤成一行一个字。
    /// 按每列内容不换行时的宽度重新分：放得下就照原样；放不下先压最宽的几列（窄的列保持原宽）。
    /// 列多的表格最多把版面放宽到 1.5 倍，返回排版用的宽度
    @MainActor
    static func balanceTables(in text: NSMutableAttributedString, width: CGFloat) -> CGFloat {
        final class Column {
            var widest: CGFloat = 1
            var extra: CGFloat = 0
            var blocks: [NSTextTableBlock] = []
        }
        var tables: [ObjectIdentifier: (table: NSTextTable, columns: [Int: Column], spans: Bool)] = [:]
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle,
                  let cell = style.textBlocks.last(where: { $0 is NSTextTableBlock }) as? NSTextTableBlock else { return }
            let id = ObjectIdentifier(cell.table)
            var entry = tables[id] ?? (cell.table, [:], false)
            if cell.columnSpan != 1 {
                entry.spans = true
            } else {
                let column = entry.columns[cell.startingColumn] ?? Column()
                let plain = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
                plain.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: plain.length))
                // 格子实际能排字的宽度比设的宽度窄几个点，多留一点免得刚好折行
                column.widest = max(column.widest, ceil(plain.size().width) + 6)
                column.extra = max(column.extra, [NSRectEdge.minX, .maxX].reduce(0) {
                    $0 + cell.width(for: .padding, edge: $1) + cell.width(for: .border, edge: $1) + cell.width(for: .margin, edge: $1)
                })
                column.blocks.append(cell)
                entry.columns[cell.startingColumn] = column
            }
            tables[id] = entry
        }
        // 只有一列的（打印写法里的引用、提示框、分隔线）照 HTML 里写的占满整行，不按内容收窄
        let usable = tables.values.filter { !$0.spans && $0.columns.count == $0.table.numberOfColumns && $0.columns.count > 1 }
        // 版面宽度：每列最多按 240 算，最宽 1.5 倍
        var layout = width
        for entry in usable {
            let natural = entry.columns.values.reduce(2) { $0 + min($1.widest, 240) + $1.extra }
            layout = max(layout, min(natural, width * 1.5))
        }
        for entry in usable {
            let columns = entry.columns.sorted { $0.key < $1.key }.map(\.value)
            let room = layout - columns.reduce(2) { $0 + $1.extra }
            guard room > CGFloat(columns.count) * 12 else { continue }
            var widths = columns.map(\.widest)
            if widths.reduce(0, +) > room {
                // 放不下：找一个上限，比它窄的列保持原宽，比它宽的列都压到它
                var left = room, count = CGFloat(columns.count), level = room / count
                for widest in widths.sorted() {
                    level = left / count
                    guard widest <= level else { break }
                    left -= widest
                    count -= 1
                }
                widths = widths.map { min($0, level) }
            }
            // 固定布局：照这里给的列宽排，不再按自己的算法重新分
            entry.table.layoutAlgorithm = .fixedLayoutAlgorithm
            for (column, w) in zip(columns, widths) {
                for block in column.blocks { block.setValue(floor(w), type: .absoluteValueType, for: .width) }
            }
        }
        return layout
    }

    /// 数据库的行按第一个视图的排序排（不筛选：导出全部的行）
    static func sortedRows(of database: NotePage, library: NoteLibrary, in ctx: NoteDatabaseContext? = nil) -> [NotePage] {
        let schema = NoteDatabase.normalized(database.meta.schema)
        let view = NoteView(name: "", type: .table, sorts: database.meta.views?.first?.sorts ?? [])
        return NoteDatabase.query(library.rows(of: database.id), schema: schema, view: view, in: ctx ?? NoteDatabaseContext(library: library))
    }

    /// 字段：标题在最前
    static func titleFirst(_ schema: [NoteProperty]) -> [NoteProperty] {
        schema.filter { $0.type == .title } + schema.filter { $0.type != .title }
    }

    /// 笔记附件文件夹里的文件（正文里的路径 → 真实路径）；不在附件文件夹里、不是普通文件的返回 nil
    static func assetFile(_ link: String, store: NoteStore, assets: String?) -> String? {
        guard !link.isEmpty, !link.contains("://"), let assets, let real = Paths.realpath(store.resolve(link)),
              Paths.isDescendant(real, of: assets), NoteImportRun.isRegularFile(real) else { return nil }
        return real
    }
}

// MARK: - Markdown 文件夹

final class NoteMarkdownExport {
    let library: NoteLibrary
    let store: NoteStore
    let folder: String
    /// 页面 id → 导出的 .md
    var files: [String: String] = [:]
    /// 页面 id → 旁边同名的文件夹（下级页面、图片放这里）
    var dirs: [String: String] = [:]
    /// 要写的页面（上级在前）
    var planned: [String] = []
    /// 每个文件夹里已经用掉的名字（Unicode 规范化 + 小写）
    var used: [String: Set<String>] = [:]
    /// 复制过的附件：页面 id + 真实路径 → 复制到的路径
    var copied: [String: String] = [:]
    /// 笔记附件文件夹的真实路径
    let assets: String?

    init(library: NoteLibrary, store: NoteStore, folder: String) throws {
        self.library = library
        self.store = store
        let dest = URL(fileURLWithPath: Paths.expand(folder)).standardizedFileURL.path
        // 不能导出到笔记文件夹里面：那里的 .md 会被当成笔记读进来
        let storeDir = URL(fileURLWithPath: store.directory).standardizedFileURL.path
        let realStore = Paths.realpath(storeDir) ?? storeDir
        func insideStore(_ p: String) -> Bool { Paths.isSameOrDescendant(p, of: storeDir) || Paths.isSameOrDescendant(p, of: realStore) }
        let refused = NoteError.invalid(L("不能导出到笔记文件夹里面，请换一个文件夹"))
        guard !insideStore(dest) else { throw refused }
        try FileManager.default.createDirectory(atPath: dest, withIntermediateDirectories: true)
        guard !insideStore(Paths.realpath(dest) ?? dest) else { throw refused }
        self.folder = dest
        assets = Paths.realpath(store.assetsDirectory)
    }

    /// 先给每个页面分好文件名（链接要指向别的页面导出到的地方）
    func plan(_ id: String, in dir: String, depth: Int) {
        guard files[id] == nil, depth < 64, let page = library[id] else { return }
        let base = uniqueBase(Self.fileName(page.displayTitle), in: dir)
        files[id] = Paths.join(dir, base + ".md")
        dirs[id] = Paths.join(dir, base)
        planned.append(id)
        let kids = page.isDatabase ? NoteExporter.sortedRows(of: page, library: library, in: context) : library.children(of: id)
        for kid in kids { plan(kid.id, in: Paths.join(dir, base), depth: depth + 1) }
    }

    func write() throws {
        for id in planned {
            guard let page = library[id], let file = files[id] else { continue }
            try FileManager.default.createDirectory(atPath: Paths.parent(file), withIntermediateDirectories: true)
            try Data(markdown(for: page).utf8).write(to: URL(fileURLWithPath: file), options: .atomic)
            if page.isDatabase {
                // 带 BOM：Excel 打开时才认得出是 UTF-8
                let csv = NoteCSV.csv(database: page, rows: NoteExporter.sortedRows(of: page, library: library, in: context), in: context)
                let path = (file as NSString).deletingPathExtension + ".csv"
                try (Data([0xEF, 0xBB, 0xBF]) + Data(csv.utf8)).write(to: URL(fileURLWithPath: path), options: .atomic)
            }
        }
    }

    // MARK: 一个页面

    func markdown(for page: NotePage) -> String {
        guard let file = files[page.id] else { return "" }
        let here = Paths.parent(file)
        var blocks = page.blocks
        var links: [String] = []
        for i in blocks.indices {
            switch blocks[i].kind {
            case .page:
                // NoteMarkdown 只会写 “[标题](id.md)”：先换成占位的一段，写好以后再换成指向导出文件的链接
                let target = blocks[i].text
                let name = Self.linkLabel(library[target]?.displayTitle ?? L("无标题"))
                let href = files[target].map { Self.href(Self.relative($0, from: here)) } ?? "notes://" + target
                links.append("[" + name + "](" + href + ")")
                blocks[i] = NoteBlock(kind: .paragraph, text: Self.placeholder(links.count - 1), indent: blocks[i].indent, color: blocks[i].color)
            case .image:
                if let path = copyAsset(blocks[i].text, for: page.id) { blocks[i].text = Self.relative(path, from: here) }
            case .file:
                // 附件和图片一样复制过来；显示的名字照旧（复制过来的文件名可能加了编号）
                if let path = copyAsset(blocks[i].text, for: page.id) {
                    blocks[i].extra = blocks[i].fileName
                    blocks[i].text = Self.relative(path, from: here)
                }
            case .code, .divider, .toc:
                break
            default:
                blocks[i].text = rewriteLinks(blocks[i].text, for: page.id, from: here)
            }
        }
        var body = NoteMarkdown.markdown(from: blocks)
        for (i, link) in links.enumerated() { body = body.replacingOccurrences(of: Self.placeholder(i), with: link) }
        var out = "# " + page.displayTitle.replacingOccurrences(of: "\n", with: " ") + "\n"
        let props = propertyLines(page)
        if !props.isEmpty { out += "\n" + props.joined(separator: "\n") + "\n" }
        if !body.isEmpty { out += "\n" + body + "\n" }
        if page.isDatabase { out += "\n" + table(page, from: here) + "\n" }
        return out
    }

    /// 关联的标题、公式、汇总要看别的页面：整个导出用一个（算过的不再算）
    lazy var context = NoteDatabaseContext(library: library)

    /// 数据库的行：标题下面写几行 “字段: 值”（和 Notion 导出的一样；导回来时会去掉，值以 CSV 为准）
    func propertyLines(_ page: NotePage) -> [String] {
        guard let parent = page.meta.parent, let db = library[parent], db.isDatabase else { return [] }
        return NoteDatabase.normalized(db.meta.schema).compactMap { p in
            guard p.type != .title, let s = NoteDatabase.display(page, p, in: context) else { return nil }
            return p.name + ": " + s.replacingOccurrences(of: "\n", with: " ")
        }
    }

    /// 数据库的行列成一张 Markdown 表格，标题链到每一行导出的文件
    func table(_ db: NotePage, from here: String) -> String {
        let schema = NoteExporter.titleFirst(NoteDatabase.normalized(db.meta.schema))
        var lines = ["| " + schema.map { Self.cell($0.name) }.joined(separator: " | ") + " |",
                     "|" + String(repeating: " --- |", count: schema.count)]
        for row in NoteExporter.sortedRows(of: db, library: library, in: context) {
            let cells = schema.map { p -> String in
                if p.type == .title, let f = files[row.id] {
                    return "[" + Self.cell(Self.linkLabel(row.displayTitle)) + "](" + Self.href(Self.relative(f, from: here)) + ")"
                }
                return Self.cell(NoteDatabase.display(row, p, in: context) ?? "")
            }
            lines.append("| " + cells.joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n")
    }

    private static let notesLinkRE = try! NSRegularExpression(pattern: #"\[([^\]]*)\]\(notes://([A-Za-z0-9_-]{1,64})\)"#)
    private static let assetLinkRE = try! NSRegularExpression(pattern: #"\]\((assets/[^)\s]+)\)"#)

    /// 正文里的链接：提到别的笔记的（[标题](notes://id)）那个页面也导出了的话换成相对路径，没导出的只留标题；
    /// 指向附件的把附件复制过来
    func rewriteLinks(_ text: String, for pageID: String, from here: String) -> String {
        guard text.contains("](") else { return text }
        var out = text
        var ns = out as NSString
        for m in Self.notesLinkRE.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
            let label = ns.substring(with: m.range(at: 1)), target = ns.substring(with: m.range(at: 2))
            let link = files[target].map { "[" + label + "](" + Self.href(Self.relative($0, from: here)) + ")" } ?? label
            out = (out as NSString).replacingCharacters(in: m.range, with: link)
        }
        ns = out as NSString
        for m in Self.assetLinkRE.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
            let target = ns.substring(with: m.range(at: 1))
            guard let path = copyAsset(NoteMarkdown.decodeLinkTarget(target), for: pageID) else { continue }
            out = (out as NSString).replacingCharacters(in: m.range, with: "](" + Self.href(Self.relative(path, from: here)) + ")")
        }
        return out
    }

    /// 图片、附件复制到页面旁边的文件夹，返回复制到的路径（只复制笔记附件文件夹里的）
    func copyAsset(_ link: String, for pageID: String) -> String? {
        guard let real = NoteExporter.assetFile(link, store: store, assets: assets), let dir = dirs[pageID] else { return nil }
        let key = pageID + "\n" + real
        if let done = copied[key] { return done }
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            let target = Paths.join(dir, uniqueFileName(Self.assetName(Paths.name(real)), in: dir))
            try FileManager.default.copyItem(atPath: real, toPath: target)
            copied[key] = target
            return target
        } catch {
            return nil
        }
    }

    // MARK: 文件名

    /// 文件夹里不重名的名字（“名字.md”“名字/”“名字.csv” 都不能和已有的、这次用掉的重）
    func uniqueBase(_ base: String, in dir: String) -> String {
        var candidate = base
        var n = 2
        while [candidate, candidate + ".md", candidate + ".csv"].contains(where: { isTaken($0, in: dir) }) {
            candidate = "\(base) \(n)"
            n += 1
        }
        for name in [candidate, candidate + ".md", candidate + ".csv"] { used[dir, default: []].insert(NoteImportRun.key(name)) }
        return candidate
    }

    /// 文件夹里不重名的文件名（重名的在扩展名前加编号）
    func uniqueFileName(_ name: String, in dir: String) -> String {
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var candidate = name
        var n = 2
        while isTaken(candidate, in: dir) {
            candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            n += 1
        }
        used[dir, default: []].insert(NoteImportRun.key(candidate))
        return candidate
    }

    func isTaken(_ name: String, in dir: String) -> Bool {
        used[dir]?.contains(NoteImportRun.key(name)) == true || Paths.exists(Paths.join(dir, name))
    }

    /// 标题 → 文件名：/ : 这类不能（或在别的系统上不能）放进文件名的字符换成 -，不以点开头，不超过 180 字节
    static func fileName(_ title: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in title.unicodeScalars {
            scalars.append(s.value < 0x20 || s.value == 0x7F || "/\\:*?\"<>|".unicodeScalars.contains(s) ? "-" : s)
        }
        var name = String(scalars).trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        while name.utf8.count > 180 { name.removeLast() }
        while name.hasSuffix(".") || name.hasSuffix(" ") { name.removeLast() }
        return name.isEmpty ? L("无标题") : name
    }

    /// 复制出来的附件的文件名：另外把 Markdown 链接里会出问题的 % # [ ] 换掉
    static func assetName(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in fileName(name).unicodeScalars { scalars.append("%#[]".unicodeScalars.contains(s) ? "-" : s) }
        return String(scalars)
    }

    /// 从 dir 到 path 的相对路径
    static func relative(_ path: String, from dir: String) -> String {
        let a = dir.split(separator: "/"), b = path.split(separator: "/")
        var i = 0
        while i < a.count, i < b.count, a[i] == b[i] { i += 1 }
        return (Array(repeating: "..", count: a.count - i) + b[i...].map(String.init)).joined(separator: "/")
    }

    /// Markdown 链接的目标：空格、括号、% # ? 这类编码掉（中文等照原样，别的编辑器也认）
    static func href(_ path: String) -> String {
        var out = ""
        for s in path.unicodeScalars {
            if s.value < 0x21 || s.value == 0x7F || " ()[]<>%#?\"\\|`^{}".unicodeScalars.contains(s) {
                out += String(format: "%%%02X", s.value)
            } else {
                out.unicodeScalars.append(s)
            }
        }
        return out
    }

    static func placeholder(_ i: Int) -> String { "\u{E000}dfy-page-\(i)\u{E000}" }

    static func linkLabel(_ s: String) -> String {
        s.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "").replacingOccurrences(of: "\n", with: " ")
    }

    /// 表格的一格：| 转义，换行写成 <br>
    static func cell(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\r\n", with: "<br>").replacingOccurrences(of: "\n", with: "<br>")
    }
}

// MARK: - HTML

/// 页面 → 一个自带样式的 HTML 文件
struct NoteHTML {
    let library: NoteLibrary
    let store: NoteStore
    let assets: String?
    /// 正在写的页面里的标题（页面有目录块时才有：目录列它们，标题带锚点）
    var outline: [NoteHeading] = []

    init(library: NoteLibrary, store: NoteStore) {
        self.library = library
        self.store = store
        assets = Paths.realpath(store.assetsDirectory)
    }

    func document(for pageID: String) -> String {
        guard let page = library[pageID] else { return Self.wrap(title: L("无标题"), body: "") }
        var body = cover(page)
        body += "<h1>" + (page.meta.icon.map { Self.escape($0) + " " } ?? "") + Self.escape(page.displayTitle) + "</h1>\n"
        body += properties(of: page)
        body += forPage(page).render(Self.tree(page.blocks))
        if page.isDatabase { body += databaseTable(page) }
        return Self.wrap(title: page.displayTitle, body: body)
    }

    /// 封面：附件里的图片，或者渐变、纯色的一条
    func cover(_ page: NotePage) -> String {
        guard let c = page.meta.cover, let kind = NoteCover.kind(c) else { return "" }
        switch kind {
        case .image(let link):
            guard let file = NoteExporter.assetFile(link, store: store, assets: assets) else { return "" }
            return "<img class=\"cover\" src=\"" + Self.escape(URL(fileURLWithPath: file).absoluteString) + "\" alt=\"\">\n"
        case .gradient(let n):
            let (a, b) = NoteCover.gradient(n)
            return "<div class=\"cover\" style=\"background:linear-gradient(135deg,\(a),\(b))\"></div>\n"
        case .color(let color):
            return "<div class=\"cover\" style=\"background:\(NoteCover.hex(color))\"></div>\n"
        }
    }

    // MARK: 打印（PDF）用的写法
    //
    // PDF 是先让系统的转换器把 HTML 变成富文本再排版的。它不认 flex、div 的边距、list-style、<hr>，
    // 所以每一块写成一个带左边距的段落，圆点、编号、方框直接写成字；引用、提示框、分隔线用只有一格的表格画边框和底色。
    // 折叠块全部展开着打

    func printDocument(for pageID: String) -> String {
        guard let page = library[pageID] else { return Self.wrap(title: L("无标题"), body: "") }
        var body = "<h1>" + (page.meta.icon.map { Self.escape($0) + " " } ?? "") + Self.escape(page.displayTitle) + "</h1>\n"
        body += properties(of: page)
        let html = forPage(page)
        var counters: [Int: Int] = [:]
        for b in page.blocks {
            let depth = min(max(0, b.indent), 24)
            // 编号：同一层连着的接着数，中间隔了别的块（同一层或更浅的）重新数
            for k in counters.keys where k > depth { counters[k] = nil }
            if b.kind == .numbered { counters[depth, default: 0] += 1 } else { counters[depth] = nil }
            body += html.printBlock(b, depth: depth, number: counters[depth] ?? 1)
        }
        if page.isDatabase { body += databaseTable(page) }
        return Self.wrap(title: page.displayTitle, body: body)
    }

    func printBlock(_ b: NoteBlock, depth: Int, number: Int) -> String {
        let margin = depth * 24
        let gap = "&nbsp;&nbsp;"
        let color = b.kind.supportsColor ? b.color : nil
        // 背景色：整块放进一格有底色的表格（提示框直接换掉自己的底色）
        if let color, color.background, b.kind != .callout {
            var inner = b
            inner.color = nil
            return box(printBlock(inner, depth: 0, number: number), style: "background:#" + color.hex() + ";padding:2px 8px", margin: margin)
        }
        let textColor = color.flatMap { $0.background ? nil : ";color:#" + $0.hex() } ?? ""
        func para(_ inner: String, tag: String = "p") -> String {
            "<\(tag) style=\"margin-left:\(margin)px\(textColor)\">" + inner + "</\(tag)>\n"
        }
        switch b.kind {
        case .paragraph: return para(b.text.isEmpty ? "&nbsp;" : inline(b.text))
        case .heading1, .heading2, .heading3:
            // 折叠标题展开着打，前面一个 ▾
            return para((b.toggleable ? "▾" + gap : "") + inline(b.text), tag: "h\(b.kind.headingLevel + 1)")
        case .table: return printTable(b.table, margin: margin, textColor: textColor)
        case .toc:
            return outline.map { h in
                "<p style=\"margin-left:\(margin + (h.level - 1) * 18)px;margin-top:2px;margin-bottom:2px\(textColor)\">" + Self.escape(h.text) + "</p>\n"
            }.joined()
        case .file:
            let size = assetFile(of: b).flatMap { NoteAttachment.size($0) }
                .map { gap + "<span style=\"color:#8b949e;font-size:13px\">" + Self.escape(NoteAttachment.formattedSize($0)) + "</span>" } ?? ""
            return para("📎" + gap + Self.escape(b.fileName) + size)
        case .bullet: return para(["•", "◦", "▪"][depth % 3] + gap + inline(b.text))
        case .numbered: return para("\(number)." + gap + inline(b.text))
        case .todo:
            let text = b.checked ? "<span style=\"color:#8b949e;text-decoration:line-through\">" + inline(b.text) + "</span>" : inline(b.text)
            return para((b.checked ? "☑" : "☐") + gap + text)
        case .toggle: return para("▾" + gap + "<strong>" + inline(b.text) + "</strong>")
        case .quote:
            return box(inline(b.text), style: "border-left:3px solid #d0d7de;padding:2px 0 2px 14px;color:#"
                       + (color?.hex() ?? "57606a"), margin: margin)
        case .callout:
            let background = color.flatMap { $0.background ? $0.hex() : nil } ?? "f7f6f3"
            return box(Self.escape(b.extra.isEmpty ? "💡" : b.extra) + gap + inline(b.text),
                       style: "background:#" + background + ";padding:10px 14px" + textColor, margin: margin)
        case .code:
            return box("<pre style=\"margin:0;background:none;border:none;padding:0\"><code>" + Self.escape(b.text) + "</code></pre>",
                       style: "background:#f6f8fa;padding:10px 14px", margin: margin)
        case .divider:
            return box("&nbsp;", style: "border-top:1px solid #d0d7de;padding:0;font-size:3px;line-height:3px", margin: margin)
        case .image:
            // figure 的边距转换器不认：图放进带缩进的段落，说明文字另起一段
            guard let src = imageSource(b.text) else {
                return para("<span style=\"color:#8b949e\">" + Self.escape(L("（图片：\(Paths.name(b.text))）")) + "</span>")
            }
            let caption = b.extra.isEmpty ? ""
                : "<p style=\"margin-left:\(margin)px;margin-top:4px;color:#6e7781;font-size:13px\">" + Self.escape(b.extra) + "</p>\n"
            return para("<img src=\"" + Self.escape(src) + "\" alt=\"" + Self.escape(b.extra) + "\">") + caption
        case .page: return pageLink(b, margin: margin)
        }
    }

    /// 只有一格的表格：画边框、底色（转换器认表格格子的这些样式）
    func box(_ inner: String, style: String, margin: Int) -> String {
        "<table style=\"border-collapse:collapse;width:100%;margin:8px 0 8px \(margin)px\"><tr><td style=\"border:none;font-size:15px;"
            + style + "\">" + inner + "</td></tr></table>\n"
    }

    // MARK: 块

    struct Node {
        var block: NoteBlock
        var children: [Node]
    }

    /// 平铺的块按缩进变成树：缩进更深的挂在前面浅一些的块下面（最多 24 层，再深的当成同一层）
    static func tree(_ blocks: [NoteBlock]) -> [Node] {
        var i = 0
        return children(blocks, &i, parentIndent: -1, depth: 0)
    }

    private static func children(_ blocks: [NoteBlock], _ i: inout Int, parentIndent: Int, depth: Int) -> [Node] {
        var out: [Node] = []
        while i < blocks.count, blocks[i].indent > parentIndent {
            let b = blocks[i]
            i += 1
            let kids = depth < 24 ? children(blocks, &i, parentIndent: b.indent, depth: depth + 1) : []
            out.append(Node(block: b, children: kids))
        }
        return out
    }

    func render(_ nodes: [Node]) -> String {
        var out = ""
        var i = 0
        while i < nodes.count {
            let kind = nodes[i].block.kind
            guard kind.isList else {
                out += block(nodes[i])
                i += 1
                continue
            }
            // 连着的同一种列表放进一个 <ul> / <ol>
            let tag = kind == .numbered ? "ol" : "ul"
            out += kind == .todo ? "<ul class=\"todo\">\n" : "<\(tag)>\n"
            while i < nodes.count, nodes[i].block.kind == kind {
                out += item(nodes[i])
                i += 1
            }
            out += "</\(tag)>\n"
        }
        return out
    }

    func item(_ node: Node) -> String {
        let b = node.block
        var s = "<li>"
        if b.kind == .todo {
            s = b.checked ? "<li class=\"done\"><span class=\"box\">☑</span> <span class=\"text\">" + inline(b.text) + "</span>"
                : "<li><span class=\"box\">☐</span> " + inline(b.text)
        } else {
            s += inline(b.text)
        }
        if let style = colorStyle(b) { s = Self.addStyle(style, toFirstTagOf: s) }
        if !node.children.isEmpty { s += "\n" + render(node.children) }
        return s + "</li>\n"
    }

    func block(_ node: Node) -> String {
        let b = node.block
        // 有颜色的块：颜色只加在这一块自己的标签上（下级的块不跟着变）
        if !b.kind.isList, let style = colorStyle(b) {
            var plain = node
            plain.block.color = nil
            return Self.addStyle(style, toFirstTagOf: block(plain))
        }
        let nested = node.children.isEmpty ? "" : "<div class=\"indent\">\n" + render(node.children) + "</div>\n"
        switch b.kind {
        case .paragraph:
            return (b.text.isEmpty ? "<p>&nbsp;</p>\n" : "<p>" + inline(b.text) + "</p>\n") + nested
        case .heading1, .heading2, .heading3:
            let tag = "h\(b.kind.headingLevel + 1)"
            // 页面里有目录时标题带上锚点
            let anchor = outline.isEmpty ? "" : " id=\"h-" + Self.escape(b.id) + "\""
            guard b.toggleable else { return "<" + tag + anchor + ">" + inline(b.text) + "</" + tag + ">\n" + nested }
            // 折叠标题和折叠块一样展开着写
            return "<" + tag + anchor + " class=\"toggle-title\">▸ " + inline(b.text) + "</" + tag + "><div class=\"toggle-body\">\n"
                + render(node.children) + "</div>\n"
        case .table: return simpleTable(b.table) + nested
        case .toc: return tableOfContents() + nested
        case .file: return file(b) + nested
        case .quote: return "<blockquote>" + inline(b.text) + "</blockquote>\n" + nested
        case .callout:
            let icon = Self.escape(b.extra.isEmpty ? "💡" : b.extra)
            let inner = node.children.isEmpty ? "" : "\n" + render(node.children)
            return "<div class=\"callout\"><span class=\"callout-icon\">" + icon + "</span><div class=\"callout-body\">" + inline(b.text)
                + inner + "</div></div>\n"
        case .code:
            let lang = b.extra.isEmpty ? "" : " data-lang=\"" + Self.escape(b.extra) + "\""
            return "<pre" + lang + "><code>" + Self.escape(b.text) + "</code></pre>\n" + nested
        case .divider: return "<hr>\n" + nested
        case .image: return image(b) + nested
        case .page: return pageLink(b) + nested
        case .toggle:
            // 折叠块展开着写：标题前面一个 ▸，里面的内容缩进
            return "<div class=\"toggle\"><p class=\"toggle-title\">▸ " + inline(b.text) + "</p><div class=\"toggle-body\">\n"
                + render(node.children) + "</div></div>\n"
        case .bullet, .numbered, .todo:
            return render([node])
        }
    }

    func image(_ b: NoteBlock) -> String {
        guard let src = imageSource(b.text) else {
            return "<p class=\"missing\">" + Self.escape(L("（图片：\(Paths.name(b.text))）")) + "</p>\n"
        }
        var s = "<figure><img src=\"" + Self.escape(src) + "\" alt=\"" + Self.escape(b.extra) + "\">"
        if !b.extra.isEmpty { s += "<figcaption>" + Self.escape(b.extra) + "</figcaption>" }
        return s + "</figure>\n"
    }

    /// 图片的地址：网上的原样；本机的只认笔记附件文件夹里的（换成 file:// 网址）
    func imageSource(_ link: String) -> String? {
        let lower = link.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return link }
        return NoteExporter.assetFile(link, store: store, assets: assets).map { URL(fileURLWithPath: $0).absoluteString }
    }

    /// 子页面的入口。margin：打印用的写法里按层数缩进
    func pageLink(_ b: NoteBlock, margin: Int = 0) -> String {
        let target = library[b.text]
        let icon = target?.meta.icon ?? (target?.isDatabase == true ? "🗂️" : "📄")
        let title = target?.displayTitle ?? L("无标题")
        let style = margin > 0 ? " style=\"margin-left:\(margin)px\"" : ""
        return "<p class=\"subpage\"\(style)>" + Self.escape(icon) + " <a href=\"notes://" + Self.escape(b.text) + "\">"
            + Self.escape(title) + "</a></p>\n"
    }

    // MARK: 数据库

    /// 数据库的一行：标题下面列出各字段的值
    func properties(of page: NotePage) -> String {
        guard let parent = page.meta.parent, let db = library[parent], db.isDatabase else { return "" }
        let ctx = NoteDatabaseContext(library: library)
        let rows = NoteDatabase.normalized(db.meta.schema).filter { $0.type != .title }.compactMap { p -> String? in
            guard let v = NoteDatabase.value(page, p, in: ctx), !v.isEmpty else { return nil }
            let shown = cell(page, p, v, ctx)
            guard !shown.isEmpty else { return nil }
            return "<tr><th>" + Self.escape(p.name) + "</th><td>" + shown + "</td></tr>"
        }
        return rows.isEmpty ? "" : "<table class=\"props\">" + rows.joined() + "</table>\n"
    }

    func databaseTable(_ db: NotePage) -> String {
        let ctx = NoteDatabaseContext(library: library)
        let schema = NoteExporter.titleFirst(NoteDatabase.normalized(db.meta.schema))
        var s = "<table class=\"database\"><thead><tr>" + schema.map { "<th>" + Self.escape($0.name) + "</th>" }.joined()
            + "</tr></thead><tbody>\n"
        for row in NoteExporter.sortedRows(of: db, library: library, in: ctx) {
            s += "<tr>" + schema.map { p in "<td>" + (NoteDatabase.value(row, p, in: ctx).map { cell(row, p, $0, ctx) } ?? "") + "</td>" }.joined()
                + "</tr>\n"
        }
        return s + "</tbody></table>\n"
    }

    /// 一格的 HTML：勾选框画成方框，网址、邮箱、电话是链接，选项是带颜色的小标签，别的写显示出来的文字
    func cell(_ row: NotePage, _ p: NoteProperty, _ v: NoteValue, _ ctx: NoteDatabaseContext) -> String {
        switch p.type {
        case .checkbox:
            return NoteDatabase.isChecked(v) ? "☑" : "☐"
        case .url, .email, .phone:
            guard let s = v.text, !s.isEmpty else { return "" }
            let link = p.type == .email ? "mailto:" + s : p.type == .phone ? "tel:" + s.filter { !$0.isWhitespace } : href(s)
            return "<a href=\"" + Self.escape(link) + "\">" + Self.escape(s) + "</a>"
        case .select, .multiSelect, .status:
            let ids = v.list ?? v.text.map { [$0] } ?? []
            return ids.map { id in
                let option = p.option(id)
                return "<span class=\"tag " + (option?.color ?? .gray).rawValue + "\">" + Self.escape(option?.name ?? id) + "</span>"
            }.joined(separator: " ")
        case .formula:
            if case .bool(let b) = ctx.computed(row, p) { return b ? "☑" : "☐" }
            return Self.escape(NoteDatabase.display(row, p, in: ctx) ?? "")
        case .title, .text, .number, .date, .relation, .rollup, .createdTime, .editedTime, .uniqueID:
            return Self.escape(NoteDatabase.display(row, p, in: ctx) ?? "")
        }
    }

    // MARK: 行内

    /// 行内的 Markdown（粗体、斜体、代码、删除线、高亮、链接、提到的页面）→ HTML，别的字都转义；换行写成 <br>
    func inline(_ text: String, depth: Int = 0) -> String {
        guard depth < 8, text.contains(where: { "*_`~[=".contains($0) }) else { return Self.plain(text) }
        let ns = text as NSString
        var out = ""
        var pos = 0
        let spans = NoteInline.spans(in: text).sorted {
            $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length > $1.range.length
        }
        for span in spans where span.range.location >= pos {
            out += Self.plain(ns.substring(with: NSRange(location: pos, length: span.range.location - pos)))
            let inner = ns.substring(with: span.content)
            switch span.style {
            case .code: out += "<code>" + Self.escape(inner) + "</code>"
            case .bold: out += "<strong>" + inline(inner, depth: depth + 1) + "</strong>"
            case .italic: out += "<em>" + inline(inner, depth: depth + 1) + "</em>"
            case .strike: out += "<del>" + inline(inner, depth: depth + 1) + "</del>"
            case .highlight: out += "<mark>" + inline(inner, depth: depth + 1) + "</mark>"
            case .link:
                let url = span.url ?? ""
                if let id = Self.mentionTarget(url) {
                    // 提到的页面：前面是那个页面的图标
                    let target = library[id]
                    let icon = target?.meta.icon ?? (target?.isDatabase == true ? "🗂️" : "📄")
                    out += "<a class=\"mention\" href=\"" + Self.escape(url) + "\">" + Self.escape(icon) + " " + inline(inner, depth: depth + 1) + "</a>"
                } else {
                    out += "<a href=\"" + Self.escape(href(url)) + "\">" + inline(inner, depth: depth + 1) + "</a>"
                }
            }
            pos = NSMaxRange(span.range)
        }
        return out + Self.plain(ns.substring(from: pos))
    }

    /// 链接地址：网址、mailto:、notes:// 原样；附件换成 file:// 网址；相对路径原样；javascript: 这类的不要
    func href(_ url: String) -> String {
        let lower = url.lowercased()
        if ["http://", "https://", "mailto:", "notes://"].contains(where: { lower.hasPrefix($0) }) { return url }
        if lower.hasPrefix("assets/"),
           let path = NoteExporter.assetFile(NoteMarkdown.decodeLinkTarget(url), store: store, assets: assets) {
            return URL(fileURLWithPath: path).absoluteString
        }
        if !url.contains(":"), !url.hasPrefix("/"), !url.hasPrefix("~") { return url }
        return "#"
    }

    static func plain(_ s: String) -> String {
        escape(s).replacingOccurrences(of: "\n", with: "<br>\n")
    }

    /// escape 的反过来（只认 escape 写出来的这几个）
    static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for ch in s {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    // MARK: 整个文件

    static func wrap(title: String, body: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="\(L10n.isEnglish ? "en" : "zh-CN")">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <style>
        \(css)
        \(blockCSS)
        </style>
        </head>
        <body>
        <article>
        \(body)</article>
        </body>
        </html>

        """
    }

    static let css = """
    :root { color-scheme: light; }
    body { margin: 0; background: #ffffff; color: #1f2328; font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", "PingFang SC", "Hiragino Sans GB", sans-serif; font-size: 15px; line-height: 1.65; }
    article { max-width: 720px; margin: 48px auto; padding: 0 28px; }
    h1 { font-size: 30px; line-height: 1.25; margin: 0 0 20px; }
    h2 { font-size: 23px; line-height: 1.3; margin: 28px 0 8px; }
    h3 { font-size: 19px; line-height: 1.35; margin: 22px 0 6px; }
    h4 { font-size: 16px; margin: 18px 0 4px; }
    p { margin: 6px 0; }
    a { color: #0b6bcb; text-decoration: none; }
    code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 13px; background: #f2f3f5; color: #b42318; padding: 1px 5px; border-radius: 4px; }
    pre { background: #f6f8fa; border: 1px solid #eaecef; border-radius: 8px; padding: 12px 14px; margin: 10px 0; white-space: pre-wrap; word-wrap: break-word; }
    pre code { background: none; color: #1f2328; padding: 0; font-size: 13px; line-height: 1.5; }
    blockquote { margin: 10px 0; padding: 2px 0 2px 14px; border-left: 3px solid #d0d7de; color: #57606a; }
    .callout { display: flex; gap: 10px; margin: 10px 0; padding: 12px 14px; background: #f7f6f3; border-radius: 8px; }
    .callout-icon { flex: none; }
    .callout-body { flex: 1; }
    ul, ol { margin: 4px 0; padding-left: 24px; }
    ul.todo { list-style: none; padding-left: 4px; }
    ul.todo .box { margin-right: 4px; }
    li.done > .box, li.done > .text { color: #8b949e; }
    li.done > .text { text-decoration: line-through; }
    .toggle-title { font-weight: 600; }
    .toggle-body, .indent { margin-left: 22px; }
    hr { border: none; border-top: 1px solid #e5e7eb; margin: 18px 0; }
    figure { margin: 14px 0; }
    img { max-width: 100%; border-radius: 6px; }
    figcaption { color: #6e7781; font-size: 13px; margin-top: 4px; }
    .subpage { font-weight: 500; }
    .subpage a { color: inherit; border-bottom: 1px solid #d0d7de; }
    .missing { color: #8b949e; }
    .cover { display: block; width: 100%; height: 200px; object-fit: cover; border-radius: 10px; margin: 0 0 24px; }
    .local-link { border-bottom: 1px solid #d0d7de; }
    table { border-collapse: collapse; width: 100%; margin: 14px 0; font-size: 14px; }
    th, td { border: 1px solid #e5e7eb; padding: 5px 8px; text-align: left; vertical-align: top; }
    th { background: #f6f8fa; font-weight: 600; }
    table.props { width: auto; margin: 0 0 18px; }
    table.props th { background: none; border: none; color: #6e7781; font-weight: normal; padding: 2px 18px 2px 0; }
    table.props td { border: none; padding: 2px 0; }
    .tag { display: inline-block; padding: 0 7px; margin: 1px 0; border-radius: 4px; font-size: 13px; background: #eceae6; }
    .tag.brown { background: #eee0da; } .tag.orange { background: #fadec9; } .tag.yellow { background: #fbf3db; }
    .tag.green { background: #dbeddb; } .tag.blue { background: #d3e5ef; } .tag.purple { background: #e8deee; }
    .tag.pink { background: #f5e0e9; } .tag.red { background: #ffe2dd; }
    @media print { article { margin: 0; max-width: none; padding: 0; } }
    """
}
