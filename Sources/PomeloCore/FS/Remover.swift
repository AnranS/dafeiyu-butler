import Darwin
import Foundation

public enum RemovalMethod: String, Codable, Sendable {
    /// 直接删除，立即释放空间
    case permanent
    /// 移到废纸篓（可恢复，清空废纸篓后才释放空间）
    case trash
}

public struct RemovalReport: Sendable {
    public struct Failure: Sendable, Hashable {
        public let path: String
        public let reason: String
    }

    /// 直接删除释放的空间
    public var freedBytes: Int64 = 0
    /// 移入废纸篓的空间
    public var trashedBytes: Int64 = 0
    public var removedCount: Int = 0
    public var failures: [Failure] = []
    /// 因权限不足失败、可以用管理员权限重试的目标（已经过安全检查，且不包含被排除的子路径）
    public var permissionDenied: [CleanTarget] = []
    public var commandOutputs: [String] = []
    /// 删到一半被用户叫停的项目（还剩一部分在原处）。它们也列在 failures 里，但原因写的是“已停止”，
    /// 不是“没删掉”：界面要区分“你让它停的”和“出了问题”时看这里
    public var stoppedPaths: [String] = []
    /// 因为相关应用退不掉（比如弹着“要不要保存”的对话框）而整项没清的：哪个应用、几项、多大
    public var skippedForRunningApps: [RunningAppSkip] = []

    public struct RunningAppSkip: Sendable, Hashable {
        public let bundleID: String
        public var items: Int
        public var bytes: Int64

        public init(bundleID: String, items: Int, bytes: Int64) {
            self.bundleID = bundleID
            self.items = items
            self.bytes = bytes
        }
    }

    public init() {}

    /// 真正失败的条目：不含用户自己叫停的那些
    public var realFailures: [Failure] {
        stoppedPaths.isEmpty ? failures : failures.filter { !stoppedPaths.contains($0.path) }
    }

    public mutating func merge(_ o: RemovalReport) {
        freedBytes += o.freedBytes
        trashedBytes += o.trashedBytes
        removedCount += o.removedCount
        failures += o.failures
        permissionDenied += o.permissionDenied
        commandOutputs += o.commandOutputs
        stoppedPaths += o.stoppedPaths
        for skip in o.skippedForRunningApps {
            if let i = skippedForRunningApps.firstIndex(where: { $0.bundleID == skip.bundleID }) {
                skippedForRunningApps[i].items += skip.items
                skippedForRunningApps[i].bytes += skip.bytes
            } else {
                skippedForRunningApps.append(skip)
            }
        }
    }
}

/// 删除引擎。每个线程用一个实例。
///
/// 不变量：
/// - 永不跟随符号链接（lstat + O_NOFOLLOW），永不跨越设备 / 挂载点；
/// - 排除路径在任何层级都生效；按时间过滤时逐个文件判断；
/// - 只在目标内部修改权限，并在结束时恢复仍然保留的目录的权限；
/// - 套接字、管道等特殊文件不删。
public final class Remover {
    private let reader = BulkDirectoryReader()
    private let sizer = SizeCalculator()
    private let uid = getuid()
    private let trashHandler: (String) throws -> Void

    /// - Parameter trashHandler: “移到废纸篓”的实现，默认用 FileManager（测试时可替换，避免动到真实的废纸篓）
    public init(trashHandler: ((String) throws -> Void)? = nil) {
        self.trashHandler = trashHandler ?? { path in
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        }
    }

    private struct Walk {
        let root: String
        let contentsOnly: Bool
        let cutoff: Double?
        let excluded: Set<String>
        let allowUnlock: Bool
        let rootDev: dev_t
        /// 临时放宽过权限的目录 → 原始权限（结束时恢复）
        var chmodded: [String: mode_t] = [:]
        var denied: [String] = []
        /// 有内容被有意跳过（排除、特殊文件、跨设备）
        var skippedSomething = false

        /// 只允许修改目标内部的目录权限
        func mayModify(_ dir: String) -> Bool {
            dir == root || Paths.isDescendant(dir, of: root)
        }
    }

    /// - Parameter fanOut: 直接删除一个很大的目录时，把它第一层的子项分给几个线程同时删（规则完全一样，各用各的读目录缓冲区）。
    ///   1 = 一个线程从头删到尾
    public func remove(_ target: CleanTarget, method: RemovalMethod, origin: PathSafety.Origin,
                       cancel: CancelToken? = nil, fanOut: Int = 1) -> RemovalReport {
        var report = RemovalReport()
        let verdict = PathSafety.check(target.path, origin: origin, mode: target.mode)
        guard verdict.isAllowed else {
            if case let .refused(reason) = verdict {
                report.failures.append(.init(path: target.path, reason: L("已拒绝：\(reason)")))
            }
            return report
        }
        var rootStat = stat()
        guard lstat(target.path, &rootStat) == 0 else {
            // 用户明确选择的文件不见了要告诉用户；规则目标消失是正常的（应用自己清掉了）
            if origin == .user { report.failures.append(.init(path: target.path, reason: L("文件不存在（可能已被移动或删除）"))) }
            return report
        }

        if target.needsAdmin {
            if target.excluded.isEmpty {
                report.permissionDenied.append(target)
            } else {
                // 管理员命令无法表达“排除某些子路径”，宁可不删
                report.failures.append(.init(path: target.path, reason: L("需要管理员权限，且其中有被排除的子路径，已跳过")))
            }
            return report
        }

        var walk = Walk(root: target.path, contentsOnly: target.mode == .contents,
                        cutoff: target.cutoffDate?.timeIntervalSince1970, excluded: Set(target.excluded),
                        allowUnlock: target.allowUnlock, rootDev: rootStat.st_dev)

        switch method {
        case .permanent:
            removePermanently(path: target.path, isRoot: true, walk: &walk, report: &report, cancel: cancel, fanOut: fanOut)
            restorePermissions(walk)
            if !walk.denied.isEmpty {
                // 只把真正失败的路径交给管理员权限重试；包含被排除子路径的一律不重试
                for d in Remover.collapse(walk.denied, within: target.path)
                where !walk.excluded.contains(where: { Paths.isSameOrDescendant($0, of: d) }) {
                    // 目标根目录本身失败时保持原模式：“清空内容”绝不能变成“删除目录”
                    let mode: CleanTarget.Mode = d == target.path ? target.mode : .item
                    let retry = CleanTarget(path: d, mode: mode, olderThanDays: target.olderThanDays)
                    if PathSafety.check(retry.path, origin: origin, mode: retry.mode).isAllowed {
                        report.permissionDenied.append(retry)
                    }
                }
            }
            if origin == .user, target.mode == .item, walk.denied.isEmpty,
               report.failures.isEmpty, Paths.exists(target.path) {
                if cancel?.isCancelled == true {
                    // 是用户中途按了“停止”，不是删不掉：照实说，并且单独记下来
                    report.failures.append(.init(path: target.path, reason: Remover.stoppedReason))
                    report.stoppedPaths.append(target.path)
                } else {
                    report.failures.append(.init(path: target.path, reason: L("未能完全删除（其中有正在使用的特殊文件或挂载点）")))
                }
            }
        case .trash:
            trashTree(path: target.path, isRoot: true, walk: &walk, report: &report, cancel: cancel)
        }
        return report
    }

    // MARK: - 直接删除

    /// - Parameter listed: 上一级列目录时顺带拿到的这一项的属性。普通文件和符号链接直接照它删（两百万个文件就少两百万次 lstat）；
    ///   没删成就照老样子现查一遍再处理。按时间过滤时不用它——要以动手前一刻的修改时间为准；目录、特殊文件也照旧现查
    private func removePermanently(path: String, isRoot: Bool, listed: BulkEntry? = nil, walk: inout Walk,
                                   report: inout RemovalReport, cancel: CancelToken?, fanOut: Int = 1) {
        if cancel?.isCancelled == true { return }
        if let e = listed, walk.cutoff == nil, e.kind == .file || e.kind == .symlink {
            // 文件和它所在的目录一定在同一个设备上（进这个目录之前已经核对过设备、跳过了挂载点），不用再查
            if unlink(path) == 0 {
                if e.kind == .file && e.linkCount <= 1 { report.freedBytes += e.allocatedSize }
                report.removedCount += 1
                return
            }
        }
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        if st.st_dev != walk.rootDev {   // 不跨设备（挂载点、外接卷）
            walk.skippedSomething = true
            return
        }
        let fmt = st.st_mode & S_IFMT

        if fmt != S_IFDIR {
            if isRoot && walk.contentsOnly { return }
            // 套接字、管道等特殊文件可能正被进程使用，跳过
            if fmt != S_IFREG && fmt != S_IFLNK { walk.skippedSomething = true; return }
            if let cutoff = walk.cutoff, Double(st.st_mtimespec.tv_sec) >= cutoff { return }
            if unlinkWithRetry(path, flags: st.st_flags, walk: &walk) {
                if fmt == S_IFREG && st.st_nlink <= 1 { report.freedBytes += Int64(st.st_blocks) * 512 }
                report.removedCount += 1
            } else {
                let e = errno
                if e == EACCES || e == EPERM { walk.denied.append(path) }
                report.failures.append(.init(path: path, reason: Remover.describe(errno: e)))
            }
            return
        }

        // 目录：先收集子项，再逐个删除（遍历中修改目录是未定义行为）
        guard let children = openDirectory(path, st, walk: &walk, report: &report) else { return }
        if isRoot, fanOut > 1, children.count > 1 {
            removeInParallel(root: path, children: children, threads: fanOut, walk: &walk, report: &report, cancel: cancel)
            if cancel?.isCancelled == true { return }
        } else {
            for e in children {
                if cancel?.isCancelled == true { return }
                let child = Paths.join(path, e.name)
                guard admits(e, at: child, walk: &walk) else { continue }
                removePermanently(path: child, isRoot: false, listed: e, walk: &walk, report: &report, cancel: cancel)
            }
        }
        closeDirectory(path, st, isRoot: isRoot, walk: &walk, report: &report)
    }

    /// 这个子项要不要动：挂载点永远不跨越，被排除的路径在任何层级都不动
    private func admits(_ e: BulkEntry, at child: String, walk: inout Walk) -> Bool {
        if e.isMountPoint || walk.excluded.contains(child) {
            walk.skippedSomething = true
            return false
        }
        return true
    }

    /// 准备删一个目录里的东西：列出子项；目录是自己的却读不了 / 写不了时临时放宽权限（只在目标内部，结束时恢复）；
    /// 清空废纸篓时顺带去掉“已锁定”标记。读不了就记成失败、返回 nil
    private func openDirectory(_ path: String, _ st: stat, walk: inout Walk, report: inout RemovalReport) -> [BulkEntry]? {
        var children: [BulkEntry] = []
        var err = reader.forEach(path) { children.append($0) }
        if (err == EACCES || err == EPERM) && st.st_uid == uid && walk.mayModify(path) {
            widen(path, mode: st.st_mode, walk: &walk)
            children.removeAll()
            err = reader.forEach(path) { children.append($0) }
        }
        if err != 0 && err != ENOENT {
            if err == EACCES || err == EPERM { walk.denied.append(path) }
            report.failures.append(.init(path: path, reason: Remover.describe(errno: err)))
            return nil
        }
        if (st.st_mode & S_IWUSR) == 0 && st.st_uid == uid && walk.mayModify(path) {
            // 只读目录（如 Go module cache）需要先加写权限才能删除其中的文件
            widen(path, mode: st.st_mode, walk: &walk)
        }
        if walk.allowUnlock && (st.st_flags & (UInt32(UF_IMMUTABLE) | UInt32(UF_APPEND))) != 0 {
            lchflags(path, st.st_flags & ~(UInt32(UF_IMMUTABLE) | UInt32(UF_APPEND)))
        }
        return children
    }

    /// 目录里的东西处理完了，轮到目录自己：“只清内容”的根目录留着，按时间过滤时最近还在改的目录留着，
    /// 里面还剩东西（被跳过的、没删掉的、刚又生出来的）也留着，其余的删掉。
    /// - Parameter st: 动里面的东西之前查到的属性（删子项会刷新目录的修改时间，不能事后再查）
    private func closeDirectory(_ path: String, _ st: stat, isRoot: Bool, walk: inout Walk, report: inout RemovalReport) {
        if isRoot && walk.contentsOnly { return }
        // 按时间过滤时，保留最近仍在修改的目录
        if let cutoff = walk.cutoff, Double(st.st_mtimespec.tv_sec) >= cutoff { return }
        if rmdir(path) == 0 {
            walk.chmodded[path] = nil
            return
        }
        let e = errno
        if e == ENOTEMPTY || e == EEXIST || e == ENOENT { return }   // 有被跳过 / 失败 / 新产生的内容
        if (e == EACCES || e == EPERM) && fixParentPermission(path, walk: &walk) && rmdir(path) == 0 {
            walk.chmodded[path] = nil
            return
        }
        if e == EACCES || e == EPERM { walk.denied.append(path) }
        report.failures.append(.init(path: path, reason: Remover.describe(errno: e)))
    }

    /// 最多先摊开成这么多份再分给各个线程
    private static let fanOutUnits = 512
    /// 最多往下摊开这么多层
    private static let fanOutDepth = 8

    /// 一个很大的目录分给几个线程同时删。
    ///
    /// 只分第一层不够：常见的大目录头几层都很窄（npm 的缓存是 _cacache → content-v2 → sha512 → 256 个目录），
    /// 第一层只有两三项，一项就占了九成。所以先一层层往下摊开（浅的先摊），直到有几百份、或者到了一定深度，
    /// 这几百份各是一棵独立的子树，线程之间碰不到同一个文件；每个线程一个 Remover（读目录的缓冲区不能共用）、
    /// 一份自己的记录（放宽过权限的目录、没权限的路径、结果），全部做完再并回来；
    /// 摊开过的目录最后由这里从深到浅收尾（照 closeDirectory 的规矩）。
    /// 排除路径、挂载点、不跨设备、按时间过滤、叫停的处理和单线程时是同一段代码
    private func removeInParallel(root: String, children: [BulkEntry], threads: Int, walk: inout Walk,
                                  report: inout RemovalReport, cancel: CancelToken?) {
        struct Unit {
            let path: String
            let entry: BulkEntry
            let depth: Int
        }
        // 1. 摊开。pending 是先进先出的队：浅的目录先摊
        var pending: [Unit] = []
        var head = 0
        for e in children {
            let child = Paths.join(root, e.name)
            if admits(e, at: child, walk: &walk) { pending.append(Unit(path: child, entry: e, depth: 1)) }
        }
        var leaves: [Unit] = []
        var opened: [(path: String, st: stat)] = []
        while head < pending.count {
            if cancel?.isCancelled == true { return }
            let u = pending[head]
            head += 1
            let total = leaves.count + (pending.count - head) + 1
            guard u.entry.kind == .directory, total < Remover.fanOutUnits, u.depth < Remover.fanOutDepth else {
                leaves.append(u)
                continue
            }
            var st = stat()
            guard lstat(u.path, &st) == 0 else { continue }          // 刚刚没了
            if st.st_dev != walk.rootDev { walk.skippedSomething = true; continue }
            guard (st.st_mode & S_IFMT) == S_IFDIR else { leaves.append(u); continue }   // 已经不是目录了：照常处理
            guard let inner = openDirectory(u.path, st, walk: &walk, report: &report) else { continue }
            opened.append((u.path, st))
            for e in inner {
                let child = Paths.join(u.path, e.name)
                if admits(e, at: child, walk: &walk) { pending.append(Unit(path: child, entry: e, depth: u.depth + 1)) }
            }
        }
        pending = []

        // 2. 分给几个线程
        struct Part {
            var report: RemovalReport
            var chmodded: [String: mode_t]
            var denied: [String]
            var skipped: Bool
        }
        var base = walk
        base.chmodded = [:]
        base.denied = []
        base.skippedSomething = false
        let template = base
        let units = leaves
        let count = units.count
        let next = Locked(0)
        let parts = Locked([Part]())
        // 一次领一小批：全是小文件时不至于每删一个就抢一次锁，又不会让某个线程独占一长串
        let batch = max(1, min(64, count / (max(1, threads) * 8)))
        if count > 0 {
            runWorkers(count: min(threads, count), name: "remover") { _ in
                let remover = Remover()
                var w = template
                var r = RemovalReport()
                while cancel?.isCancelled != true {
                    let range: Range<Int> = next.withLock { i in
                        let start = i
                        i = min(count, i + batch)
                        return start..<i
                    }
                    if range.isEmpty { break }
                    for u in units[range] {
                        if cancel?.isCancelled == true { break }
                        remover.removePermanently(path: u.path, isRoot: false, listed: u.entry, walk: &w, report: &r, cancel: cancel)
                    }
                }
                parts.withLock { $0.append(Part(report: r, chmodded: w.chmodded, denied: w.denied, skipped: w.skippedSomething)) }
            }
        }
        // 并回来的结果不能跟着“哪个线程先做完”变：数字相加本来就与顺序无关，失败的条目按路径排好
        var failures: [RemovalReport.Failure] = []
        var denied: [String] = []
        for p in parts.withLock({ $0 }) {
            report.freedBytes += p.report.freedBytes
            report.removedCount += p.report.removedCount
            failures += p.report.failures
            walk.chmodded.merge(p.chmodded) { old, _ in old }
            denied += p.denied
            if p.skipped { walk.skippedSomething = true }
        }
        report.failures += failures.sorted { ($0.path, $0.reason) < ($1.path, $1.reason) }
        walk.denied += denied.sorted()
        if cancel?.isCancelled == true { return }

        // 3. 摊开过的目录收尾：后摊开的更深，倒着来就是先里后外
        for d in opened.reversed() {
            closeDirectory(d.path, d.st, isRoot: false, walk: &walk, report: &report)
        }
    }

    private func unlinkWithRetry(_ path: String, flags: UInt32, walk: inout Walk) -> Bool {
        if unlink(path) == 0 { return true }
        var e = errno
        if e == ENOENT { return true }
        if e == EACCES || e == EPERM {
            if fixParentPermission(path, walk: &walk), unlink(path) == 0 { return true }
            if walk.allowUnlock && (flags & (UInt32(UF_IMMUTABLE) | UInt32(UF_APPEND))) != 0 {
                lchflags(path, flags & ~(UInt32(UF_IMMUTABLE) | UInt32(UF_APPEND)))
                if unlink(path) == 0 { return true }
            }
            e = errno
        }
        errno = e
        return false
    }

    /// 父目录属于当前用户、位于目标内部、但不可写时，临时补上写权限。
    private func fixParentPermission(_ path: String, walk: inout Walk) -> Bool {
        let parent = Paths.parent(path)
        guard walk.mayModify(parent) else { return false }
        var pst = stat()
        guard lstat(parent, &pst) == 0, pst.st_uid == uid else { return false }
        if (pst.st_mode & S_IWUSR) != 0 && (pst.st_mode & S_IXUSR) != 0 { return false }
        return widen(parent, mode: pst.st_mode, walk: &walk)
    }

    @discardableResult
    private func widen(_ dir: String, mode: mode_t, walk: inout Walk) -> Bool {
        if walk.chmodded[dir] == nil { walk.chmodded[dir] = mode & 0o7777 }
        return chmod(dir, (mode & 0o7777) | S_IRWXU) == 0
    }

    /// 仍然存在的目录恢复原来的权限（例如“清空内容”时保留的根目录）。
    private func restorePermissions(_ walk: Walk) {
        for (dir, mode) in walk.chmodded where Paths.exists(dir) {
            chmod(dir, mode)
        }
    }

    // MARK: - 移到废纸篓

    /// 与直接删除遵守同样的规则：排除路径在任何层级生效、时间过滤逐个文件判断、不跟随符号链接。
    private func trashTree(path: String, isRoot: Bool, walk: inout Walk,
                           report: inout RemovalReport, cancel: CancelToken?) {
        if cancel?.isCancelled == true { return }
        if !isRoot && walk.excluded.contains(path) { walk.skippedSomething = true; return }
        var st = stat()
        guard lstat(path, &st) == 0 else { return }
        if st.st_dev != walk.rootDev { walk.skippedSomething = true; return }
        let fmt = st.st_mode & S_IFMT
        let isDir = fmt == S_IFDIR

        if isDir {
            let hasExcludedInside = walk.excluded.contains { Paths.isDescendant($0, of: path) }
            if (isRoot && walk.contentsOnly) || hasExcludedInside || walk.cutoff != nil {
                // 不能整体移动，逐项处理（目录本身保留）
                for name in Paths.children(path) {
                    trashTree(path: Paths.join(path, name), isRoot: false, walk: &walk, report: &report, cancel: cancel)
                }
                return
            }
        } else {
            if isRoot && walk.contentsOnly { return }
            if fmt != S_IFREG && fmt != S_IFLNK { walk.skippedSomething = true; return }
            if let cutoff = walk.cutoff, Double(st.st_mtimespec.tv_sec) >= cutoff { return }
        }

        let size = isDir ? sizer.size(of: path).bytes : (fmt == S_IFREG ? Int64(st.st_blocks) * 512 : 0)
        do {
            try trashHandler(path)
            report.trashedBytes += size
            report.removedCount += 1
        } catch {
            let ns = error as NSError
            let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError)?.code ?? 0
            if ns.code == NSFileWriteNoPermissionError || posix == Int(EACCES) || posix == Int(EPERM) {
                report.permissionDenied.append(CleanTarget(path: path, mode: .item))
            }
            report.failures.append(.init(path: path, reason: ns.localizedDescription))
        }
    }

    // MARK: - 工具

    /// 去掉被其他失败路径包含的子路径；数量过多时合并到父目录（仍限制在目标之内）。
    static func collapse(_ paths: [String], within root: String) -> [String] {
        var set = Set(paths)
        var result = paths.filter { p in
            var cur = Paths.parent(p)
            while cur.count > root.count {
                if set.contains(cur) { return false }
                cur = Paths.parent(cur)
            }
            return true
        }
        if result.count > 300 {
            set = Set(result.map { p -> String in
                let parent = Paths.parent(p)
                return Paths.isDescendant(parent, of: root) ? parent : p
            })
            result = Array(set)
            result = result.filter { p in !result.contains { $0 != p && Paths.isDescendant(p, of: $0) } }
        }
        return Array(Set(result)).sorted()
    }

    /// 删到一半被用户叫停时写在结果里的原因
    public static var stoppedReason: String { L("已停止：这一项只删了一部分，剩下的还在原处") }

    public static func describe(errno e: Int32) -> String {
        switch e {
        case EACCES: return L("没有权限")
        case EPERM: return L("操作不被允许（可能受系统保护，或需要完全磁盘访问权限 / 管理员权限）")
        case EBUSY: return L("文件正在被使用")
        case EROFS: return L("只读卷")
        case ENOTEMPTY: return L("目录非空")
        case ENOENT: return L("文件不存在")
        default: return String(cString: strerror(e))
        }
    }
}
