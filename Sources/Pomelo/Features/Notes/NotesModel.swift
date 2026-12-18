import AppKit
import Observation
import PomeloCore
import UniformTypeIdentifiers

/// “笔记”页：页面树、正在编辑的页面、块的增删改、数据库的增删改。
///
/// 全部页面读进 library（页面树、搜索用）；正在编辑的那一页另外拷一份在 editing 里，打字只改它，
/// 停 0.6 秒以后写回文件（页面树不跟着每个字刷新）。文件夹有变化（AI 工具、命令行改了笔记）时只重读改过的文件；
/// 正在编辑的那一页如果自己也改了还没存，以自己的为准，别人那一版留进历史版本，不丢。
@MainActor
@Observable
final class NotesModel {
    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private(set) var store: NoteStore

    private(set) var library = NoteLibrary(pages: [])
    private(set) var trash: [NotePage] = []
    private(set) var loaded = false
    /// 打开的页面
    var selection: String? {
        didSet {
            guard selection != oldValue else { return }
            openSelected()
            UserDefaults.standard.set(selection, forKey: Self.lastPageKey)
        }
    }
    /// 正在编辑的页面（library 里那份的拷贝）
    private(set) var editing: NotePage?
    /// 页面树里展开的
    var expanded: Set<String> {
        didSet { UserDefaults.standard.set(Array(expanded), forKey: Self.expandedKey) }
    }
    var search = ""
    var message: String?
    /// 做成了的提示（导入、导出）
    var notice: String?
    /// 正在导入 / 导出
    var busy: String?
    /// 正在看哪个页面的历史版本
    var historyFor: HistoryTarget?
    /// 自己存的模板（读文件夹时一起读）
    private(set) var userTemplates: [NoteTemplate] = []
    /// 最近打开的页面（新的在前）
    private(set) var recent: [String] = UserDefaults.standard.stringArray(forKey: NotesModel.recentKey) ?? []

    /// 要把光标放到哪一块（位置 nil：末尾）。那一块的文字框拿到以后清掉
    var focusRequest: FocusRequest?
    /// 现在光标在哪一块
    var focusedBlock: String?
    /// 斜杠菜单
    var slash: SlashState?
    /// 提到页面的选择框（打了 [[ 或 @）
    var mention: MentionState?
    /// 整块选中的块（Esc、⇧↑↓、⌘A；这时没有文字框在打字，按键由 selectionKeyView 接）
    var selectedBlocks: Set<String> = []
    /// 要滚到看得见的块（整块选中时用方向键换了块）。滚过去以后清掉
    var scrollTarget: String?
    /// 数据库：每个数据库正在看哪个视图
    var activeView: [String: String] = [:]
    /// 数据库的搜索词
    var databaseSearch: [String: String] = [:]
    /// 数据库：收起来的组（“视图 id/组 id”）
    var collapsedGroups: Set<String> = []
    /// 日历视图在看哪个月（视图 id → 那个月里的一天）
    var calendarMonth: [String: Date] = [:]
    /// 行很多时每组先显示一部分（“视图 id/组 id” → 显示几行）
    var rowLimits: [String: Int] = [:]
    /// 刚加的关联、汇总、公式字段：表头马上打开它的设置
    var pendingConfig: String?

    struct FocusRequest: Equatable {
        var block: String
        var location: Int?
        var token = UUID()
        /// 表格块：光标放进哪一格
        var cell: TableCell?
    }

    /// 表格里的一格
    struct TableCell: Hashable {
        var row: Int
        var column: Int
    }

    struct SlashState: Equatable {
        var block: String
        /// “/” 在文字里的位置（UTF-16）
        var anchor: Int
        var query: String
        var index: Int = 0
    }

    struct MentionState: Equatable {
        var block: String
        /// 在表格的哪一格里打的
        var cell: TableCell?
        /// [[ 或 @ 在文字里的位置（UTF-16）
        var anchor: Int
        /// [[ 是 2 个字，@ 是 1 个
        var trigger: Int
        var query: String
        var index: Int = 0
        /// [[ 或 @ 那一行的左下角（在文字框里的位置）：选页面的框放在它下面
        var caret: CGPoint = .zero
    }

    /// 整块选中：从哪一块选起、选到哪一块（都是看得见的块）
    @ObservationIgnored var selectionAnchor: String?
    @ObservationIgnored var selectionHead: String?
    /// 整块选中时接按键的视图（NotePageView 里放着一个）
    @ObservationIgnored weak var selectionKeyView: NSView?
    /// 改过名、还没把提到它的链接换成新标题的页面：id → 改名前的标题
    @ObservationIgnored var renamed: [String: String] = [:]
    /// 只是提到页面的链接换了标题的页面：存的时候不改“修改时间”
    @ObservationIgnored var quiet = Set<String>()
    /// 提到页面的选择框：每个页面标题的搜索键（拼音、首字母），标题变了才重算
    @ObservationIgnored var mentionKeys: [String: (title: String, keys: SearchMatcher.Keys)] = [:]
    /// 示例数据里附件的大小（示例模式不读磁盘）
    @ObservationIgnored var sampleFileSizes: [String: Int64] = [:]

    @ObservationIgnored private var dirty = Set<String>()
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var undoStack: [String: [[NoteBlock]]] = [:]
    @ObservationIgnored private var redoStack: [String: [[NoteBlock]]] = [:]
    @ObservationIgnored private var watcher: TaskFolderWatcher?
    @ObservationIgnored private var mtimes: [String: Date] = [:]
    @ObservationIgnored private var visible = false
    /// 调试截图用示例数据
    @ObservationIgnored private(set) var sample = false
    /// 第一次读正在进行（启动器每敲一个字都会问，别重复读）
    @ObservationIgnored private var firstLoad = false
    /// 读完之后要打开的页面
    @ObservationIgnored private var pendingOpen: String?
    @ObservationIgnored private var terminateObserver: NSObjectProtocol?

    private static let lastPageKey = "notesLastPage"
    private static let expandedKey = "notesExpanded"
    private static let recentKey = "notesRecent"

    init(app: AppModel) {
        self.app = app
        store = NoteStore()
        expanded = Set(UserDefaults.standard.stringArray(forKey: Self.expandedKey) ?? [])
        // 退出前把还没存的存掉：停下来 0.6 秒才存，⌘Q、关机、注销时可能还没到（退出时也不一定走到“页面看不见了”）
        terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    // MARK: 读

    /// 页面看得见 / 看不见了：看得见时读一遍、盯着文件夹；看不见就不盯（先把没存的存掉）
    func setVisible(_ on: Bool) {
        visible = on
        if on {
            // 没显示的时候文件可能被 AI、命令行改过：重新显示时按修改时间补读
            reload(full: !loaded)
            startWatching()
        } else {
            flush()
            watcher?.stop()
            watcher = nil
        }
    }

    private func startWatching() {
        guard watcher == nil, !sample else { return }
        let w = TaskFolderWatcher(directory: store.directory, queue: .main) { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.reload(full: false) } }
        }
        w.start()
        watcher = w
    }

    /// 重读：full 全部重读；否则只读修改时间变了的文件
    func reload(full: Bool) {
        guard !sample else { return }
        let store = self.store
        let known = full ? [:] : mtimes
        Task.detached(priority: .userInitiated) {
            let files = store.files()
            var changed: [NotePage] = []
            var times: [String: Date] = [:]
            for f in files {
                times[f.id] = f.modified
                if known[f.id] != f.modified, let p = store.load(f.id) { changed.append(p) }
            }
            let trash = store.loadTrash()
            let templates = NoteTemplateStore(store: store).list()
            let found = changed, stamps = times
            await MainActor.run {
                self.userTemplates = templates
                self.apply(changed: found, times: stamps, trash: trash, full: full)
            }
        }
    }

    private func apply(changed: [NotePage], times: [String: Date], trash: [NotePage], full: Bool) {
        var lib = full ? NoteLibrary(pages: []) : library
        // 不在了的（被删、挪进最近删除）
        for id in lib.pages.keys where times[id] == nil { lib.remove(id) }
        for p in changed { lib.upsert(p) }
        library = lib
        mtimes = times
        self.trash = trash.sorted { $0.meta.updated > $1.meta.updated }
        loaded = true
        // 正在编辑的那一页
        if let current = editing {
            if let fresh = lib[current.id] {
                if changed.contains(where: { $0.id == current.id }) {
                    if dirty.contains(current.id) {
                        // 别人也改了：以自己的为准，别人那一版留进历史版本
                        store.saveHistory(fresh)
                    } else if !fresh.sameContent(as: current) {
                        editing = keepingBlockIDs(fresh, from: current)
                    }
                }
            } else if !dirty.contains(current.id) {
                editing = nil
                selection = nil
            }
        }
        firstLoad = false
        if let id = pendingOpen {
            pendingOpen = nil
            if lib[id] != nil { selection = id }
        }
        if selection == nil, editing == nil, let last = UserDefaults.standard.string(forKey: Self.lastPageKey), lib[last] != nil {
            selection = last
        }
    }

    /// 文件读回来的块 id 是新生成的：内容一样的块沿用原来的 id（光标、焦点不乱跳）
    private func keepingBlockIDs(_ fresh: NotePage, from old: NotePage) -> NotePage {
        var page = fresh
        for i in page.blocks.indices where i < old.blocks.count && page.blocks[i].sameContent(as: old.blocks[i]) {
            page.blocks[i].id = old.blocks[i].id
        }
        return page
    }

    private func openSelected() {
        flush()
        slash = nil
        mention = nil
        clearBlockSelection()
        focusRequest = nil
        guard let id = selection, let page = library[id] else {
            editing = nil
            return
        }
        editing = page
        noteRecent(id)
        // 祖先都展开（从搜索、链接跳过来时页面树里看得到它）
        for p in library.path(to: id).dropLast() { expanded.insert(p.id) }
        // 空页面：光标直接放在第一块
        if !page.isDatabase {
            if page.blocks.isEmpty { editing?.blocks = [NoteBlock()] }
            if page.blocks.isEmpty || (page.blocks.count == 1 && page.blocks[0].text.isEmpty) {
                focusRequest = FocusRequest(block: editing!.blocks[0].id, location: 0)
            }
        }
    }

    /// 记进“最近”（最多留 12 个；示例数据不记）
    private func noteRecent(_ id: String) {
        guard !sample else { return }
        var r = recent.filter { $0 != id }
        r.insert(id, at: 0)
        recent = Array(r.prefix(12))
        UserDefaults.standard.set(recent, forKey: Self.recentKey)
    }

    /// 侧边栏“最近”里列的：还在的页面，不含正在看的那一页
    func recentPages(limit: Int = 5) -> [NotePage] {
        Array(recent.lazy.filter { $0 != self.selection }.compactMap { self.library[$0] }.prefix(limit))
    }

    func open(_ id: String) {
        guard library[id] != nil else {
            // 还没读进来（从链接、启动器直接跳过来）：读完再打开
            if !loaded, NoteID.isValid(id) {
                pendingOpen = id
                ensureLoaded()
            }
            return
        }
        selection = id
    }

    // MARK: 存

    /// 正在编辑的页面改了：标脏、停一会儿再存
    func touched(_ page: NotePage) {
        dirty.insert(page.id)
        quiet.remove(page.id)
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// 没存的马上存
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        // 改过名的页面：提到它的链接换成新标题（这些页面一起存）
        if !renamed.isEmpty { applyRenames() }
        guard !dirty.isEmpty else { return }
        let ids = dirty, quietIDs = quiet
        dirty = []
        quiet = []
        for id in ids {
            let page: NotePage?
            if editing?.id == id { page = editing } else { page = library[id] }
            guard var page else { continue }
            // 空着的最后一块不写进文件（新页面打开时自动放的那一块）
            if page.blocks.count == 1, page.blocks[0].kind == .paragraph, page.blocks[0].text.isEmpty { page.blocks = [] }
            write(page, touch: !quietIDs.contains(id))
        }
    }

    /// 别的页面也要存（标脏、停一会儿再存）。quietly：只是提到页面的链接换了标题，不改“修改时间”
    func markDirty(_ id: String, quietly: Bool = false) {
        if quietly, !dirty.contains(id) { quiet.insert(id) }
        if !quietly { quiet.remove(id) }
        dirty.insert(id)
        scheduleSave()
    }

    /// 页面改了名：提到它、字还是旧标题的链接换成新标题（自己改过字的不动）。只改字，不改这些页面的“修改时间”。
    /// 只翻反向链接索引里提到它的那几页，不是整个笔记库
    func applyRenames() {
        let renames = renamed
        renamed = [:]
        for (id, old) in renames {
            guard let new = editing?.id == id ? editing?.meta.title : library[id]?.meta.title, new != old else { continue }
            var pages = Set(library.backlinks(to: id).map(\.id))
            if let e = editing, NoteMentions.targets(in: e.blocks).contains(id) { pages.insert(e.id) }
            for pid in pages {
                if editing?.id == pid {
                    var blocks = editing!.blocks
                    guard NoteMentions.relabel(&blocks, id: id, from: old, to: new) > 0 else { continue }
                    editing!.blocks = blocks
                    markDirty(pid, quietly: true)
                } else if var p = library[pid] {
                    guard NoteMentions.relabel(&p.blocks, id: id, from: old, to: new) > 0 else { continue }
                    library.upsert(p)
                    markDirty(pid, quietly: true)
                }
            }
        }
    }

    private func write(_ page: NotePage, touch: Bool = true) {
        guard !sample else {
            library.upsert(page)
            return
        }
        let lib = library
        do {
            // 磁盘上那份在我们读过之后被别人改了（AI、命令行、同步盘）：先留进历史版本再覆盖，什么都不丢
            let path = store.path(for: page.id)
            if let known = mtimes[page.id], let now = Paths.modificationDate(path), now != known, let theirs = store.load(page.id),
               !theirs.sameContent(as: page) {
                store.saveHistory(theirs)
            }
            let saved = try store.save(page, touch: touch, titles: { lib.title($0) })
            var withIDs = saved
            if let current = editing, current.id == saved.id { withIDs.blocks = current.blocks.count == saved.blocks.count ? current.blocks : saved.blocks }
            library.upsert(withIDs)
            mtimes[saved.id] = Paths.modificationDate(store.path(for: saved.id))
            if editing?.id == saved.id { editing?.meta.updated = saved.meta.updated }
        } catch {
            message = L("没存上：\(error.localizedDescription)")
        }
    }

    /// 改一个页面的元数据（标题、图标、收藏……）。正在编辑的那页改 editing，别的直接改 library
    func updateMeta(_ id: String, _ change: (inout NoteMeta) -> Void) {
        // 改名：记下原来的标题，存的时候把提到它的链接一起换掉（见 applyRenames）
        let oldTitle = editing?.id == id ? editing?.meta.title : library[id]?.meta.title
        defer {
            if let oldTitle, renamed[id] == nil, (editing?.id == id ? editing?.meta.title : library[id]?.meta.title) != oldTitle {
                renamed[id] = oldTitle
            }
        }
        if editing?.id == id {
            change(&editing!.meta)
            library.upsert(NotePage(meta: editing!.meta, blocks: library[id]?.blocks ?? editing!.blocks))
            touched(editing!)
        } else if var page = library[id] {
            change(&page.meta)
            library.upsert(page)
            dirty.insert(id)
            scheduleSave()
        }
    }

    // MARK: 页面

    @discardableResult
    func newPage(parent: String? = nil, kind: NotePageKind = .page, title: String = "", open: Bool = true) -> NotePage? {
        flush()
        let schema = kind == .database ? NoteDatabase.newSchema() : nil
        let views = schema.map { NoteDatabase.newViews(schema: $0) }
        let page: NotePage
        if sample {
            let order = (library.children(of: parent).map(\.meta.order).max() ?? 0) + 1
            page = NotePage(meta: NoteMeta(title: title, parent: parent, kind: kind, order: order, schema: schema, views: views))
        } else {
            do {
                // 读完了就直接给排序位置，不用 store 再把每个文件读一遍
                let order = loaded ? (library.children(of: parent).map(\.meta.order).max() ?? 0) + 1 : nil
                page = try store.create(title: title, parent: parent, kind: kind, schema: schema, views: views, order: order)
            } catch {
                message = L("没建成：\(error.localizedDescription)")
                return nil
            }
        }
        library.upsert(page)
        mtimes[page.id] = Paths.modificationDate(store.path(for: page.id))
        if let parent { expanded.insert(parent) }
        if open { selection = page.id }
        return page
    }

    /// 在正在编辑的页面里插一个子页面（或子数据库）的入口，紧跟在这一块后面
    func insertChildPage(after blockID: String, kind: NotePageKind) {
        guard let current = editing else { return }
        guard let child = newPage(parent: current.id, kind: kind, open: false) else { return }
        mutateBlocks { blocks in
            let i = (blocks.firstIndex { $0.id == blockID } ?? blocks.count - 1)
            let replaceEmpty = blocks.indices.contains(i) && blocks[i].kind == .paragraph && blocks[i].text.isEmpty
            let block = NoteBlock(kind: .page, text: child.id, indent: blocks.indices.contains(i) ? blocks[i].indent : 0)
            if replaceEmpty { blocks[i] = block } else { blocks.insert(block, at: min(i + 1, blocks.count)) }
        }
        flush()
        selection = child.id
    }

    /// 删掉（挪进最近删除，连同下面的页面）
    func trashPage(_ id: String) {
        flush()
        if sample {
            for i in store.descendants(of: id, in: Array(library.pages.values)) { library.remove(i) }
        } else {
            do {
                try store.trash(id)
            } catch {
                message = L("没删成：\(error.localizedDescription)")
                return
            }
            reload(full: false)
        }
        if let s = selection, library.path(to: s).contains(where: { $0.id == id }) || s == id {
            selection = library[id]?.meta.parent
        }
        // 上级页面正文里指向它的入口去掉
        if let parent = library[id]?.meta.parent ?? editing?.id, var page = (editing?.id == parent ? editing : library[parent]) {
            let before = page.blocks.count
            page.blocks.removeAll { $0.kind == .page && $0.text == id }
            if page.blocks.count != before {
                if editing?.id == parent { editing = page; touched(page) } else { library.upsert(page); dirty.insert(parent); scheduleSave() }
            }
        }
        library.remove(id)
    }

    func restore(_ id: String) {
        guard !sample else { return }
        do {
            try store.restore(id)
        } catch {
            message = L("没恢复成：\(error.localizedDescription)")
        }
        reload(full: false)
    }

    func purge(_ id: String) {
        guard !sample else { return }
        try? store.purge(id)
        reload(full: false)
    }

    func emptyTrash() {
        guard !sample else { return }
        try? store.emptyTrash()
        reload(full: false)
    }

    /// 挪到另一个页面下面（nil：顶层）。不能挪到自己或自己的下级下面
    func move(_ id: String, to parent: String?) {
        guard id != parent else { return }
        if let parent, library.path(to: parent).contains(where: { $0.id == id }) { return }
        if let parent, library[parent]?.isDatabase == true { return }
        let order = (library.children(of: parent).map(\.meta.order).max() ?? 0) + 1
        let old = library[id]?.meta.parent
        updateMeta(id) {
            $0.parent = parent
            $0.order = order
        }
        relink(id, from: old, to: parent)
        if let parent { expanded.insert(parent) }
        flush()
    }

    /// 子页面换了上级：入口块跟着挪
    private func relink(_ id: String, from old: String?, to new: String?) {
        guard old != new else { return }
        if let old {
            editBlocks(of: old) { $0.removeAll { $0.kind == .page && $0.text == id } }
        }
        if let new, library[new]?.isDatabase != true {
            editBlocks(of: new) { blocks in
                if !blocks.contains(where: { $0.kind == .page && $0.text == id }) {
                    // 只有一块空正文（新页面）：换掉它
                    if blocks.count == 1, blocks[0].kind == .paragraph, blocks[0].text.isEmpty { blocks = [] }
                    blocks.append(NoteBlock(kind: .page, text: id))
                }
            }
        }
    }

    /// 改某个页面的正文（正在编辑的那页改 editing，别的改 library 再存）
    private func editBlocks(of id: String, _ change: (inout [NoteBlock]) -> Void) {
        if editing?.id == id {
            mutateBlocks(undoable: false, change)
        } else if var page = library[id] {
            let before = page.blocks
            change(&page.blocks)
            guard page.blocks != before else { return }
            library.upsert(page)
            dirty.insert(id)
            scheduleSave()
        }
    }

    /// 页面树里拖动排序：放到 target 前面（同一个上级）
    func reorder(_ id: String, before target: String) {
        guard id != target, let t = library[target] else { return }
        if let parent = t.meta.parent, library.path(to: parent).contains(where: { $0.id == id }) { return }
        let siblings = library.children(of: t.meta.parent).filter { $0.id != id }
        guard let ti = siblings.firstIndex(where: { $0.id == target }) else { return }
        let before = ti > 0 ? siblings[ti - 1].meta.order : t.meta.order - 1
        let order = (before + t.meta.order) / 2
        let old = library[id]?.meta.parent
        updateMeta(id) {
            $0.parent = t.meta.parent
            $0.order = order
        }
        relink(id, from: old, to: t.meta.parent)
        flush()
    }

    func duplicate(_ id: String) {
        flush()
        guard let page = library[id], !page.isDatabase else { return }
        guard let copy = newPage(parent: page.meta.parent, title: L("\(page.displayTitle) 副本"), open: false) else { return }
        var c = copy
        c.meta.icon = page.meta.icon
        let own = "assets/" + page.id + "/"
        c.blocks = page.blocks.map { b in
            var b = b
            b.id = NoteBlock.newID()
            if !sample, b.kind == .image, b.text.hasPrefix(own),
               let link = try? store.importAsset(from: store.resolve(b.text), for: c.id) {
                b.text = link
            }
            return b
        }
        library.upsert(c)
        write(c)
        selection = c.id
    }

    // MARK: 模板

    var templateStore: NoteTemplateStore { NoteTemplateStore(store: store) }

    /// 用模板新建页面（parent 下面最后一个）并打开
    func newPage(from template: NoteTemplate, parent: String? = nil) {
        flush()
        let order = (library.children(of: parent).map(\.meta.order).max() ?? 0) + 1
        let page: NotePage
        if sample {
            var p = NotePage(meta: NoteMeta(title: "", parent: parent, order: order))
            try? templateStore.apply(template, to: &p)
            page = p
        } else {
            do {
                page = try templateStore.create(from: template, parent: parent, order: loaded ? order : nil)
            } catch {
                message = L("没建成：\(error.localizedDescription)")
                return
            }
        }
        library.upsert(page)
        mtimes[page.id] = Paths.modificationDate(store.path(for: page.id))
        if let parent { expanded.insert(parent) }
        selection = page.id
        focusFirstEmptyBlock()
    }

    /// 还空着的页面：直接套用模板（页面底下的“用模板开始”）
    func applyTemplate(_ template: NoteTemplate, to id: String) {
        guard var page = editing, page.id == id, isBlank(page) else { return }
        do {
            try templateStore.apply(template, to: &page)
        } catch {
            message = L("没套用上：\(error.localizedDescription)")
            return
        }
        editing = page
        library.upsert(page)
        touched(page)
        flush()
        focusFirstEmptyBlock()
    }

    /// 空页面：不是数据库、不是数据库的行，正文没有字
    func isBlank(_ page: NotePage) -> Bool {
        !page.isDatabase && !library.isRow(page) && page.blocks.allSatisfy { $0.kind == .paragraph && $0.text.isEmpty } && page.blocks.count <= 1
    }

    /// 光标放到第一个空着的块（套用模板之后接着写）
    private func focusFirstEmptyBlock() {
        guard let blocks = editing?.blocks, let b = blocks.first(where: { $0.kind.isText && $0.text.isEmpty }) ?? blocks.first(where: { $0.kind.isText })
        else { return }
        focusRequest = FocusRequest(block: b.id, location: nil)
    }

    func saveAsTemplate(_ id: String) {
        flush()
        guard !sample, let page = editing?.id == id ? editing : library[id] else { return }
        do {
            let t = try templateStore.save(page)
            userTemplates = templateStore.list()
            notice = L("存成模板了：\(t.name)")
        } catch {
            message = L("没存成模板：\(error.localizedDescription)")
        }
    }

    func deleteTemplate(_ t: NoteTemplate) {
        guard !sample, !t.builtIn else { return }
        let alert = NSAlert()
        alert.messageText = L("删除模板“\(t.name)”？")
        alert.informativeText = L("用这个模板建过的页面不受影响。")
        alert.addButton(withTitle: L("删除"))
        alert.addButton(withTitle: L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try templateStore.delete(t.id)
        } catch {
            message = L("没删成：\(error.localizedDescription)")
        }
        userTemplates = templateStore.list()
    }

    // MARK: 封面、全宽、导出 HTML

    func setCover(_ id: String, _ cover: String?) {
        updateMeta(id) { $0.cover = cover }
        flush()
    }

    /// 选一张图片当封面（复制进这一页的附件）
    func chooseCoverImage(_ id: String) {
        guard !sample else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = L("选一张图片当封面")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            setCover(id, try store.importAsset(from: url.path, for: id))
        } catch {
            message = L("没换成：\(error.localizedDescription)")
        }
    }

    /// 一个页面导出成单独一个 HTML 文件（图片嵌在里面）
    func exportHTML(_ id: String) {
        guard !sample, busy == nil, let page = (editing?.id == id ? editing : library[id]) else { return }
        flush()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = page.displayTitle.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try NoteExporter.writeHTML(pageID: id, library: library, store: store, to: url.path)
            notice = L("导出好了")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            message = L("没导出成：\(error.localizedDescription)")
        }
    }

    // MARK: 块

    /// 改正在编辑的页面的块（结构性的改动：先留一份给撤销）
    func mutateBlocks(undoable: Bool = true, _ change: (inout [NoteBlock]) -> Void) {
        guard var page = editing else { return }
        if undoable {
            undoStack[page.id, default: []].append(page.blocks)
            if undoStack[page.id]!.count > 100 { undoStack[page.id]!.removeFirst() }
            redoStack[page.id] = []
        }
        change(&page.blocks)
        if page.blocks.isEmpty { page.blocks = [NoteBlock()] }
        editing = page
        touched(page)
    }

    func undo() {
        guard var page = editing, let last = undoStack[page.id]?.popLast() else { NSSound.beep(); return }
        redoStack[page.id, default: []].append(page.blocks)
        page.blocks = last
        editing = page
        touched(page)
    }

    func redo() {
        guard var page = editing, let next = redoStack[page.id]?.popLast() else { NSSound.beep(); return }
        undoStack[page.id, default: []].append(page.blocks)
        page.blocks = next
        editing = page
        touched(page)
    }

    func index(of block: String) -> Int? { editing?.blocks.firstIndex { $0.id == block } }

    func block(_ id: String) -> NoteBlock? { editing?.blocks.first { $0.id == id } }

    /// 打字：只改文字（撤销由文字框自己管）
    func setText(_ id: String, _ text: String) {
        guard let i = index(of: id), editing!.blocks[i].text != text else { return }
        editing!.blocks[i].text = text
        touched(editing!)
    }

    /// 改一块、不留撤销（表格的一格里打字：撤销由格子的文字框自己管）
    func updateBlock(_ id: String, _ change: (inout NoteBlock) -> Void) {
        guard let i = index(of: id) else { return }
        change(&editing!.blocks[i])
        touched(editing!)
    }

    func setTitle(_ title: String) {
        guard let id = editing?.id else { return }
        updateMeta(id) { $0.title = title }
    }

    /// 显示出来的块：收起的折叠块、折叠标题里面的不显示
    var visibleBlocks: [NoteBlock] {
        guard let blocks = editing?.blocks else { return [] }
        var out: [NoteBlock] = []
        var hideDeeperThan: Int?
        for b in blocks {
            if let h = hideDeeperThan {
                if b.indent > h { continue }
                hideDeeperThan = nil
            }
            out.append(b)
            if b.collapsed, b.isCollapsible { hideDeeperThan = b.indent }
        }
        return out
    }

    /// 编号列表这一项是第几
    func number(of id: String) -> Int {
        guard let blocks = editing?.blocks, let i = blocks.firstIndex(where: { $0.id == id }) else { return 1 }
        let indent = blocks[i].indent
        var n = 1
        var j = i - 1
        while j >= 0 {
            let b = blocks[j]
            if b.indent > indent { j -= 1; continue }
            if b.indent < indent || b.kind != .numbered { break }
            n += 1
            j -= 1
        }
        return n
    }

    /// 回车：在光标处把这一块分成两块。列表、待办接着是同一种；空的列表项回车变回正文（退出列表）
    func split(_ id: String, at location: Int) {
        guard let i = index(of: id) else { return }
        let b = editing!.blocks[i]
        if b.kind.isList || b.kind == .quote, b.text.isEmpty {
            if b.indent > 0 { outdent(id); return }
            convert(id, to: .paragraph)
            return
        }
        let ns = b.text as NSString
        let loc = min(max(0, location), ns.length)
        let head = ns.substring(to: loc), tail = ns.substring(from: loc)
        var next = NoteBlock(kind: .paragraph, text: tail, indent: b.indent)
        if b.kind.isList { next.kind = b.kind }
        // 折叠块、折叠标题回车：新块放进它里面（展开着时）
        if b.isCollapsible, !b.collapsed { next.indent = b.indent + 1 }
        // 光标在最前面（而且这块有字）：在上面插一个空块，这一块原样往下挪
        if loc == 0, !b.text.isEmpty {
            mutateBlocks { blocks in
                blocks.insert(NoteBlock(kind: b.kind.isList ? b.kind : .paragraph, indent: b.indent), at: i)
            }
            focusRequest = FocusRequest(block: id, location: 0)
            return
        }
        mutateBlocks { blocks in
            blocks[i].text = head
            var at = i + 1
            // 收起的折叠块：新块放在它的内容后面
            if b.isCollapsible, b.collapsed {
                while at < blocks.count, blocks[at].indent > b.indent { at += 1 }
            }
            blocks.insert(next, at: at)
        }
        focusRequest = FocusRequest(block: next.id, location: 0)
    }

    /// 在最前面按删除键：不是正文的先变回正文；缩进的先往外挪；否则和上一块合并
    func backspaceAtStart(_ id: String) {
        guard let i = index(of: id) else { return }
        let b = editing!.blocks[i]
        if b.kind != .paragraph, b.kind.isText {
            convert(id, to: .paragraph)
            return
        }
        if b.indent > 0 {
            outdent(id)
            return
        }
        // 往上找一个能接字的块
        var j = i - 1
        let visible = visibleBlocks.map(\.id)
        while j >= 0 && (!editing!.blocks[j].kind.isText || !visible.contains(editing!.blocks[j].id)) {
            // 上面是分隔线、图片、子页面这种：空的这一块直接删掉，光标去那块上面的字
            if b.text.isEmpty, !editing!.blocks[j].kind.isText {
                mutateBlocks { $0.remove(at: i) }
                if let prev = (0..<j).reversed().first(where: { editing!.blocks[$0].kind.isText }) {
                    let p = editing!.blocks[prev]
                    focusRequest = FocusRequest(block: p.id, location: (p.text as NSString).length)
                }
                return
            }
            j -= 1
        }
        guard j >= 0 else { return }
        let prev = editing!.blocks[j]
        let joinAt = (prev.text as NSString).length
        mutateBlocks { blocks in
            blocks[j].text = prev.text + b.text
            blocks.remove(at: i)
        }
        focusRequest = FocusRequest(block: prev.id, location: joinAt)
    }

    /// 删掉一块（光标去上一块的末尾）
    func delete(_ id: String) {
        guard let i = index(of: id) else { return }
        let prevText = (0..<i).reversed().first { editing!.blocks[$0].kind.isText }.map { editing!.blocks[$0] }
        mutateBlocks { $0.remove(at: i) }
        if let p = prevText { focusRequest = FocusRequest(block: p.id, location: (p.text as NSString).length) }
    }

    func convert(_ id: String, to kind: NoteBlockKind) {
        guard let i = index(of: id) else { return }
        mutateBlocks { blocks in Self.setKind(&blocks[i], kind) }
        if kind.isText { focusRequest = FocusRequest(block: id, location: nil) }
    }

    /// 换种类：extra 是各种块自己的意思（代码的语言、提示框的图标、图片的说明），换了种类不能串着用。
    /// 颜色留着；折叠标题换成别的标题还是折叠标题，换成不是标题的就不是了
    static func setKind(_ b: inout NoteBlock, _ kind: NoteBlockKind, toggleable: Bool? = nil) {
        let old = b.kind
        b.kind = kind
        if kind != .todo { b.checked = false }
        b.toggleable = kind.isHeading && (toggleable ?? b.toggleable)
        if !b.isCollapsible { b.collapsed = false }
        if kind != old { b.extra = kind == .callout ? "💡" : "" }
        // 表格、目录、附件的 text 不是字：换过去时清掉（表格换成一张空的 3×3）
        if kind != old, !kind.isText { b.text = kind == .table ? NoteTable.empty().markdown : "" }
    }

    func indent(_ id: String) {
        guard let i = index(of: id), i > 0 else { return }
        let prevIndent = editing!.blocks[i - 1].indent
        let b = editing!.blocks[i]
        guard b.indent <= prevIndent else { return }
        let range = subtree(i)
        mutateBlocks { blocks in
            for k in range { blocks[k].indent += 1 }
            // 上级里有收起的折叠块：展开
            var level = blocks[i].indent
            var k = i - 1
            while k >= 0, level > 0 {
                if blocks[k].indent < level {
                    if blocks[k].isCollapsible { blocks[k].collapsed = false }
                    level = blocks[k].indent
                }
                k -= 1
            }
        }
        focusRequest = FocusRequest(block: id, location: nil)
    }

    func outdent(_ id: String) {
        guard let i = index(of: id), editing!.blocks[i].indent > 0 else { return }
        let range = subtree(i)
        mutateBlocks { blocks in for k in range { blocks[k].indent = max(0, blocks[k].indent - 1) } }
        focusRequest = FocusRequest(block: id, location: nil)
    }

    /// 一块和它下面缩进更深的（子项）
    func subtree(_ i: Int) -> Range<Int> {
        guard let blocks = editing?.blocks else { return i..<i }
        var end = i + 1
        while end < blocks.count, blocks[end].indent > blocks[i].indent { end += 1 }
        return i..<end
    }

    /// 上移 / 下移一块（连同它的子项），跨过相邻的同级块
    func move(_ id: String, up: Bool) {
        guard let i = index(of: id), let blocks = editing?.blocks else { return }
        let range = subtree(i)
        if up {
            guard i > 0 else { return }
            var j = i - 1
            while j > 0, blocks[j].indent > blocks[i].indent { j -= 1 }
            guard blocks[j].indent == blocks[i].indent else { NSSound.beep(); return }
            mutateBlocks { bs in
                let moving = Array(bs[range])
                bs.removeSubrange(range)
                bs.insert(contentsOf: moving, at: j)
            }
        } else {
            guard range.upperBound < blocks.count, blocks[range.upperBound].indent == blocks[i].indent else { NSSound.beep(); return }
            let nextRange = subtree(range.upperBound)
            mutateBlocks { bs in
                let moving = Array(bs[range])
                bs.removeSubrange(range)
                bs.insert(contentsOf: moving, at: range.lowerBound + nextRange.count)
            }
        }
        focusRequest = FocusRequest(block: id, location: nil)
    }

    /// 拖动：把一块（连同子项）放到 target 前面
    func moveBlock(_ id: String, before target: String) {
        guard id != target, let i = index(of: id), let t = index(of: target) else { return }
        let range = subtree(i)
        guard !range.contains(t) else { return }
        mutateBlocks { bs in
            var moving = Array(bs[range])
            bs.removeSubrange(range)
            let at = bs.firstIndex { $0.id == target } ?? bs.count
            let delta = (at < bs.count ? bs[at].indent : 0) - moving[0].indent
            for k in moving.indices { moving[k].indent = max(0, moving[k].indent + delta) }
            bs.insert(contentsOf: moving, at: at)
        }
    }

    func duplicateBlock(_ id: String) {
        guard let i = index(of: id) else { return }
        let range = subtree(i)
        mutateBlocks { bs in
            let copies = bs[range].map { var b = $0; b.id = NoteBlock.newID(); return b }
            bs.insert(contentsOf: copies, at: range.upperBound)
        }
    }

    func toggleChecked(_ id: String) {
        guard let i = index(of: id) else { return }
        mutateBlocks { $0[i].checked.toggle() }
    }

    func toggleCollapsed(_ id: String) {
        guard let i = index(of: id) else { return }
        mutateBlocks(undoable: false) { $0[i].collapsed.toggle() }
    }

    func setExtra(_ id: String, _ extra: String) {
        guard let i = index(of: id) else { return }
        mutateBlocks(undoable: false) { $0[i].extra = extra }
    }

    /// 在这一块后面插一块（有字的块：光标过去）
    @discardableResult
    func insertBlock(after id: String?, kind: NoteBlockKind = .paragraph, text: String = "", extra: String = "",
                     undoable: Bool = true) -> String {
        var block = NoteBlock(kind: kind, text: text, indent: id.flatMap { self.block($0)?.indent } ?? 0, extra: extra)
        if kind == .callout, extra.isEmpty { block.extra = "💡" }
        if kind == .table, text.isEmpty { block.text = NoteTable.empty().markdown }
        mutateBlocks(undoable: undoable) { bs in
            if let id, let i = bs.firstIndex(where: { $0.id == id }) {
                var at = i + 1
                while at < bs.count, bs[at].indent > bs[i].indent { at += 1 }
                bs.insert(block, at: at)
            } else {
                bs.append(block)
            }
        }
        if kind.isText { focusRequest = FocusRequest(block: block.id, location: 0) }
        return block.id
    }

    /// 点页面下面的空白处：最后一块是空正文就去那，不然新加一块
    func focusEnd() {
        guard let last = editing?.blocks.last else { return }
        if last.kind == .paragraph, last.text.isEmpty, last.indent == 0 {
            focusRequest = FocusRequest(block: last.id, location: 0)
        } else {
            insertBlock(after: nil)
        }
    }

    /// 光标去上一块 / 下一块（看得见的、有字的；表格进到第一行 / 最后一行的第一格）
    func focusNeighbor(of id: String, up: Bool, atStart: Bool? = nil) {
        let vis = visibleBlocks.filter { $0.kind.isText || $0.kind == .table || $0.id == id }
        guard let i = vis.firstIndex(where: { $0.id == id }) else { return }
        let j = up ? i - 1 : i + 1
        guard vis.indices.contains(j) else { return }
        let target = vis[j]
        let loc: Int?
        switch atStart {
        case .some(true): loc = 0
        case .some(false): loc = nil
        case .none: loc = up ? nil : 0
        }
        var cell: TableCell?
        if target.kind == .table { cell = TableCell(row: up ? target.table.rowCount - 1 : 0, column: 0) }
        focusRequest = FocusRequest(block: target.id, location: loc, cell: cell)
    }

    /// 粘贴了好几行（Markdown）：在光标处拆开，中间插入解析出来的块
    func pasteBlocks(_ markdown: String, into id: String, at location: Int) {
        guard let i = index(of: id) else { return }
        var parsed = NoteMarkdown.blocks(from: markdown)
        guard !parsed.isEmpty else { return }
        let b = editing!.blocks[i]
        let ns = b.text as NSString
        let loc = min(max(0, location), ns.length)
        let head = ns.substring(to: loc), tail = ns.substring(from: loc)
        for k in parsed.indices { parsed[k].indent += b.indent }
        mutateBlocks { bs in
            var insertAt = i + 1
            if head.isEmpty && b.kind == .paragraph {
                bs.remove(at: i)
                insertAt = i
            } else {
                bs[i].text = head
            }
            bs.insert(contentsOf: parsed, at: insertAt)
            if !tail.isEmpty { bs.insert(NoteBlock(kind: .paragraph, text: tail, indent: b.indent), at: insertAt + parsed.count) }
        }
        if let last = parsed.last(where: { $0.kind.isText }) {
            focusRequest = FocusRequest(block: last.id, location: (last.text as NSString).length)
        }
    }

    /// 插入图片（文件或粘贴的数据）：存成附件，在这一块后面加一个图片块。返回新块的 id
    @discardableResult
    func insertImage(path: String? = nil, data: Data? = nil, name: String = "image.png", after id: String?) -> String? {
        guard let page = editing else { return nil }
        do {
            let link: String
            if let path {
                link = try store.importAsset(from: path, for: page.id)
            } else if let data {
                link = try store.importAsset(data: data, name: name, for: page.id)
            } else { return nil }
            return insertBlock(after: id, kind: .image, text: link)
        } catch {
            message = L("图片没加进来：\(error.localizedDescription)")
            return nil
        }
    }

    // MARK: 斜杠菜单

    /// 斜杠菜单里现在列出来的
    var slashItems: [SlashItem] {
        guard let s = slash else { return [] }
        let q = s.query.lowercased()
        let all = SlashItem.all
        guard !q.isEmpty else { return all }
        let query = SearchMatcher.Query(q)
        return all.filter { item in
            if item.title.lowercased().contains(q) || item.keywords.contains(where: { $0.lowercased().hasPrefix(q) }) { return true }
            // 标题的拼音、首字母（“bg” 是表格，“zdbt” 是折叠标题）
            if Self.slashKeys[item.title] == nil { Self.slashKeys[item.title] = SearchMatcher.indexedKeys(for: [item.title]) }
            return (SearchMatcher.match(query, keys: Self.slashKeys[item.title]!)?.quality ?? 0) >= 3
        }
    }

    /// 斜杠菜单每一项标题的搜索键（拼音、首字母）
    private static var slashKeys: [String: SearchMatcher.Keys] = [:]

    func moveSlash(_ delta: Int) {
        guard var s = slash else { return }
        let n = slashItems.count
        guard n > 0 else { return }
        s.index = (s.index + delta + n) % n
        slash = s
    }

    /// 选了斜杠菜单里的一项：去掉“/查询词”，这一块变成那种（这一块有字的话在后面新加一块）
    func chooseSlash(_ item: SlashItem? = nil) {
        guard let s = slash, let i = index(of: s.block) else { slash = nil; return }
        let items = slashItems
        guard let choice = item ?? (items.indices.contains(s.index) ? items[s.index] : nil) else { slash = nil; return }
        slash = nil
        let b = editing!.blocks[i]
        let ns = b.text as NSString
        let end = min(ns.length, s.anchor + 1 + (s.query as NSString).length)
        let cleaned = ns.replacingCharacters(in: NSRange(location: s.anchor, length: max(0, end - s.anchor)), with: "")
        switch choice.action {
        case .block(let kind), .toggleHeading(let kind):
            let toggleable = choice.action == .toggleHeading(kind)
            // 这一块是空的：直接变成那种；有字：在后面新加一块
            let target: String
            if cleaned.isEmpty {
                mutateBlocks { bs in
                    bs[i].text = ""
                    Self.setKind(&bs[i], kind, toggleable: toggleable)
                }
                target = b.id
                if kind.isText { focusRequest = FocusRequest(block: b.id, location: 0) }
            } else {
                mutateBlocks { $0[i].text = cleaned }
                target = insertBlock(after: b.id, kind: kind, undoable: false)
                if toggleable, let k = index(of: target) { mutateBlocks(undoable: false) { $0[k].toggleable = true } }
            }
            if kind == .divider || kind == .toc { insertBlock(after: target, undoable: false) }
            if kind == .image { pickImage(after: target) }
            if kind == .file { pickFile(after: target) }
            if kind == .table { focusRequest = FocusRequest(block: target, location: 0, cell: TableCell(row: 0, column: 0)) }
        case .mention:
            // 换成一个 @，接着弹出选页面的框
            let at = min(s.anchor, (cleaned as NSString).length)
            mutateBlocks { $0[i].text = (cleaned as NSString).replacingCharacters(in: NSRange(location: at, length: 0), with: "@") }
            mention = MentionState(block: b.id, anchor: at, trigger: 1, query: "")
            focusRequest = FocusRequest(block: b.id, location: at + 1)
        case .page, .database:
            mutateBlocks { $0[i].text = cleaned }
            insertChildPage(after: b.id, kind: choice.action == .page ? .page : .database)
        }
    }

    /// 选一张图片插进来
    func pickImage(after id: String?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        panel.prompt = L("插入")
        guard panel.runModal() == .OK else {
            // 没选：刚才变成的空图片块去掉
            if let id, let b = block(id), b.kind == .image, b.text.isEmpty { delete(id) }
            return
        }
        // 刚才变成图片的空块：先去掉，图片插在它原来的位置
        var anchor = id
        if let id, let b = block(id), b.kind == .image, b.text.isEmpty, let i = index(of: id) {
            anchor = i > 0 ? editing?.blocks[i - 1].id : nil
            mutateBlocks(undoable: false) { $0.remove(at: i) }
        }
        for url in panel.urls.reversed() { insertImage(path: url.path, after: anchor) }
    }

    // MARK: 数据库

    func database(_ id: String) -> NotePage? { editing?.id == id ? editing : library[id] }

    func schema(of db: String) -> [NoteProperty] { NoteDatabase.normalized(database(db)?.meta.schema) }

    func views(of db: String) -> [NoteView] {
        let v = database(db)?.meta.views ?? []
        return v.isEmpty ? [NoteView(name: L("表格"), type: .table)] : v
    }

    func currentView(of db: String) -> NoteView {
        let vs = views(of: db)
        return vs.first { $0.id == activeView[db] } ?? vs[0]
    }

    func rows(of db: String) -> [NotePage] { library.rows(of: db) }

    /// 算关联的标题、汇总、公式用的。页面一改就要换新的，所以每次渲染建一个（同一次渲染里算过的不再算）
    func databaseContext() -> NoteDatabaseContext { NoteDatabaseContext(library: library) }

    /// 所有数据库（关联字段选“关联到哪个数据库”时列出来）
    var databases: [NotePage] {
        library.pages.values.filter(\.isDatabase).sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    /// 画廊的封面：这一行正文里第一张图在磁盘上的路径。网上的图不下载；示例数据只认完整路径（不去笔记文件夹里找）
    func coverPath(_ row: NotePage) -> String? {
        // 这一行自己设了图片封面就用它，不然用正文里的第一张图
        if case .image(let link) = NoteCover.kind(row.meta.cover ?? "") { return sample ? nil : store.resolve(link) }
        guard let link = row.blocks.first(where: { $0.kind == .image && !$0.text.isEmpty })?.text, !link.contains("://") else { return nil }
        if sample { return link.hasPrefix("/") ? link : nil }
        return store.resolve(link)
    }

    /// 这个数据库现有的行，连同最近删除里的（编号不再用删掉的号）
    private func rowsIncludingTrash(of db: String) -> [NotePage] { rows(of: db) + trash.filter { $0.meta.parent == db } }

    /// 改数据库自己（字段、视图）
    func updateDatabase(_ db: String, _ change: (inout NoteMeta) -> Void) {
        updateMeta(db) { meta in
            if meta.schema == nil { meta.schema = NoteDatabase.normalized(nil) }
            change(&meta)
        }
    }

    func updateView(_ db: String, _ change: (inout NoteView) -> Void) {
        let current = currentView(of: db)
        updateDatabase(db) { meta in
            var views = meta.views ?? []
            if views.isEmpty { views = [current] }
            if let i = views.firstIndex(where: { $0.id == current.id }) { change(&views[i]) }
            meta.views = views
        }
    }

    /// 改一个字段的设置（关联到哪、汇总怎么算、公式、编号前缀、数字格式……）
    func updateProperty(_ db: String, _ prop: String, _ change: (inout NoteProperty) -> Void) {
        updateDatabase(db) { meta in
            meta.schema = NoteDatabase.normalized(meta.schema).map { p in
                guard p.id == prop else { return p }
                var q = p
                change(&q)
                return q
            }
        }
    }

    @discardableResult
    func addRow(_ db: String, values: [String: NoteValue] = [:], open: Bool = false) -> NotePage? {
        let schema = self.schema(of: db)
        var props = values
        // 当前视图有“是某个选项”“已勾选”这种筛选：新行直接带上，不然一加就被筛掉看不见
        for f in currentView(of: db).filters {
            guard let p = schema.first(where: { $0.id == f.prop }), props[p.id] == nil else { continue }
            switch (p.type, f.op) {
            case (.select, .equals), (.status, .equals): if p.option(f.value) != nil { props[p.id] = .text(f.value) }
            case (.multiSelect, .contains): if p.option(f.value) != nil { props[p.id] = .list([f.value]) }
            case (.checkbox, .checked): props[p.id] = .bool(true)
            default: break
            }
        }
        // 编号：接着现有的最大号往下编
        NoteDatabase.assignUniqueIDs(&props, schema: schema, existing: rowsIncludingTrash(of: db))
        let row: NotePage
        if sample {
            let order = (rows(of: db).map(\.meta.order).max() ?? 0) + 1
            row = NotePage(meta: NoteMeta(title: "", parent: db, order: order, props: props.isEmpty ? nil : props))
        } else {
            do {
                let order = loaded ? (rows(of: db).map(\.meta.order).max() ?? 0) + 1 : nil
                row = try store.create(title: "", parent: db, props: props.isEmpty ? nil : props, order: order)
            } catch {
                message = L("没加上：\(error.localizedDescription)")
                return nil
            }
        }
        library.upsert(row)
        mtimes[row.id] = Paths.modificationDate(store.path(for: row.id))
        if open { selection = row.id }
        return row
    }

    func setValue(_ value: NoteValue?, row: String, prop: NoteProperty) {
        guard !prop.type.isReadOnly else { return }
        updateMeta(row) { meta in
            var page = NotePage(meta: meta)
            NoteDatabase.setValue(value, for: prop, in: &page)
            meta = page.meta
        }
    }

    /// 加一个字段，返回它的 id。状态带上三组默认的选项；编号给现有的行按创建的先后编上号；
    /// 关联、汇总、公式加好以后马上打开设置（要选关联到哪、写表达式）
    @discardableResult
    func addProperty(_ db: String, type: NotePropertyType) -> String {
        let existing = schema(of: db).map(\.name)
        var name = type.title
        var n = 2
        while existing.contains(name) { name = "\(type.title) \(n)"; n += 1 }
        var prop = NoteProperty(name: name, type: type)
        if type == .status { prop.options = NoteDatabase.defaultStatusOptions() }
        updateDatabase(db) { $0.schema = NoteDatabase.normalized($0.schema) + [prop] }
        if type == .uniqueID { numberRows(db, prop: prop.id) }
        if type == .relation || type == .rollup || type == .formula { pendingConfig = prop.id }
        return prop.id
    }

    /// 给现有的行编号：按创建的先后从 1 开始
    private func numberRows(_ db: String, prop: String) {
        for (id, n) in NoteDatabase.numbered(rows(of: db)) {
            updateMeta(id) { meta in
                var props = meta.props ?? [:]
                props[prop] = .number(Double(n))
                meta.props = props
            }
        }
        flush()
    }

    func renameProperty(_ db: String, _ prop: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        updateProperty(db, prop) { $0.name = n }
    }

    /// 改字段的类型。数据尽量留着：单选、多选、状态之间互转留着选项；别的变成选项时把出现过的值变成选项；
    /// 公式、汇总、关联这些改成能填的类型时，把显示出来的写进去；改成自动算的（公式、编号……）就清掉存着的值
    func changeType(_ db: String, _ prop: String, to type: NotePropertyType) {
        guard type != .title, let old = schema(of: db).first(where: { $0.id == prop }), old.type != .title, old.type != type else { return }
        let rows = self.rows(of: db)
        let ctx = databaseContext()
        let keepOptions = old.type.hasOptions && type.hasOptions
        // 每一行显示出来的文字（算出来的也算）
        var shown: [String: String] = [:]
        for r in rows { shown[r.id] = NoteDatabase.display(r, old, in: ctx) }
        var newOptions: [NoteSelectOption] = []
        var mapping: [String: String] = [:]
        if type.hasOptions && !keepOptions {
            for r in rows {
                guard let s = shown[r.id] else { continue }
                for part in (type == .multiSelect ? s.components(separatedBy: ", ") : [s]) where mapping[part] == nil {
                    let o = NoteSelectOption(name: part, color: NoteColor.next(after: newOptions.map(\.color)),
                                             group: type == .status ? Self.guessStatusGroup(part) : nil)
                    newOptions.append(o)
                    mapping[part] = o.id
                }
            }
        }
        // 新的字段
        var updated = old
        updated.type = type
        if keepOptions {
            updated.options = old.options.map { o in
                var o = o
                o.group = type == .status ? (o.group ?? Self.guessStatusGroup(o.name)) : nil
                return o
            }
        } else {
            updated.options = type.hasOptions ? newOptions : []
        }
        if type != .relation { updated.target = nil }
        if type != .rollup { updated.rollup = nil }
        if type != .formula { updated.formula = nil }
        if type != .uniqueID { updated.prefix = nil }
        if !(type == .number || type == .formula || type == .rollup) { updated.format = nil }
        // 每一行的值换成新类型的写法
        if type != .uniqueID {
            for r in rows {
                let v = r.meta.props?[prop]
                let s = shown[r.id]
                var nv: NoteValue?
                if type.isReadOnly || type == .relation {
                    nv = nil
                } else {
                    switch (old.type, type) {
                    case (.select, .multiSelect), (.status, .multiSelect): nv = v?.text.map { .list([$0]) }
                    case (.multiSelect, .select), (.multiSelect, .status): nv = v?.list?.first.map { .text($0) }
                    case (.select, .status), (.status, .select): nv = v
                    case (_, .select), (_, .status): nv = s.flatMap { mapping[$0] }.map { .text($0) }
                    case (_, .multiSelect):
                        nv = s.map { .list($0.components(separatedBy: ", ").compactMap { mapping[$0] }) }
                    case (_, .number): nv = (v?.number ?? s.flatMap(NoteDatabase.parseNumber)).map { .number($0) }
                    case (_, .checkbox): nv = .bool(v.map(NoteDatabase.isChecked) ?? s.flatMap(NoteCSV.bool) ?? false)
                    case (_, .date):
                        let t = s.map { $0.replacingOccurrences(of: " ", with: "T") }
                        nv = t.flatMap { t in NoteDatabase.parseDate(t).map { .text(NoteDatabase.formatDate($0, withTime: t.count == 16)) } }
                    default: nv = s.map { .text($0) }
                    }
                }
                if nv?.isEmpty == true { nv = nil }
                guard nv != v else { continue }
                updateMeta(r.id) { meta in
                    var props = meta.props ?? [:]
                    props[prop] = nv
                    meta.props = props.isEmpty ? nil : props
                }
            }
        }
        updateDatabase(db) { meta in
            meta.schema = NoteDatabase.normalized(meta.schema).map { $0.id == prop ? updated : $0 }
            // 视图里用到它的：新类型用不了的去掉（分组、日历、筛选的比较方式、底部的计算）
            meta.views = meta.views?.map { v in
                var v = v
                if v.groupBy == prop, !NoteDatabase.canGroup(by: type, board: v.type == .board) { v.groupBy = nil }
                if v.calendarBy == prop, !NoteDatabase.canCalendar(type) { v.calendarBy = nil }
                v.filters.removeAll { $0.prop == prop && !NoteDatabase.ops(for: updated).contains($0.op) }
                if let c = v.calculations[prop], !NoteDatabase.calculations(for: updated).contains(c) { v.calculations[prop] = nil }
                return v
            }
        }
        if type == .uniqueID { numberRows(db, prop: prop) }
        if type == .relation || type == .rollup || type == .formula { pendingConfig = prop }
        flush()
    }

    /// 选项名看着像哪一组（单选改成状态时用）：完成、done 之类的放进“已完成”，进行中、doing 放进“进行中”
    static func guessStatusGroup(_ name: String) -> NoteStatusGroup {
        let n = name.lowercased()
        let complete = ["完成", "读完", "结束", "关闭", "done", "complete", "finish", "closed", "shipped"]  // l10n:keep 识别的写法
        let doing = ["进行", "在读", "在做", "处理中", "doing", "progress", "started", "review", "wip"]  // l10n:keep 识别的写法
        if complete.contains(where: { n.contains($0) }) { return .complete }
        if doing.contains(where: { n.contains($0) }) { return .inProgress }
        return .todo
    }

    /// 关联字段换一个数据库：原来连着的行都不对了，清掉
    func setRelationTarget(_ db: String, _ prop: String, to target: String) {
        guard let old = schema(of: db).first(where: { $0.id == prop }), old.target != target else { return }
        updateProperty(db, prop) { $0.target = target }
        for r in rows(of: db) where r.meta.props?[prop] != nil {
            updateMeta(r.id) { meta in
                meta.props?[prop] = nil
                if meta.props?.isEmpty == true { meta.props = nil }
            }
        }
        flush()
    }

    func deleteProperty(_ db: String, _ prop: String) {
        guard prop != "title", schema(of: db).first(where: { $0.id == prop })?.type != .title else { return }
        updateDatabase(db) { meta in
            meta.schema = NoteDatabase.normalized(meta.schema).filter { $0.id != prop }
            meta.views = meta.views?.map { v in
                var v = v
                v.sorts.removeAll { $0.prop == prop }
                v.filters.removeAll { $0.prop == prop }
                v.hidden.removeAll { $0 == prop }
                if v.groupBy == prop { v.groupBy = nil }
                if v.calendarBy == prop { v.calendarBy = nil }
                v.calculations[prop] = nil
                return v
            }
        }
        for r in rows(of: db) where r.meta.props?[prop] != nil {
            updateMeta(r.id) { meta in
                meta.props?[prop] = nil
                if meta.props?.isEmpty == true { meta.props = nil }
            }
        }
        flush()
    }

    /// 单选 / 多选 / 状态加一个选项，返回它的 id（状态的新选项放进 group，没给就是“未开始”）
    @discardableResult
    func addOption(_ db: String, _ prop: String, name: String, group: NoteStatusGroup? = nil) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let p = schema(of: db).first(where: { $0.id == prop }) else { return nil }
        if let existing = p.options.first(where: { $0.name == n }) { return existing.id }
        let option = NoteSelectOption(name: n, color: NoteColor.next(after: p.options.map(\.color)),
                                      group: p.type == .status ? (group ?? .todo) : nil)
        updateProperty(db, prop) { $0.options.append(option) }
        return option.id
    }

    /// 改一个选项（颜色、状态的组）
    func updateOption(_ db: String, _ prop: String, _ option: String, _ change: (inout NoteSelectOption) -> Void) {
        updateProperty(db, prop) { p in
            if let i = p.options.firstIndex(where: { $0.id == option }) { change(&p.options[i]) }
        }
    }

    func addView(_ db: String, type: NoteViewType) {
        let schema = self.schema(of: db)
        var view = NoteView(name: type.title, type: type)
        if type == .board { view.groupBy = schema.first(where: { $0.type == .select || $0.type == .status })?.id }
        if type == .calendar { view.calendarBy = NoteDatabase.calendarProperty(view, schema: schema)?.id }
        let existing = views(of: db)
        updateDatabase(db) { meta in meta.views = (meta.views?.isEmpty == false ? meta.views! : existing) + [view] }
        activeView[db] = view.id
    }

    func deleteView(_ db: String, _ view: String) {
        guard views(of: db).count > 1 else { return }
        updateDatabase(db) { meta in meta.views?.removeAll { $0.id == view } }
        if activeView[db] == view { activeView[db] = nil }
    }

    func renameView(_ db: String, _ view: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        updateDatabase(db) { meta in
            meta.views = meta.views?.map { var v = $0; if v.id == view { v.name = n }; return v }
        }
    }

    /// 日历：把一行挪到另一天（"2026-12-17"），时分不变
    func moveRow(_ row: String, to day: String, prop: NoteProperty) {
        guard prop.type == .date, let page = library[row] else { return }
        setValue(.text(NoteDatabase.moving(page.meta.props?[prop.id]?.text, to: day)), row: row, prop: prop)
        flush()
    }

#if DEBUG
    /// 调试截图：示例数据里给一行加一张图（画廊的封面）
    func sampleAddImage(_ row: String, path: String) {
        guard sample, var page = library[row] else { return }
        page.blocks.append(NoteBlock(kind: .image, text: path))
        library.upsert(page)
    }
#endif

    // MARK: 导入导出

    /// 选文件导入：Notion 导出的压缩包或文件夹、Markdown 文件或文件夹、CSV、Word / RTF / 网页、印象笔记的 .enex
    func chooseImport(parent: String? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.zip, .folder, .commaSeparatedText, .plainText, .rtf, .html]
            + ["md", "markdown", "docx", "doc", "odt", "htm", "xhtml", "enex"].compactMap { UTType(filenameExtension: $0) }
        panel.prompt = L("导入")
        panel.message = L("选 Notion 导出的压缩包或文件夹（导出时选“Markdown & CSV”）、Markdown 文件或文件夹、CSV、Word 文档、RTF、网页，或者印象笔记导出的 .enex")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        importFiles(panel.urls.map(\.path), parent: parent)
    }

    /// 导入（在后台做：要解压、复制图片）。都是新建的页面，不碰已有的；做完打开导入的那一页
    func importFiles(_ paths: [String], parent: String? = nil) {
        guard !sample, busy == nil else { return }
        flush()
        busy = L("正在导入…")
        let store = self.store
        Task.detached(priority: .userInitiated) {
            var total = NoteImportReport()
            var errors: [String] = []
            for path in paths {
                do {
                    let r = try NoteImporter(store: store).importItem(at: path, parent: parent)
                    total.rootID = total.rootID ?? r.rootID
                    total.pages += r.pages
                    total.databases += r.databases
                    total.rows += r.rows
                    total.attachments += r.attachments
                    total.skipped += r.skipped
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            let report = total, failed = errors
            await MainActor.run { self.finishImport(report, errors: failed) }
        }
    }

    private func finishImport(_ report: NoteImportReport, errors: [String]) {
        busy = nil
        if let root = report.rootID {
            pendingOpen = root
            notice = report.summary
        }
        reload(full: false)
        guard !errors.isEmpty || !report.skipped.isEmpty else { return }
        // 没导入的：列出来（最多 12 条），免得以为全进来了
        let alert = NSAlert()
        alert.messageText = report.rootID == nil ? L("没有导入") : report.summary
        var lines = errors
        lines += report.skipped.prefix(12).map { "\($0.path) — \($0.reason)" }
        if report.skipped.count > 12 { lines.append(L("……还有 \(report.skipped.count - 12) 项")) }
        alert.informativeText = lines.joined(separator: "\n")
        alert.alertStyle = report.rootID == nil ? .warning : .informational
        alert.runModal()
    }

    /// 导出成 Markdown：一个页面（连同下级页面、图片）或者全部（id 是 nil）。导出到选的文件夹里，做完在访达里显示
    func exportMarkdown(_ id: String?) {
        guard !sample, busy == nil else { return }
        flush()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = L("导出到这里")
        panel.message = id == nil ? L("全部页面导出成 Markdown：每个页面一个 .md，下级页面和图片在旁边同名的文件夹里")
            : L("这一页连同下级页面和图片导出成 Markdown，别的 Markdown 编辑器能直接打开")
        guard panel.runModal() == .OK, let folder = panel.url?.path else { return }
        busy = L("正在导出…")
        let lib = library, store = self.store
        Task.detached(priority: .userInitiated) {
            let result = Result { () throws -> [String] in
                if let id { return [try NoteExporter.exportMarkdown(pageID: id, library: lib, store: store, to: folder)] }
                return try NoteExporter.exportAll(library: lib, store: store, to: folder)
            }
            await MainActor.run {
                self.busy = nil
                switch result {
                case .success(let files):
                    self.notice = L("导出好了")
                    let urls = files.prefix(1).map { URL(fileURLWithPath: $0) }
                    if urls.isEmpty { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) } else { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                case .failure(let error):
                    self.message = L("没导出成：\(error.localizedDescription)")
                }
            }
        }
    }

    /// 一个页面导出成 PDF（A4）。网上的图片不去下载，写成链接
    func exportPDF(_ id: String) {
        guard !sample, busy == nil, let page = (editing?.id == id ? editing : library[id]) else { return }
        flush()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = page.displayTitle.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = L("正在导出…")
        defer { busy = nil }
        do {
            try NoteExporter.writePDF(pageID: id, library: library, store: store, to: url.path)
            notice = L("导出好了")
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            message = L("没导出成：\(error.localizedDescription)")
        }
    }

    // MARK: 历史版本

    struct HistoryTarget: Identifiable, Equatable {
        var id: String
    }

    struct HistoryVersion: Identifiable {
        var id: String { path }
        var path: String
        var date: Date?
        var page: NotePage
    }

    /// 一个页面留着的旧版本（新的在前；AI 整段改写、外面改了正在编辑的页面、恢复旧版本之前都会留一份）
    func historyVersions(of id: String) -> [HistoryVersion] {
        guard !sample else { return [] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return store.history(of: id).compactMap { path in
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            return HistoryVersion(path: path, date: f.date(from: name), page: NoteMarkdown.parse(text, fallbackID: id))
        }
    }

    /// 换回某个旧版本（标题、图标、正文；数据库的行连字段值）。现在这一版先留进历史，换回去也能再换回来
    func restoreVersion(_ version: HistoryVersion, of id: String) {
        flush()
        guard let current = library[id] else { return }
        store.saveHistory(current)
        var page = current
        page.meta.title = version.page.meta.title
        page.meta.icon = version.page.meta.icon
        if !page.isDatabase {
            page.blocks = version.page.blocks
            if library.isRow(page) { page.meta.props = version.page.meta.props }
        }
        library.upsert(page)
        if editing?.id == id {
            undoStack[id, default: []].append(editing!.blocks)
            editing = page
            if !page.isDatabase, editing!.blocks.isEmpty { editing!.blocks = [NoteBlock()] }
        }
        write(page)
    }

    // MARK: 启动器

    /// 启动器要搜笔记、链接要打开某一页：还没读过就在后台读一遍
    func ensureLoaded() {
        guard !loaded, !firstLoad else { return }
        firstLoad = true
        reload(full: true)
    }

    /// 收件箱页面（“记一笔”记到这里）：记着它的 id；不在了就新建一个
    private static let inboxKey = "notesInboxID"

    /// 记一笔：在收件箱最后加一条（带上时间）。不打开主窗口，返回记到了哪个页面
    @discardableResult
    func capture(_ text: String, now: Date = Date()) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !sample else { return nil }
        flush()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm"
        let block = NoteBlock(kind: .bullet, text: t + " `" + f.string(from: now) + "`")
        let store = self.store, lib = library
        // 子页面链接的名字：没读进来的从文件里取（不然会被写成“页面”）
        let titles: (String) -> String? = { id in
            lib.title(id) ?? store.load(id).map { [$0.meta.icon, $0.displayTitle].compactMap { $0 }.joined(separator: " ") }
        }
        do {
            let page: NotePage = try store.withLock {
                var inbox = UserDefaults.standard.string(forKey: Self.inboxKey).flatMap { NoteID.isValid($0) ? store.load($0) : nil }
                if inbox == nil {
                    let top = store.files().compactMap { store.load($0.id) }.filter { $0.meta.parent == nil }
                    var meta = NoteMeta(title: L("收件箱"), icon: "📥", order: (top.map(\.meta.order).min() ?? 1) - 1)
                    while Paths.exists(store.path(for: meta.id)) { meta.id = NoteID.make() }
                    inbox = NotePage(meta: meta)
                }
                var p = inbox!
                p.blocks.append(block)
                p.meta.updated = now
                return try store.writeHoldingLock(p, touch: false, titles: titles)
            }
            UserDefaults.standard.set(page.id, forKey: Self.inboxKey)
            library.upsert(page)
            mtimes[page.id] = Paths.modificationDate(store.path(for: page.id))
            if let current = editing, current.id == page.id, !dirty.contains(page.id) { editing = keepingBlockIDs(page, from: current) }
            return page.id
        } catch {
            message = L("没记上：\(error.localizedDescription)")
            return nil
        }
    }

    // MARK: 示例数据（调试截图，不读写磁盘）

    func loadSample() {
        sample = true
        loaded = true
        let now = Date()
        func meta(_ id: String, _ title: String, _ icon: String?, parent: String? = nil, kind: NotePageKind = .page, order: Double,
                  ago: Double = 3600) -> NoteMeta {
            NoteMeta(id: id, title: title, icon: icon, parent: parent, kind: kind, created: now.addingTimeInterval(-ago * 3),
                     updated: now.addingTimeInterval(-ago), order: order)
        }
        var home = NotePage(meta: meta("home", L("我的工作台"), "🐋", order: 1, ago: 120))
        home.blocks = [
            NoteBlock(kind: .callout, text: L("这里是大肥鱼管家的笔记：输入 / 选择块类型，**粗体**、`代码` 这些 Markdown 写法直接认。"), extra: "💡"),
            NoteBlock(kind: .heading2, text: L("本周")),
            NoteBlock(kind: .todo, text: L("整理磁盘，把旧的安装包清掉"), checked: true),
            NoteBlock(kind: .todo, text: L("给项目补上单元测试")),
            NoteBlock(kind: .todo, text: L("周五前交周报"), indent: 1),
            NoteBlock(kind: .heading2, text: L("想法")),
            NoteBlock(kind: .bullet, text: L("启动器里输入“记一笔”就能把想法丢进收件箱")),
            NoteBlock(kind: .bullet, text: L("AI 工具可以通过 MCP 读写这里的笔记")),
            NoteBlock(kind: .toggle, text: L("展开看一段代码"), collapsed: false),
            NoteBlock(kind: .code, text: "dafeiyu notes search \"周报\"", indent: 1, extra: "bash"),  // l10n:keep 示例命令
            NoteBlock(kind: .quote, text: L("把复杂的事情变简单，就是管家的本分。")),
            NoteBlock(kind: .paragraph, text: L("表格、目录、块的颜色这些新写法，都在") + " " + NoteMentions.link(id: "editor", title: L("编辑器示例"))
                + " " + L("里。")),
            NoteBlock(kind: .divider),
            NoteBlock(kind: .page, text: "books"),
            NoteBlock(kind: .page, text: "meeting"),
            NoteBlock(kind: .page, text: "editor"),
        ]
        var meeting = NotePage(meta: meta("meeting", L("周会记录"), "🗓️", parent: "home", order: 3, ago: 7200))
        meeting.blocks = [NoteBlock(kind: .numbered, text: L("回顾上周")), NoteBlock(kind: .numbered, text: L("排本周的优先级"))]
        // 编辑器示例：目录、颜色、高亮、折叠标题、表格、提到页面、附件（附件只是个名字，示例模式不碰磁盘）
        var editor = NotePage(meta: meta("editor", L("编辑器示例"), "🧩", parent: "home", order: 5, ago: 300))
        let features = NoteTable(rows: [
            [L("写法"), L("快捷键"), L("效果")],
            [L("高亮"), "⌘⇧H", L("==像这样== 的黄色底")],
            [L("换种类"), "⌃⌘0…8", L("正文、标题、待办、列表、折叠块、代码")],
            [L("提到页面"), "[[ / @", L("显示成页面的图标和标题，点一下打开")],
        ])
        let quote = "assets/editor/" + L("季度报价单") + ".pdf"
        sampleFileSizes = [quote: 248_320]
        editor.blocks = [
            NoteBlock(kind: .toc),
            NoteBlock(kind: .heading2, text: L("颜色和高亮")),
            NoteBlock(kind: .paragraph, text: L("块可以换文字颜色，也可以加背景色；一句话里的重点用 ==高亮== 标出来。")),
            NoteBlock(kind: .paragraph, text: L("这一段是蓝色的字。"), color: NoteBlockColor(.blue)),
            NoteBlock(kind: .bullet, text: L("红色背景的列表项"), color: NoteBlockColor(.red, background: true)),
            NoteBlock(kind: .callout, text: L("提示框也能换背景色，这个是黄色的。"), extra: "📌", color: NoteBlockColor(.yellow, background: true)),
            NoteBlock(kind: .heading2, text: L("表格"), toggleable: true),
            NoteBlock(kind: .table, text: features.markdown, indent: 1),
            NoteBlock(kind: .heading2, text: L("折叠标题"), collapsed: true, toggleable: true),
            NoteBlock(kind: .paragraph, text: L("标题收起来时，下面缩进的内容都藏起来。"), indent: 1),
            NoteBlock(kind: .heading2, text: L("提到页面和附件")),
            NoteBlock(kind: .paragraph, text: L("上周讨论的结论记在") + " " + NoteMentions.link(id: "meeting", title: L("周会记录")) + " " + L("里，报价单在下面。")),
            NoteBlock(kind: .file, text: quote),
        ]
        let inbox = NotePage(meta: meta("inbox", L("收件箱"), "📥", order: 2, ago: 600),
                             blocks: [NoteBlock(kind: .paragraph, text: L("想到一个点子：给壁纸加一个按时间换的模式"))])
        var travel = NotePage(meta: meta("travel", L("旅行计划"), "✈️", order: 3, ago: 86400))
        travel.meta.favorite = true
        travel.blocks = [
            NoteBlock(kind: .heading2, text: L("行程")),
            NoteBlock(kind: .numbered, text: L("第一天：到了先去海边走走")),
            NoteBlock(kind: .numbered, text: L("第二天：上午爬山，晚上吃海鲜")),
            NoteBlock(kind: .heading2, text: L("要带的东西")),
            NoteBlock(kind: .todo, text: L("护照、充电器"), checked: true),
            NoteBlock(kind: .todo, text: L("相机和备用电池")),
        ]
        let pages = [home, meeting, editor, inbox, travel] + Self.sampleDatabases(now: now)
        library = NoteLibrary(pages: pages)
        expanded = ["home"]
        recent = ["meeting", "travel", "books"]  // 只在内存里（示例数据不记进设置）
        selection = "home"
    }
}

/// 斜杠菜单里的一项
struct SlashItem: Identifiable, Equatable {
    enum Action: Equatable {
        case block(NoteBlockKind)
        /// 折叠标题（一、二、三级）
        case toggleHeading(NoteBlockKind)
        /// 提到一个页面（弹出选页面的框）
        case mention
        case page
        case database
    }

    var action: Action
    var title: String
    var symbol: String
    var keywords: [String]
    var id: String { title }

    static var all: [SlashItem] {
        let kinds: [NoteBlockKind] = [.paragraph, .heading1, .heading2, .heading3, .todo, .bullet, .numbered, .toggle, .quote, .callout,
                                      .code, .divider, .image]
        let toggleHeadings: [(NoteBlockKind, String, [String])] = [
            (.heading1, L("折叠一级标题"), ["toggle heading 1", "toggleh1", "折叠一级标题", "折叠标题", "zhedie", "zdbt"]),  // l10n:keep 搜索关键词
            (.heading2, L("折叠二级标题"), ["toggle heading 2", "toggleh2", "折叠二级标题", "折叠标题", "zhedie", "zdbt"]),  // l10n:keep 搜索关键词
            (.heading3, L("折叠三级标题"), ["toggle heading 3", "toggleh3", "折叠三级标题", "折叠标题", "zhedie", "zdbt"]),  // l10n:keep 搜索关键词
        ]
        return kinds.map { SlashItem(action: .block($0), title: $0.title, symbol: $0.symbol, keywords: $0.keywords) }
            + toggleHeadings.map { SlashItem(action: .toggleHeading($0.0), title: $0.1, symbol: "chevron.right.square", keywords: $0.2) }
            + [NoteBlockKind.table, .toc, .file].map { SlashItem(action: .block($0), title: $0.title, symbol: $0.symbol, keywords: $0.keywords) }
            + [
                SlashItem(action: .mention, title: L("提到页面"), symbol: "at",
                          keywords: ["mention", "link to page", "@", "[[", "提到", "链接", "引用页面", "tidao", "lianjie"]),  // l10n:keep 搜索关键词
                SlashItem(action: .page, title: L("子页面"), symbol: "doc.text", keywords: ["page", "subpage", "页面", "子页面", "yemian"]),  // l10n:keep 搜索关键词
                SlashItem(action: .database, title: L("数据库"), symbol: "tablecells",
                          keywords: ["database", "table", "board", "数据库", "表格", "看板", "shujuku"]),  // l10n:keep 搜索关键词
            ]
    }
}
