import Darwin
import Foundation

public struct SizeRequest: Sendable {
    public let path: String
    public let excluded: Set<String>
    /// 只统计修改时间早于该时间戳（秒）的文件
    public let cutoff: Double?

    public init(path: String, excluded: Set<String> = [], cutoff: Double? = nil) {
        self.path = path
        self.excluded = excluded
        self.cutoff = cutoff
    }
}

/// 以“目录”为粒度在多个线程间分配工作的大小计算器：单个巨大的目标也能被并行处理。
public enum ParallelSizer {
    public static func sizes(_ requests: [SizeRequest], workers: Int = min(8, ProcessInfo.processInfo.activeProcessorCount),
                             cancel: CancelToken? = nil,
                             progress: (@Sendable (_ bytes: Int64, _ fraction: Double, _ currentDir: String) -> Void)? = nil) -> [SizeResult] {
        var results = [SizeResult](repeating: SizeResult(), count: requests.count)
        let queue = WorkQueue<(Int, String)>()
        for (i, r) in requests.enumerated() {
            var st = stat()
            guard lstat(r.path, &st) == 0 else { continue }
            let fmt = st.st_mode & S_IFMT
            if fmt == S_IFREG {
                if let c = r.cutoff, Double(st.st_mtimespec.tv_sec) >= c { continue }
                results[i] = SizeResult(bytes: Int64(st.st_blocks) * 512, files: 1)
            } else if fmt == S_IFDIR {
                queue.push((i, r.path))
            }
        }
        let seenInodes = Locked(Set<UInt64>())
        let partials = Locked([[Int: SizeResult]]())
        let found = Counter()
        let discovered = Counter()
        let processed = Counter()
        discovered.add(Int64(requests.count))
        let throttle = Throttle(interval: 0.12)
        runWorkers(count: max(1, workers), name: "sizer") { _ in
            let reader = BulkDirectoryReader()
            var local: [Int: SizeResult] = [:]
            while let (idx, dir) = queue.pop() {
                if cancel?.isCancelled == true {
                    queue.stop()
                    break
                }
                let req = requests[idx]
                let checkExcluded = !req.excluded.isEmpty
                var acc = local[idx] ?? SizeResult()
                var subdirs: [(Int, String)] = []
                var bytes: Int64 = 0
                let err = reader.forEach(dir) { e in
                    switch e.kind {
                    case .directory:
                        if e.isMountPoint { return }
                        let child = Paths.join(dir, e.name)
                        if checkExcluded && req.excluded.contains(child) { return }
                        subdirs.append((idx, child))
                    case .file:
                        if checkExcluded && req.excluded.contains(Paths.join(dir, e.name)) { return }
                        if let c = req.cutoff, e.modificationTime >= c { return }
                        if e.linkCount > 1 {
                            let inserted = seenInodes.withLock { $0.insert(e.fileID).inserted }
                            if !inserted { return }
                        }
                        acc.bytes += e.allocatedSize
                        acc.files += 1
                        bytes += e.allocatedSize
                    default:
                        break
                    }
                }
                if err != 0 && err != ENOENT { acc.unreadableDirectories += 1 }
                local[idx] = acc
                queue.push(contentsOf: subdirs)
                queue.done()
                discovered.add(Int64(subdirs.count))
                processed.add(1)
                if bytes > 0 { found.add(bytes) }
                if let progress, throttle.shouldFire() {
                    // 已处理目录数 / 已发现目录数：随着遍历深入逐步逼近 1
                    let f = Double(processed.value) / Double(max(1, discovered.value))
                    progress(found.value, min(0.99, f), dir)
                }
            }
            partials.withLock { $0.append(local) }
        }
        for p in partials.withLock({ $0 }) {
            for (i, r) in p { results[i] = results[i] + r }
        }
        return results
    }
}
