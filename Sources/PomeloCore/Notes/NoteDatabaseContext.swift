import Foundation

/// 算字段的值时要看别的页面：关联那边行的标题、汇总那边的值、公式里 prop("…") 取的值。
///
/// 从一组页面里查（App 里是整个 NoteLibrary）；同一次渲染、同一次导出里算过的公式和汇总记下来不再算，
/// 所以页面改了以后要换一个新的。公式、汇总可以互相引用：绕回到自己的算出错（循环引用），最多套 8 层。
/// 不是线程安全的：在一个线程里用完
public final class NoteDatabaseContext {
    public let now: Date
    /// 年月日按这个算（公历、本机时区）
    public let calendar: Calendar
    private let lookup: (String) -> NotePage?
    private var schemas: [String: [NoteProperty]] = [:]
    /// 数据库页面不在这些页面里时用的字段（测试里只给了行）
    private var fallback: [String: [NoteProperty]] = [:]
    private var names: [String: [String: NoteProperty]] = [:]
    private var results: [String: NoteFormula.Value] = [:]
    /// 正在算的（行 + 字段），外层的在前
    private var stack: [String] = []
    /// 绕成环的：环上的每一个都算出错（不管先算哪个，结果都一样）
    private var inCycle = Set<String>()
    /// 碰到“套得太深”的次数：碰到过的结果不记（换个地方开始算可能算得出来）
    private var depthErrors = 0
    private var parsed: [String: Result<NoteFormula.Expr, NoteFormula.ParseError>] = [:]

    static let maxDepth = 8

    public init(library: NoteLibrary, now: Date = Date(), calendar: Calendar = NoteFormula.defaultCalendar) {
        self.now = now
        self.calendar = calendar
        lookup = { library[$0] }
    }

    public init(pages: [NotePage], now: Date = Date(), calendar: Calendar = NoteFormula.defaultCalendar) {
        self.now = now
        self.calendar = calendar
        let byID = Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        lookup = { byID[$0] }
    }

    /// 没有别的页面（只看行自己存着的值）
    public static func empty() -> NoteDatabaseContext { NoteDatabaseContext(pages: []) }

    public func page(_ id: String) -> NotePage? { lookup(id) }

    /// 数据库的字段（补齐了标题字段）；不是数据库的返回空
    public func schema(of db: String) -> [NoteProperty] {
        if let s = schemas[db] { return s }
        let s: [NoteProperty]
        if let page = lookup(db), page.isDatabase {
            s = NoteDatabase.normalized(page.meta.schema)
        } else {
            s = fallback[db] ?? []
        }
        schemas[db] = s
        return s
    }

    /// 查询时传进来的字段：数据库页面不在这些页面里时（测试）公式按它找 prop("…")
    func use(_ schema: [NoteProperty], for db: String?) {
        guard let db, fallback[db] == nil, lookup(db) == nil else { return }
        fallback[db] = schema
        schemas[db] = nil
        names[db] = nil
    }

    /// 按名字找字段（公式里的 prop("名字")）：先找一模一样的，再不分大小写、不管前后空格
    func property(named name: String, in db: String) -> NoteProperty? {
        if names[db] == nil {
            var map: [String: NoteProperty] = [:]
            for p in schema(of: db) where map[p.name] == nil { map[p.name] = p }
            names[db] = map
        }
        if let p = names[db]?[name] { return p }
        let key = name.trimmingCharacters(in: .whitespaces)
        return schema(of: db).first { $0.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(key) == .orderedSame }
    }

    // MARK: 关联

    /// 关联到的行：按存的先后；不在了的（删掉、挪进最近删除）、不在目标数据库里的跳过
    public func related(_ row: NotePage, _ prop: NoteProperty) -> [NotePage] {
        guard prop.type == .relation, let v = row.meta.props?[prop.id] else { return [] }
        let ids = v.list ?? v.text.map { [$0] } ?? []
        var seen = Set<String>()
        return ids.compactMap { id in
            guard seen.insert(id).inserted, let p = lookup(id), !p.isDatabase else { return nil }
            if let target = prop.target, !target.isEmpty, p.meta.parent != target { return nil }
            return p
        }
    }

    // MARK: 公式、汇总

    /// 公式、汇总算出来的值（算过的直接给）
    public func computed(_ row: NotePage, _ prop: NoteProperty) -> NoteFormula.Value {
        let key = row.id + "\u{1}" + prop.id
        if let v = results[key] { return v }
        if let start = stack.firstIndex(of: key) {
            inCycle.formUnion(stack[start...])
            return Self.cycleError(prop)
        }
        guard stack.count < Self.maxDepth else {
            depthErrors += 1
            return .error(L("引用套得太深了（最多 \(Self.maxDepth) 层）"))
        }
        stack.append(key)
        let errorsBefore = depthErrors
        var v: NoteFormula.Value
        switch prop.type {
        case .formula: v = formula(row, prop)
        case .rollup: v = rollup(row, prop)
        default: v = formulaValue(row, prop)
        }
        stack.removeLast()
        // 汇总会把出错的值当空的跳过：环上的不管算出来什么都当出错
        if inCycle.remove(key) != nil { v = Self.cycleError(prop) }
        if depthErrors == errorsBefore { results[key] = v }
        return v
    }

    static func cycleError(_ prop: NoteProperty) -> NoteFormula.Value {
        .error(L("循环引用：“\(prop.name)”绕回到了自己"))
    }

    /// 解析过的公式（同一个表达式只解析一次）
    public func expression(_ text: String) -> Result<NoteFormula.Expr, NoteFormula.ParseError> {
        if let r = parsed[text] { return r }
        let r: Result<NoteFormula.Expr, NoteFormula.ParseError>
        do {
            r = .success(try NoteFormula.parse(text))
        } catch let e as NoteFormula.ParseError {
            r = .failure(e)
        } catch {
            r = .failure(NoteFormula.ParseError(message: "\(error)", offset: 0))
        }
        parsed[text] = r
        return r
    }

    /// 按一个表达式算这一行（公式编辑器里的预览也用它；不记结果）
    public func evaluate(_ text: String, row: NotePage) -> NoteFormula.Value {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .empty }
        switch expression(t) {
        case .failure(let e): return .error(e.message)
        case .success(let expr):
            let db = row.meta.parent ?? ""
            let env = NoteFormula.Environment(now: now, calendar: calendar) { [unowned self] name in
                guard let p = self.property(named: name, in: db) else { return .error(L("没有“\(name)”这个字段")) }
                return self.formulaValue(row, p)
            }
            return NoteFormula.evaluate(expr, in: env)
        }
    }

    func formula(_ row: NotePage, _ prop: NoteProperty) -> NoteFormula.Value {
        evaluate(prop.formula ?? "", row: row)
    }

    func rollup(_ row: NotePage, _ prop: NoteProperty) -> NoteFormula.Value {
        guard let config = prop.rollup, let db = row.meta.parent,
              let relation = schema(of: db).first(where: { $0.id == config.relation && $0.type == .relation }) else { return .empty }
        let rows = related(row, relation)
        guard let target = relation.target.flatMap({ schema(of: $0).first { $0.id == config.target } }) else {
            // 还没选那边的字段：只能数一数
            return config.function == .countAll ? .number(Double(rows.count)) : .empty
        }
        return NoteDatabase.rollup(config.function, values: rows.map { formulaValue($0, target) }, calendar: calendar)
    }

    /// 一行在某个字段上的值，换成公式里用的值：文字类是文字（没填是 ""），单选、状态是选项名，多选是选项名的列表，
    /// 关联是那些行的标题，勾选框是真假值（没填是 false），日期是日期，数字没填是空
    public func formulaValue(_ row: NotePage, _ prop: NoteProperty) -> NoteFormula.Value {
        switch prop.type {
        case .formula, .rollup: return computed(row, prop)
        case .title: return .text(row.meta.title)
        case .createdTime: return .date(row.meta.created, time: true)
        case .editedTime: return .date(row.meta.updated, time: true)
        case .relation: return .list(related(row, prop).map { .text($0.displayTitle) })
        default: break
        }
        guard let v = row.meta.props?[prop.id] else {
            switch prop.type {
            case .checkbox: return .bool(false)
            case .text, .url, .email, .phone, .select, .status: return .text("")
            case .multiSelect: return .list([])
            default: return .empty
            }
        }
        switch prop.type {
        case .number, .uniqueID:
            return (v.number ?? v.text.flatMap { Double($0) }).map { .number($0) } ?? .empty
        case .checkbox:
            return .bool(NoteDatabase.isChecked(v))
        case .select, .status:
            return .text(v.text.map { prop.option($0)?.name ?? $0 } ?? "")
        case .multiSelect:
            return .list((v.list ?? v.text.map { [$0] } ?? []).map { .text(prop.option($0)?.name ?? $0) })
        case .date:
            guard let s = v.text, let d = NoteDatabase.parseDate(s) else { return .empty }
            return .date(d, time: s.count > 10)
        default:
            return .text(v.text ?? NoteDatabase.display(v, prop) ?? "")
        }
    }

    /// 公式、汇总的值 → NoteValue（筛选、分组、表格底部的计算用）；空的、出错的是 nil。日期写成存的写法（2026-12-17T15:00）
    public func noteValue(_ v: NoteFormula.Value) -> NoteValue? {
        switch v {
        case .number(let n): return .number(n)
        case .text(let s): return s.isEmpty ? nil : .text(s)
        case .bool(let b): return .bool(b)
        case .date(let d, let time): return .text(NoteFormula.dateText(d, time: time, calendar: calendar, separator: "T"))
        case .list(let l):
            let items = l.map { NoteFormula.text($0, calendar: calendar) }.filter { !$0.isEmpty }
            return items.isEmpty ? nil : .list(items)
        case .empty, .error: return nil
        }
    }
}
