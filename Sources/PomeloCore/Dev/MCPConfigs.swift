import Foundation

// 各 AI 工具里配置的 MCP 服务器：Claude Code、Claude Desktop、Cursor、VS Code、Windsurf、Gemini CLI、Codex。
// 只读展示；环境变量和请求头的值一律不显示（常常是密钥）。复制到其他工具时先备份目标文件。

public struct MCPClient: Codable, Sendable, Identifiable, Hashable {
    public enum Format: String, Codable, Sendable { case mcpServers, vscodeServers, codexTOML, claudeCode }
    public var id: String
    public var name: String
    public var configFile: String
    public var format: Format
    public var exists: Bool
}

public struct MCPServerEntry: Codable, Sendable, Identifiable, Hashable {
    public var id: String { "\(client)|\(scope)|\(name)" }
    public var name: String
    public var client: String
    /// “用户” 或项目路径
    public var scope: String
    /// stdio / http / sse
    public var transport: String
    public var command: String?
    /// 参数（像密钥的已打码）
    public var args: [String] = []
    public var url: String?
    /// 环境变量名（不含值）
    public var envKeys: [String] = []
    /// 原始配置（JSON），复制到别的工具时用；包含密钥，不要显示出来
    public var rawJSON: String?

    /// 一行摘要：npx -y @scope/server、https://…
    public var summary: String {
        if let url { return url }
        return ([command ?? ""] + args).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

public enum MCPConfigs {
    public static func clients(home: String = Paths.home) -> [MCPClient] {
        let list: [(String, String, String, MCPClient.Format)] = [
            ("claude-code", "Claude Code", ".claude.json", .claudeCode),
            ("claude-desktop", "Claude Desktop", "Library/Application Support/Claude/claude_desktop_config.json", .mcpServers),
            ("cursor", "Cursor", ".cursor/mcp.json", .mcpServers),
            ("vscode", "VS Code", "Library/Application Support/Code/User/mcp.json", .vscodeServers),
            ("windsurf", "Windsurf", ".codeium/windsurf/mcp_config.json", .mcpServers),
            ("gemini", "Gemini CLI", ".gemini/settings.json", .mcpServers),
            ("codex", "Codex", ".codex/config.toml", .codexTOML),
        ]
        return list.map { id, name, rel, format in
            let file = Paths.join(home, rel)
            return MCPClient(id: id, name: name, configFile: file, format: format, exists: Paths.exists(file))
        }
    }

    public static func scan(home: String = Paths.home) -> [MCPServerEntry] {
        var out: [MCPServerEntry] = []
        for c in clients(home: home) where c.exists {
            out += read(c)
        }
        return out
    }

    static func read(_ c: MCPClient) -> [MCPServerEntry] {
        if c.format == .codexTOML {
            guard let text = try? String(contentsOfFile: c.configFile, encoding: .utf8) else { return [] }
            return parseCodexTOML(text, client: c.id)
        }
        guard let data = FileManager.default.contents(atPath: c.configFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return parseJSON(json, client: c)
    }

    static func parseJSON(_ json: [String: Any], client c: MCPClient) -> [MCPServerEntry] {
        var out: [MCPServerEntry] = []
        let key = c.format == .vscodeServers ? "servers" : "mcpServers"
        for (name, value) in (json[key] as? [String: Any]) ?? [:] {
            if let obj = value as? [String: Any] { out.append(entry(name: name, obj: obj, client: c.id, scope: "用户")) }  // l10n:keep 用户级配置的标记，不显示
        }
        // Claude Code：每个项目自己的（local scope）
        if c.format == .claudeCode, let projects = json["projects"] as? [String: Any] {
            for (path, project) in projects {
                for (name, value) in ((project as? [String: Any])?["mcpServers"] as? [String: Any]) ?? [:] {
                    if let obj = value as? [String: Any] { out.append(entry(name: name, obj: obj, client: c.id, scope: path)) }
                }
            }
        }
        return out.sorted { ($0.scope == "用户" ? 0 : 1, $0.name) < ($1.scope == "用户" ? 0 : 1, $1.name) }  // l10n:keep 用户级配置的标记，不显示
    }

    static func entry(name: String, obj: [String: Any], client: String, scope: String) -> MCPServerEntry {
        let url = obj["url"] as? String ?? obj["serverUrl"] as? String ?? obj["httpUrl"] as? String
        let type = (obj["type"] as? String) ?? (url != nil ? "http" : "stdio")
        let raw = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
        return MCPServerEntry(name: name, client: client, scope: scope, transport: type, command: obj["command"] as? String,
                              args: maskArgs((obj["args"] as? [Any])?.map { "\($0)" } ?? []), url: url.map(maskURL),
                              envKeys: ((obj["env"] as? [String: Any]) ?? [:]).keys.sorted(), rawJSON: raw)
    }

    // MARK: 打码

    static let secretFlags = ["--token", "--api-key", "--apikey", "--key", "--secret", "--password", "-k", "--auth", "--access-token"]

    /// 像密钥的参数打码：--token xxx、KEY=xxx、很长的随机串
    static func maskArgs(_ args: [String]) -> [String] {
        var out: [String] = []
        var maskNext = false
        for a in args {
            if maskNext {
                out.append("••••")
                maskNext = false
                continue
            }
            let lower = a.lowercased()
            if secretFlags.contains(lower) {
                out.append(a)
                maskNext = true
            } else if let eq = a.firstIndex(of: "="), ["token", "key", "secret", "password", "auth"].contains(where: { lower[..<eq].contains($0) }) {
                out.append(String(a[...eq]) + "••••")
            } else if looksLikeSecret(a) {
                out.append("••••")
            } else {
                out.append(a)
            }
        }
        return out
    }

    static func looksLikeSecret(_ s: String) -> Bool {
        guard s.count >= 24, !s.contains("/"), !s.contains("."), !s.hasPrefix("-") else { return false }
        let letters = s.filter(\.isLetter).count, digits = s.filter(\.isNumber).count
        return letters > 4 && digits > 3
    }

    /// URL 里的查询参数可能带密钥
    static func maskURL(_ url: String) -> String {
        guard let q = url.firstIndex(of: "?") else { return url }
        return String(url[..<q]) + "?••••"
    }

    // MARK: Codex 的 TOML

    /// 只解析 [mcp_servers.名字] 段里的 command、args、url 和 env 的键
    static func parseCodexTOML(_ text: String, client: String) -> [MCPServerEntry] {
        let segments = TOMLLines.segments(TOMLLines.lines(text))
        var out: [MCPServerEntry] = []
        /// 服务器名 → 在 out 里的位置（env 子表可以写在离主表很远的地方，也可以写在主表前面）
        var index: [String: Int] = [:]
        for seg in segments where !seg.isArray && seg.path.count == 2 && seg.path[0] == "mcp_servers" {
            var e = MCPServerEntry(name: seg.path[1], client: client, scope: "用户", transport: "stdio")  // l10n:keep 用户级配置的标记，不显示
            for entry in seg.entries {
                switch (entry.key[0], entry.key.count) {
                case ("command", 1): e.command = TOMLLines.string(entry.value)
                case ("args", 1): e.args = maskArgs(tomlArray(entry.value))
                case ("url", 1):
                    e.url = maskURL(TOMLLines.string(entry.value))
                    e.transport = "http"
                case ("env", 1): e.envKeys = TOMLLines.inlineTableKeys(entry.value)                   // env = { KEY = "…", … }
                case ("env", _): e.envKeys.append(entry.key.dropFirst().joined(separator: "."))      // env.KEY = "…"
                default: break
                }
            }
            index[e.name] = out.count
            out.append(e)
        }
        // [mcp_servers.名字.env]
        for seg in segments where !seg.isArray && seg.path.count == 3 && seg.path[0] == "mcp_servers" && seg.path[2] == "env" {
            guard let i = index[seg.path[1]] else { continue }
            out[i].envKeys += seg.entries.map { $0.key.joined(separator: ".") }
        }
        return out
    }

    static func unquote(_ s: String) -> String { TOMLLines.string(s) }

    /// TOML 数组里的字符串（数字、布尔值按原文）；嵌套的数组和表跳过
    static func tomlArray(_ value: String) -> [String] {
        let s = Array(value.unicodeScalars)
        var i = 0
        TOMLLines.skipTrivia(s, &i)
        guard i < s.count, s[i] == "[" else { return [] }
        i += 1
        var out: [String] = []
        while i < s.count {
            TOMLLines.skipTrivia(s, &i, commas: true)
            guard i < s.count, s[i] != "]" else { break }
            if s[i] == "\"" || s[i] == "'" {
                out.append(TOMLLines.readString(s, &i))
            } else if s[i] == "[" || s[i] == "{" {
                TOMLLines.skipValue(s, &i)
            } else {
                var token = String.UnicodeScalarView()
                while i < s.count, s[i] != ",", s[i] != "]", s[i] != "#", !TOMLLines.isBlank(s[i]) {
                    token.append(s[i])
                    i += 1
                }
                out.append(String(token))
            }
        }
        return out
    }

    /// TOML 的基本字符串：反斜杠、引号、换行和其他控制字符都要转义（原样写进去的话这一行就不是合法的 TOML 了）
    public static func tomlString(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 || u.value == 0x7F {
                    out += String(format: "\\u%04X", u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }

    /// TOML 的键：只有字母、数字、_、- 时可以直接写，别的（带点、空格、@、/……）要加引号，否则会被当成好几级
    static func tomlKey(_ s: String) -> String {
        let bare = !s.isEmpty && s.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "-"
        }
        return bare ? s : tomlString(s)
    }

    // MARK: 复制到其他工具

    /// 把一个服务器的原始配置转成目标工具的格式
    public static func convert(rawJSON: String, to format: MCPClient.Format) -> [String: Any]? {
        guard let data = rawJSON.data(using: .utf8), var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let url = obj["url"] as? String ?? obj["serverUrl"] as? String ?? obj["httpUrl"] as? String
        switch format {
        case .vscodeServers:
            if url != nil {
                obj["type"] = obj["type"] as? String == "sse" ? "sse" : "http"
                obj["url"] = url
                obj.removeValue(forKey: "serverUrl")
                obj.removeValue(forKey: "httpUrl")
            } else {
                obj["type"] = "stdio"
            }
        case .mcpServers, .claudeCode:
            if url != nil, obj["type"] == nil { obj["type"] = "http" }
            if (obj["type"] as? String) == "stdio" { obj.removeValue(forKey: "type") }
        case .codexTOML:
            break
        }
        return obj
    }

    /// 写进 JSON 格式的配置文件（Claude Desktop、Cursor、VS Code、Windsurf、Gemini），先备份。返回备份路径（原来没有文件时为 nil）
    @discardableResult
    public static func add(name: String, server: [String: Any], to client: MCPClient) throws -> String? {
        precondition(client.format == .mcpServers || client.format == .vscodeServers)
        var root: [String: Any] = [:]
        var backup: String?
        if Paths.exists(client.configFile) {
            // 文件在但读不出来（没有权限、悬空的链接）：停下，绝不当成“还没有配置”再写一份新的盖上去
            guard let data = FileManager.default.contents(atPath: client.configFile) else {
                throw ManagedEnv.Failure.unreadable(client.configFile)
            }
            // 空文件（有的工具会先建一个空的）当成 {}
            if !data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) {
                guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw ManagedEnv.Failure.unreadable(client.configFile)
                }
                root = json
            }
            backup = try ManagedEnv.backup(client.configFile)
        }
        let key = client.format == .vscodeServers ? "servers" : "mcpServers"
        var servers = root[key] as? [String: Any] ?? [:]
        servers[name] = server
        root[key] = servers
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(atPath: Paths.parent(client.configFile), withIntermediateDirectories: true)
        // 配置文件是符号链接时写进它指向的文件（见 ManagedEnv.writeDestination）
        try data.write(to: URL(fileURLWithPath: ManagedEnv.writeDestination(client.configFile)), options: .atomic)
        return backup
    }

    public enum CodexConfigError: Error, LocalizedError {
        /// 这个服务器不是用单独一段 [mcp_servers.名字] 写的（内联表、带点的键……），没法只改它那几行
        case unsupportedLayout(file: String, name: String)

        public var errorDescription: String? {
            switch self {
            case let .unsupportedLayout(file, name):
                return L("\(Paths.display(file)) 里的 \(name) 不是单独一段写的，没法自动修改，请手动编辑")
            }
        }
    }

    /// 写进 Codex 的 config.toml（只支持 stdio），先备份。
    /// 已经有 [mcp_servers.名字] 就在原地改，没有才在末尾加一段——同一张表在 TOML 里不能写两次，
    /// 以前每次都追加，点一次“更新”config.toml 就坏一次
    @discardableResult
    public static func addToCodex(name: String, server: [String: Any], file: String) throws -> String? {
        guard let command = server["command"] as? String else { throw InstallError.notFound(L("命令（Codex 只支持 stdio 服务器）")) }
        let exists = Paths.exists(file)
        // 文件在但读不出来（不是 UTF-8 等）：停下，绝不当成空文件再写回去
        let text = exists ? try ManagedEnv.readText(file) : ""
        let args = (server["args"] as? [Any])?.map { "\($0)" } ?? []
        let env = (server["env"] as? [String: Any])?.mapValues { "\($0)" } ?? [:]
        let updated = try codexTOML(text, setting: name, command: command, args: args, env: env, file: file)
        let backup = exists ? try ManagedEnv.backup(file) : nil
        try FileManager.default.createDirectory(atPath: Paths.parent(file), withIntermediateDirectories: true)
        try ManagedEnv.writeText(updated, to: file)
        return backup
    }

    /// 把一个 stdio 服务器写进 config.toml 的文本。
    /// 已经有 [mcp_servers.名字]：command、args 换成新的；给了 env 就换掉 env（内联写法和 [….env] 子表都算），没给就不动；
    /// 原来的 url 等 HTTP 专用的键拿掉；
    /// 这一段里别的键（startup_timeout_sec、enabled……）和文件里其余内容原样保留。重复的同名段（旧版本追加出来的）一并删掉。
    static func codexTOML(_ text: String, setting name: String, command: String, args: [String],
                          env: [String: String], file: String) throws -> String {
        let lines = TOMLLines.lines(text)
        let segments = TOMLLines.segments(lines)
        let path = ["mcp_servers", name]

        // 这几种写法里服务器不是一张独立的表，再加一段 [mcp_servers.名字] 会和它冲突：不动文件，让用户自己改
        for seg in segments {
            let conflict: Bool
            if seg.isArray {
                conflict = seg.path == path || seg.path == ["mcp_servers"]
            } else if seg.path.isEmpty {
                // mcp_servers = { … } 或 mcp_servers.名字.command = …
                conflict = seg.entries.contains { $0.key[0] == "mcp_servers" && ($0.key.count == 1 || $0.key[1] == name) }
            } else if seg.path == ["mcp_servers"] {
                // [mcp_servers] 下面写 名字 = { … } 或 名字.command = …
                conflict = seg.entries.contains { $0.key[0] == name }
            } else {
                conflict = false
            }
            if conflict { throw CodexConfigError.unsupportedLayout(file: file, name: name) }
        }

        var fresh = ["command = \(tomlString(command))"]
        if !args.isEmpty { fresh.append("args = [\(args.map(tomlString).joined(separator: ", "))]") }
        if !env.isEmpty {
            fresh.append("env = { \(env.keys.sorted().map { "\(tomlKey($0)) = \(tomlString(env[$0] ?? ""))" }.joined(separator: ", ")) }")
        }

        let mains = segments.filter { !$0.isArray && $0.path == path }
        var removed = Set<Int>()
        /// 整段删掉：标题到最后一个键为止（后面的空行、注释多半是给下一段写的，留着），标题前面紧挨着的一个空行也带走
        func removeWhole(_ seg: TOMLLines.Segment) {
            guard let header = seg.header else { return }
            let last = seg.entries.last?.last ?? header
            for n in header...last { removed.insert(n) }
            if header > 0, lines[header - 1].allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\r" }) { removed.insert(header - 1) }
        }
        if !env.isEmpty {
            // 新的 env 写在主表里（内联表），原来的 [mcp_servers.名字.env] 子表要拿掉，否则 env 就定义了两次
            for seg in segments where !seg.isArray && seg.path == path + ["env"] { removeWhole(seg) }
        }
        // 原来是 HTTP 服务器、现在写成 stdio：HTTP 专用的键和子表要拿掉，和 command 并存的话 Codex 会说配置有错
        // 键名对照 Codex 的配置参考（mcp_servers.<id>.*）里只对 HTTP 服务器有意义的那些；bearer_token 是旧版本用过的写法
        let httpOnly: Set<String> = ["url", "bearer_token", "bearer_token_env_var", "http_headers", "env_http_headers",
                                     "http_headers_helper", "auth", "oauth", "oauth_resource", "scopes"]
        for seg in segments where !seg.isArray && seg.path.count == 3 && Array(seg.path.prefix(2)) == path
            && httpOnly.contains(seg.path[2]) { removeWhole(seg) }
        for seg in mains.dropFirst() { removeWhole(seg) }

        guard let main = mains.first, let header = main.header else {
            // 还没有这一段：加在末尾
            var kept = lines.enumerated().filter { !removed.contains($0.offset) }.map(\.element).joined(separator: "\n")
            if !kept.isEmpty && !kept.hasSuffix("\n") { kept += "\n" }
            return kept + "\n[mcp_servers.\(tomlKey(name))]\n" + fresh.joined(separator: "\n") + "\n"
        }
        let replacedKeys = httpOnly.union(env.isEmpty ? ["command", "args"] : ["command", "args", "env"])
        var insertAt = header + 1
        var first = true
        for entry in main.entries where replacedKeys.contains(entry.key[0]) {
            for n in entry.first...entry.last { removed.insert(n) }
            if first {
                insertAt = entry.first   // 新的几行放在原来第一个被换掉的键的位置
                first = false
            }
        }
        var out: [String] = []
        for (n, line) in lines.enumerated() {
            if n == insertAt { out += fresh }
            if !removed.contains(n) { out.append(line) }
        }
        if insertAt >= lines.count { out += fresh }
        return out.joined(separator: "\n")
    }

    /// 加到 Claude Code（用户级）：用它自己的命令行，不直接改 ~/.claude.json
    public static func claudeCodeAddCommand(name: String, server: [String: Any]) -> [String]? {
        guard let data = try? JSONSerialization.data(withJSONObject: server, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return ["claude", "mcp", "add-json", "--scope", "user", name, String(decoding: data, as: UTF8.self)]
    }
}

/// 够用的 TOML 逐行扫描：分清哪些行是段标题（[a.b]）、哪些行是“键 = 值”（值可以跨好几行）。
/// 多行字符串、跨行数组里碰巧以 [ 开头的行不会被当成标题。不解析值的类型——
/// 改 config.toml 时只动自己那几行，其余原样保留，所以只需要知道每个键占了哪几行
enum TOMLLines {
    struct Entry {
        /// 键的各段：a.b."c d" = … → ["a", "b", "c d"]
        var key: [String]
        /// 占了第几行到第几行（值跨行时 last > first）
        var first: Int
        var last: Int
        /// 等号后面的原文（跨行的用 \n 连起来）
        var value: String
    }

    struct Segment {
        /// 段标题所在的行；文件开头没有标题的那一段为 nil
        var header: Int?
        var path: [String]
        /// [[a.b]]
        var isArray: Bool
        var entries: [Entry] = []
    }

    /// 按 \n 切行（行尾的 \r 留在行里，原样写回去）
    static func lines(_ text: String) -> [String] { text.components(separatedBy: "\n") }

    static func segments(_ lines: [String]) -> [Segment] {
        var out = [Segment(header: nil, path: [], isArray: false)]
        var state = State()
        /// 值还没写完的那个键
        var open: Entry?
        for (n, raw) in lines.enumerated() {
            let s = Array(raw.unicodeScalars)
            guard state.isTop else {
                advance(s, from: 0, &state)
                if var e = open {
                    e.last = n
                    e.value += "\n" + raw
                    if state.isTop {
                        out[out.count - 1].entries.append(e)
                        open = nil
                    } else {
                        open = e
                    }
                }
                continue
            }
            var i = 0
            while i < s.count, isBlank(s[i]) { i += 1 }
            if i == s.count || s[i] == "#" { continue }   // 空行、注释
            if s[i] == "[" {
                let isArray = i + 1 < s.count && s[i + 1] == "["
                var j = i + (isArray ? 2 : 1)
                if let path = keyPath(s, &j, terminator: "]") {
                    out.append(Segment(header: n, path: path, isArray: isArray))
                    continue
                }
            } else {
                var j = i
                if let key = keyPath(s, &j, terminator: "=") {
                    let e = Entry(key: key, first: n, last: n, value: String(String.UnicodeScalarView(s[(j + 1)...])))
                    advance(s, from: j + 1, &state)
                    if state.isTop { out[out.count - 1].entries.append(e) } else { open = e }
                    continue
                }
            }
            // 看不懂的一行：照样把括号、引号配平，免得后面的行被误认
            advance(s, from: i, &state)
        }
        if let e = open { out[out.count - 1].entries.append(e) }   // 文件在一个没写完的值中间结束
        return out
    }

    // MARK: 扫描

    /// 一行扫完以后的状态：是不是还在多行字符串里、还有几层没闭合的括号
    struct State {
        var multiline: Unicode.Scalar?
        var depth = 0
        var isTop: Bool { multiline == nil && depth == 0 }
    }

    static func isBlank(_ u: Unicode.Scalar) -> Bool { u == " " || u == "\t" || u == "\r" || u == "\n" }

    static func advance(_ s: [Unicode.Scalar], from start: Int, _ state: inout State) {
        var i = start
        if let q = state.multiline {
            guard skipMultiline(s, &i, quote: q) else { return }
            state.multiline = nil
        }
        while i < s.count {
            let c = s[i]
            if c == "#" { return }
            if c == "\"" || c == "'" {
                if let unfinished = skipString(s, &i) {
                    state.multiline = unfinished
                    return
                }
                continue
            }
            if c == "[" || c == "{" { state.depth += 1 } else if c == "]" || c == "}" { state.depth = max(0, state.depth - 1) }
            i += 1
        }
    }

    /// i 在开头的引号上，跳到字符串结束之后。多行字符串在这段文本里没写完时返回它用的引号，否则返回 nil
    static func skipString(_ s: [Unicode.Scalar], _ i: inout Int) -> Unicode.Scalar? {
        let q = s[i]
        if i + 2 < s.count, s[i + 1] == q, s[i + 2] == q {
            i += 3
            return skipMultiline(s, &i, quote: q) ? nil : q
        }
        i += 1
        while i < s.count {
            if q == "\"" && s[i] == "\\" {
                i += 2
                continue
            }
            if s[i] == q {
                i += 1
                return nil
            }
            i += 1
        }
        i = s.count
        return nil
    }

    /// 在多行字符串里找结尾的三个引号；找到返回 true，i 停在它后面
    static func skipMultiline(_ s: [Unicode.Scalar], _ i: inout Int, quote q: Unicode.Scalar) -> Bool {
        while i < s.count {
            if q == "\"" && s[i] == "\\" {
                i += 2
                continue
            }
            if s[i] == q, i + 2 < s.count, s[i + 1] == q, s[i + 2] == q {
                i += 3
                // 结尾的三个引号后面最多还能紧跟两个引号（算字符串的内容）
                var extra = 0
                while extra < 2, i < s.count, s[i] == q {
                    i += 1
                    extra += 1
                }
                return true
            }
            i += 1
        }
        i = s.count
        return false
    }

    /// 跳过空白（含换行）和注释；commas 为真时逗号也跳过
    static func skipTrivia(_ s: [Unicode.Scalar], _ i: inout Int, commas: Bool = false) {
        while i < s.count {
            if isBlank(s[i]) || (commas && s[i] == ",") {
                i += 1
            } else if s[i] == "#" {
                while i < s.count, s[i] != "\n" { i += 1 }
            } else {
                return
            }
        }
    }

    /// 跳过一个值：停在这一层的逗号或右括号上（或者文本结尾）
    static func skipValue(_ s: [Unicode.Scalar], _ i: inout Int) {
        var depth = 0
        while i < s.count {
            let c = s[i]
            if c == "\"" || c == "'" {
                _ = skipString(s, &i)
                continue
            }
            if c == "#" {
                while i < s.count, s[i] != "\n" { i += 1 }
                continue
            }
            if c == "[" || c == "{" {
                depth += 1
            } else if c == "]" || c == "}" {
                if depth == 0 { return }
                depth -= 1
                if depth == 0 {
                    i += 1
                    return
                }
            } else if c == ",", depth == 0 {
                return
            }
            i += 1
        }
    }

    // MARK: 键和字符串

    /// 能直接写在键里的字符（宽松一点：除了空白和有语法含义的符号都算）
    private static func isBare(_ u: Unicode.Scalar) -> Bool {
        !isBlank(u) && !".=[]{}\"'#,".unicodeScalars.contains(u)
    }

    /// 从 i 开始读一个带点的键（a.b."c d"），直到 terminator；i 停在 terminator 上。写法不对返回 nil
    static func keyPath(_ s: [Unicode.Scalar], _ i: inout Int, terminator: Unicode.Scalar) -> [String]? {
        var path: [String] = []
        while true {
            while i < s.count, isBlank(s[i]) { i += 1 }
            guard i < s.count else { return nil }
            if s[i] == "\"" || s[i] == "'" {
                let start = i
                let part = readString(s, &i)
                // 没写完的字符串、或者三引号，都不是合法的键
                guard i > start + 1, i <= s.count, s[i - 1] == s[start], !(start + 2 < s.count && s[start + 1] == s[start] && s[start + 2] == s[start]) else { return nil }
                path.append(part)
            } else {
                var part = String.UnicodeScalarView()
                while i < s.count, isBare(s[i]) {
                    part.append(s[i])
                    i += 1
                }
                guard !part.isEmpty else { return nil }
                path.append(String(part))
            }
            while i < s.count, isBlank(s[i]) { i += 1 }
            guard i < s.count else { return nil }
            if s[i] == "." {
                i += 1
                continue
            }
            return s[i] == terminator ? path : nil
        }
    }

    /// i 在开头的引号上：读出字符串的内容（基本字符串处理转义，字面量字符串原样），i 停在结尾引号之后
    static func readString(_ s: [Unicode.Scalar], _ i: inout Int) -> String {
        let q = s[i]
        var out = String.UnicodeScalarView()
        if i + 2 < s.count, s[i + 1] == q, s[i + 2] == q {
            // 多行字符串：开头紧跟的换行不算内容
            i += 3
            if i < s.count, s[i] == "\r" { i += 1 }
            if i < s.count, s[i] == "\n" { i += 1 }
            while i < s.count {
                if s[i] == q, i + 2 < s.count, s[i + 1] == q, s[i + 2] == q {
                    i += 3
                    return String(out)
                }
                if q == "\"", s[i] == "\\", i + 1 < s.count {
                    i += 1
                    appendEscape(s, &i, to: &out)
                    continue
                }
                out.append(s[i])
                i += 1
            }
            return String(out)
        }
        i += 1
        while i < s.count {
            if s[i] == q {
                i += 1
                return String(out)
            }
            if q == "\"", s[i] == "\\", i + 1 < s.count {
                i += 1
                appendEscape(s, &i, to: &out)
                continue
            }
            out.append(s[i])
            i += 1
        }
        return String(out)
    }

    /// i 在反斜杠后面的那个字符上；把转义出来的字符加进 out，i 停在转义序列之后
    private static func appendEscape(_ s: [Unicode.Scalar], _ i: inout Int, to out: inout String.UnicodeScalarView) {
        let c = s[i]
        i += 1
        switch c {
        case "b": out.append("\u{08}")
        case "t": out.append("\t")
        case "n": out.append("\n")
        case "f": out.append("\u{0C}")
        case "r": out.append("\r")
        case "e": out.append("\u{1B}")
        case "\"": out.append("\"")
        case "\\": out.append("\\")
        case "u", "U", "x":
            let digits = c == "u" ? 4 : c == "U" ? 8 : 2
            var value: UInt32 = 0
            var n = 0
            while n < digits, i < s.count, let d = hexValue(s[i]) {
                value = value * 16 + d
                i += 1
                n += 1
            }
            if n == digits, let u = Unicode.Scalar(value) { out.append(u) }
        default:
            // 不认识的转义：原样留着
            out.append("\\")
            out.append(c)
        }
    }

    private static func hexValue(_ u: Unicode.Scalar) -> UInt32? {
        switch u {
        case "0"..."9": return u.value - 48
        case "a"..."f": return u.value - 87
        case "A"..."F": return u.value - 55
        default: return nil
        }
    }

    /// 值是字符串时取出内容；不是字符串（数字、布尔值……）就去掉两头的空白和行尾注释，按原文返回
    static func string(_ value: String) -> String {
        let s = Array(value.unicodeScalars)
        var i = 0
        while i < s.count, isBlank(s[i]) { i += 1 }
        guard i < s.count else { return "" }
        if s[i] == "\"" || s[i] == "'" { return readString(s, &i) }
        var token = String.UnicodeScalarView()
        while i < s.count, s[i] != "#", s[i] != "\n" {
            token.append(s[i])
            i += 1
        }
        return String(token).trimmingCharacters(in: .whitespaces)
    }

    /// 内联表 { KEY = "…", "K 2" = "…" } 里的键。只要键：值跳过不看（值里的逗号、等号不会被当成新的键）
    static func inlineTableKeys(_ value: String) -> [String] {
        let s = Array(value.unicodeScalars)
        var i = 0
        skipTrivia(s, &i)
        guard i < s.count, s[i] == "{" else { return [] }
        i += 1
        var keys: [String] = []
        while i < s.count {
            skipTrivia(s, &i, commas: true)
            guard i < s.count, s[i] != "}", let key = keyPath(s, &i, terminator: "=") else { break }
            keys.append(key.joined(separator: "."))
            i += 1
            skipValue(s, &i)
        }
        return keys
    }
}
