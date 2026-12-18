import Foundation

/// “终端”页开着时让画面跟着动：给要看的每个会话连一个控制模式客户端（%output 只报连着的会话），
/// 窗格有输出就记一笔，攒一下再抓画面（每个窗格最多每秒 10 次：正在看的那个；缩略图每秒 4 次），
/// 只抓页面上看得见的窗格。页面关了就全部断开，不留任何进程和定时器。
///
/// 所有状态都在自己的串行队列上；回调（新画面、结构变了）也在这个队列上调用，调用方自己切回主线程
public final class TmuxLive: @unchecked Sendable {
    public struct Options: Sendable {
        /// 正在看的窗格两次抓画面至少隔多久
        public var focusedInterval: TimeInterval = 0.1
        /// 缩略图
        public var tileInterval: TimeInterval = 0.25
        /// 有输出后先等这么一下再抓：打字的回显和命令的输出往往前后脚到，一起抓（不然抓了回显，输出要等下一个间隔）
        public var settle: TimeInterval = 0.012
        /// 结构变化（窗口增减、改名）攒多久再通知
        public var structureDelay: TimeInterval = 0.15
        /// 最多同时连几个会话（再多的会话只在切到它们时更新）
        public var maxClients = 12
        public init() {}
    }

    private let server: TmuxServer
    private let options: Options
    private let queue = DispatchQueue(label: "app.dafeiyu.terminals.live", qos: .userInitiated)
    private let onScreen: (String, TerminalScreen) -> Void
    private let onStructure: () -> Void

    /// 会话 id → 客户端
    private var clients: [String: TmuxControlClient] = [:]
    /// 要看的窗格 → 它的会话 id
    private var watched: [String: String] = [:]
    private var focused: String?
    /// 正在看的窗格要带多少行历史（0 = 只要可见的部分）
    private var focusedHistory = 0
    private var dirty = Set<String>()
    /// 窗格从什么时候开始有没抓的输出
    private var dirtySince: [String: Date] = [:]
    private var inFlight = Set<String>()
    private var lastCapture: [String: Date] = [:]
    private var timer: DispatchSourceTimer?
    private var timerDeadline: Date?
    private var structureWork: DispatchWorkItem?
    private var active = false
    /// 连不上的会话：一会儿再试（会话刚被关掉时别一直重连）
    private var retryAfter: [String: Date] = [:]

    public init(server: TmuxServer, options: Options = Options(),
                onScreen: @escaping (String, TerminalScreen) -> Void, onStructure: @escaping () -> Void) {
        self.server = server
        self.options = options
        self.onScreen = onScreen
        self.onStructure = onStructure
    }

    /// 页面上看得见哪些窗格、正在看哪一个。会按需连上 / 断开会话的客户端，新出现的窗格马上抓一次
    public func watch(_ panes: [TmuxPane], focused: String?, history: Int = 0) {
        let map = Dictionary(panes.map { ($0.paneID, $0.sessionID) }, uniquingKeysWith: { a, _ in a })
        queue.async { [self] in
            active = true
            let fresh = Set(map.keys).subtracting(watched.keys)
            let historyChanged = history != focusedHistory || focused != self.focused
            watched = map
            self.focused = focused
            focusedHistory = history
            dirty.formIntersection(map.keys)
            reconcileClients()
            for pane in fresh { dirty.insert(pane) }
            if historyChanged, let focused { dirty.insert(focused); lastCapture[focused] = nil }
            pump()
        }
    }

    /// 马上再抓一次（打完字、点了按键之后）
    public func poke(_ pane: String) {
        queue.async { [self] in
            guard watched[pane] != nil else { return }
            dirty.insert(pane)
            pump()
        }
    }

    /// 全部断开（页面看不见了）
    public func stop() {
        queue.async { [self] in
            active = false
            for c in clients.values { c.stop() }
            clients.removeAll()
            watched.removeAll()
            dirty.removeAll()
            inFlight.removeAll()
            timer?.cancel()
            timer = nil
            timerDeadline = nil
            structureWork?.cancel()
            structureWork = nil
        }
    }

    /// 现在连着几个客户端（调试、测试用）
    public func clientCount() -> Int { queue.sync { clients.values.filter(\.isRunning).count } }

    // MARK: 客户端

    private func reconcileClients() {
        var wanted = Set(watched.values)
        // 正在看的那个会话优先；超过上限的会话不连
        if wanted.count > options.maxClients {
            var keep = Set<String>()
            if let f = focused, let s = watched[f] { keep.insert(s) }
            for s in wanted.sorted() where keep.count < options.maxClients { keep.insert(s) }
            wanted = keep
        }
        for (id, c) in clients where !wanted.contains(id) {
            c.stop()
            clients[id] = nil
        }
        let now = Date()
        for id in wanted where clients[id] == nil {
            if let t = retryAfter[id], t > now { continue }
            let client = TmuxControlClient(server: server, session: id, queue: queue, onEvent: { [weak self] e in
                self?.handle(e, from: id)
            }, onExit: { [weak self] in
                self?.clientExited(id)
            })
            do {
                try client.start()
                clients[id] = client
            } catch {
                retryAfter[id] = now.addingTimeInterval(5)
            }
        }
    }

    private func clientExited(_ id: String) {
        guard clients[id] != nil else { return }
        clients[id] = nil
        // 会话没了（或者服务器关了）：通知重新列一遍；还在的话过一会儿重连
        retryAfter[id] = Date().addingTimeInterval(2)
        scheduleStructure()
    }

    private func handle(_ e: TmuxControlEvent, from session: String) {
        guard active else { return }
        switch e {
        case .output(let pane), .paneChanged(let pane):
            guard watched[pane] != nil else { return }
            if dirty.insert(pane).inserted { dirtySince[pane] = Date() }
            pump()
        case .structure:
            scheduleStructure()
        case .exit:
            scheduleStructure()
        case .reply:
            break
        }
    }

    private func scheduleStructure() {
        guard active else { return }
        structureWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active else { return }
            self.onStructure()
        }
        structureWork = work
        queue.asyncAfter(deadline: .now() + options.structureDelay, execute: work)
    }

    // MARK: 抓画面

    private func interval(_ pane: String) -> TimeInterval {
        pane == focused ? options.focusedInterval : options.tileInterval
    }

    /// 能抓的现在就抓；还没到时间的定一个最早到期的时间再来
    private func pump() {
        guard active else { return }
        let now = Date()
        var next: Date?
        for pane in dirty where !inFlight.contains(pane) {
            let due = max((lastCapture[pane] ?? .distantPast).addingTimeInterval(interval(pane)),
                          (dirtySince[pane] ?? .distantPast).addingTimeInterval(options.settle))
            if due <= now {
                capture(pane)
            } else {
                next = min(next ?? due, due)
            }
        }
        if let next { schedule(at: next) }
    }

    private func schedule(at date: Date) {
        if let d = timerDeadline, d <= date { return }
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + max(0, date.timeIntervalSinceNow), leeway: .milliseconds(15))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.timer = nil
            self.timerDeadline = nil
            self.pump()
        }
        timer = t
        timerDeadline = date
        t.resume()
    }

    private func capture(_ pane: String) {
        guard let session = watched[pane] else { return }
        // 用这个会话的客户端发；它没连上就用随便哪个（capture-pane 指定了窗格，哪个客户端发都一样）
        guard let client = clients[session].flatMap({ $0.isRunning ? $0 : nil }) ?? clients.values.first(where: \.isRunning) else {
            // 一个客户端都没有：直接跑一次 tmux（很少见：刚建好的会话还没连上）
            dirty.remove(pane)
            lastCapture[pane] = Date()
            let history = pane == focused ? focusedHistory : 0
            let server = server
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let text = server.capture(pane, history: history) else { return }
                let screen = TerminalScreen(lines: TerminalANSI.parse(text), width: 0, height: 0)
                self?.queue.async { if self?.watched[pane] != nil { self?.onScreen(pane, screen) } }
            }
            return
        }
        let history = pane == focused ? focusedHistory : 0
        guard let captureCmd = Tmux.captureCommand(pane: pane, history: history), let cursorCmd = Tmux.cursorCommand(pane: pane) else { return }
        dirty.remove(pane)
        dirtySince[pane] = nil
        inFlight.insert(pane)
        lastCapture[pane] = Date()
        var captured: [String]?
        client.send(captureCmd) { ok, lines in captured = ok ? lines : nil }
        client.send(cursorCmd) { [weak self] ok, lines in
            guard let self else { return }
            self.inFlight.remove(pane)
            if let captured, self.watched[pane] != nil {
                self.publish(pane, captured: captured, cursor: ok ? lines.first : nil, history: history)
            }
            if !self.dirty.isEmpty { self.pump() }
        }
    }

    private func publish(_ pane: String, captured: [String], cursor: String?, history: Int) {
        // 解析放在别的线程：一屏几十行很快，带着几千行历史时也不卡住这个队列
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // 每一行都补上换行：最后一行是空行时也算一行
            let text = captured.isEmpty ? "" : captured.joined(separator: "\n") + "\n"
            var screen = TerminalScreen(lines: TerminalANSI.parse(text), width: 0, height: 0)
            if let c = cursor.flatMap(Tmux.parseCursor) {
                screen.width = c.width
                screen.height = c.height
                screen.alternate = c.alternate
                screen.historySize = c.history
                screen.historyLines = max(0, screen.lines.count - c.height)
                if c.visible {
                    screen.cursorX = c.x
                    screen.cursorY = c.y
                }
            }
            self?.queue.async {
                guard let self, self.watched[pane] != nil else { return }
                self.onScreen(pane, screen)
            }
        }
    }
}
