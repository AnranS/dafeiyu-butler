import Foundation

/// 笔记的文件夹：~/Library/Application Support/Dafeiyu/Notes/
///
///     <id>.md                     每个页面一个文件（数据库也是一个页面，它的每一行也各是一个页面）
///     assets/<页面 id>/<文件>      图片等附件
///     .trash/<id>.md              删掉的页面（可以恢复；连同它下面的页面一起）
///     .history/<id>/<时间>.md      整段替换内容之前的旧版本（AI 工具改写、导入覆盖时留底）
///
/// App、命令行、MCP 服务器可能同时在改：每次写都先拿文件锁（.lock），文件整个原子替换。
/// 只读的时候不用锁。环境变量 DAFEIYU_NOTES_DIR 可以换一个文件夹（开发、试用时别碰自己真的笔记）。
public final class NoteStore: @unchecked Sendable {
    public let directory: String

    public init(directory: String = NoteStore.defaultDirectory) {
        self.directory = directory
    }

    public static var defaultDirectory: String {
        if let p = ProcessInfo.processInfo.environment["DAFEIYU_NOTES_DIR"]?.trimmingCharacters(in: .whitespaces), !p.isEmpty {
            return Paths.expand(p)
        }
        return Brand.support("Notes")
    }

    public var trashDirectory: String { Paths.join(directory, ".trash") }
    public var historyDirectory: String { Paths.join(directory, ".history") }
    public var assetsDirectory: String { Paths.join(directory, "assets") }
    var lockPath: String { Paths.join(directory, ".lock") }

    public func path(for id: String) -> String { Paths.join(directory, id + ".md") }
    func trashPath(for id: String) -> String { Paths.join(trashDirectory, id + ".md") }

    // MARK: 读

    /// 文件夹里的页面文件：id 和修改时间（App 用它判断哪些要重新读）
    public func files() -> [(id: String, modified: Date)] {
        list(directory)
    }

    /// 和命令行、MCP 在同一秒内修改了笔记也要能看出来。通用的 Paths.modificationDate 只取整秒。
    package static func modificationDate(_ path: String) -> Date? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let t = info.st_mtimespec
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_nsec) / 1_000_000_000)
    }

    private func list(_ dir: String) -> [(id: String, modified: Date)] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        return names.compactMap { name in
            guard name.hasSuffix(".md"), !name.hasPrefix(".") else { return nil }
            let id = String(name.dropLast(3))
            guard NoteID.isValid(id) else { return nil }
            return (id, Self.modificationDate(Paths.join(dir, name)) ?? .distantPast)
        }
    }

    public func load(_ id: String) -> NotePage? {
        guard NoteID.isValid(id) else { return nil }
        return read(path(for: id), id: id)
    }

    private func read(_ path: String, id: String) -> NotePage? {
        guard let data = FileManager.default.contents(atPath: path), let text = String(data: data, encoding: .utf8) else { return nil }
        var page = NoteMarkdown.parse(text, fallbackID: id, fallbackTitle: id, now: Paths.modificationDate(path) ?? Date())
        // 文件名才是 id（有人手动复制了一份文件时，两份不能是同一个 id）
        page.meta.id = id
        return page
    }

    /// 全部页面（不含删掉的）
    public func loadAll() -> [NotePage] {
        files().compactMap { load($0.id) }
    }

    /// 最近删除里的页面
    public func loadTrash() -> [NotePage] {
        list(trashDirectory).compactMap { read(trashPath(for: $0.id), id: $0.id) }
    }

    // MARK: 写

    /// 保存一个页面（touch：把“修改时间”改成现在）
    @discardableResult
    public func save(_ page: NotePage, touch: Bool = true, titles: (String) -> String? = { _ in nil }) throws -> NotePage {
        try withLock { try writeHoldingLock(page, touch: touch, titles: titles) }
    }

    /// 写一个页面，调用方已经在 withLock 里面（同一个进程再拿一次 flock 会一直等）。titles：子页面入口里写的标题
    @discardableResult
    public func writeHoldingLock(_ page: NotePage, touch: Bool = true, titles: (String) -> String? = { _ in nil }) throws -> NotePage {
        guard NoteID.isValid(page.id) else { throw NoteError.badID(page.id) }
        var page = page
        if touch { page.meta.updated = Date() }
        let text = NoteMarkdown.render(page, title: titles)
        try ensureDirectory(directory)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path(for: page.id)), options: .atomic)
        return page
    }

    /// 新建一个页面，排在同一个上级下面最后。order 不给时把同一个上级下面的页面读一遍算（页面多时慢，App 里直接给）
    @discardableResult
    public func create(title: String, parent: String? = nil, kind: NotePageKind = .page, icon: String? = nil, blocks: [NoteBlock] = [],
                       props: [String: NoteValue]? = nil, schema: [NoteProperty]? = nil, views: [NoteView]? = nil,
                       order: Double? = nil) throws -> NotePage {
        try withLock {
            let order = order ?? (files().compactMap { load($0.id) }.filter { $0.meta.parent == parent }.map(\.meta.order).max() ?? 0) + 1
            var id = NoteID.make()
            while Paths.exists(path(for: id)) || Paths.exists(trashPath(for: id)) { id = NoteID.make() }
            let meta = NoteMeta(id: id, title: title, icon: icon, parent: parent, kind: kind, order: order, props: props,
                                schema: schema, views: views)
            return try writeHoldingLock(NotePage(meta: meta, blocks: blocks), touch: false)
        }
    }

    /// 一个页面和它下面所有的页面（数据库的行也算）
    public func descendants(of id: String, in pages: [NotePage]) -> [String] {
        var children: [String: [String]] = [:]
        for p in pages { if let parent = p.meta.parent { children[parent, default: []].append(p.id) } }
        var out: [String] = []
        var stack = [id]
        var seen = Set<String>()
        while let next = stack.popLast() {
            guard seen.insert(next).inserted else { continue }
            out.append(next)
            stack += children[next] ?? []
        }
        return out
    }

    /// 删掉：连同下面的页面一起挪进“最近删除”。返回挪走了哪些
    @discardableResult
    public func trash(_ id: String) throws -> [String] {
        try withLock {
            let ids = descendants(of: id, in: loadAll())
            try ensureDirectory(trashDirectory)
            for i in ids where Paths.exists(path(for: i)) {
                let target = trashPath(for: i)
                if Paths.exists(target) { try? FileManager.default.removeItem(atPath: target) }
                try FileManager.default.moveItem(atPath: path(for: i), toPath: target)
            }
            return ids
        }
    }

    /// 从“最近删除”里恢复（连同一起删掉的下级）。上级已经不在了的话放到顶层
    @discardableResult
    public func restore(_ id: String) throws -> [String] {
        try withLock {
            let trashed = loadTrash()
            let ids = descendants(of: id, in: trashed)
            try ensureDirectory(directory)
            for i in ids where Paths.exists(trashPath(for: i)) {
                var target = path(for: i)
                if Paths.exists(target) {
                    // 同名的已经有了（极少见）：换个 id 恢复
                    target = path(for: NoteID.make())
                }
                try FileManager.default.moveItem(atPath: trashPath(for: i), toPath: target)
            }
            if var page = load(id), let parent = page.meta.parent, !Paths.exists(path(for: parent)) {
                page.meta.parent = nil
                try writeHoldingLock(page, touch: false)
            }
            return ids
        }
    }

    /// 从“最近删除”里彻底删掉（连同附件）
    public func purge(_ id: String) throws {
        try withLock {
            let ids = descendants(of: id, in: loadTrash())
            for i in ids {
                try? FileManager.default.removeItem(atPath: trashPath(for: i))
                try? FileManager.default.removeItem(atPath: Paths.join(assetsDirectory, i))
                try? FileManager.default.removeItem(atPath: Paths.join(historyDirectory, i))
            }
        }
    }

    /// 清空“最近删除”
    public func emptyTrash() throws {
        try withLock {
            for item in list(trashDirectory) {
                try? FileManager.default.removeItem(atPath: trashPath(for: item.id))
                try? FileManager.default.removeItem(atPath: Paths.join(assetsDirectory, item.id))
                try? FileManager.default.removeItem(atPath: Paths.join(historyDirectory, item.id))
            }
        }
    }

    /// 留一份旧版本（整段替换内容之前）。最多留 20 份，旧的删掉
    public func saveHistory(_ page: NotePage, now: Date = Date()) {
        try? writeHistory(page, now: now)
    }

    /// 自动保存遇到冲突时必须先成功备份外部版本，失败就保留两边的改动，等用户重试。
    func writeHistory(_ page: NotePage, now: Date = Date()) throws {
        let dir = Paths.join(historyDirectory, page.id)
        try ensureDirectory(dir)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let file = Paths.join(dir, f.string(from: now) + ".md")
        try Data(NoteMarkdown.render(page).utf8).write(to: URL(fileURLWithPath: file), options: .atomic)
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
        for old in all.dropLast(20) { try? FileManager.default.removeItem(atPath: Paths.join(dir, old)) }
    }

    /// 一个页面留着的旧版本（新的在前）
    public func history(of id: String) -> [String] {
        let dir = Paths.join(historyDirectory, id)
        let all = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
        return all.reversed().map { Paths.join(dir, $0) }
    }

    /// 把一个文件放进这个页面的附件里，返回正文里用的相对路径（assets/<页面>/<文件名>）。重名的在后面加编号
    public func importAsset(from source: String, for pageID: String) throws -> String {
        let dir = Paths.join(assetsDirectory, pageID)
        try ensureDirectory(dir)
        let name = Paths.name(source)
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var candidate = name
        var n = 2
        while Paths.exists(Paths.join(dir, candidate)) {
            candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            n += 1
        }
        try FileManager.default.copyItem(atPath: source, toPath: Paths.join(dir, candidate))
        return "assets/\(pageID)/\(candidate)"
    }

    /// 把一段数据（粘贴进来的图片）存成附件
    public func importAsset(data: Data, name: String, for pageID: String) throws -> String {
        let dir = Paths.join(assetsDirectory, pageID)
        try ensureDirectory(dir)
        var candidate = name
        var n = 2
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        while Paths.exists(Paths.join(dir, candidate)) {
            candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            n += 1
        }
        try data.write(to: URL(fileURLWithPath: Paths.join(dir, candidate)), options: .atomic)
        return "assets/\(pageID)/\(candidate)"
    }

    /// 正文里图片的路径换成磁盘上的完整路径（相对路径相对于笔记文件夹）
    public func resolve(_ link: String) -> String {
        if link.hasPrefix("/") || link.hasPrefix("~") { return Paths.expand(link) }
        return Paths.join(directory, link)
    }

    // MARK: 锁

    func ensureDirectory(_ dir: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// 加锁执行（同一时间只有一个进程在写）
    public func withLock<T>(_ body: () throws -> T) throws -> T {
        try ensureDirectory(directory)
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: lockPath]) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw CocoaError(.fileLocking, userInfo: [NSFilePathErrorKey: lockPath]) }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}

public enum NoteError: Error, LocalizedError, Equatable {
    case badID(String)
    case notFound(String)
    case notDatabase(String)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .badID(let id): return L("页面 id 不对：\(id)")
        case .notFound(let id): return L("没有找到页面：\(id)")
        case .notDatabase(let id): return L("这不是一个数据库：\(id)")
        case .invalid(let message): return message
        }
    }
}

// MARK: - 一组页面

/// 读进来的全部页面：按上级排好的树、按 id 找、搜索
public struct NoteLibrary: Sendable {
    public private(set) var pages: [String: NotePage]
    /// 每页的纯文本，和折叠过大小写、变音符号的标题和正文（搜索用：启动器每敲一个字搜一遍，不能每次现拼、现折叠）
    private var plain: [String: String] = [:]
    private var foldedBody: [String: String] = [:]
    private var foldedTitle: [String: String] = [:]
    /// 反向链接：每页正文里提到了哪些页面，和反过来每页被哪些页面提到（只在那一页的正文变了时重算那一页）
    private var linksOut: [String: Set<String>] = [:]
    private var linksIn: [String: Set<String>] = [:]

    public init(pages: [NotePage]) {
        self.pages = Dictionary(pages.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.meta.updated >= b.meta.updated ? a : b })
        for p in self.pages.values { index(p, blocksChanged: true) }
    }

    public subscript(id: String) -> NotePage? { pages[id] }

    public mutating func upsert(_ page: NotePage) {
        let old = pages[page.id]
        pages[page.id] = page
        index(page, blocksChanged: old.map { !$0.blocks.elementsEqual(page.blocks) { $0.sameContent(as: $1) } } ?? true)
    }
    public mutating func remove(_ id: String) {
        pages[id] = nil
        plain[id] = nil
        foldedBody[id] = nil
        foldedTitle[id] = nil
        setLinks(from: id, to: [])
        linksOut[id] = nil
    }

    private mutating func index(_ page: NotePage, blocksChanged: Bool) {
        if blocksChanged || plain[page.id] == nil {
            let text = page.plainText
            plain[page.id] = text
            foldedBody[page.id] = Self.fold(text)
            setLinks(from: page.id, to: NoteMentions.targets(in: page.blocks))
        }
        foldedTitle[page.id] = Self.fold(page.meta.title)
    }

    /// 改一页提到的页面：只动多出来的、少掉的那几条
    private mutating func setLinks(from id: String, to targets: Set<String>) {
        let old = linksOut[id] ?? []
        guard old != targets || linksOut[id] == nil else { return }
        for t in old.subtracting(targets) {
            linksIn[t]?.remove(id)
            if linksIn[t]?.isEmpty == true { linksIn[t] = nil }
        }
        for t in targets.subtracting(old) { linksIn[t, default: []].insert(id) }
        linksOut[id] = targets
    }

    /// 反向链接：正文里提到了这个页面的页面（不算它自己），最近改过的在前
    public func backlinks(to id: String) -> [NotePage] {
        (linksIn[id] ?? []).compactMap { $0 == id ? nil : pages[$0] }
            .sorted { ($0.meta.updated, $1.displayTitle) > ($1.meta.updated, $0.displayTitle) }
    }

    /// 这一页正文里提到的页面 id
    public func mentions(from id: String) -> Set<String> { linksOut[id] ?? [] }

    /// 搜索时用的写法：不分大小写、不管变音符号（É = e）
    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// 折叠过的两段文字：按 UTF-8 字节找（memmem），比逐个字符比快得多
    static func contains(_ haystack: String, _ needle: String) -> Bool {
        var h = haystack, n = needle
        return h.withUTF8 { hb in
            n.withUTF8 { nb in
                guard !nb.isEmpty else { return true }
                guard hb.count >= nb.count, let hp = hb.baseAddress, let np = nb.baseAddress else { return false }
                return memmem(hp, hb.count, np, nb.count) != nil
            }
        }
    }

    /// 某个上级下面的页面（nil 是顶层），按先后排。上级是数据库的行不算（它们在数据库里列）
    public func children(of parent: String?) -> [NotePage] {
        pages.values.filter { $0.meta.parent == parent && !isRow($0) }
            .sorted { ($0.meta.order, $0.displayTitle) < ($1.meta.order, $1.displayTitle) }
    }

    /// 上级不在了的页面（文件被手动删了）当顶层
    public var roots: [NotePage] {
        pages.values.filter { p in p.meta.parent.map { pages[$0] == nil } ?? true }
            .sorted { ($0.meta.order, $0.displayTitle) < ($1.meta.order, $1.displayTitle) }
    }

    /// 是不是数据库里的一行
    public func isRow(_ page: NotePage) -> Bool {
        guard let parent = page.meta.parent else { return false }
        return pages[parent]?.isDatabase == true
    }

    /// 数据库里的行
    public func rows(of database: String) -> [NotePage] {
        pages.values.filter { $0.meta.parent == database }.sorted { ($0.meta.order, $0.meta.created) < ($1.meta.order, $1.meta.created) }
    }

    /// 从顶层到这个页面的一串（面包屑）
    public func path(to id: String) -> [NotePage] {
        var out: [NotePage] = []
        var seen = Set<String>()
        var current = pages[id]
        while let p = current, seen.insert(p.id).inserted {
            out.insert(p, at: 0)
            current = p.meta.parent.flatMap { pages[$0] }
        }
        return out
    }

    public var favorites: [NotePage] {
        pages.values.filter(\.meta.favorite).sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    /// 最近改过的
    public func recent(_ limit: Int = 8) -> [NotePage] {
        Array(pages.values.sorted { $0.meta.updated > $1.meta.updated }.prefix(limit))
    }

    /// 标题（子页面入口里写的）
    public func title(_ id: String) -> String? {
        guard let p = pages[id] else { return nil }
        return [p.meta.icon, p.displayTitle].compactMap { $0 }.joined(separator: " ")
    }

    /// 全文搜索：标题和正文里有这个词的，标题里有的排前面；每个结果带一小段上下文
    public func search(_ query: String, limit: Int = 50) -> [NoteSearchHit] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, limit > 0 else { return [] }
        let fq = Self.fold(q)
        // 先只判断命中没有（快），排好序以后只给要返回的那几个取摘要
        var found: [(page: NotePage, title: Bool, body: Bool, prop: String?)] = []
        for p in pages.values {
            let titleHit = Self.contains(foldedTitle[p.id] ?? Self.fold(p.meta.title), fq)
            let bodyHit = Self.contains(foldedBody[p.id] ?? Self.fold(p.plainText), fq)
            // 数据库的行：各个字段的值也算
            var propHit: String?
            if !bodyHit, !titleHit, let props = p.meta.props, let db = p.meta.parent.flatMap({ pages[$0] }), let schema = db.meta.schema {
                for prop in schema {
                    if let v = props[prop.id], let s = NoteDatabase.display(v, prop), Self.contains(Self.fold(s), fq) {
                        propHit = "\(prop.name)：\(s)"  // l10n:keep 字段名：值
                        break
                    }
                }
            }
            guard titleHit || bodyHit || propHit != nil else { continue }
            found.append((p, titleHit, bodyHit, propHit))
        }
        found.sort { a, b in
            if a.title != b.title { return a.title }
            return a.page.meta.updated > b.page.meta.updated
        }
        return found.prefix(limit).map { hit in
            let body = plain[hit.page.id] ?? hit.page.plainText
            let range = hit.body ? body.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) : nil
            let snippet = range.map { NoteSearchHit.snippet(body, around: $0) } ?? hit.prop ?? String(body.prefix(80))
            return NoteSearchHit(id: hit.page.id, title: hit.page.displayTitle, icon: hit.page.meta.icon, snippet: snippet,
                                 titleMatch: hit.title, updated: hit.page.meta.updated)
        }
    }
}

public struct NoteSearchHit: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var icon: String?
    public var snippet: String
    public var titleMatch: Bool
    public var updated: Date

    /// 命中的那个词前后各一段
    static func snippet(_ text: String, around range: Range<String.Index>, radius: Int = 36) -> String {
        let start = text.index(range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        var s = String(text[start..<end]).replacingOccurrences(of: "\n", with: " ")
        if start > text.startIndex { s = "…" + s }
        if end < text.endIndex { s += "…" }
        return s
    }
}
