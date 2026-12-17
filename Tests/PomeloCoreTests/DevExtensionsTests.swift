import XCTest
@testable import PomeloCore

final class DevExtensionsTests: XCTestCase {
    var root: String!

    override func setUpWithError() throws {
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        root = Paths.join(base, "pomelo-ext-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: root) }

    func write(_ rel: String, _ text: String) {
        let p = Paths.join(root, rel)
        try? FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
        try? text.write(toFile: p, atomically: true, encoding: .utf8)
    }

    // MARK: 端口与容器

    func testLsofParsing() {
        let out = "p21618\ncnode\nLtester\nf20\nn127.0.0.1:3333\nf21\nn[::1]:3333\nf22\nn127.0.0.1:8081\np923\ncControlCenter\nLtester\nf11\nn*:7000\nf12\nn*:7000\n"
        let ports = Ports.parse(out)
        XCTAssertEqual(ports.map(\.port), [3333, 7000, 8081])
        let p3333 = ports[0]
        XCTAssertEqual(p3333.pid, 21618)
        XCTAssertEqual(p3333.process, "node")
        XCTAssertEqual(p3333.addresses, ["127.0.0.1", "[::1]"])
        XCTAssertTrue(p3333.isLocalOnly)
        XCTAssertFalse(ports[1].isLocalOnly)
        XCTAssertEqual(ports[1].addresses, ["*"])
    }

    func testDockerPSParsing() {
        let line = #"{"ID":"a929bad5225a99","Image":"postgres:18-alpine","Names":"db","State":"running","Status":"Up 3 days (healthy)","Ports":"127.0.0.1:5432->5432/tcp, 0.0.0.0:8080->80/tcp","Labels":"com.docker.compose.project=open-lark,com.docker.compose.project.working_dir=/Users/x/open-lark"}"#
        let list = Containers.parsePS(line + "\n" + #"{"ID":"b1","Image":"redis","Names":"cache","State":"exited","Status":"Exited (0)","Ports":"","Labels":""}"#)
        XCTAssertEqual(list.count, 2)
        let db = list.first { $0.name == "db" }!
        XCTAssertEqual(db.id, "a929bad5225a")
        XCTAssertEqual(db.project, "open-lark")
        XCTAssertEqual(db.projectDir, "/Users/x/open-lark")
        XCTAssertEqual(db.hostPorts, [5432, 8080])
        XCTAssertTrue(db.isRunning)
        XCTAssertFalse(list.first { $0.name == "cache" }!.isRunning)
    }

    // MARK: 全局包

    func testPackageListParsing() {
        let uv = GlobalPackages.parseUvTools("cmake v3.31.10\n- ccmake\n- cmake\nhuggingface-hub v2.4.0\n- hf\n")
        XCTAssertEqual(uv.map(\.name), ["cmake", "huggingface-hub"])
        XCTAssertEqual(uv[0].version, "3.31.10")
        XCTAssertEqual(uv[0].binaries, ["ccmake", "cmake"])

        let cargo = GlobalPackages.parseCargo("ripgrep v14.1.0:\n    rg\ncargo-edit v0.12.2:\n    cargo-add\n    cargo-rm\n")
        XCTAssertEqual(cargo.map(\.name), ["ripgrep", "cargo-edit"])
        XCTAssertEqual(cargo[1].binaries, ["cargo-add", "cargo-rm"])
        XCTAssertEqual(cargo[0].version, "14.1.0")

        let npm = GlobalPackages.parseNpm(#"{"name":"lib","dependencies":{"npm":{"version":"11.2.0"},"typescript":{"version":"5.9.2"}}}"#, manager: "npm")
        XCTAssertEqual(Set(npm.map(\.name)), ["npm", "typescript"])
        let pnpm = GlobalPackages.parseNpm(#"[{"dependencies":{"vercel":{"version":"40.0.0"}}}]"#, manager: "pnpm")
        XCTAssertEqual(pnpm.first?.name, "vercel")

        XCTAssertEqual(GlobalPackages.uninstallCommand(uv[0]), ["uv", "tool", "uninstall", "cmake"])
        XCTAssertEqual(GlobalPackages.upgradeCommand(npm.first { $0.name == "typescript" }!), ["npm", "install", "-g", "typescript@latest"])
        XCTAssertNil(GlobalPackages.uninstallCommand(GlobalPackage(manager: "go", name: "gopls")))
    }

    // MARK: 编辑器扩展

    func testEditorExtensionsAndLeftovers() {
        write("ext/extensions.json", #"[{"identifier":{"id":"ms-python.python"},"version":"2026.10.0","relativeLocation":"ms-python.python-2026.10.0","metadata":{"installedTimestamp":1790000000000}},{"identifier":{"id":"ms-dotnettools.csdevkit"},"version":"3.40.0","relativeLocation":"ms-dotnettools.csdevkit-3.40.0"}]"#)
        write("ext/ms-python.python-2026.10.0/package.json", #"{"name":"python","displayName":"Python","publisher":"ms-python"}"#)
        write("ext/ms-python.python-2026.8.0/package.json", #"{"name":"python","displayName":"Python","publisher":"ms-python"}"#)   // 旧版本残留
        write("ext/ms-dotnettools.csdevkit-3.40.0/package.json", #"{"name":"csdevkit","displayName":"%displayName%","publisher":"ms-dotnettools"}"#)
        write("ext/ms-dotnettools.csdevkit-3.40.0/package.nls.zh-cn.json", #"{"displayName":"C# 开发工具包"}"#)
        let (exts, leftovers) = EditorExtensions.read(editor: "vscode", dir: Paths.join(root, "ext"))
        XCTAssertEqual(Set(exts.map(\.identifier)), ["ms-python.python", "ms-dotnettools.csdevkit"])
        XCTAssertEqual(exts.first { $0.identifier == "ms-dotnettools.csdevkit" }?.displayName, "C# 开发工具包")
        XCTAssertNotNil(exts.first { $0.identifier == "ms-python.python" }?.installedAt)
        XCTAssertEqual(leftovers.map(\.name), ["ms-python.python-2026.8.0"])

        // 没有 extensions.json：不判断残留
        write("old/some.ext-1.0.0/package.json", "{}")
        XCTAssertTrue(EditorExtensions.read(editor: "x", dir: Paths.join(root, "old")).1.isEmpty)
    }

    // MARK: Homebrew

    func testBrewDependents() throws {
        let json = """
        {"formulae":[
          {"name":"ffmpeg","desc":"Play, record","homepage":"https://ffmpeg.org","outdated":true,"pinned":false,
           "installed":[{"version":"9.0.2_1","installed_on_request":true,"time":1790000000,"runtime_dependencies":[{"full_name":"dav1d"},{"full_name":"homebrew/core/sdl3"}]}]},
          {"name":"dav1d","outdated":false,"installed":[{"version":"1.5.4","installed_on_request":false,"runtime_dependencies":[]}]},
          {"name":"sdl3","installed":[{"version":"3.4.20","installed_on_request":false}]}
        ],"casks":[{"token":"iterm2","name":["iTerm2"],"installed":"3.6.0","outdated":false}]}
        """
        let info = try JSONDecoder().decode(Homebrew.Info.self, from: Data(json.utf8))
        let list = Homebrew.packages(info, latest: ["ffmpeg": "9.1"], prefix: root, sizes: false)
        let ffmpeg = list.first { $0.name == "ffmpeg" }!
        XCTAssertTrue(ffmpeg.outdated)
        XCTAssertEqual(ffmpeg.latest, "9.1")
        XCTAssertTrue(ffmpeg.onRequest)
        XCTAssertEqual(list.first { $0.name == "dav1d" }?.dependents, ["ffmpeg"])
        XCTAssertEqual(list.first { $0.name == "sdl3" }?.dependents, ["ffmpeg"])
        XCTAssertTrue(list.first { $0.name == "iterm2" }!.isCask)
        XCTAssertEqual(Homebrew.uninstall(list.first { $0.name == "iterm2" }!), ["brew", "uninstall", "--cask", "iterm2"])
    }

    // MARK: MCP

    func testMCPParsingMasksSecrets() {
        let client = MCPClient(id: "cursor", name: "Cursor", configFile: "", format: .mcpServers, exists: true)
        let json: [String: Any] = ["mcpServers": [
            "github": ["command": "npx", "args": ["-y", "@modelcontextprotocol/server-github", "--token", "ghp_secret"],
                       "env": ["GITHUB_TOKEN": "ghp_xxx"]],
            "remote": ["url": "https://mcp.example.com/sse?key=abc", "headers": ["Authorization": "Bearer x"]],
            "weird": ["command": "tool", "args": ["API_KEY=sk-123", "aB3dE5fG7hJ9kL1mN3pQ5rS7tU9"]],
        ]]
        let list = MCPConfigs.parseJSON(json, client: client)
        let gh = list.first { $0.name == "github" }!
        XCTAssertEqual(gh.args, ["-y", "@modelcontextprotocol/server-github", "--token", "••••"])
        XCTAssertEqual(gh.envKeys, ["GITHUB_TOKEN"])
        XCTAssertFalse(gh.summary.contains("ghp_"))
        let remote = list.first { $0.name == "remote" }!
        XCTAssertEqual(remote.transport, "http")
        XCTAssertEqual(remote.url, "https://mcp.example.com/sse?••••")
        XCTAssertEqual(list.first { $0.name == "weird" }!.args, ["API_KEY=••••", "••••"])
    }

    func testClaudeCodeProjectScopes() {
        let client = MCPClient(id: "claude-code", name: "Claude Code", configFile: "", format: .claudeCode, exists: true)
        let json: [String: Any] = [
            "mcpServers": ["botmux": ["command": "/x/botmux", "args": ["mcp", "serve"]]],
            "projects": ["/Users/x/game": ["mcpServers": ["tripo": ["type": "http", "url": "https://api.tripo/mcp"]]], "/Users/x/empty": [:]],
        ]
        let list = MCPConfigs.parseJSON(json, client: client)
        XCTAssertEqual(list.map(\.name), ["botmux", "tripo"])
        XCTAssertEqual(list[0].scope, "用户")
        XCTAssertEqual(list[1].scope, "/Users/x/game")
    }

    func testCodexTOML() {
        let toml = """
        model = "gpt-5"

        [mcp_servers.botmux]
        command = "/Users/x/.botmux/bin/botmux"
        args = ["mcp", "serve"]

        [mcp_servers.node_repl]
        command = "/Applications/ChatGPT.app/node_repl"

        [mcp_servers.node_repl.env]
        CODEX_HOME = "/Users/x/.codex"
        SECRET = "x"

        [profiles.fast]
        model = "x"
        """
        let list = MCPConfigs.parseCodexTOML(toml, client: "codex")
        XCTAssertEqual(list.map(\.name), ["botmux", "node_repl"])
        XCTAssertEqual(list[0].args, ["mcp", "serve"])
        XCTAssertEqual(list[1].envKeys, ["CODEX_HOME", "SECRET"])
        XCTAssertEqual(MCPConfigs.tomlArray(#"["a", 'b c', "d,e"]"#), ["a", "b c", "d,e"])
    }

    func testMCPCopyToOtherClients() throws {
        let raw = #"{"command":"npx","args":["-y","server"],"env":{"K":"v"}}"#
        let vscode = MCPConfigs.convert(rawJSON: raw, to: .vscodeServers)!
        XCTAssertEqual(vscode["type"] as? String, "stdio")
        let http = MCPConfigs.convert(rawJSON: #"{"serverUrl":"https://x/mcp"}"#, to: .vscodeServers)!
        XCTAssertEqual(http["type"] as? String, "http")
        XCTAssertEqual(http["url"] as? String, "https://x/mcp")
        XCTAssertNil(http["serverUrl"])

        // 写进已有的 Cursor 配置：保留原来的内容，先备份
        let file = Paths.join(root, "mcp.json")
        try #"{"mcpServers":{"old":{"command":"a"}},"other":1}"#.write(toFile: file, atomically: true, encoding: .utf8)
        let client = MCPClient(id: "cursor", name: "Cursor", configFile: file, format: .mcpServers, exists: true)
        let backup = try MCPConfigs.add(name: "pomelo", server: MCPConfigs.convert(rawJSON: raw, to: .mcpServers)!, to: client)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: file))) as! [String: Any]
        let servers = json["mcpServers"] as! [String: Any]
        XCTAssertEqual(Set(servers.keys), ["old", "pomelo"])
        XCTAssertEqual(json["other"] as? Int, 1)
        XCTAssertNotNil(backup)
        if let backup { try? FileManager.default.removeItem(atPath: backup) }

        // Codex：追加 TOML 段，再读出来一致
        let toml = Paths.join(root, "config.toml")
        try "model = \"x\"\n".write(toFile: toml, atomically: true, encoding: .utf8)
        let b2 = try MCPConfigs.addToCodex(name: "pomelo", server: ["command": "/x/pomelo-cli", "args": ["mcp"]], file: toml)
        let parsed = MCPConfigs.parseCodexTOML(try String(contentsOfFile: toml, encoding: .utf8), client: "codex")
        XCTAssertEqual(parsed.first?.name, "pomelo")
        XCTAssertEqual(parsed.first?.command, "/x/pomelo-cli")
        XCTAssertEqual(parsed.first?.args, ["mcp"])
        if let b2 { try? FileManager.default.removeItem(atPath: b2) }

        XCTAssertEqual(MCPConfigs.claudeCodeAddCommand(name: "pomelo", server: ["command": "/x", "args": ["mcp"]]),
                       ["claude", "mcp", "add-json", "--scope", "user", "pomelo", #"{"args":["mcp"],"command":"/x"}"#])
    }
}
