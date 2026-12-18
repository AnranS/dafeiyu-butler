import Foundation

// 页面 ⇄ Markdown 文件。
//
//     ---
//     { "id": "k3j2…", "title": "读书笔记", "kind": "page", … }      ← 元数据：JSON（也是合法的 YAML），别的 Markdown 工具也认
//     ---
//
//     ## 小标题
//     一段正文，**粗体**、`代码`、[链接](https://…)
//     - 列表
//       - 缩进两个空格是下一级
//     - [ ] 待办
//     > 引用
//     <aside>                                                         ← 提示框（Notion 导出也是这么写的）
//     💡 记得备份
//     </aside>
//     <details open>                                                  ← 折叠块：里面缩进更深的块是它的内容
//     <summary>点开看</summary>
//
//       藏起来的内容
//     </details>
//     ```swift
//     print("hi")
//     ```
//     ---
//     ![说明](assets/k3j2…/图.png)
//     [📄 子页面的标题](子页面的id.md)                                ← 子页面 / 数据库的入口
//     [📎 报价单.pdf](assets/k3j2…/报价单.pdf)                        ← 附件（文件块）：字以 📎 开头
//     [TOC]                                                           ← 目录
//     | 名字 | 说明 |                                                 ← 表格（GitHub 的竖线表格，见 NoteTable）
//     | --- | --- |
//     | a | b |
//     <details open>                                                  ← 折叠标题：<summary> 里是 <h1>～<h3>
//     <summary><h2>可以收起的标题</h2></summary>
//
//       标题下面的内容
//     </details>
//     <!-- color: red -->                                             ← 块的颜色：块前面单独一行的 HTML 注释
//     一段红色的字                                                    （red_background 是背景色；别的工具里看不见）
//     <!-- table: no-header -->                                       ← 表格的第一行不当标题行
//
// 行内还认 ==高亮==；提到别的页面写成 [标题](notes://<页面 id>)。
// 标题不重复写在正文里（在元数据里）。空的正文段落写成 &nbsp;（不然空行会被合并掉，读回来就少了）。
// 正文里刚好长得像块标记的行（比如以“# ”开头的一句话）前面加反斜杠，读回来时去掉。

public enum NoteMarkdown {
    // MARK: 整个文件

    /// 页面写成文件内容。title：子页面入口里写的标题（按 id 查）
    public static func render(_ page: NotePage, title: (String) -> String? = { _ in nil }) -> String {
        var out = "---\n"
        if let data = try? TaskStore.makeEncoder().encode(page.meta), let json = String(data: data, encoding: .utf8) {
            out += json + "\n"
        }
        out += "---\n"
        let body = markdown(from: page.blocks, title: title)
        if !body.isEmpty { out += "\n" + body + "\n" }
        return out
    }

    /// 读一个文件。没有元数据（别的工具写的 Markdown）时 id 用 fallbackID，标题取第一行的一级标题或 fallbackTitle
    public static func parse(_ text: String, fallbackID: String, fallbackTitle: String = "", now: Date = Date()) -> NotePage {
        let (front, body) = splitFrontMatter(text)
        var blocks = blocks(from: body)
        if let front, let data = front.data(using: .utf8), let meta = try? TaskStore.makeDecoder().decode(NoteMeta.self, from: data) {
            return NotePage(meta: meta, blocks: blocks)
        }
        // 别的工具写的：YAML 里的 title，或者正文开头的一级标题
        var title = front.flatMap(yamlTitle) ?? ""
        if title.isEmpty, let first = blocks.first, first.kind == .heading1, first.indent == 0 {
            title = NoteInline.plain(first.text)
            blocks.removeFirst()
        }
        if title.isEmpty { title = fallbackTitle }
        let meta = NoteMeta(id: fallbackID, title: title, created: now, updated: now)
        return NotePage(meta: meta, blocks: blocks)
    }

    /// 分出开头的 front matter（--- 和 --- 之间）和正文
    static func splitFrontMatter(_ text: String) -> (front: String?, body: String) {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") else { return (nil, normalized) }
        let rest = normalized.dropFirst(4)
        // 结束的那一行：单独一行的 ---
        var searchStart = rest.startIndex
        while let r = rest.range(of: "\n---", range: searchStart..<rest.endIndex) {
            let after = r.upperBound
            if after == rest.endIndex || rest[after] == "\n" {
                let front = String(rest[rest.startIndex..<r.lowerBound])
                let body = after == rest.endIndex ? "" : String(rest[rest.index(after: after)...])
                return (front, body)
            }
            searchStart = r.upperBound
        }
        if rest.hasPrefix("---\n") || rest == "---" { return ("", String(rest.dropFirst(min(4, rest.count)))) }
        return (nil, normalized)
    }

    /// 简单的 YAML front matter 里的 title: 值
    static func yamlTitle(_ front: String) -> String? {
        for line in front.split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard t.lowercased().hasPrefix("title:") else { continue }
            var v = t.dropFirst(6).trimmingCharacters(in: .whitespaces)
            if v.count >= 2, (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) { v = String(v.dropFirst().dropLast()) }
            return v.isEmpty ? nil : v
        }
        return nil
    }

    // MARK: 块 → Markdown

    public static func markdown(from blocks: [NoteBlock], title: (String) -> String? = { _ in nil }) -> String {
        var lines: [String] = []
        var openToggles: [Int] = []
        var numbering: [Int: Int] = [:]
        var previous: NoteBlock?
        func pad(_ n: Int) -> String { String(repeating: "  ", count: max(0, n)) }

        for b in blocks {
            // 离开了折叠块的范围：先把它关上
            while let top = openToggles.last, b.indent <= top {
                lines.append(pad(top) + "</details>")
                lines.append("")
                openToggles.removeLast()
                previous = nil
            }
            // 编号：同一层连着的编号列表接着数，中间隔了别的块（同层或更浅）就重新数
            for level in numbering.keys where level > b.indent || (level == b.indent && b.kind != .numbered) {
                numbering[level] = nil
            }
            if let previous {
                let tight = previous.kind.isList && b.kind.isList
                if !tight { lines.append("") }
            }
            let p = pad(b.indent)
            // 块的属性：前面单独一行的 HTML 注释（别的 Markdown 工具里看不见）
            if let color = b.color { lines.append(p + "<!-- color: " + color.rawValue + " -->") }
            if b.kind == .table, b.extra == NoteTable.plainOption { lines.append(p + "<!-- table: no-header -->") }
            let textLines = b.text.components(separatedBy: "\n")
            switch b.kind {
            case .paragraph:
                if b.text.isEmpty {
                    lines.append(p + "&nbsp;")
                } else {
                    lines += textLines.map { p + escapeLine($0) }
                }
            case .heading1, .heading2, .heading3:
                let oneLine = b.text.replacingOccurrences(of: "\n", with: " ")
                if b.toggleable {
                    // 折叠标题：和折叠块一样是 <details>，标题写在 <summary> 里的 <h1>～<h3>
                    let h = "h\(b.kind.headingLevel)"
                    lines.append(p + (b.collapsed ? "<details>" : "<details open>"))
                    lines.append(p + "<summary><" + h + ">" + escapeHTML(oneLine) + "</" + h + "></summary>")
                    openToggles.append(b.indent)
                    previous = nil
                    lines.append("")
                    continue
                }
                let marks = b.kind == .heading1 ? "#" : b.kind == .heading2 ? "##" : "###"
                lines.append(p + marks + " " + oneLine)
            case .bullet, .todo, .numbered:
                let marker: String
                switch b.kind {
                case .todo: marker = b.checked ? "- [x] " : "- [ ] "
                case .numbered:
                    let n = (numbering[b.indent] ?? 0) + 1
                    numbering[b.indent] = n
                    marker = "\(n). "
                default: marker = "- "
                }
                lines.append(p + marker + (textLines.first ?? ""))
                lines += textLines.dropFirst().map { p + "  " + escapeLine($0) }
            case .quote:
                lines += textLines.map { $0.isEmpty ? p + ">" : p + "> " + $0 }
            case .callout:
                lines.append(p + "<aside>")
                let icon = b.extra.isEmpty ? "💡" : b.extra
                lines.append(p + icon + " " + (textLines.first ?? ""))
                lines += textLines.dropFirst().map { p + $0 }
                lines.append(p + "</aside>")
            case .code:
                let fence = b.text.contains("```") ? "````" : "```"
                lines.append(p + fence + b.extra)
                lines += textLines.map { $0.isEmpty ? "" : p + $0 }
                lines.append(p + fence)
            case .divider:
                lines.append(p + "---")
            case .image:
                lines.append(p + "![" + b.extra.replacingOccurrences(of: "]", with: "") + "](" + encodeLinkTarget(b.text) + ")")
            case .page:
                let name = title(b.text) ?? L("无标题")
                lines.append(p + "[" + name.replacingOccurrences(of: "]", with: "") + "](" + b.text + ".md)")
            case .file:
                lines.append(p + "[" + fileLabelPrefix + fileLabel(b) + "](" + encodeLinkTarget(b.text) + ")")
            case .toc:
                lines.append(p + "[TOC]")
            case .table:
                // 文件里读来的表格原样写回去（对齐用的冒号这些都留着）；不规整的按格子重新写
                let rows = b.text.components(separatedBy: "\n")
                lines += (isTidyTable(rows) ? rows : b.table.markdown.components(separatedBy: "\n")).map { p + $0 }
            case .toggle:
                lines.append(p + (b.collapsed ? "<details>" : "<details open>"))
                lines.append(p + "<summary>" + escapeHTML(b.text.replacingOccurrences(of: "\n", with: " ")) + "</summary>")
                openToggles.append(b.indent)
                previous = nil
                lines.append("")
                continue
            }
            previous = b
        }
        while let top = openToggles.popLast() { lines.append(pad(top) + "</details>") }
        // 去掉开头结尾的空行
        while lines.first?.isEmpty == true { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// 附件写成链接时字的开头（和子页面入口、普通链接分开）
    static let fileLabelPrefix = "📎 "  // l10n:keep 文件里的记号

    /// 附件显示的名字（extra 空着就是文件名）写进链接的字里：去掉 ] 和换行
    static func fileLabel(_ b: NoteBlock) -> String {
        cleanFileLabel(b.extra.isEmpty ? NoteAttachment.name(b.text) : b.extra)
    }

    static func cleanFileLabel(_ s: String) -> String {
        s.replacingOccurrences(of: "]", with: "").replacingOccurrences(of: "\n", with: " ")
    }

    /// 竖线表格的每一行都以 | 开头（前后没空格）、第二行是分隔行：原样写进文件，读回来还是这几行
    static func isTidyTable(_ rows: [String]) -> Bool {
        guard rows.count >= 2, NoteTable.starts(rows, at: 0) else { return false }
        return rows.allSatisfy { $0.hasPrefix("|") && $0.hasSuffix("|") && $0 == $0.trimmingCharacters(in: .whitespaces) }
    }

    /// 长得像块标记的正文行前面加反斜杠
    static func escapeLine(_ line: String) -> String {
        let t = line.trimmingCharacters(in: .whitespaces)
        return isBlockStart(t) ? "\\" + line.drop { $0 == " " } : line
    }

    static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    static func unescapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// 链接目标里的空格、括号写成 %20 这种（不然 Markdown 认不出链接在哪结束）
    static func encodeLinkTarget(_ s: String) -> String {
        s.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }

    static func decodeLinkTarget(_ s: String) -> String {
        s.removingPercentEncoding ?? s
    }

    // MARK: Markdown → 块

    private static let headingRE = try! NSRegularExpression(pattern: #"^(#{1,6})\s+(.*)$"#)
    private static let todoRE = try! NSRegularExpression(pattern: #"^[-*+]\s+\[([ xX])\](?:\s+(.*))?$"#)
    private static let bulletRE = try! NSRegularExpression(pattern: #"^[-*+](?:\s+(.*))?$"#)
    private static let numberedRE = try! NSRegularExpression(pattern: #"^\d{1,9}[.)](?:\s+(.*))?$"#)
    private static let dividerRE = try! NSRegularExpression(pattern: #"^(?:-{3,}|\*{3,}|_{3,})$"#)
    private static let imageRE = try! NSRegularExpression(pattern: #"^!\[([^\]]*)\]\((.+)\)$"#)
    private static let pageLinkRE = try! NSRegularExpression(pattern: #"^\[([^\]]*)\]\(([A-Za-z0-9_-]{1,64})\.md\)$"#)
    private static let fileLinkRE = try! NSRegularExpression(pattern: #"^\[📎\s?([^\]]*)\]\((.+)\)$"#)
    private static let summaryRE = try! NSRegularExpression(pattern: #"<summary>(.*?)</summary>"#, options: [.caseInsensitive])
    private static let summaryHeadingRE = try! NSRegularExpression(pattern: #"^\s*<h([1-6])>(.*)</h[1-6]>\s*$"#, options: [.caseInsensitive])
    private static let alertRE = try! NSRegularExpression(pattern: #"^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*(.*)$"#, options: [.caseInsensitive])
    /// 块的属性：<!-- color: red_background -->、<!-- table: no-header -->
    private static let attributeRE = try! NSRegularExpression(pattern: #"^<!--\s*(color|table)\s*:\s*([A-Za-z_-]+)\s*-->$"#,
                                                               options: [.caseInsensitive])

    static func isTOC(_ t: String) -> Bool { t.caseInsensitiveCompare("[TOC]") == .orderedSame }

    private static func match(_ re: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    /// 这一行（已去掉前后空格）是不是某种块的开头
    static func isBlockStart(_ t: String) -> Bool {
        if t.isEmpty { return false }
        if t.hasPrefix("<details") || t.hasPrefix("</details") || t.hasPrefix("<aside") || t.hasPrefix("```") || t.hasPrefix(">") || t == "&nbsp;" {
            return true
        }
        if isTOC(t) || NoteTable.isDelimiterRow(t) { return true }
        if t.hasPrefix("<!--"), match(attributeRE, t) != nil { return true }
        for re in [headingRE, todoRE, bulletRE, numberedRE, dividerRE, imageRE, pageLinkRE, fileLinkRE] where match(re, t) != nil { return true }
        return false
    }

    /// 行首的空格数（制表符算 4 个）
    static func leadingSpaces(_ line: String) -> Int {
        var n = 0
        for ch in line {
            if ch == " " { n += 1 } else if ch == "\t" { n += 4 } else { break }
        }
        return n
    }

    /// 一级缩进是几个空格：文件里列表项最小的那个非零缩进（2 或 4），没有就是 2
    static func indentUnit(_ lines: [String]) -> Int {
        var smallest = Int.max
        for line in lines {
            let n = leadingSpaces(line)
            guard n > 0 else { continue }
            let t = line.trimmingCharacters(in: .whitespaces)
            guard match(bulletRE, t) != nil || match(numberedRE, t) != nil || match(todoRE, t) != nil || t.hasPrefix("<details") else { continue }
            smallest = min(smallest, n)
        }
        if smallest == Int.max { return 2 }
        return min(max(smallest, 2), 4)
    }

    /// 去掉每一行前面 n 个空格（不够的有几个去几个）
    static func dedent(_ line: String, _ n: Int) -> String {
        var removed = 0
        var idx = line.startIndex
        while idx < line.endIndex, removed < n {
            if line[idx] == " " { removed += 1 } else if line[idx] == "\t" { removed += 4 } else { break }
            idx = line.index(after: idx)
        }
        return String(line[idx...])
    }

    /// 读回来时去掉正文行前面的反斜杠
    static func unescapeLine(_ t: String) -> String {
        if t.hasPrefix("\\"), isBlockStart(String(t.dropFirst())) { return String(t.dropFirst()) }
        return t
    }

    public static func blocks(from markdown: String) -> [NoteBlock] {
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        let unit = indentUnit(lines)
        var out: [NoteBlock] = []
        var toggles: [Int] = []
        // 块前面那行注释写的属性，给紧跟着的下一个块
        var pendingColor: NoteBlockColor?
        var pendingNoHeader = false
        func add(_ block: NoteBlock) {
            var b = block
            if let pendingColor { b.color = pendingColor }
            pendingColor = nil
            pendingNoHeader = false
            out.append(b)
        }
        var i = 0

        while i < lines.count {
            let raw = lines[i]
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { i += 1; continue }
            let spaces = leadingSpaces(raw)
            let minIndent = toggles.last.map { $0 + 1 } ?? 0
            let indent = max(spaces / unit, minIndent)

            // 块的属性：<!-- color: red -->、<!-- table: no-header -->
            if t.hasPrefix("<!--"), let m = match(attributeRE, t) {
                let value = (m[2] ?? "").lowercased()
                if (m[1] ?? "").lowercased() == "color" {
                    pendingColor = NoteBlockColor(rawValue: value)
                } else {
                    pendingNoHeader = value == "no-header"
                }
                i += 1
                continue
            }
            // 折叠块
            if t.lowercased().hasPrefix("</details") {
                if !toggles.isEmpty { toggles.removeLast() }
                i += 1
                continue
            }
            if t.lowercased().hasPrefix("<details") {
                var title = match(summaryRE, t)?[1].flatMap { $0 }
                i += 1
                if title == nil, i < lines.count {
                    let next = lines[i].trimmingCharacters(in: .whitespaces)
                    if let s = match(summaryRE, next) {
                        title = s[1] ?? ""
                        i += 1
                    }
                }
                let collapsed = !t.lowercased().contains("open")
                if let title, let h = match(summaryHeadingRE, title) {
                    // 折叠标题：<summary><h2>…</h2></summary>
                    let level = Int(h[1] ?? "") ?? 1
                    let kind: NoteBlockKind = level == 1 ? .heading1 : level == 2 ? .heading2 : .heading3
                    add(NoteBlock(kind: kind, text: unescapeHTML(h[2] ?? ""), indent: indent, collapsed: collapsed, toggleable: true))
                } else {
                    add(NoteBlock(kind: .toggle, text: unescapeHTML(title ?? ""), indent: indent, collapsed: collapsed))
                }
                toggles.append(indent)
                continue
            }
            // 提示框
            if t.lowercased().hasPrefix("<aside") {
                var content: [String] = []
                let inline = t.replacingOccurrences(of: "<aside>", with: "", options: .caseInsensitive)
                var closedInline = false
                if inline.lowercased().contains("</aside>") {
                    content.append(inline.replacingOccurrences(of: "</aside>", with: "", options: .caseInsensitive))
                    closedInline = true
                } else if !inline.trimmingCharacters(in: .whitespaces).isEmpty {
                    content.append(inline)
                }
                i += 1
                while !closedInline, i < lines.count {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("</aside") { i += 1; break }
                    content.append(dedent(l, spaces))
                    i += 1
                }
                while content.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { content.removeFirst() }
                while content.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { content.removeLast() }
                var text = content.joined(separator: "\n")
                var icon = "💡"
                if let first = text.first, first.isEmojiIcon {
                    icon = String(first)
                    text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                add(NoteBlock(kind: .callout, text: text, indent: indent, extra: icon))
                continue
            }
            // 代码
            if t.hasPrefix("```") {
                let fence = String(t.prefix { $0 == "`" })
                let lang = String(t.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                var code: [String] = []
                i += 1
                while i < lines.count {
                    let l = lines[i]
                    if l.trimmingCharacters(in: .whitespaces) == fence { i += 1; break }
                    code.append(dedent(l, spaces))
                    i += 1
                }
                add(NoteBlock(kind: .code, text: code.joined(separator: "\n"), indent: indent, extra: lang))
                continue
            }
            if match(dividerRE, t) != nil {
                add(NoteBlock(kind: .divider, indent: indent))
                i += 1
                continue
            }
            if let m = match(headingRE, t) {
                let level = m[1]?.count ?? 1
                let kind: NoteBlockKind = level == 1 ? .heading1 : level == 2 ? .heading2 : .heading3
                add(NoteBlock(kind: kind, text: m[2] ?? "", indent: indent))
                i += 1
                continue
            }
            if t == "&nbsp;" {
                add(NoteBlock(kind: .paragraph, indent: indent))
                i += 1
                continue
            }
            if isTOC(t) {
                add(NoteBlock(kind: .toc, indent: indent))
                i += 1
                continue
            }
            if let m = match(imageRE, t) {
                add(NoteBlock(kind: .image, text: decodeLinkTarget(m[2] ?? ""), indent: indent, extra: m[1] ?? ""))
                i += 1
                continue
            }
            if let m = match(pageLinkRE, t) {
                add(NoteBlock(kind: .page, text: m[2] ?? "", indent: indent))
                i += 1
                continue
            }
            // 附件：[📎 名字](路径)；网址不算（那是普通链接）
            if let m = match(fileLinkRE, t), let target = m[2], !target.contains("://") {
                let path = decodeLinkTarget(target)
                let label = (m[1] ?? "").trimmingCharacters(in: .whitespaces)
                let extra = label.isEmpty || label == cleanFileLabel(NoteAttachment.name(path)) ? "" : label
                add(NoteBlock(kind: .file, text: path, indent: indent, extra: extra))
                i += 1
                continue
            }
            // 竖线表格：表头一行 + 分隔行，后面不空的行都是表格的行（直到空行或者别的块）
            if NoteTable.starts(lines, at: i), t.hasPrefix("|") || !isBlockStart(t) {
                var rows = [t, lines[i + 1].trimmingCharacters(in: .whitespaces)]
                i += 2
                while i < lines.count {
                    let lt = lines[i].trimmingCharacters(in: .whitespaces)
                    if lt.isEmpty || (!lt.hasPrefix("|") && isBlockStart(lt)) { break }
                    rows.append(lt)
                    i += 1
                }
                // 自己写的表格原样留着（再存一次一字不差）；别处来的整理成一样的写法
                var text = rows.joined(separator: "\n")
                let header = !pendingNoHeader
                if !isTidyTable(rows) { text = NoteTable(markdown: text, header: header).markdown }
                add(NoteBlock(kind: .table, text: text, indent: indent, extra: header ? "" : NoteTable.plainOption))
                continue
            }
            // 列表：后面缩进更深、又不是新块开头的行是这一项的续行
            var listKind: NoteBlockKind?
            var first = ""
            var checked = false
            if let m = match(todoRE, t) {
                listKind = .todo
                checked = (m[1] ?? " ") != " "
                first = m[2] ?? ""
            } else if let m = match(numberedRE, t) {
                listKind = .numbered
                first = m[1] ?? ""
            } else if let m = match(bulletRE, t) {
                listKind = .bullet
                first = m[1] ?? ""
            }
            if let listKind {
                var text = [first]
                i += 1
                while i < lines.count {
                    let l = lines[i]
                    let lt = l.trimmingCharacters(in: .whitespaces)
                    guard !lt.isEmpty, leadingSpaces(l) >= spaces + 2, !isBlockStart(lt), !NoteTable.starts(lines, at: i) else { break }
                    text.append(unescapeLine(lt))
                    i += 1
                }
                add(NoteBlock(kind: listKind, text: text.joined(separator: "\n"), indent: indent, checked: checked))
                continue
            }
            // 引用（GitHub 的 > [!NOTE] 写法当成提示框）
            if t.hasPrefix(">") {
                var quote: [String] = []
                while i < lines.count {
                    let lt = lines[i].trimmingCharacters(in: .whitespaces)
                    guard lt.hasPrefix(">") else { break }
                    var content = String(lt.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quote.append(content)
                    i += 1
                }
                if let m = match(alertRE, quote.first ?? "") {
                    let icons = ["NOTE": "ℹ️", "TIP": "💡", "IMPORTANT": "❗", "WARNING": "⚠️", "CAUTION": "🛑"]
                    var rest = [m[2] ?? ""] + quote.dropFirst()
                    while rest.first?.isEmpty == true { rest.removeFirst() }
                    add(NoteBlock(kind: .callout, text: rest.joined(separator: "\n"), indent: indent,
                                  extra: icons[(m[1] ?? "NOTE").uppercased()] ?? "💡"))
                } else {
                    add(NoteBlock(kind: .quote, text: quote.joined(separator: "\n"), indent: indent))
                }
                continue
            }
            // 正文：一直到空行、下一个块的开头或者表格的表头
            var para = [unescapeLine(t)]
            i += 1
            while i < lines.count {
                let lt = lines[i].trimmingCharacters(in: .whitespaces)
                guard !lt.isEmpty, !isBlockStart(lt), !NoteTable.starts(lines, at: i) else { break }
                para.append(unescapeLine(lt))
                i += 1
            }
            add(NoteBlock(kind: .paragraph, text: para.joined(separator: "\n"), indent: indent))
        }
        return out
    }
}

extension Character {
    /// 能当提示框图标的：一个 emoji（不算普通的数字、# 这种也带 emoji 属性的字符）
    var isEmojiIcon: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        if scalar.properties.isEmojiPresentation { return true }
        return scalar.properties.isEmoji && scalar.value > 0x238C
    }
}

// MARK: - 行内的 Markdown

/// 行内写法：**粗体**、*斜体*、`代码`、~~删除线~~、==高亮==、[文字](网址)。编辑器按它给字上样式，搜索、导出纯文本时把记号去掉
public enum NoteInline {
    public enum Style: Sendable { case bold, italic, code, strike, link, highlight }

    public struct Span: Equatable, Sendable {
        /// 整段（含记号）
        public var range: NSRange
        /// 记号本身（显示得淡一些）
        public var markers: [NSRange]
        /// 里面的字
        public var content: NSRange
        public var style: Style
        public var url: String?
    }

    private static let codeRE = try! NSRegularExpression(pattern: #"(`+)(.+?)\1"#)
    private static let boldRE = try! NSRegularExpression(pattern: #"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let italicRE = try! NSRegularExpression(pattern: #"(?<![*\w])([*_])(?=[^\s*_])(.+?)(?<=[^\s*_])\1(?![*\w])"#)
    private static let strikeRE = try! NSRegularExpression(pattern: #"~~(?=\S)(.+?)(?<=\S)~~"#)
    private static let highlightRE = try! NSRegularExpression(pattern: #"==(?=[^\s=])(.+?)(?<=[^\s=])=="#)
    private static let linkRE = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\(([^)\s]+)\)"#)

    /// 文字里的样式（按出现的先后）。代码里面的不再认别的样式
    public static func spans(in text: String) -> [Span] {
        let ns = text as NSString
        let all = NSRange(location: 0, length: ns.length)
        var out: [Span] = []
        var codeRanges: [NSRange] = []
        for m in codeRE.matches(in: text, range: all) {
            let fence = m.range(at: 1).length
            let r = m.range
            out.append(Span(range: r, markers: [NSRange(location: r.location, length: fence), NSRange(location: NSMaxRange(r) - fence, length: fence)],
                            content: m.range(at: 2), style: .code))
            codeRanges.append(r)
        }
        func insideCode(_ r: NSRange) -> Bool { codeRanges.contains { NSIntersectionRange($0, r).length > 0 } }
        for m in linkRE.matches(in: text, range: all) where !insideCode(m.range) {
            let r = m.range, label = m.range(at: 1)
            out.append(Span(range: r, markers: [NSRange(location: r.location, length: 1),
                                                NSRange(location: NSMaxRange(label), length: NSMaxRange(r) - NSMaxRange(label))],
                            content: label, style: .link, url: ns.substring(with: m.range(at: 2))))
        }
        for (re, style) in [(boldRE, Style.bold), (strikeRE, .strike), (highlightRE, .highlight), (italicRE, .italic)] {
            guard style != .highlight || text.contains("==") else { continue }
            for m in re.matches(in: text, range: all) where !insideCode(m.range) {
                let r = m.range
                let content = m.range(at: style == .strike || style == .highlight ? 1 : 2)
                let markerLength = content.location - r.location
                out.append(Span(range: r, markers: [NSRange(location: r.location, length: markerLength),
                                                    NSRange(location: NSMaxRange(content), length: NSMaxRange(r) - NSMaxRange(content))],
                                content: content, style: style))
            }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    /// 去掉记号的纯文字
    public static func plain(_ text: String) -> String {
        guard text.contains(where: { "*_`~[=".contains($0) }) else { return text }
        var s = text
        for (re, template) in [(linkRE, "$1"), (codeRE, "$2"), (boldRE, "$2"), (strikeRE, "$1"), (highlightRE, "$1"), (italicRE, "$2")] {
            s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }
        return s
    }

    /// 给选中的字加上 / 去掉一种样式的记号。返回新的文字和新的选中范围
    public static func toggle(_ style: Style, in text: String, selection: NSRange) -> (text: String, selection: NSRange) {
        let marker: String
        switch style {
        case .bold: marker = "**"
        case .italic: marker = "*"
        case .code: marker = "`"
        case .strike: marker = "~~"
        case .highlight: marker = "=="
        case .link: marker = ""
        }
        let ns = text as NSString
        let m = (marker as NSString).length
        let sel = NSIntersectionRange(selection, NSRange(location: 0, length: ns.length))
        if style == .link {
            let label = ns.substring(with: sel)
            let inserted = "[\(label)](https://)"
            let new = ns.replacingCharacters(in: sel, with: inserted)
            // 选中网址那一段，接着打字就是替换它
            return (new, NSRange(location: sel.location + (label as NSString).length + 3, length: 8))
        }
        // 选中的字两边已经有这个记号：去掉
        if sel.location >= m, NSMaxRange(sel) + m <= ns.length,
           ns.substring(with: NSRange(location: sel.location - m, length: m)) == marker,
           ns.substring(with: NSRange(location: NSMaxRange(sel), length: m)) == marker {
            var new = ns.replacingCharacters(in: NSRange(location: NSMaxRange(sel), length: m), with: "") as NSString
            new = new.replacingCharacters(in: NSRange(location: sel.location - m, length: m), with: "") as NSString
            return (new as String, NSRange(location: sel.location - m, length: sel.length))
        }
        // 选中的字本身带着记号：去掉
        let selected = ns.substring(with: sel)
        if sel.length >= 2 * m, selected.hasPrefix(marker), selected.hasSuffix(marker) {
            let inner = String(selected.dropFirst(marker.count).dropLast(marker.count))
            let new = ns.replacingCharacters(in: sel, with: inner)
            return (new, NSRange(location: sel.location, length: (inner as NSString).length))
        }
        let new = ns.replacingCharacters(in: sel, with: marker + selected + marker)
        return (new, NSRange(location: sel.location + m, length: sel.length))
    }
}
