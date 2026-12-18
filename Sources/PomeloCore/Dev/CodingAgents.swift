import Foundation

/// 编程智能体的命令行（Claude Code、Codex、Antigravity、Gemini CLI、Cursor Agent、OpenCode、Kimi）：
/// 终端里找不找得到、是哪个版本、登录了没有。
///
/// 只跑只读的命令：`--version`，以及工具自己的“登录状态”命令（`claude auth status --json`、`codex login status`、
/// `cursor-agent status`）。不读任何凭据文件，不登录、不开会话。登录状态命令先看 `--help` 里有没有这个子命令再跑——
/// 老版本的 `claude` 不认识 `auth` 时会把它当成一句话、开一个会话。每个命令最多等 3 秒，放在后台线程。
/// 结果按可执行文件的真实路径 + 大小 + 修改时间缓存（参考 T3 Code 的 localBinaryProbe）：没升级就不用再问版本
public struct CodingAgentCLI: Codable, Sendable, Identifiable, Hashable {
    public enum Auth: String, Codable, Sendable {
        case signedIn, signedOut
        /// 问了，但没看懂 / 超时了
        case unknown
        /// 这个工具（这个版本）没有只读的登录状态命令
        case unsupported
    }

    public var id: String { command }
    public var name: String
    public var command: String
    /// 终端里找到的位置（没装时为 nil）
    public var path: String?
    public var version: String?
    public var auth: Auth = .unsupported
    /// 怎么登录的：ChatGPT、API Key、订阅账号……（不含邮箱、密钥）
    public var authDetail: String?
    /// 没装时给的官方安装命令
    public var installCommand: String?
    /// 没有安装命令时的说明
    public var installNote: String?

    public var isInstalled: Bool { path != nil }

    public init(name: String, command: String, path: String? = nil, version: String? = nil, auth: Auth = .unsupported,
                authDetail: String? = nil, installCommand: String? = nil, installNote: String? = nil) {
        self.name = name
        self.command = command
        self.path = path
        self.version = version
        self.auth = auth
        self.authDetail = authDetail
        self.installCommand = installCommand
        self.installNote = installNote
    }
}

public enum CodingAgents {
    enum AuthProbe: Sendable { case claude, codex, cursor, none }

    struct Known: Sendable {
        let command: String
        let name: String
        let install: String?
        let note: String?
        let auth: AuthProbe
    }

    /// 顺序就是界面上的顺序
    static let known: [Known] = [
        Known(command: "claude", name: "Claude Code", install: "curl -fsSL https://claude.ai/install.sh | bash", note: nil, auth: .claude),
        Known(command: "codex", name: "Codex", install: "npm install -g @openai/codex", note: nil, auth: .codex),
        Known(command: "agy", name: "Antigravity", install: nil, note: L("在 Antigravity 应用里安装 agy 命令"), auth: .none),
        Known(command: "gemini", name: "Gemini CLI", install: "npm install -g @google/gemini-cli", note: nil, auth: .none),
        Known(command: "cursor-agent", name: "Cursor Agent", install: "curl https://cursor.com/install -fsS | bash", note: nil, auth: .cursor),
        Known(command: "opencode", name: "OpenCode", install: "curl -fsSL https://opencode.ai/install | bash", note: nil, auth: .none),
        Known(command: "kimi", name: "Kimi Code", install: "curl -fsSL https://code.kimi.com/kimi-code/install.sh | bash", note: nil, auth: .none),
    ]

    public static var commands: [String] { known.map(\.command) }

    /// 查一遍。refreshAuth 为 false 时登录状态用 10 分钟内问过的结果
    public static func scan(env: LoginEnvironment, refreshAuth: Bool = false, cache: CodingAgentProbeCache = CodingAgentProbeCache(),
                            timeout: TimeInterval = 3) -> [CodingAgentCLI] {
        var results = [CodingAgentCLI?](repeating: nil, count: known.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: known.count) { i in
            let r = probe(known[i], env: env, refreshAuth: refreshAuth, cache: cache, timeout: timeout)
            lock.withLock { results[i] = r }
        }
        cache.save()
        return results.compactMap { $0 }
    }

    static func probe(_ k: Known, env: LoginEnvironment, refreshAuth: Bool, cache: CodingAgentProbeCache,
                      timeout: TimeInterval) -> CodingAgentCLI {
        var out = CodingAgentCLI(name: k.name, command: k.command, installCommand: k.install, installNote: k.note)
        guard let path = env.which(k.command) else { return out }
        out.path = path
        let key = CodingAgentProbeCache.key(path)
        var entry = cache.entry(key) ?? CodingAgentProbeCache.Entry()
        let run = { (args: [String]) in Shell.run(path, args, timeout: timeout, environment: env.processEnvironment) }
        if entry.version == nil {
            let r = run(["--version"])
            entry.version = versionText(r.stdout.isEmpty ? r.stderr : r.stdout)
        }
        out.version = entry.version
        if k.auth != .none {
            if entry.authSupported == nil {
                // 先看帮助里有没有这个子命令（--help 不会开会话）
                let help: ShellResult
                switch k.auth {
                case .claude: help = run(["auth", "--help"])
                case .codex: help = run(["login", "--help"])
                default: help = run(["--help"])
                }
                if !help.timedOut { entry.authSupported = listsSubcommand(help.stdout + "\n" + help.stderr, "status") }
            }
            if entry.authSupported == true {
                let fresh = entry.authAt.map { Date().timeIntervalSince1970 - $0 < 600 } ?? false
                if refreshAuth || !fresh || entry.auth == nil {
                    let parsed: (CodingAgentCLI.Auth, String?)
                    switch k.auth {
                    case .claude: parsed = parseClaudeAuth(run(["auth", "status", "--json"]))
                    case .codex: parsed = parseCodexLogin(run(["login", "status"]))
                    case .cursor: parsed = parseCursorStatus(run(["status", "--format", "json"]))
                    case .none: parsed = (.unsupported, nil)
                    }
                    entry.auth = parsed.0
                    entry.authDetail = parsed.1
                    entry.authAt = Date().timeIntervalSince1970
                }
                out.auth = entry.auth ?? .unknown
                out.authDetail = entry.authDetail
            } else {
                out.auth = entry.authSupported == false ? .unsupported : .unknown
            }
        }
        cache.set(key, entry)
        return out
    }

    // MARK: 解析

    /// `--version` 的输出里的版本号（“2.1.349 (Claude Code)”、“codex-cli 0.177.4”、“2026.08.11-e8db854”）
    static func versionText(_ output: String) -> String? {
        let line = output.split(separator: "\n").first { $0.contains(where: \.isNumber) }.map(String.init) ?? ""
        if let v = AgentHookConfig.parseVersion(line) {
            return v.trimmingCharacters(in: CharacterSet(charactersIn: ",;:"))
        }
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : String(t.prefix(40))
    }

    /// 帮助里列着这个子命令（行首是它，或者“status|whoami”这样带别名的）
    static func listsSubcommand(_ help: String, _ name: String) -> Bool {
        help.split(separator: "\n").contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t == name || t.hasPrefix(name + " ") || t.hasPrefix(name + "|")
        }
    }

    /// `claude auth status --json`：loggedIn、authMethod、apiProvider（不读、不显示邮箱）
    static func parseClaudeAuth(_ r: ShellResult) -> (CodingAgentCLI.Auth, String?) {
        guard !r.timedOut, let obj = (try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8))) as? [String: Any],
              let logged = obj["loggedIn"] as? Bool else { return (.unknown, nil) }
        guard logged else { return (.signedOut, nil) }
        var detail: String?
        switch (obj["authMethod"] as? String ?? "").lowercased() {
        case "claude.ai", "claudeai", "oauth": detail = L("Claude 订阅账号")
        case "api_key", "apikey", "api-key": detail = "API Key"
        case "oauth_token", "auth_token": detail = L("令牌（环境变量或网关）")
        case "": detail = nil
        case let other: detail = other
        }
        let provider = (obj["apiProvider"] as? String ?? "").lowercased()
        if !provider.isEmpty, provider != "firstparty" {
            let name = ["bedrock": "Amazon Bedrock", "vertex": "Google Vertex AI", "foundry": "Microsoft Foundry"][provider] ?? provider
            detail = detail.map { "\($0) · \(name)" } ?? name
        }
        return (.signedIn, detail)
    }

    /// `codex login status`：“Logged in using ChatGPT” / “Logged in using an API key - sk-…”（只认方式，不留密钥）/ “Not logged in”
    static func parseCodexLogin(_ r: ShellResult) -> (CodingAgentCLI.Auth, String?) {
        guard !r.timedOut else { return (.unknown, nil) }
        let text = (r.stdout + "\n" + r.stderr).lowercased()
        if text.contains("not logged in") { return (.signedOut, nil) }
        guard text.contains("logged in") else { return (.unknown, nil) }
        if text.contains("chatgpt") { return (.signedIn, "ChatGPT") }
        if text.contains("api key") { return (.signedIn, "API Key") }
        if text.contains("access token") { return (.signedIn, L("访问令牌")) }
        return (.signedIn, nil)
    }

    /// `cursor-agent status --format json`：isAuthenticated
    static func parseCursorStatus(_ r: ShellResult) -> (CodingAgentCLI.Auth, String?) {
        guard !r.timedOut else { return (.unknown, nil) }
        // 前面可能先打了一行别的字：从第一个 { 开始解
        let s = r.stdout
        guard let brace = s.firstIndex(of: "{"),
              let obj = (try? JSONSerialization.jsonObject(with: Data(s[brace...].utf8))) as? [String: Any],
              let ok = obj["isAuthenticated"] as? Bool else { return (.unknown, nil) }
        return (ok ? .signedIn : .signedOut, nil)
    }
}

/// 探测结果的缓存：按可执行文件的真实路径 + 大小 + 修改时间。升级、换了一个安装以后键就变了，自然重新探测
public final class CodingAgentProbeCache: @unchecked Sendable {
    struct Entry: Codable {
        var version: String?
        /// 有没有只读的登录状态命令；nil = 还没看过
        var authSupported: Bool?
        var auth: CodingAgentCLI.Auth?
        var authDetail: String?
        var authAt: Double?
    }

    private let path: String?
    private let lock = NSLock()
    private var entries: [String: Entry]
    private var dirty = false

    /// path 为 nil 时只在内存里
    public init(path: String? = Brand.cache("Agents/cli-probe.json")) {
        self.path = path
        entries = path.flatMap { FileManager.default.contents(atPath: $0) }
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    static func key(_ path: String) -> String {
        let real = Paths.realpath(path) ?? path
        var st = stat()
        guard stat(real, &st) == 0 else { return real }
        return "\(real)|\(st.st_size)|\(st.st_mtimespec.tv_sec)"
    }

    func entry(_ key: String) -> Entry? { lock.withLock { entries[key] } }

    func set(_ key: String, _ e: Entry) {
        lock.withLock {
            // 升级留下的旧键不用攒着：同一个真实路径只留现在这个
            let real = key.split(separator: "|").first.map(String.init) ?? key
            entries = entries.filter { $0.key == key || !$0.key.hasPrefix(real + "|") }
            entries[key] = e
            dirty = true
        }
    }

    func save() {
        guard let path else { return }
        let data: Data? = lock.withLock {
            guard dirty else { return nil }
            dirty = false
            return try? JSONEncoder().encode(entries)
        }
        guard let data else { return }
        try? FileManager.default.createDirectory(atPath: Paths.parent(path), withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
