import Darwin
import Foundation

public struct SizeResult: Sendable, Equatable {
    public var bytes: Int64 = 0
    public var files: Int = 0
    public var unreadableDirectories: Int = 0
    public init(bytes: Int64 = 0, files: Int = 0, unreadableDirectories: Int = 0) {
        self.bytes = bytes
        self.files = files
        self.unreadableDirectories = unreadableDirectories
    }
    public static func + (a: SizeResult, b: SizeResult) -> SizeResult {
        SizeResult(bytes: a.bytes + b.bytes, files: a.files + b.files,
                   unreadableDirectories: a.unreadableDirectories + b.unreadableDirectories)
    }
}

/// 计算路径占用的磁盘空间。单线程使用；可复用。
public final class SizeCalculator {
    private let reader = BulkDirectoryReader()

    public init() {}

    /// - Parameters:
    ///   - excluded: 跳过的绝对路径（及其子项）
    ///   - olderThan: 只统计修改时间早于该时间的文件
    ///   - contentsOnly: 仅统计目录内容（目录本身不算，结果相同，仅为语义一致）
    public func size(of path: String,
                     excluded: Set<String> = [],
                     olderThan: Date? = nil,
                     cancel: CancelToken? = nil) -> SizeResult {
        var st = stat()
        guard lstat(path, &st) == 0 else { return SizeResult() }
        let cutoff = olderThan?.timeIntervalSince1970
        let fmt = st.st_mode & S_IFMT
        if fmt == S_IFREG {
            if let cutoff, Double(st.st_mtimespec.tv_sec) >= cutoff { return SizeResult() }
            return SizeResult(bytes: Int64(st.st_blocks) * 512, files: 1)
        }
        if fmt != S_IFDIR { return SizeResult() }

        var result = SizeResult()
        var seenInodes = Set<UInt64>()
        var stack: [String] = [path]
        let checkExcluded = !excluded.isEmpty
        var visited = 0
        while let dir = stack.popLast() {
            visited += 1
            if visited & 63 == 0, cancel?.isCancelled == true { break }
            let err = reader.forEach(dir) { e in
                switch e.kind {
                case .directory:
                    if e.isMountPoint { return }
                    let child = Paths.join(dir, e.name)
                    if checkExcluded && excluded.contains(child) { return }
                    stack.append(child)
                case .file:
                    if checkExcluded && excluded.contains(Paths.join(dir, e.name)) { return }
                    if let cutoff, e.modificationTime >= cutoff { return }
                    if e.linkCount > 1 {
                        if seenInodes.contains(e.fileID) { return }
                        seenInodes.insert(e.fileID)
                    }
                    result.bytes += e.allocatedSize
                    result.files += 1
                default:
                    break
                }
            }
            if err != 0 { result.unreadableDirectories += 1 }
        }
        return result
    }
}
