import Foundation

/// 数据库：字段的值怎么读、怎么显示、怎么筛选和排序、看板怎么分列。都是纯函数（好测）
public enum NoteDatabase {
    // MARK: 新建

    /// 新数据库默认的字段：名称、状态（单选）、日期
    public static func newSchema() -> [NoteProperty] {
        [
            NoteProperty(id: "title", name: L("名称"), type: .title),
            NoteProperty(name: L("状态"), type: .select, options: [
                NoteSelectOption(name: L("未开始"), color: .gray),
                NoteSelectOption(name: L("进行中"), color: .blue),
                NoteSelectOption(name: L("已完成"), color: .green),
            ]),
            NoteProperty(name: L("日期"), type: .date),
        ]
    }

    /// 新数据库默认的视图：表格，再加一个按第一个单选字段分列的看板
    public static func newViews(schema: [NoteProperty]) -> [NoteView] {
        var views = [NoteView(name: L("表格"), type: .table)]
        if let select = schema.first(where: { $0.type == .select }) {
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

    /// 一行在某个字段上的值（标题字段就是页面标题）
    public static func value(_ row: NotePage, _ prop: NoteProperty) -> NoteValue? {
        if prop.type == .title { return .text(row.meta.title) }
        return row.meta.props?[prop.id]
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

    /// 显示成文字（表格、搜索、导出 CSV 用）；空值返回 nil
    public static func display(_ value: NoteValue, _ prop: NoteProperty) -> String? {
        switch prop.type {
        case .checkbox:
            guard let b = value.bool ?? value.text.map({ ["true", "yes", "1", "是"].contains($0.lowercased()) }) else { return nil }  // l10n:keep 识别的写法
            return b ? L("是") : L("否")
        case .number:
            guard let n = value.number ?? value.text.flatMap(Double.init) else { return nil }
            return formatNumber(n)
        case .select:
            guard let id = value.text, !id.isEmpty else { return nil }
            return prop.option(id)?.name ?? id
        case .multiSelect:
            let ids = value.list ?? value.text.map { [$0] } ?? []
            let names = ids.map { prop.option($0)?.name ?? $0 }
            return names.isEmpty ? nil : names.joined(separator: ", ")
        case .date:
            guard let s = value.text, !s.isEmpty else { return nil }
            return s.replacingOccurrences(of: "T", with: " ")
        case .title, .text, .url:
            guard let s = value.text, !s.isEmpty else { return nil }
            return s
        }
    }

    public static func formatNumber(_ n: Double) -> String {
        if n == n.rounded(), abs(n) < 1e15 { return String(Int64(n)) }
        var s = String(format: "%.6f", n)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    // MARK: 筛选

    /// 这种字段能用哪些比较方式
    public static func ops(for type: NotePropertyType) -> [NoteFilterOp] {
        switch type {
        case .title, .text, .url: return [.contains, .notContains, .equals, .notEquals, .isEmpty, .isNotEmpty]
        case .number: return [.equals, .notEquals, .greater, .less, .isEmpty, .isNotEmpty]
        case .select: return [.equals, .notEquals, .isEmpty, .isNotEmpty]
        case .multiSelect: return [.contains, .notContains, .isEmpty, .isNotEmpty]
        case .date: return [.equals, .before, .after, .isEmpty, .isNotEmpty]
        case .checkbox: return [.checked, .unchecked]
        }
    }

    /// 一行满不满足一个筛选条件。字段已经被删了的条件当成满足（不让整个视图空掉）
    public static func matches(_ filter: NoteFilter, row: NotePage, schema: [NoteProperty]) -> Bool {
        guard let prop = schema.first(where: { $0.id == filter.prop }) else { return true }
        let v = value(row, prop)
        let empty = v?.isEmpty ?? true
        switch filter.op {
        case .isEmpty: return empty
        case .isNotEmpty: return !empty
        case .checked, .unchecked:
            let on = v?.bool ?? (v?.text.map { ["true", "yes", "1"].contains($0.lowercased()) } ?? false)
            return filter.op == .checked ? on : !on
        default: break
        }
        switch prop.type {
        case .number:
            guard let target = Double(filter.value.trimmingCharacters(in: .whitespaces)) else { return true }
            guard let n = v?.number ?? v?.text.flatMap(Double.init) else { return filter.op == .notEquals }
            switch filter.op {
            case .equals: return n == target
            case .notEquals: return n != target
            case .greater: return n > target
            case .less: return n < target
            default: return true
            }
        case .select:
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
        case .date:
            guard let s = v?.text, !s.isEmpty else { return false }
            let day = String(s.prefix(10)), target = String(filter.value.prefix(10))
            guard !target.isEmpty else { return true }
            switch filter.op {
            case .equals: return day == target
            case .before: return day < target
            case .after: return day > target
            default: return true
            }
        case .title, .text, .url, .checkbox:
            let s = v.flatMap { display($0, prop) } ?? ""
            let target = filter.value
            switch filter.op {
            case .contains: return target.isEmpty || s.range(of: target, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            case .notContains: return target.isEmpty || s.range(of: target, options: [.caseInsensitive, .diacriticInsensitive]) == nil
            case .equals: return s.compare(target, options: [.caseInsensitive]) == .orderedSame
            case .notEquals: return s.compare(target, options: [.caseInsensitive]) != .orderedSame
            default: return true
            }
        }
    }

    // MARK: 排序

    /// 按一个字段比较两行。空值永远排在最后（不管升序降序）
    static func compare(_ a: NotePage, _ b: NotePage, by prop: NoteProperty, ascending: Bool) -> Bool? {
        let va = value(a, prop), vb = value(b, prop)
        let ea = va?.isEmpty ?? true, eb = vb?.isEmpty ?? true
        if ea != eb { return eb }   // 有值的排前面
        if ea && eb { return nil }
        func ordered<T: Comparable>(_ x: T, _ y: T) -> Bool? { x == y ? nil : (ascending ? x < y : x > y) }
        switch prop.type {
        case .number:
            return ordered(va?.number ?? va?.text.flatMap(Double.init) ?? 0, vb?.number ?? vb?.text.flatMap(Double.init) ?? 0)
        case .checkbox:
            return ordered(va?.bool == true ? 1 : 0, vb?.bool == true ? 1 : 0)
        case .select:
            let ia = prop.options.firstIndex { $0.id == va?.text } ?? Int.max
            let ib = prop.options.firstIndex { $0.id == vb?.text } ?? Int.max
            return ordered(ia, ib)
        case .multiSelect:
            let ia = prop.options.firstIndex { $0.id == va?.list?.first } ?? Int.max
            let ib = prop.options.firstIndex { $0.id == vb?.list?.first } ?? Int.max
            return ordered(ia, ib)
        case .date:
            return ordered(va?.text ?? "", vb?.text ?? "")
        case .title, .text, .url:
            let r = (va.flatMap { display($0, prop) } ?? "").localizedStandardCompare(vb.flatMap { display($0, prop) } ?? "")
            if r == .orderedSame { return nil }
            return ascending ? r == .orderedAscending : r == .orderedDescending
        }
    }

    /// 视图里显示的行：先筛选（所有条件都满足），再按搜索词，再排序（没设排序就按创建的先后）
    public static func query(_ rows: [NotePage], schema: [NoteProperty], view: NoteView, search: String = "") -> [NotePage] {
        let q = search.trimmingCharacters(in: .whitespaces)
        var out = rows.filter { row in view.filters.allSatisfy { matches($0, row: row, schema: schema) } }
        if !q.isEmpty {
            out = out.filter { row in
                if row.meta.title.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
                return schema.contains { prop in
                    guard prop.type != .title, let v = value(row, prop), let s = display(v, prop) else { return false }
                    return s.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
            }
        }
        let sorts = view.sorts.compactMap { s in schema.first { $0.id == s.prop }.map { ($0, s.ascending) } }
        return out.enumerated().sorted { x, y in
            for (prop, asc) in sorts {
                if let r = compare(x.element, y.element, by: prop, ascending: asc) { return r }
            }
            if x.element.meta.order != y.element.meta.order { return x.element.meta.order < y.element.meta.order }
            return x.offset < y.offset
        }.map(\.element)
    }

    // MARK: 看板

    public struct BoardGroup: Identifiable, Equatable, Sendable {
        /// 选项的 id；nil 是“没有填”的那一列
        public var option: NoteSelectOption?
        public var rows: [NotePage]
        public var id: String { option?.id ?? "__none" }
    }

    /// 看板按哪个字段分列：视图里指定的（得是单选），没有就是第一个单选字段
    public static func groupProperty(_ view: NoteView, schema: [NoteProperty]) -> NoteProperty? {
        if let id = view.groupBy, let p = schema.first(where: { $0.id == id && $0.type == .select }) { return p }
        return schema.first { $0.type == .select }
    }

    /// 看板的各列（按选项的先后），最前面是“没有填”的那一列（空的话不列）
    public static func groups(_ rows: [NotePage], schema: [NoteProperty], view: NoteView, search: String = "") -> [BoardGroup] {
        let visible = query(rows, schema: schema, view: view, search: search)
        guard let prop = groupProperty(view, schema: schema) else { return [BoardGroup(option: nil, rows: visible)] }
        var byOption: [String: [NotePage]] = [:]
        var none: [NotePage] = []
        for row in visible {
            if let id = value(row, prop)?.text, prop.option(id) != nil { byOption[id, default: []].append(row) } else { none.append(row) }
        }
        var out: [BoardGroup] = []
        if !none.isEmpty { out.append(BoardGroup(option: nil, rows: none)) }
        out += prop.options.map { BoardGroup(option: $0, rows: byOption[$0.id] ?? []) }
        return out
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
