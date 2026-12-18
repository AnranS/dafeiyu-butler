import Foundation

// “终端”页左边那一栏：终端按 项目 → worktree 分组；不在已知仓库里的放进“其他”。
// 还有：哪个窗格里跑着哪个智能体会话（钩子记下的 $TMUX_PANE）、键盘按键怎么变成 send-keys、在窗格里启动智能体的命令。

/// 一个 git 工作区：仓库本身，或者它的一个 worktree
public struct TerminalCheckout: Sendable, Hashable {
    /// 工作区的根目录
    public var path: String
    /// 主仓库
    public var mainRepo: String
    public var branch: String?

    public init(path: String, mainRepo: String, branch: String?) {
        self.path = path
        self.mainRepo = mainRepo
        self.branch = branch
    }

    public var isWorktree: Bool { path != mainRepo }
}

/// 左边一栏的一行：一个工作区（或者“其他”里的一个文件夹）和它的终端
public struct TerminalWorkspace: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public var path: String
    /// 分支名，或者文件夹名
    public var title: String
    public var isWorktree: Bool
    /// 归在这里的会话（$id）
    public var sessions: [String]
    /// 归在这里的窗格（按 tmux 里的顺序）
    public var panes: [String]

    public init(path: String, title: String, isWorktree: Bool, sessions: [String] = [], panes: [String] = []) {
        self.path = path
        self.title = title
        self.isWorktree = isWorktree
        self.sessions = sessions
        self.panes = panes
    }
}

/// 一个项目（主仓库）下面的工作区；id 为空的是“其他”
public struct TerminalProject: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var workspaces: [TerminalWorkspace]

    public init(id: String, name: String, workspaces: [TerminalWorkspace]) {
        self.id = id
        self.name = name
        self.workspaces = workspaces
    }

    public var isOther: Bool { id.isEmpty }
    public var paneCount: Int { workspaces.reduce(0) { $0 + $1.panes.count } }
}

public enum TerminalWorkspaces {
    /// 往上找 .git，得到所在的工作区（只读文件，不跑 git）
    public static func checkout(containing dir: String) -> TerminalCheckout? {
        var d = dir
        while d != "/" && !d.isEmpty {
            if Paths.exists(Paths.join(d, ".git")) {
                guard let info = Repos.info(at: d) else { return nil }
                let main = info.isWorktree ? (Worktrees.mainRepo(of: d) ?? d) : d
                return TerminalCheckout(path: d, mainRepo: main, branch: info.branch ?? info.detachedHead.map { "@" + $0 })
            }
            d = Paths.parent(d)
        }
        return nil
    }

    /// 每个会话归在哪个文件夹：大肥鱼管家建的会话记着 @dfy_dir；别人建的用它第一个窗格现在的目录
    public static func sessionDirectories(_ panes: [TmuxPane]) -> [String: String] {
        var out: [String: String] = [:]
        for p in panes.sorted(by: order) where out[p.sessionID] == nil {
            out[p.sessionID] = p.workspace ?? p.path
        }
        return out
    }

    static func order(_ a: TmuxPane, _ b: TmuxPane) -> Bool {
        if a.session != b.session { return a.session.localizedStandardCompare(b.session) == .orderedAscending }
        if a.windowIndex != b.windowIndex { return a.windowIndex < b.windowIndex }
        return a.paneIndex < b.paneIndex
    }

    /// 按 项目 → 工作区 分组。checkout 查文件夹在哪个工作区（测试里换成假的）；repoNames 是“项目”页里仓库的名字（主仓库路径 → 名字）
    public static func group(panes: [TmuxPane], checkout: (String) -> TerminalCheckout?,
                             repoNames: [String: String] = [:]) -> [TerminalProject] {
        let dirs = sessionDirectories(panes)
        var checkouts: [String: TerminalCheckout?] = [:]
        func lookup(_ dir: String) -> TerminalCheckout? {
            if let c = checkouts[dir] { return c }
            let c = checkout(dir)
            checkouts[dir] = c
            return c
        }
        var projects: [String: TerminalProject] = [:]
        for p in panes.sorted(by: order) {
            let dir = dirs[p.sessionID] ?? p.path
            let key: String, name: String, ws: TerminalWorkspace
            if let c = lookup(dir) {
                key = c.mainRepo
                name = repoNames[c.mainRepo] ?? Paths.name(c.mainRepo)
                ws = TerminalWorkspace(path: c.path, title: c.branch ?? Paths.name(c.path), isWorktree: c.isWorktree)
            } else {
                key = ""
                name = L("其他")
                ws = TerminalWorkspace(path: dir, title: dir == Paths.home ? "~" : Paths.name(dir), isWorktree: false)
            }
            var project = projects[key] ?? TerminalProject(id: key, name: name, workspaces: [])
            if let i = project.workspaces.firstIndex(where: { $0.path == ws.path }) {
                if !project.workspaces[i].sessions.contains(p.sessionID) { project.workspaces[i].sessions.append(p.sessionID) }
                project.workspaces[i].panes.append(p.paneID)
            } else {
                var w = ws
                w.sessions = [p.sessionID]
                w.panes = [p.paneID]
                project.workspaces.append(w)
            }
            projects[key] = project
        }
        return projects.values.map { project in
            var p = project
            // 仓库本身在前，worktree 按名字
            p.workspaces.sort { a, b in
                if a.isWorktree != b.isWorktree { return !a.isWorktree }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
            return p
        }.sorted { a, b in
            if a.isOther != b.isOther { return !a.isOther }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

// MARK: - 窗格里的智能体

public enum TerminalAgentMatch {
    /// 窗格 id → 在里面跑的智能体会话。只认钩子记下的 $TMUX_PANE，而且 socket 是我们的服务器；
    /// 智能体的进程号知道时还要它确实在这个窗格的进程下面（服务器重启后窗格编号会重新从 0 数，旧会话不能认错）
    public static func match(panes: [TmuxPane], sessions: [AgentSession], socketName: String = TmuxServer.defaultSocketName,
                             socketPath: String?, isDescendant: (Int32, Int32) -> Bool = processIsDescendant) -> [String: AgentSession] {
        let byID = Dictionary(panes.map { ($0.paneID, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [String: AgentSession] = [:]
        for s in sessions where s.status != .ended {
            guard let paneID = s.tmuxPane, let pane = byID[paneID],
                  Tmux.isOurSocket(s.tmuxSocket, socketName: socketName, knownPath: socketPath) else { continue }
            if let pid = s.pid, pane.pid > 1, !isDescendant(pid, pane.pid) { continue }
            if let existing = out[paneID], existing.updated >= s.updated { continue }
            out[paneID] = s
        }
        return out
    }

    /// pid 是不是 ancestor 自己或者它的子孙（顺着父进程往上找，最多 32 层）
    public static func processIsDescendant(_ pid: Int32, _ ancestor: Int32) -> Bool {
        var current = pid
        for _ in 0..<32 {
            if current == ancestor { return true }
            guard current > 1, let info = AgentProcess.info(current) else { return false }
            current = info.ppid
        }
        return false
    }
}

// MARK: - 按键

/// 在终端里打字时，键盘上按的键变成 send-keys 的参数
public enum TerminalKeys {
    static let named: [UInt16: String] = [
        36: "Enter", 76: "Enter", 48: "Tab", 51: "BSpace", 53: "Escape", 117: "DC",
        123: "Left", 124: "Right", 125: "Down", 126: "Up", 115: "Home", 119: "End", 116: "PPage", 121: "NPage",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12",
    ]

    /// 不经过输入法、直接送的键：回车、Tab、方向键、功能键这些，和按着 Control 的组合
    public static func isSpecial(keyCode: UInt16, control: Bool) -> Bool {
        named[keyCode] != nil || control
    }

    /// 按 ⌘ 的不送（留给 App 自己的快捷键）；认不出来的返回 nil。
    /// optionAsMeta：⌥ + 字母当 Meta 键送（M-b、M-f 这些）；关着时 ⌥ 打出来的是什么字就送什么字。
    /// shiftEnterNewline：⇧回车送 Esc + 回车（Claude Code、Codex 里是换行不发送）；关着时（shell 里）就是回车——
    /// bash 把 Esc + 回车当成“切到 vi 模式”
    public static func input(keyCode: UInt16, characters: String?, charactersIgnoringModifiers: String?,
                             control: Bool, option: Bool, shift: Bool, command: Bool, optionAsMeta: Bool = false,
                             shiftEnterNewline: Bool = false) -> TmuxInput? {
        if command { return nil }
        if let name = named[keyCode] {
            if name == "Tab" && shift { return .key("BTab") }
            if name == "Enter" && shift && !control && !option { return .key(shiftEnterNewline ? "M-Enter" : "Enter") }
            let arrow = ["Left", "Right", "Up", "Down", "Home", "End"].contains(name)
            var prefix = ""
            if control { prefix += "C-" }
            if option { prefix += "M-" }
            if shift && arrow { prefix += "S-" }
            return .key(prefix + name)
        }
        if control, let base = charactersIgnoringModifiers?.lowercased(), base.unicodeScalars.count == 1, let c = base.unicodeScalars.first {
            if c == " " { return .key("C-Space") }
            if c.isASCII && c.value >= 0x21 && c.value < 0x7F { return .key("C-" + base) }
            return nil
        }
        if option && optionAsMeta, let base = charactersIgnoringModifiers, base.unicodeScalars.count == 1,
           let c = base.unicodeScalars.first, c.value >= 0x21, c.value != 0x7F, !(0xF700...0xF8FF).contains(c.value) {
            return .key("M-" + base)
        }
        // ⌥ 照 macOS 终端的默认：打出来的就是那个字符（有的键盘布局要用 ⌥ 才打得出 @、[ 这些）
        guard let chars = characters, !chars.isEmpty else { return nil }
        let printable = String(String.UnicodeScalarView(chars.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }))
        return printable.isEmpty ? nil : .literal(printable)
    }
}

// MARK: - 启动

public enum TerminalLaunch {
    /// 不带提示词启动智能体：登录 shell 跑它，退出后留在 shell 里（输出还在、接着能用）。
    /// 拼进去的只有可执行文件和 shell 的路径（单引号转义）
    public static func agentCommand(executable: String, shell: String) -> [String] {
        [shell, "-l", "-c", "\(Shell.quote(executable)); exec \(Shell.quote(shell)) -l"]
    }

    /// 带提示词：AgentLauncher 写好的脚本（提示词在只有自己能读的文件里，脚本用 "$(cat 文件)" 读出来当一个参数）
    public static func scriptCommand(_ script: String) -> [String] { [script] }
}
