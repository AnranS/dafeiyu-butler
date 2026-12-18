import Foundation

// MCP 里的笔记（像 Notion 那样的页面、子页面、数据库；本机的 Markdown 文件，见 NoteStore）：
// list_notes、search_notes、get_note（只读），create_note、append_to_note、update_note、add_database_row（写）。
// 写入的工具只改用户自己的笔记，不能删页面（要删在 App 里删）；整段替换正文之前先留一份旧版本。
// 时间都是带本地时区的 ISO 8601；数据库里的值按 JSON 原本的类型给（勾选框 true / false、数字、选项名）。

// MARK: - JSON（MCP 和命令行 --json 共用；字段只增不改）

/// 数据库里的一个值：勾选框是 true / false，数字是数字，单选、状态是选项名，多选是选项名的数组，
/// 日期是 2026-12-20 或 2026-12-20T15:00（和 add_database_row 收的写法一样）；关联是那些行的标题，
/// 编号有前缀时是 "TASK-12"、没有是数字，公式、汇总是算出来的（数字、文字、真假值、日期或数组；算错了的不列）
public enum NoteValueJSON: Encodable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), list([String])

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let s): try c.encode(s)
        case .number(let n): try c.encode(n)
        case .bool(let b): try c.encode(b)
        case .list(let l): try c.encode(l)
        }
    }

    /// 存着的值；空值返回 nil。关联、公式、汇总、创建 / 编辑时间要算，用 init?(row:prop:in:)
    public init?(_ value: NoteValue, _ prop: NoteProperty) {
        guard !value.isEmpty else { return nil }
        switch prop.type {
        case .checkbox:
            guard let b = value.bool ?? value.text.map({ ["true", "yes", "1"].contains($0.lowercased()) }) else { return nil }
            self = .bool(b)
        case .number:
            guard let n = value.number ?? value.text.flatMap(Double.init) else { return nil }
            self = .number(n)
        case .uniqueID:
            guard let n = value.number ?? value.text.flatMap(Double.init) else { return nil }
            let prefix = (prop.prefix ?? "").trimmingCharacters(in: .whitespaces)
            self = prefix.isEmpty ? .number(n) : .string(NoteDatabase.uniqueIDText(Int(n), prefix: prefix))
        case .select, .status:
            guard let id = value.text else { return nil }
            self = .string(prop.option(id)?.name ?? id)
        case .multiSelect:
            let ids = value.list ?? value.text.map { [$0] } ?? []
            self = .list(ids.map { prop.option($0)?.name ?? $0 })
        case .title, .text, .url, .date, .email, .phone, .createdTime, .editedTime:
            guard let s = value.text else { return nil }
            self = .string(s)
        case .relation, .rollup, .formula:
            return nil
        }
    }

    /// 一行在某一列上的值（关联写标题，公式、汇总写算出来的）；空的、算错了的返回 nil
    public init?(row: NotePage, prop: NoteProperty, in ctx: NoteDatabaseContext) {
        switch prop.type {
        case .relation:
            let titles = ctx.related(row, prop).map(\.displayTitle)
            guard !titles.isEmpty else { return nil }
            self = .list(titles)
        case .formula, .rollup:
            guard let j = Self.computed(ctx.computed(row, prop), ctx: ctx) else { return nil }
            self = j
        default:
            guard let v = NoteDatabase.value(row, prop, in: ctx), let j = NoteValueJSON(v, prop) else { return nil }
            self = j
        }
    }

    static func computed(_ v: NoteFormula.Value, ctx: NoteDatabaseContext) -> NoteValueJSON? {
        switch v {
        case .number(let n): return .number(n)
        case .text(let s): return s.isEmpty ? nil : .string(s)
        case .bool(let b): return .bool(b)
        case .date(let d, let time): return .string(NoteFormula.dateText(d, time: time, calendar: ctx.calendar, separator: "T"))
        case .list(let l):
            let items = l.map { NoteFormula.text($0, calendar: ctx.calendar) }.filter { !$0.isEmpty }
            return items.isEmpty ? nil : .list(items)
        case .empty, .error: return nil
        }
    }

    /// 一行在各列上的值（列名 → 值；空的、标题列不列）
    static func values(_ row: NotePage, schema: [NoteProperty], in ctx: NoteDatabaseContext) -> [String: NoteValueJSON] {
        var out: [String: NoteValueJSON] = [:]
        for p in schema where p.type != .title {
            guard out[p.name] == nil, let j = NoteValueJSON(row: row, prop: p, in: ctx) else { continue }
            out[p.name] = j
        }
        return out
    }
}

enum NoteJSONFormat {
    static func date(_ d: Date) -> String { TaskDates.isoString(d, calendar: .current) }

    /// page、database，或者 row（数据库里的一行，也是一个页面）
    static func kind(_ page: NotePage, in lib: NoteLibrary) -> String {
        page.isDatabase ? "database" : lib.isRow(page) ? "row" : "page"
    }

    /// 上级们的标题：“工作 / 周会”；顶层的是 nil
    static func path(_ page: NotePage, in lib: NoteLibrary) -> String? {
        let up = lib.path(to: page.id).dropLast().map(\.displayTitle)
        return up.isEmpty ? nil : up.joined(separator: " / ")
    }
}

/// 列表里的一个页面
public struct NoteSummaryJSON: Encodable, Sendable {
    public let id: String
    public let title: String
    let icon: String?
    let kind: String
    let parent: String?
    /// 上级们的标题（按标题搜的结果里有）
    let path: String?
    let updated: String
    /// 子页面有几个；数据库是有几行
    let childCount: Int
    let favorite: Bool?
    /// 命令行树状列表里的层级（0 是最外层）
    let depth: Int?

    public init(_ page: NotePage, in lib: NoteLibrary, withPath: Bool = false, depth: Int? = nil) {
        id = page.id
        title = page.displayTitle
        icon = page.meta.icon
        kind = NoteJSONFormat.kind(page, in: lib)
        parent = page.meta.parent
        path = withPath ? NoteJSONFormat.path(page, in: lib) : nil
        updated = NoteJSONFormat.date(page.meta.updated)
        childCount = page.isDatabase ? lib.rows(of: page.id).count : lib.children(of: page.id).count
        favorite = page.meta.favorite ? true : nil
        self.depth = depth
    }
}

/// 数据库里的一行
public struct NoteRowJSON: Encodable, Sendable {
    let id: String
    let title: String
    let icon: String?
    /// 列名 → 值（空的不列）
    let values: [String: NoteValueJSON]
    let updated: String

    public init(_ row: NotePage, schema: [NoteProperty], in ctx: NoteDatabaseContext) {
        id = row.id
        title = row.displayTitle
        icon = row.meta.icon
        values = NoteValueJSON.values(row, schema: schema, in: ctx)
        updated = NoteJSONFormat.date(row.meta.updated)
    }
}

/// 数据库：列、视图、行
public struct NoteDatabaseJSON: Encodable, Sendable {
    struct Property: Encodable, Sendable {
        let id: String
        let name: String
        /// title、text、number、select、multiSelect、status、date、checkbox、url、email、phone、relation、rollup、formula、
        /// createdTime、editedTime、uniqueID
        let type: String
        /// 单选 / 多选 / 状态的选项名
        let options: [String]?
        /// 自动算出来的（公式、汇总、创建 / 编辑时间、编号）：add_database_row 不能填
        let readOnly: Bool?
        /// 关联：连到的数据库的 id
        let relatedDatabase: String?
        /// 公式的表达式
        let formula: String?
    }

    struct Sort: Encodable, Sendable {
        let property: String
        let ascending: Bool
    }

    struct Filter: Encodable, Sendable {
        let property: String
        let op: String
        let value: String?
    }

    struct View: Encodable, Sendable {
        let name: String
        /// table、board、list、gallery、calendar
        let type: String
        /// 按哪一列分组（看板是分列）
        let groupBy: String?
        let sorts: [Sort]?
        let filters: [Filter]?
        /// 这个视图里藏起来的列
        let hidden: [String]?
    }

    let properties: [Property]
    let views: [View]
    let totalRows: Int
    let returnedRows: Int
    /// 按第一个视图的排序（不筛选，全部的行）
    let rows: [NoteRowJSON]

    public init(_ db: NotePage, in lib: NoteLibrary, maxRows: Int = 200) {
        let schema = NoteDatabase.normalized(db.meta.schema)
        func name(_ id: String) -> String? { schema.first { $0.id == id }?.name }
        properties = schema.map { p in
            let options = p.type == .status ? NoteDatabase.statusOrdered(p.options) : p.options
            return Property(id: p.id, name: p.name, type: p.type.rawValue, options: options.isEmpty ? nil : options.map(\.name),
                            readOnly: p.type.isReadOnly ? true : nil, relatedDatabase: p.type == .relation ? p.target : nil,
                            formula: p.type == .formula ? p.formula : nil)
        }
        views = (db.meta.views ?? []).map { v in
            let sorts = v.sorts.compactMap { s in name(s.prop).map { Sort(property: $0, ascending: s.ascending) } }
            let filters = v.filters.compactMap { f -> Filter? in
                guard let p = schema.first(where: { $0.id == f.prop }) else { return nil }
                // 单选 / 多选的条件存的是选项 id
                let value = p.type.hasOptions ? (p.option(f.value)?.name ?? f.value) : f.value
                return Filter(property: p.name, op: f.op.rawValue, value: f.op.needsValue ? value : nil)
            }
            let hidden = v.hidden.compactMap(name)
            return View(name: v.name, type: v.type.rawValue,
                        groupBy: NoteDatabase.groupProperty(v, schema: schema)?.name,
                        sorts: sorts.isEmpty ? nil : sorts, filters: filters.isEmpty ? nil : filters, hidden: hidden.isEmpty ? nil : hidden)
        }
        let order = NoteView(name: "", type: .table, sorts: db.meta.views?.first?.sorts ?? [])
        let ctx = NoteDatabaseContext(library: lib)
        let all = NoteDatabase.query(lib.rows(of: db.id), schema: schema, view: order, in: ctx)
        totalRows = all.count
        rows = all.prefix(max(0, maxRows)).map { NoteRowJSON($0, schema: schema, in: ctx) }
        returnedRows = rows.count
    }
}

/// 一个页面的全部：元数据、正文（Markdown）、子页面；数据库里的一行带各列的值；数据库带列、视图和行
public struct NoteDetailJSON: Encodable, Sendable {
    let id: String
    let title: String
    let icon: String?
    let kind: String
    let parent: String?
    let path: String?
    let created: String
    let updated: String
    let favorite: Bool?
    /// 数据库里的一行：列名 → 值
    let properties: [String: NoteValueJSON]?
    /// 正文（Markdown）。数据库没有正文
    public let markdown: String?
    let children: [NoteSummaryJSON]?
    let database: NoteDatabaseJSON?
    /// 留着的旧版本有几份（整段替换、别处同时改过时留的）
    let historyVersions: Int?

    public init(_ page: NotePage, in lib: NoteLibrary, store: NoteStore? = nil, maxRows: Int = 200) {
        id = page.id
        title = page.displayTitle
        icon = page.meta.icon
        kind = NoteJSONFormat.kind(page, in: lib)
        parent = page.meta.parent
        path = NoteJSONFormat.path(page, in: lib)
        created = NoteJSONFormat.date(page.meta.created)
        updated = NoteJSONFormat.date(page.meta.updated)
        favorite = page.meta.favorite ? true : nil
        if lib.isRow(page), let db = page.meta.parent.flatMap({ lib[$0] }) {
            properties = NoteValueJSON.values(page, schema: NoteDatabase.normalized(db.meta.schema), in: NoteDatabaseContext(library: lib))
        } else {
            properties = nil
        }
        markdown = page.isDatabase && page.blocks.isEmpty ? nil : NoteMarkdown.markdown(from: page.blocks, title: { lib.title($0) })
        let kids = lib.children(of: page.id)
        children = kids.isEmpty ? nil : kids.map { NoteSummaryJSON($0, in: lib) }
        database = page.isDatabase ? NoteDatabaseJSON(page, in: lib, maxRows: maxRows) : nil
        let versions = store?.history(of: page.id).count ?? 0
        historyVersions = versions > 0 ? versions : nil
    }
}

/// 搜索结果里的一个
public struct NoteHitJSON: Encodable, Sendable {
    let id: String
    let title: String
    let icon: String?
    let kind: String
    let path: String?
    /// 命中的那个词前后的一段
    let snippet: String?
    let titleMatch: Bool?
    let updated: String

    public init(_ hit: NoteSearchHit, in lib: NoteLibrary) {
        id = hit.id
        title = hit.title
        icon = hit.icon
        kind = lib[hit.id].map { NoteJSONFormat.kind($0, in: lib) } ?? "page"
        path = lib[hit.id].flatMap { NoteJSONFormat.path($0, in: lib) }
        snippet = hit.snippet.isEmpty ? nil : hit.snippet
        titleMatch = hit.titleMatch ? true : nil
        updated = NoteJSONFormat.date(hit.updated)
    }
}

// MARK: - 工具

extension PomeloMCP {
    /// 笔记的工具。store 每次调用时取（测试里换成临时文件夹）
    public static func noteTools(store: @escaping @Sendable () -> NoteStore) -> [MCPTool] {
        [listNotes(store), searchNotes(store), getNote(store), createNote(store), appendToNote(store), updateNote(store),
         addDatabaseRow(store)]
    }

    static let noteIDSchema = MCPSchema.string("Note id (from list_notes, search_notes or get_note), e.g. \"k3j2m8x4q9ab\". An exact title also works if it is unique.")
    static let markdownHelp = "Markdown: # / ## / ### headings, - bullets, 1. numbered lists, - [ ] / - [x] to-dos, > quotes, ``` code blocks, ---, **bold**, *italic*, `code`, ~~strike~~, ==highlight==, [links](https://…), [Note title](notes://<note id>) to mention another note; indent list items by two spaces to nest them. GitHub pipe tables (| a | b | then | --- | --- |) become simple table blocks (use a database for structured data); [TOC] on its own line is a table of contents; <details><summary>Title</summary> … </details> is a toggle (put <h2>Title</h2> inside the summary for a toggle heading); a line <!-- color: red --> (or red_background; gray, brown, orange, yellow, green, blue, purple, pink, red) colors the block right after it."

    /// 笔记的错误换成给模型看的英文（说清楚怎么改）
    static func noteEnglish(_ e: Error) -> String {
        if let f = e as? NoteEdits.Failure {
            switch f {
            case .notFound(let ref, let near):
                return "No note with id or title '\(ref)'." + (near.isEmpty ? "" : " Did you mean: \(near.joined(separator: "; "))?")
                    + " Call search_notes or list_notes to find note ids."
            case .ambiguous(let ref, let c):
                return "Several notes are titled '\(ref)'; pass the id instead: \(c.joined(separator: "; "))."
            case .emptyTitle: return "`title` must not be empty."
            case .emptyContent: return "`content` is empty: pass the Markdown to add."
            case .badIcon(let s): return "`icon` must be a single emoji, e.g. \"📝\" (got '\(s)')."
            case .isDatabase(let t):
                return "'\(t)' is a database: its content is rows, not text. Use add_database_row to add a row (get_note lists its columns and rows); update_note can still rename it."
            case .notDatabase(let t):
                return "'\(t)' is a page, not a database. Use create_note with `parent` to add a sub-page, or append_to_note to add to its text."
            case .unknownProperty(let k, let names):
                return "The database has no column '\(k)'. Its columns are: \(names.joined(separator: ", ")). Columns that don't exist yet can only be added in the Dafeiyu app."
            case .badValue(let p, let type, let v):
                return "Column '\(p)' is a \(type.rawValue) column and cannot take '\(v)'. " + valueHelp(type)
            case .readOnly(let p, let type):
                return "Column '\(p)' is a \(type.rawValue) column: its value is computed automatically and cannot be set. Leave it out."
            case .titleConflict(let a, let b):
                return "The row title is given twice ('\(a)' and '\(b)'); pass it once as `title`."
            case .nothingToChange:
                return "Nothing to change: pass at least one of `title`, `content` or `icon` besides `id`."
            case .noTemplate(let ref, let available):
                return "No template '\(ref)'. Available templates (id, then name): \(available.joined(separator: "; "))."
            }
        }
        if let e = e as? NoteError {
            switch e {
            case .badID(let id): return "Invalid note id '\(id)'."
            case .notFound(let id): return "No note with id '\(id)'. Call search_notes or list_notes to find note ids."
            case .notDatabase(let id): return "'\(id)' is not a database."
            case .invalid(let message): return message
            }
        }
        return (e as? LocalizedError)?.errorDescription ?? "\(e)"
    }

    static func valueHelp(_ type: NotePropertyType) -> String {
        switch type {
        case .number: return "Pass a number, e.g. 3 or 2.5."
        case .checkbox: return "Pass true or false."
        case .date: return "Pass a date like 2026-12-20 or 2026-12-20T15:00 (today, tomorrow, +3d also work)."
        case .select, .status: return "Pass one option name (a new name adds a new option)."
        case .multiSelect: return "Pass a list of option names (new names add new options)."
        case .relation: return "Pass a list of row titles or row ids from the related database (get_note on that database lists them)."
        case .rollup, .formula, .createdTime, .editedTime, .uniqueID: return "This column is computed automatically; leave it out."
        case .title, .text, .url, .email, .phone: return "Pass a string."
        }
    }

    /// 笔记出的错都换成给模型看的英文
    static func withEnglishErrors<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let e as MCPToolError {
            throw e
        } catch {
            throw MCPToolError(noteEnglish(error))
        }
    }

    /// 不去掉前后空白的字符串参数（Markdown 开头的缩进有意义）；传了别的类型算错
    static func markdownArg(_ args: MCPArguments, _ key: String) throws -> String? {
        guard let v = args.raw[key], !(v is NSNull) else { return nil }
        guard let s = v as? String else { throw MCPToolError("`\(key)` must be a string of Markdown.") }
        return s
    }

    // MARK: - list_notes

    struct NoteRefOut: Encodable {
        let id: String
        let title: String
        let kind: String
    }

    struct NoteListOut: Encodable {
        let parent: NoteRefOut?
        let query: String?
        let total: Int
        let returned: Int
        let notes: [NoteSummaryJSON]
        let note: String?
    }

    static func listNotes(_ store: @escaping @Sendable () -> NoteStore) -> MCPTool {
        MCPTool(
            name: "list_notes", title: L("笔记列表"),
            description: """
            The user's notes in Dafeiyu: a local, Notion-like notebook of pages (pages can contain sub-pages) and databases \
            (tables whose rows are pages too), stored as Markdown files on this Mac. Without arguments lists the top-level \
            pages; with `parent` the sub-pages of that page, or the rows of a database; with `query` every note whose title \
            contains the text, anywhere (or anywhere under `parent`). Each item has id, title, icon, kind (page, database, or \
            row = a page inside a database), parent id, last update and childCount (sub-pages, or rows for a database). Use \
            search_notes to search the text of the notes and get_note to read one.
            """,
            inputSchema: MCPSchema.object([
                "parent": MCPSchema.string("Only what is inside this page or database (id, or exact title if unique)."),
                "query": MCPSchema.string("Only notes whose title contains this text (case-insensitive), at any depth."),
                "limit": MCPSchema.integer("Maximum number of notes to return (default 100).", minimum: 1, maximum: 500),
            ])
        ) { args in
            try withEnglishErrors {
                let s = store()
                let lib = NoteLibrary(pages: s.loadAll())
                let parent = try args.string("parent").map { try NoteEdits.resolve($0, in: lib) }
                let query = args.string("query")
                var list: [NotePage]
                var note: String?
                if let query {
                    let pool = parent.map { p in s.descendants(of: p.id, in: Array(lib.pages.values)).dropFirst().compactMap { lib[$0] } }
                        ?? Array(lib.pages.values)
                    list = pool.filter { $0.meta.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                        .sorted { $0.meta.updated > $1.meta.updated }
                    if list.isEmpty { note = "No note title contains '\(query)'. search_notes also searches the text of the notes." }
                } else if let parent {
                    list = parent.isDatabase ? lib.rows(of: parent.id) : lib.children(of: parent.id)
                    if list.isEmpty { note = parent.isDatabase ? "The database has no rows yet." : "This page has no sub-pages." }
                } else {
                    list = lib.roots
                    if list.isEmpty { note = "No notes yet. create_note adds one." }
                }
                let limit = min(max(args.int("limit") ?? 100, 1), 500)
                return try .json(NoteListOut(
                    parent: parent.map { NoteRefOut(id: $0.id, title: $0.displayTitle, kind: NoteJSONFormat.kind($0, in: lib)) },
                    query: query, total: list.count, returned: min(limit, list.count),
                    notes: list.prefix(limit).map { NoteSummaryJSON($0, in: lib, withPath: query != nil) }, note: note))
            }
        }
    }

    // MARK: - search_notes

    struct NoteSearchOut: Encodable {
        let query: String
        let total: Int
        let returned: Int
        let results: [NoteHitJSON]
        let note: String?
    }

    static func searchNotes(_ store: @escaping @Sendable () -> NoteStore) -> MCPTool {
        MCPTool(
            name: "search_notes", title: L("搜索笔记"),
            description: """
            Full-text search of the user's Dafeiyu notes: titles, page text and the values in database rows (case-insensitive; \
            the query is matched as one phrase, so use a short phrase or a single word). Title matches come first, then the \
            most recently updated. Each result has the note id, title, kind, where it is (path) and a snippet around the \
            match. Use get_note with the id to read the whole note.
            """,
            inputSchema: MCPSchema.object([
                "query": MCPSchema.string("Text to look for."),
                "limit": MCPSchema.integer("Maximum number of results (default 20).", minimum: 1, maximum: 100),
            ], required: ["query"])
        ) { args in
            guard let q = args.string("query") else { throw MCPToolError("`query` is required.") }
            let lib = NoteLibrary(pages: store().loadAll())
            let hits = lib.search(q, limit: Int.max)
            let limit = min(max(args.int("limit") ?? 20, 1), 100)
            return try .json(NoteSearchOut(query: q, total: hits.count, returned: min(limit, hits.count),
                                           results: hits.prefix(limit).map { NoteHitJSON($0, in: lib) },
                                           note: hits.isEmpty ? "No note contains '\(q)'. Try a shorter phrase, or list_notes to browse." : nil))
        }
    }

    // MARK: - get_note

    static func getNote(_ store: @escaping @Sendable () -> NoteStore) -> MCPTool {
        MCPTool(
            name: "get_note", title: L("读笔记"),
            description: """
            Read one note from the user's Dafeiyu notes. For a page: title, icon, where it is (path), timestamps, its sub-pages \
            and the whole body as Markdown (callouts are <aside> blocks, toggles are <details> blocks, sub-page links \
            look like [Title](<id>.md), mentions of other notes inside text look like [Title](notes://<id>), attached files \
            look like [📎 name](assets/…), tables are pipe tables, [TOC] is a table of contents and <!-- color: … --> lines \
            color the next block). For a database row: also its column values. For a database: its columns (with types \
            and select options), views, and rows with their values (up to max_rows, with the total count). Read a note before \
            rewriting it with update_note.
            """,
            inputSchema: MCPSchema.object([
                "id": noteIDSchema,
                "max_rows": MCPSchema.integer("For a database: how many rows to return (default 200).", minimum: 1, maximum: 1000),
            ], required: ["id"])
        ) { args in
            guard let ref = args.string("id") else { throw MCPToolError("`id` is required (a note id from list_notes or search_notes).") }
            return try withEnglishErrors {
                let s = store()
                let lib = NoteLibrary(pages: s.loadAll())
                let page = try NoteEdits.resolve(ref, in: lib)
                return try .json(NoteDetailJSON(page, in: lib, store: s, maxRows: min(max(args.int("max_rows") ?? 200, 1), 1000)))
            }
        }
    }

    // MARK: - create_note

    struct NoteWriteOut: Encodable {
        let note: NoteSummaryJSON
        /// append_to_note：加了几块
        let addedBlocks: Int?
        /// update_note：改了哪些（title、icon、body）
        let changed: [String]?
        /// update_note：换正文之前留了旧版本
        let historySaved: Bool?
        let message: String?
    }

    static func createNote(_ store: @escaping @Sendable () -> NoteStore) -> MCPTool {
        MCPTool(
            name: "create_note", title: L("新建笔记"),
            description: """
            Create a page in the user's Dafeiyu notes, for example to save meeting notes, a plan, research findings or a \
            summary the user asked for. `content` is the body as \(markdownHelp) Don't repeat the title as a heading at the \
            top (a leading # heading equal to the title is dropped). With `parent` the page is created inside that page and a \
            link to it is added at the end of the parent; to add a row to a database use add_database_row instead. With \
            `template` the page starts from one of the user's Dafeiyu templates (its headings, to-dos and icon; `content` is \
            added after it, and `title` may be omitted to use the template's dated title). The user sees the new page in the \
            Dafeiyu app right away. Returns the new note with its id.
            """,
            inputSchema: MCPSchema.object([
                "title": MCPSchema.string("Title of the new page. Required unless `template` is given."),
                "content": MCPSchema.string("Body of the page as Markdown."),
                "parent": MCPSchema.string("Create it inside this page (id, or exact title if unique). Default: top level."),
                "icon": MCPSchema.string("One emoji shown before the title, e.g. \"📝\"."),
                "template": MCPSchema.string("""
                    Start from a template: meeting, weekly, reading, project, journal, todo, or the databases tasks (a task \
                    board) and books (a reading list; no `content` allowed for databases), or the exact name or id of a \
                    template the user saved. An unknown name returns the list of available templates.
                    """),
            ], required: []),
            annotations: .localWrite(idempotent: false)
        ) { args in
            let title = args.string("title") ?? ""
            let templateRef = args.string("template")
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || templateRef != nil else {
                throw MCPToolError("`title` is required (or pass `template` to use the template's title).")
            }
            let content = try markdownArg(args, "content")
            return try withEnglishErrors {
                let s = store()
                let template = try templateRef.map { try NoteEdits.template($0, store: s) }
                let r = try NoteEdits.create(s, title: title, markdown: content, parent: args.string("parent"), icon: args.string("icon"),
                                             template: template)
                return try .json(NoteWriteOut(
                    note: NoteSummaryJSON(r.page, in: r.library, withPath: true), addedBlocks: nil, changed: nil, historySaved: nil,
                    message: r.parent.map { "Created inside '\($0.displayTitle)'; a link to the new page was added at the end of that page." }))
            }
        }
    }

    // MARK: - append_to_note

    static func appendToNote(_ store: @escaping @Sendable () -> NoteStore) -> MCPTool {
        MCPTool(
            name: "append_to_note", title: L("追加到笔记"),
            description: """
            Add Markdown to the end of a page in the user's Dafeiyu notes, leaving what is already there untouched: the safe \
            way to add to an existing note (a log entry, new findings, more to-dos). `content` is \(markdownHelp) Works for \
            pages and database rows; for a database itself use add_database_row. Returns the note and how many blocks were added.
            """,
            inputSchema: MCPSchema.object([
                "id": noteIDSchema,
                "content": MCPSchema.string("Markdown to add at the end."),
            ], required: ["id", "content"]),
            annotations: .localWrite(idempotent: false)
        ) { args in
            guard let ref = args.string("id") else { throw MCPToolError("`id` is required (a note id from list_notes or search_notes).") }
            guard let content = try markdownArg(args, "content"), !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("`content` is required: the Markdown to add.")
            }
            return try withEnglishErrors {
                let r = try NoteEdits.append(store(), to: ref, markdown: content)
                return try .json(NoteWriteOut(note: NoteSummaryJSON(r.page, in: r.library, withPath: true), addedBlocks: r.added,
                                              changed: nil, historySaved: nil, message: nil))
            }
        }
    }

    // MARK: - update_note

    static func updateNote(_ store: @escaping @Sendable () -> NoteStore) -> MCPTool {
        MCPTool(
            name: "update_note", title: L("改写笔记"),
            description: """
            Rename a note in the user's Dafeiyu notes, change its icon, or replace its whole body with new Markdown. Before the \
            body is replaced, the current version is saved to the note's version history in Dafeiyu, so nothing is lost; still, \
            read the note with get_note first, keep what should stay, and prefer append_to_note when you only add something. \
            `content` is \(markdownHelp) Only the fields you pass change. A database can be renamed but has no body to \
            replace (add rows with add_database_row). Notes cannot be deleted over MCP.
            """,
            inputSchema: MCPSchema.object([
                "id": noteIDSchema,
                "title": MCPSchema.string("New title."),
                "content": MCPSchema.string("New body as Markdown, replacing the whole current body (the previous version is saved to the note's history first)."),
                "icon": MCPSchema.nullableString("New icon (one emoji), or null / \"\" to remove it."),
            ], required: ["id"]),
            annotations: .localWrite(idempotent: true)
        ) { args in
            guard let ref = args.string("id") else { throw MCPToolError("`id` is required (a note id from list_notes or search_notes).") }
            let title: String? = args.has("title") ? ((args.raw["title"] as? String) ?? "") : nil
            let content = try markdownArg(args, "content")
            let icon: String?? = args.has("icon") ? .some(args.isCleared("icon") ? nil : args.string("icon")) : nil
            return try withEnglishErrors {
                let r = try NoteEdits.update(store(), ref, title: title, markdown: content, icon: icon)
                return try .json(NoteWriteOut(
                    note: NoteSummaryJSON(r.page, in: r.library, withPath: true), addedBlocks: nil, changed: r.changed,
                    historySaved: r.historySaved ? true : nil,
                    message: r.changed.isEmpty ? "Nothing changed: the note already looks like that."
                        : r.historySaved ? "The previous version was saved to the note's history." : nil))
            }
        }
    }

    // MARK: - add_database_row

    struct NoteRowOut: Encodable {
        let row: NoteRowJSON
        let database: NoteRefOut
        /// 新建的选项（“列: 选项”）
        let createdOptions: [String]?
    }

    static func addDatabaseRow(_ store: @escaping @Sendable () -> NoteStore) -> MCPTool {
        MCPTool(
            name: "add_database_row", title: L("数据库加一行"),
            description: """
            Add a row to a database in the user's Dafeiyu notes (a reading list, a project tracker, ...). Call get_note on the \
            database first to see its columns. `properties` maps column names (case-insensitive) to values: text, url, email and \
            phone take a string, number a number, checkbox true or false, date "2026-12-20" or "2026-12-20T15:00" (today, \
            tomorrow, +3d also work), select and status one option name, multiSelect a list of option names, relation a list of \
            row titles or ids from the related database. Option names that don't exist yet are added to the column. Columns \
            marked readOnly (formula, rollup, created/edited time, unique ID) are computed and cannot be set; unique IDs are \
            numbered automatically. Unknown columns are an error (columns can only be added in the app). Each row is also a \
            page: `content` (Markdown) becomes its body. Returns the new row with its values.
            """,
            inputSchema: MCPSchema.object([
                "database": MCPSchema.string("The database (id, or exact title if unique)."),
                "title": MCPSchema.string("Title of the new row (the database's title column)."),
                "properties": [
                    "type": "object",
                    "description": "Column name → value, e.g. {\"Status\": \"In progress\", \"Tags\": [\"work\"], \"Due\": \"2026-12-20\", \"Pages\": 320, \"Read\": false}.",
                    "additionalProperties": ["type": ["string", "number", "boolean", "array", "null"], "items": ["type": "string"]] as [String: Any],
                ] as [String: Any],
                "content": MCPSchema.string("Body of the row's page as Markdown."),
            ], required: ["database", "title"]),
            annotations: .localWrite(idempotent: false)
        ) { args in
            guard let db = args.string("database") else { throw MCPToolError("`database` is required: the id of the database (list_notes shows kind: database).") }
            var props: [String: NoteEdits.Input] = [:]
            if let raw = args.raw["properties"], !(raw is NSNull) {
                guard let dict = raw as? [String: Any] else {
                    throw MCPToolError("`properties` must be an object mapping column names to values.")
                }
                for (key, value) in dict {
                    guard let input = NoteEdits.Input(json: value) else {
                        throw MCPToolError("Column '\(key)': pass a string, a number, true / false, or a list of strings.")
                    }
                    props[key] = input
                }
            }
            let content = try markdownArg(args, "content")
            return try withEnglishErrors {
                let r = try NoteEdits.addRow(store(), to: db, title: args.string("title") ?? "", properties: props, markdown: content)
                let database = r.parent ?? r.page
                return try .json(NoteRowOut(
                    row: NoteRowJSON(r.page, schema: NoteDatabase.normalized(database.meta.schema), in: NoteDatabaseContext(library: r.library)),
                    database: NoteRefOut(id: database.id, title: database.displayTitle, kind: "database"),
                    createdOptions: r.createdOptions.isEmpty ? nil : r.createdOptions))
            }
        }
    }
}
