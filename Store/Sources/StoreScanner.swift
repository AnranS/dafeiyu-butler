import CryptoKit
import Darwin
import Foundation

struct StoreScanProgress: Sendable {
    let phase: String
    let files: Int
    let bytes: Int64
    var fraction: Double?
    var comparedBytes: Int64 = 0
}

struct StoreScanResult: Sendable {
    let root: URL
    let tree: FSNode
    let largeFiles: [LargeFile]
    let duplicates: [DuplicateGroup]
    let skippedCount: Int

    // The UI can navigate the tree. Only this immutable, scan-time list authorizes a move.
    fileprivate let directory: StoreDirectoryID
    fileprivate let entries: [String: StoreEntry]

    // A duplicate's logical length can be much larger than the blocks it occupies.
    func allocatedBytes(for path: String) -> Int64? { entries[path]?.allocated }
}

struct StoreTrashReport: Sendable {
    var trashed = Set<String>()
    var failures = [String: String]()
}

private func scanText(_ zh: String, _ en: String) -> String {
    L10n.language == "en" ? en : zh
}

private enum ScanError: LocalizedError {
    case unsafeRoot, unreadable, changed, unlisted, keepOne

    var errorDescription: String? {
        switch self {
        case .unsafeRoot:
            return scanText("请选择普通文件夹，例如下载或文稿。不能选择系统目录、软件包、链接或磁盘根目录。",
                            "Choose a regular folder such as Downloads or Documents. System folders, packages, links and disk roots are excluded.")
        case .unreadable:
            return scanText("无法读取所选文件夹，请重新选择。", "Cannot read the folder. Please select it again.")
        case .changed:
            return scanText("文件或文件夹已更改，请重新扫描。", "The file or folder has changed. Scan again.")
        case .unlisted:
            return scanText("此项目不在本次扫描的可清理列表中。", "This item is not eligible for cleanup in this scan.")
        case .keepOne:
            return scanText("每组必须保留一份未更改的文件。", "Keep at least one unchanged copy in each group.")
        }
    }
}

fileprivate struct StoreDirectoryID: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
    }
}

fileprivate struct StoreEntry: Sendable {
    let relative: String
    let stamp: FileStamp
    let changeSeconds: Int
    let changeNanoseconds: Int
    let created: Date
    let allocated: Int64

    init(relative: String, info: stat) {
        self.relative = relative
        stamp = FileStamp(info)
        changeSeconds = info.st_ctimespec.tv_sec
        changeNanoseconds = info.st_ctimespec.tv_nsec
        created = Date(timeIntervalSince1970: Double(info.st_birthtimespec.tv_sec))
        allocated = max(0, info.st_blocks) * 512
    }

    var modified: Date { Date(timeIntervalSince1970: Double(stamp.modifiedSeconds)) }

    func matches(_ info: stat, device: dev_t) -> Bool {
        info.st_dev == device && info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
            && info.st_flags & (BulkEntry.datalessFlag | BulkEntry.hiddenFlag | BulkEntry.userImmutableFlag) == 0
            && FileStamp(info) == stamp
            && info.st_ctimespec.tv_sec == changeSeconds && info.st_ctimespec.tv_nsec == changeNanoseconds
    }
}

// Keep the selected folder open during each operation. Descendants are opened relative to it.
// O_NOFOLLOW_ANY also rejects a link substituted for an intermediate directory after listing.
private final class SelectedFolder {
    let path: String
    let fd: Int32
    let id: StoreDirectoryID
    static let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY

    init(_ root: URL) throws {
        path = root.path
        let parts = path.lowercased().split(separator: "/")
        guard root.isFileURL, root.host == nil || root.host == "" || root.host == "localhost",
              path.hasPrefix("/"), !path.utf8.contains(0), parts.count > 1,
              !parts.contains("."), !parts.contains(".."),
              !["system", "library", "applications", "bin", "sbin", "dev", "usr", "opt", "etc", "cores"].contains(parts[0]),
              !(["users", "volumes"].contains(parts[0]) && parts.count < 3),
              parts[0] != "private" || path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/folders/")
        else { throw ScanError.unsafeRoot }
        // The sandbox's own tmp is under Library/Containers. Exempt only that exact
        // system-provided prefix, never the selected subtree or a similarly named sibling.
        let temporary = Paths.realpath(FileManager.default.temporaryDirectory.path)
        let checked: ArraySlice<Substring>
        if let temporary, path.utf8.starts(with: (temporary + "/").utf8) {
            checked = parts.dropFirst(temporary.split(separator: "/").count)
        } else {
            checked = parts[...]
        }
        guard path != temporary, !checked.isEmpty, checked.allSatisfy({ Self.allowedDirectory(String($0)) })
        else { throw ScanError.unsafeRoot }
        let handle = open(path, Self.flags)
        guard handle >= 0 else { throw ScanError.unreadable }
        var info = stat()
        guard fstat(handle, &info) == 0, info.st_flags & BulkEntry.datalessFlag == 0 else {
            close(handle)
            throw ScanError.unreadable
        }
        fd = handle
        id = StoreDirectoryID(info)
    }

    deinit { close(fd) }

    static func allowedDirectory(_ name: String) -> Bool {
        !name.hasPrefix(".") && !PackageTypes.isPackage(name: name)
            && !["library", "applications", "system"].contains(name.lowercased())
    }

    func validateRoot() throws {
        let current = open(path, Self.flags)
        guard current >= 0 else { throw ScanError.changed }
        defer { close(current) }
        var info = stat()
        guard fstat(current, &info) == 0, StoreDirectoryID(info) == id else { throw ScanError.changed }
    }

    func validate(_ entry: StoreEntry) -> Bool {
        var info = stat()
        return fstatat(fd, entry.relative, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0
            && entry.matches(info, device: id.device)
    }

    static let sampleLength: Int64 = 64 * 1024

    // Both passes open a fresh descriptor relative to the selected folder and verify
    // the original scan-time identity before and after reading.
    func digest(_ entry: StoreEntry, sample: Bool, buffer: UnsafeMutableRawBufferPointer,
                didRead: (Int64) -> Void) throws -> SHA256.Digest? {
        guard validate(entry) else { return nil }
        let file = openat(fd, entry.relative, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, entry.matches(info, device: id.device) else { return nil }
        var hash = SHA256()
        let size = entry.stamp.size
        let ranges = sample ? [0..<Self.sampleLength, (size - Self.sampleLength)..<size] : [0..<size]
        for range in ranges {
            var offset = range.lowerBound
            while offset < range.upperBound {
                try Task.checkCancellation()
                let bytes = pread(file, buffer.baseAddress, min(buffer.count, Int(range.upperBound - offset)), offset)
                if bytes < 0 && errno == EINTR { continue }
                guard bytes > 0 else { return nil }
                hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer.prefix(bytes)))
                offset += Int64(bytes)
                didRead(Int64(bytes))
            }
        }
        guard fstat(file, &info) == 0, entry.matches(info, device: id.device), validate(entry) else { return nil }
        return hash.finalize()
    }
}

enum StoreScanner {
    /// The caller holds security-scoped access for the operation. Cancelling its Task stops
    /// the walk and the content comparison, including when hashing one very large file.
    @concurrent
    static func scan(root: URL, minimumLargeBytes: Int64 = 100_000_000, minimumDuplicateBytes: Int64 = 1_000_000,
                     progress: @escaping @Sendable (StoreScanProgress) -> Void = { _ in }) async throws -> StoreScanResult {
        try Task.checkCancellation()
        let folder = try SelectedFolder(root)
        let tree = FSNode(name: folder.path, parent: nil, kind: .directory)
        var scan = FolderScan(folder: folder, largeLimit: max(1, minimumLargeBytes),
                              duplicateLimit: max(1, minimumDuplicateBytes), progress: progress)
        try scan.walk(tree)
        let duplicates = try scan.compare()
        try Task.checkCancellation()
        try folder.validateRoot()
        return StoreScanResult(root: root, tree: tree, largeFiles: scan.large, duplicates: duplicates,
                               skippedCount: scan.skipped, directory: folder.id, entries: scan.entries)
    }

    @concurrent
    static func trash(paths: Set<String>, in result: StoreScanResult) async throws -> StoreTrashReport {
        try moveSelected(paths: paths, in: result) { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    // Tests replace the final OS operation, keeping the user's real Trash untouched.
    static func moveSelected(paths: Set<String>, in result: StoreScanResult,
                             move: (URL) throws -> Void) throws -> StoreTrashReport {
        try Task.checkCancellation()
        let folder = try SelectedFolder(result.root)
        guard folder.id == result.directory else { throw ScanError.changed }
        var keepers = [String: [StoreEntry]]()
        for group in result.duplicates {
            let remaining = group.files.compactMap { paths.contains($0.path) ? nil : result.entries[$0.path] }
            for file in group.files where paths.contains(file.path) { keepers[file.path] = remaining }
        }
        var report = StoreTrashReport()
        for path in paths.sorted() {
            do {
                try Task.checkCancellation()
                guard let entry = result.entries[path] else { throw ScanError.unlisted }
                if let copies = keepers[path], !copies.contains(where: folder.validate) { throw ScanError.keepOne }
                // Derive the URL from the trusted record, never from caller-supplied text.
                let url = URL(fileURLWithPath: Paths.join(folder.path, entry.relative), isDirectory: false)
                try folder.validateRoot()
                guard folder.validate(entry) else { throw ScanError.changed }
                try move(url)
                report.trashed.insert(path)
            } catch {
                report.failures[path] = error.localizedDescription
            }
        }
        return report
    }
}

private struct FolderScan {
    let folder: SelectedFolder
    let largeLimit: Int64
    let duplicateLimit: Int64
    let progress: @Sendable (StoreScanProgress) -> Void
    let throttle = Throttle(interval: 0.1)
    var files = 0
    var bytes: Int64 = 0
    var skipped = 0
    var large = [LargeFile]()
    var entries = [String: StoreEntry]()
    var candidates = [Int64: [StoreEntry]]()
    var hardLinks = Set<ino_t>()

    mutating func walk(_ tree: FSNode) throws {
        var stack = [(tree, ".", folder.id)]
        let phase = scanText("正在分析文件夹", "Analyzing folder")
        progress(.init(phase: phase, files: 0, bytes: 0, fraction: nil))
        while let (parent, relative, expected) = stack.popLast() {
            try Task.checkCancellation()
            let fd = openat(folder.fd, relative, SelectedFolder.flags)
            var info = stat()
            guard fd >= 0, fstat(fd, &info) == 0, StoreDirectoryID(info) == expected, let dir = fdopendir(fd) else {
                if fd >= 0 { close(fd) }
                if parent === tree { throw ScanError.unreadable }
                parent.isUnreadable = true
                skipped += 1
                continue
            }
            defer { closedir(dir) }
            var visible = [(name: String, size: Int64)]()
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let row = readdir(dir) else {
                    if errno != 0 {
                        if parent === tree { throw ScanError.unreadable }
                        parent.isUnreadable = true
                        skipped += 1
                    }
                    break
                }
                let length = Int(row.pointee.d_namlen)
                guard let name = withUnsafeBytes(of: &row.pointee.d_name, { String(bytes: $0.prefix(length), encoding: .utf8) })
                else { skipped += 1; continue }
                if name == "." || name == ".." { continue }
                guard !name.hasPrefix("."), fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_dev == folder.id.device, info.st_flags & (BulkEntry.datalessFlag | BulkEntry.hiddenFlag) == 0
                else { skipped += 1; continue }
                let child = relative == "." ? name : Paths.join(relative, name)
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    guard SelectedFolder.allowedDirectory(name) else { skipped += 1; continue }
                    let node = FSNode(name: name, parent: parent, kind: .directory)
                    parent.children.append(node)
                    stack.append((node, child, StoreDirectoryID(info)))
                case S_IFREG:
                    if info.st_nlink > 1 && !hardLinks.insert(info.st_ino).inserted { continue }
                    let entry = StoreEntry(relative: child, info: info)
                    visible.append((name, entry.allocated))
                    files += 1
                    bytes += entry.allocated
                    if info.st_nlink == 1, info.st_size > 0, info.st_flags & BulkEntry.userImmutableFlag == 0 {
                        collect(entry, name: name)
                    }
                default:
                    skipped += 1
                }
                if throttle.shouldFire() {
                    progress(.init(phase: phase, files: files, bytes: bytes, fraction: nil))
                }
            }
            // Bound the treemap without re-reading a folder when navigating the result.
            visible.sort { $0.size > $1.size }
            let limit = TreeScanner.Options().filesPerDirectory
            for file in visible.prefix(limit) {
                parent.children.append(FSNode(name: file.name, parent: parent, kind: .file, size: file.size, fileCount: 1))
            }
            if visible.count > limit {
                let other = visible.dropFirst(limit).reduce(Int64(0)) { $0 + $1.size }
                parent.children.append(FSNode(name: "…", parent: parent, kind: .aggregate,
                                              size: other, fileCount: Int64(visible.count - limit)))
            }
            parent.listing = .full
        }
        TreeScanner.finalize(tree)
        large.sort { $0.size == $1.size ? $0.path < $1.path : $0.size > $1.size }
    }

    mutating func collect(_ entry: StoreEntry, name: String) {
        if entry.allocated >= largeLimit {
            let path = Paths.join(folder.path, entry.relative)
            entries[path] = entry
            large.append(LargeFile(path: path, name: name, size: entry.allocated, modificationDate: entry.modified,
                                   lastOpenedDate: nil, isPackage: false, kind: FileKind.classify(name: name, isPackage: false),
                                   location: path.hasPrefix("/Volumes/") ? .external : .user, stamp: entry.stamp))
        }
        if entry.stamp.size >= duplicateLimit {
            candidates[entry.stamp.size, default: []].append(entry)
        }
    }

    mutating func compare() throws -> [DuplicateGroup] {
        let phase = scanText("正在校验重复文件", "Comparing file contents")
        let sampleBytes = 2 * SelectedFolder.sampleLength
        // Budget for both passes. Credit work ruled out by sampling without counting
        // it as bytes actually read. Even a single large file can advance the bar.
        let total = candidates.reduce(0.0) { sum, pair in
            guard pair.value.count > 1 else { return sum }
            let sample = pair.key > sampleBytes ? sampleBytes : 0
            return sum + (Double(pair.key) + Double(sample)) * Double(pair.value.count)
        }
        var completed = 0.0
        var update = StoreScanProgress(phase: phase, files: files, bytes: bytes, fraction: 0)
        if total > 0 { progress(update) }
        func didRead(_ count: Int64) {
            completed += Double(count)
            update.comparedBytes += count
            if throttle.shouldFire() {
                update.fraction = min(1, completed / total)
                progress(update)
            }
        }
        var groups = [DuplicateGroup]()
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 16)
        defer { buffer.deallocate() }
        for (size, sameSize) in candidates where sameSize.count > 1 {
            let remaining: [StoreEntry]
            if size > sampleBytes {
                var samples = [SHA256.Digest: [StoreEntry]]()
                for entry in sameSize {
                    try Task.checkCancellation()
                    let next = completed + Double(sampleBytes)
                    if let digest = try folder.digest(entry, sample: true, buffer: buffer, didRead: didRead) {
                        samples[digest, default: []].append(entry)
                    } else { skipped += 1 }
                    completed = next
                }
                remaining = samples.values.filter { $0.count > 1 }.flatMap { $0 }
                completed += Double(sameSize.count - remaining.count) * Double(size)
            } else {
                remaining = sameSize
            }
            // Matching samples alone never authorize a duplicate group.
            var hashes = [SHA256.Digest: [StoreEntry]]()
            for entry in remaining {
                try Task.checkCancellation()
                let next = completed + Double(size)
                if let digest = try folder.digest(entry, sample: false, buffer: buffer, didRead: didRead) {
                    hashes[digest, default: []].append(entry)
                } else { skipped += 1 }
                completed = next
            }
            for (digest, matches) in hashes where matches.count > 1 {
                let copies = matches.map { entry in
                    let path = Paths.join(folder.path, entry.relative)
                    entries[path] = entry
                    return DuplicateFile(path: path, name: Paths.name(path), size: size, creationDate: entry.created,
                                         modificationDate: entry.modified, privateSize: nil, stamp: entry.stamp)
                }.sorted { $0.path < $1.path }
                groups.append(DuplicateGroup(hash: digest.map { String(format: "%02x", $0) }.joined(), size: size, files: copies))
            }
        }
        update.fraction = 1
        progress(update)
        return groups.sorted { $0.wasted == $1.wasted ? $0.id < $1.id : $0.wasted > $1.wasted }
    }
}
