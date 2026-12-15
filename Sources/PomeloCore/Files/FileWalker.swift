import Foundation

public struct WalkOptions: Sendable {
    /// 跳过以 . 开头的文件和目录
    public var skipHidden = false
    /// 不进入包（.app、.photoslibrary 等），改为通过 onPackage 回调整体上报
    public var treatPackagesAsFiles = true
    /// 不进入的绝对路径
    public var excludedPaths: Set<String> = []
    /// 不进入的目录名
    public var excludedNames: Set<String> = []
    public var workers = WalkTuning.workers
    /// 跳过 git 仓库（代码项目里的“重复”文件往往是有意为之，删除会破坏项目）
    public var skipGitRepositories = false

    public init() {}

    /// 用户目录扫描的默认排除项
    public static func userFiles(includeLibrary: Bool) -> WalkOptions {
        var o = WalkOptions()
        o.excludedPaths = [Paths.join(Paths.home, ".Trash")]
        if !includeLibrary { o.excludedPaths.insert(Paths.join(Paths.home, "Library")) }
        o.excludedNames = [".git", ".svn", ".hg", "node_modules", ".Trashes", ".Spotlight-V100", ".fseventsd", ".DocumentRevisions-V100"]
        return o
    }
}

/// 多线程目录遍历：每个目录的文件以数组形式回调（回调会在多个线程上并发执行）。
public enum FileWalker {
    public static func walk(roots: [String], options: WalkOptions, cancel: CancelToken,
                            progress: (@Sendable (_ directories: Int64, _ files: Int64, _ path: String) -> Void)? = nil,
                            onFiles: @escaping @Sendable (_ dir: String, _ files: [BulkEntry]) -> Void,
                            onPackage: (@Sendable (_ path: String, _ entry: BulkEntry) -> Void)? = nil) {
        let queue = WorkQueue<String>()
        var seenRoots = Set<String>()
        for r in roots where Paths.isDirectory(r) {
            if seenRoots.insert(r).inserted { queue.push(r) }
        }
        let rootSet = seenRoots
        let dirs = Counter(), files = Counter()
        let throttle = Throttle(interval: 0.1)
        runWorkers(count: options.workers, name: "walk") { _ in
            let reader = BulkDirectoryReader()
            var buf: [BulkEntry] = []
            while let dir = queue.pop() {
                if cancel.isCancelled { queue.stop(); break }
                buf.removeAll(keepingCapacity: true)
                var subdirs: [String] = []
                var isRepo = false
                reader.forEach(dir) { e in
                    if options.skipGitRepositories && e.name == ".git" { isRepo = true }
                    if options.skipHidden && e.name.hasPrefix(".") { return }
                    switch e.kind {
                    case .directory:
                        if e.isMountPoint || options.excludedNames.contains(e.name) { return }
                        let p = Paths.join(dir, e.name)
                        if options.excludedPaths.contains(p) { return }
                        if options.treatPackagesAsFiles && PackageTypes.isPackage(name: e.name) {
                            onPackage?(p, e)
                            return
                        }
                        subdirs.append(p)
                    case .file:
                        buf.append(e)
                    default:
                        break
                    }
                }
                if isRepo && !rootSet.contains(dir) {
                    queue.done()
                    continue
                }
                if !buf.isEmpty { onFiles(dir, buf) }
                queue.push(contentsOf: subdirs)
                queue.done()
                dirs.add(1)
                files.add(Int64(buf.count))
                if let progress, throttle.shouldFire() { progress(dirs.value, files.value, dir) }
            }
        }
    }
}
