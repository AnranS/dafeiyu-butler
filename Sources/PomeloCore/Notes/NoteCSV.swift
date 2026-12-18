import Foundation

/// CSV（RFC 4180）的读写，和数据库 ⇄ CSV。
/// 导入时每一列的类型是猜的（inferType）；导出时每一格写显示出来的文字（NoteDatabase.display），表头是字段名，标题在最前
public enum NoteCSV {
    // MARK: 读

    /// 解析 CSV：引号里可以有逗号、换行，"" 是一个引号；开头的 BOM 去掉；CRLF、LF、单独的 CR 都算换行。完全空的行跳过
    public static func parse(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false       // 在引号里
        var fieldStart = true    // 这一格还没读到字
        var pending = false      // 这一行读到了东西（文件最后没换行时也要收下）
        // 按 Unicode 标量读：按 Character 读的话 "\r\n" 是一个字符，引号后面跟着组合符号时也会粘在一起
        var it = text.unicodeScalars.makeIterator()
        var next = it.next()
        if next == "\u{FEFF}" { next = it.next() }

        func endField() {
            record.append(String(field))
            field = String.UnicodeScalarView()
            fieldStart = true
        }
        func endRecord() {
            endField()
            if record.count > 1 || !record[0].isEmpty { records.append(record) }
            record = []
            pending = false
        }
        while let c = next {
            next = it.next()
            pending = true
            if quoted {
                if c == "\"" {
                    if next == "\"" {
                        field.append("\"")
                        next = it.next()
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(c)
                }
                continue
            }
            switch c {
            case "\"" where fieldStart:
                quoted = true
                fieldStart = false
            case ",":
                endField()
            case "\r", "\n":
                if c == "\r", next == "\n" { next = it.next() }
                endRecord()
            default:
                // 不规范的写法（格子中间的引号、引号后面还有字）照原样收下
                field.append(c)
                fieldStart = false
            }
        }
        if pending { endRecord() }
        return records
    }

    /// 读文本文件的内容：UTF-8（可以带 BOM）、带 BOM 的 UTF-16；都不是的话试 GB18030（中文 Windows 上的老软件存的）。
    /// 有 NUL 字节的（二进制文件）返回 nil
    public static func text(from data: Data) -> String? {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(data: data.dropFirst(3), encoding: .utf8) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return String(data: data, encoding: .utf16).map { $0.hasPrefix("\u{FEFF}") ? String($0.dropFirst()) : $0 }
        }
        if data.contains(0) { return nil }
        if let s = String(data: data, encoding: .utf8) { return s }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        return String(data: data, encoding: gb18030)
    }

    // MARK: 写

    /// 一格：有逗号、引号、换行，或者前后有空格的加上引号（里面的引号写两个）
    public static func escape(_ field: String) -> String {
        let special = field.unicodeScalars.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }
        guard special || field.hasPrefix(" ") || field.hasSuffix(" ") else { return field }
        return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// 写成 CSV（每行后面是 CRLF，和 RFC 4180 一样）
    public static func write(_ records: [[String]]) -> String {
        records.map { $0.map(escape).joined(separator: ",") + "\r\n" }.joined()
    }

    /// 数据库导出成 CSV：表头是字段名（标题在最前），每一格是显示出来的文字（关联写那些行的标题，公式、汇总写算出来的）
    public static func csv(database: NotePage, rows: [NotePage], in ctx: NoteDatabaseContext) -> String {
        let schema = NoteDatabase.normalized(database.meta.schema)
        let ordered = schema.filter { $0.type == .title } + schema.filter { $0.type != .title }
        var records = [ordered.map(\.name)]
        for row in rows {
            records.append(ordered.map { p in NoteDatabase.display(row, p, in: ctx) ?? "" })
        }
        return write(records)
    }

    // MARK: 猜类型

    /// 一列的值猜是什么类型（空的格子不算）：
    /// 都是 是/否 → 勾选框；都是数字 → 数字；都像日期 → 日期；都是 http(s) 网址 → 网址；
    /// 有“, ”分开的几项、而且有的项重复出现 → 多选；不超过 12 种、有重复、没有逗号 → 单选；别的是文本
    public static func inferType(_ values: [String]) -> NotePropertyType {
        let vs = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !vs.isEmpty else { return .text }
        if vs.allSatisfy({ bool($0) != nil }) { return .checkbox }
        if vs.allSatisfy({ number($0) != nil }) { return .number }
        if vs.allSatisfy({ date($0) != nil }) { return .date }
        if vs.allSatisfy(isURL) { return .url }
        if vs.contains(where: { $0.contains(", ") }) { return looksLikeTags(vs) ? .multiSelect : .text }
        let distinct = Set(vs)
        if distinct.count <= 12, distinct.count < vs.count,
           !vs.contains(where: { $0.contains(",") || $0.contains("\n") || $0.count > 100 }) {
            return .select
        }
        return .text
    }

    /// 像标签：拆开以后每项都不长，而且有的项不止出现一次
    static func looksLikeTags(_ values: [String]) -> Bool {
        var counts: [String: Int] = [:]
        for v in values {
            for item in items(v) {
                guard item.count <= 50, !item.contains("\n") else { return false }
                counts[item, default: 0] += 1
            }
        }
        return counts.count <= 50 && counts.values.contains { $0 > 1 }
    }

    /// 多选的一格：逗号分开的几项（Notion 的选项名里不能有逗号）
    public static func items(_ s: String) -> [String] {
        s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// 是 / 否：Yes、No、true、false、是、否（不分大小写）；别的返回 nil
    public static func bool(_ s: String) -> Bool? {
        switch s.trimmingCharacters(in: .whitespaces).lowercased() {
        case "yes", "true", "是": return true  // l10n:keep 识别的写法
        case "no", "false", "否": return false  // l10n:keep 识别的写法
        default: return nil
        }
    }

    private static let numberRE = try! NSRegularExpression(pattern: #"^[-+]?(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)?(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?$"#)

    /// 数字：123、-4.5、1,234.5、1e3。前面补了零的（007，多半是编号）不算
    public static func number(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.contains(where: { $0.isASCII && $0.isNumber }), captures(numberRE, t) != nil else { return nil }
        let digits = t.drop { $0 == "-" || $0 == "+" }
        if digits.count > 1, digits.first == "0", digits.dropFirst().first?.isNumber == true { return nil }
        guard let n = Double(t.replacingOccurrences(of: ",", with: "")), n.isFinite else { return nil }
        return n
    }

    /// http(s) 网址（中间没有空白）
    public static func isURL(_ s: String) -> Bool {
        let t = s.lowercased()
        return (t.hasPrefix("http://") || t.hasPrefix("https://")) && t.count > 8 && !s.contains(where: \.isWhitespace)
    }

    // MARK: 日期

    private static let isoDateRE = try! NSRegularExpression(
        pattern: #"^([0-9]{4})[-/.]([0-9]{1,2})[-/.]([0-9]{1,2})(?:[T ]([0-9]{1,2}):([0-9]{2})(?::[0-9]{2}(?:\.[0-9]+)?)?\s*(?:Z|[+-][0-9]{2}:?[0-9]{2})?)?$"#)
    // l10n:keep 识别的写法
    private static let chineseDateRE = try! NSRegularExpression(pattern: #"^([0-9]{4})年([0-9]{1,2})月([0-9]{1,2})日(?:\s*([0-9]{1,2})[:：]([0-9]{2}))?$"#)
    private static let monthFirstRE = try! NSRegularExpression(
        pattern: #"^([A-Za-z]{3,9})\.?\s+([0-9]{1,2})(?:st|nd|rd|th)?,?\s+([0-9]{4})(?:,?\s+(?:at\s+)?([0-9]{1,2}):([0-9]{2})\s*([AaPp]\.?[Mm]\.?)?)?$"#)
    private static let dayFirstRE = try! NSRegularExpression(
        pattern: #"^([0-9]{1,2})\s+([A-Za-z]{3,9})\.?,?\s+([0-9]{4})(?:,?\s+([0-9]{1,2}):([0-9]{2})\s*([AaPp]\.?[Mm]\.?)?)?$"#)
    private static let slashDateRE = try! NSRegularExpression(
        pattern: #"^([0-9]{1,2})/([0-9]{1,2})/([0-9]{4})(?:\s+([0-9]{1,2}):([0-9]{2})\s*([AaPp]\.?[Mm]\.?)?)?$"#)
    private static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
                                     "october", "november", "december"]

    /// 像日期的写法 → 存的写法（“2026-12-17” 或 “2026-12-17T15:00”）；不像日期返回 nil。
    /// 认 2026-12-17、2026/12/17、2026-12-17 15:00、2026年12月17日、Notion 的 December 17, 2026 和 December 17, 2026 3:00 PM、
    /// 12/17/2026（第一个数大于 12 时当成 17/12/2026）；Notion 的日期范围（… → …）取开始那天
    public static func date(_ s: String) -> String? {
        var t = s.trimmingCharacters(in: .whitespaces)
        if let r = t.range(of: "→") { t = String(t[..<r.lowerBound]).trimmingCharacters(in: .whitespaces) }
        guard t.count >= 6, t.count <= 40 else { return nil }
        func int(_ s: String?) -> Int { s.flatMap { Int($0) } ?? -1 }
        var y = 0, mo = 0, d = 0
        // 时间那几组：第 4、5 组是时、分，第 6 组是 AM / PM（ISO 和中文的写法没有）
        var timeGroups: [String?] = []
        if let g = captures(isoDateRE, t) ?? captures(chineseDateRE, t) {
            y = int(g[1]); mo = int(g[2]); d = int(g[3])
            timeGroups = g
        } else if let g = captures(monthFirstRE, t), let m = month(g[1] ?? "") {
            y = int(g[3]); mo = m; d = int(g[2])
            timeGroups = g
        } else if let g = captures(dayFirstRE, t), let m = month(g[2] ?? "") {
            y = int(g[3]); mo = m; d = int(g[1])
            timeGroups = g
        } else if let g = captures(slashDateRE, t) {
            var a = int(g[1]), b = int(g[2])
            if a > 12 { swap(&a, &b) }
            y = int(g[3]); mo = a; d = b
            timeGroups = g
        } else {
            return nil
        }
        let hour: Int? = timeGroups.count > 5 && timeGroups[4] != nil ? int(timeGroups[4]) : nil
        let minute = timeGroups.count > 5 ? int(timeGroups[5]) : 0
        let meridiem = timeGroups.count > 6 ? timeGroups[6] : nil
        let comps = DateComponents(calendar: Calendar(identifier: .gregorian), year: y, month: mo, day: d)
        guard (1000...9999).contains(y), comps.isValidDate else { return nil }
        var out = String(format: "%04ld-%02ld-%02ld", y, mo, d)
        if var h = hour {
            if let m = meridiem?.lowercased() {
                guard (1...12).contains(h) else { return nil }
                h = h % 12 + (m.hasPrefix("p") ? 12 : 0)
            }
            guard (0...23).contains(h), (0...59).contains(minute) else { return nil }
            out += String(format: "T%02ld:%02ld", h, minute)
        }
        return out
    }

    /// 英文月份（全称、缩写都行）→ 1…12
    static func month(_ name: String) -> Int? {
        let n = name.lowercased()
        guard n.count >= 3 else { return nil }
        if n == "sept" { return 9 }
        return monthNames.firstIndex { $0.hasPrefix(n) }.map { $0 + 1 }
    }

    static func captures(_ re: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    // MARK: 表格 → 数据库

    /// 一行：标题和各个字段的值（字段 id → 值）
    public struct Row: Equatable, Sendable {
        public var title: String
        public var props: [String: NoteValue]

        public init(title: String, props: [String: NoteValue] = [:]) {
            self.title = title
            self.props = props
        }
    }

    /// 一张表变成的数据库：字段（标题在最前）和每一行
    public struct Table: Equatable, Sendable {
        public var schema: [NoteProperty]
        public var rows: [Row]
    }

    /// 标题列认的列名
    static let titleColumnNames: Set<String> = ["name", "名称", "title", "标题"]  // l10n:keep 识别的列名

    /// CSV 的表格（第一行是表头）→ 数据库的字段和每一行的值。
    /// 标题列：叫 Name / 名称 / Title / 标题 的那一列，没有就是第一列，放到字段的最前面。别的列的类型用 inferType 猜，
    /// 单选、多选的选项按出现的先后建，颜色依次换
    public static func table(_ records: [[String]]) -> Table {
        guard let header = records.first else { return Table(schema: NoteDatabase.normalized(nil), rows: []) }
        let body = Array(records.dropFirst())
        let width = max(header.count, body.map(\.count).max() ?? 0)
        let names: [String] = (0..<width).map { i in
            let n = i < header.count ? header[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            return n.isEmpty ? L("第 \(i + 1) 列") : n
        }
        let titleColumn = names.firstIndex { titleColumnNames.contains($0.lowercased()) } ?? 0
        func cell(_ record: [String], _ i: Int) -> String { i < record.count ? record[i] : "" }
        var columns: [(index: Int, prop: NoteProperty)] = []
        for i in 0..<width where i != titleColumn {
            columns.append((i, NoteProperty(name: names[i], type: inferType(body.map { cell($0, i) }))))
        }
        var rows: [Row] = []
        for record in body {
            var props: [String: NoteValue] = [:]
            for k in columns.indices {
                if let v = value(cell(record, columns[k].index), for: &columns[k].prop) { props[columns[k].prop.id] = v }
            }
            rows.append(Row(title: cell(record, titleColumn).trimmingCharacters(in: .whitespacesAndNewlines), props: props))
        }
        let schema = [NoteProperty(id: "title", name: names[titleColumn], type: .title)] + columns.map(\.prop)
        return Table(schema: schema, rows: rows)
    }

    /// 一格的文字 → 这个字段的值（空的、对不上类型的返回 nil）。单选、多选、状态里还没有的选项加进字段（颜色依次换）。
    /// 自动算的字段（公式、汇总、关联、创建 / 编辑时间）不收
    public static func value(_ raw: String, for prop: inout NoteProperty) -> NoteValue? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        switch prop.type {
        case .title, .text, .url, .email, .phone: return .text(t)
        case .number: return number(t).map { .number($0) }
        case .uniqueID: return (number(t) ?? NoteDatabase.trailingNumber(t)).map { .number($0) }
        case .checkbox: return bool(t).map { .bool($0) }
        case .date: return date(t).map { .text($0) }
        case .relation, .rollup, .formula, .createdTime, .editedTime: return nil
        case .select, .status: return .text(option(t, in: &prop))
        case .multiSelect:
            var ids: [String] = []
            for item in items(t) {
                let id = option(item, in: &prop)
                if !ids.contains(id) { ids.append(id) }
            }
            return ids.isEmpty ? nil : .list(ids)
        }
    }

    /// 选项的 id（按名字找，没有就新建一个，用还没用过的颜色）
    static func option(_ name: String, in prop: inout NoteProperty) -> String {
        if let o = prop.options.first(where: { $0.name == name }) { return o.id }
        var id = NoteID.make(length: 6)
        while prop.options.contains(where: { $0.id == id }) { id = NoteID.make(length: 6) }
        prop.options.append(NoteSelectOption(id: id, name: name, color: NoteColor.next(after: prop.options.map(\.color))))
        return id
    }
}
