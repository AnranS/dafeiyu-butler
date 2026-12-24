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
        /// 只产出“执行一条命令”的条目，而且要等外部命令回话（模拟器、Docker）。这样的条目没有路径目标、不参与路径认领，
        /// 所以不用等它们：别的规则一跑完就先去算大小，它们回来了再并进结果（见 scan）
        let commandOnly: Bool
        let run: @Sendable (JunkContext) -> [JunkItem]

        init(name: String, commandOnly: Bool = false, run: @escaping @Sendable (JunkContext) -> [JunkItem]) {
            self.name = name
            self.commandOnly = commandOnly
            self.run = run
        }

        public func runForTesting(_ ctx: JunkContext) -> [JunkItem] { run(ctx) }
    }

    /// 规则按优先级排列：越靠前越具体，先“认领”路径；后面的通用规则会自动排除已认领的子路径。
    ///
    /// “开发工具”原来是一条规则，里面依次问 xcode-select、simctl（两次）、docker，一个等完再问下一个，
    /// 别的十几条规则早就跑完了也得等它。现在拆成几条、位置和先后都不变（结果按下标存放，认领的优先级和以前一样），
    /// 几条外部命令就能同时等
    public static let rules: [Rule] = [
        Rule(name: L("废纸篓")) { SystemRules.trash($0) },
        Rule(name: L("iOS 备份")) { SystemRules.iosBackups($0) },
        Rule(name: L("邮件附件")) { SystemRules.mail($0) },
        Rule(name: L("安装包")) { SystemRules.installers($0) },
        Rule(name: L("本地快照")) { SystemRules.snapshots($0) },
        Rule(name: L("聊天软件")) { AppRules.chat($0) },
        Rule(name: L("浏览器")) { AppRules.browsers($0) },
    ] + DevRules.parts.map { Rule(name: L("开发工具"), commandOnly: $0.commandOnly, run: $0.run) } + [
        Rule(name: L("应用数据")) { AppRules.appSupport($0) },
        Rule(name: L("日志")) { SystemRules.userLogs($0) },
        Rule(name: L("系统日志")) { SystemRules.systemLogs($0) },
        Rule(name: L("临时文件")) { SystemRules.temporary($0) },
        Rule(name: L("应用缓存")) { AppRules.genericCaches($0) },
        Rule(name: L("沙盒应用缓存")) { AppRules.containerCaches($0) },
        Rule(name: L("应用组缓存")) { AppRules.groupContainerCaches($0) },
        Rule(name: L("命令行工具缓存")) { AppRules.xdgCache($0) },
    ]

    /// 不足这个大小的条目不展示（避免一堆几 KB 的小项干扰）
    public static let defaultMinimumSize: Int64 = 100_000

    let ctx: JunkContext
    let rules: [Rule]

    public init(context: JunkContext) {
        self.ctx = context
        self.rules = JunkScanner.rules
    }

    /// 测试用：换一套规则
    init(context: JunkContext, rules: [Rule]) {
        self.ctx = context
        self.rules = rules
    }

    public func scan(progress: @escaping @Sendable (Progress) -> Void, cancel: CancelToken) -> [JunkItem] {
        let rules = self.rules
        // 1. 并行运行所有规则。要等外部命令的那几条（simctl / docker）另外跑，不让别的规则和后面的算大小等它们
        let collected = Locked([[JunkItem]](repeating: [], count: rules.count))
        let ctx = self.ctx
        let slow = rules.indices.filter { rules[$0].commandOnly }
        let fast = rules.indices.filter { !rules[$0].commandOnly }
        let slowDone = DispatchGroup()
        for i in slow {
            DispatchQueue.global(qos: .userInitiated).async(group: slowDone) {
                if cancel.isCancelled { return }
                let items = rules[i].run(ctx)
                collected.withLock { $0[i] = items }
            }
        }
        let done = Counter()
        DispatchQueue.concurrentPerform(iterations: fast.count) { n in
            if cancel.isCancelled { return }
            let i = fast[n]
            let items = rules[i].run(ctx)
            collected.withLock { $0[i] = items }
            done.add(1)
            progress(Progress(phase: L("正在查找：\(rules[i].name)"), fraction: 0.3 * Double(done.value) / Double(max(1, fast.count)), foundBytes: 0))
        }
        if cancel.isCancelled { return [] }

        // 2. 认领路径、合并同一应用的条目。先按已经回来的规则做一遍，用来算大小：
        //    还没回来的那几条只有命令、没有路径，不影响谁认领了哪个路径
        let early = JunkScanner.resolveClaims(collected.withLock { $0 }.flatMap { $0 }, ignored: ctx.ignoredPaths)

        // 3. 并行计算大小（目录级并行，单个超大目录也能用满多核）
        var sizeOf: [CleanTarget: SizeResult] = [:]
        var commandBytes = early.reduce(Int64(0)) { $0 + $1.commandSizeEstimate }
        func measure(_ targets: [CleanTarget], fraction: @escaping @Sendable (Double) -> Double) {
            guard !targets.isEmpty else { return }
            let requests = targets.map {
                SizeRequest(path: $0.path, excluded: Set($0.excluded), cutoff: $0.cutoffDate?.timeIntervalSince1970)
            }
            let known = commandBytes
            let sizes = ParallelSizer.sizes(requests, cancel: cancel) { bytes, f, dir in
                progress(Progress(phase: L("正在计算：\(Paths.display(dir))"), fraction: fraction(f), foundBytes: bytes + known))
            }
            for (t, size) in zip(targets, sizes) { sizeOf[t] = size }
        }
        measure(early.flatMap { $0.targets.map(\.target) }) { 0.3 + 0.7 * $0 }
        if cancel.isCancelled { return [] }

        // 等外部命令的那几条回来（一般早就回来了；它们各自有超时）。等的时候也能取消
        while slowDone.wait(timeout: .now() + 0.05) == .timedOut {
            if cancel.isCancelled { return [] }
        }
        var items = slow.isEmpty ? early : JunkScanner.resolveClaims(collected.withLock { $0 }.flatMap { $0 }, ignored: ctx.ignoredPaths)
        // 万一“只有命令”的规则带回了路径目标（认领结果就可能和上面那一遍不一样）：没量过的目标补量一次
        let unmeasured = items.flatMap { $0.targets.map(\.target) }.filter { sizeOf[$0] == nil }
        if !unmeasured.isEmpty {
            commandBytes = items.reduce(Int64(0)) { $0 + $1.commandSizeEstimate }
            measure(unmeasured) { _ in 0.99 }
            if cancel.isCancelled { return [] }
        }
        for i in items.indices {
            for j in items[i].targets.indices {
                let size = sizeOf[items[i].targets[j].target] ?? SizeResult()
                items[i].targets[j].size = size.bytes
                items[i].targets[j].files = size.files
            }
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
///
/// 路径目标分给几个线程同时删（各用各的 Remover），规矩是：
/// - 废纸篓类别先整个做完，才轮到别的：本次“移到废纸篓”的个人数据绝不能被同一次清理永久删除；
/// - 互为上下级（或者就是同一个路径）的目标排在同一条队里，按清单原来的先后一个个来，绝不同时动；
/// - “移到废纸篓”的目标全排在一条队里；
/// - 文件数很多的大目录一个个来，每个内部再分给几个线程（Remover 的 fanOut）；
/// - 命令还是一条一条执行，排在同一阶段的文件之后；
/// - 结果按清单原来的顺序并起来，和哪个线程先做完无关；
/// - 每个目标动手前的检查（PathSafety、不跟符号链接、不跨设备、排除路径、按时间过滤）都在 Remover 里，一条没少。
public final class JunkCleaner: @unchecked Sendable {
    public struct Progress: Sendable {
        /// 最近开始处理的那一项（同时在做几项时也只有一个标题）
        public var title: String
        public var fraction: Double
        public var freedBytes: Int64
        /// 已经开始处理的条目数
        public var itemsStarted: Int
        public init(title: String, fraction: Double, freedBytes: Int64, itemsStarted: Int = 0) {
            self.title = title
            self.fraction = fraction
            self.freedBytes = freedBytes
            self.itemsStarted = itemsStarted
        }
    }

    /// 同时删的线程数。删文件主要耗在文件系统里，线程多了也是在里面排队，所以只开到 4 个（保守的取值，还没有拿大目录实测过）
    public static var defaultWorkers: Int { min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2)) }
    /// 扫描时数到的文件不少于这个数的目标算“大目录”
    static let fanOutThreshold = 20_000

    let workers: Int
    let trashHandler: (@Sendable (String) throws -> Void)?

    /// - Parameters:
    ///   - workers: 同时删的线程数，1 = 和以前一样从头到尾一个线程
    ///   - trashHandler: “移到废纸篓”的实现（测试时换掉，避免动到真实的废纸篓）
    public init(workers: Int = JunkCleaner.defaultWorkers, trashHandler: (@Sendable (String) throws -> Void)? = nil) {
        self.workers = max(1, workers)
        self.trashHandler = trashHandler
    }

    /// 先处理废纸篓：本次“移到废纸篓”的个人数据绝不能被同一次清理永久删除
    static func executionOrder(_ items: [JunkItem]) -> [JunkItem] {
        items.filter { $0.category == .trash } + items.filter { $0.category != .trash }
    }

    // MARK: 相关应用没退掉

    /// “退出并清理”时有应用没退掉（弹着“要不要保存”的对话框、或者干脆不理）：它的条目这次不清，免得清掉正在用的数据。
    /// - Parameters:
    ///   - stillRunning: 请求退出之后还在运行的应用（RunningApps.quit 的返回值）
    ///   - names: bundle id → 显示名，写在结果里给人看；没有就用 bundle id
    /// - Returns: clean 是可以照常清的；skipped 是这次不清的；report 里每个跳过的条目一行说明，
    ///   并在 skippedForRunningApps 里按应用汇总（一个条目关联好几个没退掉的应用时，算在排在最前的那个头上）
    public static func holdBack(_ items: [JunkItem], stillRunning: [String],
                                names: [String: String] = [:]) -> (clean: [JunkItem], skipped: [JunkItem], report: RemovalReport) {
        var report = RemovalReport()
        guard !stillRunning.isEmpty else { return (items, [], report) }
        let running = Set(stillRunning)
        var clean: [JunkItem] = [], skipped: [JunkItem] = []
        for item in items {
            guard let bid = item.bundleIDs.first(where: running.contains) else {
                clean.append(item)
                continue
            }
            skipped.append(item)
            let name = names[bid] ?? bid
            report.failures.append(.init(path: item.title, reason: L("“\(name)”没有退出，这一项没有清理")))
            var one = RemovalReport()
            one.skippedForRunningApps = [.init(bundleID: bid, items: 1, bytes: item.size)]
            report.merge(one)
        }
        return (clean, skipped, report)
    }

    // MARK: 清理

    /// target：这条命令是为哪个目标生成的（清理命令没有目标）
    private struct AdminJob {
        let command: [String]
        let bytes: Int64
        let method: RemovalMethod
        let label: String
        var target: CleanTarget? = nil
    }

    /// 一步：一个路径目标，或者一条命令
    private struct Job {
        /// 在整份清单里排第几（结果按它并回去）
        let index: Int
        /// 属于第几个条目
        let item: Int
        let title: String
        let method: RemovalMethod
        var target: JunkTarget? = nil
        var command: CommandSpec? = nil
        /// 命令：估计能腾出多少
        var share: Int64 = 0
    }

    private struct Outcome {
        var report = RemovalReport()
        var admin: [AdminJob] = []
    }

    /// 几个线程共用的记录：每一步的结果、进度。进度在锁里算、在锁里报，所以一次只报一个、只增不减
    private final class Ledger: @unchecked Sendable {
        private let lock = NSLock()
        private var outcomes: [Outcome?]
        private var itemSeen: [Bool]
        private var started = 0, finished = 0, itemsStarted = 0
        private var freed: Int64 = 0
        private var title = ""
        private var lastEmit: TimeInterval = 0
        private let total: Int
        private let progress: @Sendable (Progress) -> Void

        init(jobs: Int, items: Int, progress: @escaping @Sendable (Progress) -> Void) {
            outcomes = Array(repeating: nil, count: jobs)
            itemSeen = Array(repeating: false, count: items)
            total = max(1, jobs)
            self.progress = progress
        }

        func begin(_ job: Job) {
            lock.lock(); defer { lock.unlock() }
            started += 1
            title = job.title
            var newItem = false
            if !itemSeen[job.item] {
                itemSeen[job.item] = true
                itemsStarted += 1
                newItem = true
            }
            // 新的一项开始一定报（“处理到第几项”靠它）；同一项里几千个小目标就不必每个都报
            emit(force: newItem)
        }

        func end(_ job: Job, _ outcome: Outcome) {
            lock.lock(); defer { lock.unlock() }
            outcomes[job.index] = outcome
            finished += 1
            freed += outcome.report.freedBytes
            emit(force: false)
        }

        /// 一个阶段做完：把最新的数字报出去
        func flush() {
            lock.lock(); defer { lock.unlock() }
            if started > 0 { emit(force: true) }
        }

        func announce(_ text: String) {
            lock.lock(); defer { lock.unlock() }
            title = text
            progress(Progress(title: text, fraction: 1, freedBytes: freed, itemsStarted: itemsStarted))
        }

        private func emit(force: Bool) {
            let now = ProcessInfo.processInfo.systemUptime
            guard force || now - lastEmit >= 0.03 else { return }
            lastEmit = now
            // 一步算两下：开始算一下，做完再算一下
            progress(Progress(title: title, fraction: Double(started + finished) / Double(2 * total),
                              freedBytes: freed, itemsStarted: itemsStarted))
        }

        /// 按清单的顺序排好的结果（没轮到的那些步没有结果）
        func results() -> [Outcome] {
            lock.lock(); defer { lock.unlock() }
            return outcomes.compactMap { $0 }
        }
    }

    /// - Parameters:
    ///   - trashUserData: 个人数据类条目移到废纸篓
    ///   - allowAdmin: 遇到需要管理员权限的目标时弹出密码框
    public func clean(items: [JunkItem], trashUserData: Bool, allowAdmin: Bool,
                      progress: @escaping @Sendable (Progress) -> Void, cancel: CancelToken) -> RemovalReport {
        let ordered = JunkCleaner.executionOrder(items)
        // 清单：每个条目先是它的目标、再是它的命令，和以前一个个做时的先后一样
        var jobs: [Job] = []
        for (i, item) in ordered.enumerated() {
            let method: RemovalMethod = (item.preferTrash && trashUserData) ? .trash : .permanent
            for jt in item.targets {
                jobs.append(Job(index: jobs.count, item: i, title: item.title, method: method, target: jt))
            }
            let share = item.commandSizeEstimate / Int64(max(1, item.commands.count))
            for cmd in item.commands {
                jobs.append(Job(index: jobs.count, item: i, title: item.title, method: .permanent, command: cmd, share: share))
            }
        }
        let ledger = Ledger(jobs: jobs.count, items: ordered.count, progress: progress)

        // 两个阶段：废纸篓类别整个做完，才轮到别的
        let stages = [jobs.filter { ordered[$0.item].category == .trash },
                      jobs.filter { ordered[$0.item].category != .trash }]
        for stage in stages where !stage.isEmpty {
            if cancel.isCancelled { break }
            removeFiles(stage.filter { $0.target != nil }, ledger: ledger, allowAdmin: allowAdmin, cancel: cancel)
            // 命令：一条一条来，排在这一阶段的文件之后
            let remover = Remover(trashHandler: trashHandler)
            for job in stage where job.command != nil {
                if cancel.isCancelled { break }
                perform(job, remover: remover, fanOut: 1, ledger: ledger, allowAdmin: allowAdmin, cancel: cancel)
            }
            ledger.flush()
        }

        // 并结果：按清单的顺序
        var report = RemovalReport()
        var adminJobs: [AdminJob] = []
        for outcome in ledger.results() {
            report.merge(outcome.report)
            adminJobs += outcome.admin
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
            ledger.announce(L("等待管理员授权…"))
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

    /// 一个阶段里的路径目标：小的几条队同时做，大目录一个个来、每个内部再分线程
    private func removeFiles(_ jobs: [Job], ledger: Ledger, allowAdmin: Bool, cancel: CancelToken) {
        guard !jobs.isEmpty else { return }
        let lanes = JunkCleaner.lanes(paths: jobs.map { $0.target?.target.path ?? "" }, trash: jobs.map { $0.method == .trash })
            .map { $0.map { jobs[$0] } }
        func isBig(_ job: Job) -> Bool {
            workers > 1 && job.method == .permanent && (job.target?.files ?? 0) >= JunkCleaner.fanOutThreshold
        }
        let big = lanes.filter { $0.contains(where: isBig) }
        let small = lanes.filter { !$0.contains(where: isBig) }

        if !small.isEmpty {
            let next = Locked(0)
            let handler = trashHandler
            let body: @Sendable (Int) -> Void = { _ in
                let remover = Remover(trashHandler: handler)
                while !cancel.isCancelled {
                    let i: Int = next.withLock { n in
                        n += 1
                        return n - 1
                    }
                    guard i < small.count else { break }
                    for job in small[i] {
                        if cancel.isCancelled { break }
                        self.perform(job, remover: remover, fanOut: 1, ledger: ledger, allowAdmin: allowAdmin, cancel: cancel)
                    }
                }
            }
            let threads = min(workers, small.count)
            if threads <= 1 { body(0) } else { runWorkers(count: threads, name: "junk-clean", body) }
        }

        let remover = Remover(trashHandler: trashHandler)
        for lane in big {
            for job in lane {
                if cancel.isCancelled { return }
                perform(job, remover: remover, fanOut: isBig(job) ? workers : 1, ledger: ledger, allowAdmin: allowAdmin, cancel: cancel)
            }
        }
    }

    /// 做一步，把结果记到 ledger 里
    private func perform(_ job: Job, remover: Remover, fanOut: Int, ledger: Ledger, allowAdmin: Bool, cancel: CancelToken) {
        ledger.begin(job)
        var out = Outcome()
        if let jt = job.target {
            var r = remover.remove(jt.target, method: job.method, origin: .rule, cancel: cancel, fanOut: fanOut)
            if allowAdmin && !r.permissionDenied.isEmpty {
                // 估算交给管理员的部分：扫描时大小减去本次已处理的部分
                let handled = job.method == .trash ? r.trashedBytes : r.freedBytes
                let remaining = max(0, jt.size - handled)
                let share = remaining / Int64(max(1, r.permissionDenied.count))
                var retried: [String] = []
                for t in r.permissionDenied {
                    let cmds = AdminRunner.commands(for: t, method: job.method, origin: .rule)
                    if cmds.isEmpty { continue }   // 无法安全表达，保留为失败
                    retried.append(t.path)
                    for c in cmds {
                        out.admin.append(AdminJob(command: c, bytes: share, method: job.method, label: t.path, target: t))
                    }
                }
                // 交给管理员重试的路径先不算失败，结果以管理员命令为准
                r.failures.removeAll { f in retried.contains { Paths.isSameOrDescendant(f.path, of: $0) } }
                r.permissionDenied = []
            }
            out.report = r
        } else if let cmd = job.command {
            if cmd.needsAdmin {
                if allowAdmin {
                    out.admin.append(AdminJob(command: cmd.commandLine, bytes: job.share, method: .permanent, label: job.title))
                }
            } else {
                let r = Shell.run(cmd.executable, cmd.arguments, timeout: cmd.timeout)
                if r.ok {
                    out.report.freedBytes += job.share
                    out.report.commandOutputs.append(r.stdout)
                } else {
                    let msg = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
                    out.report.failures.append(.init(path: cmd.commandLine.joined(separator: " "),
                                                     reason: msg.isEmpty ? L("命令执行失败") : String(msg.prefix(300))))
                }
            }
        }
        ledger.end(job, out)
    }

    // MARK: 分队

    /// 把一批目标分成几条队：互为上下级（或同一个路径）的在同一条队里，“移到废纸篓”的全在一条队里。
    /// 每条队里按清单原来的先后排，队按各自第一项的先后排；队与队之间碰不到同一个文件，可以同时做。
    /// - Returns: 每条队里是 paths 的下标
    static func lanes(paths: [String], trash: [Bool]) -> [[Int]] {
        let n = paths.count
        guard n > 0 else { return [] }
        var realParents: [String: String] = [:]
        let keys = paths.map { Array(conflictKey($0, realParents: &realParents).utf8) }
        var leader = Array(0..<n)
        func find(_ x: Int) -> Int {
            var x = x
            while leader[x] != x {
                leader[x] = leader[leader[x]]
                x = leader[x]
            }
            return x
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a), rb = find(b)
            if ra != rb { leader[max(ra, rb)] = min(ra, rb) }
        }
        var firstTrash: Int?
        for i in 0..<n where trash[i] {
            if let f = firstTrash { union(f, i) } else { firstTrash = i }
        }
        // 按字节排序之后，上级一定排在它的下级前面，而且它的下级全都紧跟着它；
        // 栈里是“还没走出去”的那几级上级，和栈顶并在一起就等于和所有上级并在一起
        let order = (0..<n).sorted { keys[$0].lexicographicallyPrecedes(keys[$1]) }
        var open: [Int] = []
        for i in order {
            while let top = open.last, !keys[i].starts(with: keys[top]) { open.removeLast() }
            if let top = open.last { union(top, i) }
            open.append(i)
        }
        var lanes: [Int: [Int]] = [:]
        for i in 0..<n { lanes[find(i), default: []].append(i) }
        return lanes.values.sorted { $0[0] < $1[0] }
    }

    /// 判断“是不是同一个地方 / 上下级”用的写法：上级目录按实际位置算（/tmp 就是 /private/tmp），
    /// 大小写、Unicode 写法不同也算同一个（宁可多排队，不可同时动同一个目录），末尾带斜杠（按整级比较）
    static func conflictKey(_ path: String, realParents: inout [String: String]) -> String {
        var p = Substring(path)
        while p.count > 1 && p.hasSuffix("/") { p = p.dropLast() }
        let trimmed = String(p)
        guard trimmed != "/" else { return "/" }
        let parent = Paths.parent(trimmed)
        let real: String
        if let known = realParents[parent] {
            real = known
        } else {
            real = Paths.canonical(Paths.realpath(parent) ?? parent)
            realParents[parent] = real
        }
        return (Paths.join(real, Paths.name(trimmed)).precomposedStringWithCanonicalMapping.lowercased()) + "/"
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
