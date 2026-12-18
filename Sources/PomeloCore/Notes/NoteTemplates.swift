import Foundation

// 模板：新建页面（或者往一个空页面里）套用的内容。
// - 自带的：会议记录、周报、读书笔记、项目计划、日记、待办清单，两个数据库（任务看板、读书清单）
// - 自己的：把一个页面“存为模板”。放在笔记文件夹的 .templates/<id>.md（和页面一样的格式，标题就是新页面的标题），
//   这一页的附件复制到 .templates/assets/<id>/，套用时再复制给新页面，正文里的路径跟着换
// 标题和正文里可以写 {{date}} / {{今天}}、{{now}} / {{现在}}、{{time}} / {{时间}}、{{weekday}} / {{星期}}，套用时换成当时的值

public struct NoteTemplate: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var icon: String?
    public var kind: NotePageKind
    /// 新页面的标题（可以带 {{date}} 这类变量）；空的就是“无标题”
    public var title: String
    public var blocks: [NoteBlock]
    public var schema: [NoteProperty]?
    public var views: [NoteView]?
    public var cover: String?
    /// 自带的（不能删）
    public var builtIn: Bool

    public init(id: String, name: String, icon: String?, kind: NotePageKind = .page, title: String = "", blocks: [NoteBlock] = [],
                schema: [NoteProperty]? = nil, views: [NoteView]? = nil, cover: String? = nil, builtIn: Bool = false) {
        self.id = id
        self.name = name
        self.icon = icon
        self.kind = kind
        self.title = title
        self.blocks = blocks
        self.schema = schema
        self.views = views
        self.cover = cover
        self.builtIn = builtIn
    }
}

public enum NoteTemplates {
    // MARK: 变量

    /// 标题、正文里的 {{date}} 这类变量换成 now 那一刻的值
    public static func expand(_ s: String, now: Date = Date()) -> String {
        guard s.contains("{{") else { return s }
        let date = NoteDatabase.formatDate(now)
        let time = String(NoteDatabase.formatDate(now, withTime: true).suffix(5))
        let weekday: String = {
            let f = DateFormatter()
            f.locale = Locale(identifier: L10n.isEnglish ? "en_US" : "zh_CN")
            f.dateFormat = "EEEE"
            return f.string(from: now)
        }()
        var out = s
        let values: [([String], String)] = [
            (["{{date}}", "{{今天}}"], date),  // l10n:keep 模板变量
            (["{{now}}", "{{现在}}"], date + " " + time),  // l10n:keep 模板变量
            (["{{time}}", "{{时间}}"], time),  // l10n:keep 模板变量
            (["{{weekday}}", "{{星期}}"], weekday),  // l10n:keep 模板变量
        ]
        for (keys, value) in values {
            for key in keys where out.contains(key) { out = out.replacingOccurrences(of: key, with: value) }
        }
        return out
    }

    /// 菜单里显示的名字：标题去掉变量；没有就是“无标题模板”
    static func displayName(_ title: String) -> String {
        let stripped = title.replacingOccurrences(of: #"\{\{[^}]*\}\}"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return stripped.isEmpty ? L("无标题模板") : stripped
    }

    /// 套用：变量换掉，块换上新的 id
    public static func instantiate(_ t: NoteTemplate, now: Date = Date()) -> (title: String, blocks: [NoteBlock]) {
        let blocks = t.blocks.map { b -> NoteBlock in
            var b = b
            b.id = NoteBlock.newID()
            if b.kind.isText { b.text = expand(b.text, now: now) }
            b.extra = expand(b.extra, now: now)
            return b
        }
        return (expand(t.title, now: now), blocks)
    }

    // MARK: 自带的

    /// 自带的模板。每次都新生成（数据库的字段、选项、视图的 id 每次不同）
    public static func builtIn() -> [NoteTemplate] {
        func h(_ text: String) -> NoteBlock { NoteBlock(kind: .heading2, text: text) }
        func b(_ kind: NoteBlockKind, _ text: String = "", extra: String = "") -> NoteBlock { NoteBlock(kind: kind, text: text, extra: extra) }
        return [
            NoteTemplate(id: "builtin.meeting", name: L("会议记录"), icon: "📝", title: L("会议记录 {{date}}"), blocks: [
                b(.callout, L("时间：{{now}}　地点：　参会人："), extra: "📅"),
                h(L("议题")), b(.numbered),
                h(L("讨论")), b(.bullet),
                h(L("结论")), b(.bullet),
                h(L("待办")), b(.todo),
            ], builtIn: true),
            NoteTemplate(id: "builtin.weekly", name: L("周报"), icon: "📅", title: L("周报 {{date}}"), blocks: [
                h(L("本周完成")), b(.bullet),
                h(L("进行中")), b(.bullet),
                h(L("遇到的问题")), b(.bullet),
                h(L("下周计划")), b(.todo),
            ], builtIn: true),
            NoteTemplate(id: "builtin.reading", name: L("读书笔记"), icon: "📖", blocks: [
                b(.callout, L("作者：　读完日期：{{date}}　评分："), extra: "📚"),
                h(L("一句话总结")), b(.paragraph),
                h(L("摘录")), b(.quote),
                h(L("想法")), b(.bullet),
                h(L("我要做的")), b(.todo),
            ], builtIn: true),
            NoteTemplate(id: "builtin.project", name: L("项目计划"), icon: "🎯", blocks: [
                b(.callout, L("目标：用一句话说清楚做成什么样"), extra: "🎯"),
                h(L("背景")), b(.paragraph),
                h(L("里程碑")), b(.numbered),
                h(L("任务")), b(.todo),
                h(L("风险")), b(.bullet),
                h(L("相关链接")), b(.bullet),
            ], builtIn: true),
            NoteTemplate(id: "builtin.journal", name: L("日记"), icon: "📔", title: "{{date}} {{weekday}}", blocks: [  // l10n:keep 模板变量
                h(L("今天发生了什么")), b(.paragraph),
                h(L("值得感谢的三件事")), b(.numbered), b(.numbered), b(.numbered),
                h(L("明天想做")), b(.todo),
            ], builtIn: true),
            NoteTemplate(id: "builtin.todo", name: L("待办清单"), icon: "✅", title: L("待办清单"), blocks: [
                h(L("今天")), b(.todo),
                h(L("这周")), b(.todo),
                h(L("以后")), b(.todo),
            ], builtIn: true),
            taskBoard(),
            bookList(),
        ]
    }

    static func taskBoard() -> NoteTemplate {
        let status = NoteProperty(name: L("状态"), type: .select, options: [
            NoteSelectOption(name: L("未开始"), color: .gray),
            NoteSelectOption(name: L("进行中"), color: .blue),
            NoteSelectOption(name: L("已完成"), color: .green),
        ])
        let due = NoteProperty(name: L("截止日期"), type: .date)
        let schema = [
            NoteProperty(id: "title", name: L("名称"), type: .title),
            status,
            NoteProperty(name: L("优先级"), type: .select, options: [
                NoteSelectOption(name: L("高"), color: .red),
                NoteSelectOption(name: L("中"), color: .orange),
                NoteSelectOption(name: L("低"), color: .gray),
            ]),
            due,
            NoteProperty(name: L("标签"), type: .multiSelect),
        ]
        let views = [
            NoteView(name: L("看板"), type: .board, groupBy: status.id),
            NoteView(name: L("表格"), type: .table, sorts: [NoteSort(prop: due.id)]),
        ]
        return NoteTemplate(id: "builtin.tasks", name: L("任务看板"), icon: "🗂️", kind: .database, title: L("任务"),
                            schema: schema, views: views, builtIn: true)
    }

    static func bookList() -> NoteTemplate {
        let status = NoteProperty(name: L("状态"), type: .select, options: [
            NoteSelectOption(name: L("想读"), color: .gray),
            NoteSelectOption(name: L("在读"), color: .blue),
            NoteSelectOption(name: L("读完"), color: .green),
        ])
        let schema = [
            NoteProperty(id: "title", name: L("书名"), type: .title),
            NoteProperty(name: L("作者"), type: .text),
            status,
            NoteProperty(name: L("评分"), type: .number),
            NoteProperty(name: L("读完日期"), type: .date),
        ]
        let views = [
            NoteView(name: L("表格"), type: .table),
            NoteView(name: L("看板"), type: .board, groupBy: status.id),
        ]
        return NoteTemplate(id: "builtin.books", name: L("读书清单"), icon: "📚", kind: .database, title: L("读书清单"),
                            schema: schema, views: views, builtIn: true)
    }
}

// MARK: - 自己存的模板

public struct NoteTemplateStore: Sendable {
    public let store: NoteStore

    public init(store: NoteStore) {
        self.store = store
    }

    public var directory: String { Paths.join(store.directory, ".templates") }
    var assetsDirectory: String { Paths.join(directory, "assets") }
    func path(for id: String) -> String { Paths.join(directory, id + ".md") }

    /// 存着的模板（按名字排）
    public func list() -> [NoteTemplate] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        return names.compactMap { name -> NoteTemplate? in
            guard name.hasSuffix(".md"), !name.hasPrefix(".") else { return nil }
            let id = String(name.dropLast(3))
            guard NoteID.isValid(id), let data = FileManager.default.contents(atPath: path(for: id)),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            var page = NoteMarkdown.parse(text, fallbackID: id)
            page.meta.id = id
            return Self.template(from: page)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 自带的加自己存的（自带的在前）
    public func all() -> [NoteTemplate] { NoteTemplates.builtIn() + list() }

    /// 按 id 或名字找一个模板：builtin.meeting、meeting（自带的可以省掉 builtin.）、会议记录、自己存的模板的 id 或名字。
    /// 名字不分大小写；重名的取第一个（自带的在前）
    public func find(_ ref: String) -> NoteTemplate? {
        let key = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        let all = all()
        if let t = all.first(where: { $0.id == key || $0.id == "builtin." + key.lowercased() }) { return t }
        return all.first { $0.name.caseInsensitiveCompare(key) == .orderedSame }
    }

    static func template(from page: NotePage) -> NoteTemplate {
        NoteTemplate(id: page.id, name: NoteTemplates.displayName(page.meta.title), icon: page.meta.icon, kind: page.meta.kind,
                     title: page.meta.title, blocks: page.blocks, schema: page.meta.schema, views: page.meta.views, cover: page.meta.cover)
    }

    /// 把一个页面存成模板：正文、图标、封面，数据库是字段和视图（不带行）；附件一起复制。
    /// 子页面不带（入口块去掉，不然新页面里会指着原来那一页的子页面）
    @discardableResult
    public func save(_ page: NotePage) throws -> NoteTemplate {
        try store.withLock {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var id = NoteID.make()
            while Paths.exists(path(for: id)) || Paths.exists(store.path(for: id)) { id = NoteID.make() }
            let meta = NoteMeta(id: id, title: page.meta.title, icon: page.meta.icon, kind: page.meta.kind,
                                schema: page.meta.schema, views: page.meta.views, cover: page.meta.cover)
            var copy = NotePage(meta: meta, blocks: page.blocks.filter { $0.kind != .page })
            let moved = try Self.copyAssets(from: Paths.join(store.assetsDirectory, page.id), oldPrefix: "assets/\(page.id)/",
                                            to: Paths.join(assetsDirectory, id), newPrefix: "assets/\(id)/")
            Self.rewrite(&copy, moved)
            try Data(NoteMarkdown.render(copy).utf8).write(to: URL(fileURLWithPath: path(for: id)), options: .atomic)
            return Self.template(from: copy)
        }
    }

    public func delete(_ id: String) throws {
        guard NoteID.isValid(id) else { throw NoteError.badID(id) }
        try store.withLock {
            try? FileManager.default.removeItem(atPath: path(for: id))
            try? FileManager.default.removeItem(atPath: Paths.join(assetsDirectory, id))
        }
    }

    /// 套用到一个页面上（新建的，或者还空着的）：标题空着才换、没有图标才给；正文整个换成模板的；
    /// 数据库模板把页面变成数据库。自己存的模板，附件复制给这个页面
    public func apply(_ t: NoteTemplate, to page: inout NotePage, now: Date = Date()) throws {
        let (title, blocks) = NoteTemplates.instantiate(t, now: now)
        if page.meta.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { page.meta.title = title }
        if page.meta.icon == nil { page.meta.icon = t.icon }
        if page.meta.cover == nil { page.meta.cover = t.cover }
        page.blocks = blocks
        if t.kind == .database {
            page.meta.kind = .database
            let schema = t.schema ?? NoteDatabase.newSchema()
            page.meta.schema = schema
            page.meta.views = t.views ?? NoteDatabase.newViews(schema: schema)
        }
        guard !t.builtIn, NoteID.isValid(t.id) else { return }
        let moved = try Self.copyAssets(from: Paths.join(assetsDirectory, t.id), oldPrefix: "assets/\(t.id)/",
                                        store: store, pageID: page.id)
        Self.rewrite(&page, moved)
    }

    /// 用模板新建一个页面（排在 parent 下面最后；order 见 NoteStore.create）
    @discardableResult
    public func create(from t: NoteTemplate, parent: String?, order: Double? = nil, now: Date = Date()) throws -> NotePage {
        var page = try store.create(title: "", parent: parent, order: order)
        try apply(t, to: &page, now: now)
        return try store.save(page, touch: false)
    }

    // MARK: 附件

    /// 一个附件文件夹里的文件（只要普通文件，符号链接不跟）复制到另一个文件夹，返回 旧路径 → 新路径
    static func copyAssets(from dir: String, oldPrefix: String, to target: String, newPrefix: String) throws -> [String: String] {
        let files = regularFiles(in: dir)
        guard !files.isEmpty else { return [:] }
        try FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var moved: [String: String] = [:]
        for name in files {
            try FileManager.default.copyItem(atPath: Paths.join(dir, name), toPath: Paths.join(target, name))
            moved[oldPrefix + name] = newPrefix + name
        }
        return moved
    }

    /// 模板的附件复制给一个页面（重名的换个名字）
    static func copyAssets(from dir: String, oldPrefix: String, store: NoteStore, pageID: String) throws -> [String: String] {
        var moved: [String: String] = [:]
        for name in regularFiles(in: dir) {
            moved[oldPrefix + name] = try store.importAsset(from: Paths.join(dir, name), for: pageID)
        }
        return moved
    }

    static func regularFiles(in dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { name in
            var st = stat()
            return !name.hasPrefix(".") && lstat(Paths.join(dir, name), &st) == 0 && st.st_mode & S_IFMT == S_IFREG
        }.sorted()
    }

    /// 正文和封面里的附件路径换成新的
    static func rewrite(_ page: inout NotePage, _ moved: [String: String]) {
        guard !moved.isEmpty else { return }
        // 长的先换（“a.png” 和 “a.png 2.png” 这种前缀重叠的不会换错）
        let pairs = moved.sorted { $0.key.count > $1.key.count }
        func fix(_ s: String) -> String {
            guard s.contains("assets/") else { return s }
            var out = s
            for (old, new) in pairs where out.contains(old) { out = out.replacingOccurrences(of: old, with: new) }
            return out
        }
        for i in page.blocks.indices {
            page.blocks[i].text = fix(page.blocks[i].text)
            page.blocks[i].extra = fix(page.blocks[i].extra)
        }
        if let cover = page.meta.cover { page.meta.cover = fix(cover) }
    }
}
