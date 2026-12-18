import Foundation

// AI 工具（MCP）和命令行改笔记用的几个操作：按 id 或标题找页面，用 Markdown 新建 / 追加 / 整段替换正文，往数据库里加一行。
// 读-改-写都在 store.withLock 里做，并且在锁里重新读最新的文件（App 可能刚存过）。
// 锁里不能再调 store.save / store.create：它们自己也要拿这把锁（flock 按打开的文件算，同一个进程再拿一次也会一直等下去），
// 所以锁里写文件用 writeInLock。不提供删除。

public enum NoteEdits {
    // MARK: 出错

    public enum Failure: Error, Equatable, CustomStringConvertible {
        /// 没有这个页面；near 是标题里含这几个字的（“id 标题”）
        case notFound(String, near: [String])
        /// 好几个页面都叫这个名字（“id 标题”）
        case ambiguous(String, candidates: [String])
        case emptyTitle
        case emptyContent
        case badIcon(String)
        /// 数据库：不能写正文、不能当普通页面的上级（内容是一行一行的）
        case isDatabase(String)
        case notDatabase(String)
        /// 数据库里没有这个字段；available 是有的字段名
        case unknownProperty(String, available: [String])
        case badValue(property: String, type: NotePropertyType, value: String)
        /// 自动算的字段（公式、汇总、创建 / 编辑时间、编号）：不能填
        case readOnly(property: String, type: NotePropertyType)
        /// 行的标题写了两个不一样的（title 一个、字段里一个）
        case titleConflict(String, String)
        case nothingToChange
        /// 没有这个模板；available 是有的模板（“id 名字”）
        case noTemplate(String, available: [String])

        public var description: String {
            switch self {
            case .notFound(let ref, let near):
                return L("没有找到页面：\(ref)") + (near.isEmpty ? "" : L("。是不是：\(near.joined(separator: L("；")))"))
            case .ambiguous(let ref, let c):
                return L("有好几个页面叫“\(ref)”，请用 id：\(c.joined(separator: L("；")))")
            case .emptyTitle: return L("标题不能是空的")
            case .emptyContent: return L("没有要写进去的内容")
            case .badIcon(let s): return L("图标要是一个 emoji：\(s)")
            case .isDatabase(let t): return L("“\(t)”是数据库：里面是一行一行的，不能直接写正文，只能加行")
            case .notDatabase(let t): return L("“\(t)”不是数据库")
            case .unknownProperty(let name, let available):
                return L("数据库里没有“\(name)”这一列，有这些：\(available.joined(separator: L("、")))")
            case .badValue(let prop, let type, let value): return L("“\(prop)”是\(type.title)，填不了“\(value)”")
            case .readOnly(let prop, let type): return L("“\(prop)”是\(type.title)，是自动算出来的，不能填")
            case .titleConflict(let a, let b): return L("标题写了两个不一样的：“\(a)”和“\(b)”")
            case .nothingToChange: return L("没有要改的")
            case .noTemplate(let ref, let available):
                return L("没有这个模板：\(ref)。有这些：\(available.joined(separator: L("；")))")
            }
        }
    }

    /// 按 id 或名字找模板（见 NoteTemplateStore.find），找不到时报错里列出有哪些
    public static func template(_ ref: String, store: NoteStore) throws -> NoteTemplate {
        let templates = NoteTemplateStore(store: store)
        if let t = templates.find(ref) { return t }
        throw Failure.noTemplate(ref.trimmingCharacters(in: .whitespacesAndNewlines),
                                 available: templates.all().map { "\($0.id) \($0.name)" })
    }

    // MARK: 找页面

    /// 按 id 找（也认链接里的 “id.md”），没有再按标题找（不分大小写、完全一样，带不带图标都行；只能有一个）
    public static func resolve(_ ref: String, in lib: NoteLibrary) throws -> NotePage {
        let key = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        // 空的不去匹配（App 里新建的行一开始标题是空的）
        guard !key.isEmpty else { throw Failure.notFound(key, near: []) }
        let id = key.hasSuffix(".md") && NoteID.isValid(String(key.dropLast(3))) ? String(key.dropLast(3)) : key
        if let p = lib[id] ?? lib[key] { return p }
        if NoteID.isValid(id), let p = lib.pages.values.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame }) { return p }
        func same(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(key) == .orderedSame }
        let named = lib.pages.values.filter { p in same(p.meta.title) || p.meta.icon.map { same($0 + " " + p.meta.title) } == true }
            .sorted { $0.meta.updated > $1.meta.updated }
        if named.count == 1 { return named[0] }
        if named.count > 1 { throw Failure.ambiguous(key, candidates: named.prefix(6).map(label)) }
        let near = lib.pages.values.filter { $0.meta.title.localizedCaseInsensitiveContains(key) }
            .sorted { $0.meta.updated > $1.meta.updated }
        throw Failure.notFound(key, near: near.prefix(5).map(label))
    }

    static func label(_ p: NotePage) -> String { "\(p.id) \(p.displayTitle)" }

    // MARK: 结果

    public struct Result: Sendable {
        /// 新建或改完的页面（addRow：新的那一行）
        public var page: NotePage
        /// 写完以后的全部页面（输出用，不用再读一遍）
        public var library: NoteLibrary
        /// create：上级页面（末尾加了指向新页面的入口）；addRow：数据库
        public var parent: NotePage?
        /// append：加了几块
        public var added = 0
        /// update：改了哪些（title、icon、body）
        public var changed: [String] = []
        /// update：换正文之前存了一份旧版本
        public var historySaved = false
        /// addRow：新建的选项（“列：选项”）
        public var createdOptions: [String] = []
    }

    // MARK: 新建

    /// 新建页面，正文是 Markdown。parent 是上级页面的 id 或标题（不能是数据库：往数据库里加行用 addRow）；
    /// 有上级时在上级正文的最后加一个指向它的入口（和在编辑器里插子页面一样）。
    /// 有模板时：标题可以空着（用模板的），正文是模板的、markdown 接在后面（数据库模板不能带正文）
    @discardableResult
    public static func create(_ store: NoteStore, title: String, markdown: String? = nil, parent: String? = nil,
                              icon: String? = nil, template: NoteTemplate? = nil, now: Date = Date()) throws -> Result {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || template != nil else { throw Failure.emptyTitle }
        let icon = try checkedIcon(icon)
        let body = Self.blocks(fromMarkdown: markdown ?? "", title: title)
        if let template, template.kind == .database, !body.isEmpty { throw Failure.isDatabase(template.name) }
        return try store.withLock {
            var lib = NoteLibrary(pages: store.loadAll())
            var up: NotePage?
            if let parent {
                let p = try resolve(parent, in: lib)
                guard !p.isDatabase else { throw Failure.isDatabase(p.displayTitle) }
                up = p
            }
            var page = try createInLock(store, lib: lib, title: title, parent: up?.id, icon: icon, blocks: body, now: now)
            if let template {
                try NoteTemplateStore(store: store).apply(template, to: &page, now: now)
                page.blocks += body
                page = try writeInLock(store, page, touch: false, lib: lib)
            }
            lib.upsert(page)
            if var p = up {
                p.blocks.append(NoteBlock(kind: .page, text: page.id))
                p = try writeInLock(store, p, lib: lib)
                lib.upsert(p)
                up = p
            }
            return Result(page: page, library: lib, parent: up)
        }
    }

    // MARK: 追加

    /// 在页面最后追加 Markdown（原来的内容不动）
    @discardableResult
    public static func append(_ store: NoteStore, to ref: String, markdown: String) throws -> Result {
        let blocks = NoteMarkdown.blocks(from: markdown)
        guard !blocks.isEmpty else { throw Failure.emptyContent }
        return try store.withLock {
            var lib = NoteLibrary(pages: store.loadAll())
            var page = try resolve(ref, in: lib)
            guard !page.isDatabase else { throw Failure.isDatabase(page.displayTitle) }
            page.blocks += blocks
            page = try writeInLock(store, page, lib: lib)
            lib.upsert(page)
            return Result(page: page, library: lib, added: blocks.count)
        }
    }

    // MARK: 修改

    /// 改标题、图标，或者把正文整段换成新的 Markdown（数据库只能改标题和图标）。
    /// 换正文之前先把现在的版本存进历史版本（store.saveHistory），什么都不会丢。icon：nil 不改，.some(nil) 去掉。
    /// 内容和原来一样时不写文件（changed 是空的）
    @discardableResult
    public static func update(_ store: NoteStore, _ ref: String, title: String? = nil, markdown: String? = nil,
                              icon: String?? = nil) throws -> Result {
        var newTitle: String?
        if let title {
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { throw Failure.emptyTitle }
            newTitle = t
        }
        var newIcon: String??
        if let icon { newIcon = .some(try checkedIcon(icon)) }
        guard newTitle != nil || markdown != nil || newIcon != nil else { throw Failure.nothingToChange }
        return try store.withLock {
            var lib = NoteLibrary(pages: store.loadAll())
            let old = try resolve(ref, in: lib)
            if markdown != nil, old.isDatabase { throw Failure.isDatabase(old.displayTitle) }
            var page = old
            var changed: [String] = []
            if let t = newTitle, t != old.meta.title {
                page.meta.title = t
                changed.append("title")
            }
            if let i = newIcon, i != old.meta.icon {
                page.meta.icon = i
                changed.append("icon")
            }
            var saved = false
            if let markdown {
                let body = Self.blocks(fromMarkdown: markdown, title: page.meta.title)
                let same = body.count == old.blocks.count && zip(body, old.blocks).allSatisfy { $0.sameContent(as: $1) }
                if !same {
                    // 先留底：现在文件里的这一版（空的正文没什么可留的）
                    if !old.blocks.isEmpty {
                        store.saveHistory(old)
                        saved = true
                    }
                    page.blocks = body
                    changed.append("body")
                }
            }
            guard !changed.isEmpty else { return Result(page: old, library: lib) }
            page = try writeInLock(store, page, lib: lib)
            lib.upsert(page)
            return Result(page: page, library: lib, changed: changed, historySaved: saved)
        }
    }

    // MARK: 数据库加一行

    /// 加一行时传进来的值（MCP 的 JSON 值）
    public enum Input: Equatable, Sendable {
        case text(String), number(Double), bool(Bool), list([String]), null

        /// JSONSerialization 解析出来的值；对象、混着别的类型的数组不认
        public init?(json: Any) {
            if json is NSNull {
                self = .null
            } else if let s = json as? String {
                self = .text(s)
            } else if let n = json as? NSNumber {
                self = CFGetTypeID(n) == CFBooleanGetTypeID() ? .bool(n.boolValue) : .number(n.doubleValue)
            } else if let a = json as? [Any] {
                var out: [String] = []
                for x in a {
                    if let s = x as? String {
                        out.append(s)
                    } else if let n = x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
                        out.append(NoteDatabase.formatNumber(n.doubleValue))
                    } else {
                        return nil
                    }
                }
                self = .list(out)
            } else {
                return nil
            }
        }

        /// 出错时显示的写法
        var shown: String {
            switch self {
            case .text(let s): return s
            case .number(let n): return NoteDatabase.formatNumber(n)
            case .bool(let b): return b ? "true" : "false"
            case .list(let l): return "[" + l.joined(separator: ", ") + "]"
            case .null: return "null"
            }
        }
    }

    /// 往数据库里加一行。properties：列名（不分大小写，也认列的 id）→ 值。单选 / 多选 / 状态按选项名找（不分大小写），
    /// 没有的选项新建一个（颜色接着用下一种，状态放进“未开始”）；日期写 2026-12-20、2026-12-20T15:00（今天、明天、+3d 这种也认）；
    /// 关联写那边行的 id 或标题。自动算的字段（公式、汇总、创建 / 编辑时间、编号）不能填；编号自动编下一个。
    /// 所有值都检查完才写文件：有一个不对就什么都不写
    @discardableResult
    public static func addRow(_ store: NoteStore, to ref: String, title: String, properties: [String: Input] = [:],
                              markdown: String? = nil, icon: String? = nil, now: Date = Date(),
                              calendar: Calendar = .current) throws -> Result {
        let icon = try checkedIcon(icon)
        return try store.withLock {
            var lib = NoteLibrary(pages: store.loadAll())
            var db = try resolve(ref, in: lib)
            guard db.isDatabase else { throw Failure.notDatabase(db.displayTitle) }
            var schema = NoteDatabase.normalized(db.meta.schema)
            var rowTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            var props: [String: NoteValue] = [:]
            var created: [String] = []
            for (key, input) in properties.sorted(by: { $0.key < $1.key }) {
                guard let i = propertyIndex(key, in: schema) else { throw Failure.unknownProperty(key, available: schema.map(\.name)) }
                if schema[i].type == .title {
                    // 标题也可以写在字段里（列名是“名称”之类的）
                    let t: String
                    switch input {
                    case .text(let s): t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .number(let n): t = NoteDatabase.formatNumber(n)
                    case .null: t = ""
                    default: throw Failure.badValue(property: schema[i].name, type: .title, value: input.shown)
                    }
                    if t.isEmpty { continue }
                    if rowTitle.isEmpty { rowTitle = t } else if t != rowTitle { throw Failure.titleConflict(rowTitle, t) }
                    continue
                }
                if let v = try value(input, for: &schema[i], created: &created, now: now, calendar: calendar, lib: lib) {
                    props[schema[i].id] = v
                }
            }
            guard !rowTitle.isEmpty else { throw Failure.emptyTitle }
            // 编号：接着现有的（连同最近删除里的）最大号往下编
            if schema.contains(where: { $0.type == .uniqueID }) {
                let existing = lib.rows(of: db.id) + store.loadTrash().filter { $0.meta.parent == db.id }
                NoteDatabase.assignUniqueIDs(&props, schema: schema, existing: existing)
            }
            if !created.isEmpty {
                db.meta.schema = schema
                db = try writeInLock(store, db, lib: lib)
                lib.upsert(db)
            }
            let row = try createInLock(store, lib: lib, title: rowTitle, parent: db.id, icon: icon,
                                       blocks: Self.blocks(fromMarkdown: markdown ?? "", title: rowTitle),
                                       props: props.isEmpty ? nil : props, now: now)
            lib.upsert(row)
            return Result(page: row, library: lib, parent: db, createdOptions: created)
        }
    }

    /// 列：先按名字（一样、不分大小写），再按 id
    static func propertyIndex(_ key: String, in schema: [NoteProperty]) -> Int? {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return schema.firstIndex { $0.name == k }
            ?? schema.firstIndex { $0.name.caseInsensitiveCompare(k) == .orderedSame }
            ?? schema.firstIndex { $0.id == k }
    }

    /// 传进来的值换成存的写法；nil 是空着不填。单选 / 多选 / 状态要新建选项时改 prop（created 里记一笔）。
    /// 关联的行在 lib 里按 id 或标题找
    static func value(_ input: Input, for prop: inout NoteProperty, created: inout [String], now: Date,
                      calendar: Calendar, lib: NoteLibrary = NoteLibrary(pages: [])) throws -> NoteValue? {
        let name = prop.name, type = prop.type
        func bad(_ shown: String) -> Failure { .badValue(property: name, type: type, value: shown) }
        if input == .null { return nil }
        switch type {
        case .title:
            return nil
        case .rollup, .formula, .createdTime, .editedTime, .uniqueID:
            throw Failure.readOnly(property: name, type: type)
        case .relation:
            let refs: [String]
            switch input {
            case .list(let l): refs = l
            case .text(let s): refs = [s]
            default: throw bad(input.shown)
            }
            guard let target = prop.target, !target.isEmpty else { throw bad(input.shown) }
            let rows = lib.rows(of: target)
            var ids: [String] = []
            for ref in refs {
                let t = ref.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                func same(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(t) == .orderedSame }
                guard let row = rows.first(where: { $0.id == t }) ?? rows.first(where: { same($0.meta.title) }) else { throw bad(t) }
                if !ids.contains(row.id) { ids.append(row.id) }
            }
            return ids.isEmpty ? nil : .list(ids)
        case .text, .url, .email, .phone:
            switch input {
            case .text(let s):
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                return t.isEmpty ? nil : .text(t)
            case .number(let n): return .text(NoteDatabase.formatNumber(n))
            case .bool(let b): return .text(b ? "true" : "false")
            case .list(let l): return l.isEmpty ? nil : .text(l.joined(separator: ", "))
            case .null: return nil
            }
        case .number:
            switch input {
            case .number(let n):
                guard n.isFinite else { throw bad(input.shown) }
                return .number(n)
            case .text(let s):
                let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "_", with: "")
                if t.isEmpty { return nil }
                guard let n = Double(t), n.isFinite else { throw bad(s) }
                return .number(n)
            default: throw bad(input.shown)
            }
        case .checkbox:
            switch input {
            case .bool(let b): return .bool(b)
            case .number(let n) where n == 0 || n == 1: return .bool(n == 1)
            case .text(let s):
                switch s.trimmingCharacters(in: .whitespaces).lowercased() {
                case "true", "yes", "y", "1", "on", "checked", "done", "x", "✓", "✔", "是", "对": return .bool(true)  // l10n:keep 识别的写法
                case "false", "no", "n", "0", "off", "unchecked", "否", "不是": return .bool(false)  // l10n:keep 识别的写法
                case "": return nil
                default: throw bad(s)
                }
            default: throw bad(input.shown)
            }
        case .date:
            guard case .text(let s) = input else { throw bad(input.shown) }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { return nil }
            // 和任务的截止一样的写法，存成 2026-12-20 或 2026-12-20T15:00
            guard let due = TaskDates.parseDue(t, now: now, calendar: calendar) else { throw bad(s) }
            return .text(due.text)
        case .select, .status:
            let pick: String?
            switch input {
            case .text(let s): pick = s
            case .number(let n): pick = NoteDatabase.formatNumber(n)
            case .list(let l):
                guard l.count <= 1 else { throw bad(input.shown) }
                pick = l.first
            default: throw bad(input.shown)
            }
            guard let option = pick?.trimmingCharacters(in: .whitespacesAndNewlines), !option.isEmpty else { return nil }
            return .text(self.option(option, in: &prop, created: &created).id)
        case .multiSelect:
            let names: [String]
            switch input {
            case .list(let l): names = l
            case .text(let s): names = s.components(separatedBy: CharacterSet(charactersIn: ",，"))  // l10n:keep 分隔符
            case .number(let n): names = [NoteDatabase.formatNumber(n)]
            default: throw bad(input.shown)
            }
            var ids: [String] = []
            for n in names {
                let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                let id = option(t, in: &prop, created: &created).id
                if !ids.contains(id) { ids.append(id) }
            }
            return ids.isEmpty ? nil : .list(ids)
        }
    }

    /// 按名字找选项（不分大小写，也认选项 id）；没有就新建一个，颜色接着用下一种（状态的新选项放进“未开始”）
    static func option(_ name: String, in prop: inout NoteProperty, created: inout [String]) -> NoteSelectOption {
        if let o = prop.options.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) ?? prop.option(name) { return o }
        var id = NoteID.make(length: 6)
        while prop.options.contains(where: { $0.id == id }) { id = NoteID.make(length: 6) }
        let o = NoteSelectOption(id: id, name: name, color: NoteColor.next(after: prop.options.map(\.color)),
                                 group: prop.type == .status ? .todo : nil)
        prop.options.append(o)
        created.append("\(prop.name): \(name)")
        return o
    }

    // MARK: 小工具

    /// Markdown → 块。开头的一级标题和页面标题一样时去掉（标题在元数据里，不然会显示两遍）
    public static func blocks(fromMarkdown markdown: String, title: String?) -> [NoteBlock] {
        var blocks = NoteMarkdown.blocks(from: markdown)
        if let title, let first = blocks.first, first.kind == .heading1, first.indent == 0,
           NoteInline.plain(first.text).trimmingCharacters(in: .whitespaces)
            .caseInsensitiveCompare(title.trimmingCharacters(in: .whitespaces)) == .orderedSame {
            blocks.removeFirst()
        }
        return blocks
    }

    /// 图标只能是一个 emoji；空的当没写
    static func checkedIcon(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        guard t.count == 1, let ch = t.first, ch.isEmojiIcon || ch.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) else {
            throw Failure.badIcon(raw)
        }
        return t
    }

    /// 锁里新建：排在同一个上级下面最后，id 不和已有的、最近删除里的重复（和 NoteStore.create 一样，只是不再拿锁）
    static func createInLock(_ store: NoteStore, lib: NoteLibrary, title: String, parent: String?, icon: String?,
                             blocks: [NoteBlock], props: [String: NoteValue]? = nil, now: Date) throws -> NotePage {
        let order = (lib.pages.values.filter { $0.meta.parent == parent }.map(\.meta.order).max() ?? 0) + 1
        var id = NoteID.make()
        while Paths.exists(store.path(for: id)) || Paths.exists(store.trashPath(for: id)) { id = NoteID.make() }
        let meta = NoteMeta(id: id, title: title, icon: icon, parent: parent, kind: .page, created: now, order: order, props: props)
        return try writeInLock(store, NotePage(meta: meta, blocks: blocks), touch: false, lib: lib)
    }

    /// 锁里写一个页面。子页面入口里写的标题从 lib 里查
    @discardableResult
    static func writeInLock(_ store: NoteStore, _ page: NotePage, touch: Bool = true, lib: NoteLibrary) throws -> NotePage {
        try store.writeHoldingLock(page, touch: touch, titles: { lib.title($0) })
    }
}
