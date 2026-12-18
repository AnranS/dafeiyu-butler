import Foundation

/// “终端”页开着时让画面跟着动：给要看的每个会话连一个控制模式客户端（%output 只报连着的会话），
/// 窗格有输出就记一笔，攒一下再抓画面（每个窗格最多每秒 10 次：正在看的那个；缩略图每秒 4 次），
/// 只抓页面上看得见的窗格。页面关了就全部断开，不留任何进程和定时器。
///
/// 所有状态都在自己的串行队列上；回调（新画面、结构变了）也在这个队列上调用，调用方自己切回主线程
public final class TmuxLive: @unchecked Sendable {
    public struct Options: Sendable {
        /// 正在看的窗格两次抓画面至少隔多久（每秒最多 60 次，和屏幕刷新一样快：打字的回显马上看得到）
        public var focusedInterval: TimeInterval = 1.0 / 60
        /// 缩略图
        public var tileInterval: TimeInterval = 0.25
        /// 有输出后先等这么一下再抓：打字的回显和命令的输出往往前后脚到，一起抓（不然抓了回显，输出要等下一个间隔）
        public var settle: TimeInterval = 0.012
        /// 正在看的窗格等得短一点（打字的回显要快）
        public var focusedSettle: TimeInterval = 0.004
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
    /// 没有客户端时（很少见）退回跑 tmux 进程：按顺序一个个跑
    private let fallbackQueue = DispatchQueue(label: "app.dafeiyu.terminals.live.fallback", qos: .userInitiated)
    private var pasteCounter = 0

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
        queue.async { [self] in markDirty(pane) }
    }

    private func markDirty(_ pane: String) {
        guard watched[pane] != nil else { return }
        dirty.insert(pane)
        pump()
    }

    // MARK: 送字、粘贴、改大小、读历史
    // 都从控制模式客户端发（打一个字不用开一个 tmux 进程，前后顺序也不会乱）；一个客户端都没有时才跑 tmux 进程

    /// 送字、送键。done：都送到了是 nil，出错了是错误信息（在内部队列上调用）
    public func send(_ inputs: [TmuxInput], to pane: String, done: (@Sendable (String?) -> Void)? = nil) {
        let commands = inputs.compactMap { Tmux.sendCommand(pane: pane, input: $0) }
        let fallback = inputs.map { Tmux.sendKeysArguments(pane: pane, input: $0) }
        guard !commands.isEmpty else { return }
        queue.async { [self] in perform(commands, fallback: fallback, pane: pane, done: done) }
    }

    /// 原样送几个字节（鼠标滚轮）
    public func sendBytes(_ bytes: [UInt8], to pane: String) {
        guard let command = Tmux.sendBytesCommand(pane: pane, bytes: bytes) else { return }
        let fallback = [Tmux.sendBytesArguments(pane: pane, bytes: bytes)]
        queue.async { [self] in perform([command], fallback: fallback, pane: pane, done: nil) }
    }

    /// 粘贴一段字（可以多行）
    public func paste(_ text: String, to pane: String, done: (@Sendable (String?) -> Void)? = nil) {
        queue.async { [self] in
            pasteCounter += 1
            let buffer = "dfy-paste-\(pasteCounter)"
            guard let commands = Tmux.pasteCommands(pane: pane, buffer: buffer, text: text) else { return }
            perform(commands, fallback: Tmux.pasteArguments(pane: pane, buffer: buffer, text: text), pane: pane, done: done)
        }
    }

    /// 把窗口改成 cols × rows（大画面的大小跟着页面走）
    public func resize(window: String, pane: String, cols: Int, rows: Int, done: (@Sendable (String?) -> Void)? = nil) {
        guard let args = Tmux.resizeWindowArguments(window: window, cols: cols, rows: rows) else { return }
        queue.async { [self] in perform([args.joined(separator: " ")], fallback: [args], pane: pane, done: done) }
    }

    /// 读第 start 到第 end 行历史（tmux 的行号，负数）。前后各读一次历史有多少行，中间有新输出把历史往上推了的话这次不算（回 nil，等下次再读），
    /// 这样回来的每一行都知道自己是从最早那行数起的第几行
    public func history(pane: String, start: Int, end: Int, completion: @escaping @Sendable (TmuxHistoryChunk?) -> Void) {
        queue.async { [self] in
            guard start <= end, let c = client(for: pane), let size = Tmux.historySizeCommand(pane: pane),
                  let capture = Tmux.captureCommand(pane: pane, start: start, end: end) else {
                completion(nil)
                return
            }
            func parse(_ ok: Bool, _ lines: [String]) -> [Int]? {
                guard ok, let f = lines.first?.split(separator: " ").compactMap({ Int($0) }), f.count == 2 else { return nil }
                return f
            }
            var before: [Int]?
            var captured: [String]?
            c.send(size) { ok, lines in before = parse(ok, lines) }
            c.send(capture) { ok, lines in captured = ok ? lines : nil }
            c.send(size) { ok, lines in
                guard let b = before, b == parse(ok, lines), let captured else {
                    completion(nil)
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    let h = b[0]
                    let text = captured.isEmpty ? "" : captured.joined(separator: "\n") + "\n"
                    let lines = TerminalANSI.parse(text)
                    // tmux 把超出范围的行号收到历史的开头；只留历史里的行（可见部分不要）
                    let first = h + max(start, -h)
                    let count = max(0, min(lines.count, h - first))
                    completion(TmuxHistoryChunk(historySize: h, width: b[1], firstRow: first, lines: Array(lines.prefix(count))))
                }
            }
        }
    }

    /// 发命令用哪个客户端：这个窗格所在会话的；没有就随便一个连着的（命令里写明了窗格，哪个客户端发都一样）
    private func client(for pane: String) -> TmuxControlClient? {
        if let s = watched[pane], let c = clients[s], c.isRunning { return c }
        return clients.values.first(where: \.isRunning)
    }

    /// 按顺序发几条命令，最后一条回来时告诉调用方（第一条出错的信息）。
    /// 走客户端时不用另外再抓：程序有回显、有输出，tmux 会发 %output 叫醒我们（马上抓一次反而抓到的是还没变的画面，回显要多等一个间隔）
    private func perform(_ commands: [String], fallback: [[String]], pane: String, done: (@Sendable (String?) -> Void)?) {
        if let c = client(for: pane) {
            var failure: String?
            for (i, command) in commands.enumerated() {
                let last = i == commands.count - 1
                c.send(command) { ok, lines in
                    if !ok, failure == nil { failure = lines.joined(separator: " ").trimmingCharacters(in: .whitespaces) }
                    guard last else { return }
                    done?(failure.map { $0.isEmpty ? "tmux" : $0 })
                }
            }
            return
        }
        let server = server
        fallbackQueue.async { [weak self] in
            var failure: String?
            for args in fallback {
                let r = server.run(args)
                if !r.ok {
                    failure = Tmux.errorText(r)
                    break
                }
            }
            done?(failure)
            self?.poke(pane)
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
            let settle = pane == focused ? options.focusedSettle : options.settle
            let due = max((lastCapture[pane] ?? .distantPast).addingTimeInterval(interval(pane)),
                          (dirtySince[pane] ?? .distantPast).addingTimeInterval(settle))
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
                screen.historyLimit = c.historyLimit
                screen.mouseReporting = c.mouse
                screen.mouseSGR = c.mouseSGR
                screen.windowWidth = c.windowWidth
                screen.windowHeight = c.windowHeight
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
