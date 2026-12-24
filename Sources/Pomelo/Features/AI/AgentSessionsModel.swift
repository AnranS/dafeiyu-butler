import AppKit
import Observation
import PomeloCore

/// 智能体状态提醒：盯着钩子写的 Agents/events.jsonl，维护 Claude Code / Codex 的会话表，
/// 在等你批准 / 回答、做完了一轮时发通知，菜单栏上数一数在等你的有几个。
///
/// 全是事件驱动、不轮询：文件有新内容时系统（DispatchSource）叫醒我们，只读新加的那几行；
/// 智能体的进程退出也由系统告诉我们（进程源）；会话过期只在下一个到期的时间点看一眼。
/// 钩子要用户在设置里打开（默认关），开关的状态直接读配置文件，不另外记
@MainActor
@Observable
final class AgentSessionsModel {
    /// 按要紧程度排好的会话（在等你的最前）
    private(set) var sessions: [AgentSession] = []
    private(set) var waitingCount = 0
    private(set) var hooks: [AgentKind: HookState] = [:]
    private(set) var hooksLoaded = false
    var notice: String?

    /// 一个智能体的钩子装没装
    struct HookState: Equatable {
        /// 这台 Mac 上有没有这个智能体（有它的配置目录）
        var present = false
        var version: String?
        var file = ""
        var events: [String] = []
        var command = ""
        var state: AgentHookConfig.State = .notInstalled
        /// Claude Code 的 disableAllHooks、Codex 的 hooks 功能关着
        var disabledByUser = false
        /// Codex 这个版本还没有钩子功能（只能手动配 notify）
        var unsupported = false

        var installed: Bool { state == .installed || state == .outdated }
    }

    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private var table = AgentSessionTable()
    @ObservationIgnored private var rules = AgentAlertRules()
    @ObservationIgnored private let spool = AgentEventSpool()
    @ObservationIgnored private let queue = DispatchQueue(label: "app.dafeiyu.agents", qos: .utility)
    /// 只在 queue 上用
    @ObservationIgnored nonisolated(unsafe) private var tail: AgentEventTail?
    @ObservationIgnored nonisolated(unsafe) private var fileSource: DispatchSourceFileSystemObject?
    @ObservationIgnored nonisolated(unsafe) private var dirSource: DispatchSourceFileSystemObject?
    /// 会话 id → 盯着它的智能体进程退出
    @ObservationIgnored private var exitSources: [String: DispatchSourceProcess] = [:]
    @ObservationIgnored private var expiryTimer: Timer?
    @ObservationIgnored private var started = false
    /// 调试截图用的示例数据：不读文件、不发通知
    @ObservationIgnored private var sample = false
    /// 已知的 git 仓库（会话显示仓库名）
    @ObservationIgnored private var repos: [(name: String, path: String)] = []
    @ObservationIgnored private var reposLoadedAt = Date.distantPast

    init(app: AppModel) { self.app = app }

    // MARK: 启动

    /// App 启动时：先把文件里已有的读一遍（只建会话表，不发通知），再盯着它
    func start() {
        guard !started, !sample else { return }
        started = true
        loadRepos()
        app.monitor.agentsColumn = { [weak self] in self?.menuBarColumn }
        let spool = spool
        queue.async { [weak self] in
            guard let self else { return }
            try? FileManager.default.createDirectory(atPath: spool.directory, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
            let tail = AgentEventTail(path: spool.file)
            self.tail = tail
            let backlog = tail.readNew()
            self.watchDirectory()
            self.watchFile()
            DispatchQueue.main.async { MainActor.assumeIsolated { self.ingest(backlog, replay: true) } }
        }
        // 钩子装没装（要跑 claude / codex --version）等页面要看时再读：启动时登录环境可能还在解析，不跟它抢
    }

    /// 盯着 Agents 文件夹：events.jsonl 新建、换文件时重新盯文件
    private nonisolated func watchDirectory() {
        let fd = open(spool.directory, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write], queue: queue)
        s.setEventHandler { [weak self] in
            self?.watchFile()
            self?.readNew()
        }
        s.setCancelHandler { close(fd) }
        dirSource = s
        s.resume()
    }

    /// 盯着 events.jsonl 本身：末尾加了东西（extend）时读新的；被改名 / 删掉时等文件夹那边叫醒
    private nonisolated func watchFile() {
        fileSource?.cancel()
        fileSource = nil
        let fd = open(spool.file, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.extend, .write, .rename, .delete], queue: queue)
        s.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = s.data
            self.readNew()
            if flags.contains(.rename) || flags.contains(.delete) { self.watchFile() }
        }
        s.setCancelHandler { close(fd) }
        fileSource = s
        s.resume()
    }

    private nonisolated func readNew() {
        guard let events = tail?.readNew(), !events.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.ingest(events, replay: false) } }
    }

    // MARK: 事件

    private func ingest(_ events: [AgentEvent], replay: Bool) {
        let now = Date()
        let settings = AgentAlertRules.Settings(waiting: app.prefs.notifyAgentWaiting, done: app.prefs.notifyAgentDone)
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        for e in events {
            // 启动时读到的、太久以前的事件：不用了
            if replay && now.timeIntervalSince1970 - e.time > table.staleAfter { continue }
            let (old, new) = table.apply(e)
            // 老版本的 Stop 不带最后的回复：去会话记录里读
            if e.signal == .stop, e.reply == nil, e.agent == .claude, let path = new.transcript, !replay {
                fillReply(new.id, transcript: path)
            }
            switch rules.decide(old: old, new: new, replay: replay, settings: settings, frontmost: frontmost, now: now) {
            case .none: break
            case .waiting: post(new)
            case .doneLater(let turn): confirmDoneLater(new.id, turn: turn)
            }
        }
        // 启动时：智能体进程已经不在的会话算结束
        if replay {
            for s in table.sessions.values where s.status != .ended {
                if let pid = s.pid, !AgentProcess.isAlive(pid, start: s.pidStart) { table.markEnded(s.id, at: now) }
            }
        }
        table.expire(now: now)
        watchProcesses()
        publish()
    }

    private func fillReply(_ id: String, transcript: String) {
        queue.async { [weak self] in
            guard let text = AgentTranscript.lastAssistantText(path: transcript) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.table.sessions[id]?.reply == nil else { return }
                    self.table.setReply(id, text)
                    self.publish()
                }
            }
        }
    }

    /// “做完了”等几秒再发：这期间又开始干活了就不发
    private func confirmDoneLater(_ id: String, turn: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + rules.doneDelay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let settings = AgentAlertRules.Settings(waiting: self.app.prefs.notifyAgentWaiting, done: self.app.prefs.notifyAgentDone)
                let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                guard let s = self.table.sessions[id],
                      self.rules.confirmDone(s, turn: turn, settings: settings, frontmost: frontmost) else { return }
                self.post(s)
            }
        }
    }

    private func post(_ s: AgentSession) {
        // 在大肥鱼管家的终端（tmux -L dafeiyu）里跑的：点通知直接打开那个终端
        let pane = app.terminals.ownsPane(s)
        app.notifier.postAgent(id: "agent-\(s.id)-\(s.status.rawValue)-\(s.turn)-\(s.waitSeq)",
                               title: AgentSessionText.title(s, project: project(s)),
                               body: AgentSessionText.body(s), activate: pane == nil ? s.app : nil,
                               url: pane.map(Self.terminalLink) ?? "dafeiyu://agents")
    }

    /// dafeiyu://terminals?pane=%257
    static func terminalLink(_ pane: String) -> String {
        var c = URLComponents()
        c.scheme = Brand.urlScheme
        c.host = "terminals"
        c.queryItems = [URLQueryItem(name: "pane", value: pane)]
        return c.url?.absoluteString ?? "dafeiyu://terminals"
    }

    /// 智能体进程退出时系统叫醒我们（不用定时去看）
    private func watchProcesses() {
        let live = Set(table.sessions.values.filter { $0.status != .ended }.map(\.id))
        for (id, source) in exitSources where !live.contains(id) {
            source.cancel()
            exitSources[id] = nil
        }
        for s in table.sessions.values where s.status != .ended && exitSources[s.id] == nil {
            guard let pid = s.pid, pid > 1 else { continue }
            let id = s.id
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.processExited(id) }
            }
            exitSources[id] = source
            source.resume()
            // 登记之前就已经退出了：系统不会再叫我们
            if !AgentProcess.isAlive(pid, start: s.pidStart) { processExited(id) }
        }
    }

    private func processExited(_ id: String) {
        exitSources[id]?.cancel()
        exitSources[id] = nil
        if table.markEnded(id) != nil { publish() }
    }

    private func publish() {
        let list = table.sorted
        if list != sessions { sessions = list }
        let waiting = table.waitingCount
        if waiting != waitingCount {
            waitingCount = waiting
            app.monitor.renderMenuBar()
        }
        rules.forget(keeping: Set(table.sessions.keys))
        scheduleExpiry()
    }

    /// 只在下一个会话到期的时候看一眼
    private func scheduleExpiry() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        guard !sample, let next = table.nextExpiry() else { return }
        let t = Timer(fire: next.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.table.expire() { self.watchProcesses() }
                self.publish()
            }
        }
        t.tolerance = 30
        RunLoop.main.add(t, forMode: .common)
        expiryTimer = t
    }

    // MARK: 显示

    /// 菜单栏上那一列：有会话在等你时才有
    var menuBarColumn: MenuBarColumn? {
        guard waitingCount > 0 else { return nil }
        return MenuBarColumn(top: L("智能体"), bottom: L("\(waitingCount) 等你"), alert: .warn)
    }

    func project(_ s: AgentSession) -> String {
        AgentSessionText.project(cwd: s.cwd, repos: repos)
    }

    /// 已知的 git 仓库（“项目”页扫出来的缓存）；页面打开时最多一分钟读一次
    func loadRepos() {
        guard Date().timeIntervalSince(reposLoadedAt) > 60 else { return }
        reposLoadedAt = Date()
        queue.async { [weak self] in
            let list = Repos.loadCache().map { (name: $0.name, path: $0.path) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.repos = list } }
        }
    }

    /// 点一个会话：在大肥鱼管家的终端里的，打开那个终端；否则切到它所在的 App（终端、编辑器）；不知道在哪就打开“AI 用量”
    func reveal(_ s: AgentSession) {
        if let pane = app.terminals.ownsPane(s) {
            app.terminals.reveal(pane: pane)
            return
        }
        if let id = s.app, let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
            running.activate()
            return
        }
        app.section = .aiUsage
        app.openMainWindow()
    }

    // MARK: 钩子

    /// 不能写进别的工具配置的情况（开发版、被系统隔离运行）：和 MCP 接入用同一套判断
    var installBlocker: String? { app.mcpIntegration.installBlocker }

    /// 读一遍两个智能体的配置：装没装、版本、要挂哪些事件
    func refreshHooks() {
        let cli = Brand.cliPath
        Task.detached(priority: .utility) {
            let env = LoginEnvironment.current()
            var out: [AgentKind: HookState] = [:]
            for agent in AgentKind.allCases {
                out[agent] = Self.inspect(agent, env: env, cli: cli)
            }
            await MainActor.run { [out] in
                self.hooks = out
                self.hooksLoaded = true
            }
        }
    }

    nonisolated static func inspect(_ agent: AgentKind, env: LoginEnvironment, cli: String) -> HookState {
        var h = HookState()
        h.command = AgentHookConfig.command(cli: cli, agent: agent)
        switch agent {
        case .claude:
            h.file = AgentHookConfig.claudeSettingsFile()
            h.present = Paths.isDirectory(Paths.parent(h.file)) || env.which("claude") != nil
            if env.which("claude") != nil { h.version = AgentHookConfig.parseVersion(env.run("claude", ["--version"], timeout: 3).stdout) }
            h.events = AgentHookConfig.claudeEvents(version: h.version)
        case .codex:
            h.file = AgentHookConfig.codexHooksFile()
            h.present = Paths.isDirectory(Paths.parent(h.file)) || env.which("codex") != nil
            h.events = AgentHookConfig.codexEvents
            if env.which("codex") != nil {
                h.version = AgentHookConfig.parseVersion(env.run("codex", ["--version"], timeout: 3).stdout)
                let features = env.run("codex", ["features", "list"], timeout: 3)
                if features.ok {
                    switch AgentHookConfig.codexHooksFeature(features.stdout) {
                    case nil: h.unsupported = true
                    case false?: h.disabledByUser = true
                    case true?: break
                    }
                }
            }
        }
        let text = Paths.exists(h.file) ? try? String(contentsOfFile: h.file, encoding: .utf8) : nil
        let inspection = AgentHookConfig.inspect(text: text)
        h.state = Paths.exists(h.file) && text == nil ? .unreadable : AgentHookConfig.state(inspection, command: h.command, events: h.events)
        if agent == .claude && inspection.allHooksDisabled { h.disabledByUser = true }
        return h
    }

    /// 打开 / 关掉某个智能体的钩子
    func setHook(_ agent: AgentKind, enabled: Bool) {
        guard let h = hooks[agent] else { return }
        if enabled {
            if let installBlocker {
                notice = installBlocker
                return
            }
            let message: String
            switch agent {
            case .claude:
                message = L("会在 \(Paths.display(h.file)) 的 hooks 里加上大肥鱼管家的钩子（\(h.events.count) 个事件，你自己的钩子和其他设置都不动，写之前先备份）。新开的 Claude Code 会话生效。")
            case .codex:
                message = L("会在 \(Paths.display(h.file)) 里加上大肥鱼管家的钩子（\(h.events.count) 个事件，你自己的钩子不动，写之前先备份）。Codex 下次启动时会请你确认这些新钩子（/hooks），确认后生效。")
            }
            app.tasks.ask(L("打开 \(agent.title) 的状态提醒"), message: message, detail: h.command, button: L("打开")) { [weak self] in
                self?.write(agent) { try AgentHookConfig.install(file: h.file, command: h.command, events: h.events) }
            }
        } else {
            write(agent) { try AgentHookConfig.uninstall(file: h.file) }
        }
    }

    private func write(_ agent: AgentKind, _ body: @escaping () throws -> String?) {
        do {
            let backup = try body()
            notice = backup.map { L("已改好 \(agent.title) 的配置，原来的备份在 \(Paths.display($0))") } ?? L("已改好 \(agent.title) 的配置")
        } catch {
            notice = L("没有改动：\(error.localizedDescription)")
        }
        refreshHooks()
    }

    /// 旧版 Codex 没有钩子：手动写进 config.toml 的那一行（会替换原来的 notify）
    var codexNotifyLine: String { "notify = [\(MCPConfigs.tomlString(Brand.cliPath)), \"hook\", \"codex\"]" }

    // MARK: 调试截图

    #if DEBUG
    /// 示例会话（不读文件、不发通知、不碰配置）
    func loadSample() {
        sample = true
        table.removeAll()
        let now = Date().timeIntervalSince1970
        func add(_ agent: AgentKind, _ id: String, _ cwd: String, _ events: [(String, Double, String?, String?)], app: String? = nil) {
            for (name, ago, kind, text) in events {
                var e = AgentEvent(time: now - ago, agent: agent, session: id, event: name, cwd: cwd, kind: kind)
                if name == "PermissionRequest" {
                    e.tool = "Bash"
                    e.detail = text
                } else {
                    e.reply = text
                }
                e.app = app
                e.appName = app == nil ? nil : "Terminal"
                table.apply(e)
            }
        }
        add(.claude, "a", "/Users/demo/code/demo-web", [("UserPromptSubmit", 300, nil, nil), ("PermissionRequest", 40, nil, "npm run build")],
            app: "com.apple.Terminal")
        add(.codex, "b", "/Users/demo/code/api-server", [("UserPromptSubmit", 120, nil, nil), ("PostToolUse", 10, nil, nil)])
        add(.claude, "c", "/Users/demo/code/notes-app", [("UserPromptSubmit", 900, nil, nil),
            ("Stop", 420, nil, L("改好了：列表页的分页和搜索都接上了新接口，加了 6 个单元测试，全部通过。"))], app: "com.apple.Terminal")
        add(.codex, "d", "/Users/demo/code/scripts", [("UserPromptSubmit", 4000, nil, nil),
            ("StopFailure", 3600, "rate_limit", L("API 出错：请求太频繁，稍后再试"))])
        sessions = table.sorted
        waitingCount = table.waitingCount
        var claude = HookState(present: true, version: "2.1.0", file: AgentHookConfig.claudeSettingsFile(home: "/Users/demo"))
        claude.events = AgentHookConfig.claudeEvents(version: "2.1.0")
        claude.state = .installed
        var codex = HookState(present: true, version: "0.120.0", file: AgentHookConfig.codexHooksFile(home: "/Users/demo"))
        codex.events = AgentHookConfig.codexEvents
        hooks = [.claude: claude, .codex: codex]
        hooksLoaded = true
        app.monitor.agentsColumn = { [weak self] in self?.menuBarColumn }
    }
    #endif
}
