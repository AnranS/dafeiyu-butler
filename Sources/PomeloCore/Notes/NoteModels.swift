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

/// 字段的类型（原始值写进文件里，不能改名）
public enum NotePropertyType: String, Codable, CaseIterable, Sendable {
    /// 每个数据库都有、只有一个：这一行的标题（就是行页面的标题）
    case title
    case text, number, select, multiSelect, date, checkbox, url
    /// 状态：和单选一样，只是每个选项属于一组（未开始 / 进行中 / 已完成）
    case status
    case email, phone
    /// 关联：连到另一个（或同一个）数据库里的行；值是那些行的 id
    case relation
    /// 汇总：顺着一个关联字段，把那边某个字段的值算一下（计数、求和、最早……）
    case rollup
    /// 公式：按表达式现算（见 NoteFormula）
    case formula
    /// 创建时间、最后编辑时间：就是这一行页面的 created / updated
    case createdTime, editedTime
    /// 编号：新行自动编下一个号（可以带前缀，TASK-12）
    case uniqueID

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
        case .status: return L("状态")
        case .email: return L("邮箱")
        case .phone: return L("电话")
        case .relation: return L("关联")
        case .rollup: return L("汇总")
        case .formula: return L("公式")
        case .createdTime: return L("创建时间")
        case .editedTime: return L("最后编辑时间")
        case .uniqueID: return L("编号")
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
        case .status: return "circle.dashed.inset.filled"
        case .email: return "at"
        case .phone: return "phone"
        case .relation: return "arrow.up.right"
        case .rollup: return "arrow.triangle.merge"
        case .formula: return "function"
        case .createdTime: return "clock"
        case .editedTime: return "clock.arrow.circlepath"
        case .uniqueID: return "number.square"
        }
    }

    /// 新建字段时能选的（标题不能再加一个），按常用的先后
    public static var addable: [NotePropertyType] {
        [.text, .number, .select, .multiSelect, .status, .date, .checkbox, .url, .email, .phone, .relation, .rollup, .formula,
         .createdTime, .editedTime, .uniqueID]
    }

    /// 自动算出来、不能手填的（公式、汇总、创建 / 编辑时间、编号）
    public var isReadOnly: Bool {
        switch self {
        case .rollup, .formula, .createdTime, .editedTime, .uniqueID: return true
        default: return false
        }
    }

    /// 有选项的（单选、多选、状态）
    public var hasOptions: Bool { self == .select || self == .multiSelect || self == .status }

    /// 当日期用的（筛选、排序、日历）
    public var isDateLike: Bool { self == .date || self == .createdTime || self == .editedTime }

    /// 像一行文字的（筛选、排序按文字）
    public var isTextLike: Bool { self == .title || self == .text || self == .url || self == .email || self == .phone }
}

/// 状态字段的选项分成的三组（和 Notion 的 To-do / In progress / Complete 一样）
public enum NoteStatusGroup: String, Codable, CaseIterable, Sendable {
    case todo, inProgress, complete

    public var title: String {
        switch self {
        case .todo: return L("未开始")
        case .inProgress: return L("进行中")
        case .complete: return L("已完成")
        }
    }
}

/// 数字怎么显示（存的还是原来的数）
public enum NoteNumberFormat: String, Codable, CaseIterable, Sendable {
    case plain, thousands, percent, yuan, dollar

    public var title: String {
        switch self {
        case .plain: return L("数字")
        case .thousands: return L("千分位")
        case .percent: return L("百分比")
        case .yuan: return L("人民币 ¥")
        case .dollar: return L("美元 $")
        }
    }
}

/// 汇总怎么算
public enum NoteRollupFunction: String, Codable, CaseIterable, Sendable {
    case showOriginal, countAll, countValues, countUnique, sum, average, median, min, max, range, checked, percentChecked,
         earliest, latest

    public var title: String {
        switch self {
        case .showOriginal: return L("显示原值")
        case .countAll: return L("计数")
        case .countValues: return L("有值的个数")
        case .countUnique: return L("不同值的个数")
        case .sum: return L("求和")
        case .average: return L("平均")
        case .median: return L("中位数")
        case .min: return L("最小")
        case .max: return L("最大")
        case .range: return L("范围")
        case .checked: return L("勾选的个数")
        case .percentChecked: return L("勾选的占比")
        case .earliest: return L("最早")
        case .latest: return L("最晚")
        }
    }

    /// 算出来是数字的
    public var isNumeric: Bool {
        switch self {
        case .showOriginal, .earliest, .latest: return false
        default: return true
        }
    }

    /// 算出来是日期的
    public var isDate: Bool { self == .earliest || self == .latest }
}

/// 汇总的设置：顺着本数据库的哪个关联字段，看那边的哪个字段，怎么算
public struct NoteRollup: Codable, Equatable, Sendable {
    /// 本数据库里关联字段的 id
    public var relation: String
    /// 关联的数据库里那个字段的 id（标题是 "title"）
    public var target: String
    public var function: NoteRollupFunction

    public init(relation: String = "", target: String = "", function: NoteRollupFunction = .showOriginal) {
        self.relation = relation
        self.target = target
        self.function = function
    }

    enum CodingKeys: String, CodingKey { case relation, target, function }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        relation = (try? c.decodeIfPresent(String.self, forKey: .relation)) ?? ""
        target = (try? c.decodeIfPresent(String.self, forKey: .target)) ?? ""
        function = (try? c.decodeIfPresent(NoteRollupFunction.self, forKey: .function)) ?? .showOriginal
    }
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
    /// 状态字段的选项属于哪一组（别的字段没有；没写的当“未开始”）
    public var group: NoteStatusGroup?

    public init(id: String = NoteID.make(length: 6), name: String, color: NoteColor = .gray, group: NoteStatusGroup? = nil) {
        self.id = id
        self.name = name
        self.color = color
        self.group = group
    }

    enum CodingKeys: String, CodingKey { case id, name, color, group }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        color = (try? c.decodeIfPresent(NoteColor.self, forKey: .color)) ?? .gray
        group = try? c.decodeIfPresent(NoteStatusGroup.self, forKey: .group)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(color, forKey: .color)
        try c.encodeIfPresent(group, forKey: .group)
    }

    /// 状态的组（没写的当“未开始”）
    public var statusGroup: NoteStatusGroup { group ?? .todo }
}

/// 一个字段（一列）
public struct NoteProperty: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var type: NotePropertyType
    /// 单选 / 多选 / 状态的选项
    public var options: [NoteSelectOption]
    /// 关联：连到哪个数据库（它的 id）
    public var target: String?
    /// 汇总：怎么算
    public var rollup: NoteRollup?
    /// 公式的表达式
    public var formula: String?
    /// 编号的前缀（TASK → TASK-12）
    public var prefix: String?
    /// 数字（以及算出数字的公式、汇总）怎么显示；nil 是普通数字
    public var format: NoteNumberFormat?

    public init(id: String = NoteID.make(length: 6), name: String, type: NotePropertyType, options: [NoteSelectOption] = [],
                target: String? = nil, rollup: NoteRollup? = nil, formula: String? = nil, prefix: String? = nil,
                format: NoteNumberFormat? = nil) {
        self.id = id
        self.name = name
        self.type = type
        self.options = options
        self.target = target
        self.rollup = rollup
        self.formula = formula
        self.prefix = prefix
        self.format = format
    }

    enum CodingKeys: String, CodingKey { case id, name, type, options, target, rollup, formula, prefix, format }

    /// 宽松地读：新加的设置都可以没有；不认识的类型当文本（新版本写的文件、手改过的）
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        type = (try? c.decodeIfPresent(NotePropertyType.self, forKey: .type)) ?? .text
        options = (try? c.decodeIfPresent([NoteSelectOption].self, forKey: .options)) ?? []
        target = try? c.decodeIfPresent(String.self, forKey: .target)
        rollup = try? c.decodeIfPresent(NoteRollup.self, forKey: .rollup)
        formula = try? c.decodeIfPresent(String.self, forKey: .formula)
        prefix = try? c.decodeIfPresent(String.self, forKey: .prefix)
        format = try? c.decodeIfPresent(NoteNumberFormat.self, forKey: .format)
    }

    /// 只写有内容的设置：没用到新功能的字段写出来和以前一模一样
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(type, forKey: .type)
        if !options.isEmpty { try c.encode(options, forKey: .options) }
        if let target, !target.isEmpty { try c.encode(target, forKey: .target) }
        try c.encodeIfPresent(rollup, forKey: .rollup)
        if let formula, !formula.isEmpty { try c.encode(formula, forKey: .formula) }
        if let prefix, !prefix.isEmpty { try c.encode(prefix, forKey: .prefix) }
        if let format, format != .plain { try c.encode(format, forKey: .format) }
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
    case table, board, list, gallery, calendar

    public var title: String {
        switch self {
        case .table: return L("表格")
        case .board: return L("看板")
        case .list: return L("列表")
        case .gallery: return L("画廊")
        case .calendar: return L("日历")
        }
    }

    public var symbol: String {
        switch self {
        case .table: return "tablecells"
        case .board: return "rectangle.split.3x1"
        case .list: return "list.bullet"
        case .gallery: return "square.grid.2x2"
        case .calendar: return "calendar"
        }
    }

    /// 能按一个字段分组的（看板本来就分列；日历按日子排）
    public var canGroup: Bool { self == .table || self == .list || self == .gallery }
}

/// 表格最下面一行，每一列算个什么（Notion 的 Calculate）。原始值写进文件里，不能改名
public enum NoteCalculation: String, Codable, CaseIterable, Sendable {
    case countAll, countValues, countEmpty, countUnique, percentEmpty, percentNotEmpty
    case sum, average, median, min, max, range
    case checked, unchecked, percentChecked, percentUnchecked
    case earliest, latest, dateRange

    public var title: String {
        switch self {
        case .countAll: return L("计数")
        case .countValues: return L("有值的")
        case .countEmpty: return L("空着的")
        case .countUnique: return L("不同的值")
        case .percentEmpty: return L("空着的占比")
        case .percentNotEmpty: return L("有值的占比")
        case .sum: return L("求和")
        case .average: return L("平均")
        case .median: return L("中位数")
        case .min: return L("最小")
        case .max: return L("最大")
        case .range: return L("范围")
        case .checked: return L("已勾选")
        case .unchecked: return L("未勾选")
        case .percentChecked: return L("勾选的占比")
        case .percentUnchecked: return L("没勾的占比")
        case .earliest: return L("最早")
        case .latest: return L("最晚")
        case .dateRange: return L("日期范围")
        }
    }
}

/// 数据库的一个视图（表格 / 看板 / 列表 / 画廊 / 日历），各自有自己的筛选、排序、隐藏的列
public struct NoteView: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var type: NoteViewType
    /// 看板按哪个字段分列；表格、列表、画廊按哪个字段分组（nil 是不分组）
    public var groupBy: String?
    public var sorts: [NoteSort]
    public var filters: [NoteFilter]
    /// 这个视图里藏起来的字段
    public var hidden: [String]
    /// 日历按哪个日期字段排（nil：第一个日期字段）
    public var calendarBy: String?
    /// 表格最下面一行：字段 id → 算什么
    public var calculations: [String: NoteCalculation]

    public init(id: String = NoteID.make(length: 6), name: String, type: NoteViewType, groupBy: String? = nil, sorts: [NoteSort] = [],
                filters: [NoteFilter] = [], hidden: [String] = [], calendarBy: String? = nil,
                calculations: [String: NoteCalculation] = [:]) {
        self.id = id
        self.name = name
        self.type = type
        self.groupBy = groupBy
        self.sorts = sorts
        self.filters = filters
        self.hidden = hidden
        self.calendarBy = calendarBy
        self.calculations = calculations
    }

    enum CodingKeys: String, CodingKey { case id, name, type, groupBy, sorts, filters, hidden, calendarBy, calculations }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        type = (try? c.decodeIfPresent(NoteViewType.self, forKey: .type)) ?? .table
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? type.title
        groupBy = try? c.decodeIfPresent(String.self, forKey: .groupBy)
        sorts = (try? c.decodeIfPresent([NoteSort].self, forKey: .sorts)) ?? []
        filters = (try? c.decodeIfPresent([NoteFilter].self, forKey: .filters)) ?? []
        hidden = (try? c.decodeIfPresent([String].self, forKey: .hidden)) ?? []
        calendarBy = try? c.decodeIfPresent(String.self, forKey: .calendarBy)
        // 不认识的算法（新版本写的）跳过，别的照常
        let raw = (try? c.decodeIfPresent([String: String].self, forKey: .calculations)) ?? [:]
        calculations = raw.compactMapValues { NoteCalculation(rawValue: $0) }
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
        try c.encodeIfPresent(calendarBy, forKey: .calendarBy)
        if !calculations.isEmpty { try c.encode(calculations, forKey: .calculations) }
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

    /// 正文的纯文字（搜索、摘要用）。表格是各个格子里的字，附件是文件名
    public var plainText: String {
        blocks.compactMap { $0.plainText }.joined(separator: "\n")
    }
}
