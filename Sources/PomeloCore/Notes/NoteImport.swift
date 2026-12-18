import Foundation

// 导入：Notion 导出的 “Markdown & CSV”（.zip 或者解压好的文件夹）、普通的 Markdown 文件夹（Obsidian 等）、单个 .md、单个 .csv。
//
// Notion 导出的样子：
//
//     项目 0123…cdef.md             ← 页面：文件名是 “标题 + 空格 + 32 位十六进制 id”，正文第一行是 “# 标题”
//     项目 0123…cdef/               ← 它的下级页面、图片
//         子页面 4567…89ab.md
//         图.png
//         任务 89ab…0123.csv        ← 数据库（当前视图里的行）
//         任务 89ab…0123_all.csv    ← 数据库（全部的行；两个都有时用这个）
//         任务 89ab…0123/           ← 数据库每一行的页面：标题下面先是几行 “字段: 值”，再是正文
//             写周报 cdef…4567.md
//
// 页面之间的链接是相对路径（URL 编码过）：单独一行的变成子页面的入口，句子里的变成 notes://<新 id>；
// 引用到的图片、附件复制进笔记的附件。别的 Markdown 文件夹：一个文件一个页面，文件夹是一个空页面（里面是下级页面的入口），
// [[双链]] 和 ![[图片]] 也认。同名的 “X.md + X/” 在哪儿都当成 “页面 + 它的下级”。
//
// 导入的东西当成不可信的：符号链接一律不跟、附件路径里不能有 ..、太大的文件跳过、不执行里面的任何东西（解压只用系统的 ditto）。
// 都是新建的页面（新的 id），不会覆盖已有的笔记；写文件都经过 NoteStore。

/// 导入的结果
public struct NoteImportReport: Equatable, Sendable {
    /// 没导入的文件和原因
    public struct Skipped: Equatable, Sendable {
        /// 相对于导入的文件夹的路径（链接里写的路径就是链接里的样子）
        public var path: String
        public var reason: String

        public init(path: String, reason: String) {
            self.path = path
            self.reason = reason
        }
    }

    /// 这次新建的最上面那一页：导入的东西都在它下面（只导入了一个页面 / 数据库时就是它自己）
    public var rootID: String?
    /// 新建的页面（不算数据库和数据库的行；文件夹变成的页面、外面包的那一页也算）
    public var pages = 0
    public var databases = 0
    /// 数据库里的行
    public var rows = 0
    /// 复制进笔记附件的图片、文件
    public var attachments = 0
    public var skipped: [Skipped] = []

    public init() {}

    /// 一句话说结果（界面上提示用）
    public var summary: String {
        var parts: [String] = []
        if pages > 0 || databases == 0 { parts.append(L("\(pages) 个页面")) }
        if databases > 0 { parts.append(L("\(databases) 个数据库（\(rows) 行）")) }
        if attachments > 0 { parts.append(L("\(attachments) 个附件")) }
        let list = parts.joined(separator: L("、"))
        return skipped.isEmpty ? L("导入了 \(list)") : L("导入了 \(list)，跳过了 \(skipped.count) 项")
    }
}

/// 把 Notion 导出、Markdown 文件夹、.md、.csv 导入成笔记
public struct NoteImporter: Sendable {
    public let store: NoteStore
    /// Markdown / CSV 文件最多读多少字节（更大的跳过）
    public var maxTextBytes = 20 * 1024 * 1024
    /// 一个附件最多多少字节
    public var maxAssetBytes = 200 * 1024 * 1024
    /// 最多看多少个文件和文件夹
    public var maxItems = 20_000

    public init(store: NoteStore) {
        self.store = store
    }

    /// 导入一个文件或文件夹（按扩展名分）：Notion 导出的 .zip、文件夹（Notion 解压后的、Obsidian 等）、.md、.csv。
    /// parent：放在哪个页面下面（nil 是顶层）。要解压、复制图片，比较慢，别在主线程上调
    public func importItem(at path: String, parent: String? = nil) throws -> NoteImportReport {
        let expanded = Paths.expand(path)
        // 选中的本身是个链接的话跟过去（这是用户自己选的）；里面的链接一律不跟
        let input = Paths.realpath(expanded) ?? expanded
        guard Paths.exists(input) else { throw NoteError.invalid(L("找不到要导入的文件：\(Paths.name(path))")) }
        if let parent {
            guard let page = store.load(parent) else { throw NoteError.notFound(parent) }
            if page.isDatabase { throw NoteError.invalid(L("不能导入到数据库里，请选一个普通页面")) }
        }
        let run = NoteImportRun(self, parent: parent)
        if Paths.isDirectory(input) { return try run.importFolder(input) }
        let ext = (input as NSString).pathExtension.lowercased()
        // Word、RTF、网页、印象笔记：先转成 Markdown（见 NoteRichImport）
        if NoteRichImport.handles(ext) { return try NoteRichImport.importItem(input, ext: ext, importer: self, parent: parent) }
        switch ext {
        case "zip": return try run.importZip(input)
        case "md", "markdown": return try run.importMarkdownFile(input)
        case "csv": return try run.importCSVFile(input)
        default:
            throw NoteError.invalid(L("不支持这种文件：\(Paths.name(input))。能导入 Notion 导出的 .zip、Markdown 文件夹、.md、.csv、Word、RTF、网页和印象笔记的 .enex"))
        }
    }
}

extension NoteStore {
    /// 一个还没用过的页面 id：笔记文件夹里、最近删除里都没有，也不在 taken 里
    func unusedNoteID(excluding taken: Set<String>) -> String {
        var id = NoteID.make()
        while taken.contains(id) || Paths.exists(path(for: id)) || Paths.exists(trashPath(for: id)) { id = NoteID.make() }
        return id
    }
}

// MARK: - 扫出来的东西

/// 读出来的一个 Markdown 页面
struct NoteImportPage {
    var title: String
    /// 标题是正文第一行的 “# 标题”（不是文件名）
    var titleFromHeading: Bool
    var icon: String?
    var body: String
    /// 数据库的行：标题下面那几行 “字段: 值”（已经从正文里去掉了）
    var propLines: [(key: String, value: String)]
}

/// 扫出来的一个页面 / 数据库 / 文件夹
final class NoteImportNode {
    enum Kind { case page, database, folder }

    let kind: Kind
    /// 文件名里的标题（去掉了 Notion 的 id）；文件夹、外面包的那一页就是它的名字
    var name: String
    /// 文件名里 Notion 的 32 位十六进制 id
    var hex: String?
    /// 页面的 .md；数据库的 .csv（有 _all.csv 时是它）
    var file: String?
    /// 数据库的另一个 CSV（链接可能指向任何一个）
    var otherFiles: [String] = []
    /// 数据库同名的 .md：我们自己导出的说明和表格
    var descriptionFile: String?
    /// 同名的文件夹：下级页面、数据库的行、图片
    var folder: String?
    var children: [NoteImportNode] = []
    var id = ""
    /// 数据库的行：先读出来和 CSV 对上，建页面时接着用
    var parsed: NoteImportPage?

    init(_ kind: Kind, name: String, hex: String? = nil) {
        self.kind = kind
        self.name = name
        self.hex = hex
    }

    /// 和 CSV 对行时用的标题
    var rowTitle: String { parsed?.title ?? name }
}

// MARK: - 一次导入

final class NoteImportRun {
    let importer: NoteImporter
    let parent: String?
    let now = Date()
    var store: NoteStore { importer.store }
    var report = NoteImportReport()

    /// 导入的根目录（真实路径）：附件不能跑出它
    var root = "/"
    /// 扫过的文件和文件夹个数
    var items = 0
    var tooMany = false
    /// 这次用掉的 id
    var taken = Set<String>()
    /// 文件（规范化的路径）→ 新页面的 id
    var pathIndex: [String: String] = [:]
    /// Notion 的 32 位 id → 新页面的 id
    var hexIndex: [String: String] = [:]
    /// 文件名（小写，不带 .md）→ 页面：给 [[双链]] 用
    var nameIndex: [String: [(dir: String, id: String)]] = [:]
    /// 别的文件的文件名（小写）→ 路径：给 ![[图片]] 用
    var fileIndex: [String: [String]] = [:]
    /// 页面的标题（写子页面入口时用）
    var titles: [String: String] = [:]
    /// 已经复制过的附件（页面 id + 真实路径 → assets/…）
    var copied: [String: String] = [:]
    var skippedKeys = Set<String>()
    /// 用 store.create 建的最上面那一页
    var created: NotePage?

    init(_ importer: NoteImporter, parent: String?) {
        self.importer = importer
        self.parent = parent
    }

    // MARK: 入口

    func importFolder(_ dir: String) throws -> NoteImportReport {
        root = Paths.realpath(dir) ?? dir
        return try finish(scan(root, depth: 0), wrapperName: Self.wrapperTitle(Paths.name(dir)))
    }

    func importZip(_ zip: String) throws -> NoteImportReport {
        let tmp = Paths.join(NSTemporaryDirectory(), "dafeiyu-import-" + UUID().uuidString)
        try makeDirectory(tmp)
        defer { try? FileManager.default.removeItem(atPath: tmp) }
        var dir = Paths.join(tmp, "export")
        try unzip(zip, to: dir)
        // Notion 的大导出：zip 里面还是 zip（Export-…-Part-1.zip 这样分成几个），都解到一起
        let inner = Paths.children(dir).filter { !$0.hasPrefix(".") && $0 != "__MACOSX" }
        if !inner.isEmpty, inner.allSatisfy({ $0.lowercased().hasSuffix(".zip") && Self.isRegularFile(Paths.join(dir, $0)) }) {
            let merged = Paths.join(tmp, "merged")
            for name in inner.sorted() { try unzip(Paths.join(dir, name), to: merged) }
            dir = merged
        }
        root = Paths.realpath(dir) ?? dir
        let name = (Paths.name(zip) as NSString).deletingPathExtension
        return try finish(scan(root, depth: 0), wrapperName: Self.wrapperTitle(name))
    }

    func importMarkdownFile(_ file: String) throws -> NoteImportReport {
        let dir = Paths.realpath(Paths.parent(file)) ?? Paths.parent(file)
        root = dir
        let path = Paths.join(dir, Paths.name(file))
        try checkSize(path)
        let base = (Paths.name(file) as NSString).deletingPathExtension
        let (title, hex) = Self.splitNotionName(base)
        let node = NoteImportNode(.page, name: title, hex: hex)
        node.file = path
        attachFolder(node, dir: dir, base: base)
        indexFiles(in: dir)
        return try finish([node], wrapperName: title)
    }

    func importCSVFile(_ file: String) throws -> NoteImportReport {
        let dir = Paths.realpath(Paths.parent(file)) ?? Paths.parent(file)
        root = dir
        var base = (Paths.name(file) as NSString).deletingPathExtension
        var chosen = Paths.join(dir, Paths.name(file))
        // Notion 的 “名字 id_all.csv” 和 “名字 id.csv”：用 _all 的（全部的行），名字、文件夹按不带 _all 的
        if base.hasSuffix("_all") {
            let stripped = String(base.dropLast(4))
            if Self.splitNotionName(stripped).hex != nil || Self.isRegularFile(Paths.join(dir, stripped + ".csv")) { base = stripped }
        } else if Self.isRegularFile(Paths.join(dir, base + "_all.csv")) {
            chosen = Paths.join(dir, base + "_all.csv")
        }
        try checkSize(chosen)
        let (title, hex) = Self.splitNotionName(base)
        let node = NoteImportNode(.database, name: title, hex: hex)
        node.file = chosen
        node.otherFiles = [Paths.join(dir, base + ".csv"), Paths.join(dir, base + "_all.csv")]
            .filter { $0 != chosen && Self.isRegularFile($0) }
        let description = Paths.join(dir, base + ".md")
        if Self.isRegularFile(description) { node.descriptionFile = description }
        attachFolder(node, dir: dir, base: base)
        indexFiles(in: dir)
        return try finish([node], wrapperName: title)
    }

    func makeDirectory(_ dir: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func unzip(_ zip: String, to dir: String) throws {
        try makeDirectory(dir)
        // 只用系统自带的 ditto 解压，参数直接传（不经过 shell）。zip 里 ../ 开头的路径 ditto 会放回目标文件夹里面；
        // 符号链接会原样解出来，所以后面扫的时候一律不跟
        let r = Shell.run("/usr/bin/ditto", ["-x", "-k", zip, dir], timeout: 3600)
        guard r.ok else { throw NoteError.invalid(L("解压失败：\(Paths.name(zip))")) }
    }

    func checkSize(_ file: String) throws {
        var st = stat()
        guard lstat(file, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw NoteError.invalid(L("读不了这个文件：\(Paths.name(file))")) }
        guard Int64(st.st_size) <= Int64(importer.maxTextBytes) else { throw NoteError.invalid(L("文件太大，没有导入：\(Paths.name(file))")) }
    }

    /// 和文件同名的文件夹（Notion 放下级页面、数据库的行、图片的地方）
    func attachFolder(_ node: NoteImportNode, dir: String, base: String) {
        let folder = Paths.join(dir, base)
        guard Paths.isDirectory(folder) else { return }
        node.folder = folder
        node.children = node.kind == .database ? scanRows(folder, depth: 1) : scan(folder, depth: 1)
    }

    /// 单个文件导入时，旁边的文件也记下来（![[图片]] 按文件名找）
    func indexFiles(in dir: String) {
        for name in Paths.children(dir) where !name.hasPrefix(".") {
            let p = Paths.join(dir, name)
            guard Self.isRegularFile(p), !Self.isNoteFile(p) else { continue }
            fileIndex[Self.key(name), default: []].append(p)
        }
    }

    /// 扫出来的导入进去：只有一个就是它自己，多个的话外面包一页（名字是导出的文件夹 / zip 的名字）
    func finish(_ nodes: [NoteImportNode], wrapperName: String) throws -> NoteImportReport {
        guard !nodes.isEmpty else {
            throw NoteError.invalid(L("没有找到能导入的 Markdown 或 CSV 文件（从 Notion 导出时选 “Markdown & CSV”）"))
        }
        let top: NoteImportNode
        if nodes.count == 1 {
            top = nodes[0]
        } else {
            top = NoteImportNode(.folder, name: wrapperName)
            top.children = nodes
        }
        // 最上面那页用 store.create 建（排在同一个上级下面的最后）；下面的页面先都分好新的 id，链接才能改写
        let first = try store.create(title: top.name, parent: parent, kind: top.kind == .database ? .database : .page)
        created = first
        top.id = first.id
        taken.insert(first.id)
        assignIDs(top.children)
        index(top)
        report.rootID = first.id
        do {
            try build(top, parent: parent, order: first.meta.order, row: nil)
        } catch {
            // 写到一半出错（磁盘满了之类）：已经建好的挪进最近删除，不留半截
            _ = try? store.trash(first.id)
            throw error
        }
        return report
    }

    func assignIDs(_ nodes: [NoteImportNode]) {
        for node in nodes {
            node.id = newID()
            assignIDs(node.children)
        }
    }

    func newID() -> String {
        let id = store.unusedNoteID(excluding: taken)
        taken.insert(id)
        return id
    }

    /// 记下每个文件对应的新 id（改写链接用）
    func index(_ node: NoteImportNode) {
        titles[node.id] = node.name
        var files = node.otherFiles
        if let f = node.file { files.append(f) }
        if let f = node.descriptionFile { files.append(f) }
        if node.kind == .folder, let d = node.folder { files.append(d) }
        for f in files { pathIndex[Self.key(Self.normalize(f))] = node.id }
        if let hex = node.hex { hexIndex[hex] = node.id }
        if let f = node.file ?? node.folder {
            let base = node.file != nil ? (Paths.name(f) as NSString).deletingPathExtension : Paths.name(f)
            for k in Set([Self.key(base), Self.key(node.name)]) where !k.isEmpty {
                nameIndex[k, default: []].append((dir: Paths.parent(f), id: node.id))
            }
        }
        for child in node.children { index(child) }
    }

    // MARK: 扫文件夹

    func scan(_ dir: String, depth: Int) -> [NoteImportNode] {
        guard depth < 40 else {
            skip(dir, L("文件夹套得太深，没有导入"))
            return []
        }
        var mds: [(base: String, path: String)] = []
        var csvs: [(base: String, path: String)] = []
        var dirs: [String: String] = [:]
        var dirList: [(name: String, path: String)] = []
        for name in Paths.children(dir).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            // 隐藏的（.obsidian、.DS_Store）和 zip 里 macOS 的资源分叉不要
            if name.hasPrefix(".") || name == "__MACOSX" { continue }
            items += 1
            if items > importer.maxItems {
                if !tooMany { skip(dir, L("文件太多，后面的没有导入")) }
                tooMany = true
                break
            }
            let path = Paths.join(dir, name)
            var st = stat()
            guard lstat(path, &st) == 0 else { continue }
            switch st.st_mode & S_IFMT {
            case S_IFLNK:
                skip(path, L("是符号链接，没有跟过去"))
                continue
            case S_IFDIR:
                dirs[Self.key(name)] = path
                dirList.append((name, path))
                continue
            case S_IFREG:
                break
            default:
                continue
            }
            let ext = (name as NSString).pathExtension.lowercased()
            let base = (name as NSString).deletingPathExtension
            switch ext {
            case "md", "markdown", "csv":
                guard Int64(st.st_size) <= Int64(importer.maxTextBytes) else {
                    skip(path, L("文件太大，没有导入"))
                    continue
                }
                if ext == "csv" { csvs.append((base, path)) } else { mds.append((base, path)) }
            default:
                fileIndex[Self.key(name), default: []].append(path)
            }
        }

        // 数据库：Notion 同时导出 “名字 id.csv”（当前视图的行）和 “名字 id_all.csv”（全部的行），用 _all 的
        let csvBases = Set(csvs.map { Self.key($0.base) })
        var groups: [(base: String, plain: String?, all: String?)] = []
        func group(_ base: String) -> Int {
            if let i = groups.firstIndex(where: { Self.key($0.base) == Self.key(base) }) { return i }
            groups.append((base, nil, nil))
            return groups.count - 1
        }
        for csv in csvs {
            if csv.base.hasSuffix("_all") {
                let stripped = String(csv.base.dropLast(4))
                if Self.splitNotionName(stripped).hex != nil || csvBases.contains(Self.key(stripped)) {
                    groups[group(stripped)].all = csv.path
                    continue
                }
            }
            groups[group(csv.base)].plain = csv.path
        }

        var nodes: [NoteImportNode] = []
        var usedDirs = Set<String>()
        for g in groups {
            let (title, hex) = Self.splitNotionName(g.base)
            let node = NoteImportNode(.database, name: title, hex: hex)
            node.file = g.all ?? g.plain
            node.otherFiles = [g.plain, g.all].compactMap { $0 }.filter { $0 != node.file }
            // 同名的 .md：我们自己导出的数据库的说明（和一张表）
            if let i = mds.firstIndex(where: { Self.key($0.base) == Self.key(g.base) }) {
                node.descriptionFile = mds[i].path
                mds.remove(at: i)
            }
            if let d = dirs[Self.key(g.base)] {
                node.folder = d
                usedDirs.insert(Self.key(g.base))
            }
            nodes.append(node)
        }
        for md in mds {
            let (title, hex) = Self.splitNotionName(md.base)
            let node = NoteImportNode(.page, name: title, hex: hex)
            node.file = md.path
            let k = Self.key(md.base)
            if let d = dirs[k], !usedDirs.contains(k) {
                node.folder = d
                usedDirs.insert(k)
            }
            nodes.append(node)
        }
        for d in dirList where !usedDirs.contains(Self.key(d.name)) {
            let (title, hex) = Self.splitNotionName(d.name)
            let node = NoteImportNode(.folder, name: title.isEmpty ? d.name : title, hex: hex)
            node.folder = d.path
            nodes.append(node)
        }
        for node in nodes {
            guard let folder = node.folder else { continue }
            node.children = node.kind == .database ? scanRows(folder, depth: depth + 1) : scan(folder, depth: depth + 1)
        }
        // 只放着图片、附件的文件夹不建页面
        nodes.removeAll { $0.kind == .folder && $0.children.isEmpty }
        return nodes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 数据库的文件夹：里面的页面都是它的行（数据库里直接再放一个数据库，Notion 不会这样，跳过）
    func scanRows(_ dir: String, depth: Int) -> [NoteImportNode] {
        scan(dir, depth: depth).filter { node in
            guard node.kind == .database else { return true }
            skip(node.file ?? dir, L("数据库里面的数据库没有导入"))
            return false
        }
    }

    // MARK: 建页面

    /// 数据库的一行：标题和各字段的值
    struct RowValues {
        var title: String
        var props: [String: NoteValue]
    }

    func build(_ node: NoteImportNode, parent: String?, order: Double, row: RowValues?) throws {
        switch node.kind {
        case .folder:
            // 文件夹（和外面包的那一页）：正文是下级页面的入口
            let blocks = node.children.map { NoteBlock(kind: .page, text: $0.id) }
            let title = row.flatMap { $0.title.isEmpty ? nil : $0.title } ?? node.name
            try save(node, title: title, kind: .page, parent: parent, order: order, blocks: blocks, props: row?.props, isRow: row != nil)
            for (i, child) in node.children.enumerated() { try build(child, parent: node.id, order: Double(i + 1), row: nil) }
        case .page:
            try buildPage(node, parent: parent, order: order, row: row)
        case .database:
            try buildDatabase(node, parent: parent, order: order)
        }
    }

    func buildPage(_ node: NoteImportNode, parent: String?, order: Double, row: RowValues?) throws {
        var title = node.name
        var icon: String?
        var blocks: [NoteBlock] = []
        var referenced: [String] = []
        if let file = node.file, let page = node.parsed ?? readPage(file, fallbackTitle: node.name, rowNames: nil) {
            title = page.title
            icon = page.icon
            blocks = convertBlocks(page.body, file: file, pageID: node.id, referenced: &referenced)
        }
        node.parsed = nil
        if let row, !row.title.isEmpty { title = row.title }
        try save(node, title: title, icon: icon, kind: .page, parent: parent, order: order, blocks: blocks, props: row?.props, isRow: row != nil)
        // 下级页面：正文里先提到的排前面，别的按文件名
        var orders: [String: Double] = [:]
        let childIDs = Set(node.children.map(\.id))
        for id in referenced where orders[id] == nil && childIDs.contains(id) { orders[id] = Double(orders.count + 1) }
        for child in node.children where orders[child.id] == nil { orders[child.id] = Double(orders.count + 1) }
        for child in node.children.sorted(by: { (orders[$0.id] ?? 0) < (orders[$1.id] ?? 0) }) {
            try build(child, parent: node.id, order: orders[child.id] ?? 0, row: nil)
        }
    }

    func buildDatabase(_ node: NoteImportNode, parent: String?, order: Double) throws {
        var table = NoteCSV.Table(schema: NoteDatabase.normalized(nil), rows: [])
        if let file = node.file, let text = readText(file) { table = NoteCSV.table(NoteCSV.parse(text)) }
        var schema = table.schema
        let names = Set(schema.filter { $0.type != .title }.map(\.name))
        // 行的页面先读出来：标题用来和 CSV 的行对上；标题下面那几行 “字段: 值” 去掉（值以 CSV 为准）
        for child in node.children where child.kind == .page {
            if let file = child.file { child.parsed = readPage(file, fallbackTitle: child.name, rowNames: names) }
        }
        var free = node.children
        var entries: [(node: NoteImportNode?, row: NoteCSV.Row)] = []
        for r in table.rows {
            if let i = matchRow(r.title, in: free) {
                entries.append((free[i], r))
                free.remove(at: i)
            } else {
                entries.append((nil, r))
            }
        }
        // CSV 里没有的行页面：值从它自己那几行 “字段: 值” 里读
        for child in free {
            var props: [String: NoteValue] = [:]
            for line in child.parsed?.propLines ?? [] {
                guard let k = schema.firstIndex(where: { $0.type != .title && $0.name == line.key }) else { continue }
                if let v = NoteCSV.value(line.value, for: &schema[k]) { props[schema[k].id] = v }
            }
            entries.append((child, NoteCSV.Row(title: "", props: props)))
        }
        // 说明：我们自己导出的数据库，同名的 .md 里是说明和一张表（表不要，行在 CSV 里）
        var title = node.name
        var icon: String?
        var blocks: [NoteBlock] = []
        if let file = node.descriptionFile, let page = readPage(file, fallbackTitle: node.name, rowNames: nil) {
            title = page.title
            icon = page.icon
            var referenced: [String] = []
            blocks = convertBlocks(Self.dropTrailingTable(page.body), file: file, pageID: node.id, referenced: &referenced)
        }
        try save(node, title: title, icon: icon, kind: .database, parent: parent, order: order, blocks: blocks,
                 schema: schema, views: NoteDatabase.newViews(schema: schema))
        for (i, entry) in entries.enumerated() {
            let values = RowValues(title: entry.row.title, props: entry.row.props)
            if let child = entry.node {
                try build(child, parent: node.id, order: Double(i + 1), row: values)
            } else {
                // CSV 里有、没有页面文件的行
                let rowNode = NoteImportNode(.page, name: entry.row.title)
                rowNode.id = newID()
                try save(rowNode, title: entry.row.title, kind: .page, parent: node.id, order: Double(i + 1), blocks: [],
                         props: entry.row.props, isRow: true)
            }
        }
    }

    /// CSV 的一行对上哪个行页面：标题一样的；Notion 的文件名太长会截短，没有 “# 标题” 的再按开头比；空标题对 “Untitled”
    func matchRow(_ title: String, in nodes: [NoteImportNode]) -> Int? {
        let t = Self.normalizedTitle(title)
        if let i = nodes.firstIndex(where: { Self.normalizedTitle($0.rowTitle) == t }) { return i }
        if t.isEmpty {
            let untitled: Set<String> = ["untitled", Self.normalizedTitle(L("无标题"))]
            return nodes.firstIndex { untitled.contains(Self.normalizedTitle($0.rowTitle)) }
        }
        return nodes.firstIndex { n in
            let short = Self.normalizedTitle(n.rowTitle)
            return n.parsed?.titleFromHeading != true && short.count >= 8 && t.hasPrefix(short)
        }
    }

    func save(_ node: NoteImportNode, title: String, icon: String? = nil, kind: NotePageKind, parent: String?, order: Double,
              blocks: [NoteBlock], props: [String: NoteValue]? = nil, schema: [NoteProperty]? = nil, views: [NoteView]? = nil,
              isRow: Bool = false) throws {
        var meta: NoteMeta
        if let created, created.id == node.id {
            // 最上面那页：store.create 已经建好了，用它的排序和创建时间
            meta = created.meta
            meta.title = title
            meta.icon = icon
            meta.kind = kind
        } else {
            meta = NoteMeta(id: node.id, title: title, icon: icon, parent: parent, kind: kind, created: now, order: order)
        }
        meta.props = (props?.isEmpty ?? true) ? nil : props
        meta.schema = schema
        meta.views = views
        titles[node.id] = title
        try store.save(NotePage(meta: meta, blocks: blocks), touch: false, titles: { self.titles[$0] })
        if kind == .database {
            report.databases += 1
        } else if isRow {
            report.rows += 1
        } else {
            report.pages += 1
        }
    }

    // MARK: 读文件

    func readText(_ file: String) -> String? {
        var st = stat()
        guard lstat(file, &st) == 0, st.st_mode & S_IFMT == S_IFREG else {
            skip(file, L("读不了这个文件"))
            return nil
        }
        guard Int64(st.st_size) <= Int64(importer.maxTextBytes) else {
            skip(file, L("文件太大，没有导入"))
            return nil
        }
        guard let data = FileManager.default.contents(atPath: file), let text = NoteCSV.text(from: data) else {
            skip(file, L("读不了，或者不是文本文件"))
            return nil
        }
        return text
    }

    func readPage(_ file: String, fallbackTitle: String, rowNames: Set<String>?) -> NoteImportPage? {
        readText(file).map { Self.parsePage($0, fallbackTitle: fallbackTitle, rowNames: rowNames) }
    }

    /// 分出页面的标题、图标、正文。标题：元数据里的 title（我们的 JSON、Obsidian 的 YAML），或者第一行的 “# 标题”，都没有用文件名。
    /// rowNames：数据库的行，标题下面紧跟着的 “字段: 值”（字段名在 rowNames 里的）从正文里去掉，另外记下来
    static func parsePage(_ text: String, fallbackTitle: String, rowNames: Set<String>?) -> NoteImportPage {
        var t = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
        let (front, body) = NoteMarkdown.splitFrontMatter(t)
        var title = ""
        var icon: String?
        if let front {
            if let data = front.data(using: .utf8), let meta = try? TaskStore.makeDecoder().decode(NoteMeta.self, from: data) {
                // 只用标题和图标：id、上级这些是原来那个笔记库里的，不能拿来用
                title = meta.title
                icon = meta.icon
            } else if let yaml = NoteMarkdown.yamlTitle(front) {
                title = yaml
            }
        }
        var lines = body.components(separatedBy: "\n")
        var fromHeading = false
        if let i = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let first = lines[i].trimmingCharacters(in: .whitespaces)
            if first.hasPrefix("# ") {
                let heading = NoteInline.plain(String(first.dropFirst(2)).trimmingCharacters(in: .whitespaces))
                if title.isEmpty || heading == title {
                    if title.isEmpty {
                        title = heading
                        fromHeading = true
                    }
                    lines.removeSubrange(0...i)
                }
            }
        }
        var propLines: [(key: String, value: String)] = []
        if let rowNames, !rowNames.isEmpty {
            var start = 0
            while start < lines.count, lines[start].trimmingCharacters(in: .whitespaces).isEmpty { start += 1 }
            var end = start
            while end < lines.count, let p = propertyLine(lines[end]), rowNames.contains(p.key) {
                propLines.append(p)
                end += 1
            }
            if end > start { lines.removeSubrange(start..<end) }
        }
        if title.isEmpty { title = fallbackTitle }
        return NoteImportPage(title: title, titleFromHeading: fromHeading, icon: icon, body: lines.joined(separator: "\n"), propLines: propLines)
    }

    /// “字段: 值”
    static func propertyLine(_ line: String) -> (key: String, value: String)? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard let r = t.range(of: ": ") ?? (t.hasSuffix(":") ? t.range(of: ":", options: .backwards) : nil) else { return nil }
        let key = t[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, key.count <= 100 else { return nil }
        return (key, String(t[r.upperBound...]).trimmingCharacters(in: .whitespaces))
    }

    /// 去掉正文最后的一张 Markdown 表格（我们导出数据库时写的那张行的表）
    static func dropTrailingTable(_ body: String) -> String {
        var lines = body.components(separatedBy: "\n")
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        var start = lines.count
        while start > 0, lines[start - 1].trimmingCharacters(in: .whitespaces).hasPrefix("|") { start -= 1 }
        guard lines.count - start >= 2 else { return body }
        let separator = lines[start + 1].trimmingCharacters(in: .whitespaces)
        guard separator.contains("---"), separator.allSatisfy({ "|-: ".contains($0) }) else { return body }
        lines.removeSubrange(start...)
        return lines.joined(separator: "\n")
    }

    // MARK: 改写正文

    /// 正文改写链接、复制附件以后变成块
    func convertBlocks(_ body: String, file: String, pageID: String, referenced: inout [String]) -> [NoteBlock] {
        NoteMarkdown.blocks(from: rewrite(body, fileDir: Paths.parent(file), pageID: pageID, referenced: &referenced))
    }

    /// 一行一行改写链接（代码块里的不动）。referenced：正文里先后提到的页面（给下级页面排序）
    func rewrite(_ body: String, fileDir: String, pageID: String, referenced: inout [String]) -> String {
        var out: [String] = []
        var fence: String?  // 在代码块里：开头那串 ``` 或 ~~~
        for line in body.components(separatedBy: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            let lead = String(line.prefix { $0 == " " || $0 == "\t" })
            if let f = fence {
                if t.hasPrefix(f), t.allSatisfy({ $0 == f.first }) {
                    fence = nil
                    // ~~~ 的代码块换成 ```（NoteMarkdown 只认反引号的）
                    out.append(f.first == "~" ? lead + String(repeating: "`", count: f.count) : line)
                } else {
                    out.append(line)
                }
                continue
            }
            if t.hasPrefix("```") || t.hasPrefix("~~~"), let mark = t.first {
                let run = String(t.prefix { $0 == mark })
                fence = run
                out.append(mark == "~" ? lead + String(repeating: "`", count: run.count) + t.dropFirst(run.count) : line)
                continue
            }
            out.append(rewriteLine(line, fileDir: fileDir, pageID: pageID, referenced: &referenced))
        }
        return out.joined(separator: "\n")
    }

    func rewriteLine(_ line: String, fileDir: String, pageID: String, referenced: inout [String]) -> String {
        let lead = String(line.prefix { $0 == " " || $0 == "\t" })
        let t = line.dropFirst(lead.count).trimmingCharacters(in: .whitespaces)
        guard t.contains("[") else { return line }
        // 单独一行的：页面链接 → 子页面入口，图片 → 图片块
        if let item = NoteLinkScanner.whole(t) {
            switch item.kind {
            case .link:
                if let id = pageTarget(item.target, from: fileDir) {
                    referenced.append(id)
                    return lead + "[" + Self.label(item.label, or: titles[id] ?? "") + "](" + id + ".md)"
                }
                // 指向别的文件的（Notion 的附件、文件块）：复制进来，变成附件块
                if let rel = Self.localPath(item.target), !Self.isNoteFile(rel),
                   let copiedPath = asset(item.target, from: fileDir, for: pageID) {
                    return lead + Self.fileBlock(copiedPath, label: item.label)
                }
            case .image:
                guard let copiedPath = asset(item.target, from: fileDir, for: pageID) else { return line }
                return lead + "![" + Self.alt(item.label, target: item.target) + "](" + NoteMarkdown.encodeLinkTarget(copiedPath) + ")"
            case .embed:
                // ![[图片]] 是图片块，![[别的文件]] 是附件块（嵌入的笔记在后面变成提到页面）
                if wikiTarget(item.target, from: fileDir) == nil, let copiedPath = embeddedFile(item.target, from: fileDir, for: pageID) {
                    if Self.isImage(copiedPath) { return lead + "![](" + NoteMarkdown.encodeLinkTarget(copiedPath) + ")" }
                    if !Self.isNoteFile(copiedPath) { return lead + Self.fileBlock(copiedPath, label: "") }
                }
            case .wiki:
                break
            }
        }
        var out = NoteLinkScanner.rewrite(t) { inline($0, fileDir: fileDir, pageID: pageID, referenced: &referenced) }
        // 没对上的、长得像子页面入口（[字](abc.md)）的行前面加反斜杠：不然读出来是一个指向不存在页面的入口
        if Self.looksLikePageLink(out) { out = "\\" + out }
        return lead + out
    }

    /// 句子里的链接：页面 → notes://<id>，附件 → assets/…；对不上的返回 nil（原样留着）
    func inline(_ item: NoteLinkScanner.Item, fileDir: String, pageID: String, referenced: inout [String]) -> String? {
        switch item.kind {
        case .link:
            if let id = pageTarget(item.target, from: fileDir) {
                referenced.append(id)
                return "[" + Self.label(item.label, or: titles[id] ?? "") + "](notes://" + id + ")"
            }
            // 指向别的文件的（附件）复制进来；没导入的 .md / .csv 不当附件
            guard let rel = Self.localPath(item.target), !Self.isNoteFile(rel),
                  let copiedPath = asset(item.target, from: fileDir, for: pageID) else { return nil }
            return "[" + Self.label(item.label, or: Paths.name(copiedPath)) + "](" + NoteMarkdown.encodeLinkTarget(copiedPath) + ")"
        case .image:
            // 句子中间的图片：块里放不下，变成指向附件的链接
            guard let copiedPath = asset(item.target, from: fileDir, for: pageID) else { return nil }
            return "[" + Self.label(item.label, or: Paths.name(copiedPath)) + "](" + NoteMarkdown.encodeLinkTarget(copiedPath) + ")"
        case .wiki, .embed:
            if let id = wikiTarget(item.target, from: fileDir) {
                referenced.append(id)
                let text = item.kind == .wiki && !item.label.isEmpty ? item.label : item.target
                return "[" + Self.label(text, or: titles[id] ?? "") + "](notes://" + id + ")"
            }
            guard item.kind == .embed, let copiedPath = embeddedFile(item.target, from: fileDir, for: pageID) else { return nil }
            return "[" + Self.label(Paths.name(copiedPath), or: "") + "](" + NoteMarkdown.encodeLinkTarget(copiedPath) + ")"
        }
    }

    // MARK: 链接指向哪儿

    /// 链接指向这次导入的哪个页面 / 数据库（只查这次导入的文件，不碰磁盘）
    func pageTarget(_ raw: String, from fileDir: String) -> String? {
        if let hex = Self.notionHexInURL(raw) { return hexIndex[hex] }
        guard let rel = Self.localPath(raw) else { return nil }
        var candidates = [Self.normalize(Paths.join(fileDir, rel)), Self.normalize(Paths.join(root, rel))]
        if Self.fileExtension(rel).isEmpty { candidates += candidates.map { $0 + ".md" } }
        for c in candidates {
            if let id = pathIndex[Self.key(c)] { return id }
        }
        // 路径对不上的（文件夹换了名字之类）：按文件名里 Notion 的 32 位 id 找
        var base = (Paths.name(rel) as NSString).deletingPathExtension
        if base.hasSuffix("_all") { base = String(base.dropLast(4)) }
        if let hex = Self.splitNotionName(base).hex { return hexIndex[hex] }
        return nil
    }

    /// [[笔记]]、[[文件夹/笔记]]、[[笔记#小标题]] 指向这次导入的哪个页面
    func wikiTarget(_ target: String, from fileDir: String) -> String? {
        var t = target
        if let h = t.firstIndex(of: "#") { t = String(t[..<h]) }
        t = t.trimmingCharacters(in: .whitespaces)
        let ext = Self.fileExtension(t)
        guard !t.isEmpty, ext.isEmpty || ext == "md" || ext == "markdown" else { return nil }
        if !ext.isEmpty { t = (t as NSString).deletingPathExtension }
        if t.contains("/") {
            for base in [root, fileDir] {
                let p = Self.normalize(Paths.join(base, t))
                if let id = pathIndex[Self.key(p + ".md")] ?? pathIndex[Self.key(p)] { return id }
            }
        }
        guard let list = nameIndex[Self.key(Paths.name(t))], let first = list.first else { return nil }
        return (list.first { $0.dir == fileDir } ?? first).id
    }

    /// 图片、附件：复制进这个页面的附件，返回 assets/… 的路径。绝对路径、路径里有 ..、找不到的不要
    func asset(_ raw: String, from fileDir: String, for pageID: String) -> String? {
        guard let rel = Self.localPath(raw) else { return nil }
        if rel.hasPrefix("/") || rel.hasPrefix("~") || rel.split(separator: "/").contains("..") {
            skip(rel, L("路径不在导入的文件夹里，没有导入"))
            return nil
        }
        for base in [fileDir, root] {
            let p = Self.normalize(Paths.join(base, rel))
            if Paths.exists(p) { return copyAsset(p, for: pageID) }
        }
        skip(rel, L("找不到引用的文件"))
        return nil
    }

    /// ![[文件]]：先按路径找，再按文件名在导入的文件里找
    func embeddedFile(_ target: String, from fileDir: String, for pageID: String) -> String? {
        var name = target
        if let h = name.firstIndex(of: "#") { name = String(name[..<h]) }
        name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("/"), !name.hasPrefix("~"), !name.split(separator: "/").contains("..") else { return nil }
        for base in [fileDir, root] {
            let p = Self.normalize(Paths.join(base, name))
            if Self.isRegularFile(p) || Paths.isSymlink(p) { return copyAsset(p, for: pageID) }
        }
        guard let list = fileIndex[Self.key(Paths.name(name))], let first = list.first else { return nil }
        return copyAsset(list.first { Paths.parent($0) == fileDir } ?? first, for: pageID)
    }

    /// 复制进页面的附件（同一页里同一个文件只复制一次）
    func copyAsset(_ path: String, for pageID: String) -> String? {
        // 不跟着符号链接走（路上经过的文件夹是链接也不行）：真实路径得还在导入的文件夹里面
        guard !Paths.isSymlink(path), let real = Paths.realpath(path), Paths.isDescendant(real, of: root) else {
            skip(path, L("是符号链接，没有跟过去"))
            return nil
        }
        var st = stat()
        guard lstat(real, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
        guard Int64(st.st_size) <= Int64(importer.maxAssetBytes) else {
            skip(path, L("附件太大，没有导入"))
            return nil
        }
        let cacheKey = pageID + "\n" + real
        if let done = copied[cacheKey] { return done }
        do {
            let name = Paths.name(real)
            let result: String
            if Self.isSafeAssetName(name) {
                result = try store.importAsset(from: real, for: pageID)
            } else {
                // 文件名里有 Markdown 链接里写不好的字符（% [ ] 换行……）：换个名字存
                guard let data = FileManager.default.contents(atPath: real) else { return nil }
                result = try store.importAsset(data: data, name: Self.safeAssetName(name), for: pageID)
            }
            copied[cacheKey] = result
            report.attachments += 1
            return result
        } catch {
            skip(path, L("复制附件失败：\(error.localizedDescription)"))
            return nil
        }
    }

    // MARK: 记下跳过的

    func skip(_ path: String, _ reason: String) {
        let shown = relative(path)
        guard skippedKeys.insert(shown + "\n" + reason).inserted else { return }
        report.skipped.append(.init(path: shown, reason: reason))
    }

    /// 报告里写相对于导入文件夹的路径（不写本机的完整路径）
    func relative(_ path: String) -> String {
        if path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        if path.hasPrefix("/") { return Paths.name(path) }
        return path
    }

    // MARK: 小工具

    private static let notionNameRE = try! NSRegularExpression(pattern: #"^(?:(.*?)\s+)?([0-9a-fA-F]{32})$"#)
    private static let notionExportRE = try! NSRegularExpression(
        pattern: #"(?i)(?:^|_)Export-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}(?:-Part-[0-9]+)?$"#)
    private static let pageLinkRE = try! NSRegularExpression(pattern: #"^\[[^\]]*\]\([A-Za-z0-9_-]{1,64}\.md\)$"#)
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff", "heic", "heif", "avif", "ico"]

    /// “标题 0123…cdef” → 标题和 Notion 的 id；没有 id 的原样返回
    static func splitNotionName(_ base: String) -> (title: String, hex: String?) {
        guard let g = NoteCSV.captures(notionNameRE, base) else { return (base.trimmingCharacters(in: .whitespaces), nil) }
        return ((g[1] ?? "").trimmingCharacters(in: .whitespaces), g[2]?.lowercased())
    }

    /// 外面包的那一页的名字：导出的文件夹 / zip 的名字；Notion 默认的 “Export-<uuid>” 换成 “从 Notion 导入”
    static func wrapperTitle(_ name: String) -> String {
        if NoteCSV.captures(notionExportRE, name) != nil { return L("从 Notion 导入") }
        let title = splitNotionName(name).title
        return title.isEmpty ? L("导入的笔记") : title
    }

    /// Notion 的网址（https://www.notion.so/标题-<32 位 id>）里的页面 id
    static func notionHexInURL(_ raw: String) -> String? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespaces)), let host = url.host?.lowercased(),
              host == "notion.so" || host.hasSuffix(".notion.so") || host.hasSuffix(".notion.site") else { return nil }
        let compact = String(url.lastPathComponent.replacingOccurrences(of: "-", with: "").suffix(32))
        return compact.count == 32 && compact.allSatisfy(\.isHexDigit) ? compact.lowercased() : nil
    }

    /// 链接目标 → 解码后的本地路径；网址、mailto:、#锚点 这些返回 nil
    static func localPath(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, !s.hasPrefix("#") else { return nil }
        if let colon = s.firstIndex(of: ":") {
            let scheme = s[..<colon]
            if scheme.count > 1, scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) { return nil }
        }
        if let i = s.firstIndex(where: { $0 == "#" || $0 == "?" }) { s = String(s[..<i]) }
        s = s.removingPercentEncoding ?? s
        return s.isEmpty ? nil : s
    }

    /// 像样的扩展名（不超过 5 个字母、数字）；“v1.2 笔记” 这种点后面的不算
    static func fileExtension(_ name: String) -> String {
        let ext = (Paths.name(name) as NSString).pathExtension
        guard !ext.isEmpty, ext.count <= 5, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return "" }
        return ext.lowercased()
    }

    static func isNoteFile(_ path: String) -> Bool { ["md", "markdown", "csv"].contains(fileExtension(path)) }
    static func isImage(_ path: String) -> Bool { imageExtensions.contains(fileExtension(path)) }

    static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG
    }

    /// 去掉路径里的 . 和 ..（只按字面算，不碰磁盘）
    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for comp in path.split(separator: "/") {
            if comp == "." { continue }
            if comp == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(comp)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// 比较路径、文件名用：Unicode 规范化 + 小写（macOS 的文件名不分大小写，NFC / NFD 也当成一样）
    static func key(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }

    static func normalizedTitle(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    static func looksLikePageLink(_ s: String) -> Bool { NoteCSV.captures(pageLinkRE, s) != nil }

    /// 链接里的字：去掉方括号和换行，空的用 fallback
    static func label(_ text: String, or fallback: String) -> String {
        func clean(_ s: String) -> String {
            s.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
                .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        }
        let t = clean(text)
        if !t.isEmpty { return t }
        let f = clean(fallback)
        return f.isEmpty ? L("链接") : f
    }

    /// 附件块的写法：[📎 名字](assets/…)（名字和文件名一样的，NoteMarkdown 读回来时 extra 空着）
    static func fileBlock(_ copiedPath: String, label text: String) -> String {
        var name = label(text, or: Paths.name(copiedPath))
        if name.hasPrefix("📎") { name = String(name.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if name.isEmpty { name = label(Paths.name(copiedPath), or: "") }
        return "[" + NoteMarkdown.fileLabelPrefix + name + "](" + NoteMarkdown.encodeLinkTarget(copiedPath) + ")"
    }

    /// 图片的说明：Notion 没写说明时用文件名当说明，那种不要
    static func alt(_ label: String, target: String) -> String {
        let name = Paths.name(localPath(target) ?? target)
        let t = label.replacingOccurrences(of: "]", with: "").trimmingCharacters(in: .whitespaces)
        return t == name ? "" : t
    }

    static let unsafeNameCharacters = Set("%[]<>\\".unicodeScalars)

    /// 附件的文件名放进 Markdown 链接里不会出问题
    static func isSafeAssetName(_ name: String) -> Bool {
        !name.hasPrefix(".") && !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || unsafeNameCharacters.contains($0) }
    }

    static func safeAssetName(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in name.unicodeScalars {
            scalars.append(s.value < 0x20 || s.value == 0x7F || unsafeNameCharacters.contains(s) ? "_" : s)
        }
        var out = String(scalars)
        while out.hasPrefix(".") { out.removeFirst() }
        return out.isEmpty ? "file" : out
    }
}

// MARK: - 找链接

/// 一行里的 Markdown 链接：[字](目标)、![说明](目标)、[[双链]]、![[嵌入]]。`代码` 里的、反斜杠转义的不算
enum NoteLinkScanner {
    struct Item: Equatable {
        enum Kind: Equatable { case link, image, wiki, embed }

        var kind: Kind
        /// 链接的字、图片的说明；双链是 | 后面的别名
        var label: String
        /// 链接的目标（去掉了 <> 和后面的 "标题"）；双链是 [[ ]] 里 | 前面的
        var target: String
    }

    /// 整行就是一个链接 / 图片 / 双链
    static func whole(_ line: String) -> Item? {
        let c = Array(line)
        guard !c.isEmpty, let (item, end) = parse(c, at: 0), end == c.count else { return nil }
        return item
    }

    /// 把行里的每个链接换掉（transform 返回 nil 的原样留着）
    static func rewrite(_ line: String, _ transform: (Item) -> String?) -> String {
        let c = Array(line)
        var out = ""
        var i = 0
        while i < c.count {
            let ch = c[i]
            if ch == "\\", i + 1 < c.count {
                out.append(ch)
                out.append(c[i + 1])
                i += 2
                continue
            }
            if ch == "`" {
                var n = 0
                while i + n < c.count, c[i + n] == "`" { n += 1 }
                let end = closingTicks(c, from: i + n, count: n).map { $0 + n } ?? i + n
                out += String(c[i..<end])
                i = end
                continue
            }
            if ch == "[" || (ch == "!" && i + 1 < c.count && c[i + 1] == "["), let (item, end) = parse(c, at: i) {
                out += transform(item) ?? String(c[i..<end])
                i = end
                continue
            }
            out.append(ch)
            i += 1
        }
        return out
    }

    /// 同样长的一串反引号在哪儿（代码结束的地方）
    static func closingTicks(_ c: [Character], from start: Int, count n: Int) -> Int? {
        var j = start
        while j < c.count {
            guard c[j] == "`" else {
                j += 1
                continue
            }
            var m = 0
            while j + m < c.count, c[j + m] == "`" { m += 1 }
            if m == n { return j }
            j += m
        }
        return nil
    }

    /// 从 i 开始认一个链接，返回它和结束的位置
    static func parse(_ c: [Character], at i: Int) -> (Item, Int)? {
        var j = i
        let bang = c[j] == "!"
        if bang { j += 1 }
        guard j < c.count, c[j] == "[" else { return nil }
        // [[双链]]、![[嵌入]]
        if j + 1 < c.count, c[j + 1] == "[" {
            var k = j + 2
            while k + 1 < c.count, !(c[k] == "]" && c[k + 1] == "]") {
                if c[k] == "[" { return nil }
                k += 1
            }
            guard k + 1 < c.count else { return nil }
            let inner = String(c[(j + 2)..<k])
            let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            let target = String(parts[0]).trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty else { return nil }
            let alias = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
            return (Item(kind: bang ? .embed : .wiki, label: alias, target: target), k + 2)
        }
        // [字]：里面可以套着 [ ]
        var k = j + 1
        var depth = 1
        while k < c.count {
            if c[k] == "\\" {
                k += 2
                continue
            }
            if c[k] == "[" { depth += 1 }
            if c[k] == "]" {
                depth -= 1
                if depth == 0 { break }
            }
            k += 1
        }
        guard k + 1 < c.count, c[k] == "]", c[k + 1] == "(" else { return nil }
        let label = String(c[(j + 1)..<k])
        // (目标 "标题")：目标可以用 <> 括起来；不用的话里面的括号要配对
        var p = k + 2
        while p < c.count, c[p] == " " { p += 1 }
        var target = ""
        if p < c.count, c[p] == "<" {
            guard let gt = c[(p + 1)...].firstIndex(of: ">") else { return nil }
            target = String(c[(p + 1)..<gt])
            p = gt + 1
        } else {
            let start = p
            var parens = 0
            while p < c.count {
                let x = c[p]
                if x == "\\" {
                    p += 2
                    continue
                }
                if x == "(" {
                    parens += 1
                } else if x == ")" {
                    if parens == 0 { break }
                    parens -= 1
                } else if x == " " || x == "\t" {
                    break
                }
                p += 1
            }
            p = min(p, c.count)
            target = String(c[start..<p])
        }
        while p < c.count, c[p] == " " { p += 1 }
        if p < c.count, c[p] == "\"" || c[p] == "'" {
            let quote = c[p]
            guard let close = c[(p + 1)...].firstIndex(of: quote) else { return nil }
            p = close + 1
            while p < c.count, c[p] == " " { p += 1 }
        }
        guard p < c.count, c[p] == ")" else { return nil }
        return (Item(kind: bang ? .image : .link, label: label, target: target), p + 1)
    }
}
