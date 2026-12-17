import AppKit
import Observation
import PomeloCore
import SwiftUI

/// 开发工具页共用：运行命令（实时输出）、执行前确认、最近的操作记录。
/// 同一时间只执行一个任务：前一个还没结束时再发起的，排在后面等（两条 brew 命令同时跑会互相抢锁，
/// 以前第二个还会把第一个从控制台里顶掉，第一个在后台跑成什么样就看不到了）
@MainActor
@Observable
final class DevTaskCenter {
    @MainActor
    @Observable
    final class TaskRun: Identifiable {
        /// queued：排队中，等前面的任务结束
        enum State: Equatable { case queued, running, succeeded, failed(Int32), cancelled }

        let id = UUID()
        let title: String
        /// 给用户看的命令。一般就是实际执行的那条；命令里带着密钥时是不含密钥的写法（见 sensitive）
        let commandLine: String?
        /// 实际执行的命令里带着密钥（比如 MCP 服务器配置里的 env）：真实的命令行不显示、不留在这里，
        /// “复制输出”时按敏感内容放进剪贴板
        let sensitive: Bool
        private(set) var lines: [String] = []
        var state: State = .running
        /// 开始执行的时间（排队的任务先记发起的时间，轮到它时改成真正开始的时间）
        var started = Date()
        var finished: Date?
        @ObservationIgnored let cancel = CancelToken()

        init(title: String, commandLine: String?, sensitive: Bool = false) {
            self.title = title
            self.commandLine = commandLine
            self.sensitive = sensitive
        }

        func append(_ line: String) {
            lines.append(line)
            if lines.count > 4000 { lines.removeFirst(lines.count - 4000) }
        }

        /// 还没结束：正在执行，或者排队中还没轮到
        var isRunning: Bool { state == .running || state == .queued }
        var isQueued: Bool { state == .queued }
        /// 正在执行（不含排队中）
        var isExecuting: Bool { state == .running }
        var output: String { lines.joined(separator: "\n") }
    }

    /// 执行前确认
    struct Confirm: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        /// 会执行的命令 / 会修改的文件
        var detail: String?
        var button: String
        var destructive = false
        var action: @MainActor () -> Void
    }

    /// 控制台里显示的那个任务
    var current: TaskRun?
    var showConsole = false
    private(set) var history: [TaskRun] = []
    var confirm: Confirm?

    /// 正在执行的任务（同一时间最多一个）
    private(set) var running: TaskRun?
    /// 排队中的任务，按发起的先后
    private(set) var queued: [TaskRun] = []
    /// 结束时没人在看的任务（控制台关着，或者正显示着别的任务）：侧边栏的提示条和控制台里列出它的结果，
    /// 点开看过、或者成功的过一会儿，就不再提
    private(set) var unseenFinished: TaskRun?
    /// 有任务正在执行或排队（退出、重新打开 App 前要不要提醒，看这个）
    var isBusy: Bool { running != nil || !queued.isEmpty }

    /// 排队的任务轮到时怎么开始、被取消时怎么收尾
    @ObservationIgnored private var pending: [UUID: (start: @MainActor () -> Void, dropped: @MainActor () -> Void)] = [:]

    // MARK: 运行

    /// 运行一条命令（在登录环境里），结束后回调是否成功。
    /// - Parameter display: 控制台里显示的命令。命令行里带着密钥时（比如把别的工具的 MCP 服务器配置原样交给 claude mcp add-json，
    ///   配置的 env 里可能有 token）传一个不含密钥的写法：真实的 argv 只交给进程，不显示、不留在最近的操作记录里，
    ///   “复制输出”也不会把它带出去。不传就显示完整的命令
    func run(_ title: String, argv: [String], display: String? = nil, env: LoginEnvironment, extraEnv: [String: String] = [:],
             cwd: String? = nil, then: (@MainActor (Bool) -> Void)? = nil) {
        let task = TaskRun(title: title, commandLine: display ?? argv.map(Shell.quote).joined(separator: " "), sensitive: display != nil)
        var environment = env.processEnvironment
        environment.merge(extraEnv) { _, new in new }
        let cancel = task.cancel
        submit(task, then: then) {
            Task.detached {
                let status = await DevRunner.stream(argv, environment: environment, cwd: cwd, cancel: cancel) { line in
                    Task { @MainActor in task.append(line) }
                }
                await MainActor.run { self.finish(task, ok: status == 0, code: status, then: then) }
            }
        }
    }

    /// 运行一段 Swift 代码（下载安装之类），log 会显示在控制台
    func run(_ title: String, detail: String? = nil,
             work: @escaping @Sendable (_ log: @escaping @Sendable (String) -> Void, _ cancel: CancelToken) async throws -> Void,
             then: (@MainActor (Bool) -> Void)? = nil) {
        let task = TaskRun(title: title, commandLine: detail)
        let cancel = task.cancel
        submit(task, then: then) {
            Task.detached {
                let log: @Sendable (String) -> Void = { line in Task { @MainActor in task.append(line) } }
                let ok: Bool
                do {
                    try await work(log, cancel)
                    ok = true
                } catch {
                    ok = false
                    log(L("失败：\(error.localizedDescription)"))
                }
                // 等前面的输出排进队列
                try? await Task.sleep(nanoseconds: 50_000_000)
                await MainActor.run { self.finish(task, ok: ok, code: ok ? 0 : 1, then: then) }
            }
        }
    }

    /// 用管理员权限运行几条命令（系统密码框，一次授权）
    func runAdmin(_ title: String, commands: [[String]], prompt: String, then: (@MainActor (Bool) -> Void)? = nil) {
        let task = TaskRun(title: title, commandLine: commands.map { $0.map(Shell.quote).joined(separator: " ") }.joined(separator: "\n"))
        submit(task, then: then) {
            Task.detached {
                let outcome = AdminRunner.run(commands: commands, prompt: prompt)
                await MainActor.run {
                    if outcome.cancelled { task.append(L("已取消（没有输入密码）")) }
                    else if !outcome.failedIndexes.isEmpty { task.append(L("有 \(outcome.failedIndexes.count) 条命令失败")) }
                    if !outcome.output.isEmpty { task.append(outcome.output) }
                    self.finish(task, ok: outcome.succeeded, code: outcome.succeeded ? 0 : 1, then: then)
                }
            }
        }
    }

    // MARK: 排队

    /// 登记一个任务：没有别的任务在跑就马上开始，否则排到队尾。
    /// - Parameters:
    ///   - then: 任务结束后的回调。排队时被取消的任务没有执行过，也照样调一次（false），发起的页面好收尾
    ///   - start: 真正开始执行（结束时必须调 finish）
    private func submit(_ task: TaskRun, then: (@MainActor (Bool) -> Void)?, start: @escaping @MainActor () -> Void) {
        history.insert(task, at: 0)
        if history.count > 30 { history.removeLast(history.count - 30) }
        // 控制台正开着、显示的任务还在执行（比如一次修复要连着跑几条命令）：不把它换掉，新任务列在“其他任务”里；
        // 别的情况都显示刚发起的这个，让人看到“点的这一下”生效了（排队中也看得到）
        if !(showConsole && current?.isExecuting == true) { current = task }
        showConsole = true
        if running == nil && queued.isEmpty {
            begin(task, start)
        } else {
            task.state = .queued
            queued.append(task)
            pending[task.id] = (start, { then?(false) })
        }
    }

    private func begin(_ task: TaskRun, _ start: @MainActor () -> Void) {
        task.state = .running
        task.started = Date()
        running = task
        start()
    }

    private func finish(_ task: TaskRun, ok: Bool, code: Int32, then: (@MainActor (Bool) -> Void)?) {
        task.finished = Date()
        if task.cancel.isCancelled { task.state = .cancelled }
        else { task.state = ok ? .succeeded : .failed(code) }
        if running === task { running = nil }
        let watching = showConsole && current === task
        // 结束时没人在看（控制台关着，或者显示的是别的任务）：记下来，提示条和控制台里会列出结果。自己取消的不用提
        if !watching, task.state != .cancelled { unseenFinished = task }
        // 先调收尾回调（它可能接着发起下一步，照样排到队尾），再让排队的下一个开始
        then?(ok)
        startNext(after: task, watching: watching)
    }

    /// 让排队的第一个开始执行
    private func startNext(after finished: TaskRun? = nil, watching: Bool = false) {
        guard running == nil, !queued.isEmpty else { return }
        let next = queued.removeFirst()
        guard let entry = pending.removeValue(forKey: next.id) else { return startNext() }
        if !showConsole {
            // 控制台关着：下次打开时显示正在跑的这个
            current = next
        } else if watching, let finished, current === finished, finished.state == .succeeded {
            // 正看着的那个顺利结束了、后面还有：控制台跟到下一个（刚结束的列在“其他任务”里，还能点回去看）。
            // 失败的不跟，留在原地让人看清楚错在哪
            unseenFinished = finished
            current = next
        }
        begin(next, entry.start)
    }

    /// 取消一个任务：正在执行的发取消信号（等它自己停下来）；排队中的直接从队里拿掉，不会再执行
    func cancel(_ task: TaskRun) {
        switch task.state {
        case .running:
            task.cancel.cancel()
        case .queued:
            queued.removeAll { $0 === task }
            let entry = pending.removeValue(forKey: task.id)
            task.cancel.cancel()
            task.state = .cancelled
            task.finished = Date()
            task.append(L("已取消（还没开始执行）"))
            entry?.dropped()
        default:
            break
        }
    }

    /// 调试截图用：放几个编出来的任务（不执行任何命令）
    func loadSample() {
        let now = Date()
        func run(_ title: String, _ cmd: String, _ state: TaskRun.State, started: TimeInterval, took: TimeInterval?, lines: [String]) -> TaskRun {
            let t = TaskRun(title: title, commandLine: cmd)
            t.state = state
            t.started = now.addingTimeInterval(-started)
            t.finished = took.map { t.started.addingTimeInterval($0) }
            lines.forEach(t.append)
            return t
        }
        let installing = run(L("安装 Node 22"), "fnm install 22 --corepack-enabled", .running, started: 47, took: nil,
                             lines: ["Installing Node v22.12.0 (arm64)", "Downloading 25.1 MB", "Extracting…", "Linking corepack"])
        let queued = run(L("切换默认 Node 版本"), "fnm default 22", .queued, started: 5, took: nil, lines: [])
        let done = run(L("升级 Homebrew 包"), "brew upgrade --formula git ripgrep", .succeeded, started: 400, took: 38.4,
                       lines: ["==> Upgrading 2 outdated packages:", "git 2.47.0 -> 2.47.1", "ripgrep 14.1.0 -> 14.1.1"])
        let failed = run(L("修复 PATH 顺序"), "/bin/zsh -lc 'source ~/.zshrc'", .failed(1), started: 900, took: 0.8,
                         lines: ["zsh: command not found: pyenv"])
        history = [queued, installing, done, failed]
        running = installing
        queued.state = .queued
        self.queued = [queued]
        current = installing
    }

    /// 打开控制台看某个任务（看过了，提示条就不再提它）
    func show(_ task: TaskRun) {
        current = task
        showConsole = true
        acknowledge(task)
    }

    /// 这个任务的结果已经看过了（或者不用再提了）
    func acknowledge(_ task: TaskRun) {
        if unseenFinished === task { unseenFinished = nil }
    }

    /// 排在这个任务前面的还有几个（含正在执行的那个）；不在队里时是 0
    func position(of task: TaskRun) -> Int {
        guard let i = queued.firstIndex(where: { $0 === task }) else { return 0 }
        return i + (running == nil ? 0 : 1)
    }

    /// 确认框里显示的命令 / 文件列表：系统的提示框不会滚动，内容太长会把按钮顶到屏幕外面去。
    /// 每一行从中间截短（头尾都留着，命令的名字和最后的参数都看得到），行数也封顶。
    /// 完整的命令在执行时的控制台里看得到。只截短，不改内容（该隐去的密钥调用方已经隐去了）
    nonisolated static func alertDetail(_ text: String, maxLineLength: Int = 200, maxLines: Int = 12) -> String {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var more = 0
        if lines.count > maxLines {
            more = lines.count - (maxLines - 1)
            lines = Array(lines.prefix(maxLines - 1))
        }
        var out = lines.map { line -> String in
            guard line.count > maxLineLength else { return line }
            let head = (maxLineLength - 3) * 3 / 5
            let tail = maxLineLength - 3 - head
            return String(line.prefix(head)) + " … " + String(line.suffix(tail))
        }
        if more > 0 { out.append(L("…（还有 \(more) 行）")) }
        return out.joined(separator: "\n")
    }

    /// 先确认再执行
    func ask(_ title: String, message: String, detail: String? = nil, button: String, destructive: Bool = false,
             action: @escaping @MainActor () -> Void) {
        confirm = Confirm(title: title, message: message, detail: detail, button: button, destructive: destructive, action: action)
    }
}

// MARK: - 控制台

/// 任务状态的小图标：排队中是时钟，执行中转圈，结束后是对勾 / 叉 / 停止。
/// 窗口不在屏幕上时转圈换成静止的点，不在看不见的地方白转
struct TaskStateIcon: View {
    let state: DevTaskCenter.TaskRun.State
    var spinner: ControlSize = .small
    @Environment(\.windowOnScreen) private var onScreen

    var body: some View {
        switch state {
        case .queued:
            Image(systemName: "clock").foregroundStyle(Theme.ink3)
        case .running:
            if onScreen {
                ProgressView().controlSize(spinner)
            } else {
                Image(systemName: "circle.dotted").foregroundStyle(Theme.ink3)
            }
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.danger)
        case .cancelled:
            Image(systemName: "stop.circle.fill").foregroundStyle(Theme.ink3)
        }
    }
}

struct TaskConsoleView: View {
    @Environment(AppModel.self) private var model

    /// 剪贴板里“这是敏感内容，别记下来”的标记（ClipboardHistory.skippedTypes 里也认这个）
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    /// 列表里最多列几个任务（最近的在前）
    static let visibleLimit = 6

    var body: some View {
        let center = model.tasks
        let list = visibleTasks(center)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("任务").font(.geist(15, .semibold))
                Text(summary(center)).font(.uiCaption).foregroundStyle(Theme.ink3)
                Spacer()
            }
            // 一个任务一行：状态、标题、用时、状态标签。正在看的那个展开，下面是命令和输出；点别的行换过去看
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(list) { t in
                        TaskRunRow(task: t, expanded: t === center.current, position: center.position(of: t)) {
                            withAnimation(Motion.ease) { center.show(t) }
                        }
                    }
                    let more = center.history.count - list.count
                    if more > 0 {
                        Text("还有 \(more) 个更早的任务").font(.uiCaption).foregroundStyle(Theme.ink3)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
                    }
                }
            }
            .frame(maxHeight: 560)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(center.isBusy ? "在后台继续" : "关闭") { center.showConsole = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 640)
        .momentsAppearance(model.prefs.appearanceMode.colorScheme)
        // Esc 和回车一样是收起控制台（任务照常在后台跑），不是取消任务。一个按钮只能挂一个快捷键，
        // 所以另放一个看不见的按钮接 Esc；焦点在控制台里时系统的“退出”命令也走同一个动作
        .background {
            Button("") { center.showConsole = false }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .onExitCommand { center.showConsole = false }
        // 打开控制台看到了结果，侧边栏的提示条就不用再提它
        .onAppear { if let t = center.current { center.acknowledge(t) } }
        .onChange(of: center.current?.id) { _, _ in if let t = center.current { center.acknowledge(t) } }
    }

    /// 列出来的任务：最近的几个（最近的在前），正在看的那个一定在里面
    private func visibleTasks(_ center: DevTaskCenter) -> [DevTaskCenter.TaskRun] {
        var list = Array(center.history.prefix(Self.visibleLimit))
        if let current = center.current, !list.contains(where: { $0 === current }) { list.append(current) }
        return list
    }

    /// “1 个正在执行 · 2 个排队 · 最近 8 个”
    private func summary(_ center: DevTaskCenter) -> String {
        var parts: [String] = []
        if center.running != nil { parts.append(L("1 个正在执行")) }
        if !center.queued.isEmpty { parts.append(L("\(center.queued.count) 个排队")) }
        if parts.isEmpty { parts.append(L("最近 \(center.history.count) 个")) }
        return parts.joined(separator: " · ")
    }
}

/// 一个任务一行（参考 beautifului.dev 的 Task Rows）：
/// 左边是状态（排队的写排第几、执行中转圈、结束后对勾 / 叉 / 停止），标题、用时、右边一个状态标签和展开箭头。
/// 展开时下面是命令（代码小块）、输出和操作按钮
struct TaskRunRow: View {
    @Environment(AppModel.self) private var model
    let task: DevTaskCenter.TaskRun
    let expanded: Bool
    /// 排队中时前面还有几个
    let position: Int
    let select: () -> Void
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: select) {
                HStack(spacing: 10) {
                    leading.frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title).font(.geist(13, .medium)).foregroundStyle(Theme.ink)
                            .lineLimit(1).truncationMode(.middle)
                        if expanded {
                            Text(statusText).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    elapsed
                    Pill(text: chipText, color: chipColor)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.ink4)
                        .rotationEffect(.degrees(expanded ? 0 : -90))
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "" : L("看这个任务的输出"))
            if expanded { detail }
        }
        .background(shape.fill(Theme.overlay(expanded ? 0.06 : (hover ? 0.05 : 0.03))))
        .overlay(shape.strokeBorder(expanded ? Theme.line2 : Theme.line, lineWidth: 1))
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
    }

    /// 左边的状态
    @ViewBuilder private var leading: some View {
        if task.isQueued {
            // 排队的：圈里写排第几
            Text(verbatim: "\(max(1, position))").font(.geistMono(10, .semibold)).foregroundStyle(Theme.ink2)
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(Theme.line2, lineWidth: 1.2))
        } else {
            TaskStateIcon(state: task.state, spinner: .small).font(.system(size: 15))
        }
    }

    /// 用了多久：执行中的每秒跟着走
    @ViewBuilder private var elapsed: some View {
        if task.isExecuting {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(verbatim: ScanningView.elapsedText(context.date.timeIntervalSince(task.started)))
                    .font(.geistMono(11)).foregroundStyle(Theme.ink3).monospacedDigit()
            }
        } else if let finished = task.finished, !task.isQueued {
            Text(verbatim: TaskRunRow.duration(finished.timeIntervalSince(task.started)))
                .font(.geistMono(11)).foregroundStyle(Theme.ink3).monospacedDigit()
        }
    }

    /// “0.8s”“42s”“1:05”
    static func duration(_ seconds: TimeInterval) -> String {
        seconds < 10 ? String(format: "%.1fs", max(0, seconds)) : ScanningView.elapsedText(seconds)
    }

    private var chipText: String {
        switch task.state {
        case .queued: return L("排队中")
        case .running: return L("执行中")
        case .succeeded: return L("完成")
        case .failed(let code): return L("失败 \(code)")
        case .cancelled: return L("已取消")
        }
    }

    private var chipColor: Color {
        switch task.state {
        case .queued, .cancelled: return .secondary
        case .running: return Theme.accent
        case .succeeded: return Theme.ok
        case .failed: return Theme.danger
        }
    }

    private var statusText: String {
        let center = model.tasks
        switch task.state {
        case .queued:
            if position <= 1, let r = center.running { return L("排队中 · 等“\(r.title)”结束后开始") }
            return L("排队中 · 前面还有 \(position) 个任务")
        case .running: return L("正在执行…")
        case .succeeded: return L("完成")
        case .failed(let code): return L("失败（退出码 \(code)）")
        case .cancelled: return L("已取消")
        }
    }

    /// 展开的部分：命令、输出、操作
    private var detail: some View {
        let center = model.tasks
        return VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(Theme.line)
            if let cmd = task.commandLine {
                // 命令可能很长：这里不截断，换行显示，可以选中复制
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: "$").foregroundStyle(Theme.ink4)
                    Text(verbatim: cmd).foregroundStyle(Theme.ink2).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.geistMono(11.5))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(task.lines.enumerated()), id: \.offset) { i, line in
                            Text(line).font(.geistMono(11)).foregroundStyle(Theme.ink2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(i)
                        }
                        if task.lines.isEmpty {
                            Text(task.isQueued ? "轮到它时才开始执行" : task.isExecuting ? "等待输出…" : "没有输出")
                                .font(.geistMono(11)).foregroundStyle(Theme.ink3)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(10)
                }
                .frame(minHeight: 200, maxHeight: 320)
                .background(Theme.overlay(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onAppear { if !task.lines.isEmpty { proxy.scrollTo(task.lines.count - 1, anchor: .bottom) } }
                .onChange(of: task.lines.count) { _, n in
                    if n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
                }
            }
            HStack {
                Button("复制输出") {
                    let item = NSPasteboardItem()
                    item.setString((task.commandLine.map { "$ " + $0 + "\n" } ?? "") + task.output, forType: .string)
                    // 带密钥的命令，输出里也可能回显配置：标成敏感内容（nspasteboard.org 的约定），
                    // 剪贴板历史（我们自己的和别的工具的）就不会把它记下来
                    if task.sensitive { item.setString("", forType: TaskConsoleView.concealedType) }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects([item])
                }
                .buttonStyle(StudioButtonStyle(kind: .quiet))
                Spacer()
                if task.isQueued {
                    Button("取消排队") { center.cancel(task) }
                } else if task.isExecuting {
                    Button("取消") { center.cancel(task) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

/// 挂在主窗口上：控制台和确认框
struct DevTaskOverlays: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var center = model.tasks
        content
            .sheet(isPresented: $center.showConsole) { TaskConsoleView().environment(model) }
            .alert(center.confirm?.title ?? "", isPresented: Binding(get: { center.confirm != nil }, set: { if !$0 { center.confirm = nil } }),
                   presenting: center.confirm) { c in
                Button(c.button, role: c.destructive ? .destructive : nil) { c.action() }
                Button("取消", role: .cancel) {}
            } message: { c in
                // 命令太长时截短显示（见 alertDetail），完整的在执行时的控制台里
                Text(c.message + (c.detail.map { "\n\n" + DevTaskCenter.alertDetail($0) } ?? ""))
            }
    }
}
