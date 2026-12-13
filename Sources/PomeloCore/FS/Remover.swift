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

    public init() {}

    public mutating func merge(_ o: RemovalReport) {
        freedBytes += o.freedBytes
        trashedBytes += o.trashedBytes
        removedCount += o.removedCount
        failures += o.failures
        permissionDenied += o.permissionDenied
        commandOutputs += o.commandOutputs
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

    public func remove(_ target: CleanTarget, method: RemovalMethod, origin: PathSafety.Origin,
                       cancel: CancelToken? = nil) -> RemovalReport {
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
            removePermanently(path: target.path, isRoot: true, walk: &walk, report: &report, cancel: cancel)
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
                report.failures.append(.init(path: target.path, reason: L("未能完全删除（其中有正在使用的特殊文件或挂载点）")))
            }
        case .trash:
            trashTree(path: target.path, isRoot: true, walk: &walk, report: &report, cancel: cancel)
        }
        return report
    }

    // MARK: - 直接删除

    private func removePermanently(path: String, isRoot: Bool, walk: inout Walk,
                                   report: inout RemovalReport, cancel: CancelToken?) {
        if cancel?.isCancelled == true { return }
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
            let freed: Int64 = (fmt == S_IFREG && st.st_nlink <= 1) ? Int64(st.st_blocks) * 512 : 0
            if unlinkWithRetry(path, flags: st.st_flags, walk: &walk) {
                report.freedBytes += freed
                report.removedCount += 1
            } else {
                let e = errno
                if e == EACCES || e == EPERM { walk.denied.append(path) }
                report.failures.append(.init(path: path, reason: Remover.describe(errno: e)))
            }
            return
        }

        // 目录：先收集子项，再逐个删除（遍历中修改目录是未定义行为）
        var children: [(String, Bool)] = []
        var err = reader.forEach(path) { children.append(($0.name, $0.isMountPoint)) }
        if (err == EACCES || err == EPERM) && st.st_uid == uid && walk.mayModify(path) {
            widen(path, mode: st.st_mode, walk: &walk)
            children.removeAll()
            err = reader.forEach(path) { children.append(($0.name, $0.isMountPoint)) }
        }
        if err != 0 && err != ENOENT {
            if err == EACCES || err == EPERM { walk.denied.append(path) }
            report.failures.append(.init(path: path, reason: Remover.describe(errno: err)))
            return
        }
        if (st.st_mode & S_IWUSR) == 0 && st.st_uid == uid && walk.mayModify(path) {
            // 只读目录（如 Go module cache）需要先加写权限才能删除其中的文件
            widen(path, mode: st.st_mode, walk: &walk)
        }
        if walk.allowUnlock && (st.st_flags & (UInt32(UF_IMMUTABLE) | UInt32(UF_APPEND))) != 0 {
            lchflags(path, st.st_flags & ~(UInt32(UF_IMMUTABLE) | UInt32(UF_APPEND)))
        }

        for (name, isMount) in children {
            if cancel?.isCancelled == true { return }
            if isMount { walk.skippedSomething = true; continue }   // 永远不跨越挂载点
            let child = Paths.join(path, name)
            if walk.excluded.contains(child) { walk.skippedSomething = true; continue }
            removePermanently(path: child, isRoot: false, walk: &walk, report: &report, cancel: cancel)
        }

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
