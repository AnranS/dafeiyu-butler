import Foundation

// 开机自启项：开机 / 登录时会自己跑起来的东西。
//   · 登录项：登录时打开的应用（系统设置 › 通用 › 登录项与扩展 里“登录时打开”那一栏），通过“系统事件”读和改
//   · 用户的后台项目：~/Library/LaunchAgents，可以停用 / 启用（launchctl disable / enable，重启后仍然有效）
//   · 所有用户的后台项目：/Library/LaunchAgents、/Library/LaunchDaemons，只列出来——改它们要管理员权限，去系统设置里关
// 只动 launchd 的开关和登录项列表，不删任何文件。

public struct StartupItem: Identifiable, Sendable, Equatable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable {
        /// 登录时打开的应用
        case loginItem
        /// ~/Library/LaunchAgents
        case userAgent
        /// /Library/LaunchAgents
        case globalAgent
        /// /Library/LaunchDaemons
        case globalDaemon

        public var title: String {
            switch self {
            case .loginItem: return L("登录时打开的应用")
            case .userAgent: return L("后台项目（当前用户）")
            case .globalAgent: return L("后台项目（所有用户）")
            case .globalDaemon: return L("系统服务（所有用户，开机就运行）")
            }
        }

        public var location: String? {
            switch self {
            case .loginItem: return nil
            case .userAgent: return "~/Library/LaunchAgents"
            case .globalAgent: return "/Library/LaunchAgents"
            case .globalDaemon: return "/Library/LaunchDaemons"
            }
        }

        /// 大肥鱼管家能不能直接开关（不用管理员权限）
        public var isEditable: Bool { self == .loginItem || self == .userAgent }
    }

    public var id: String { "\(kind.rawValue):\(label)" }
    public var kind: Kind
    /// 显示的名字：应用名，或者从程序路径、标签里看出来的名字
    public var name: String
    /// launchd 的标签；登录项是应用的名字
    public var label: String
    /// plist 的路径；登录项是应用的路径
    public var path: String
    /// 运行的程序（命令行）
    public var program: String?
    /// 属于哪个应用（程序在某个 .app 里时）
    public var appPath: String?
    /// 没被停用
    public var enabled: Bool
    /// 现在在跑（读不到的是 nil）
    public var running: Bool?
    public var runAtLoad: Bool
    public var keepAlive: Bool
    /// 登录项：打开时隐藏
    public var hidden: Bool
    /// 安全软件、VPN、输入法、网盘同步这些：不提供停用
    public var isProtected: Bool

    public init(kind: Kind, name: String, label: String, path: String, program: String? = nil, appPath: String? = nil, enabled: Bool = true,
                running: Bool? = nil, runAtLoad: Bool = false, keepAlive: Bool = false, hidden: Bool = false, isProtected: Bool = false) {
        self.kind = kind
        self.name = name
        self.label = label
        self.path = path
        self.program = program
        self.appPath = appPath
        self.enabled = enabled
        self.running = running
        self.runAtLoad = runAtLoad
        self.keepAlive = keepAlive
        self.hidden = hidden
        self.isProtected = isProtected
    }

    /// 什么时候跑：“登录时运行”“一直保持运行”“需要时才运行”
    public var trigger: String {
        switch kind {
        case .loginItem: return hidden ? L("登录时打开（隐藏）") : L("登录时打开")
        case .globalDaemon:
            return keepAlive ? L("开机后一直保持运行") : runAtLoad ? L("开机时运行") : L("需要时才运行")
        case .userAgent, .globalAgent:
            return keepAlive ? L("登录后一直保持运行") : runAtLoad ? L("登录时运行") : L("需要时才运行")
        }
    }

    /// 真的会在开机 / 登录时自己跑起来（“需要时才运行”的只是登记在那儿）
    public var startsAutomatically: Bool { kind == .loginItem || runAtLoad || keepAlive }
}

public enum StartupItems {
    // MARK: 读

    /// `launchctl print-disabled` 的输出 → 标签: 是不是被停用了。
    /// 新系统写 `"label" => disabled` / `enabled`，老系统写 `=> true` / `false`（true 是停用）
    public static func parseDisabled(_ output: String) -> [String: Bool] {
        var out: [String: Bool] = [:]
        for line in output.split(separator: "\n") {
            guard let arrow = line.range(of: "=>") else { continue }
            let label = line[..<arrow.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: " \t\""))
            let state = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
            guard !label.isEmpty else { continue }
            if state == "disabled" || state == "true" { out[label] = true }
            else if state == "enabled" || state == "false" { out[label] = false }
        }
        return out
    }

    /// `launchctl list` 的输出（PID  Status  Label）→ 标签: PID（没在跑的是 nil）
    public static func parseList(_ output: String) -> [String: Int32?] {
        var out: [String: Int32?] = [:]
        for line in output.split(separator: "\n").dropFirst() {
            let cols = line.split(separator: "\t").map(String.init)
            guard cols.count >= 3 else { continue }
            out[cols[2]] = Int32(cols[0])
        }
        return out
    }

    /// 从一份 launchd 的 plist 读出一项。读不出标签的用文件名
    public static func item(kind: StartupItem.Kind, plistPath: String, dict: [String: Any], disabled: [String: Bool],
                            running: [String: Int32?]?) -> StartupItem {
        let file = Paths.name(plistPath)
        let label = dict["Label"] as? String ?? (file.hasSuffix(".plist") ? String(file.dropLast(6)) : file)
        let arguments = dict["ProgramArguments"] as? [String]
        let executable = (dict["Program"] as? String) ?? arguments?.first
        let program = (dict["Program"] as? String) ?? arguments?.joined(separator: " ")
        let appPath = executable.flatMap { path -> String? in
            guard let r = path.range(of: ".app/") else { return nil }
            return String(path[..<r.lowerBound]) + ".app"
        }
        let keepAlive = (dict["KeepAlive"] as? Bool) ?? (dict["KeepAlive"] is [String: Any])
        // plist 里的 Disabled 是默认值，launchctl enable / disable 记下来的那份优先
        let isDisabled = disabled[label] ?? (dict["Disabled"] as? Bool ?? false)
        var isRunning: Bool?
        if let running { isRunning = running[label].map { $0 != nil } ?? false }
        return StartupItem(kind: kind, name: displayName(label: label, executable: executable, appPath: appPath), label: label,
                           path: plistPath, program: program, appPath: appPath, enabled: !isDisabled, running: isRunning,
                           runAtLoad: dict["RunAtLoad"] as? Bool ?? false, keepAlive: keepAlive,
                           isProtected: ProtectedSoftware.matches(label) || ProtectedSoftware.matches(program ?? ""))
    }

    /// 显示的名字：在某个 .app 里的用应用名；不然用程序的文件名；再不然用标签
    public static func displayName(label: String, executable: String?, appPath: String?) -> String {
        if let appPath {
            let name = Paths.name(appPath)
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        if let executable {
            let name = Paths.name(executable)
            // 脚本解释器不算名字（/bin/sh -c …）
            if !name.isEmpty, !["sh", "bash", "zsh", "env", "python", "python3", "node", "ruby", "perl", "osascript", "open"].contains(name) {
                return name
            }
        }
        return label
    }

    private static func scanDirectory(_ dir: String, kind: StartupItem.Kind, disabled: [String: Bool], running: [String: Int32?]?) -> [StartupItem] {
        Paths.children(dir).filter { $0.hasSuffix(".plist") }.compactMap { name in
            let path = Paths.join(dir, name)
            guard let dict = NSDictionary(contentsOfFile: path) as? [String: Any] else { return nil }
            return item(kind: kind, plistPath: path, dict: dict, disabled: disabled, running: running)
        }
    }

    /// 后台项目：用户的、所有用户的、系统服务。（登录项要通过“系统事件”读，见 loginItems）
    public static func scanLaunchItems(home: String = Paths.home) -> [StartupItem] {
        let uid = getuid()
        let userDisabled = parseDisabled(Shell.run("/bin/launchctl", ["print-disabled", "gui/\(uid)"], timeout: 10).stdout)
        let systemDisabled = parseDisabled(Shell.run("/bin/launchctl", ["print-disabled", "system"], timeout: 10).stdout)
        let running = parseList(Shell.run("/bin/launchctl", ["list"], timeout: 10).stdout)
        var out = scanDirectory(Paths.join(home, "Library/LaunchAgents"), kind: .userAgent, disabled: userDisabled, running: running)
        out += scanDirectory("/Library/LaunchAgents", kind: .globalAgent, disabled: userDisabled, running: running)
        // 系统服务在 system 域里跑，普通用户看不到它们的进程
        out += scanDirectory("/Library/LaunchDaemons", kind: .globalDaemon, disabled: systemDisabled, running: nil)
        return sorted(out)
    }

    public static func sorted(_ items: [StartupItem]) -> [StartupItem] {
        let order = StartupItem.Kind.allCases
        return items.sorted { a, b in
            if a.kind != b.kind { return order.firstIndex(of: a.kind)! < order.firstIndex(of: b.kind)! }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    // MARK: 登录项（系统事件）

    /// 读登录项的 AppleScript：每项一行，名字、路径、是否隐藏之间用制表符隔开
    static let loginItemsScript = """
    tell application "System Events"
        set out to ""
        repeat with i in login items
            set p to ""
            try
                set p to path of i
            end try
            set out to out & (name of i) & tab & p & tab & (hidden of i) & linefeed
        end repeat
        return out
    end tell
    """

    public static func parseLoginItems(_ output: String) -> [StartupItem] {
        output.split(separator: "\n").compactMap { line in
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard let name = cols.first?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
            let path = cols.count > 1 ? cols[1] : ""
            let hidden = cols.count > 2 && cols[2].trimmingCharacters(in: .whitespaces).lowercased() == "true"
            return StartupItem(kind: .loginItem, name: name, label: name, path: path, appPath: path.hasSuffix(".app") ? path : nil,
                               enabled: true, hidden: hidden, isProtected: ProtectedSoftware.matches(name) || ProtectedSoftware.matches(path))
        }
    }

    public enum LoginItemsResult: Sendable, Equatable {
        case items([StartupItem])
        /// 没有“自动化”权限（或者系统事件没回应）
        case denied(String)
    }

    /// 读登录项。第一次会请求“自动化”权限（控制“系统事件”）
    public static func loginItems() -> LoginItemsResult {
        let r = Shell.run("/usr/bin/osascript", ["-e", loginItemsScript], timeout: 30)
        guard r.status == 0 else { return .denied(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return .items(sorted(parseLoginItems(r.stdout)))
    }

    /// AppleScript 字符串里的引号和反斜杠要转义
    static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func addLoginItemScript(path: String, hidden: Bool) -> String {
        "tell application \"System Events\" to make login item at end with properties {path:\(appleScriptString(path)), hidden:\(hidden)}"
    }

    static func removeLoginItemScript(name: String) -> String {
        "tell application \"System Events\" to delete (every login item whose name is \(appleScriptString(name)))"
    }

    /// 把一个应用加进登录项
    public static func addLoginItem(path: String, hidden: Bool = false) -> ShellResult {
        Shell.run("/usr/bin/osascript", ["-e", addLoginItemScript(path: path, hidden: hidden)], timeout: 30)
    }

    /// 从登录项里拿掉（只是不再登录时打开，应用本身不动）
    public static func removeLoginItem(name: String) -> ShellResult {
        Shell.run("/usr/bin/osascript", ["-e", removeLoginItemScript(name: name)], timeout: 30)
    }

    // MARK: 启用 / 停用后台项目

    /// 停用 / 启用一个用户的后台项目要跑的命令。
    /// 停用：先记下“不许加载”（重启后仍然有效），再从 launchd 里卸掉正在跑的；启用：反过来。
    /// 卸载 / 加载那一步失败不要紧（本来就没加载 / 已经加载了）
    public static func toggleCommands(_ item: StartupItem, enable: Bool, uid: uid_t = getuid()) -> [[String]] {
        guard item.kind == .userAgent else { return [] }
        let target = "gui/\(uid)/\(item.label)"
        return enable
            ? [["/bin/launchctl", "enable", target], ["/bin/launchctl", "bootstrap", "gui/\(uid)", item.path]]
            : [["/bin/launchctl", "disable", target], ["/bin/launchctl", "bootout", target]]
    }

    /// 停用 / 启用。返回 nil 是成了，不然是出错信息
    public static func setEnabled(_ item: StartupItem, _ enable: Bool) -> String? {
        let commands = toggleCommands(item, enable: enable)
        guard let first = commands.first else { return L("这一项要管理员权限才能改，请到系统设置 › 通用 › 登录项与扩展里关") }
        let r = Shell.run(first[0], Array(first.dropFirst()), timeout: 15)
        guard r.status == 0 else {
            let detail = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return detail.isEmpty ? L("launchctl 没有成功（退出码 \(r.status)）") : detail
        }
        for c in commands.dropFirst() { _ = Shell.run(c[0], Array(c.dropFirst()), timeout: 15) }
        return nil
    }
}
