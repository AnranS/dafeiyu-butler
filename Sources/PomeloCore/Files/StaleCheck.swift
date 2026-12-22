import Darwin
import Foundation

/// 扫描时记下的文件“指纹”：文件号 + 大小 + 修改时间（纳秒）。
///
/// 重复文件、相似照片、大文件、项目产物的扫描结果会一直留在内存里，用户可能隔了很久才点删除。
/// 这期间文件被改过、被换成了别的文件，再照着老结果删就会删错东西——最糟的是两份“重复文件”里
/// 打算留下的那份已经被改了或删了，剩下的唯一一份却被送进了废纸篓。
/// 所以删除前用它再对一遍（见 `StaleCheck`），对不上的一律不动。
public struct FileStamp: Hashable, Sendable {
    public let fileID: UInt64
    /// 文件的逻辑大小。目录里的东西随时在变，不比较大小，记 -1
    public let size: Int64
    public let modifiedSeconds: Int
    public let modifiedNanoseconds: Int
    public let isDirectory: Bool

    public init(fileID: UInt64, size: Int64, modifiedSeconds: Int, modifiedNanoseconds: Int, isDirectory: Bool) {
        self.fileID = fileID
        self.size = size
        self.modifiedSeconds = modifiedSeconds
        self.modifiedNanoseconds = modifiedNanoseconds
        self.isDirectory = isDirectory
    }

    init(_ st: stat) {
        let dir = (st.st_mode & S_IFMT) == S_IFDIR
        self.init(fileID: UInt64(st.st_ino), size: dir ? -1 : Int64(st.st_size),
                  modifiedSeconds: st.st_mtimespec.tv_sec, modifiedNanoseconds: st.st_mtimespec.tv_nsec,
                  isDirectory: dir)
    }

    /// 这个路径现在的样子（lstat，不跟随符号链接）。不存在或读不到返回 nil
    public static func current(_ path: String) -> FileStamp? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return FileStamp(st)
    }

    /// 已经打开的文件现在的样子。算哈希前后各取一次：两次一样，说明读到的就是这个指纹对应的内容
    public static func of(fd: Int32) -> FileStamp? {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        return FileStamp(st)
    }
}

#if !APP_STORE
/// 删除前核对：扫描结果还作不作数
public enum StaleCheck {
    public enum Verdict: Sendable, Equatable {
        case unchanged
        /// 还在，但不是扫描时的样子了（内容改过，或者这个位置换成了另一个文件）
        case changed
        case missing
    }

    public struct Entry: Hashable, Sendable {
        public let path: String
        public let stamp: FileStamp

        public init(path: String, stamp: FileStamp) {
            self.path = path
            self.stamp = stamp
        }
    }

    /// 一组内容相同（或相似）的文件：打算删掉的和打算留下的
    public struct Group: Sendable {
        public var remove: [Entry]
        public var keep: [Entry]

        public init(remove: [Entry], keep: [Entry]) {
            self.remove = remove
            self.keep = keep
        }
    }

    public struct Plan: Sendable {
        /// 核对过、可以照常删除的路径
        public var removable: [String] = []
        /// 这次不动的：路径 + 给用户看的原因（会列进结果里的“未能清理的项目”）
        public var skipped: [RemovalReport.Failure] = []
        /// 因为扫描结果过期而没动的个数（文件自己变了，或者同组里要留的那份出了问题；不含已经不存在的）
        public var staleCount = 0
        /// 扫描结果已经作废的路径：变了的、不在了的，包括成组时“打算留下”的那些。页面据此更新列表
        public var invalid: Set<String> = []

        public init() {}

        /// 分批核对时把后一批的结果并进来
        public mutating func merge(_ o: Plan) {
            removable += o.removable
            skipped += o.skipped
            staleCount += o.staleCount
            invalid.formUnion(o.invalid)
        }
    }

    public static var changedReason: String { L("扫描后被修改过，已跳过（重新扫描后再处理；文件一直在变的话，先退出正在用它的应用）") }
    public static var missingReason: String { L("文件不存在（可能已被移动或删除）") }
    public static var noSurvivorReason: String { L("同一组里打算留下的文件已被修改或删除，为了不删掉最后一份，已跳过") }

    public static func verdict(_ path: String, expected: FileStamp) -> Verdict {
        guard let now = FileStamp.current(path) else { return .missing }
        return now == expected ? .unchanged : .changed
    }

    /// 互不相干的条目（大文件）：没变的才删
    public static func plan(_ entries: [Entry]) -> Plan {
        var plan = Plan()
        for e in entries {
            switch verdict(e.path, expected: e.stamp) {
            case .unchanged:
                plan.removable.append(e.path)
            case .changed:
                plan.skipped.append(.init(path: e.path, reason: changedReason))
                plan.invalid.insert(e.path)
                plan.staleCount += 1
            case .missing:
                plan.skipped.append(.init(path: e.path, reason: missingReason))
                plan.invalid.insert(e.path)
            }
        }
        return plan
    }

    /// 成组的条目（重复文件、相似照片）：要删的没变，而且同一组里打算留下的至少有一份还在、也没变。
    /// 留下的那几份全都变了或没了，这一组就一个也不删
    public static func plan(groups: [Group]) -> Plan {
        var plan = Plan()
        for g in groups where !g.remove.isEmpty {
            var survivor = false
            for k in g.keep {
                if verdict(k.path, expected: k.stamp) == .unchanged { survivor = true } else { plan.invalid.insert(k.path) }
            }
            for r in g.remove {
                switch verdict(r.path, expected: r.stamp) {
                case .unchanged:
                    if survivor {
                        plan.removable.append(r.path)
                    } else {
                        plan.skipped.append(.init(path: r.path, reason: noSurvivorReason))
                        plan.staleCount += 1
                    }
                case .changed:
                    plan.skipped.append(.init(path: r.path, reason: changedReason))
                    plan.invalid.insert(r.path)
                    plan.staleCount += 1
                case .missing:
                    plan.skipped.append(.init(path: r.path, reason: missingReason))
                    plan.invalid.insert(r.path)
                }
            }
        }
        return plan
    }

    // MARK: 核对一步、删一步

    /// 一步：核对一个文件、一组重复文件或一个目录，返回其中现在可以删的
    public typealias Step = @Sendable () -> Plan

    public struct Outcome: Sendable {
        /// 删除结果；核对时跳过的条目已经并进 failures，结果页里能看到每一条的原因
        public var report = RemovalReport()
        /// 各步核对结果的合计
        public var plan = Plan()
        /// 现在确实不在了的路径（删掉的，加上核对时发现早就没了的）
        public var gone: Set<String> = []
        /// 中途被叫停，而且确实还有没做完的（没轮到的，或者删到一半的大目录）
        public var stopped = false
        /// 处理过的条目数（删了的 + 跳过的）
        public var handled = 0
    }

    /// 核对并删除。一步一步来：轮到这一步才核对（里面是 lstat），核对完马上删它，再轮到下一步。
    /// 所以拿来判断的是动手前一刻磁盘上的样子，不是用户点按钮时的，也不是这一批刚开始时的
    /// （一批删上几百个文件、几个很大的目录要好一会儿）。
    /// 在后台线程上调。`progress` 每处理完一个条目回调一次，参数是已经处理的个数
    public static func run(_ steps: [Step], method: RemovalMethod, cancel: CancelToken, remover: Remover = Remover(),
                           progress: (Int) -> Void = { _ in }) -> Outcome {
        var out = Outcome()
        eachStep: for step in steps {
            if cancel.isCancelled { out.stopped = true; break }
            let part = step()
            out.plan.merge(part)
            if !part.skipped.isEmpty {
                out.handled += part.skipped.count
                progress(out.handled)
            }
            for path in part.removable {
                // 叫停之后，这一步里核对过但还没删的也不删了
                if cancel.isCancelled { out.stopped = true; break eachStep }
                out.report.merge(remover.remove(CleanTarget(path: path), method: method, origin: .user, cancel: cancel))
                out.handled += 1
                if cancel.isCancelled, Paths.exists(path) { out.stopped = true }
                progress(out.handled)
            }
        }
        out.gone = Set(out.plan.removable).union(out.plan.invalid).filter { !Paths.exists($0) }
        out.report.failures.insert(contentsOf: out.plan.skipped, at: 0)
        return out
    }
}
#endif
