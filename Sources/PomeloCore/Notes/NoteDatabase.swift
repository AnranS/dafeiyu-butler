import Foundation

/// 数据库：字段的值怎么读、怎么显示、怎么筛选和排序、怎么分组、表格底部怎么算、日历怎么排。都是纯函数（好测）。
/// 要看别的页面的（关联的标题、汇总、公式）从 NoteDatabaseContext 里取
public enum NoteDatabase {
    // MARK: 新建

    /// 新数据库默认的字段：名称、状态、日期
    public static func newSchema() -> [NoteProperty] {
        [
            NoteProperty(id: "title", name: L("名称"), type: .title),
            NoteProperty(name: L("状态"), type: .status, options: defaultStatusOptions()),
            NoteProperty(name: L("日期"), type: .date),
        ]
    }

    /// 新状态字段的选项：三组各一个
    public static func defaultStatusOptions() -> [NoteSelectOption] {
        [
            NoteSelectOption(name: L("未开始"), color: .gray, group: .todo),
            NoteSelectOption(name: L("进行中"), color: .blue, group: .inProgress),
            NoteSelectOption(name: L("已完成"), color: .green, group: .complete),
        ]
    }

    /// 新数据库默认的视图：表格，再加一个按第一个单选（或状态）字段分列的看板
    public static func newViews(schema: [NoteProperty]) -> [NoteView] {
        var views = [NoteView(name: L("表格"), type: .table)]
        if let select = schema.first(where: { $0.type == .select || $0.type == .status }) {
            views.append(NoteView(name: L("看板"), type: .board, groupBy: select.id))
        }
        return views
    }

    public static func titleProperty(_ schema: [NoteProperty]) -> NoteProperty? {
        schema.first { $0.type == .title }
    }

    /// 字段补齐：没有标题字段的加一个在最前面
    public static func normalized(_ schema: [NoteProperty]?) -> [NoteProperty] {
        var s = schema ?? []
        if !s.contains(where: { $0.type == .title }) { s.insert(NoteProperty(id: "title", name: L("名称"), type: .title), at: 0) }
        return s
    }

    // MARK: 值

    /// 一行在某个字段上的值：存着的，或者算出来的（关联：还在的那些行的 id；公式、汇总：算出来的；创建 / 编辑时间：
    /// 写成 2026-12-17T15:00）。标题字段就是页面标题
    public static func value(_ row: NotePage, _ prop: NoteProperty, in ctx: NoteDatabaseContext) -> NoteValue? {
        switch prop.type {
        case .title: return .text(row.meta.title)
        case .createdTime: return .text(NoteFormula.dateText(row.meta.created, time: true, calendar: ctx.calendar, separator: "T"))
        case .editedTime: return .text(NoteFormula.dateText(row.meta.updated, time: true, calendar: ctx.calendar, separator: "T"))
        case .relation:
            let ids = ctx.related(row, prop).map(\.id)
            return ids.isEmpty ? nil : .list(ids)
        case .formula, .rollup:
            return ctx.noteValue(ctx.computed(row, prop))
        default:
            return row.meta.props?[prop.id]
        }
    }

    /// 只看存着的值（不算公式、关联这些）
    public static func stored(_ row: NotePage, _ prop: NoteProperty) -> NoteValue? {
        prop.type == .title ? .text(row.meta.title) : row.meta.props?[prop.id]
    }

    /// 改一行在某个字段上的值（nil 是清空）
    public static func setValue(_ value: NoteValue?, for prop: NoteProperty, in row: inout NotePage) {
        if prop.type == .title {
            row.meta.title = value?.text ?? ""
            return
        }
        var props = row.meta.props ?? [:]
        if let value, !value.isEmpty { props[prop.id] = value } else { props[prop.id] = nil }
        row.meta.props = props.isEmpty ? nil : props
    }

    /// 勾选框的值（也认文字写的 true / yes / 1 / 是）
    public static func isChecked(_ v: NoteValue) -> Bool {
        v.bool ?? v.text.map { ["true", "yes", "1", "是"].contains($0.lowercased()) } ?? false  // l10n:keep 识别的写法
    }

    /// 一格显示成文字（表格、搜索、导出）：关联写那些行的标题，公式、汇总写算出来的；空的、算错了的返回 nil
    public static func display(_ row: NotePage, _ prop: NoteProperty, in ctx: NoteDatabaseContext) -> String? {
        switch prop.type {
        case .title:
            return row.meta.title.isEmpty ? nil : row.meta.title
        case .createdTime:
            return NoteFormula.dateText(row.meta.created, time: true, calendar: ctx.calendar)
        case .editedTime:
            return NoteFormula.dateText(row.meta.updated, time: true, calendar: ctx.calendar)
        case .relation:
            let titles = ctx.related(row, prop).map(\.displayTitle)
            return titles.isEmpty ? nil : titles.joined(separator: ", ")
        case .formula, .rollup:
            return displayComputed(ctx.computed(row, prop), prop, calendar: ctx.calendar)
        default:
            return stored(row, prop).flatMap { display($0, prop) }
        }
    }

    /// 存着的值显示成文字；空值返回 nil。要看别的页面才知道的（关联、公式、汇总、创建 / 编辑时间）也返回 nil，
    /// 那些用 display(_:_:in:)
    public static func display(_ value: NoteValue, _ prop: NoteProperty) -> String? {
        switch prop.type {
        case .checkbox:
            guard let b = value.bool ?? value.text.map({ ["true", "yes", "1", "是"].contains($0.lowercased()) }) else { return nil }  // l10n:keep 识别的写法
            return b ? L("是") : L("否")
        case .number:
            guard let n = value.number ?? value.text.flatMap(Double.init) else { return nil }
            return formatNumber(n, as: prop.format ?? .plain)
        case .uniqueID:
            guard let n = value.number ?? value.text.flatMap(Double.init) else { return nil }
            return uniqueIDText(Int(n), prefix: prop.prefix)
        case .select, .status:
            guard let id = value.text, !id.isEmpty else { return nil }
            return prop.option(id)?.name ?? id
        case .multiSelect:
            let ids = value.list ?? value.text.map { [$0] } ?? []
            let names = ids.map { prop.option($0)?.name ?? $0 }
            return names.isEmpty ? nil : names.joined(separator: ", ")
        case .date:
            guard let s = value.text, !s.isEmpty else { return nil }
            return s.replacingOccurrences(of: "T", with: " ")
        case .title, .text, .url, .email, .phone:
            guard let s = value.text, !s.isEmpty else { return nil }
            return s
        case .relation, .rollup, .formula, .createdTime, .editedTime:
            return nil
        }
    }

    /// 公式、汇总算出来的值显示成文字（数字按字段的显示方式；勾选的占比是百分数）
    public static func displayComputed(_ v: NoteFormula.Value, _ prop: NoteProperty, calendar: Calendar = NoteFormula.defaultCalendar) -> String? {
        switch v {
        case .empty, .error: return nil
        case .number(let n):
            if prop.type == .rollup, let fn = prop.rollup?.function {
                if fn == .percentChecked { return formatNumber(n, as: .percent) }
                if fn == .average || fn == .median { return formatNumber(roundedStat(n, prop.format ?? .plain), as: prop.format ?? .plain) }
            }
            return formatNumber(n, as: prop.format ?? .plain)
        case .bool(let b): return b ? L("是") : L("否")
        case .text(let s): return s.isEmpty ? nil : s
        case .date(let d, let time): return NoteFormula.dateText(d, time: time, calendar: calendar)
        case .list(let l):
            let items = l.compactMap { item -> String? in
                if case .list = item { return displayComputed(item, prop, calendar: calendar) }
                if case .bool(let b) = item { return b ? L("是") : L("否") }
                let s = NoteFormula.text(item, calendar: calendar)
                return s.isEmpty ? nil : s
            }
            return items.isEmpty ? nil : items.joined(separator: ", ")
        }
    }

    /// 编号的写法：TASK-12，没有前缀就是 12
    public static func uniqueIDText(_ n: Int, prefix: String?) -> String {
        let p = (prefix ?? "").trimmingCharacters(in: .whitespaces)
        return p.isEmpty ? "\(n)" : "\(p)-\(n)"
    }

    public static func formatNumber(_ n: Double) -> String {
        if n == n.rounded(), abs(n) < 1e15 { return String(Int64(n)) }
        var s = String(format: "%.6f", n)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// 按字段的显示方式写数字：1,234.5、12.5%（0.125）、¥1,234.50、$3.00
    public static func formatNumber(_ n: Double, as format: NoteNumberFormat) -> String {
        switch format {
        case .plain: return formatNumber(n)
        case .thousands: return grouped(n, decimals: nil)
        case .percent: return formatNumber((n * 100 * 100).rounded() / 100) + "%"
        case .yuan: return (n < 0 ? "-¥" : "¥") + grouped(abs(n), decimals: 2)
        case .dollar: return (n < 0 ? "-$" : "$") + grouped(abs(n), decimals: 2)
        }
    }

    /// 平均数、中位数写出来最多两位小数（8.671429 → 8.67）；百分比、金额本来就有自己的位数
    static func roundedStat(_ n: Double, _ format: NoteNumberFormat) -> Double {
        format == .plain || format == .thousands ? (n * 100).rounded() / 100 : n
    }

    /// 整数部分每三位一个逗号（decimals 是 nil：小数照 formatNumber 写）
    static func grouped(_ n: Double, decimals: Int?) -> String {
        let s = decimals.map { String(format: "%.\($0)f", abs(n)) } ?? formatNumber(abs(n))
        let parts = s.split(separator: ".", maxSplits: 1)
        var out = ""
        for (i, ch) in parts[0].reversed().enumerated() {
            if i > 0, i % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return (n < 0 ? "-" : "") + String(out.reversed()) + (parts.count > 1 ? "." + parts[1] : "")
    }

    /// 输入框里的数字：认 1,234、¥12、$3.5、12%（= 0.12）；不是数字返回 nil
    public static func parseNumber(_ s: String) -> Double? {
        var t = s.trimmingCharacters(in: .whitespaces)
        for junk in [",", "_", "¥", "￥", "$", " "] { t = t.replacingOccurrences(of: junk, with: "") }  // l10n:keep 货币符号
        let percent = t.hasSuffix("%")
        if percent { t.removeLast() }
        guard !t.isEmpty, let n = Double(t), n.isFinite else { return nil }
        return percent ? n / 100 : n
    }

    // MARK: 筛选

    /// 这种字段能用哪些比较方式
    public static func ops(for type: NotePropertyType) -> [NoteFilterOp] {
        switch type {
        case .title, .text, .url, .email, .phone: return [.contains, .notContains, .equals, .notEquals, .isEmpty, .isNotEmpty]
        case .number, .uniqueID: return [.equals, .notEquals, .greater, .less, .isEmpty, .isNotEmpty]
        case .select, .status: return [.equals, .notEquals, .isEmpty, .isNotEmpty]
        case .multiSelect, .relation: return [.contains, .notContains, .isEmpty, .isNotEmpty]
        case .date: return [.equals, .before, .after, .isEmpty, .isNotEmpty]
        case .createdTime, .editedTime: return [.equals, .before, .after]
        case .checkbox: return [.checked, .unchecked]
        case .rollup: return [.equals, .notEquals, .greater, .less, .contains, .notContains, .isEmpty, .isNotEmpty]
        case .formula:
            return [.equals, .notEquals, .contains, .notContains, .greater, .less, .before, .after, .checked, .unchecked, .isEmpty, .isNotEmpty]
        }
    }

    /// 按字段：汇总看它算出来的是数字、日期还是一串值
    public static func ops(for prop: NoteProperty) -> [NoteFilterOp] {
        guard prop.type == .rollup, let fn = prop.rollup?.function else { return ops(for: prop.type) }
        if fn.isDate { return ops(for: .date) }
        if fn.isNumeric { return ops(for: .number) }
        return [.contains, .notContains, .isEmpty, .isNotEmpty]
    }

    /// 一行满不满足一个筛选条件。字段已经被删了的条件当成满足（不让整个视图空掉）；值还没填的条件也当成满足
    public static func matches(_ filter: NoteFilter, row: NotePage, schema: [NoteProperty], in ctx: NoteDatabaseContext) -> Bool {
        guard let prop = schema.first(where: { $0.id == filter.prop }) else { return true }
        if prop.type == .formula || prop.type == .rollup { return computedMatches(filter, ctx.computed(row, prop), prop) }
        let v = value(row, prop, in: ctx)
        let empty = v?.isEmpty ?? true
        switch filter.op {
        case .isEmpty: return empty
        case .isNotEmpty: return !empty
        case .checked, .unchecked:
            let on = v.map(isChecked) ?? false
            return filter.op == .checked ? on : !on
        default: break
        }
        switch prop.type {
        case .number, .uniqueID:
            let raw = filter.value.trimmingCharacters(in: .whitespaces)
            guard let target = parseNumber(raw) ?? (prop.type == .uniqueID ? trailingNumber(raw) : nil) else { return true }
            guard let n = v?.number ?? v?.text.flatMap(Double.init) else { return filter.op == .notEquals }
            switch filter.op {
            case .equals: return n == target
            case .notEquals: return n != target
            case .greater: return n > target
            case .less: return n < target
            default: return true
            }
        case .select, .status:
            let id = v?.text ?? ""
            switch filter.op {
            case .equals: return id == filter.value
            case .notEquals: return id != filter.value
            default: return true
            }
        case .multiSelect:
            let ids = v?.list ?? []
            switch filter.op {
            case .contains: return ids.contains(filter.value)
            case .notContains: return !ids.contains(filter.value)
            default: return true
            }
        case .date, .createdTime, .editedTime:
            guard let s = v?.text, !s.isEmpty else { return false }
            return dayMatches(String(s.prefix(10)), filter)
        case .title, .text, .url, .email, .phone, .checkbox, .relation, .formula, .rollup:
            return textMatches(display(row, prop, in: ctx) ?? "", filter)
        }
    }

    /// 编号筛选写了前缀（TASK-12）：取最后那串数字
    static func trailingNumber(_ s: String) -> Double? {
        let digits = s.reversed().prefix { $0.isASCII && $0.isNumber }
        return digits.isEmpty ? nil : Double(String(digits.reversed()))
    }

    static func textMatches(_ s: String, _ filter: NoteFilter) -> Bool {
        let target = filter.value
        switch filter.op {
        case .contains: return target.isEmpty || s.range(of: target, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        case .notContains: return target.isEmpty || s.range(of: target, options: [.caseInsensitive, .diacriticInsensitive]) == nil
        case .equals: return s.compare(target, options: [.caseInsensitive]) == .orderedSame
        case .notEquals: return s.compare(target, options: [.caseInsensitive]) != .orderedSame
        default: return true
        }
    }

    /// 日期按天比（day 是 2026-12-17）
    static func dayMatches(_ day: String, _ filter: NoteFilter) -> Bool {
        let target = String(filter.value.trimmingCharacters(in: .whitespaces).prefix(10))
        guard !target.isEmpty else { return true }
        switch filter.op {
        case .equals: return day == target
        case .notEquals: return day != target
        case .before, .less: return day < target
        case .after, .greater: return day > target
        default: return true
        }
    }

    /// 公式、汇总：按算出来的是什么来比（数字按数比，日期按天比，别的按文字比）
    static func computedMatches(_ filter: NoteFilter, _ v: NoteFormula.Value, _ prop: NoteProperty) -> Bool {
        let shown = displayComputed(v, prop) ?? ""
        let blank: Bool
        switch v {
        case .empty, .error: blank = true
        case .text(let s): blank = s.isEmpty
        case .list(let l): blank = l.isEmpty
        default: blank = false
        }
        switch filter.op {
        case .isEmpty: return blank
        case .isNotEmpty: return !blank
        case .checked: if case .bool(let b) = v { return b } else { return false }
        case .unchecked: if case .bool(let b) = v { return !b } else { return true }
        default: break
        }
        let target = filter.value.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty else { return true }
        if blank { return filter.op == .notEquals || filter.op == .notContains }
        switch v {
        case .number(let n):
            guard let t = parseNumber(target), filter.op != .contains, filter.op != .notContains else { return textMatches(shown, filter) }
            switch filter.op {
            case .equals: return n == t
            case .notEquals: return n != t
            case .greater, .after: return n > t
            case .less, .before: return n < t
            default: return true
            }
        case .date(let d, _):
            guard filter.op != .contains, filter.op != .notContains else { return textMatches(shown, filter) }
            return dayMatches(NoteFormula.dateText(d, time: false), filter)
        case .bool(let b):
            guard filter.op == .equals || filter.op == .notEquals, let t = NoteCSV.bool(target) else { return textMatches(shown, filter) }
            return filter.op == .equals ? b == t : b != t
        default:
            switch filter.op {
            case .greater, .after: return shown.localizedStandardCompare(target) == .orderedDescending
            case .less, .before: return shown.localizedStandardCompare(target) == .orderedAscending
            default: return textMatches(shown, filter)
            }
        }
    }

    // MARK: 排序

    /// 按一个字段比较两行。空值永远排在最后（不管升序降序）
    static func compare(_ a: NotePage, _ b: NotePage, by prop: NoteProperty, ascending: Bool, in ctx: NoteDatabaseContext) -> Bool? {
        func ordered<T: Comparable>(_ x: T, _ y: T) -> Bool? { x == y ? nil : (ascending ? x < y : x > y) }
        switch prop.type {
        case .createdTime: return ordered(a.meta.created, b.meta.created)
        case .editedTime: return ordered(a.meta.updated, b.meta.updated)
        case .formula, .rollup: return compareComputed(ctx.computed(a, prop), ctx.computed(b, prop), prop, ascending: ascending)
        default: break
        }
        let va = value(a, prop, in: ctx), vb = value(b, prop, in: ctx)
        let ea = va?.isEmpty ?? true, eb = vb?.isEmpty ?? true
        if ea != eb { return eb }   // 有值的排前面
        if ea && eb { return nil }
        switch prop.type {
        case .number, .uniqueID:
            return ordered(va?.number ?? va?.text.flatMap(Double.init) ?? 0, vb?.number ?? vb?.text.flatMap(Double.init) ?? 0)
        case .checkbox:
            return ordered(va.map(isChecked) == true ? 1 : 0, vb.map(isChecked) == true ? 1 : 0)
        case .select, .status:
            let order = prop.type == .status ? statusOrdered(prop.options) : prop.options
            let ia = order.firstIndex { $0.id == va?.text } ?? Int.max
            let ib = order.firstIndex { $0.id == vb?.text } ?? Int.max
            return ordered(ia, ib)
        case .multiSelect:
            let ia = prop.options.firstIndex { $0.id == va?.list?.first } ?? Int.max
            let ib = prop.options.firstIndex { $0.id == vb?.list?.first } ?? Int.max
            return ordered(ia, ib)
        case .date:
            return ordered(va?.text ?? "", vb?.text ?? "")
        default:
            let r = (display(a, prop, in: ctx) ?? "").localizedStandardCompare(display(b, prop, in: ctx) ?? "")
            if r == .orderedSame { return nil }
            return ascending ? r == .orderedAscending : r == .orderedDescending
        }
    }

    /// 算出来的值比较：数字按数、日期按先后、真假值 false 在前、别的按文字；空的、出错的排最后
    static func compareComputed(_ x: NoteFormula.Value, _ y: NoteFormula.Value, _ prop: NoteProperty, ascending: Bool) -> Bool? {
        func blank(_ v: NoteFormula.Value) -> Bool {
            switch v {
            case .empty, .error: return true
            case .text(let s): return s.isEmpty
            case .list(let l): return l.isEmpty
            default: return false
            }
        }
        let bx = blank(x), by = blank(y)
        if bx != by { return by }
        if bx && by { return nil }
        func ordered<T: Comparable>(_ a: T, _ b: T) -> Bool? { a == b ? nil : (ascending ? a < b : a > b) }
        switch (x, y) {
        case (.number(let a), .number(let b)): return ordered(a, b)
        case (.date(let a, _), .date(let b, _)): return ordered(a, b)
        case (.bool(let a), .bool(let b)): return ordered(a ? 1 : 0, b ? 1 : 0)
        default:
            let r = (displayComputed(x, prop) ?? "").localizedStandardCompare(displayComputed(y, prop) ?? "")
            if r == .orderedSame { return nil }
            return ascending ? r == .orderedAscending : r == .orderedDescending
        }
    }

    /// 视图里显示的行：先筛选（所有条件都满足），再按搜索词，再排序（没设排序就按创建的先后）
    public static func query(_ rows: [NotePage], schema: [NoteProperty], view: NoteView, search: String = "",
                             in ctx: NoteDatabaseContext) -> [NotePage] {
        ctx.use(schema, for: rows.first?.meta.parent)
        let q = search.trimmingCharacters(in: .whitespaces)
        var out = rows.filter { row in view.filters.allSatisfy { matches($0, row: row, schema: schema, in: ctx) } }
        if !q.isEmpty {
            out = out.filter { row in
                if row.meta.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
                return schema.contains { prop in
                    guard prop.type != .title, let s = display(row, prop, in: ctx) else { return false }
                    return s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
            }
        }
        let sorts = view.sorts.compactMap { s in schema.first { $0.id == s.prop }.map { ($0, s.ascending) } }
        return out.enumerated().sorted { x, y in
            for (prop, asc) in sorts {
                if let r = compare(x.element, y.element, by: prop, ascending: asc, in: ctx) { return r }
            }
            if x.element.meta.order != y.element.meta.order { return x.element.meta.order < y.element.meta.order }
            return x.offset < y.offset
        }.map(\.element)
    }

    // MARK: 分组（看板的列；表格、列表、画廊的组）

    public struct BoardGroup: Identifiable, Equatable, Sendable {
        /// 选项；nil 是“没有填”的那一组。勾选框分组时是“已勾选”“未勾选”两个（id 是 checkedGroup / uncheckedGroup）
        public var option: NoteSelectOption?
        public var rows: [NotePage]
        public var id: String { option?.id ?? "__none" }

        public init(option: NoteSelectOption?, rows: [NotePage]) {
            self.option = option
            self.rows = rows
        }
    }

    public static let checkedGroup = "__checked"
    public static let uncheckedGroup = "__unchecked"

    /// 能拿来分组的字段：单选、状态、勾选框；表格、列表、画廊还可以按多选（一行在它的每个选项下面各出现一次）
    public static func canGroup(by type: NotePropertyType, board: Bool) -> Bool {
        switch type {
        case .select, .status, .checkbox: return true
        case .multiSelect: return !board
        default: return false
        }
    }

    /// 按哪个字段分组：看板是视图里指定的，没有就是第一个单选或状态字段；表格、列表、画廊只按指定的（没指定是不分组）
    public static func groupProperty(_ view: NoteView, schema: [NoteProperty]) -> NoteProperty? {
        let board = view.type == .board
        if let id = view.groupBy, let p = schema.first(where: { $0.id == id && canGroup(by: $0.type, board: board) }) { return p }
        guard board else { return nil }
        return schema.first { $0.type == .select || $0.type == .status }
    }

    /// 状态的选项按组排好（未开始、进行中、已完成；组里按原来的先后）
    public static func statusOrdered(_ options: [NoteSelectOption]) -> [NoteSelectOption] {
        NoteStatusGroup.allCases.flatMap { g in options.filter { $0.statusGroup == g } }
    }

    /// 分组的各组：单选、多选按选项的先后，状态按组，勾选框是“未勾选”“已勾选”
    public static func groupOptions(_ prop: NoteProperty) -> [NoteSelectOption] {
        switch prop.type {
        case .status: return statusOrdered(prop.options)
        case .checkbox:
            return [NoteSelectOption(id: uncheckedGroup, name: L("未勾选"), color: .gray),
                    NoteSelectOption(id: checkedGroup, name: L("已勾选"), color: .green)]
        default: return prop.options
        }
    }

    /// 一行在哪几组里（多选可以好几个；没填的是空）
    static func groupIDs(_ row: NotePage, _ prop: NoteProperty) -> [String] {
        let v = stored(row, prop)
        switch prop.type {
        case .checkbox: return [v.map(isChecked) == true ? checkedGroup : uncheckedGroup]
        case .multiSelect:
            var seen = Set<String>()
            return (v?.list ?? []).filter { prop.option($0) != nil && seen.insert($0).inserted }
        default:
            guard let id = v?.text, prop.option(id) != nil else { return [] }
            return [id]
        }
    }

    /// 分好的组：最前面是“没有填”的那一组（空的话不列）。hideEmpty：没有行的选项也不列（表格、列表、画廊）
    public static func grouped(_ visible: [NotePage], by prop: NoteProperty, hideEmpty: Bool = false) -> [BoardGroup] {
        var byOption: [String: [NotePage]] = [:]
        var none: [NotePage] = []
        for row in visible {
            let ids = groupIDs(row, prop)
            if ids.isEmpty { none.append(row) }
            for id in ids { byOption[id, default: []].append(row) }
        }
        var out: [BoardGroup] = []
        if !none.isEmpty { out.append(BoardGroup(option: nil, rows: none)) }
        for o in groupOptions(prop) {
            let rows = byOption[o.id] ?? []
            if !hideEmpty || !rows.isEmpty { out.append(BoardGroup(option: o, rows: rows)) }
        }
        return out
    }

    /// 看板的各列（按选项的先后），最前面是“没有填”的那一列（空的话不列）
    public static func groups(_ rows: [NotePage], schema: [NoteProperty], view: NoteView, search: String = "",
                              in ctx: NoteDatabaseContext) -> [BoardGroup] {
        let visible = query(rows, schema: schema, view: view, search: search, in: ctx)
        guard let prop = groupProperty(view, schema: schema) else { return [BoardGroup(option: nil, rows: visible)] }
        return grouped(visible, by: prop)
    }

    /// 拖到某一组 / 在某一组里新建：这一行在分组字段上的新值（多选是加上这个选项）
    public static func valueForGroup(_ group: NoteSelectOption?, prop: NoteProperty, current: NoteValue?) -> NoteValue? {
        switch prop.type {
        case .checkbox: return .bool(group?.id == checkedGroup)
        case .multiSelect:
            guard let id = group?.id else { return nil }
            var ids = current?.list ?? []
            if !ids.contains(id) { ids.append(id) }
            return .list(ids)
        default: return group.map { .text($0.id) }
        }
    }

    // MARK: 汇总

    /// 汇总：关联的每一行在那个字段上的值（多选、关联这种一格好几个的摊开），按 function 算
    public static func rollup(_ fn: NoteRollupFunction, values: [NoteFormula.Value], calendar: Calendar = NoteFormula.defaultCalendar) -> NoteFormula.Value {
        let flat = values.flatMap { v -> [NoteFormula.Value] in if case .list(let l) = v { return l } else { return [v] } }
        let filled = flat.filter { v in
            switch v {
            case .empty, .error: return false
            case .text(let s): return !s.isEmpty
            case .list(let l): return !l.isEmpty
            default: return true
            }
        }
        switch fn {
        case .showOriginal:
            return .list(filled)
        case .countAll:
            return .number(Double(values.count))
        case .countValues:
            return .number(Double(filled.count))
        case .countUnique:
            return .number(Double(Set(filled.map { NoteFormula.text($0, calendar: calendar) }).count))
        case .sum, .average, .median, .min, .max, .range:
            let ns = filled.compactMap { v -> Double? in if case .number(let n) = v { return n } else { return nil } }
            if fn == .sum { return .number(ns.reduce(0, +)) }
            guard let stats = numberStats(ns) else { return .empty }
            switch fn {
            case .average: return .number(stats.average)
            case .median: return .number(stats.median)
            case .min: return .number(stats.min)
            case .max: return .number(stats.max)
            default: return .number(stats.max - stats.min)
            }
        case .checked, .percentChecked:
            let k = values.filter { if case .bool(true) = $0 { return true } else { return false } }.count
            if fn == .checked { return .number(Double(k)) }
            return values.isEmpty ? .empty : .number(Double(k) / Double(values.count))
        case .earliest, .latest:
            let dates = filled.compactMap { v -> (Date, Bool)? in if case .date(let d, let t) = v { return (d, t) } else { return nil } }
            guard let pick = fn == .earliest ? dates.min(by: { $0.0 < $1.0 }) : dates.max(by: { $0.0 < $1.0 }) else { return .empty }
            return .date(pick.0, time: pick.1)
        }
    }

    struct NumberStats {
        var average, median, min, max: Double
    }

    static func numberStats(_ ns: [Double]) -> NumberStats? {
        guard !ns.isEmpty else { return nil }
        let s = ns.sorted()
        let mid = s.count / 2
        let median = s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
        return NumberStats(average: s.reduce(0, +) / Double(s.count), median: median, min: s[0], max: s[s.count - 1])
    }

    // MARK: 表格底部的计算

    /// 这个字段在表格底部能算什么
    public static func calculations(for prop: NoteProperty) -> [NoteCalculation] {
        let base: [NoteCalculation] = [.countAll, .countValues, .countEmpty, .countUnique, .percentEmpty, .percentNotEmpty]
        let numeric: [NoteCalculation] = [.sum, .average, .median, .min, .max, .range]
        let dates: [NoteCalculation] = [.earliest, .latest, .dateRange]
        switch prop.type {
        case .checkbox: return [.countAll, .checked, .unchecked, .percentChecked, .percentUnchecked]
        case .number, .uniqueID: return base + numeric
        case .date, .createdTime, .editedTime: return base + dates
        case .formula: return base + numeric + dates
        case .rollup:
            let fn = prop.rollup?.function ?? .showOriginal
            return base + (fn.isNumeric ? numeric : fn.isDate ? dates : [])
        default: return base
        }
    }

    /// 一行在这个字段上的数字（数字、编号，算出数字的公式和汇总）
    static func numberValue(_ row: NotePage, _ prop: NoteProperty, in ctx: NoteDatabaseContext) -> Double? {
        switch prop.type {
        case .number, .uniqueID:
            let v = stored(row, prop)
            return v?.number ?? v?.text.flatMap(Double.init)
        case .formula, .rollup:
            if case .number(let n) = ctx.computed(row, prop) { return n }
            return nil
        default:
            return nil
        }
    }

    /// 一行在这个字段上的日期（和带不带时分）
    static func dateValue(_ row: NotePage, _ prop: NoteProperty, in ctx: NoteDatabaseContext) -> (date: Date, time: Bool)? {
        switch prop.type {
        case .date:
            guard let s = stored(row, prop)?.text, let d = parseDate(s) else { return nil }
            return (d, s.count > 10)
        case .createdTime: return (row.meta.created, true)
        case .editedTime: return (row.meta.updated, true)
        case .formula, .rollup:
            if case .date(let d, let t) = ctx.computed(row, prop) { return (d, t) }
            return nil
        default:
            return nil
        }
    }

    /// 百分数：一位小数，整数不带小数点（33.3%、50%）
    public static func formatPercent(_ fraction: Double) -> String {
        formatNumber((fraction * 1000).rounded() / 10) + "%"
    }

    /// 表格底部的一格：显示的文字（数字按字段的显示方式）；算不出来（没有数字、没有日期）返回 nil
    public static func calculate(_ calc: NoteCalculation, prop: NoteProperty, rows: [NotePage], in ctx: NoteDatabaseContext) -> String? {
        let total = rows.count
        func percent(_ k: Int) -> String { total == 0 ? "0%" : formatPercent(Double(k) / Double(total)) }
        let format: NoteNumberFormat = prop.type == .uniqueID ? .plain
            : prop.type == .rollup && prop.rollup?.function == .percentChecked ? .percent : prop.format ?? .plain
        func number(_ n: Double) -> String { formatNumber(n, as: format) }
        switch calc {
        case .countAll:
            return "\(total)"
        case .countValues, .countEmpty, .countUnique, .percentEmpty, .percentNotEmpty:
            let values = rows.map { value($0, prop, in: ctx) }
            let filled = values.compactMap { $0 }.filter { !$0.isEmpty }
            switch calc {
            case .countValues: return "\(filled.reduce(0) { $0 + ($1.list?.count ?? 1) })"
            case .countEmpty: return "\(total - filled.count)"
            case .percentEmpty: return percent(total - filled.count)
            case .percentNotEmpty: return percent(filled.count)
            default:
                var keys = Set<String>()
                for v in filled {
                    if let l = v.list { keys.formUnion(l) } else { keys.insert(display(v, prop) ?? v.text ?? v.number.map(formatNumber) ?? "") }
                }
                return "\(keys.count)"
            }
        case .sum, .average, .median, .min, .max, .range:
            let ns = rows.compactMap { numberValue($0, prop, in: ctx) }
            if calc == .sum { return number(ns.reduce(0, +)) }
            guard let s = numberStats(ns) else { return nil }
            switch calc {
            case .average: return number(roundedStat(s.average, format))
            case .median: return number(roundedStat(s.median, format))
            case .min: return number(s.min)
            case .max: return number(s.max)
            default: return number(s.max - s.min)
            }
        case .checked, .unchecked, .percentChecked, .percentUnchecked:
            let k = rows.filter { row in
                if prop.type == .formula, case .bool(let b) = ctx.computed(row, prop) { return b }
                return value(row, prop, in: ctx).map(isChecked) ?? false
            }.count
            switch calc {
            case .checked: return "\(k)"
            case .unchecked: return "\(total - k)"
            case .percentChecked: return percent(k)
            default: return percent(total - k)
            }
        case .earliest, .latest, .dateRange:
            let dates = rows.compactMap { dateValue($0, prop, in: ctx) }
            guard let lo = dates.min(by: { $0.date < $1.date }), let hi = dates.max(by: { $0.date < $1.date }) else { return nil }
            switch calc {
            case .earliest: return NoteFormula.dateText(lo.date, time: lo.time, calendar: ctx.calendar)
            case .latest: return NoteFormula.dateText(hi.date, time: hi.time, calendar: ctx.calendar)
            default:
                let c = ctx.calendar
                let days = c.dateComponents([.day], from: c.startOfDay(for: lo.date), to: c.startOfDay(for: hi.date)).day ?? 0
                return L("\(days) 天")
            }
        }
    }

    // MARK: 编号

    /// 下一个号：现有的（连同最近删除里的）最大号 + 1，删掉的号不会再用
    public static func nextUniqueID(_ prop: NoteProperty, rows: [NotePage]) -> Int {
        let top = rows.compactMap { r -> Double? in
            let v = r.meta.props?[prop.id]
            return v?.number ?? v?.text.flatMap(Double.init)
        }.max() ?? 0
        return Int(top) + 1
    }

    /// 新的一行：每个编号字段填上下一个号（existing：这个数据库现有的行，连同最近删除里的）
    public static func assignUniqueIDs(_ props: inout [String: NoteValue], schema: [NoteProperty], existing: [NotePage]) {
        for p in schema where p.type == .uniqueID {
            props[p.id] = .number(Double(nextUniqueID(p, rows: existing)))
        }
    }

    /// 给现有的行编号（新加编号字段、改成编号时）：按创建的先后从 1 开始
    public static func numbered(_ rows: [NotePage]) -> [(id: String, number: Int)] {
        rows.sorted { a, b in
            if a.meta.created != b.meta.created { return a.meta.created < b.meta.created }
            if a.meta.order != b.meta.order { return a.meta.order < b.meta.order }
            return a.id < b.id
        }.enumerated().map { (id: $1.id, number: $0 + 1) }
    }

    // MARK: 日历

    /// 日历按哪个字段：视图里选的，没选就是第一个日期字段，没有日期字段时用创建时间
    public static func calendarProperty(_ view: NoteView, schema: [NoteProperty]) -> NoteProperty? {
        if let id = view.calendarBy, let p = schema.first(where: { $0.id == id && canCalendar($0.type) }) { return p }
        return schema.first { $0.type == .date } ?? schema.first { $0.type == .createdTime }
    }

    /// 能当日历的字段（公式要算出日期才排得上）
    public static func canCalendar(_ type: NotePropertyType) -> Bool { type.isDateLike || type == .formula }

    /// 一行在日历上是哪一天（"2026-12-17"）；没有日期返回 nil
    public static func dayKey(_ row: NotePage, _ prop: NoteProperty, in ctx: NoteDatabaseContext) -> String? {
        switch prop.type {
        case .date:
            guard let s = stored(row, prop)?.text, s.count >= 10, parseDate(String(s.prefix(10))) != nil else { return nil }
            return String(s.prefix(10))
        case .createdTime: return NoteFormula.dateText(row.meta.created, time: false, calendar: ctx.calendar)
        case .editedTime: return NoteFormula.dateText(row.meta.updated, time: false, calendar: ctx.calendar)
        case .formula, .rollup:
            if case .date(let d, _) = ctx.computed(row, prop) { return NoteFormula.dateText(d, time: false, calendar: ctx.calendar) }
            return nil
        default:
            return nil
        }
    }

    /// 日历：每一天（"2026-12-17"）有哪些行（按传进来的先后）；没有日期的另外列
    public static func calendarBuckets(_ rows: [NotePage], by prop: NoteProperty, in ctx: NoteDatabaseContext)
        -> (days: [String: [NotePage]], undated: [NotePage]) {
        var days: [String: [NotePage]] = [:]
        var undated: [NotePage] = []
        for row in rows {
            if let key = dayKey(row, prop, in: ctx) { days[key, default: []].append(row) } else { undated.append(row) }
        }
        return (days, undated)
    }

    /// 日历上的一个月：从这个月 1 号所在那一周的第一天（按 calendar.firstWeekday）开始，排满整周（4 到 6 行）
    public static func calendarDays(month: Date, calendar: Calendar) -> [Date] {
        guard let interval = calendar.dateInterval(of: .month, for: month),
              let count = calendar.range(of: .day, in: .month, for: interval.start)?.count else { return [] }
        let lead = (calendar.component(.weekday, from: interval.start) - calendar.firstWeekday + 7) % 7
        guard let start = calendar.date(byAdding: .day, value: -lead, to: interval.start) else { return [] }
        let cells = (lead + count + 6) / 7 * 7
        return (0..<cells).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// 日期挪到另一天，时分不变："2026-12-17T15:00" 挪到 "2026-12-20" → "2026-12-20T15:00"
    public static func moving(_ stored: String?, to day: String) -> String {
        guard let s = stored, s.count > 10 else { return day }
        return day + String(s.dropFirst(10))
    }

    // MARK: 日期

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let minuteFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f
    }()

    /// “2026-12-17” 或 “2026-12-17T15:00” → 日期
    public static func parseDate(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count > 10 { return minuteFormatter.date(from: String(t.prefix(16))) ?? dayFormatter.date(from: String(t.prefix(10))) }
        return dayFormatter.date(from: t)
    }

    /// 日期 → 存的写法（withTime：带不带时分）
    public static func formatDate(_ date: Date, withTime: Bool = false) -> String {
        withTime ? minuteFormatter.string(from: date) : dayFormatter.string(from: date)
    }
}
