import Darwin
import Foundation

/// 用户在终端里看到的环境变量（由登录 shell 解析出来的 PATH、JAVA_HOME……）。
/// GUI App 由 launchd 启动，PATH 只有 /usr/bin:/bin:/usr/sbin:/sbin，直接拿它检测开发工具会错，所以要先跑一次登录 shell。
public struct LoginEnvironment: Codable, Sendable {
    public var variables: [String: String]
    /// 用户的登录 shell
    public var shell: String
    /// 登录 shell 启动耗时（秒）
    public var startupTime: Double
    /// 解析失败的原因（这时退回到常见目录拼出来的 PATH）
    public var error: String?

    public init(variables: [String: String], shell: String, startupTime: Double, error: String? = nil) {
        self.variables = variables
        self.shell = shell
        self.startupTime = startupTime
        self.error = error
    }

    public subscript(_ key: String) -> String? { variables[key] }

    public var path: [String] { (variables["PATH"] ?? "").split(separator: ":").map(String.init) }

    public var home: String { variables["HOME"] ?? Paths.home }

    /// 自建的开发环境目录（DEVTOOLS_HOME），不存在时为 nil
    public var devtoolsHome: String? {
        guard let p = variables["DEVTOOLS_HOME"], !p.isEmpty, Paths.isDirectory(p) else { return nil }
        return p
    }

    /// 和终端里一样，按 PATH 顺序找第一个可执行文件
    public func which(_ name: String) -> String? { whichAll(name).first }

    /// PATH 里所有同名的可执行文件（按顺序，路径相同的只算一次）
    public func whichAll(_ name: String) -> [String] {
        if name.contains("/") { return FileManager.default.isExecutableFile(atPath: name) ? [name] : [] }
        var out: [String] = []
        for dir in path where !dir.isEmpty {
            let p = Paths.join(dir, name)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), !isDir.boolValue,
                  FileManager.default.isExecutableFile(atPath: p), !out.contains(p) else { continue }
            out.append(p)
        }
        return out
    }

    /// 给子进程用的环境：登录环境 + 不让工具自作主张的几个变量
    public var processEnvironment: [String: String] {
        var env = variables
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        return env
    }

    /// 运行一个命令（按 PATH 找可执行文件），收集输出
    public func run(_ command: String, _ args: [String], timeout: TimeInterval = 20, cwd: String? = nil) -> ShellResult {
        guard let exe = which(command) else {
            return ShellResult(status: -1, stdout: "", stderr: L("找不到命令 \(command)"), timedOut: false)
        }
        return Shell.run(exe, args, timeout: timeout, environment: processEnvironment, cwd: cwd)
    }

    // MARK: - 解析

    private static let cache = Locked<LoginEnvironment?>(nil)

    /// 缓存的登录环境（第一次调用时解析，约 0.05–1 秒）
    public static func current(refresh: Bool = false) -> LoginEnvironment {
        if !refresh, let env = cache.withLock({ $0 }) { return env }
        let env = resolve()
        cache.withLock { $0 = env }
        return env
    }

    /// 用户的登录 shell（/etc/passwd 里配置的那个）
    public static var userShell: String {
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell {
            let s = String(cString: sh)
            if !s.isEmpty, FileManager.default.isExecutableFile(atPath: s) { return s }
        }
        return ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    }

    static let startMarker = "__POMELO_ENV_START__"
    static let endMarker = "__POMELO_ENV_END__"

    /// 跑一次交互式登录 shell，打印环境变量。和打开“终端”时一样从 launchd 的 PATH 开始
    public static func resolve(shell: String = userShell, timeout: TimeInterval = 10) -> LoginEnvironment {
        let home = Paths.home
        var base: [String: String] = [
            "HOME": home, "USER": NSUserName(), "LOGNAME": NSUserName(), "SHELL": shell,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "dumb",
            "LANG": ProcessInfo.processInfo.environment["LANG"] ?? "en_US.UTF-8",
        ]
        if let tmp = ProcessInfo.processInfo.environment["TMPDIR"] { base["TMPDIR"] = tmp }
        let script = "printf '\(startMarker)'; /usr/bin/env -0; printf '\(endMarker)'"
        let t0 = Date()
        let r = Shell.run(shell, ["-i", "-l", "-c", script], timeout: timeout, environment: base, cwd: home)
        let elapsed = Date().timeIntervalSince(t0)
        if let vars = parse(r.stdout), vars["PATH"] != nil {
            return LoginEnvironment(variables: vars, shell: shell, startupTime: elapsed)
        }
        // 解析失败：退回常见目录
        var fallback = ProcessInfo.processInfo.environment
        fallback["PATH"] = Shell.searchPaths.joined(separator: ":")
        fallback["HOME"] = home
        let reason = r.timedOut ? L("登录 shell 超过 \(Int(timeout)) 秒没有结束") : L("无法解析登录 shell 的输出（退出码 \(r.status)）")
        return LoginEnvironment(variables: fallback, shell: shell, startupTime: elapsed, error: reason)
    }

    /// 从 `printf 开始标记; env -0; printf 结束标记` 的输出里取出变量（shell 启动时打印的其他内容会被忽略）
    static func parse(_ output: String) -> [String: String]? {
        guard let start = output.range(of: startMarker), let end = output.range(of: endMarker, range: start.upperBound..<output.endIndex)
        else { return nil }
        var vars: [String: String] = [:]
        for entry in output[start.upperBound..<end.lowerBound].split(separator: "\0", omittingEmptySubsequences: true) {
            guard let eq = entry.firstIndex(of: "="), eq != entry.startIndex else { continue }
            vars[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
        }
        return vars.isEmpty ? nil : vars
    }
}
