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
        var out: [MCPServerEntry] = []
        var current: MCPServerEntry?
        var inEnv = false
        func flush() { if let c = current { out.append(c) } }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                let header = line.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                if header.hasPrefix("mcp_servers.") {
                    let rest = String(header.dropFirst("mcp_servers.".count))
                    if rest.hasSuffix(".env") {
                        inEnv = true
                        continue
                    }
                    flush()
                    current = MCPServerEntry(name: rest.trimmingCharacters(in: CharacterSet(charactersIn: "\"")), client: client, scope: "用户", transport: "stdio")  // l10n:keep 用户级配置的标记，不显示
                    inEnv = false
                } else {
                    flush()
                    current = nil
                    inEnv = false
                }
                continue
            }
            guard current != nil, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if inEnv { current?.envKeys.append(key); continue }
            switch key {
            case "command": current?.command = unquote(value)
            case "args": current?.args = maskArgs(tomlArray(value))
            case "url":
                current?.url = maskURL(unquote(value))
                current?.transport = "http"
            case "env":
                // env = { KEY = "…", … }
                current?.envKeys = value.trimmingCharacters(in: CharacterSet(charactersIn: "{} ")).split(separator: ",")
                    .compactMap { $0.split(separator: "=").first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) } }
            default: break
            }
        }
        flush()
        return out
    }

    static func unquote(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }

    static func tomlArray(_ s: String) -> [String] {
        let inner = s.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        guard !inner.isEmpty else { return [] }
        var out: [String] = []
        var cur = "", quote: Character?
        for ch in inner {
            if let q = quote {
                if ch == q { quote = nil } else { cur.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "," {
                out.append(cur.trimmingCharacters(in: .whitespaces))
                cur = ""
            } else if !ch.isWhitespace {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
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
        if let data = FileManager.default.contents(atPath: client.configFile) {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ManagedEnv.Failure.unreadable(client.configFile)
            }
            root = json
            backup = try ManagedEnv.backup(client.configFile)
        }
        let key = client.format == .vscodeServers ? "servers" : "mcpServers"
        var servers = root[key] as? [String: Any] ?? [:]
        servers[name] = server
        root[key] = servers
        let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(atPath: Paths.parent(client.configFile), withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: client.configFile), options: .atomic)
        return backup
    }

    /// 写进 Codex 的 config.toml（追加一段，只支持 stdio），先备份
    @discardableResult
    public static func addToCodex(name: String, server: [String: Any], file: String) throws -> String? {
        guard let command = server["command"] as? String else { throw InstallError.notFound(L("命令（Codex 只支持 stdio 服务器）")) }
        var text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        let backup = Paths.exists(file) ? try ManagedEnv.backup(file) : nil
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        var section = "\n[mcp_servers.\(name)]\ncommand = \(q(command))\n"
        if let args = server["args"] as? [Any], !args.isEmpty { section += "args = [\(args.map { q("\($0)") }.joined(separator: ", "))]\n" }
        if let env = server["env"] as? [String: Any], !env.isEmpty {
            section += "env = { \(env.keys.sorted().map { "\($0) = \(q("\(env[$0]!)"))" }.joined(separator: ", ")) }\n"
        }
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        try FileManager.default.createDirectory(atPath: Paths.parent(file), withIntermediateDirectories: true)
        try (text + section).write(toFile: file, atomically: true, encoding: .utf8)
        return backup
    }

    /// 加到 Claude Code（用户级）：用它自己的命令行，不直接改 ~/.claude.json
    public static func claudeCodeAddCommand(name: String, server: [String: Any]) -> [String]? {
        guard let data = try? JSONSerialization.data(withJSONObject: server, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return ["claude", "mcp", "add-json", "--scope", "user", name, String(decoding: data, as: UTF8.self)]
    }
}
