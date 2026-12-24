import CryptoKit
import Darwin
import Foundation

public struct DuplicateFile: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let size: Int64
    public let creationDate: Date
    public let modificationDate: Date
    /// 文件独占的空间；与其他文件共享数据块（APFS 克隆）时会小于 size
    public var privateSize: Int64?
    /// 算完整哈希那一刻的指纹：删除前拿它核对文件有没有再变过（见 StaleCheck）
    public let stamp: FileStamp

    /// APFS 克隆：删除它几乎不会释放空间
    public var isClone: Bool {
        guard let p = privateSize else { return false }
        return p < size / 2
    }

    /// 删除该文件实际能释放的空间
    public var reclaimable: Int64 { privateSize ?? size }
}

public struct DuplicateGroup: Identifiable, Hashable, Sendable {
    public var id: String { hash }
    public let hash: String
    public let size: Int64
    public var files: [DuplicateFile]

    public var kind: FileKind { FileKind.classify(name: files.first?.name ?? "", isPackage: false) }

    /// 照片、视频、音乐、办公文档、压缩包与安装包：才会被“自动选择”。
    /// 其他类型（数据文件、源码、xml/json、程序库……）只列出、不自动勾选，避免破坏程序或项目。
    public var isUserContent: Bool {
        // 遍历顺序不固定；内容相同的文件若用途不同，整组留给用户手选。
        guard let first = files.first else { return false }
        let ext = (first.name as NSString).pathExtension.lowercased()
        return Self.userContentExtensions.contains(ext) && files.dropFirst().allSatisfy {
            ($0.name as NSString).pathExtension.lowercased() == ext
        }
    }

    public static let userContentExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "tif", "tiff", "bmp", "dng", "cr2", "cr3", "nef", "arw", "raf",
        "mp4", "mov", "m4v", "avi", "mkv", "webm", "flv", "wmv", "3gp",
        "mp3", "m4a", "aac", "wav", "flac", "ogg", "aiff", "aif",
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "key", "pages", "numbers", "rtf", "epub",
        "zip", "rar", "7z", "dmg", "pkg", "iso", "ipa", "apk", "xip",
    ]
    /// 保留一份时可释放的空间（按每个文件独占的空间计算）
    public var wasted: Int64 {
        let sorted = files.map(\.reclaimable).sorted()
        return sorted.dropLast().reduce(0, +)
    }
}

#if !APP_STORE
public enum KeepStrategy: String, CaseIterable, Identifiable, Sendable {
    case oldest, newest, shortestPath

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .oldest: return L("保留最早创建的")
        case .newest: return L("保留最新修改的")
        case .shortestPath: return L("保留路径最短的")
        }
    }

    /// 返回每组中建议删除的文件
    public func filesToRemove(in group: DuplicateGroup) -> [DuplicateFile] {
        guard group.files.count > 1 else { return [] }
        let keep: DuplicateFile
        switch self {
        case .oldest:
            keep = group.files.min { ($0.creationDate, $0.path.count) < ($1.creationDate, $1.path.count) }!
        case .newest:
            keep = group.files.max { ($0.modificationDate, -$0.path.count) < ($1.modificationDate, -$1.path.count) }!
        case .shortestPath:
            keep = group.files.min { ($0.path.count, $0.creationDate) < ($1.path.count, $1.creationDate) }!
        }
        return group.files.filter { $0.path != keep.path }
    }
}

public enum DuplicateFinder {
    public struct Progress: Sendable {
        public var phase: String
        public var fraction: Double
    }

    struct Candidate: Sendable {
        let path: String
        let name: String
        let size: Int64
        let fileID: UInt64
        let created: Double
        let modified: Double
    }

    /// 依赖 / 构建 / 缓存目录：里面的“重复”是有意为之，删掉会破坏项目
    public static let devDirectoryNames: Set<String> = [
        "site-packages", "dist-packages", ".venv", "venv", "__pycache__", "Pods", "DerivedData", "target", "build",
        ".gradle", "vendor", "go-build", "go-cache", "go-build-cache", "gocache", ".cargo", ".rustup",
        "bower_components", "jspm_packages", ".tox", ".mypy_cache", ".pytest_cache", "CMakeFiles", ".next", ".nuxt",
        ".dart_tool", ".pub-cache", "Carthage", "SourcePackages", "checkouts", ".build", ".swiftpm", "_build", "deps",
        ".m2", ".ivy2", ".conda", "conda-meta", "pkgs", "lib-dynload", "Frameworks", ".terraform", "zig-cache",
    ]
    /// 程序库 / 编译产物等扩展名
    public static let devExtensions: Set<String> = [
        "so", "dylib", "a", "o", "obj", "lib", "pyc", "pyo", "pyd", "class", "jar", "war", "aar", "node", "dll",
        "exe", "wasm", "pdb", "bc", "pch", "pcm", "swiftmodule", "swiftinterface", "rlib", "rmeta", "whl", "egg",
    ]

    public static func find(roots: [String], minSize: Int64, includeHidden: Bool = false, cancel: CancelToken,
                            progress: @escaping @Sendable (Progress) -> Void) -> [DuplicateGroup] {
        // 1. 收集候选文件
        let collected = Locked([Candidate]())
        var options = WalkOptions.userFiles(includeLibrary: false)
        options.skipHidden = !includeHidden
        options.skipGitRepositories = true
        options.excludedNames.formUnion(devDirectoryNames)
        FileWalker.walk(roots: roots, options: options, cancel: cancel,
                        progress: { _, files, path in
                            progress(Progress(phase: L("正在查找文件（\(files)）：\(Paths.display(path))"), fraction: 0.05))
                        },
                        onFiles: { dir, files in
                            var local: [Candidate] = []
                            for e in files where e.logicalSize >= minSize && !e.isDataless
                                && !devExtensions.contains((e.name as NSString).pathExtension.lowercased()) {
                                local.append(Candidate(path: Paths.join(dir, e.name), name: e.name, size: e.logicalSize,
                                                       fileID: e.fileID, created: e.creationTime, modified: e.modificationTime))
                            }
                            if !local.isEmpty { collected.withLock { $0.append(contentsOf: local) } }
                        })
        if cancel.isCancelled { return [] }

        // 2. 按大小分组；同一 inode（硬链接）只保留一个
        var bySize: [Int64: [Candidate]] = [:]
        for c in collected.withLock({ $0 }) { bySize[c.size, default: []].append(c) }
        var sizeGroups: [[Candidate]] = []
        for (_, list) in bySize where list.count > 1 {
            var seen = Set<UInt64>()
            let unique = list.filter { seen.insert($0.fileID).inserted }
            if unique.count > 1 { sizeGroups.append(unique) }
        }
        if cancel.isCancelled { return [] }

        // 3. 头尾部分哈希
        let partialCandidates = sizeGroups.flatMap { $0 }
        let partial = hashAll(partialCandidates, full: false, cancel: cancel) { f in
            progress(Progress(phase: L("正在比对文件头尾（\(partialCandidates.count) 个）"), fraction: 0.1 + 0.3 * f))
        }
        var stage2: [[Candidate]] = []
        for group in sizeGroups {
            var byHash: [String: [Candidate]] = [:]
            for c in group { if let h = partial[c.path]?.hash { byHash["\(c.size)-\(h)", default: []].append(c) } }
            stage2 += byHash.values.filter { $0.count > 1 }
        }
        if cancel.isCancelled { return [] }

        // 4. 完整哈希
        let fullCandidates = stage2.flatMap { $0 }
        let full = hashAll(fullCandidates, full: true, cancel: cancel) { f in
            progress(Progress(phase: L("正在校验完整内容（\(fullCandidates.count) 个）"), fraction: 0.4 + 0.55 * f))
        }
        var groups: [DuplicateGroup] = []
        for group in stage2 {
            var byHash: [String: [Candidate]] = [:]
            for c in group { if let h = full[c.path]?.hash { byHash[h, default: []].append(c) } }
            for (h, list) in byHash where list.count > 1 {
                let files = list.compactMap { c -> DuplicateFile? in
                    // 没有指纹（读的过程中文件被改了）的不算重复：它的哈希对不上任何确定的内容
                    guard let stamp = full[c.path]?.stamp else { return nil }
                    return DuplicateFile(path: c.path, name: c.name, size: c.size,
                                         creationDate: Date(timeIntervalSince1970: c.created),
                                         modificationDate: Date(timeIntervalSince1970: c.modified),
                                         privateSize: CloneInfo.privateSize(of: c.path), stamp: stamp)
                }
                guard files.count > 1 else { continue }
                groups.append(DuplicateGroup(hash: "\(c0size(list))-\(h)", size: list[0].size, files: files))
            }
        }
        groups.sort { $0.wasted > $1.wasted }
        progress(Progress(phase: L("完成"), fraction: 1))
        return groups
    }

    private static func c0size(_ list: [Candidate]) -> Int64 { list.first?.size ?? 0 }

    /// 一个文件的哈希。完整哈希还带着读它那一刻的指纹（头尾哈希只用来初筛，不带）
    struct Hashed: Sendable {
        let hash: String
        let stamp: FileStamp?
    }

    static func hashAll(_ items: [Candidate], full: Bool, cancel: CancelToken,
                        progress: @escaping @Sendable (Double) -> Void) -> [String: Hashed] {
        let out = Locked([String: Hashed]())
        let done = Counter()
        let throttle = Throttle(interval: 0.1)
        let total = items.count
        DispatchQueue.concurrentPerform(iterations: min(6, max(1, total))) { worker in
            var i = worker
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 20, alignment: 16)
            defer { buffer.deallocate() }
            while i < total && !cancel.isCancelled {
                let c = items[i]
                let h: Hashed? = full
                    ? fullHash(c.path, buffer: buffer, cancel: cancel).map { Hashed(hash: $0.hash, stamp: $0.stamp) }
                    : partialHash(c.path, size: c.size, buffer: buffer).map { Hashed(hash: $0, stamp: nil) }
                if let h { out.withLock { $0[c.path] = h } }
                done.add(1)
                if throttle.shouldFire() { progress(Double(done.value) / Double(max(1, total))) }
                i += 6
            }
        }
        return out.withLock { $0 }
    }

    static func partialHash(_ path: String, size: Int64, buffer: UnsafeMutableRawPointer) -> String? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        var hasher = SHA256()
        let chunk = 64 * 1024
        let n1 = pread(fd, buffer, chunk, 0)
        guard n1 >= 0 else { return nil }
        hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n1))
        if size > Int64(chunk * 2) {
            let n2 = pread(fd, buffer, chunk, off_t(size - Int64(chunk)))
            guard n2 >= 0 else { return nil }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n2))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 完整内容的哈希，连同读它那一刻的指纹。读之前、读之后各取一次指纹（同一个文件描述符），
    /// 两次不一样说明边读边被改了，这份哈希不作数
    static func fullHash(_ path: String, buffer: UnsafeMutableRawPointer, cancel: CancelToken) -> (hash: String, stamp: FileStamp)? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)
        guard let before = FileStamp.of(fd: fd), !before.isDirectory else { return nil }
        var hasher = SHA256()
        while true {
            if cancel.isCancelled { return nil }
            let n = read(fd, buffer, 1 << 20)
            if n < 0 { return nil }
            if n == 0 { break }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: buffer, count: n))
        }
        guard FileStamp.of(fd: fd) == before else { return nil }
        return (hasher.finalize().map { String(format: "%02x", $0) }.joined(), before)
    }
}
#endif
