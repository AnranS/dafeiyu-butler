import AppKit
import Foundation
import Observation
import PomeloCore
import UserNotifications

/// 看板上方的筛选
enum TaskFilter: Hashable {
    case all, today, overdue, week
    case tag(String)
}

/// 编辑框里正在改的那个任务（original 为 nil 是新建）
struct TaskEditorState: Identifiable {
    let id = UUID()
    let original: TaskItem?
    var draft: TaskItem
    var isNew: Bool { original == nil }
}

/// “任务”页：看板、编辑框、提醒。
/// 任务存在一个 JSON 文件里，命令行和 MCP 服务器（AI 工具）也会改它：盯着文件夹（系统通知，不轮询），
/// 别的进程一改，看板马上跟着变；每次变了都重新对一遍排着的提醒通知。
/// 自己的改动先改在界面上（不用等文件），再交给后台队列加锁写进文件，写完拿文件里最新的整份回来
@MainActor
@Observable
final class TaskBoardModel {
    @ObservationIgnored unowned let app: AppModel

    private(set) var board = TaskBoard()
    private(set) var loaded = false
    var search = ""
    var filter: TaskFilter = .all
    /// 已完成那一列显示 7 天以前完成的
    var showOlderDone = false
    var editor: TaskEditorState?
    /// “交给 AI…”的框（见 AgentHandoffSheet.swift）
    var handoff: AgentHandoffModel?
    /// 交给 AI 的任务：worktree 里改了多少、合没合并（打开编辑框、点“刷新”时才查，不轮询）
    var agentStatus: [String: AgentRunStatus] = [:]
    /// 等确认的“合并后清理”
    var agentCleanup: AgentCleanupRequest?
    var notice: String?
    var noticeIsFailure = false
    /// 截止的颜色按它算：打开页面、看板变了、换日的时候更新，页面开着时每分钟更新一次
    private(set) var now = Date()

    @ObservationIgnored private let store = TaskStore()
    @ObservationIgnored private let queue = DispatchQueue(label: "app.dafeiyu.tasks", qos: .userInitiated)
    @ObservationIgnored private var watcher: TaskFolderWatcher?
    /// 还没写完的改动：这期间文件夹的通知读到的可能是改之前的，先不拿来覆盖界面
    @ObservationIgnored private var pendingWrites = 0
    @ObservationIgnored private var started = false
    /// 调试截图用的示例数据：不读也不写任务文件，不排通知
    @ObservationIgnored private var sample = false
    @ObservationIgnored private var reminderWork: DispatchWorkItem?
    @ObservationIgnored private var minuteTimer: Timer?
    @ObservationIgnored private var dayObserver: NSObjectProtocol?

    init(app: AppModel) { self.app = app }

    var calendar: Calendar { Calendar.current }
    /// 示例数据（截图）：不跑 git、不开终端
    var isSample: Bool { sample }

    // MARK: 启动、读取

    /// App 启动时：读一遍、开始盯着文件夹、对一遍提醒（看板没打开过也要：AI 工具新建的任务到点要提醒）
    func start() {
        guard !started, !sample else { return }
        started = true
        let w = TaskFolderWatcher(directory: store.directory, queue: queue) { [weak self] in
            let snap = self?.store.load()
            DispatchQueue.main.async { MainActor.assumeIsolated { if let snap { self?.loadedFromDisk(snap, fromWatcher: true) } } }
        }
        watcher = w
        w.start()
        // 换日：截止的颜色、每日摘要（排着的是接下来 7 天的）
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.now = Date()
                self?.scheduleReminders()
            }
        }
        reload()
    }

    func reload() {
        guard !sample else { return }
        let store = store
        queue.async { [weak self] in
            let snap = store.load()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.loadedFromDisk(snap, fromWatcher: false) } }
        }
    }

    private func loadedFromDisk(_ snap: TaskStore.Snapshot, fromWatcher: Bool) {
        // 自己还有没写完的改动：等它写完（写完会带回最新的整份）
        if fromWatcher && pendingWrites > 0 { return }
        apply(snap)
    }

    private func apply(_ snap: TaskStore.Snapshot) {
        let first = !loaded
        loaded = true
        if let moved = snap.quarantined {
            showNotice(L("任务文件读不出来，已经另存为 \(Paths.display(moved))，这次先从空的开始"), failure: true)
        }
        // 第一次读完也要对一遍提醒：App 没开的时候任务可能被删了、做完了，系统里还排着它们的通知
        guard snap.board != board || first else { return }
        if snap.board != board { board = snap.board }
        now = Date()
        // 编辑框开着时任务被别处删了：框还开着，保存时当成新建
        scheduleReminders()
    }

    /// 页面看得见 / 看不见
    func visibilityChanged(_ visible: Bool) {
        minuteTimer?.invalidate()
        minuteTimer = nil
        guard visible else { return }
        now = Date()
        if !started && !sample { start() }
        // 只在页面看得见时每分钟更新一次“现在”（到点的截止变红）；看不见就停
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.now = Date() }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        minuteTimer = t
    }

    // MARK: 改

    /// 改看板：先改界面上的这份，再在后台加锁写进文件；写完用文件里最新的整份（含别的进程同时做的改动）
    private func change(_ edit: @escaping @Sendable (inout TaskBoard) throws -> Void) {
        var local = board
        do {
            try edit(&local)
        } catch {
            showNotice((error as? TaskError)?.description ?? error.localizedDescription, failure: true)
            return
        }
        if local != board { board = local }
        guard !sample else { return }
        pendingWrites += 1
        let store = store
        queue.async { [weak self] in
            let outcome = Result { try store.mutate { try edit(&$0) }.snapshot }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingWrites -= 1
                    switch outcome {
                    case .success(let snap):
                        if self.pendingWrites == 0 { self.apply(snap) }
                    case .failure(let e):
                        self.showNotice(L("没能写进任务文件：\(e.localizedDescription)"), failure: true)
                        if self.pendingWrites == 0 { self.reload() }
                    }
                }
            }
        }
    }

    func showNotice(_ text: String, failure: Bool = false) {
        notice = text
        noticeIsFailure = failure
    }

    func newTask(status: TaskStatus = .todo) {
        var t = TaskItem(id: board.newTaskID(), title: "", now: Date(), source: .app)
        t.status = status
        // 筛着某个标签时新建的任务带上它
        if case .tag(let tag) = filter { t.tags = [tag] }
        if filter == .today { t.due = TaskDates.due(Date(), time: false, calendar: calendar) }
        editor = TaskEditorState(original: nil, draft: t)
    }

    func edit(_ task: TaskItem) {
        editor = TaskEditorState(original: task, draft: board.task(task.id) ?? task)
    }

    /// 打开某个任务（通知、dafeiyu://tasks?id=…）
    func open(id: String) {
        guard let t = board.task(id) else {
            // 还没读进来（刚启动）：读完再开
            if !loaded {
                let store = store
                queue.async { [weak self] in
                    let snap = store.load()
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.apply(snap)
                            if let t = self?.board.task(id) { self?.edit(t) }
                        }
                    }
                }
            }
            return
        }
        edit(t)
    }

    func save(_ state: TaskEditorState) {
        var draft = state.draft
        draft.title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.title.isEmpty else { return }
        let original = state.original
        let now = Date()
        let edited = draft
        change { board in board.saveEdit(original: original, edited: edited, now: now, source: .app) }
        editor = nil
    }

    /// 交给了 AI：记在任务上、移到“进行中”、进展里记一笔
    func recordAgentRun(_ id: String, run: TaskAgentRun) {
        let now = Date()
        change { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }) else { return }
            board.startAgentRun(i, run: run, now: now, source: .app)
        }
    }

    /// “合并后清理”移除了 worktree
    func recordAgentCleanup(_ id: String, branchDeleted: Bool) {
        let now = Date()
        change { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }) else { return }
            board.markAgentWorktreeCleaned(i, now: now, source: .app, branchDeleted: branchDeleted)
        }
    }

    func setStatus(_ id: String, _ status: TaskStatus) {
        let now = Date()
        change { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }) else { return }
            board.changeStatus(i, to: status, now: now, source: .app)
        }
    }

    /// 拖到某一列：before 是放在哪张卡片前面（nil = 这一列最后）
    func move(_ id: String, to status: TaskStatus, before: String?) {
        guard id != before, board.task(id) != nil else { return }
        let now = Date()
        change { $0.move(id, to: status, before: before, now: now, source: .app) }
    }

    func delete(_ id: String) {
        change { $0.remove(id) }
        if editor?.original?.id == id { editor = nil }
    }

    /// 通知上的“完成”
    func complete(_ id: String) {
        let now = Date()
        change { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }), board.tasks[i].status != .done else { return }
            board.complete(i, now: now, source: .app)
        }
    }

    /// 通知上的“1 小时后提醒”
    func snooze(_ id: String, seconds: TimeInterval = 3600) {
        let at = Date().addingTimeInterval(seconds)
        let now = Date()
        change { board in
            guard let i = board.tasks.firstIndex(where: { $0.id == id }) else { return }
            var p = TaskPatch()
            p.remindAt = .some(at)
            try board.apply(p, to: i, now: now, source: .app)
        }
    }

    /// 拖放的内容：“dafeiyu-task:<id>”（别的程序拖进来的文字不认）
    static let dragPrefix = "dafeiyu-task:"

    func drop(_ items: [String], to status: TaskStatus, before: String?) -> Bool {
        guard let id = items.first(where: { $0.hasPrefix(Self.dragPrefix) }).map({ String($0.dropFirst(Self.dragPrefix.count)) }),
              board.task(id) != nil else { return false }
        move(id, to: status, before: before)
        return true
    }

    // MARK: 看板上显示什么

    func matchesFilter(_ t: TaskItem) -> Bool { matches(t, filter, search: search) }

    func matches(_ t: TaskItem, _ filter: TaskFilter, search: String) -> Bool {
        if !search.isEmpty && !t.matches(search) { return false }
        switch filter {
        case .all: return true
        case .today: return t.status != .done && t.isDueOn(now, calendar: calendar)
        case .overdue: return t.isOverdue(now: now, calendar: calendar)
        case .week:
            guard t.status != .done, let start = t.due?.dayStart(calendar) else { return false }
            // 今天起 7 天内到期、还没逾期的（和 MCP 的 due: week 一样；逾期的看“已逾期”）
            let today = calendar.startOfDay(for: now)
            return start >= today && start < (calendar.date(byAdding: .day, value: 7, to: today) ?? today)
                && !t.isOverdue(now: now, calendar: calendar)
        case .tag(let tag): return t.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        }
    }

    /// 一列里显示的任务；已完成的默认只显示 7 天内完成的
    func column(_ status: TaskStatus) -> (items: [TaskItem], hidden: Int) {
        let list = board.column(status, from: board.tasks.filter(matchesFilter))
        guard status == .done, !showOlderDone else { return (list, 0) }
        let recent = list.filter { now.timeIntervalSince($0.completedAt ?? $0.updatedAt) <= 7 * 86_400 }
        return (recent, list.count - recent.count)
    }

    /// 筛选标签上的数字：没完成的任务里有几个（不管搜索框）
    func count(_ f: TaskFilter) -> Int {
        board.tasks.filter { $0.status != .done && matches($0, f, search: "") }.count
    }

    var summary: TaskSummary { board.summary(now: now, calendar: calendar) }

    // MARK: 提醒

    /// 看板变了、设置改了：过一会儿（连着几次改动只对一次）重新对一遍排着的通知
    func scheduleReminders() {
        guard !sample, started else { return }
        reminderWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.reconcileReminders() }
        }
        reminderWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func reconcileReminders() {
        guard app.notifier.canNotify else { return }
        let prefs = app.prefs
        let plan = TaskReminders.plan(board, now: Date(), calendar: calendar, reminders: prefs.notifyTasks,
                                      digestMinutes: prefs.taskDigestEnabled ? prefs.taskDigestMinutes : nil)
        let finished = Set(board.tasks.filter { $0.status == .done }.map(\.id))
        let alive = Set(board.tasks.map(\.id))
        Task { await TaskNotifications.reconcile(plan, finished: finished, alive: alive) }
    }
}

/// 任务提醒的系统通知：排、撤、通知上的两个按钮
enum TaskNotifications {
    static let category = "task.reminder"
    static let doneAction = "task.done"
    static let snoozeAction = "task.snooze"

    static var categories: Set<UNNotificationCategory> {
        let done = UNNotificationAction(identifier: doneAction, title: L("完成"), options: [])
        let snooze = UNNotificationAction(identifier: snoozeAction, title: L("1 小时后提醒"), options: [])
        return [UNNotificationCategory(identifier: category, actions: [done, snooze], intentIdentifiers: [], options: [])]
    }

    /// 和系统里排着的对一遍：多的撤掉、少的补上；已经完成 / 删掉的任务，通知中心里已经弹过的那条也收掉
    static func reconcile(_ plan: [TaskReminders.Planned], finished: Set<String>, alive: Set<String>) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(TaskReminders.prefix) }
        let wanted = Set(plan.map(\.id))
        let stale = pending.filter { !wanted.contains($0) }
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        let delivered = await center.deliveredNotifications().filter { n in
            guard let id = n.request.content.userInfo["taskID"] as? String else { return false }
            return finished.contains(id) || !alive.contains(id)
        }
        if !delivered.isEmpty { center.removeDeliveredNotifications(withIdentifiers: delivered.map(\.request.identifier)) }
        let have = Set(pending)
        let missing = plan.filter { !have.contains($0.id) }
        guard !missing.isEmpty else { return }
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: break
        case .notDetermined:
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        default: return
        }
        for p in missing {
            let content = UNMutableNotificationContent()
            content.title = p.title
            content.body = p.body
            content.sound = .default
            content.threadIdentifier = "tasks"
            if let id = p.taskID {
                content.categoryIdentifier = category
                content.userInfo = ["url": "dafeiyu://tasks?id=\(id)", "taskID": id]
            } else {
                content.userInfo = ["url": "dafeiyu://tasks?filter=today"]
            }
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: p.fireDate)
            let request = UNNotificationRequest(identifier: p.id, content: content,
                                                trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
            try? await center.add(request)
        }
    }
}

#if DEBUG
extension TaskBoardModel {
    /// 文档截图用的示例任务（不读、不写本机的任务文件，不排通知；内容都是编的）
    func loadSample(empty: Bool = false) {
        sample = true
        loaded = true
        now = Date()
        guard !empty else {
            board = TaskBoard()
            return
        }
        let cal = calendar
        let now = Date()
        func day(_ n: Int, _ time: String? = nil) -> TaskDue {
            let d = cal.date(byAdding: .day, value: n, to: now) ?? now
            return TaskDue(date: TaskDates.due(d, time: false, calendar: cal).date, time: time)!
        }
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        // 标签是用户自己写的字，不走翻译（“开发”“文档”在别处另有译法）：英文截图直接用英文
        func tag(_ zh: String, _ en: String) -> String { L10n.isEnglish ? en : zh }
        var list: [TaskItem] = []
        func add(_ id: String, _ title: String, _ status: TaskStatus, _ priority: TaskItemPriority = .none, due: TaskDue? = nil,
                 tags: [String] = [], by source: TaskSource = .app, created: Double = 48, _ edit: (inout TaskItem) -> Void = { _ in }) {
            var t = TaskItem(id: id, title: title, now: ago(created), source: source)
            t.status = status
            t.priority = priority
            t.due = due
            t.tags = tags
            t.order = Double(list.count)
            t.updatedAt = ago(max(0.2, created / 3))
            if status == .done { t.completedAt = t.updatedAt }
            edit(&t)
            list.append(t)
        }
        add("r8kfa", L("续费个人域名"), .todo, .high, due: day(-2), tags: [tag("生活", "personal")], created: 120)  // l10n:keep 示例标签
        add("m2q7c", L("整理本周的会议纪要"), .todo, .medium, due: day(0, "17:30"), tags: [tag("工作", "work")]) {  // l10n:keep 示例标签
            $0.remindAt = now.addingTimeInterval(5400)
        }
        add("p4hx9", L("准备季度复盘"), .todo, .medium, due: day(5), tags: [tag("工作", "work")]) {  // l10n:keep 示例标签
            $0.checklist = [L("汇总各项目的数据"), L("列出做得好的和要改的"), L("排下季度的优先级"), L("约复盘会")]
                .enumerated().map { TaskChecklistItem(id: "c\($0.offset)", text: $0.element) }
        }
        add("w6tzn", L("给新同事写入门文档"), .todo, .low, due: day(3), tags: [tag("文档", "docs")])  // l10n:keep 示例标签
        add("b9vfe", L("读完一本关于产品设计的书"), .todo, tags: [tag("学习", "learning")]) { $0.progress = 40 }  // l10n:keep 示例标签
        add("k3f9a", L("升级示例项目的依赖并跑一遍测试"), .doing, .high, due: day(1), tags: [tag("开发", "dev")], by: .mcp, created: 26) {  // l10n:keep 示例标签
            $0.project = "demo-app"
            $0.notes = L("先升小版本，大版本单独开分支。")
            $0.checklist = [(L("列出过期的依赖"), true), (L("升级并修好编译"), true), (L("跑完整测试"), true), (L("更新变更说明"), false)]
                .enumerated().map { TaskChecklistItem(id: "c\($0.offset)", text: $0.element.0, done: $0.element.1) }
            $0.log = [
                TaskLogEntry(date: ago(20), text: "", source: .app, status: .doing),
                TaskLogEntry(date: ago(3), text: L("升级了 6 个依赖，编译通过"), source: .mcp, progress: 50),
                TaskLogEntry(date: ago(0.4), text: L("测试全部通过，剩下更新变更说明"), source: .mcp),
            ]
            $0.updatedBy = .mcp
            $0.updatedAt = ago(0.4)
            $0.agent = TaskAgentRun(agent: .claude, repo: Paths.join(Paths.home, "code/demo-app"),
                                    worktree: Paths.join(Paths.home, "worktrees/demo-app/upgrade-deps"), branch: "upgrade-deps",
                                    base: "origin/main", startedAt: ago(20))
        }
        add("d5jsy", L("设计任务看板的空状态"), .doing, .medium, tags: [tag("设计", "design")]) {  // l10n:keep 示例标签
            $0.progress = 60
            $0.log = [TaskLogEntry(date: ago(5), text: L("出了两版草图，选第二版"), source: .app)]
        }
        add("h7npg", L("预订下个月的机票"), .blocked, due: day(1), tags: [tag("生活", "personal")]) {  // l10n:keep 示例标签
            $0.log = [TaskLogEntry(date: ago(10), text: L("等行程确认"), source: .app, status: .blocked)]
        }
        add("t2wkx", L("修好设置页浅色模式的对比度"), .done, .medium, tags: [tag("开发", "dev")], by: .mcp, created: 30) {  // l10n:keep 示例标签
            $0.completedAt = ago(18)
            $0.log = [TaskLogEntry(date: ago(18), text: L("改了三处颜色，深浅两种外观都截图看过"), source: .mcp, status: .done)]
            $0.updatedBy = .mcp
        }
        add("u8cmq", L("整理照片图库"), .done, tags: [tag("生活", "personal")], created: 100) { $0.completedAt = ago(70) }  // l10n:keep 示例标签
        add("e4gzr", L("清理下载文件夹"), .done, created: 400) { $0.completedAt = ago(240) }
        board = TaskBoard(tasks: list)
        // 交给 AI 的那个任务：worktree 里改了多少、还没合并（编的数字）
        var w = WorktreeInfo(repo: Paths.join(Paths.home, "code/demo-app"), path: Paths.join(Paths.home, "worktrees/demo-app/upgrade-deps"))
        w.branch = "upgrade-deps"
        w.base = "origin/main"
        w.merge = .notMerged
        w.ahead = 3
        w.changed = 2
        w.untracked = 1
        w.origin = .dafeiyu
        agentStatus = ["k3f9a": AgentRunStatus(loading: false, diff: Worktrees.DiffSummary(files: 7, added: 214, removed: 96, untracked: 1, base: "origin/main"),
                                               worktree: w, missing: false, checkedAt: now)]
    }
}
#endif
