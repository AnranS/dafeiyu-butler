import Foundation

// MCP 里的终端：list_terminals（只读）。列出大肥鱼管家自己的 tmux 服务器（tmux -L dafeiyu）上的终端：
// 在哪个文件夹、前台在跑什么、窗格里的 Claude Code / Codex 在等你还是做完了。只给元数据，不给画面内容
// （终端里可能有密钥、令牌这些不该交给模型的东西）。不碰你自己的 tmux。

/// 一个终端的 JSON（MCP 和命令行 --json 共用；字段只增不改）
public struct TerminalJSON: Encodable, Sendable {
    public let pane: String
    public let session: String
    public let window: Int
    public let title: String
    public let command: String
    public let path: String
    /// 大肥鱼管家为哪个文件夹建的这个会话
    public let workspace: String?
    public let running: Bool
    public let exited: Bool?
    public let exitStatus: Int?
    public let size: String
    public let lastActivity: Date?
    /// 窗格里的智能体（钩子报的）：claude / codex
    public let agent: String?
    /// needsApproval / needsInput / working / failed / done / idle
    public let agentStatus: String?
    public let waitingFor: String?

    public init(_ p: TmuxPane, agent: AgentSession?) {
        pane = p.paneID
        session = p.session
        window = p.windowIndex
        title = p.displayTitle
        command = p.command
        path = p.path
        workspace = p.workspace
        running = !p.dead && !p.isIdleShell
        exited = p.dead ? true : nil
        exitStatus = p.deadStatus
        size = "\(p.width)x\(p.height)"
        lastActivity = p.activity
        self.agent = agent?.agent.rawValue ?? p.agent
        agentStatus = agent?.status.rawValue
        waitingFor = agent?.status.isWaiting == true ? agent?.waitingText : nil
    }
}

public struct TerminalsListJSON: Encodable, Sendable {
    public let tmuxInstalled: Bool
    public let serverRunning: Bool
    public let socket: String
    public let terminals: [TerminalJSON]
    public let note: String?
}

public enum TerminalList {
    /// 读一遍：tmux 在哪、服务器在不在、有哪些终端、哪些窗格里有智能体（读钩子的事件文件）
    public static func load(environment: LoginEnvironment, socketName: String = TmuxServer.defaultSocketName,
                            agents: AgentSessionTable? = nil) -> TerminalsListJSON {
        guard let tmux = environment.which("tmux") ?? Shell.which("tmux") else {
            return TerminalsListJSON(tmuxInstalled: false, serverRunning: false, socket: socketName, terminals: [],
                                     note: "tmux is not installed (brew install tmux). Dafeiyu's Terminals page runs its terminals in tmux.")
        }
        let server = TmuxServer(tmux: tmux, socketName: socketName, environment: environment.variables)
        guard let panes = server.listPanes() else {
            return TerminalsListJSON(tmuxInstalled: true, serverRunning: false, socket: socketName, terminals: [],
                                     note: "tmux did not answer.")
        }
        let socketPath = panes.isEmpty ? nil : server.socketPath()
        let table = agents ?? AgentSessionTable.load()
        let matches = TerminalAgentMatch.match(panes: panes, sessions: Array(table.sessions.values), socketName: socketName, socketPath: socketPath)
        let list = panes.sorted { ($0.session, $0.windowIndex, $0.paneIndex) < ($1.session, $1.windowIndex, $1.paneIndex) }
            .map { TerminalJSON($0, agent: matches[$0.paneID]) }
        return TerminalsListJSON(tmuxInstalled: true, serverRunning: !panes.isEmpty, socket: socketPath ?? socketName, terminals: list,
                                 note: panes.isEmpty ? "No terminals yet. The user opens them from Dafeiyu's Terminals page (dafeiyu://terminals)." : nil)
    }
}

extension PomeloMCP {
    static func terminalTools(_ settings: @escaping @Sendable () -> PomeloMCPSettings) -> [MCPTool] {
        [listTerminals(settings)]
    }

    static func listTerminals(_ settings: @escaping @Sendable () -> PomeloMCPSettings) -> MCPTool {
        MCPTool(
            name: "list_terminals", title: L("终端列表"),
            description: """
            The terminals on Dafeiyu's Terminals page: they run in Dafeiyu's own tmux server (tmux -L dafeiyu), one session per \
            project folder or git worktree. For each terminal: tmux pane id, session, window, title, foreground command, current \
            folder, the folder Dafeiyu opened it for, whether something is running or it exited, size, last activity, and — when \
            Claude Code / Codex runs in it and Dafeiyu's agent status hooks are on — the agent's status (needsApproval, needsInput, \
            working, failed, done) and what it is waiting for. Metadata only: screen contents are never returned. Read-only; the \
            user's own tmux server is never touched.
            """,
            inputSchema: MCPSchema.object([:])
        ) { _ in
            let s = settings()
            let env = s.environment ?? LoginEnvironment.current()
            return try .json(TerminalList.load(environment: env, socketName: s.tmuxSocket))
        }
    }
}
