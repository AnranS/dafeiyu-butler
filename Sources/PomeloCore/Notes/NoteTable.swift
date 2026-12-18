import Foundation

// 简单表格（表格块，不是数据库）。块的 text 就是 GitHub 的竖线表格，别的 Markdown 工具都认：
//
//     | 名字 | 说明 |
//     | --- | --- |
//     | a | 一行**粗体** |
//
// 第一行总是写成表头那一行（GitHub 的表格一定要有）；块的 extra 是 “plain” 时它在编辑器里不当标题行，
// 文件里在表格前面加一行 <!-- table: no-header -->（见 NoteMarkdown）。
// 格子里是行内的 Markdown；格子里的 | 写成 \|，换行写成 <br>。读的时候格子前后的空格去掉，行的格子数按表头那一行补齐 / 截掉。

public struct NoteTable: Equatable, Sendable {
    /// 每一行的格子（每行一样多）
    public var rows: [[String]]
    /// 第一行是标题行
    public var header: Bool

    /// 不当标题行的表格：块的 extra 写这个
    public static let plainOption = "plain"

    public init(rows: [[String]], header: Bool = true) {
        let width = max(1, rows.map(\.count).max() ?? 1)
        var r = rows.map { $0 + Array(repeating: "", count: width - $0.count) }
        if r.isEmpty { r = [Array(repeating: "", count: width)] }
        self.rows = r
        self.header = header
    }

    /// 新建的表格：3 列 3 行（第一行是标题行）
    public static func empty(columns: Int = 3, rows: Int = 3) -> NoteTable {
        NoteTable(rows: Array(repeating: Array(repeating: "", count: max(1, columns)), count: max(1, rows)))
    }

    public var columnCount: Int { rows.first?.count ?? 0 }
    public var rowCount: Int { rows.count }

    public subscript(row: Int, column: Int) -> String {
        get { rows.indices.contains(row) && rows[row].indices.contains(column) ? rows[row][column] : "" }
        set {
            guard rows.indices.contains(row), rows[row].indices.contains(column) else { return }
            rows[row][column] = newValue
        }
    }

    // MARK: 增删行列

    public mutating func insertRow(at index: Int) {
        rows.insert(Array(repeating: "", count: columnCount), at: min(max(0, index), rows.count))
    }

    public mutating func insertColumn(at index: Int) {
        let at = min(max(0, index), columnCount)
        for i in rows.indices { rows[i].insert("", at: at) }
    }

    /// 删一行（最后一行不删）
    public mutating func removeRow(at index: Int) {
        guard rows.count > 1, rows.indices.contains(index) else { return }
        rows.remove(at: index)
    }

    /// 删一列（最后一列不删）
    public mutating func removeColumn(at index: Int) {
        guard columnCount > 1, index >= 0, index < columnCount else { return }
        for i in rows.indices { rows[i].remove(at: index) }
    }

    // MARK: 竖线表格

    /// 写成竖线表格（不带缩进）。格子原样写（打字时格子末尾的空格不会被吃掉），读回来时才去掉前后空格
    public var markdown: String {
        var lines = rows.map { "| " + $0.map(Self.escapeCell).joined(separator: " | ") + " |" }
        lines.insert("|" + String(repeating: " --- |", count: max(1, columnCount)), at: min(1, lines.count))
        return lines.joined(separator: "\n")
    }

    /// 读块里存的竖线表格（宽松：认不出来的行当成一个格子）
    public init(markdown: String, header: Bool = true) {
        let lines = markdown.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var rows: [[String]] = []
        for (i, line) in lines.enumerated() {
            if i == 1, Self.isDelimiterRow(line) { continue }
            rows.append(Self.cells(line))
        }
        // 格子数以第一行为准
        let width = max(1, rows.first?.count ?? 1)
        self.init(rows: rows.map { Array($0.prefix(width)) + Array(repeating: "", count: max(0, width - $0.count)) }, header: header)
    }

    /// 从 lines[start] 开始是不是一张竖线表格：这一行有 |，下一行是 | --- | --- | 这样的分隔行（格子数一样）
    public static func starts(_ lines: [String], at start: Int) -> Bool {
        guard start >= 0, start + 1 < lines.count, lines[start].contains("|") else { return false }
        let head = lines[start].trimmingCharacters(in: .whitespaces)
        let delimiter = lines[start + 1].trimmingCharacters(in: .whitespaces)
        guard !head.hasPrefix("\\"), isDelimiterRow(delimiter) else { return false }
        return cells(head).count == cells(delimiter).count
    }

    /// 分隔行：| --- | :--: | ---: |（至少有一个 |）
    public static func isDelimiterRow(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("|"), t.contains("-") else { return false }
        let parts = cells(t)
        guard !parts.isEmpty else { return false }
        return parts.allSatisfy { p in
            var s = Substring(p)
            if s.hasPrefix(":") { s = s.dropFirst() }
            if s.hasSuffix(":") { s = s.dropLast() }
            return !s.isEmpty && s.allSatisfy { $0 == "-" }
        }
    }

    /// 一行拆成格子：没转义的 | 是分界；开头、结尾的 | 不算一格。格子去掉前后空格，\| 换回 |，<br> 换回换行
    public static func cells(_ line: String) -> [String] {
        var t = Substring(line.trimmingCharacters(in: .whitespaces))
        if t.hasPrefix("|") { t = t.dropFirst() }
        var out: [String] = []
        var current = ""
        var i = t.startIndex
        var closed = false
        while i < t.endIndex {
            let ch = t[i]
            let next = t.index(after: i)
            if ch == "\\", next < t.endIndex, t[next] == "|" {
                current.append("|")
                i = t.index(after: next)
                closed = false
                continue
            }
            if ch == "|" {
                out.append(current)
                current = ""
                closed = true
            } else {
                current.append(ch)
                closed = false
            }
            i = next
        }
        // 结尾没有 | 的最后一格
        if !closed || out.isEmpty { out.append(current) }
        return out.map { unescapeBreaks($0.trimmingCharacters(in: .whitespaces)) }
    }

    private static let breakRE = try! NSRegularExpression(pattern: #"<br\s*/?>"#, options: [.caseInsensitive])

    static func unescapeBreaks(_ s: String) -> String {
        guard s.contains("<") else { return s }
        return breakRE.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "\n")
    }

    /// 一格写进竖线表格：| 转义，换行写成 <br>
    static func escapeCell(_ s: String) -> String {
        s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\r\n", with: "<br>").replacingOccurrences(of: "\n", with: "<br>")
    }
}

extension NoteBlock {
    /// 表格块的内容（读：解析 text；写：换回竖线表格，extra 记标题行）
    public var table: NoteTable {
        get { NoteTable(markdown: text, header: extra != NoteTable.plainOption) }
        set {
            text = newValue.markdown
            extra = newValue.header ? "" : NoteTable.plainOption
        }
    }

    /// 搜索、摘要用的纯文字：有字的块去掉行内记号；表格是各个格子；附件是名字；别的没有
    public var plainText: String? {
        switch kind {
        case .table:
            return table.rows.map { $0.map { NoteInline.plain($0) }.joined(separator: " ") }.joined(separator: "\n")
        case .file:
            return fileName
        default:
            return kind.isText ? NoteInline.plain(text) : nil
        }
    }

    /// 附件显示的名字：extra 空着就是文件名
    public var fileName: String { extra.isEmpty ? NoteAttachment.name(text) : extra }
}
