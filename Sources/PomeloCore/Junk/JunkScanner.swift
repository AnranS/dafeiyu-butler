import Foundation

public final class JunkScanner: @unchecked Sendable {
    public struct Progress: Sendable {
        public var phase: String
        public var fraction: Double
        public var foundBytes: Int64
        public init(phase: String, fraction: Double, foundBytes: Int64) {
            self.phase = phase
            self.fraction = fraction
            self.foundBytes = foundBytes
        }
    }

    public struct Rule: Sendable {
        public let name: String
        let run: @Sendable (JunkContext) -> [JunkItem]
        public func runForTesting(_ ctx: JunkContext) -> [JunkItem] { run(ctx) }
    }

    /// 规则按优先级排列：越靠前越具体，先“认领”路径；后面的通用规则会自动排除已认领的子路径。
    public static let rules: [Rule] = [
        Rule(name: L("废纸篓"), run: SystemRules.trash),
        Rule(name: L("iOS 备份"), run: SystemRules.iosBackups),
        Rule(name: L("邮件附件"), run: SystemRules.mail),
        Rule(name: L("安装包"), run: SystemRules.installers),
        Rule(name: L("本地快照"), run: SystemRules.snapshots),
        Rule(name: L("聊天软件"), run: AppRules.chat),
        Rule(name: L("浏览器"), run: AppRules.browsers),
        Rule(name: L("开发工具"), run: DevRules.all),
        Rule(name: L("应用数据"), run: AppRules.appSupport),
        Rule(name: L("日志"), run: SystemRules.userLogs),
        Rule(name: L("系统日志"), run: SystemRules.systemLogs),
        Rule(name: L("临时文件"), run: SystemRules.temporary),
        Rule(name: L("应用缓存"), run: AppRules.genericCaches),
        Rule(name: L("沙盒应用缓存"), run: AppRules.containerCaches),
        Rule(name: L("应用组缓存"), run: AppRules.groupContainerCaches),
        Rule(name: L("命令行工具缓存"), run: AppRules.xdgCache),
    ]

    /// 不足这个大小的条目不展示（避免一堆几 KB 的小项干扰）
    public static let defaultMinimumSize: Int64 = 100_000

    let ctx: JunkContext

    public init(context: JunkContext) { self.ctx = context }

    public func scan(progress: @escaping @Sendable (Progress) -> Void, cancel: CancelToken) -> [JunkItem] {
        let rules = JunkScanner.rules
        // 1. 并行运行所有规则（部分规则需要调用 simctl / brew / docker，较慢）
        let collected = Locked([[JunkItem]](repeating: [], count: rules.count))
        let done = Counter()
        let ctx = self.ctx
        DispatchQueue.concurrentPerform(iterations: rules.count) { i in
            if cancel.isCancelled { return }
            let items = rules[i].run(ctx)
            collected.withLock { $0[i] = items }
            done.add(1)
            progress(Progress(phase: L("正在查找：\(rules[i].name)"), fraction: 0.3 * Double(done.value) / Double(rules.count), foundBytes: 0))
        }
        if cancel.isCancelled { return [] }

        // 2. 认领路径、合并同一应用的条目
        var items = JunkScanner.resolveClaims(collected.withLock { $0 }.flatMap { $0 }, ignored: ctx.ignoredPaths)

        // 3. 并行计算大小（目录级并行，单个超大目录也能用满多核）
        var refs: [(Int, Int)] = []
        var requests: [SizeRequest] = []
        for (i, item) in items.enumerated() {
            for (j, jt) in item.targets.enumerated() {
                refs.append((i, j))
                requests.append(SizeRequest(path: jt.target.path, excluded: Set(jt.target.excluded),
                                            cutoff: jt.target.cutoffDate?.timeIntervalSince1970))
            }
        }
        let commandBytes = items.reduce(Int64(0)) { $0 + $1.commandSizeEstimate }
        let sizes = ParallelSizer.sizes(requests, cancel: cancel) { bytes, fraction, dir in
            progress(Progress(phase: L("正在计算：\(Paths.display(dir))"), fraction: 0.3 + 0.7 * fraction,
                              foundBytes: bytes + commandBytes))
        }
        if cancel.isCancelled { return [] }
        for (k, (i, j)) in refs.enumerated() {
            items[i].targets[j].size = sizes[k].bytes
            items[i].targets[j].files = sizes[k].files
        }

        // 4. 汇总、过滤、排序
        var final: [JunkItem] = []
        for var item in items {
            item.targets = item.targets.filter { $0.size > 0 }.sorted { $0.size > $1.size }
            item.size = item.targets.reduce(0) { $0 + $1.size } + item.commandSizeEstimate
            item.fileCount = item.targets.reduce(0) { $0 + $1.files }
            if item.targets.isEmpty && item.commands.isEmpty { continue }
            if item.sizeKnown {
                let minimum = max(item.minimumSizeToShow, JunkScanner.defaultMinimumSize)
                if item.size < minimum { continue }
            }
            final.append(item)
        }
        final.sort { ($0.category.order, -$0.size) < ($1.category.order, -$1.size) }
        progress(Progress(phase: L("完成"), fraction: 1, foundBytes: final.reduce(0) { $0 + $1.size }))
        return final
    }

    /// 按优先级认领路径：被更早认领的路径包含的目标会被丢弃；包含更早认领路径的目标会把它们加入排除列表。
    /// 同一 groupKey 的条目合并为一个。
    static func resolveClaims(_ candidates: [JunkItem], ignored: [String]) -> [JunkItem] {
        var claimed = ClaimedPaths(ignored)
        var indexByKey: [String: Int] = [:]
        var output: [JunkItem] = []
        for var item in candidates {
            var kept: [JunkTarget] = []
            for jt in item.targets {
                var t = jt.target
                if claimed.covers(t.path) { continue }
                let inner = claimed.descendants(of: t.path)
                if !inner.isEmpty { t.excluded = Array(Set(t.excluded + inner)).sorted() }
                kept.append(JunkTarget(target: t))
                claimed.insert(t.path)
            }
            if kept.isEmpty && item.commands.isEmpty { continue }
            item.targets = kept
            // 只合并安全等级与删除方式都相同的条目：“谨慎”的内容不能被并入默认勾选的“可安全清理”条目
            let key = "\(item.groupKey)|\(item.safety.rawValue)|\(item.preferTrash)|\(item.selectedByDefault)"
            if let idx = indexByKey[key] {
                output[idx].targets += kept
                output[idx].commands += item.commands
                output[idx].commandSizeEstimate += item.commandSizeEstimate
                output[idx].bundleIDs = Array(Set(output[idx].bundleIDs + item.bundleIDs)).sorted()
                if output[idx].note == nil { output[idx].note = item.note }
            } else {
                if indexByKey.keys.contains(where: { $0.hasPrefix(item.groupKey + "|") }) {
                    item.id += "#\(item.safety.rawValue)"
                }
                indexByKey[key] = output.count
                output.append(item)
            }
        }
        return output
    }
}

/// 执行清理。
public final class JunkCleaner: @unchecked Sendable {
    public struct Progress: Sendable {
        public var title: String
        public var fraction: Double
        public var freedBytes: Int64
        public init(title: String, fraction: Double, freedBytes: Int64) {
            self.title = title
            self.fraction = fraction
            self.freedBytes = freedBytes
        }
    }

    public init() {}

    /// 先处理废纸篓：本次“移到废纸篓”的个人数据绝不能被同一次清理永久删除
    static func executionOrder(_ items: [JunkItem]) -> [JunkItem] {
        items.filter { $0.category == .trash } + items.filter { $0.category != .trash }
    }

    /// - Parameters:
    ///   - trashUserData: 个人数据类条目移到废纸篓
    ///   - allowAdmin: 遇到需要管理员权限的目标时弹出密码框
    public func clean(items: [JunkItem], trashUserData: Bool, allowAdmin: Bool,
                      progress: @escaping @Sendable (Progress) -> Void, cancel: CancelToken) -> RemovalReport {
        var report = RemovalReport()
        let remover = Remover()
        /// target：这条命令是为哪个目标生成的（清理命令没有目标）
        struct AdminJob { let command: [String]; let bytes: Int64; let method: RemovalMethod; let label: String; var target: CleanTarget? = nil }
        var adminJobs: [AdminJob] = []
        let ordered = JunkCleaner.executionOrder(items)
        let totalSteps = max(1, ordered.reduce(0) { $0 + $1.targets.count + $1.commands.count })
        var step = 0
        for item in ordered {
            if cancel.isCancelled { break }
            let method: RemovalMethod = (item.preferTrash && trashUserData) ? .trash : .permanent
            for jt in item.targets {
                if cancel.isCancelled { break }
                step += 1
                progress(Progress(title: item.title, fraction: Double(step) / Double(totalSteps),
                                  freedBytes: report.freedBytes))
                var r = remover.remove(jt.target, method: method, origin: .rule, cancel: cancel)
                if allowAdmin && !r.permissionDenied.isEmpty {
                    // 估算交给管理员的部分：扫描时大小减去本次已处理的部分
                    let handled = method == .trash ? r.trashedBytes : r.freedBytes
                    let remaining = max(0, jt.size - handled)
                    let share = remaining / Int64(max(1, r.permissionDenied.count))
                    var retried: [String] = []
                    for t in r.permissionDenied {
                        let cmds = AdminRunner.commands(for: t, method: method, origin: .rule)
                        if cmds.isEmpty { continue }   // 无法安全表达，保留为失败
                        retried.append(t.path)
                        for c in cmds { adminJobs.append(AdminJob(command: c, bytes: share, method: method, label: t.path, target: t)) }
                    }
                    // 交给管理员重试的路径先不算失败，结果以管理员命令为准
                    r.failures.removeAll { f in retried.contains { Paths.isSameOrDescendant(f.path, of: $0) } }
                    r.permissionDenied = []
                }
                report.merge(r)
            }
            for cmd in item.commands {
                if cancel.isCancelled { break }
                step += 1
                progress(Progress(title: item.title, fraction: Double(step) / Double(totalSteps),
                                  freedBytes: report.freedBytes))
                let share = item.commandSizeEstimate / Int64(max(1, item.commands.count))
                if cmd.needsAdmin {
                    if allowAdmin {
                        adminJobs.append(AdminJob(command: cmd.commandLine, bytes: share, method: .permanent, label: item.title))
                    }
                    continue
                }
                let r = Shell.run(cmd.executable, cmd.arguments, timeout: cmd.timeout)
                if r.ok {
                    report.freedBytes += share
                    report.commandOutputs.append(r.stdout)
                } else {
                    let msg = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                    report.failures.append(.init(path: cmd.commandLine.joined(separator: " "),
                                                 reason: msg.isEmpty ? L("命令执行失败") : String(msg.prefix(300))))
                }
            }
        }
        if !adminJobs.isEmpty && !cancel.isCancelled {
            // 这些命令是前面边清理边攒下来的，离检查路径已经过去了一阵子（清理本身可能要几分钟）。
            // 交给 root 之前逐个再核对一遍：路径还通得过安全检查、所在的目录还是当时那一个；对不上的不交出去，记为失败。
            // （密码框开着的那段时间由命令自己把关：root 进到目录之后会先核对目录的身份，见 AdminRunner.pin）
            adminJobs = adminJobs.filter { job in
                guard let target = job.target, !AdminRunner.stillValid(job.command, for: target, origin: .rule) else { return true }
                report.failures.append(.init(path: job.label, reason: L("清理过程中这个位置发生了变化，为安全起见已跳过")))
                return false
            }
        }
        if !adminJobs.isEmpty && !cancel.isCancelled {
            progress(Progress(title: L("等待管理员授权…"), fraction: 1, freedBytes: report.freedBytes))
            let outcome = AdminRunner.run(commands: adminJobs.map(\.command),
                                          prompt: L("大肥鱼管家需要管理员权限来清理系统级文件。"))
            if outcome.cancelled {
                report.failures.append(.init(path: L("管理员权限"), reason: L("已取消授权，需要管理员权限的项目未清理")))
            } else {
                // 只把成功的命令计入释放 / 移入废纸篓的空间
                for (i, job) in adminJobs.enumerated() {
                    if outcome.failedIndexes.contains(i) {
                        report.failures.append(.init(path: job.label, reason: L("管理员命令执行失败")))
                    } else if job.method == .trash {
                        report.trashedBytes += job.bytes
                    } else {
                        report.freedBytes += job.bytes
                    }
                }
            }
        }
        return report
    }
}

/// 已经认领的路径。认领时每个目标都要问两件事：它是不是在某个已认领路径之下、哪些已认领路径在它之下。
/// 逐个比较是平方级的（废纸篓里几千个零散文件时要比上千万次，每次还要拼一个字符串）；
/// 这里前一问沿着祖先逐级查集合，后一问在有序数组里二分，几千个目标也是瞬间。
/// 比较用的是统一成 NFC 的写法（同一个名字的两种 Unicode 写法算同一个路径，和 String.hasPrefix 的判断一致）
struct ClaimedPaths {
    private var keys: Set<String> = []
    /// 按 key 的 UTF-8 字节排序：同一前缀的路径一定连在一起
    private var sorted: [(key: String, path: String)] = []

    init(_ paths: [String]) {
        for p in paths { insert(p) }
    }

    /// 去掉末尾的斜杠（根目录除外）、统一成 NFC
    private static func key(_ p: String) -> String {
        var s = Substring(p)
        while s.count > 1 && s.hasSuffix("/") { s = s.dropLast() }
        return String(s).precomposedStringWithCanonicalMapping
    }

    mutating func insert(_ path: String) {
        let k = Self.key(path)
        guard keys.insert(k).inserted else { return }
        sorted.insert((k, path), at: lowerBound(k))
    }

    /// path 是否等于某个已认领的路径、或者在它之下
    func covers(_ path: String) -> Bool {
        var k = Self.key(path)
        while true {
            if keys.contains(k) { return true }
            guard k.count > 1, let slash = k.lastIndex(of: "/") else { return false }
            k = slash == k.startIndex ? "/" : String(k[..<slash])
        }
    }

    /// 已认领的路径里位于 path 之下的那些（不含它自己）
    func descendants(of path: String) -> [String] {
        let base = Self.key(path)
        let prefix = Array((base == "/" ? "/" : base + "/").utf8)
        var out: [String] = []
        var i = lowerBound(String(decoding: prefix, as: UTF8.self))
        while i < sorted.count, sorted[i].key.utf8.starts(with: prefix) {
            if sorted[i].key != base { out.append(sorted[i].path) }
            i += 1
        }
        return out
    }

    /// 有序数组里第一个不小于 k 的位置
    private func lowerBound(_ k: String) -> Int {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid].key.utf8.lexicographicallyPrecedes(k.utf8) { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
