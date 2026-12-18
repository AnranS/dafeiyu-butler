import Foundation

// 笔记：页面、块、数据库。
// 每个页面是本机的一个 Markdown 文件（格式见 NoteMarkdown）：开头的元数据（JSON 写的 front matter，YAML 也认）里是标题、图标、
// 上级页面、数据库的字段和视图、数据库里这一行的各个值；后面是正文，一个块一段。
// 编辑器里块是平铺的一列，嵌套用缩进层级表示（indent）：列表的子项、折叠块里的内容都是缩进更深的块。

/// 页面还是数据库
public enum NotePageKind: String, Codable, Sendable {
    case page, database
}

/// 块的种类
public enum NoteBlockKind: String, Codable, CaseIterable, Sendable {
    case paragraph, heading1, heading2, heading3, bullet, numbered, todo, toggle, quote, callout, code, divider, image
    /// 子页面 / 数据库的入口：text 是那个页面的 id
    case page

    /// 有一行可以编辑的字
    public var isText: Bool {
        switch self {
        case .divider, .image, .page: return false
        default: return true
        }
    }

    /// 列表（连着的几项之间不空行，按回车接着是同一种）
    public var isList: Bool { self == .bullet || self == .numbered || self == .todo }

    /// 斜杠菜单、转换菜单里的名字
    public var title: String {
        switch self {
        case .paragraph: return L("正文")
        case .heading1: return L("一级标题")
        case .heading2: return L("二级标题")
        case .heading3: return L("三级标题")
        case .bullet: return L("项目符号列表")
        case .numbered: return L("编号列表")
        case .todo: return L("待办")
        case .toggle: return L("折叠块")
        case .quote: return L("引用")
        case .callout: return L("提示框")
        case .code: return L("代码")
        case .divider: return L("分隔线")
        case .image: return L("图片")
        case .page: return L("子页面")
        }
    }

    public var symbol: String {
        switch self {
        case .paragraph: return "text.alignleft"
        case .heading1: return "textformat.size.larger"
        case .heading2: return "textformat.size"
        case .heading3: return "textformat.size.smaller"
        case .bullet: return "list.bullet"
        case .numbered: return "list.number"
        case .todo: return "checklist"
        case .toggle: return "chevron.right.square"
        case .quote: return "text.quote"
        case .callout: return "lightbulb"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .divider: return "minus"
        case .image: return "photo"
        case .page: return "doc.text"
        }
    }

    /// 斜杠菜单里能搜到它的词（中英文、Markdown 写法）
    public var keywords: [String] {
        switch self {
        case .paragraph: return ["text", "paragraph", "正文", "文本", "zhengwen"]  // l10n:keep 搜索关键词
        case .heading1: return ["h1", "heading", "title", "标题", "一级", "biaoti", "#"]  // l10n:keep 搜索关键词
        case .heading2: return ["h2", "heading", "标题", "二级", "biaoti", "##"]  // l10n:keep 搜索关键词
        case .heading3: return ["h3", "heading", "标题", "三级", "biaoti", "###"]  // l10n:keep 搜索关键词
        case .bullet: return ["bullet", "list", "ul", "列表", "无序", "liebiao", "-"]  // l10n:keep 搜索关键词
        case .numbered: return ["numbered", "list", "ol", "编号", "有序", "bianhao", "1."]  // l10n:keep 搜索关键词
        case .todo: return ["todo", "task", "check", "待办", "任务", "勾选", "daiban", "[]"]  // l10n:keep 搜索关键词
        case .toggle: return ["toggle", "collapse", "details", "折叠", "展开", "zhedie"]  // l10n:keep 搜索关键词
        case .quote: return ["quote", "引用", "yinyong", ">"]  // l10n:keep 搜索关键词
        case .callout: return ["callout", "note", "tip", "提示", "注意", "tishi"]  // l10n:keep 搜索关键词
        case .code: return ["code", "snippet", "代码", "daima", "```"]  // l10n:keep 搜索关键词
        case .divider: return ["divider", "line", "hr", "分隔", "分割线", "fenge", "---"]  // l10n:keep 搜索关键词
        case .image: return ["image", "picture", "photo", "图片", "图像", "tupian"]  // l10n:keep 搜索关键词
        case .page: return ["page", "subpage", "页面", "子页面", "yemian"]  // l10n:keep 搜索关键词
        }
    }
}

/// 一个块
public struct NoteBlock: Identifiable, Equatable, Sendable {
    /// 只在内存里用（编辑器认块、拖动、焦点），不写进文件
    public var id: String
    public var kind: NoteBlockKind
    /// 文字（行内用 Markdown 写法：**粗体**、*斜体*、`代码`、~~删除线~~、[链接](网址)）；
    /// 代码块是代码；图片是图片的路径；子页面是页面的 id
    public var text: String
    /// 缩进层级（0 是顶格）：列表的子项、折叠块里的内容
    public var indent: Int
    /// 待办是否勾上
    public var checked: Bool
    /// 代码块的语言、提示框的图标、图片的说明文字
    public var extra: String
    /// 折叠块是否收起
    public var collapsed: Bool

    public init(id: String = NoteBlock.newID(), kind: NoteBlockKind = .paragraph, text: String = "", indent: Int = 0,
                checked: Bool = false, extra: String = "", collapsed: Bool = false) {
        self.id = id
        self.kind = kind
        self.text = text
        self.indent = max(0, indent)
        self.checked = checked
        self.extra = extra
        self.collapsed = collapsed
    }

    public static func newID() -> String { NoteID.make(length: 10) }

    /// 比较内容（不比 id）：文件读出来再写回去是不是一样
    public func sameContent(as other: NoteBlock) -> Bool {
        kind == other.kind && text == other.text && indent == other.indent && checked == other.checked
            && extra == other.extra && collapsed == other.collapsed
    }
}

/// 短的随机 id：小写字母和数字（文件名里用、链接里用）
public enum NoteID {
    static let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789")

    public static func make(length: Int = 12) -> String {
        var g = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet[Int(g.next() % UInt64(alphabet.count))] })
    }

    /// 能不能当文件名用的 id（只有字母、数字、- 和 _）
    public static func isValid(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

// MARK: - 数据库

/// 数据库里的一个值。日期写成 “2026-12-17” 或 “2026-12-17T15:00”，单选存选项的 id，多选是选项 id 的列表
public enum NoteValue: Codable, Equatable, Sendable {
    case text(String)
    case number(Double)
    case bool(Bool)
    case list([String])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        if let n = try? c.decode(Double.self) { self = .number(n); return }
        if let s = try? c.decode(String.self) { self = .text(s); return }
        if let l = try? c.decode([String].self) { self = .list(l); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "unsupported note value")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .list(let l): try c.encode(l)
        }
    }

    public var text: String? { if case .text(let s) = self { return s } else { return nil } }
    public var number: Double? { if case .number(let n) = self { return n } else { return nil } }
    public var bool: Bool? { if case .bool(let b) = self { return b } else { return nil } }
    public var list: [String]? { if case .list(let l) = self { return l } else { return nil } }

    /// 空值（空字符串、空列表）
    public var isEmpty: Bool {
        switch self {
        case .text(let s): return s.trimmingCharacters(in: .whitespaces).isEmpty
        case .list(let l): return l.isEmpty
        case .number, .bool: return false
        }
    }
}

/// 字段的类型
public enum NotePropertyType: String, Codable, CaseIterable, Sendable {
    /// 每个数据库都有、只有一个：这一行的标题（就是行页面的标题）
    case title
    case text, number, select, multiSelect, date, checkbox, url

    public var title: String {
        switch self {
        case .title: return L("标题")
        case .text: return L("文本")
        case .number: return L("数字")
        case .select: return L("单选")
        case .multiSelect: return L("多选")
        case .date: return L("日期")
        case .checkbox: return L("勾选框")
        case .url: return L("网址")
        }
    }

    public var symbol: String {
        switch self {
        case .title: return "t.square"
        case .text: return "text.alignleft"
        case .number: return "number"
        case .select: return "chevron.down.circle"
        case .multiSelect: return "list.bullet.circle"
        case .date: return "calendar"
        case .checkbox: return "checkmark.square"
        case .url: return "link"
        }
    }

    /// 新建字段时能选的（标题不能再加一个）
    public static var addable: [NotePropertyType] { allCases.filter { $0 != .title } }
}

/// 选项的颜色（和 Notion 的九种一样多；界面上换成主题里对应的颜色）
public enum NoteColor: String, Codable, CaseIterable, Sendable {
    case gray, brown, orange, yellow, green, blue, purple, pink, red

    /// 新选项依次用的颜色
    public static func next(after used: [NoteColor]) -> NoteColor {
        let order: [NoteColor] = [.blue, .green, .orange, .purple, .pink, .yellow, .red, .brown, .gray]
        return order.first { !used.contains($0) } ?? order[used.count % order.count]
    }
}

public struct NoteSelectOption: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var color: NoteColor

    public init(id: String = NoteID.make(length: 6), name: String, color: NoteColor = .gray) {
        self.id = id
        self.name = name
        self.color = color
    }
}

/// 一个字段（一列）
public struct NoteProperty: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var type: NotePropertyType
    /// 单选 / 多选的选项
    public var options: [NoteSelectOption]

    public init(id: String = NoteID.make(length: 6), name: String, type: NotePropertyType, options: [NoteSelectOption] = []) {
        self.id = id
        self.name = name
        self.type = type
        self.options = options
    }

    enum CodingKeys: String, CodingKey { case id, name, type, options }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        type = (try? c.decodeIfPresent(NotePropertyType.self, forKey: .type)) ?? .text
        options = (try? c.decodeIfPresent([NoteSelectOption].self, forKey: .options)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        if !options.isEmpty { try c.encode(options, forKey: .options) }
    }

    public func option(_ id: String) -> NoteSelectOption? { options.first { $0.id == id } }
}

public struct NoteSort: Codable, Equatable, Sendable {
    public var prop: String
    public var ascending: Bool

    public init(prop: String, ascending: Bool = true) {
        self.prop = prop
        self.ascending = ascending
    }
}

/// 筛选的比较方式；能用哪几种看字段的类型（NoteDatabase.ops(for:)）
public enum NoteFilterOp: String, Codable, CaseIterable, Sendable {
    case contains, notContains, equals, notEquals, isEmpty, isNotEmpty, greater, less, checked, unchecked, before, after

    public var title: String {
        switch self {
        case .contains: return L("包含")
        case .notContains: return L("不包含")
        case .equals: return L("等于")
        case .notEquals: return L("不等于")
        case .isEmpty: return L("为空")
        case .isNotEmpty: return L("不为空")
        case .greater: return L("大于")
        case .less: return L("小于")
        case .checked: return L("已勾选")
        case .unchecked: return L("未勾选")
        case .before: return L("早于")
        case .after: return L("晚于")
        }
    }

    /// 不用填值的
    public var needsValue: Bool { ![.isEmpty, .isNotEmpty, .checked, .unchecked].contains(self) }
}

public struct NoteFilter: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var prop: String
    public var op: NoteFilterOp
    public var value: String

    public init(id: String = NoteID.make(length: 6), prop: String, op: NoteFilterOp, value: String = "") {
        self.id = id
        self.prop = prop
        self.op = op
        self.value = value
    }
}

public enum NoteViewType: String, Codable, CaseIterable, Sendable {
    case table, board

    public var title: String {
        switch self {
        case .table: return L("表格")
        case .board: return L("看板")
        }
    }

    public var symbol: String {
        switch self {
        case .table: return "tablecells"
        case .board: return "rectangle.split.3x1"
        }
    }
}

/// 数据库的一个视图（表格 / 看板），各自有自己的筛选、排序、隐藏的列
public struct NoteView: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var type: NoteViewType
    /// 看板按哪个单选字段分列
    public var groupBy: String?
    public var sorts: [NoteSort]
    public var filters: [NoteFilter]
    /// 这个视图里藏起来的字段
    public var hidden: [String]

    public init(id: String = NoteID.make(length: 6), name: String, type: NoteViewType, groupBy: String? = nil, sorts: [NoteSort] = [],
                filters: [NoteFilter] = [], hidden: [String] = []) {
        self.id = id
        self.name = name
        self.type = type
        self.groupBy = groupBy
        self.sorts = sorts
        self.filters = filters
        self.hidden = hidden
    }

    enum CodingKeys: String, CodingKey { case id, name, type, groupBy, sorts, filters, hidden }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = (try? c.decodeIfPresent(NoteViewType.self, forKey: .type)) ?? .table
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? type.title
        groupBy = try? c.decodeIfPresent(String.self, forKey: .groupBy)
        sorts = (try? c.decodeIfPresent([NoteSort].self, forKey: .sorts)) ?? []
        filters = (try? c.decodeIfPresent([NoteFilter].self, forKey: .filters)) ?? []
        hidden = (try? c.decodeIfPresent([String].self, forKey: .hidden)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        try c.encodeIfPresent(groupBy, forKey: .groupBy)
        if !sorts.isEmpty { try c.encode(sorts, forKey: .sorts) }
        if !filters.isEmpty { try c.encode(filters, forKey: .filters) }
        if !hidden.isEmpty { try c.encode(hidden, forKey: .hidden) }
    }
}

// MARK: - 页面

/// 页面的元数据（文件开头那一段）
public struct NoteMeta: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// 一个 emoji
    public var icon: String?
    /// 上级页面（或者所在的数据库）的 id；nil 是顶层
    public var parent: String?
    public var kind: NotePageKind
    public var created: Date
    public var updated: Date
    /// 同一个上级下面的先后
    public var order: Double
    /// 收藏（页面树最上面单独列）
    public var favorite: Bool
    /// 数据库里的一行：各个字段的值（标题不在这里，就是 title）
    public var props: [String: NoteValue]?
    /// 数据库：字段
    public var schema: [NoteProperty]?
    /// 数据库：视图
    public var views: [NoteView]?
    /// 封面：附件里的图片（assets/<页面>/<文件>）、渐变（gradient:1…）或纯色（color:blue）。见 NoteCover
    public var cover: String?
    /// 全宽：正文不限制在中间那一栏
    public var fullWidth: Bool

    public init(id: String = NoteID.make(), title: String, icon: String? = nil, parent: String? = nil, kind: NotePageKind = .page,
                created: Date = Date(), updated: Date? = nil, order: Double = 0, favorite: Bool = false,
                props: [String: NoteValue]? = nil, schema: [NoteProperty]? = nil, views: [NoteView]? = nil,
                cover: String? = nil, fullWidth: Bool = false) {
        self.id = id
        self.title = title
        self.icon = icon
        self.parent = parent
        self.kind = kind
        self.created = created
        self.updated = updated ?? created
        self.order = order
        self.favorite = favorite
        self.props = props
        self.schema = schema
        self.views = views
        self.cover = cover
        self.fullWidth = fullWidth
    }

    enum CodingKeys: String, CodingKey {
        case id, title, icon, parent, kind, created, updated, order, favorite, props, schema, views, cover, fullWidth
    }

    /// 宽松地读：手改过、别的工具写的文件，缺了的字段用默认值
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        icon = try? c.decodeIfPresent(String.self, forKey: .icon)
        parent = try? c.decodeIfPresent(String.self, forKey: .parent)
        kind = (try? c.decodeIfPresent(NotePageKind.self, forKey: .kind)) ?? .page
        let created = (try? c.decodeIfPresent(Date.self, forKey: .created)) ?? Date(timeIntervalSince1970: 0)
        self.created = created
        updated = (try? c.decodeIfPresent(Date.self, forKey: .updated)) ?? created
        order = (try? c.decodeIfPresent(Double.self, forKey: .order)) ?? 0
        favorite = (try? c.decodeIfPresent(Bool.self, forKey: .favorite)) ?? false
        props = try? c.decodeIfPresent([String: NoteValue].self, forKey: .props)
        schema = try? c.decodeIfPresent([NoteProperty].self, forKey: .schema)
        views = try? c.decodeIfPresent([NoteView].self, forKey: .views)
        cover = (try? c.decodeIfPresent(String.self, forKey: .cover)).flatMap { NoteCover.isValid($0) ? $0 : nil }
        fullWidth = (try? c.decodeIfPresent(Bool.self, forKey: .fullWidth)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encodeIfPresent(parent, forKey: .parent)
        try c.encode(kind, forKey: .kind)
        try c.encode(created, forKey: .created)
        try c.encode(updated, forKey: .updated)
        try c.encode(order, forKey: .order)
        if favorite { try c.encode(true, forKey: .favorite) }
        if let props, !props.isEmpty { try c.encode(props, forKey: .props) }
        try c.encodeIfPresent(schema, forKey: .schema)
        try c.encodeIfPresent(views, forKey: .views)
        try c.encodeIfPresent(cover, forKey: .cover)
        if fullWidth { try c.encode(true, forKey: .fullWidth) }
    }
}

/// 页面封面的几种写法
public enum NoteCover {
    /// 渐变的个数（gradient:1 … gradient:count）
    public static let gradientCount = 6

    public enum Kind: Equatable, Sendable {
        /// 附件里的图片：相对笔记文件夹的路径
        case image(String)
        case gradient(Int)
        case color(NoteColor)
    }

    public static func kind(_ cover: String) -> Kind? {
        if cover.hasPrefix("gradient:"), let n = Int(cover.dropFirst(9)), (1...gradientCount).contains(n) { return .gradient(n) }
        if cover.hasPrefix("color:"), let c = NoteColor(rawValue: String(cover.dropFirst(6))) { return .color(c) }
        // 图片只认笔记自己的附件文件夹里的（手改文件写了别处的路径也不去读）
        if cover.hasPrefix("assets/"), !cover.split(separator: "/").contains(".."), !cover.contains("\\") { return .image(cover) }
        return nil
    }

    public static func isValid(_ cover: String) -> Bool { kind(cover) != nil }

    /// 渐变的两头（CSS 颜色）：海蓝、薄荷、日落、薰衣草、晨光、夜空
    public static func gradient(_ n: Int) -> (String, String) {
        let all = [("#38bdf8", "#1e3a8a"), ("#6ee7b7", "#0ea5e9"), ("#fb923c", "#db2777"), ("#c4b5fd", "#6366f1"),
                   ("#fde68a", "#f472b6"), ("#1e293b", "#6d28d9")]
        return all[(max(1, min(n, all.count)) - 1)]
    }

    /// 纯色封面用的颜色（偏柔和，一整条铺满也不刺眼）
    public static func hex(_ color: NoteColor) -> String {
        switch color {
        case .gray: return "#9aa1ab"
        case .brown: return "#a47148"
        case .orange: return "#e8833a"
        case .yellow: return "#e9c46a"
        case .green: return "#52b788"
        case .blue: return "#4f8fd6"
        case .purple: return "#8e7cc3"
        case .pink: return "#e07aa5"
        case .red: return "#e05d5d"
        }
    }
}

/// 字数、阅读时间
public enum NoteText {
    /// 中日韩的字一个算一个，其他文字（英文、数字）按词算
    public static func counts(_ s: String) -> (cjk: Int, words: Int) {
        var cjk = 0, words = 0, inWord = false
        for u in s.unicodeScalars {
            let v = u.value
            let isCJK = (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0x20000...0x2EBEF).contains(v)
                || (0xF900...0xFAFF).contains(v) || (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v)
            if isCJK {
                cjk += 1
                inWord = false
            } else if CharacterSet.alphanumerics.contains(u) {
                if !inWord { words += 1 }
                inWord = true
            } else if inWord, u == "'" || u == "’" || u == "-" || u == "_" {
                continue  // don't、e-mail 算一个词
            } else {
                inWord = false
            }
        }
        return (cjk, words)
    }

    public static func wordCount(_ s: String) -> Int {
        let c = counts(s)
        return c.cjk + c.words
    }

    /// 大概几分钟读完：中文每分钟 400 字，英文每分钟 220 词；没有字是 0
    public static func readingMinutes(_ s: String) -> Int {
        let c = counts(s)
        guard c.cjk + c.words > 0 else { return 0 }
        return max(1, Int((Double(c.cjk) / 400 + Double(c.words) / 220).rounded(.up)))
    }
}

/// 一个页面：元数据 + 正文的块
public struct NotePage: Identifiable, Equatable, Sendable {
    public var meta: NoteMeta
    public var blocks: [NoteBlock]

    public init(meta: NoteMeta, blocks: [NoteBlock] = []) {
        self.meta = meta
        self.blocks = blocks
    }

    public var id: String { meta.id }
    public var isDatabase: Bool { meta.kind == .database }

    /// 显示的标题（空的写“无标题”）
    public var displayTitle: String {
        let t = meta.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? L("无标题") : t
    }

    /// 内容一样（块的 id 不算）
    public func sameContent(as other: NotePage) -> Bool {
        meta == other.meta && blocks.count == other.blocks.count && zip(blocks, other.blocks).allSatisfy { $0.sameContent(as: $1) }
    }

    /// 正文的纯文字（搜索、摘要用）
    public var plainText: String {
        blocks.filter { $0.kind.isText }.map { NoteInline.plain($0.text) }.joined(separator: "\n")
    }
}
