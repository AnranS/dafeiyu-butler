import Darwin
import Foundation

/// 空间透镜中的一个节点。目录的 children 按大小降序排列。
///
/// 主目录里有两百多万个文件。以前几乎每个文件都建一个节点，分析完占三百多 MB，而且一直占到退出。
/// 现在扫描时只给目录和大文件建节点（见 `TreeScanner.Options.fileNodeMinimumSize`），小文件只计入所在目录的
/// 大小和文件数；真要看某个目录时再现读那一个目录，把里面的文件列出来（`unfold`）。
/// 节点本身也瘦了（96 → 64 字节）：去掉了只有命令行用得上的修改时间，文件数用 32 位存。
public final class FSNode: Identifiable, @unchecked Sendable {
    public enum Kind: UInt8, Sendable {
        case directory, package, file
        /// “其余 N 个较小的文件”的汇总节点
        case aggregate
    }

    /// 目录里较小的文件现列出来到什么程度了
    public enum Listing: UInt8, Sendable, Comparable {
        /// 只有扫描时建的节点（子目录和大文件）
        case none
        /// 列过最大的几个（方块图第二层用）
        case brief
        /// 按“当前目录”的规格列过（列表里看到的）
        case full

        public static func < (a: Listing, b: Listing) -> Bool { a.rawValue < b.rawValue }
    }

    public let name: String
    // 上级用弱引用：页面上的方块、列表行、还没点确认的“删除”都可能拿着节点，树被释放（重新扫描、收起主窗口）之后
    // 它们读到的是 nil，而不是一块已经还回去的内存
    public private(set) weak var parent: FSNode?
    public var size: Int64
    public var children: [FSNode] = []
    private var storedFileCount: UInt32
    public let kind: Kind
    public var isUnreadable = false
    public var listing: Listing = .none

    /// 里面的文件数（含各级子目录）。存成 32 位：四十多亿个文件够用了，每个节点省 8 字节
    public var fileCount: Int64 {
        get { Int64(storedFileCount) }
        set { storedFileCount = UInt32(clamping: newValue) }
    }

    /// 汇总节点包含的文件数
    public var aggregatedCount: Int { kind == .aggregate ? Int(storedFileCount) : 0 }

    public var id: ObjectIdentifier { ObjectIdentifier(self) }

    init(name: String, parent: FSNode?, kind: Kind, size: Int64 = 0, fileCount: Int64 = 0) {
        self.name = name
        self.parent = parent
        self.kind = kind
        self.size = size
        self.storedFileCount = UInt32(clamping: fileCount)
    }

    public var isContainer: Bool { kind == .directory || kind == .package }

    public var path: String {
        var parts: [String] = []
        var n: FSNode? = self
        while let cur = n {
            parts.append(cur.name)
            n = cur.parent
        }
        // 根节点的 name 是完整路径
        return parts.reversed().joined(separator: "/").replacingOccurrences(of: "//", with: "/")
    }

    public var displayName: String {
        kind == .aggregate ? L("其余 \(aggregatedCount) 个较小的文件") : name
    }

    /// 从树中移除（删除文件后调用），并更新祖先的大小。
    public func detach() {
        guard let p = parent else { return }
        p.children.removeAll { $0 === self }
        var a: FSNode? = p
        while let cur = a {
            cur.size -= size
            cur.fileCount -= fileCount
            a = cur.parent
        }
        parent = nil
    }

    /// 路径链（从根到自己）
    public var lineage: [FSNode] {
        var out: [FSNode] = []
        var n: FSNode? = self
        while let cur = n { out.append(cur); n = cur.parent }
        return out.reversed()
    }

    // MARK: 没有单独建节点的文件

    /// 目录里没有单独建节点的文件有几个（扫描时只计了数和大小）
    public var unlistedFileCount: Int64 {
        guard isContainer else { return 0 }
        var n = fileCount
        for c in children { n -= c.fileCount }
        return max(0, n)
    }

    /// 那些文件一共多大
    public var unlistedSize: Int64 {
        guard isContainer else { return 0 }
        var n = size
        for c in children { n -= c.size }
        return max(0, n)
    }

    /// 把没单独建节点的文件显示成一个汇总节点（“其余 N 个较小的文件”）。不读磁盘。
    /// 已经有汇总节点时返回它；没有这样的文件时返回 nil
    @discardableResult
    public func materializeAggregate() -> FSNode? {
        guard isContainer else { return nil }
        if let existing = children.first(where: { $0.kind == .aggregate }) { return existing }
        let count = unlistedFileCount
        guard count > 0 else { return nil }
        let agg = FSNode(name: "…", parent: self, kind: .aggregate, size: unlistedSize, fileCount: count)
        // children 一直按大小降序：插到该在的位置
        let at = children.firstIndex { $0.size < agg.size } ?? children.count
        children.insert(agg, at: at)
        return agg
    }

    /// 把汇总节点里最大的几个文件拆出来，单独成为节点。
    /// - Parameters:
    ///   - files: 现读这个目录得到的文件（`TreeScanner.listFiles`，按大小降序）
    ///   - limit: 拆完之后这个目录最多有几个文件节点
    /// - Returns: 有没有拆出新的节点
    ///
    /// 这个目录和各级上级的大小、文件数都不变：只是把“其余 N 个”拆细，拆出去多少，汇总节点就减多少。
    /// 扫描之后磁盘上可能已经变了，所以比汇总节点剩下的还大的文件不认（是后来新增或变大的），
    /// 目录读出来的文件不够数时，剩下的仍然留在汇总节点里
    @discardableResult
    public func unfold(_ files: [TreeScanner.ListedFile], limit: Int) -> Bool {
        guard isContainer, let agg = materializeAggregate() else { return false }
        var have = Set<String>()
        var fileNodes = 0
        for c in children where c.kind == .file {
            have.insert(c.name)
            fileNodes += 1
        }
        var room = limit - fileNodes
        var remainingCount = agg.fileCount
        var remainingSize = agg.size
        var added: [FSNode] = []
        // 先认只有一个硬链接的文件：它们一定算在这个目录里。有多个硬链接的文件，扫描时只在最先遇到的那个位置算一次，
        // 不一定算在这里，所以排在后面
        for wantMultiLink in [false, true] {
            for f in files where f.multiLink == wantMultiLink {
                if room <= 0 || remainingCount <= 0 { break }
                if f.size > remainingSize || have.contains(f.name) { continue }
                added.append(FSNode(name: f.name, parent: self, kind: .file, size: f.size, fileCount: 1))
                have.insert(f.name)
                remainingSize -= f.size
                remainingCount -= 1
                room -= 1
            }
        }
        guard !added.isEmpty else { return false }
        if remainingCount <= 0 {
            children.removeAll { $0 === agg }
            agg.parent = nil
        } else {
            agg.size = remainingSize
            agg.fileCount = remainingCount
        }
        children.append(contentsOf: added)
        children.sort { $0.size > $1.size }
        return true
    }
}

public enum PackageTypes {
    /// 视为“一个文件”的包（在列表中显示为一个整体，但空间透镜中仍可进入查看）
    public static let extensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "kext", "photoslibrary", "musiclibrary", "tvlibrary",
        "imovielibrary", "fcpbundle", "logicx", "band", "xcarchive", "sparsebundle", "pvm", "utm",
        "vmwarevm", "xcodeproj", "xcworkspace", "playground", "rtfd", "pages", "numbers", "key",
        "aplibrary", "migratedphotolibrary", "photolibrary", "lrlibrary", "lrdata", "simruntime", "appex",
        "xpc", "qlgenerator", "mdimporter", "prefpane", "saver", "docarchive", "scptd",
    ]

    public static func isPackage(name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return !ext.isEmpty && extensions.contains(ext)
    }
}

/// 并行遍历整个目录树。
public enum TreeScanner {
    public struct Progress: Sendable {
        public var files: Int64
        public var directories: Int64
        public var bytes: Int64
        public var currentPath: String
    }

    public struct Options: Sendable {
        /// 一个目录最多建多少个文件节点，其余汇总为一个节点（控制内存）
        public var filesPerDirectory = 60
        /// 根目录以下，只给不小于这个大小的文件建节点；更小的只计入所在目录的大小和文件数，
        /// 要看的时候再现读那一个目录（`FSNode.unfold`）。根目录自己的文件照旧都列出来。
        /// 0 = 每个目录都按 filesPerDirectory 建文件节点（以前的做法，两百万个文件要三百多 MB）
        public var fileNodeMinimumSize: Int64 = 1 << 20
        public var workers = WalkTuning.workers
        public init() {}
    }

    /// 现读目录得到的一个文件
    public struct ListedFile: Sendable, Equatable {
        public let name: String
        /// 占用的磁盘空间
        public let size: Int64
        /// 有不止一个硬链接
        public let multiLink: Bool

        public init(name: String, size: Int64, multiLink: Bool = false) {
            self.name = name
            self.size = size
            self.multiLink = multiLink
        }
    }

    public static func scan(root: String, options: Options = Options(), cancel: CancelToken,
                            progress: @escaping @Sendable (Progress) -> Void) -> FSNode {
        let rootNode = FSNode(name: root, parent: nil, kind: .directory)
        let queue = WorkQueue<(FSNode, String)>()
        queue.push((rootNode, root))
        let files = Counter(), dirs = Counter(), bytes = Counter()
        let seenInodes = Locked(Set<UInt64>())
        let throttle = Throttle(interval: 0.1)
        let keep = max(0, options.filesPerDirectory)
        let floor = max(0, options.fileNodeMinimumSize)

        runWorkers(count: options.workers, name: "tree") { _ in
            let reader = BulkDirectoryReader()
            var fileBuf: [(String, Int64)] = []
            var kids: [FSNode] = []
            while let (node, path) = queue.pop() {
                if cancel.isCancelled { queue.stop(); break }
                fileBuf.removeAll(keepingCapacity: true)
                kids.removeAll(keepingCapacity: true)
                var subdirs: [(FSNode, String)] = []
                var localBytes: Int64 = 0
                var localFiles: Int64 = 0
                // 没有单独建节点的文件：只记个数和大小
                var foldedBytes: Int64 = 0
                var foldedFiles: Int64 = 0
                // 根目录、或者没设大小门槛时：文件都先留着，下面按 keep 取最大的
                let listAll = node === rootNode || floor == 0
                let err = reader.forEach(path) { e in
                    switch e.kind {
                    case .directory:
                        if e.isMountPoint { return }
                        let kind: FSNode.Kind = PackageTypes.isPackage(name: e.name) ? .package : .directory
                        let child = FSNode(name: e.name, parent: node, kind: kind)
                        kids.append(child)
                        subdirs.append((child, Paths.join(path, e.name)))
                    case .file:
                        if e.linkCount > 1 {
                            let inserted = seenInodes.withLock { $0.insert(e.fileID).inserted }
                            if !inserted { return }
                        }
                        localBytes += e.allocatedSize
                        localFiles += 1
                        if listAll || e.allocatedSize >= floor {
                            fileBuf.append((e.name, e.allocatedSize))
                        } else {
                            foldedBytes += e.allocatedSize
                            foldedFiles += 1
                        }
                    default:
                        break
                    }
                }
                if err != 0 { node.isUnreadable = true }
                if fileBuf.count > keep {
                    fileBuf.sort { $0.1 > $1.1 }
                    for f in fileBuf[keep...] {
                        foldedBytes += f.1
                        foldedFiles += 1
                    }
                    fileBuf.removeSubrange(keep...)
                }
                for f in fileBuf {
                    kids.append(FSNode(name: f.0, parent: node, kind: .file, size: f.1, fileCount: 1))
                }
                if listAll {
                    // 这一层的文件都过了一遍：剩下的直接建成汇总节点，以后不用再读目录
                    if foldedFiles > 0 {
                        kids.append(FSNode(name: "…", parent: node, kind: .aggregate, size: foldedBytes, fileCount: foldedFiles))
                        foldedBytes = 0
                        foldedFiles = 0
                    }
                    node.listing = .full
                }
                if !kids.isEmpty {
                    // 正好够大的数组（kids 是反复用的缓冲区，容量往往大得多）
                    var exact: [FSNode] = []
                    exact.reserveCapacity(kids.count)
                    exact.append(contentsOf: kids)
                    node.children = exact
                }
                // 先记下没建节点的那部分，finalize 再加上各个子节点
                node.size = foldedBytes
                node.fileCount = foldedFiles
                queue.push(contentsOf: subdirs)
                queue.done()
                files.add(localFiles)
                dirs.add(1)
                bytes.add(localBytes)
                if throttle.shouldFire() {
                    progress(Progress(files: files.value, directories: dirs.value, bytes: bytes.value, currentPath: path))
                }
            }
        }
        finalize(rootNode)
        progress(Progress(files: files.value, directories: dirs.value, bytes: rootNode.size, currentPath: root))
        return rootNode
    }

    /// 后序遍历：汇总大小、按大小排序。
    /// 进来时目录节点的 size / fileCount 是它里面没单独建节点的文件（没有就是 0），这里再加上各个子节点
    static func finalize(_ root: FSNode) {
        var stack: [(FSNode, Bool)] = [(root, false)]
        while let (node, visited) = stack.popLast() {
            if !node.isContainer { continue }
            if visited {
                var size = node.size, count = node.fileCount
                for c in node.children { size += c.size; count += c.fileCount }
                node.size = size
                node.fileCount = count
                if node.children.count > 1 { node.children.sort { $0.size > $1.size } }
            } else {
                stack.append((node, true))
                for c in node.children where c.isContainer { stack.append((c, false)) }
            }
        }
    }

    // MARK: 现读一个目录

    /// 现读一个目录，返回里面的普通文件，按占用空间从大到小。在后台线程上调。
    /// 读不了（没权限、已经不在了）返回 nil。
    /// - Parameter keep: 最多留几个（单个硬链接的和多个硬链接的各留这么多）。几十万个文件的目录不必把名字都留在内存里
    public static func listFiles(in path: String, keep: Int = 1000, reader: BulkDirectoryReader = BulkDirectoryReader()) -> [ListedFile]? {
        let cap = max(1, keep)
        var single: [ListedFile] = []
        var multi: [ListedFile] = []
        func trim(_ list: inout [ListedFile]) {
            list.sort { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
            if list.count > cap { list.removeSubrange(cap...) }
        }
        let err = reader.forEach(path) { e in
            guard e.kind == .file else { return }
            if e.linkCount > 1 {
                multi.append(ListedFile(name: e.name, size: e.allocatedSize, multiLink: true))
                if multi.count >= cap * 4 { trim(&multi) }
            } else {
                single.append(ListedFile(name: e.name, size: e.allocatedSize, multiLink: false))
                if single.count >= cap * 4 { trim(&single) }
            }
        }
        guard err == 0 else { return nil }
        trim(&single)
        trim(&multi)
        var all = single + multi
        all.sort { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
        return all
    }

    /// 一次读好几个目录（共用一个读目录的缓冲区）
    public static func listFiles(in paths: [String], keep: Int = 1000) -> [[ListedFile]?] {
        let reader = BulkDirectoryReader()
        return paths.map { listFiles(in: $0, keep: keep, reader: reader) }
    }
}
