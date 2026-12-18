import Darwin
import Foundation

// 智能体状态提醒：Claude Code、Codex 的会话在等你批准 / 回答、做完了一轮时，大肥鱼管家发通知、在菜单栏上数一数。
//
// 这些会话不是大肥鱼管家开的，状态只能靠它们自己的钩子（hooks）告诉我们：用户在设置里打开以后，
// 大肥鱼管家在它们的配置里加几条钩子，钩子命令是 App 里的 `dafeiyu hook <claude|codex>`。
// 它从标准输入读智能体交过来的 JSON，挑出会话、事件、目录这几样，往 Agents/events.jsonl 末尾追加一行就退出
// （不联网、不等任何东西，几毫秒）；App 盯着这个文件，读新加的那几行，更新会话表、发通知。
//
// 事件和状态的对应参考了 Orca（stablyai/orca）的 hook 事件对照，状态的优先级和通知的规则参考了 T3 Code（pingdotgg/t3code）。

public enum AgentKind: String, Codable, Sendable, CaseIterable, Hashable {
    case claude, codex

    public var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        }
    }
}

/// 一个会话现在的状态。几种情况同时成立时（比如还在跑，又弹出了批准框）按 T3 Code 的顺序取最要紧的那个：
/// 等你批准 > 等你回答 > 进行中 > 出错了 > 做完了
public enum AgentStatus: String, Codable, Sendable, Hashable {
    case needsApproval, needsInput, working, failed, done, idle, ended

    /// 越小越要紧（列表排序、菜单栏计数用）
    public var rank: Int {
        switch self {
        case .needsApproval: return 0
        case .needsInput: return 1
        case .working: return 2
        case .failed: return 3
        case .done: return 4
        case .idle: return 5
        case .ended: return 6
        }
    }

    /// 在等你：菜单栏上数的就是这种
    public var isWaiting: Bool { self == .needsApproval || self == .needsInput }

    public var title: String {
        switch self {
        case .needsApproval: return L("等你批准")
        case .needsInput: return L("等你回答")
        case .working: return L("进行中")
        case .failed: return L("出错了")
        case .done: return L("做完了")
        case .idle: return L("空闲")
        case .ended: return L("已结束")
        }
    }
}

/// events.jsonl 里的一行（键都很短：一天下来可能有几千行）
public struct AgentEvent: Codable, Sendable, Equatable {
    public var time: Double
    public var agent: AgentKind
    public var session: String
    /// 钩子事件名（Stop、PermissionRequest……）；Codex 的 notify 记成 Stop
    public var event: String
    public var cwd: String?
    public var transcript: String?
    /// Notification 的 notification_type、StopFailure 的 error、SessionEnd 的 reason、SessionStart 的 source
    public var kind: String?
    /// 通知的原话（截短）
    public var message: String?
    public var tool: String?
    /// 工具在做什么：Bash 的命令、改的是哪个文件（截短）
    public var detail: String?
    /// 这一轮最后的回复（截短，通知的预览）
    public var reply: String?
    /// 智能体的进程和它的启动时间（秒）：进程没了就当会话结束；启动时间对不上说明进程号被别的进程用了
    public var pid: Int32?
    public var pidStart: Double?
    /// 在哪个 App 里跑的（终端、编辑器……）：bundle id 和名字
    public var app: String?
    public var appName: String?
    /// 在 tmux 里跑的：$TMUX_PANE（%7 这样的窗格 id）和 $TMUX 里的 socket 路径。
    /// 是大肥鱼管家的终端（tmux -L dafeiyu）时，“终端”页能把状态标在那个窗格上、点通知直接打开它。老版本的行没有这两项
    public var tmuxPane: String?
    public var tmuxSocket: String?

    public init(time: Double, agent: AgentKind, session: String, event: String, cwd: String? = nil, transcript: String? = nil,
                kind: String? = nil, message: String? = nil, tool: String? = nil, detail: String? = nil, reply: String? = nil,
                pid: Int32? = nil, pidStart: Double? = nil, app: String? = nil, appName: String? = nil,
                tmuxPane: String? = nil, tmuxSocket: String? = nil) {
        self.time = time
        self.agent = agent
        self.session = session
        self.event = event
        self.cwd = cwd
        self.transcript = transcript
        self.kind = kind
        self.message = message
        self.tool = tool
        self.detail = detail
        self.reply = reply
        self.pid = pid
        self.pidStart = pidStart
        self.app = app
        self.appName = appName
        self.tmuxPane = tmuxPane
        self.tmuxSocket = tmuxSocket
    }

    enum CodingKeys: String, CodingKey {
        case time = "t", agent = "a", session = "s", event = "e", cwd, transcript = "tp", kind = "k", message = "m", tool,
             detail = "d", reply = "r", pid, pidStart = "ps", app, appName = "an", tmuxPane = "xp", tmuxSocket = "xs"
    }

    /// 这个事件对会话状态意味着什么
    public enum Signal: Equatable, Sendable {
        /// 新的一轮开始（用户发了消息）
        case prompt
        /// 工具跑完了（批准框肯定已经关了）
        case toolDone
        case approval
        case input
        /// 停下来等你说下一句（Claude Code 的 idle_prompt）
        case idle
        case stop
        case failure
        case start
        case end
        case interrupt
        case ignore
    }

    /// 对照 Orca 的 compatible-lifecycle-events：
    /// UserPromptSubmit / PreToolUse / PostToolUse = 进行中；PermissionRequest、permission_prompt / elicitation_dialog 的通知 = 等你；
    /// Stop、idle_prompt = 做完了；StopFailure = 出错了
    public var signal: Signal {
        switch event {
        case "UserPromptSubmit": return .prompt
        case "PreToolUse", "PostToolUse", "PostToolUseFailure", "PreCompact", "PostCompact", "SubagentStart", "SubagentStop":
            return .toolDone
        case "PermissionRequest": return .approval
        case "Elicitation": return .input
        case "Notification":
            let k = (kind ?? "").lowercased()
            if k == "permission_prompt" { return .approval }
            if k == "elicitation_dialog" { return .input }
            if k == "idle_prompt" { return .idle }
            if !k.isEmpty { return .ignore }
            // 老版本的通知没有 notification_type，只能看原话
            let m = (message ?? "").lowercased()
            if m.contains("permission") || m.contains("approv") { return .approval }
            if m.contains("waiting for your input") { return .idle }
            return .ignore
        case "Stop": return .stop
        case "StopFailure": return .failure
        case "SessionStart": return .start
        case "SessionEnd": return .end
        case "Interrupt": return .interrupt
        default: return .ignore
        }
    }
}

// MARK: - 钩子交过来的 JSON

public enum AgentHookInput {
    static let messageLimit = 300
    static let replyLimit = 400
    static let detailLimit = 160

    /// Claude Code / 新版 Codex 的钩子：标准输入里的一个 JSON 对象（字段名两边一样：session_id、hook_event_name、cwd……）。
    /// 旧版 Codex 的 notify：最后一个参数是 JSON（type = agent-turn-complete、thread-id、last-assistant-message）。
    /// 看不懂的返回 nil（钩子命令照样退出 0，不打扰智能体）
    public static func parse(agent: AgentKind, stdin: Data, arguments: [String], now: Date = Date()) -> AgentEvent? {
        if let json = arguments.last(where: { $0.hasPrefix("{") }) {
            return parseNotify(agent: agent, json: Data(json.utf8), now: now)
        }
        return parseHook(agent: agent, data: stdin, now: now)
    }

    static func parseHook(agent: AgentKind, data: Data, now: Date) -> AgentEvent? {
        let bytes = [UInt8](data)
        guard let root = try? JSONSpans.parse(bytes), let members = root.members else { return nil }
        func text(_ key: String) -> String? {
            guard let m = members.first(where: { $0.key == key }) else { return nil }
            return JSONSpans.string(m.value, in: bytes)
        }
        guard let event = text("hook_event_name"), let session = text("session_id") ?? text("thread_id"), !session.isEmpty else {
            // Codex 的 notify 也可能从标准输入进来
            if let notify = parseNotify(agent: agent, json: data, now: now) { return notify }
            return nil
        }
        var e = AgentEvent(time: now.timeIntervalSince1970, agent: agent, session: session, event: event)
        e.cwd = text("cwd")
        e.transcript = text("transcript_path")
        e.tool = text("tool_name")
        switch event {
        case "Notification":
            e.kind = text("notification_type")
            e.message = clip(text("message"), messageLimit)
        case "Elicitation":
            e.message = clip(text("message"), messageLimit)
        case "StopFailure":
            e.kind = text("error")
            e.reply = clip(text("last_assistant_message") ?? text("error_details"), replyLimit)
        case "Stop", "SubagentStop":
            e.reply = clip(text("last_assistant_message"), replyLimit)
        case "SessionEnd":
            e.kind = text("reason")
        case "SessionStart", "Interrupt":
            e.kind = text("source")
        default:
            break
        }
        // 批准框里是什么：Bash 的命令、改哪个文件。tool_input 可能很大（整个文件的内容），太大的不解
        if event == "PermissionRequest" || event == "PreToolUse",
           let input = members.first(where: { $0.key == "tool_input" })?.value, input.end - input.start < 64 * 1024,
           let obj = JSONSpans.object(input, in: bytes) as? [String: Any] {
            e.detail = clip(toolDetail(obj), detailLimit)
        }
        return e
    }

    /// 旧版 Codex 的 notify 程序：只有“这一轮做完了”这一种
    static func parseNotify(agent: AgentKind, json: Data, now: Date) -> AgentEvent? {
        guard let obj = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              (obj["type"] as? String) == "agent-turn-complete" else { return nil }
        let session = (obj["thread-id"] as? String) ?? (obj["thread_id"] as? String) ?? (obj["session-id"] as? String) ?? ""
        guard !session.isEmpty else { return nil }
        var e = AgentEvent(time: now.timeIntervalSince1970, agent: agent, session: session, event: "Stop")
        e.cwd = obj["cwd"] as? String
        e.reply = clip(obj["last-assistant-message"] as? String, replyLimit)
        return e
    }

    /// 工具输入里最能说明在做什么的那一项
    static func toolDetail(_ input: [String: Any]) -> String? {
        if let c = input["command"] as? String { return firstLine(c) }
        if let c = input["command"] as? [String] { return firstLine(c.joined(separator: " ")) }
        for key in ["file_path", "notebook_path", "path"] {
            if let p = input[key] as? String, !p.isEmpty { return Paths.name(p) }
        }
        if let url = input["url"] as? String { return url }
        if let pattern = input["pattern"] as? String { return pattern }
        if let d = input["description"] as? String { return firstLine(d) }
        return nil
    }

    static func firstLine(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let nl = t.firstIndex(of: "\n") else { return t }
        return String(t[..<nl]) + " …"
    }

    /// 截短到 limit 个字符；空白折成一个空格（通知里一行放不下换行）
    public static func clip(_ s: String?, _ limit: Int) -> String? {
        guard let s else { return nil }
        let flat = s.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\t" || $0 == " " }).joined(separator: " ")
        guard !flat.isEmpty else { return nil }
        return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }
}

// MARK: - 事件文件

/// Agents/events.jsonl：钩子命令往末尾追加，App 从上次读到的地方往后读。
/// 超过 maxBytes 时把它改名成 events.1.jsonl（盖掉更早的那份），新的从空文件开始——App 手上开着的旧文件照样能读完，
/// 读完再换到新文件，一行都不丢、不重复。写的时候拿着旁边 events.lock 的文件锁，几个会话同时结束也不会把两行写到一起
public struct AgentEventSpool: Sendable {
    public let directory: String
    public var maxBytes: Int

    public init(directory: String = AgentEventSpool.defaultDirectory, maxBytes: Int = 1_000_000) {
        self.directory = directory
        self.maxBytes = maxBytes
    }

    /// 默认在 ~/Library/Application Support/Dafeiyu/Agents；环境变量 DAFEIYU_AGENTS_DIR 可以换（开发、试钩子时不碰真的）
    public static var defaultDirectory: String {
        if let p = ProcessInfo.processInfo.environment["DAFEIYU_AGENTS_DIR"]?.trimmingCharacters(in: .whitespaces), !p.isEmpty {
            return Paths.expand(p)
        }
        return Brand.support("Agents")
    }

    public var file: String { Paths.join(directory, "events.jsonl") }
    public var rotatedFile: String { Paths.join(directory, "events.1.jsonl") }
    var lockFile: String { Paths.join(directory, "events.lock") }

    public static func encode(_ e: AgentEvent) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard var data = try? encoder.encode(e) else { return nil }
        data.append(0x0A)
        return data
    }

    /// 追加一行。拿不到锁（半秒内）就放弃这一条：宁可少一条，也不能让智能体等
    @discardableResult
    public func append(_ e: AgentEvent) -> Bool {
        guard let line = Self.encode(e) else { return false }
        if !Paths.isDirectory(directory) {
            try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let lock = open(lockFile, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return false }
        defer { close(lock) }
        var tries = 0
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            tries += 1
            guard tries < 100 else { return false }
            usleep(5000)
        }
        defer { flock(lock, LOCK_UN) }
        var st = stat()
        if stat(file, &st) == 0, Int(st.st_size) + line.count > maxBytes {
            rename(file, rotatedFile)
        }
        let fd = open(file, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let written = line.withUnsafeBytes { write(fd, $0.baseAddress, line.count) }
        return written == line.count
    }

    /// 解出完整的那几行；最后半行（还没写完）不算，consumed 是用掉的字节数
    public static func decodeLines(_ data: Data) -> (events: [AgentEvent], consumed: Int) {
        guard let lastNewline = data.lastIndex(of: 0x0A) else { return ([], 0) }
        let decoder = JSONDecoder()
        var out: [AgentEvent] = []
        for line in data[data.startIndex...lastNewline].split(separator: 0x0A) where !line.isEmpty {
            // 坏掉的一行（比如磁盘满了只写进去一半）跳过
            if let e = try? decoder.decode(AgentEvent.self, from: Data(line)) { out.append(e) }
        }
        return (out, lastNewline - data.startIndex + 1)
    }
}

/// 从上次读到的地方往后读 events.jsonl。文件被改名（换成新文件）时，先把手上开着的旧文件读完，再从新文件开头读
public final class AgentEventTail: @unchecked Sendable {
    public let path: String
    private var fd: Int32 = -1
    private var inode: ino_t = 0
    private var offset: off_t = 0
    /// 上次读到最后、还没写完的半行
    private var pending = Data()

    public init(path: String) {
        self.path = path
    }

    deinit { if fd >= 0 { close(fd) } }

    /// 文件现在的 inode（不存在时为 nil）
    private func currentInode() -> ino_t? {
        var st = stat()
        return stat(path, &st) == 0 ? st.st_ino : nil
    }

    /// 读出这之后新加的事件
    public func readNew() -> [AgentEvent] {
        var out: [AgentEvent] = []
        for _ in 0..<3 {
            if fd < 0 {
                guard let ino = currentInode() else { return out }
                fd = open(path, O_RDONLY | O_CLOEXEC)
                guard fd >= 0 else { return out }
                inode = ino
                offset = 0
                pending.removeAll()
            }
            var st = stat()
            if fstat(fd, &st) == 0, st.st_size < offset {
                // 被截短了（有人手动清空）：从头读
                offset = 0
                pending.removeAll()
            }
            out += drain()
            // 文件换了（改名成 events.1.jsonl、或者删了）：换到新的接着读。
            // 改名是在写的那一方拿着锁时做的，改名之后再没有人往旧文件里写；但上面读完到这里检查之间可能刚写进去一行，再读一次
            if currentInode() != inode {
                out += drain()
                close(fd)
                fd = -1
                continue
            }
            return out
        }
        return out
    }

    private func drain() -> [AgentEvent] {
        var out: [AgentEvent] = []
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = pread(fd, &buffer, buffer.count, offset)
            guard n > 0 else { break }
            offset += off_t(n)
            pending.append(contentsOf: buffer[0..<n])
            let (events, consumed) = AgentEventSpool.decodeLines(pending)
            out += events
            if consumed > 0 { pending.removeFirst(consumed) }
            // 一行超过 1 MB 的不是我们写的：丢掉，免得一直攒着
            if pending.count > 1_000_000 { pending.removeAll() }
        }
        return out
    }
}

// MARK: - 进程

/// 钩子命令往上找：谁是智能体的进程、它在哪个 App 里跑（终端、编辑器……）
public enum AgentProcess {
    /// 父进程号和启动时间（秒）。进程不在了返回 nil
    public static func info(_ pid: Int32) -> (ppid: Int32, start: Double)? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, UInt32(mib.count), &kp, &size, nil, 0) == 0, size >= MemoryLayout<kinfo_proc>.stride,
              kp.kp_proc.p_pid == pid else { return nil }
        let t = kp.kp_proc.p_starttime
        return (kp.kp_eproc.e_ppid, Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }

    public static func path(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// 进程还在、而且还是当初那个（启动时间一样）
    public static func isAlive(_ pid: Int32, start: Double?) -> Bool {
        guard pid > 1, let i = info(pid) else { return false }
        guard let start else { return true }
        return abs(i.start - start) < 1
    }

    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "env", "timeout"]

    /// 可执行文件属于哪个 App：取路径里最外层的 xxx.app（VS Code 的插件进程在 Code.app 里面套着的 Helper.app 里）
    public static func appBundle(forExecutable path: String) -> String? {
        guard let r = path.range(of: ".app/") else { return nil }
        let bundle = String(path[..<r.lowerBound]) + ".app"
        // /System/Library/CoreServices 里的 loginwindow 之类不算（终端在 /System/Applications/Utilities 里，照样算）
        return bundle.hasPrefix("/System/Library/") ? nil : bundle
    }

    /// 从钩子命令自己往上找：第一个不是 shell 的祖先是智能体，再往上第一个在某个 App 里的是它所在的 App
    public static func lookup(from pid: Int32 = getpid()) -> (agent: Int32?, agentStart: Double?, app: String?, appName: String?) {
        var current = pid
        var agent: Int32?
        var agentStart: Double?
        for _ in 0..<24 {
            guard let i = info(current), i.ppid > 1 else { break }
            let parent = i.ppid
            guard let exe = path(parent) else { break }
            if agent == nil {
                if shells.contains(Paths.name(exe)) {
                    current = parent
                    continue
                }
                agent = parent
                agentStart = info(parent)?.start
            }
            if let bundle = appBundle(forExecutable: exe), let b = Bundle(path: bundle), let id = b.bundleIdentifier {
                let name = (b.infoDictionary?["CFBundleDisplayName"] as? String) ?? (b.infoDictionary?["CFBundleName"] as? String)
                    ?? Paths.name(bundle).replacingOccurrences(of: ".app", with: "")
                return (agent, agentStart, id, name)
            }
            current = parent
        }
        return (agent, agentStart, nil, nil)
    }
}
