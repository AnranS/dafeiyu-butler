import Darwin
import Foundation

// 终端（实验）：每个项目 / worktree 有自己的一组终端，智能体在里面跑，大肥鱼管家里一眼看到所有终端的画面和状态，
// 点进去能看、能打字，随时可以在 iTerm 里接上。想法来自 Orca（stablyai/orca）给每个 worktree 开终端标签的做法；
// 终端本身交给 tmux 模拟（不内嵌终端模拟器，不加第三方库），大肥鱼管家只做“管理”。
//
// 规矩：
// - 永远只用自己的 tmux 服务器：`tmux -L dafeiyu -f <自己的配置>`（自己的 socket），不碰你自己的 tmux 服务器和会话；
// - 所有 tmux 调用都经过 TmuxServer.run：参数按 argv 传（不拼 shell 命令），带超时；
// - 只杀自己服务器上的窗格 / 会话。

/// 一个 tmux 窗格（list-panes 的一行）
public struct TmuxPane: Codable, Sendable, Hashable, Identifiable {
    public var id: String { paneID }
    public var session: String
    /// $3 这样的会话 id（改名也不变）
    public var sessionID: String
    /// @5 这样的窗口 id
    public var windowID: String
    public var windowIndex: Int
    public var windowName: String
    /// %7 这样的窗格 id（服务器活着时不会重复）
    public var paneID: String
    public var paneIndex: Int
    /// 现在所在的目录（跟着 cd 变）
    public var path: String
    /// 前台在跑的命令（zsh、node、claude……）
    public var command: String
    /// 窗格里第一个进程（一般是 shell）
    public var pid: Int32
    public var dead = false
    public var deadStatus: Int?
    public var width: Int
    public var height: Int
    /// 程序自己设的标题（OSC 0/2）；没设时 tmux 用主机名
    public var title: String
    /// 窗口最后一次有输出的时间
    public var activity: Date?
    /// 窗口名是用户改的（automatic-rename 关了）
    public var userNamed = false
    /// 窗格选项 @dfy_agent：大肥鱼管家在这里启动的智能体（claude / codex）
    public var agent: String?
    /// 会话选项 @dfy_dir：大肥鱼管家为哪个文件夹建的这个会话
    public var workspace: String?
    /// 主机名（标题等于它时不显示：那只是 tmux 的默认标题）
    public var host: String

    public init(session: String, sessionID: String = "$0", windowID: String = "@0", windowIndex: Int = 0, windowName: String = "",
                paneID: String, paneIndex: Int = 0, path: String, command: String, pid: Int32 = 0, width: Int = 80, height: Int = 24,
                title: String = "", host: String = "") {
        self.session = session
        self.sessionID = sessionID
        self.windowID = windowID
        self.windowIndex = windowIndex
        self.windowName = windowName
        self.paneID = paneID
        self.paneIndex = paneIndex
        self.path = path
        self.command = command
        self.pid = pid
        self.width = width
        self.height = height
        self.title = title
        self.host = host
    }

    /// 前台是 shell（没在跑别的程序）
    public var isIdleShell: Bool { Tmux.shells.contains(command.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-"))) }

    /// 给人看的名字：改过名的窗口用窗口名；程序设了标题用标题；否则是前台命令
    public var displayTitle: String {
        if userNamed, !windowName.isEmpty { return windowName }
        let t = title.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty, t != host, !(host.isEmpty == false && t.hasPrefix(host + ".")) { return t }
        if let agent, let a = CodingAgent(rawValue: agent), !isIdleShell { return a.title }
        return command.isEmpty ? windowName : command
    }
}

/// 一个 tmux 会话（list-sessions 的一行）
public struct TmuxSession: Codable, Sendable, Hashable {
    public var name: String
    public var id: String
    /// 会话选项 @dfy_dir
    public var workspace: String?

    public init(name: String, id: String, workspace: String?) {
        self.name = name
        self.id = id
        self.workspace = workspace
    }
}

/// 自己的 tmux 服务器：用哪个 tmux、哪个 socket、什么环境。所有命令都从这里跑
public struct TmuxServer: Sendable {
    /// 正式用的 socket 名字（`tmux -L dafeiyu`）
    public static let defaultSocketName = "dafeiyu"

    public var tmux: String
    public var socketName: String
    /// 配置文件：只在服务器第一次启动时读
    public var configFile: String?
    /// 子进程的环境（登录 shell 的环境：窗格里的 shell 从服务器继承 PATH 这些）
    public var environment: [String: String]
    public var timeout: TimeInterval

    public init(tmux: String, socketName: String = TmuxServer.defaultSocketName, configFile: String? = nil,
                environment: [String: String] = ProcessInfo.processInfo.environment, timeout: TimeInterval = 5) {
        self.tmux = tmux
        self.socketName = socketName
        self.configFile = configFile
        self.environment = Tmux.serverEnvironment(environment)
        self.timeout = timeout
    }

    /// 每条命令前面的全局参数：自己的 socket、自己的配置、按 UTF-8 输出
    public var globalArguments: [String] {
        var a = ["-L", socketName]
        if let configFile { a += ["-f", configFile] }
        a.append("-u")
        return a
    }

    /// 完整的 argv（不含 tmux 本身）。每个参数末尾的分号先转义：tmux 把以“;”结尾的参数当成命令分隔符
    public func arguments(_ args: [String]) -> [String] {
        globalArguments + args.map(Tmux.escapeTrailingSemicolon)
    }

    @discardableResult
    public func run(_ args: [String], timeout: TimeInterval? = nil) -> ShellResult {
        Shell.run(tmux, arguments(args), timeout: timeout ?? self.timeout, environment: environment)
    }

    /// 服务器没在运行（没有任何会话时它也会自己退出）
    public static func isNoServer(_ r: ShellResult) -> Bool {
        let e = r.stderr.lowercased()
        return !r.ok && (e.contains("no server running") || e.contains("error connecting to") || e.contains("no sessions"))
    }

    // MARK: 查

    /// 所有窗格。服务器没在运行时是空的；出错（超时、tmux 坏了）返回 nil
    public func listPanes() -> [TmuxPane]? {
        let r = run(Tmux.listPanesArguments())
        if Self.isNoServer(r) { return [] }
        guard r.ok else { return nil }
        return Tmux.parsePanes(r.stdout)
    }

    public func listSessions() -> [TmuxSession]? {
        let r = run(Tmux.listSessionsArguments())
        if Self.isNoServer(r) { return [] }
        guard r.ok else { return nil }
        return Tmux.parseSessions(r.stdout)
    }

    /// 服务器的 socket 路径（$TMUX 里第一段就是它）；服务器没在运行时为 nil
    public func socketPath() -> String? {
        let r = run(["list-sessions", "-F", "#{socket_path}"])
        guard r.ok else { return nil }
        return r.stdout.split(separator: "\n").first.map(String.init).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// 画面：可见的部分；history > 0 时连上面 history 行历史一起
    public func capture(_ pane: String, history: Int = 0) -> String? {
        guard Tmux.isPaneID(pane) else { return nil }
        let r = run(Tmux.captureArguments(pane: pane, history: history))
        return r.ok ? r.stdout : nil
    }

    // MARK: 改

    /// 新建会话（服务器没在运行时顺便启动它），返回第一个窗格的 id
    public func newSession(name: String, directory: String, width: Int = Tmux.defaultWidth, height: Int = Tmux.defaultHeight,
                           command: [String] = []) throws -> String {
        try paneID(run(Tmux.newSessionArguments(name: name, directory: directory, width: width, height: height, command: command)))
    }

    /// 在会话里新开一个窗口，返回窗格 id
    public func newWindow(session: String, directory: String, name: String? = nil, command: [String] = []) throws -> String {
        try paneID(run(Tmux.newWindowArguments(session: session, directory: directory, name: name, command: command)))
    }

    /// 把一个窗格拆成两个，返回新窗格的 id
    public func splitWindow(pane: String, directory: String, horizontal: Bool = true, command: [String] = []) throws -> String {
        try paneID(run(Tmux.splitArguments(pane: pane, directory: directory, horizontal: horizontal, command: command)))
    }

    public func send(_ input: TmuxInput, to pane: String) throws {
        try check(run(Tmux.sendKeysArguments(pane: pane, input: input)))
    }

    /// 打一行字再回车
    public func sendLine(_ text: String, to pane: String) throws {
        for input in Tmux.lineInputs(text) { try send(input, to: pane) }
    }

    public func killPane(_ pane: String) throws {
        guard Tmux.isPaneID(pane) else { throw TmuxError.invalidTarget(pane) }
        try check(run(["kill-pane", "-t", pane]))
    }

    public func killSession(_ name: String) throws {
        try check(run(["kill-session", "-t", "=" + name]))
    }

    public func renameWindow(_ window: String, to name: String) throws {
        guard Tmux.isWindowID(window) else { throw TmuxError.invalidTarget(window) }
        try check(run(["rename-window", "-t", window, "--", Tmux.cleanName(name)]))
    }

    public func renameSession(_ name: String, to newName: String) throws {
        try check(run(["rename-session", "-t", "=" + name, "--", Tmux.sessionSafe(newName)]))
    }

    public func setPaneOption(_ pane: String, _ option: String, _ value: String) throws {
        guard Tmux.isPaneID(pane) else { throw TmuxError.invalidTarget(pane) }
        try check(run(["set-option", "-p", "-t", pane, "--", option, value]))
    }

    public func setSessionOption(_ session: String, _ option: String, _ value: String) throws {
        // set-option 的 -t 按窗格目标解析：精确匹配会话要写成 =名字:（不带冒号会说找不到会话）
        try check(run(["set-option", "-t", "=" + session + ":", "--", option, value]))
    }

    /// 关掉整个服务器（只在测试里用：杀的是传进来的那个 socket 上的服务器）
    public func killServer() {
        run(["kill-server"], timeout: 3)
    }

    private func check(_ r: ShellResult) throws {
        guard r.ok else { throw TmuxError.failed(Tmux.errorText(r)) }
    }

    private func paneID(_ r: ShellResult) throws -> String {
        try check(r)
        let id = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Tmux.isPaneID(id) else { throw TmuxError.failed(L("tmux 没有返回新窗格的编号")) }
        return id
    }
}

public enum TmuxError: Error, CustomStringConvertible, Equatable {
    case notInstalled
    case invalidTarget(String)
    case failed(String)

    public var description: String {
        switch self {
        case .notInstalled: return L("没有找到 tmux：先在终端里运行 brew install tmux")
        case .invalidTarget(let t): return L("不是有效的 tmux 目标：\(t)")
        case .failed(let s): return L("tmux 出错：\(s)")
        }
    }
}

/// send-keys 能送的东西：一段原样的字，或者一个有名字的键（Enter、Escape、C-c……）
public enum TmuxInput: Equatable, Sendable {
    case literal(String)
    case key(String)
}

/// 窗格现在的样子：光标、大小、历史行数、要不要鼠标事件（display-message 读出来的）
public struct TmuxPaneState: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var visible: Bool
    public var width: Int
    public var height: Int
    public var alternate: Bool
    public var history: Int
    public var historyLimit: Int
    public var mouse: Bool
    public var mouseSGR: Bool
    public var windowWidth: Int
    public var windowHeight: Int

    public init(x: Int, y: Int, visible: Bool, width: Int, height: Int, alternate: Bool, history: Int, historyLimit: Int = 0,
                mouse: Bool = false, mouseSGR: Bool = false, windowWidth: Int = 0, windowHeight: Int = 0) {
        self.x = x
        self.y = y
        self.visible = visible
        self.width = width
        self.height = height
        self.alternate = alternate
        self.history = history
        self.historyLimit = historyLimit
        self.mouse = mouse
        self.mouseSGR = mouseSGR
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
    }
}

/// 抓回来的一段历史：rows 从 firstRow 开始（从最早的一行历史数起），抓的时候历史有 historySize 行、窗格 width 列
public struct TmuxHistoryChunk: Sendable {
    public var historySize: Int
    public var width: Int
    public var firstRow: Int
    public var lines: [TerminalLine]

    public init(historySize: Int, width: Int, firstRow: Int, lines: [TerminalLine]) {
        self.historySize = historySize
        self.width = width
        self.firstRow = firstRow
        self.lines = lines
    }
}

public enum Tmux {
    /// 新建窗格的大小（列 × 行）：比常见的终端窗口小一点，缩略图里的字不至于太小；在 iTerm 里接上后会跟着那边的窗口变
    public static let defaultWidth = 140
    public static let defaultHeight = 42
    /// 字段之间的分隔：tab 可能出现在标题、路径里，用 0x1F（单元分隔符）
    static let separator = "\u{1F}"
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "csh", "nu", "xonsh", "login"]

    // MARK: 环境、配置

    /// 给 tmux 服务器的环境：登录环境去掉 tmux 自己的变量（不然会以为是在别的 tmux 里面），保证 UTF-8，告诉程序可以用真彩
    public static func serverEnvironment(_ base: [String: String]) -> [String: String] {
        var env = base
        for key in ["TMUX", "TMUX_PANE", "NO_COLOR"] { env[key] = nil }
        if env["TERM"] == nil || env["TERM"] == "dumb" { env["TERM"] = "xterm-256color" }
        env["COLORTERM"] = env["COLORTERM"] ?? "truecolor"
        let lang = env["LC_ALL"] ?? env["LC_CTYPE"] ?? env["LANG"] ?? ""
        if !lang.uppercased().contains("UTF-8") && !lang.uppercased().contains("UTF8") { env["LANG"] = "en_US.UTF-8" }
        return env
    }

    /// 系统的终端信息库里有没有 tmux-256color（老系统没有，那就用 screen-256color，不然 less、clear 会报“终端不完整”）
    public static func defaultTerminal(terminfoDirectories: [String] = ["/usr/share/terminfo"]) -> String {
        for dir in terminfoDirectories where Paths.exists(Paths.join(dir, "74/tmux-256color")) || Paths.exists(Paths.join(dir, "t/tmux-256color")) {
            return "tmux-256color"
        }
        return "screen-256color"
    }

    /// 自己的配置：只影响 `tmux -L dafeiyu` 这一个服务器
    public static func configText(defaultTerminal: String) -> String {
        [
            "# " + L("大肥鱼管家的终端用的 tmux 配置（只影响 tmux -L dafeiyu 这一个服务器，不影响你自己的 tmux）。每次打开“终端”页时重写"),
            "set -g history-limit 50000",
            "set -g mouse on",
            "set -g default-terminal \"\(defaultTerminal)\"",
            "set -as terminal-features \",*:RGB\"",
            "set -g escape-time 10",
            "set -g focus-events on",
            "set -g allow-rename off",
            "set -g set-titles off",
            "set -g base-index 1",
            "setw -g pane-base-index 1",
            "set -g renumber-windows on",
            "set -g status-style \"bg=#161a23,fg=#9aa3b5\"",
            "set -g status-left \"[#S] \"",
            "set -g status-left-length 40",
            "set -g status-right \"#{?client_prefix,^B ,}%H:%M\"",
            "setw -g window-status-current-style \"fg=#e6e9ef,bold\"",
            "",
        ].joined(separator: "\n")
    }

    /// 写好配置文件（内容一样时不动），返回路径
    @discardableResult
    public static func writeConfig(to path: String, defaultTerminal: String = Tmux.defaultTerminal()) throws -> String {
        let text = configText(defaultTerminal: defaultTerminal)
        if (try? String(contentsOfFile: path, encoding: .utf8)) == text { return path }
        try FileManager.default.createDirectory(atPath: Paths.parent(path), withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    public static var defaultConfigFile: String { Brand.support("Terminals/tmux.conf") }

    // MARK: 参数

    public static func escapeTrailingSemicolon(_ s: String) -> String {
        guard s.hasSuffix(";") else { return s }
        return String(s.dropLast()) + "\\;"
    }

    static let paneFields = [
        "#{session_name}", "#{session_id}", "#{window_id}", "#{window_index}", "#{window_name}", "#{pane_id}", "#{pane_index}",
        "#{pane_pid}", "#{pane_dead}", "#{pane_dead_status}", "#{pane_width}", "#{pane_height}", "#{window_activity}",
        "#{automatic-rename}", "#{@dfy_agent}", "#{@dfy_dir}", "#{host_short}", "#{pane_current_command}",
        "#{pane_current_path}", "#{pane_title}",
    ]

    public static func listPanesArguments() -> [String] {
        ["list-panes", "-a", "-F", paneFields.joined(separator: separator)]
    }

    public static func listSessionsArguments() -> [String] {
        ["list-sessions", "-F", ["#{session_name}", "#{session_id}", "#{@dfy_dir}"].joined(separator: separator)]
    }

    public static func parsePanes(_ text: String) -> [TmuxPane] {
        text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { parsePane(String($0)) }
    }

    static func parsePane(_ line: String) -> TmuxPane? {
        let f = line.components(separatedBy: separator)
        guard f.count >= paneFields.count, isPaneID(f[5]) else { return nil }
        var p = TmuxPane(session: f[0], sessionID: f[1], windowID: f[2], windowIndex: Int(f[3]) ?? 0, windowName: f[4],
                         paneID: f[5], paneIndex: Int(f[6]) ?? 0, path: f[18], command: f[17], pid: Int32(f[7]) ?? 0,
                         width: Int(f[10]) ?? 80, height: Int(f[11]) ?? 24,
                         // 标题放在最后：万一里面有分隔符，剩下的都算标题
                         title: f[19...].joined(separator: separator), host: f[16])
        p.dead = f[8] == "1"
        p.deadStatus = p.dead ? Int(f[9]) : nil
        p.activity = Double(f[12]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
        p.userNamed = f[13] == "0" || f[13] == "off"
        p.agent = f[14].isEmpty ? nil : f[14]
        p.workspace = f[15].isEmpty ? nil : f[15]
        return p
    }

    public static func parseSessions(_ text: String) -> [TmuxSession] {
        text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let f = line.components(separatedBy: separator)
            guard f.count >= 3, !f[0].isEmpty else { return nil }
            return TmuxSession(name: f[0], id: f[1], workspace: f[2].isEmpty ? nil : f[2])
        }
    }

    public static func newSessionArguments(name: String, directory: String, width: Int = defaultWidth, height: Int = defaultHeight,
                                           command: [String] = []) -> [String] {
        var a = ["new-session", "-d", "-P", "-F", "#{pane_id}", "-s", sessionSafe(name), "-c", directory,
                 "-x", String(width), "-y", String(height)]
        if !command.isEmpty { a += ["--"] + command }
        return a
    }

    public static func newWindowArguments(session: String, directory: String, name: String? = nil, command: [String] = []) -> [String] {
        // -d：不把它切成当前窗口（在 iTerm 里接着的人不会被拽走）；-t =名字: 精确匹配会话，放在下一个空位
        var a = ["new-window", "-d", "-P", "-F", "#{pane_id}", "-t", "=" + session + ":", "-c", directory]
        if let name, !name.isEmpty { a += ["-n", cleanName(name)] }
        if !command.isEmpty { a += ["--"] + command }
        return a
    }

    public static func splitArguments(pane: String, directory: String, horizontal: Bool, command: [String]) -> [String] {
        var a = ["split-window", "-d", "-P", "-F", "#{pane_id}", horizontal ? "-h" : "-v", "-t", pane, "-c", directory]
        if !command.isEmpty { a += ["--"] + command }
        return a
    }

    /// 抓画面：-e 带颜色，-N 保留行尾空格（背景色要画全），不加 -J（保持窗格原来的行，全屏程序的排版不乱）
    public static func captureArguments(pane: String, history: Int = 0) -> [String] {
        var a = ["capture-pane", "-p", "-e", "-N", "-t", pane]
        if history > 0 { a += ["-S", "-\(history)"] }
        return a
    }

    /// 同样的抓画面，写成控制模式里的一行命令（窗格 id 已经校验过，只有 %数字）
    public static func captureCommand(pane: String, history: Int = 0) -> String? {
        guard isPaneID(pane) else { return nil }
        return captureArguments(pane: pane, history: history).joined(separator: " ")
    }

    /// 光标、大小、历史行数、要不要鼠标事件、窗口大小（控制模式里一行命令）
    public static func cursorCommand(pane: String) -> String? {
        guard isPaneID(pane) else { return nil }
        return "display-message -p -t \(pane) '#{cursor_x} #{cursor_y} #{cursor_flag} #{pane_width} #{pane_height} #{alternate_on} #{history_size} "
            + "#{pane_in_mode} #{history_limit} #{mouse_any_flag} #{mouse_sgr_flag} #{window_width} #{window_height}'"
    }

    /// 解析 cursorCommand 的输出（老的 tmux 少几项时，少的那几项按 0 算）
    public static func parseCursor(_ line: String) -> TmuxPaneState? {
        let f = line.split(separator: " ").map(String.init)
        guard f.count >= 7, let x = Int(f[0]), let y = Int(f[1]), let w = Int(f[3]), let h = Int(f[4]) else { return nil }
        func int(_ i: Int) -> Int { i < f.count ? Int(f[i]) ?? 0 : 0 }
        return TmuxPaneState(x: x, y: y, visible: f[2] == "1", width: w, height: h, alternate: f[5] == "1", history: int(6),
                             historyLimit: int(8), mouse: int(9) == 1, mouseSGR: int(10) == 1,
                             windowWidth: f.count > 11 ? int(11) : w, windowHeight: f.count > 12 ? int(12) : h)
    }

    /// 历史现在有多少行（控制模式里一行命令）
    public static func historySizeCommand(pane: String) -> String? {
        guard isPaneID(pane) else { return nil }
        return "display-message -p -t \(pane) '#{history_size} #{pane_width}'"
    }

    /// 抓第 start 到第 end 行（tmux 的行号：0 是可见部分的第一行，负数是历史，-1 是最近的一行历史）
    public static func captureCommand(pane: String, start: Int, end: Int) -> String? {
        guard isPaneID(pane) else { return nil }
        return "capture-pane -p -e -N -t \(pane) -S \(start) -E \(end)"
    }

    // MARK: 控制模式里送字、送键

    /// 控制模式里的一个参数：用双引号包起来。双引号里 tmux 会处理的字符（反斜杠、双引号、$、~）和控制字符都转义（换行写成 \n），
    /// 别的（中文、emoji、; # { }）原样放着。这样一行命令里不会出现真的换行，字也不会被 tmux 改掉
    public static func quoted(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "$": out += "\\$"
            case "~": out += "\\~"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{1B}": out += "\\e"
            default:
                if u.value < 0x20 || u.value == 0x7F {
                    out += String(format: "\\%03o", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }

    /// 送字或者送一个键（控制模式里的一行）
    public static func sendCommand(pane: String, input: TmuxInput) -> String? {
        guard isPaneID(pane) else { return nil }
        switch input {
        case .literal(let text): return text.isEmpty ? nil : "send-keys -t \(pane) -l -- " + quoted(text)
        case .key(let name): return name.isEmpty ? nil : "send-keys -t \(pane) -- " + quoted(name)
        }
    }

    /// 原样送几个字节（鼠标滚轮的转义序列）
    public static func sendBytesCommand(pane: String, bytes: [UInt8]) -> String? {
        guard isPaneID(pane), !bytes.isEmpty else { return nil }
        return "send-keys -t \(pane) -H " + bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    public static func sendBytesArguments(pane: String, bytes: [UInt8]) -> [String] {
        ["send-keys", "-t", pane, "-H"] + bytes.map { String(format: "%02x", $0) }
    }

    /// 粘贴：先放进一个临时缓冲，再贴进窗格（-p：程序要的话包上“括号粘贴”的标记，多行不会一行行执行；-d：贴完删掉缓冲）。
    /// 换行由 paste-buffer 换成回车，和在终端里粘贴一样
    public static func pasteCommands(pane: String, buffer: String, text: String) -> [String]? {
        guard isPaneID(pane), !text.isEmpty else { return nil }
        return ["set-buffer -b \(quoted(buffer)) -- " + quoted(text), "paste-buffer -p -d -b \(quoted(buffer)) -t \(pane)"]
    }

    public static func pasteArguments(pane: String, buffer: String, text: String) -> [[String]] {
        [["set-buffer", "-b", buffer, "--", text], ["paste-buffer", "-p", "-d", "-b", buffer, "-t", pane]]
    }

    /// 把窗口改成 cols × rows（tmux 同时把这个窗口的 window-size 设成 manual：大小不再跟着接上的客户端变）
    public static func resizeWindowArguments(window: String, cols: Int, rows: Int) -> [String]? {
        guard isWindowID(window), cols > 0, rows > 0 else { return nil }
        return ["resize-window", "-t", window, "-x", String(cols), "-y", String(rows)]
    }

    /// 让窗口大小重新跟着客户端走（去掉窗口自己的 window-size，用全局的 latest）：在 iTerm 里接上前用
    public static func followClientSizeArguments(window: String) -> [String]? {
        guard isWindowID(window) else { return nil }
        return ["set-option", "-w", "-u", "-t", window, "window-size"]
    }

    /// 鼠标滚轮的转义序列（窗格里的程序要鼠标事件时送给它）。x、y 从 0 数
    public static func wheelBytes(up: Bool, x: Int, y: Int, sgr: Bool) -> [UInt8] {
        let button = up ? 64 : 65
        if sgr { return Array("\u{1B}[<\(button);\(x + 1);\(y + 1)M".utf8) }
        // 老的编码：每个值加 32 放进一个字节，最大 223
        func byte(_ v: Int) -> UInt8 { UInt8(min(255, 32 + max(0, v))) }
        return [0x1B, 0x5B, 0x4D, byte(button), byte(min(222, x) + 1), byte(min(222, y) + 1)]
    }

    public static func sendKeysArguments(pane: String, input: TmuxInput) -> [String] {
        switch input {
        case .literal(let text):
            // -l：原样送这些字（不当成键名）；-- 之后的不当成选项（字可能以“-”开头）
            return ["send-keys", "-t", pane, "-l", "--", text]
        case .key(let name):
            return ["send-keys", "-t", pane, "--", name]
        }
    }

    /// 一行字 + 回车。控制字符（换行、Esc……）不能夹在 -l 的字里，拆开：换行变成回车键，其余的扔掉
    public static func lineInputs(_ text: String, enter: Bool = true) -> [TmuxInput] {
        var out: [TmuxInput] = []
        var buffer = ""
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" {
                if !buffer.isEmpty { out.append(.literal(buffer)); buffer = "" }
                out.append(.key("Enter"))
            } else if scalar == "\t" {
                buffer.unicodeScalars.append(scalar)
            } else if scalar.value < 0x20 || scalar.value == 0x7F || (0x80..<0xA0).contains(scalar.value) {
                continue
            } else {
                buffer.unicodeScalars.append(scalar)
            }
        }
        if !buffer.isEmpty { out.append(.literal(buffer)) }
        if enter { out.append(.key("Enter")) }
        return out
    }

    // MARK: 名字

    public static func isPaneID(_ s: String) -> Bool { s.range(of: #"^%[0-9]+$"#, options: .regularExpression) != nil }
    public static func isWindowID(_ s: String) -> Bool { s.range(of: #"^@[0-9]+$"#, options: .regularExpression) != nil }
    public static func isSessionID(_ s: String) -> Bool { s.range(of: #"^\$[0-9]+$"#, options: .regularExpression) != nil }

    /// 会话名不能有“.”和“:”（tmux 用它们分隔窗口、窗格），也不要空白和控制字符
    public static func sessionSafe(_ s: String) -> String {
        var out = ""
        for ch in s.unicodeScalars {
            if ch == "." || ch == ":" || ch.value < 0x21 || ch.value == 0x7F { out.append("-") } else { out.unicodeScalars.append(ch) }
        }
        return out.isEmpty ? "dfy" : out
    }

    /// 窗口名：去掉控制字符，最长 60 个字
    public static func cleanName(_ s: String) -> String {
        let flat = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }))
            .trimmingCharacters(in: .whitespaces)
        return String(flat.prefix(60))
    }

    /// 给一个文件夹起会话名：dfy-<仓库>（仓库本身）、dfy-<仓库>-<worktree>（worktree）、dfy-<文件夹>（别的文件夹）。
    /// 被占用了加 -2、-3……
    public static func sessionName(repo: String?, checkout: String?, directory: String, taken: Set<String>) -> String {
        func part(_ s: String) -> String {
            Worktrees.slug(s, maxLength: 24).replacingOccurrences(of: ".", with: "-")
        }
        var pieces = ["dfy"]
        if let repo, !part(repo).isEmpty {
            pieces.append(part(repo))
            if let checkout, !part(checkout).isEmpty, part(checkout) != part(repo) { pieces.append(part(checkout)) }
        } else {
            let name = directory == Paths.home ? "home" : part(Paths.name(directory))
            pieces.append(name.isEmpty ? "term" : name)
        }
        let base = pieces.joined(separator: "-")
        guard taken.contains(base) else { return base }
        var n = 2
        while taken.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }

    /// 在 iTerm / 终端里接上某个会话的命令（会话名是我们起的，只有字母数字和 -_）
    public static func attachCommand(tmux: String, socketPath: String?, socketName: String, session: String) -> String {
        let socket = socketPath.map { "-S \(Shell.quote($0))" } ?? "-L \(Shell.quote(socketName))"
        return "exec \(Shell.quote(tmux)) \(socket) attach -t \(Shell.quote("=" + session))"
    }

    public static func errorText(_ r: ShellResult) -> String {
        if r.timedOut { return L("tmux 超过时间没有响应") }
        let e = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return e.isEmpty ? L("退出码 \(r.status)") : e
    }

    /// $TMUX（“socket 路径,服务器进程号,会话序号”）里的 socket 路径
    public static func socketPath(fromTMUX value: String?) -> String? {
        guard let value, let first = value.split(separator: ",", omittingEmptySubsequences: false).first, first.hasPrefix("/") else { return nil }
        return String(first)
    }

    /// 这个 socket 是不是大肥鱼管家的服务器：知道服务器的 socket 路径时比路径，不知道时比名字（-L 的名字就是文件名）
    public static func isOurSocket(_ path: String?, socketName: String = TmuxServer.defaultSocketName, knownPath: String? = nil) -> Bool {
        guard let path, !path.isEmpty else { return false }
        if let knownPath {
            return path == knownPath || Paths.realpath(path).map { $0 == (Paths.realpath(knownPath) ?? knownPath) } == true
        }
        return Paths.name(path) == socketName
    }
}
