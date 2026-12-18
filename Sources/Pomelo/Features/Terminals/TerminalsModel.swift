import AppKit
import Observation
import PomeloCore

// “终端”页（实验）：大肥鱼管家自己的 tmux 服务器（tmux -L dafeiyu）上的终端，按 项目 → worktree 分组，
// 一面墙的实时缩略画面，点进去是一个能直接打字的大画面（TerminalCanvas）；随时在 iTerm 里接上。
// 终端模拟交给 tmux（解析程序的输出、维护画面和历史），这里只管理、显示和把按键送过去。
//
// 不费电：页面看不见时什么都不跑（没有控制模式客户端、没有定时器）；看得见时靠 tmux 控制模式通知（见 TmuxLive），
// 只抓页面上露出来的窗格；所有 tmux 命令都在后台线程上跑，不卡界面。

/// 一个窗格的画面。每个窗格一个盒子：一个窗格的画面变了，只有它那一块重画
@MainActor
@Observable
final class TerminalScreenBox {
    var screen: TerminalScreen?
}

@MainActor
@Observable
final class TerminalsModel {
    enum Availability: Equatable { case unknown, missing, ready }

    /// 墙上显示哪些终端：全部，或者某个工作区（文件夹）的
    enum Filter: Hashable {
        case all
        case workspace(String)
    }

    /// 新终端里跑什么
    enum Kind: Equatable {
        case shell
        case agent(CodingAgent)
    }

    struct RenameRequest: Identifiable {
        let id = UUID()
        let pane: TmuxPane
        var name: String
    }

    private(set) var availability: Availability = .unknown
    private(set) var tmuxPath: String?
    private(set) var panes: [TmuxPane] = []
    private(set) var projects: [TerminalProject] = []
    private(set) var loaded = false
    private(set) var loading = false
    /// 终端里找得到的 AI 编程工具（新终端菜单里只列这些）
    private(set) var agentPaths: [CodingAgent: String] = [:]
    var filter: Filter = .all { didSet { if filter != oldValue { rewatch() } } }
    /// 点开的那个窗格
    var focused: String? {
        didSet {
            guard focused != oldValue else { return }
            rewatch()
        }
    }
    var notice: String?
    var noticeIsFailure = false
    var closeRequest: TmuxPane?
    var renameRequest: RenameRequest?
    /// 正在建新终端
    private(set) var creating = false

    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private var server: TmuxServer?
    /// 服务器的 socket 路径（$TMUX 里的那个）：认钩子记下的窗格、在 iTerm 里接上时用
    @ObservationIgnored private(set) var socketPath: String?
    @ObservationIgnored private var live: TmuxLive?
    @ObservationIgnored private var boxes: [String: TerminalScreenBox] = [:]
    @ObservationIgnored private var visible = false
    @ObservationIgnored private var resolving = false
    /// 找到 tmux 以后要接着做的事（页面还没打开时就有人要建终端）
    @ObservationIgnored private var resolveWaiters: [() -> Void] = []
    @ObservationIgnored private var refreshQueued = false
    /// 刷新完以后要点开的窗格（通知、链接过来时窗格列表可能还没读）
    @ObservationIgnored private var pendingFocus: String?
    /// 在 iTerm 里接上前先切窗口、窗格（按顺序跑）
    @ObservationIgnored private let sendQueue = DispatchQueue(label: "app.dafeiyu.terminals.send", qos: .userInitiated)
    @ObservationIgnored private var matchCache: (sessions: [AgentSession], panes: [TmuxPane], result: [String: AgentSession])?
    /// 调试截图用的示例数据：不跑 tmux
    @ObservationIgnored private(set) var sample = false
    /// 调试截图：页面画在屏幕外的窗口里（主窗口不在屏幕上也照常更新）
    @ObservationIgnored var debugOffscreenWindow = false
    /// 用终端打开 .command 文件（在 iTerm 里接上）。测试、截图时换掉，不真的开窗口
    @ObservationIgnored var commandFileOpener: ((String) -> Void)?

    init(app: AppModel) { self.app = app }

    // MARK: 页面出现 / 消失

    func appear() {
        visible = true
        guard !sample else { return }
        if availability == .unknown || server == nil { resolve() } else { refresh() }
    }

    func disappear() {
        visible = false
        live?.stop()
    }

    /// 主窗口被挡住、收起时也停下来
    func windowOnScreenChanged(_ onScreen: Bool) {
        guard visible || onScreen else { return }
        if onScreen {
            if visible { rewatch() }
        } else {
            live?.stop()
        }
    }

    /// 找 tmux（登录 shell 的 PATH 里），写好配置
    private func resolve(then: (() -> Void)? = nil) {
        if let then { resolveWaiters.append(then) }
        guard !resolving else { return }
        resolving = true
        let cached = app.devEnv.env
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            let tmux = env.which("tmux") ?? Shell.which("tmux")
            var agents: [CodingAgent: String] = [:]
            for a in CodingAgent.allCases { if let p = env.which(a.command) { agents[a] = p } }
            var server: TmuxServer?
            if let tmux {
                let conf = (try? Tmux.writeConfig(to: Tmux.defaultConfigFile)) ?? Tmux.defaultConfigFile
                server = TmuxServer(tmux: tmux, configFile: conf, environment: env.variables)
            }
            let found = server, paths = agents
            await MainActor.run {
                self.resolving = false
                self.agentPaths = paths
                self.tmuxPath = tmux
                if let found {
                    self.use(found)
                } else {
                    self.availability = .missing
                    self.loaded = true
                }
                let waiters = self.resolveWaiters
                self.resolveWaiters.removeAll()
                for w in waiters { w() }
            }
        }
    }

    private func use(_ server: TmuxServer) {
        live?.stop()
        self.server = server
        availability = .ready
        live = TmuxLive(server: server, onScreen: { [weak self] pane, screen in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.received(pane, screen) } }
        }, onStructure: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.refresh() } }
        })
        refresh()
    }

    /// 重新找一次 tmux（装好以后点“重新检测”）
    func recheck() {
        availability = .unknown
        server = nil
        resolve()
    }

    // MARK: 列表

    /// 重新列一遍窗格，分组
    func refresh() {
        guard !sample, let server else { return }
        if loading {
            refreshQueued = true
            return
        }
        loading = true
        let repoNames = Dictionary(app.repos.repos.filter { !$0.isWorktree }.map { ($0.path, $0.name) }, uniquingKeysWith: { a, _ in a })
        let needSocket = socketPath == nil
        Task.detached(priority: .userInitiated) {
            let list = server.listPanes()
            let socket = needSocket && list?.isEmpty == false ? server.socketPath() : nil
            let groups = TerminalWorkspaces.group(panes: list ?? [], checkout: TerminalWorkspaces.checkout(containing:), repoNames: repoNames)
            await MainActor.run {
                self.loading = false
                if let socket { self.socketPath = socket }
                if let list {
                    if list != self.panes { self.panes = list }
                    if groups != self.projects { self.projects = groups }
                } else {
                    self.show(L("读不到 tmux 的终端列表（tmux 没有响应）"), failure: true)
                }
                self.loaded = true
                self.afterRefresh()
                if self.refreshQueued {
                    self.refreshQueued = false
                    self.refresh()
                }
            }
        }
    }

    private func afterRefresh() {
        let ids = Set(panes.map(\.paneID))
        if let p = pendingFocus, ids.contains(p) {
            pendingFocus = nil
            focused = p
        }
        if let f = focused, !ids.contains(f) { focused = nil }
        if case .workspace(let path) = filter, !projects.contains(where: { $0.workspaces.contains { $0.path == path } }) { filter = .all }
        for id in boxes.keys where !ids.contains(id) { boxes[id] = nil }
        rewatch()
    }

    /// 墙上现在显示的窗格
    var wallPanes: [TmuxPane] {
        let order = projects.flatMap { $0.workspaces.flatMap(\.panes) }
        let byID = Dictionary(panes.map { ($0.paneID, $0) }, uniquingKeysWith: { a, _ in a })
        switch filter {
        case .all: return order.compactMap { byID[$0] }
        case .workspace(let path):
            let ws = projects.lazy.flatMap(\.workspaces).first { $0.path == path }
            return (ws?.panes ?? []).compactMap { byID[$0] }
        }
    }

    var focusedPane: TmuxPane? { focused.flatMap { f in panes.first { $0.paneID == f } } }

    func workspace(of pane: TmuxPane) -> (project: TerminalProject, workspace: TerminalWorkspace)? {
        for p in projects { if let w = p.workspaces.first(where: { $0.panes.contains(pane.paneID) }) { return (p, w) } }
        return nil
    }

    /// 选中的工作区（新终端开在这里）
    var selectedWorkspace: TerminalWorkspace? {
        guard case .workspace(let path) = filter else { return nil }
        return projects.lazy.flatMap(\.workspaces).first { $0.path == path }
    }

    // MARK: 画面

    func box(_ pane: String) -> TerminalScreenBox {
        if let b = boxes[pane] { return b }
        let b = TerminalScreenBox()
        boxes[pane] = b
        return b
    }

    private func received(_ pane: String, _ screen: TerminalScreen) {
        guard visible else { return }
        let b = box(pane)
        if b.screen != screen { b.screen = screen }
    }

    /// 告诉 TmuxLive 现在看得见哪些窗格
    private func rewatch() {
        guard visible, !sample, let live, app.mainWindowOnScreen || debugOffscreenWindow else { return }
        if let f = focusedPane {
            live.watch([f], focused: f.paneID)
        } else {
            live.watch(wallPanes, focused: nil)
        }
    }

    // MARK: 智能体

    /// 窗格 → 在里面跑的 Claude Code / Codex 会话（钩子记下的 $TMUX_PANE）
    func agent(for pane: TmuxPane) -> AgentSession? {
        matches()[pane.paneID]
    }

    private func matches() -> [String: AgentSession] {
        let sessions = app.agentSessions.sessions
        if let c = matchCache, c.sessions == sessions, c.panes == panes { return c.result }
        let result = sample ? sampleAgents : TerminalAgentMatch.match(panes: panes, sessions: sessions, socketPath: socketPath)
        matchCache = (sessions, panes, result)
        return result
    }

    /// 这个智能体会话是不是在我们的终端里（通知、会话列表点进来时直接打开它）
    func ownsPane(_ s: AgentSession) -> String? {
        guard let pane = s.tmuxPane, Tmux.isOurSocket(s.tmuxSocket, knownPath: socketPath) else { return nil }
        return pane
    }

    /// 从通知、会话列表、链接打开某个窗格
    func reveal(pane: String) {
        app.section = .terminals
        app.openMainWindow()
        if panes.contains(where: { $0.paneID == pane }) {
            filter = .all
            focused = pane
        } else {
            pendingFocus = pane
            if loaded { refresh() }
        }
    }

    // MARK: 新建

    /// 在某个文件夹开一个新终端：这个文件夹已经有会话就在里面新开一个窗口，没有就新建一个会话（名字 dfy-<仓库>-<worktree>）
    func newTerminal(in directory: String, kind: Kind = .shell, focus: Bool = true, completion: ((Result<String, Error>) -> Void)? = nil) {
        let command: [String]
        var agentName: String?
        switch kind {
        case .shell: command = []
        case .agent(let a):
            guard let exe = agentPaths[a] else {
                show(L("终端里找不到 \(a.command) 命令"), failure: true)
                return
            }
            command = TerminalLaunch.agentCommand(executable: exe, shell: LoginEnvironment.userShell)
            agentName = a.rawValue
        }
        create(in: directory, command: command, agent: agentName, focus: focus, completion: completion)
    }

    /// 在新终端里运行一个脚本（任务交给 AI 时写好的 .command），返回窗格 id
    func launchScript(_ script: String, in directory: String, agent: CodingAgent, completion: @escaping (Result<String, Error>) -> Void) {
        create(in: directory, command: TerminalLaunch.scriptCommand(script), agent: agent.rawValue, focus: true, completion: completion)
    }

    /// reuse：这个文件夹已经有会话时不新开，点开它的第一个终端（项目页的“在终端页里打开”）
    private func create(in directory: String, command: [String], agent: String?, focus: Bool, reuse: Bool = false,
                        completion: ((Result<String, Error>) -> Void)?) {
        guard !sample else { return }
        guard let server else {
            // 页面还没打开过（任务交给 AI、项目页“打开终端”先到）：先在后台找 tmux，找到了再建
            if availability != .missing {
                resolve { [weak self] in
                    guard let self else { return }
                    if self.server != nil {
                        self.create(in: directory, command: command, agent: agent, focus: focus, reuse: reuse, completion: completion)
                    } else {
                        self.show(TmuxError.notInstalled.description, failure: true)
                        completion?(.failure(TmuxError.notInstalled))
                    }
                }
            } else {
                show(TmuxError.notInstalled.description, failure: true)
                completion?(.failure(TmuxError.notInstalled))
            }
            return
        }
        creating = true
        let repoNames = Dictionary(app.repos.repos.filter { !$0.isWorktree }.map { ($0.path, $0.name) }, uniquingKeysWith: { a, _ in a })
        Task.detached(priority: .userInitiated) {
            let result = Result { () throws -> String in
                let sessions = server.listSessions() ?? []
                let pane: String
                if let existing = sessions.first(where: { $0.workspace == directory }) {
                    if reuse, let first = (server.listPanes() ?? []).filter({ $0.sessionID == existing.id })
                        .min(by: { ($0.windowIndex, $0.paneIndex) < ($1.windowIndex, $1.paneIndex) }) {
                        return first.paneID
                    }
                    pane = try server.newWindow(session: existing.name, directory: directory, command: command)
                } else {
                    let checkout = TerminalWorkspaces.checkout(containing: directory)
                    let repo = checkout.map { repoNames[$0.mainRepo] ?? Paths.name($0.mainRepo) }
                    let name = Tmux.sessionName(repo: repo, checkout: checkout.map { Paths.name($0.path) }, directory: directory,
                                                taken: Set(sessions.map(\.name)))
                    pane = try server.newSession(name: name, directory: directory, command: command)
                    try? server.setSessionOption(name, "@dfy_dir", directory)
                }
                if let agent {
                    try? server.setPaneOption(pane, "@dfy_agent", agent)
                    // 智能体的窗格：进程退出后画面留着（脚本本来就会退回 shell，这是万一 shell 也退出时的保险）
                    try? server.setPaneOption(pane, "remain-on-exit", "on")
                }
                return pane
            }
            await MainActor.run {
                self.creating = false
                switch result {
                case .success(let pane):
                    if focus {
                        self.filter = .all
                        self.pendingFocus = pane
                    }
                    self.refresh()
                case .failure(let e):
                    self.show((e as? TmuxError)?.description ?? e.localizedDescription, failure: true)
                }
                completion?(result)
            }
        }
    }

    /// 项目页的“在终端页里打开”：这个文件夹已经有终端就点开它，没有就新开一个
    func openWorkspace(_ directory: String) {
        app.section = .terminals
        app.openMainWindow()
        if let pane = panes.first(where: { ($0.workspace ?? "") == directory }) ?? wallPanesIn(directory).first {
            filter = .workspace(workspace(of: pane)?.workspace.path ?? directory)
            focused = pane.paneID
            return
        }
        create(in: directory, command: [], agent: nil, focus: true, reuse: true, completion: nil)
    }

    private func wallPanesIn(_ directory: String) -> [TmuxPane] {
        let ws = projects.lazy.flatMap(\.workspaces).first { $0.path == directory }
        return (ws?.panes ?? []).compactMap { id in panes.first { $0.paneID == id } }
    }

    // MARK: 输入（大画面里直接打字）

    /// 智能体的命令名（窗格里跑着它们时 ⇧回车是换行不发送）
    static let agentCommands = Set(CodingAgent.allCases.map { $0.command.lowercased() })

    /// 送字、送键（从控制模式客户端发，按顺序到）
    func send(_ inputs: [TmuxInput], to pane: String) {
        guard !sample, let live else { return }
        live.send(inputs, to: pane) { [weak self] error in self?.report(error) }
    }

    /// 原样的字节（鼠标滚轮的转义序列）
    func sendBytes(_ bytes: [UInt8], to pane: String) {
        guard !sample else { return }
        live?.sendBytes(bytes, to: pane)
    }

    /// ⌘V：整段贴进去
    func paste(_ text: String, to pane: String) {
        guard !sample, let live else { return }
        live.paste(text, to: pane) { [weak self] error in self?.report(error) }
    }

    /// 大画面放得下 cols × rows：让窗口变成这么大（窗口里拆了几个窗格时，按这个窗格差多少把整个窗口放大 / 缩小）
    func fit(pane: String, cols: Int, rows: Int) {
        guard !sample, let live, let p = panes.first(where: { $0.paneID == pane }) else { return }
        let s = boxes[pane]?.screen
        let paneWidth = s.map { $0.width > 0 ? $0.width : p.width } ?? p.width
        let paneHeight = s.map { $0.height > 0 ? $0.height : p.height } ?? p.height
        let windowWidth = s.map { $0.windowWidth > 0 ? $0.windowWidth : paneWidth } ?? paneWidth
        let windowHeight = s.map { $0.windowHeight > 0 ? $0.windowHeight : paneHeight } ?? paneHeight
        let w = max(20, windowWidth + cols - paneWidth), h = max(5, windowHeight + rows - paneHeight)
        live.resize(window: p.windowID, pane: pane, cols: min(w, 1000), rows: min(h, 500)) { [weak self] error in self?.report(error) }
    }

    /// 大画面往上翻时读历史
    func fetchHistory(pane: String, start: Int, end: Int, completion: @escaping (TmuxHistoryChunk?) -> Void) {
        #if DEBUG
        if sample {
            let h = boxes[pane]?.screen?.historySize ?? 0
            let first = h + max(start, -h)
            let lines = (first..<max(first, h + end + 1)).map { TerminalSamples.historyLine($0) }
            DispatchQueue.main.async { completion(TmuxHistoryChunk(historySize: h, width: 120, firstRow: first, lines: lines)) }
            return
        }
        #endif
        guard let live else { completion(nil); return }
        live.history(pane: pane, start: start, end: end) { chunk in
            DispatchQueue.main.async { completion(chunk) }
        }
    }

    /// 全选以后复制：整段历史和画面重新读一遍（折行的接回一行），放进剪贴板
    func copyAll(pane: String) {
        guard !sample, let server else { return }
        Task.detached(priority: .userInitiated) {
            let r = server.run(["capture-pane", "-p", "-J", "-S", "-", "-E", "-", "-t", pane])
            let text = r.stdout.split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
                .joined(separator: "\n").trimmingCharacters(in: .newlines)
            await MainActor.run {
                guard r.ok else {
                    self.show(Tmux.errorText(r), failure: true)
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }

    /// tmux 回的错误显示在页面上（在别的线程上回来，切回主线程）
    private nonisolated func report(_ error: String?) {
        guard let error else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { self.show(L("tmux 出错：\(error)"), failure: true) } }
    }

    // MARK: 操作

    /// 在 iTerm / 终端里接上这个窗格所在的会话（选的是哪个终端就用哪个；只认得 终端 和 iTerm，别的交给系统的“终端”）
    func attachInTerminal(_ pane: TmuxPane) {
        guard let tmux = tmuxPath ?? server?.tmux else { return }
        let command = Tmux.attachCommand(tmux: tmux, socketPath: socketPath, socketName: server?.socketName ?? TmuxServer.defaultSocketName,
                                         session: pane.session)
        // 先切到这个窗口和窗格，接上时看到的就是它；窗口大小交回给接上的客户端（大画面改过的大小不跟着 iTerm 的窗口走）
        if let server, !sample {
            let target = pane.paneID, window = pane.windowID
            sendQueue.async {
                _ = server.run(["select-window", "-t", target])
                _ = server.run(["select-pane", "-t", target])
                if let args = Tmux.followClientSizeArguments(window: window) { _ = server.run(args) }
            }
        }
        guard let file = try? ScriptCommands.terminalCommandFile(cwd: nil, command: command, keepOpen: false) else {
            show(L("没能写出临时脚本"), failure: true)
            return
        }
        if let opener = commandFileOpener { opener(file) } else { app.repos.openCommandFile(file) }
    }

    /// 关闭：窗格里还有程序在跑时先问一句
    func requestClose(_ pane: TmuxPane) {
        if pane.dead || pane.isIdleShell { close(pane) } else { closeRequest = pane }
    }

    func close(_ pane: TmuxPane) {
        closeRequest = nil
        guard let server, !sample else { return }
        if focused == pane.paneID { focused = nil }
        let id = pane.paneID
        Task.detached(priority: .userInitiated) {
            let outcome = Result { try server.killPane(id) }
            await MainActor.run {
                if case .failure(let e) = outcome { self.show((e as? TmuxError)?.description ?? e.localizedDescription, failure: true) }
                self.refresh()
            }
        }
    }

    func rename(_ r: RenameRequest) {
        renameRequest = nil
        guard let server, !sample else { return }
        let window = r.pane.windowID, name = r.name
        Task.detached(priority: .userInitiated) {
            let outcome = Result { try server.renameWindow(window, to: name) }
            await MainActor.run {
                if case .failure(let e) = outcome { self.show((e as? TmuxError)?.description ?? e.localizedDescription, failure: true) }
                self.refresh()
            }
        }
    }

    func show(_ text: String, failure: Bool = false) {
        notice = text
        noticeIsFailure = failure
    }

    // MARK: 示例（调试截图）

    @ObservationIgnored private var sampleAgents: [String: AgentSession] = [:]

    #if DEBUG
    /// 调试：换成一个一次性的 tmux 服务器（terminals-live 用，不碰正式的 dafeiyu）
    func debugUse(_ server: TmuxServer, socketPath: String?) {
        tmuxPath = server.tmux
        self.socketPath = socketPath
        use(server)
    }

    /// 调试：没有 tmux 时的样子
    func debugMissing() {
        sample = true
        availability = .missing
        loaded = true
    }

    /// 调试：现在连着几个控制模式客户端
    var debugClientCount: Int { live?.clientCount() ?? 0 }

    /// 示例终端：编的仓库、编的画面（不跑 tmux、不读任何真的终端内容）
    func loadSample(focus: String? = nil) {
        sample = true
        visible = true
        availability = .ready
        tmuxPath = "/opt/homebrew/bin/tmux"
        agentPaths = [.claude: "/usr/local/bin/claude", .codex: "/usr/local/bin/codex"]
        let code = Paths.join(Paths.home, "code"), wt = Paths.join(Paths.home, "worktrees/demo-app")
        func pane(_ id: String, _ session: String, _ sid: String, window: Int, path: String, command: String, title: String = "",
                  agent: String? = nil, workspace: String, minutesAgo: Double) -> TmuxPane {
            var p = TmuxPane(session: session, sessionID: sid, windowID: "@\(id.dropFirst())", windowIndex: window, windowName: command,
                             paneID: id, path: path, command: command, pid: 0, width: 120, height: 34, title: title, host: "mac")
            p.agent = agent
            p.workspace = workspace
            p.activity = Date().addingTimeInterval(-minutesAgo * 60)
            return p
        }
        panes = [
            pane("%1", "dfy-demo-app", "$0", window: 1, path: Paths.join(code, "demo-app"), command: "zsh", workspace: Paths.join(code, "demo-app"), minutesAgo: 3),
            pane("%2", "dfy-demo-app-fix-login", "$1", window: 1, path: Paths.join(wt, "fix-login"), command: "claude",
                 title: "✳ Fix login timeout", agent: "claude", workspace: Paths.join(wt, "fix-login"), minutesAgo: 0.2),
            pane("%3", "dfy-demo-app-fix-login", "$1", window: 2, path: Paths.join(wt, "fix-login"), command: "npm", workspace: Paths.join(wt, "fix-login"), minutesAgo: 0.5),
            pane("%4", "dfy-notes-api", "$2", window: 1, path: Paths.join(code, "notes-api"), command: "codex", agent: "codex",
                 workspace: Paths.join(code, "notes-api"), minutesAgo: 12),
            pane("%5", "dfy-scratch", "$3", window: 1, path: "/tmp/scratch", command: "zsh", workspace: "/tmp/scratch", minutesAgo: 40),
        ]
        let checkouts: [String: TerminalCheckout] = [
            Paths.join(code, "demo-app"): TerminalCheckout(path: Paths.join(code, "demo-app"), mainRepo: Paths.join(code, "demo-app"), branch: "main"),
            Paths.join(wt, "fix-login"): TerminalCheckout(path: Paths.join(wt, "fix-login"), mainRepo: Paths.join(code, "demo-app"), branch: "fix-login"),
            Paths.join(code, "notes-api"): TerminalCheckout(path: Paths.join(code, "notes-api"), mainRepo: Paths.join(code, "notes-api"), branch: "feat/search"),
        ]
        projects = TerminalWorkspaces.group(panes: panes, checkout: { checkouts[$0] }, repoNames: [:])
        let now = Date().timeIntervalSince1970
        var table = AgentSessionTable()
        table.apply(AgentEvent(time: now - 300, agent: .claude, session: "sa", event: "UserPromptSubmit", tmuxPane: "%2", tmuxSocket: "/tmp/tmux-501/dafeiyu"))
        var ask = AgentEvent(time: now - 12, agent: .claude, session: "sa", event: "PermissionRequest", tool: "Bash", detail: "npm test -- --watch=false")
        ask.tmuxPane = "%2"
        table.apply(ask)
        table.apply(AgentEvent(time: now - 900, agent: .codex, session: "sb", event: "UserPromptSubmit", tmuxPane: "%4", tmuxSocket: "/tmp/tmux-501/dafeiyu"))
        table.apply(AgentEvent(time: now - 700, agent: .codex, session: "sb", event: "Stop", reply: "Added the search endpoint and tests.", tmuxPane: "%4"))
        sampleAgents = Dictionary(uniqueKeysWithValues: table.sorted.compactMap { s in s.tmuxPane.map { ($0, s) } })
        for (id, text) in TerminalSamples.screens {
            var s = TerminalScreen(lines: TerminalANSI.parse(text), width: 120, height: 34)
            if id == "%1" || id == "%5" { s.cursorY = s.lines.count - 1; s.cursorX = s.lines.last?.columns ?? 0 }  // 光标停在提示符后面
            // 第一个终端带一段编的历史：大画面里有滚动条，往上翻得到
            if id == "%1" { s.historySize = 240 }
            box(id).screen = s
        }
        loaded = true
        focused = focus
    }
    #endif
}

#if DEBUG
/// 示例画面（编的，不是任何真的终端内容）
enum TerminalSamples {
    static let esc = "\u{1B}"
    static func c(_ code: String) -> String { "\(esc)[\(code)m" }

    static var screens: [String: String] {
        let reset = c("0"), dim = c("2"), bold = c("1"), green = c("32"), cyan = c("36"), yellow = c("33"), red = c("31"),
            gray = c("90"), magenta = c("35"), blue = c("38;2;122;162;247"), orange = c("38;5;209"), inv = c("7")
        let prompt = "\(c("1;38;2;183;189;248"))~/code/demo-app\(reset) \(green)main\(reset) \(magenta)❯\(reset) "
        let shell = [
            "\(prompt)git status --short",
            " \(yellow)M\(reset) src/routes/login.ts",
            " \(yellow)M\(reset) src/session/timeout.ts",
            "\(red)??\(reset) src/session/timeout.test.ts",
            "\(prompt)git log --oneline -3",
            "\(yellow)a41c2e9\(reset) Redirect to login after session timeout",
            "\(yellow)9b07d13\(reset) Add session expiry banner",
            "\(yellow)5e2f8aa\(reset) Bump dependencies",
            "\(prompt)",
        ].joined(separator: "\n")
        /// 框线：按看得见的字数补空格，右边的竖线对齐
        func box(_ rows: [String], width: Int = 62) -> [String] {
            func visible(_ t: String) -> Int { TerminalANSI.parse(t).first?.text.count ?? 0 }
            let bar = String(repeating: "─", count: width)
            return ["\(orange)╭\(bar)╮\(reset)"]
                + rows.map { r in "\(orange)│\(reset) " + r + String(repeating: " ", count: max(0, width - 1 - visible(r))) + "\(orange)│\(reset)" }
                + ["\(orange)╰\(bar)╯\(reset)"]
        }
        let claude = (box(["\(bold)* Welcome to the coding agent\(reset)", "  \(dim)cwd: ~/worktrees/demo-app/fix-login\(reset)"])
            + ["",
               "\(gray)>\(reset) Fix the login timeout redirect (task k3f9a)",
               "",
               "\(green)●\(reset) I'll make the session timeout send users back to /login with",
               "  the page they were on, then add a test.",
               "",
               "\(green)●\(reset) \(bold)Update\(reset)(src/session/timeout.ts)",
               "  └ Updated with \(green)12 additions\(reset) and \(red)3 removals\(reset)",
               ""]
            + box(["\(bold)Bash command\(reset)", "", "  npm test -- --watch=false", "  \(dim)Run the unit tests\(reset)", "",
                   "Do you want to proceed?", "\(cyan)> 1. Yes\(reset)", "  2. Yes, and don't ask again for npm test",
                   "  3. No, and tell me what to do differently \(dim)(esc)\(reset)"])).joined(separator: "\n")
        let tests = [
            "\(gray)> demo-app@1.4.0 test\(reset)",
            "\(gray)> vitest run\(reset)",
            "",
            " \(c("1;46;30")) RUN \(reset) \(cyan)v2.1.4\(reset) \(gray)~/worktrees/demo-app/fix-login\(reset)",
            "",
            " \(green)✓\(reset) src/session/timeout.test.ts \(gray)(4 tests)\(reset) \(yellow)38ms\(reset)",
            " \(green)✓\(reset) src/routes/login.test.ts \(gray)(9 tests)\(reset) \(yellow)112ms\(reset)",
            " \(green)✓\(reset) src/api/client.test.ts \(gray)(12 tests)\(reset) \(yellow)64ms\(reset)",
            " \(red)×\(reset) src/routes/redirect.test.ts \(gray)(3 tests | 1 failed)\(reset)",
            "   \(red)→ keeps the return path after timeout\(reset)",
            "",
            "\(c("1;41;97")) FAIL \(reset) src/routes/redirect.test.ts > keeps the return path",
            "\(red)AssertionError\(reset): expected \(green)'/login?next=%2Fsettings'\(reset)",
            "  to be \(red)'/login'\(reset)",
            "",
            " \(dim)Test Files\(reset)  \(red)1 failed\(reset) | \(green)3 passed\(reset) (4)",
            " \(dim)     Tests\(reset)  \(red)1 failed\(reset) | \(green)27 passed\(reset) (28)",
        ].joined(separator: "\n")
        let codex = [
            "\(blue)▌\(reset) \(bold)Add full-text search to /notes\(reset)",
            "",
            "\(gray)• Explored\(reset)",
            "  \(gray)└ Read\(reset) internal/notes/store.go, internal/http/routes.go",
            "\(gray)• Edited\(reset) internal/notes/search.go \(green)(+86\(reset) \(red)-0)\(reset)",
            "\(gray)• Ran\(reset) go test ./...",
            "  \(gray)└\(reset) \(green)ok\(reset)  notes-api/internal/notes  0.412s",
            "",
            "Added the search endpoint (GET /notes?q=) with an index",
            "on title and body, plus tests for ranking and paging.",
            "",
            "\(inv) ⏎ send \(reset) \(dim)⌃J newline  ⌃C quit  58% context left\(reset)",
        ].joined(separator: "\n")
        let scratch = [
            "\(c("1;38;2;183;189;248"))/tmp/scratch\(reset) \(magenta)❯\(reset) ls -la",
            "total 24",
            "drwxr-xr-x  5 demo  wheel  160 Dec 18 10:02 \(blue).\(reset)",
            "drwxrwxrwt 12 root  wheel  384 Dec 18 10:01 \(blue)..\(reset)",
            "-rw-r--r--  1 demo  wheel  412 Dec 18 10:02 notes.md",
            "-rwxr-xr-x  1 demo  wheel  988 Dec 18 10:02 \(green)try.sh\(reset)",
            "\(c("1;38;2;183;189;248"))/tmp/scratch\(reset) \(magenta)❯\(reset) ",
        ].joined(separator: "\n")
        return ["%1": shell, "%2": claude, "%3": tests, "%4": codex, "%5": scratch]
    }

    /// 编的历史：第 row 行（从最早的数起）
    static func historyLine(_ row: Int) -> TerminalLine {
        let reset = c("0"), green = c("32"), gray = c("90"), magenta = c("35")
        let prompt = "\(c("1;38;2;183;189;248"))~/code/demo-app\(reset) \(green)main\(reset) \(magenta)❯\(reset) "
        let text: String
        switch row % 4 {
        case 0: text = "\(prompt)npm run build -- --step \(row / 4 + 1)"
        case 1: text = "\(gray)> demo-app@1.4.0 build\(reset)"
        case 2: text = " \(green)✓\(reset) step \(row / 4 + 1) · " + L("编译 \(12 + row % 9) 个文件") + " \(gray)(\(40 + row % 37)ms)\(reset)"
        default: text = ""
        }
        return TerminalANSI.parse(text).first ?? TerminalLine()
    }
}
#endif
