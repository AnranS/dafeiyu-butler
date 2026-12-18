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
    /// 简单表格（不是数据库）：text 是 GitHub 的竖线表格（见 NoteTable），extra 是 “plain” 时第一行不当标题行
    case table
    /// 目录：列出这一页的标题
    case toc
    /// 附件：text 是文件的路径（assets/<页面>/<文件>），extra 是显示的名字
    case file

    /// 有一行可以编辑的字
    public var isText: Bool {
        switch self {
        case .divider, .image, .page, .table, .toc, .file: return false
        default: return true
        }
    }

    /// 列表（连着的几项之间不空行，按回车接着是同一种）
    public var isList: Bool { self == .bullet || self == .numbered || self == .todo }

    /// 一、二、三级标题（可以做成折叠标题）
    public var isHeading: Bool { self == .heading1 || self == .heading2 || self == .heading3 }

    /// 能设颜色（字的颜色、背景色）：有字的块（代码除外）、表格、目录
    public var supportsColor: Bool { (isText && self != .code) || self == .table || self == .toc }

    /// 标题是第几级（不是标题是 0）
    public var headingLevel: Int {
        switch self {
        case .heading1: return 1
        case .heading2: return 2
        case .heading3: return 3
        default: return 0
        }
    }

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
        case .table: return L("表格")
        case .toc: return L("目录")
        case .file: return L("文件")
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
        case .table: return "tablecells"
        case .toc: return "list.bullet.indent"
        case .file: return "paperclip"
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
        case .table: return ["table", "grid", "表格", "biaoge", "|"]  // l10n:keep 搜索关键词
        case .toc: return ["toc", "contents", "outline", "目录", "大纲", "mulu"]  // l10n:keep 搜索关键词
        case .file: return ["file", "attachment", "upload", "文件", "附件", "wenjian", "fujian"]  // l10n:keep 搜索关键词
        }
    }
}

/// 块的颜色：Notion 那九种颜色，用作文字颜色或者背景颜色。写进文件时是 “red” 或 “red_background”
public struct NoteBlockColor: Hashable, Sendable {
    public var color: NoteColor
    /// 背景色（不是字的颜色）
    public var background: Bool

    public init(_ color: NoteColor, background: Bool = false) {
        self.color = color
        self.background = background
    }

    public init?(rawValue: String) {
        let s = rawValue.trimmingCharacters(in: .whitespaces).lowercased()
        let bg = s.hasSuffix("_background")
        guard let c = NoteColor(rawValue: bg ? String(s.dropLast("_background".count)) : s) else { return nil }
        self.init(c, background: bg)
    }

    public var rawValue: String { background ? color.rawValue + "_background" : color.rawValue }
}

/// 一个块
public struct NoteBlock: Identifiable, Equatable, Sendable {
    /// 只在内存里用（编辑器认块、拖动、焦点），不写进文件
    public var id: String
    public var kind: NoteBlockKind
    /// 文字（行内用 Markdown 写法：**粗体**、*斜体*、`代码`、~~删除线~~、==高亮==、[链接](网址)、[页面](notes://id)）；
    /// 代码块是代码；图片、附件是文件的路径；子页面是页面的 id；表格是竖线表格
    public var text: String
    /// 缩进层级（0 是顶格）：列表的子项、折叠块里的内容
    public var indent: Int
    /// 待办是否勾上
    public var checked: Bool
    /// 代码块的语言、提示框的图标、图片的说明文字、附件显示的名字、表格的选项
    public var extra: String
    /// 折叠块（和折叠标题）是否收起
    public var collapsed: Bool
    /// 文字颜色或背景颜色（nil 是默认）
    public var color: NoteBlockColor?
    /// 标题做成了折叠标题：像折叠块一样能收起下面缩进更深的块
    public var toggleable: Bool

    public init(id: String = NoteBlock.newID(), kind: NoteBlockKind = .paragraph, text: String = "", indent: Int = 0,
                checked: Bool = false, extra: String = "", collapsed: Bool = false, color: NoteBlockColor? = nil,
                toggleable: Bool = false) {
        self.id = id
        self.kind = kind
        self.text = text
        self.indent = max(0, indent)
        self.checked = checked
        self.extra = extra
        self.collapsed = collapsed
        self.color = color
        self.toggleable = toggleable
    }

    public static func newID() -> String { NoteID.make(length: 10) }

    /// 比较内容（不比 id）：文件读出来再写回去是不是一样
    public func sameContent(as other: NoteBlock) -> Bool {
        kind == other.kind && text == other.text && indent == other.indent && checked == other.checked
            && extra == other.extra && collapsed == other.collapsed && color == other.color && toggleable == other.toggleable
    }

    /// 能收起下面的块：折叠块、折叠标题
    public var isCollapsible: Bool { kind == .toggle || (toggleable && kind.isHeading) }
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

    public init(id: String = NoteID.make(), title: String, icon: String? = nil, parent: String? = nil, kind: NotePageKind = .page,
                created: Date = Date(), updated: Date? = nil, order: Double = 0, favorite: Bool = false,
                props: [String: NoteValue]? = nil, schema: [NoteProperty]? = nil, views: [NoteView]? = nil) {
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
    }

    enum CodingKeys: String, CodingKey { case id, title, icon, parent, kind, created, updated, order, favorite, props, schema, views }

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

    /// 正文的纯文字（搜索、摘要用）。表格是各个格子里的字，附件是文件名
    public var plainText: String {
        blocks.compactMap { $0.plainText }.joined(separator: "\n")
    }
}
