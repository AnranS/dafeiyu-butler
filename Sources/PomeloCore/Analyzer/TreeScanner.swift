import Darwin
import Foundation

/// 空间透镜中的一个节点。目录的 children 按大小降序排列。
public final class FSNode: Identifiable, @unchecked Sendable {
    public enum Kind: UInt8, Sendable {
        case directory, package, file
        /// “其余 N 个较小的文件”的汇总节点
        case aggregate
    }

    public let name: String
    public private(set) weak var parent: FSNode?
    public let kind: Kind
    public var size: Int64
    public var fileCount: Int64
    public var children: [FSNode] = []
    public var modificationTime: Double
    public var isUnreadable = false
    /// 汇总节点包含的文件数
    public var aggregatedCount: Int = 0

    public var id: ObjectIdentifier { ObjectIdentifier(self) }

    init(name: String, parent: FSNode?, kind: Kind, size: Int64 = 0, fileCount: Int64 = 0, modificationTime: Double = 0) {
        self.name = name
        self.parent = parent
        self.kind = kind
        self.size = size
        self.fileCount = fileCount
        self.modificationTime = modificationTime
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
        /// 每个目录保留的最大文件节点数，其余汇总为一个节点（控制内存）
        public var filesPerDirectory = 60
        public var workers = max(4, ProcessInfo.processInfo.activeProcessorCount)
        public init() {}
    }

    public static func scan(root: String, options: Options = Options(), cancel: CancelToken,
                            progress: @escaping @Sendable (Progress) -> Void) -> FSNode {
        let rootNode = FSNode(name: root, parent: nil, kind: .directory)
        let queue = WorkQueue<(FSNode, String)>()
        queue.push((rootNode, root))
        let files = Counter(), dirs = Counter(), bytes = Counter()
        let seenInodes = Locked(Set<UInt64>())
        let throttle = Throttle(interval: 0.1)
        let keep = options.filesPerDirectory

        runWorkers(count: options.workers, name: "tree") { _ in
            let reader = BulkDirectoryReader()
            var fileBuf: [(String, Int64, Double)] = []
            while let (node, path) = queue.pop() {
                if cancel.isCancelled { queue.stop(); break }
                fileBuf.removeAll(keepingCapacity: true)
                var subdirs: [(FSNode, String)] = []
                var localBytes: Int64 = 0
                let err = reader.forEach(path) { e in
                    switch e.kind {
                    case .directory:
                        if e.isMountPoint { return }
                        let kind: FSNode.Kind = PackageTypes.isPackage(name: e.name) ? .package : .directory
                        let child = FSNode(name: e.name, parent: node, kind: kind, modificationTime: e.modificationTime)
                        node.children.append(child)
                        subdirs.append((child, Paths.join(path, e.name)))
                    case .file:
                        if e.linkCount > 1 {
                            let inserted = seenInodes.withLock { $0.insert(e.fileID).inserted }
                            if !inserted { return }
                        }
                        fileBuf.append((e.name, e.allocatedSize, e.modificationTime))
                        localBytes += e.allocatedSize
                    default:
                        break
                    }
                }
                if err != 0 { node.isUnreadable = true }
                if !fileBuf.isEmpty {
                    if fileBuf.count > keep {
                        fileBuf.sort { $0.1 > $1.1 }
                    }
                    for f in fileBuf.prefix(keep) {
                        node.children.append(FSNode(name: f.0, parent: node, kind: .file, size: f.1, fileCount: 1, modificationTime: f.2))
                    }
                    if fileBuf.count > keep {
                        let rest = fileBuf[keep...]
                        let agg = FSNode(name: "…", parent: node, kind: .aggregate,
                                         size: rest.reduce(0) { $0 + $1.1 }, fileCount: Int64(rest.count))
                        agg.aggregatedCount = rest.count
                        node.children.append(agg)
                    }
                }
                queue.push(contentsOf: subdirs)
                queue.done()
                files.add(Int64(fileBuf.count))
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
    static func finalize(_ root: FSNode) {
        var stack: [(FSNode, Bool)] = [(root, false)]
        while let (node, visited) = stack.popLast() {
            if !node.isContainer { continue }
            if visited {
                var size: Int64 = 0, count: Int64 = 0
                for c in node.children { size += c.size; count += c.fileCount }
                node.size = size
                node.fileCount = count
                node.children.sort { $0.size > $1.size }
            } else {
                stack.append((node, true))
                for c in node.children where c.isContainer { stack.append((c, false)) }
            }
        }
    }
}
