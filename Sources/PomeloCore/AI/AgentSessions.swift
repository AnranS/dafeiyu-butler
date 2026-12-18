import Foundation

/// 一个 Claude Code / Codex 会话现在怎么样了（由钩子事件一条条推出来）
public struct AgentSession: Identifiable, Equatable, Sendable {
    public var id: String { Self.key(agent, sessionID) }
    public var agent: AgentKind
    public var sessionID: String
    public var cwd: String?
    public var transcript: String?
    public var status: AgentStatus = .idle
    /// 进入现在这个状态的时间
    public var since: Date
    /// 最后一个事件的时间
    public var updated: Date
    /// 最后一轮的回复（做完了 / 出错了的预览）
    public var reply: String?
    /// 在等你的是什么：通知的原话，或者“Bash：npm install”
    public var waitingText: String?
    public var app: String?
    public var appName: String?
    public var pid: Int32?
    public var pidStart: Double?
    /// 在 tmux 的哪个窗格里（钩子记下的 $TMUX_PANE）、哪个 tmux 服务器（socket 路径）
    public var tmuxPane: String?
    public var tmuxSocket: String?
    /// 第几轮（用户每发一次消息加一）：“做完了”延迟几秒再发通知时，核对还是不是同一轮
    public var turn = 0
    /// 第几次等你：同一次等待只提醒一次
    public var waitSeq = 0

    // 几种情况各记一个开关，状态按优先级从里面取（T3 Code 的 threadStatus）
    var approval = false
    var input = false
    var working = false
    var failed = false
    var done = false
    var ended = false

    public static func key(_ agent: AgentKind, _ session: String) -> String { "\(agent.rawValue)|\(session)" }

    public init(agent: AgentKind, sessionID: String, at date: Date) {
        self.agent = agent
        self.sessionID = sessionID
        since = date
        updated = date
    }

    /// 等你批准 > 等你回答 > 进行中 > 出错了 > 做完了
    var derivedStatus: AgentStatus {
        if ended { return .ended }
        if approval { return .needsApproval }
        if input { return .needsInput }
        if working { return .working }
        if failed { return .failed }
        if done { return .done }
        return .idle
    }

    /// 列表上那一行的预览：在等你时写等的是什么，否则是最后的回复
    public var preview: String? {
        status.isWaiting ? (waitingText ?? reply) : reply
    }
}

/// 会话表：按事件更新，过期的拿掉。纯数据，App 和单元测试共用
public struct AgentSessionTable: Sendable {
    public private(set) var sessions: [String: AgentSession] = [:]
    /// 多久没动静就不再列出来
    public var staleAfter: TimeInterval = 6 * 3600
    /// 结束了的会话再留多久
    public var endedGrace: TimeInterval = 180

    public init() {}

    /// 应用一个事件，返回更新前后的样子（不影响状态的事件也算更新了时间）
    @discardableResult
    public mutating func apply(_ e: AgentEvent) -> (old: AgentSession?, new: AgentSession) {
        let key = AgentSession.key(e.agent, e.session)
        let date = Date(timeIntervalSince1970: e.time)
        let old = sessions[key]
        var s = old ?? AgentSession(agent: e.agent, sessionID: e.session, at: date)
        // 先后顺序乱了的（同一时刻几个钩子并发写）：只更新信息，不回退状态
        let stale = old.map { date < $0.updated.addingTimeInterval(-2) } ?? false
        if let cwd = e.cwd, !cwd.isEmpty { s.cwd = cwd }
        if let t = e.transcript, !t.isEmpty { s.transcript = t }
        if let app = e.app {
            s.app = app
            s.appName = e.appName
        }
        if let pid = e.pid {
            s.pid = pid
            s.pidStart = e.pidStart
        }
        if let pane = e.tmuxPane, !pane.isEmpty {
            s.tmuxPane = pane
            s.tmuxSocket = e.tmuxSocket
        }
        if !stale {
            s.updated = max(s.updated, date)
            let wasWaiting = s.approval || s.input
            switch e.signal {
            case .prompt:
                s.turn += 1
                s.approval = false
                s.input = false
                s.failed = false
                s.done = false
                s.ended = false
                s.working = true
                s.reply = nil
                s.waitingText = nil
            case .toolDone:
                // 工具跑完了：批准框、提问肯定都已经答过了
                s.approval = false
                s.input = false
                s.ended = false
                s.working = true
            case .approval:
                s.approval = true
                s.ended = false
                s.waitingText = waitingText(e) ?? s.waitingText
            case .input:
                s.input = true
                s.ended = false
                s.waitingText = waitingText(e) ?? s.waitingText
            case .idle:
                // 停下来等你说下一句：批准框还开着的话不算
                if !(s.approval || s.input) {
                    s.working = false
                    s.done = true
                }
            case .stop:
                s.approval = false
                s.input = false
                s.working = false
                s.failed = false
                s.done = true
                if let r = e.reply { s.reply = r }
            case .failure:
                s.approval = false
                s.input = false
                s.working = false
                s.failed = true
                s.done = false
                s.reply = e.reply ?? e.kind ?? s.reply
            case .start:
                s.approval = false
                s.input = false
                s.working = false
                s.ended = false
            case .end:
                s.approval = false
                s.input = false
                s.working = false
                s.ended = true
            case .interrupt:
                s.approval = false
                s.input = false
                s.working = false
            case .ignore:
                break
            }
            if !wasWaiting && (s.approval || s.input) { s.waitSeq += 1 }
            let status = s.derivedStatus
            if status != s.status {
                s.status = status
                s.since = date
            }
        }
        sessions[key] = s
        return (old, s)
    }

    /// 补上最后的回复（老版本的 Stop 钩子不带，App 去会话记录里读出来）
    public mutating func setReply(_ id: String, _ text: String) {
        sessions[id]?.reply = AgentHookInput.clip(text, AgentHookInput.replyLimit)
    }

    /// 智能体的进程没了：当作结束
    @discardableResult
    public mutating func markEnded(_ id: String, at date: Date = Date()) -> AgentSession? {
        guard var s = sessions[id], s.status != .ended else { return nil }
        s.ended = true
        s.approval = false
        s.input = false
        s.working = false
        s.status = .ended
        s.since = date
        sessions[id] = s
        return s
    }

    /// 拿掉过期的：太久没动静的、结束了一会儿的。返回有没有拿掉
    @discardableResult
    public mutating func expire(now: Date = Date()) -> Bool {
        let before = sessions.count
        sessions = sessions.filter { _, s in
            if s.status == .ended { return now.timeIntervalSince(s.since) < endedGrace }
            return now.timeIntervalSince(s.updated) < staleAfter
        }
        return sessions.count != before
    }

    /// 下一次有会话要过期的时间（App 只在那时候看一眼，不轮询）
    public func nextExpiry() -> Date? {
        sessions.values.map { $0.status == .ended ? $0.since.addingTimeInterval(endedGrace) : $0.updated.addingTimeInterval(staleAfter) }.min()
    }

    /// 列表顺序：在等你的最前，然后进行中的，同一种按最近的在前
    public var sorted: [AgentSession] {
        sessions.values.sorted { a, b in
            a.status.rank != b.status.rank ? a.status.rank < b.status.rank : a.updated > b.updated
        }
    }

    public var waitingCount: Int { sessions.values.filter(\.status.isWaiting).count }

    public mutating func removeAll() { sessions.removeAll() }

    func waitingText(_ e: AgentEvent) -> String? {
        if let tool = e.tool, !tool.isEmpty {
            if let d = e.detail, !d.isEmpty { return L("\(tool)：\(d)") }
            return tool
        }
        return e.message
    }
}

// MARK: - 通知的规则

/// 什么时候发通知（参考 T3 Code 的 ThreadNotificationCoordinator 和 Orca 的通知冷却）：
/// - App 启动时读到的旧事件一律不发；
/// - 每一次“等你”只发一次；
/// - 同一个会话 5 秒内最多一条（一下子来好几个事件时不刷屏）；
/// - “做完了”等 3 秒再发：这期间又开始干活了（比如钩子让它接着做、或者你马上回了一句）就不发；
/// - 会话所在的 App（终端、编辑器）就在最前面时不发——你正看着它；
/// - 两种提醒在设置里各有开关
public struct AgentAlertRules: Sendable {
    public var burstCooldown: TimeInterval = 5
    public var doneDelay: TimeInterval = 3

    /// 每个会话上一次发通知的时间
    private var lastAlert: [String: Date] = [:]
    /// 每个会话已经提醒过的那一次等待
    private var notifiedWait: [String: Int] = [:]

    public init() {}

    public enum Decision: Equatable, Sendable {
        case none
        /// 现在就发
        case waiting
        /// 过 doneDelay 秒再用 confirmDone 核对一次
        case doneLater(turn: Int)
    }

    public struct Settings: Sendable {
        public var waiting: Bool
        public var done: Bool
        public init(waiting: Bool, done: Bool) {
            self.waiting = waiting
            self.done = done
        }
    }

    /// 一个事件把会话从 old 变成 new 之后要不要发通知。
    /// - replay: App 启动时读到的旧事件
    /// - frontmost: 现在最前面的 App 的 bundle id
    public mutating func decide(old: AgentSession?, new: AgentSession, replay: Bool, settings: Settings,
                                frontmost: String?, now: Date = Date()) -> Decision {
        let id = new.id
        if new.status.isWaiting {
            // 这一次等待已经提醒过（或者是启动时读到的）：不再发
            guard notifiedWait[id] != new.waitSeq else { return .none }
            notifiedWait[id] = new.waitSeq
            guard !replay, settings.waiting, !suppressed(new, frontmost: frontmost, now: now) else { return .none }
            lastAlert[id] = now
            return .waiting
        }
        guard !replay, settings.done, new.status == .done || new.status == .failed else { return .none }
        // 已经是做完了的状态，又来一个（比如 Stop 之后的 idle_prompt）：不算新的
        if let old, old.status == new.status, old.turn == new.turn { return .none }
        return .doneLater(turn: new.turn)
    }

    /// “做完了”延迟到点：会话还是做完了 / 出错了、还是同一轮，才发
    public mutating func confirmDone(_ session: AgentSession?, turn: Int, settings: Settings, frontmost: String?,
                                     now: Date = Date()) -> Bool {
        guard settings.done, let s = session, s.turn == turn, s.status == .done || s.status == .failed,
              !suppressed(s, frontmost: frontmost, now: now) else { return false }
        lastAlert[s.id] = now
        return true
    }

    func suppressed(_ s: AgentSession, frontmost: String?, now: Date) -> Bool {
        if let last = lastAlert[s.id], now.timeIntervalSince(last) < burstCooldown { return true }
        if let app = s.app, let frontmost, app == frontmost { return true }
        return false
    }

    /// 会话拿掉以后，它的记录也不用留着
    public mutating func forget(keeping ids: Set<String>) {
        lastAlert = lastAlert.filter { ids.contains($0.key) }
        notifiedWait = notifiedWait.filter { ids.contains($0.key) }
    }
}

// MARK: - 项目名和预览

public enum AgentSessionText {
    /// 会话在哪个项目：在已知的 git 仓库里取仓库名（最长的那个前缀），否则取目录名
    public static func project(cwd: String?, repos: [(name: String, path: String)] = []) -> String {
        guard let cwd, !cwd.isEmpty else { return L("未知目录") }
        let repo = repos.filter { Paths.isSameOrDescendant(cwd, of: $0.path) }.max { $0.path.count < $1.path.count }
        if let repo {
            // 在仓库的子目录里：带上子目录名，免得同一个仓库里开的几个会话分不清
            if cwd != repo.path { return "\(repo.name)/\(Paths.name(cwd))" }
            return repo.name
        }
        return cwd == Paths.home ? "~" : Paths.name(cwd)
    }

    /// 通知标题：“Claude Code 在等你批准 · 项目”
    public static func title(_ s: AgentSession, project: String) -> String {
        let agent = s.agent.title
        switch s.status {
        case .needsApproval: return L("\(agent) 在等你批准 · \(project)")
        case .needsInput: return L("\(agent) 在等你回答 · \(project)")
        case .failed: return L("\(agent) 出错了 · \(project)")
        default: return L("\(agent) 做完了 · \(project)")
        }
    }

    /// 通知正文：预览截到 120 个字
    public static func body(_ s: AgentSession) -> String {
        AgentHookInput.clip(s.preview, 120) ?? (s.status.isWaiting ? L("点这里回到会话") : L("这一轮结束了"))
    }
}

/// Claude Code 的会话记录（transcript_path，一行一个 JSON）：取最后一条助手回复的文字。
/// 只读最后 64 KB——会话记录可能有几百 MB。新版本的 Stop 钩子自己带着 last_assistant_message，这里是给老版本兜底的
public enum AgentTranscript {
    public static func lastAssistantText(path: String, maxBytes: Int = 64 * 1024) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), !data.isEmpty else { return nil }
        var lines = data.split(separator: 0x0A)
        // 从中间开始读的话第一行是半行
        if start > 0, !lines.isEmpty { lines.removeFirst() }
        for line in lines.reversed() {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  (obj["type"] as? String) == "assistant",
                  let message = obj["message"] as? [String: Any] else { continue }
            if let text = message["content"] as? String, !text.isEmpty { return text }
            let parts = (message["content"] as? [[String: Any]] ?? []).compactMap { part -> String? in
                (part["type"] as? String) == "text" ? part["text"] as? String : nil
            }
            let text = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return nil
    }
}

extension AgentSessionTable {
    /// 命令行、MCP 用：把事件文件（含改了名的上一份）从头读一遍，推出现在的会话表；
    /// 智能体的进程已经不在的当作结束，过期的拿掉
    public static func load(spool: AgentEventSpool = AgentEventSpool(), now: Date = Date()) -> AgentSessionTable {
        var table = AgentSessionTable()
        for file in [spool.rotatedFile, spool.file] {
            guard let data = FileManager.default.contents(atPath: file) else { continue }
            for e in AgentEventSpool.decodeLines(data).events where now.timeIntervalSince1970 - e.time < table.staleAfter {
                table.apply(e)
            }
        }
        for s in table.sessions.values where s.status != .ended {
            if let pid = s.pid, !AgentProcess.isAlive(pid, start: s.pidStart) { table.markEnded(s.id, at: now) }
        }
        table.expire(now: now)
        return table
    }
}
