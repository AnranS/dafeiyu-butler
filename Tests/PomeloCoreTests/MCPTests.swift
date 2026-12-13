import XCTest
@testable import PomeloCore

final class MCPTests: XCTestCase {
    private var root: String!

    override func setUp() {
        super.setUp()
        root = NSTemporaryDirectory() + "pomelo-mcp-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
        super.tearDown()
    }

    private func write(_ rel: String, _ text: String) {
        let path = Paths.join(root, rel)
        try? FileManager.default.createDirectory(atPath: Paths.parent(path), withIntermediateDirectories: true)
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    // MARK: 协议

    private func makeServer() -> MCPServer {
        let echo = MCPTool(name: "echo", title: "Echo", description: "Echo the text back",
                           inputSchema: MCPSchema.object(["text": MCPSchema.string("Text")], required: ["text"])) { args in
            guard let t = args.string("text") else { throw MCPToolError("`text` is required.") }
            struct Out: Encodable { let text: String; let count: Int }
            return try .json(Out(text: t, count: t.count))
        }
        return MCPServer(name: "test", title: "Test", version: "1.0", instructions: "Use echo.", tools: [echo])
    }

    private func send(_ server: MCPServer, _ message: [String: Any]) -> [String: Any]? {
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: message), as: UTF8.self)
        guard let reply = server.handle(line: line) else { return nil }
        return try! JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any]
    }

    private func request(_ id: Any, _ method: String, _ params: [String: Any]? = nil) -> [String: Any] {
        var m: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { m["params"] = params }
        return m
    }

    private let modernMeta: [String: Any] = ["io.modelcontextprotocol/protocolVersion": "2026-07-28",
                                             "io.modelcontextprotocol/clientCapabilities": [String: Any]()]

    func testLegacyHandshakeNegotiatesVersion() {
        let server = makeServer()
        let r = send(server, request(1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](),
                                                       "clientInfo": ["name": "c", "version": "1"]]))!
        let result = r["result"] as! [String: Any]
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        XCTAssertEqual((result["serverInfo"] as? [String: Any])?["name"] as? String, "test")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        XCTAssertEqual(result["instructions"] as? String, "Use echo.")
        XCTAssertEqual(r["id"] as? Int, 1)

        // 不认识的版本：给我们支持的最新旧版
        let r2 = send(makeServer(), request(1, "initialize", ["protocolVersion": "1999-01-01"]))!
        XCTAssertEqual((r2["result"] as? [String: Any])?["protocolVersion"] as? String, MCPServer.legacyVersions[0])
        // 旧版的 ping
        XCTAssertNotNil(send(server, request("p", "ping"))?["result"])
    }

    func testModernRequestsCarryRequiredFields() {
        let server = makeServer()
        let discover = send(server, request("d", "server/discover", ["_meta": modernMeta]))!["result"] as! [String: Any]
        XCTAssertEqual(discover["resultType"] as? String, "complete")
        XCTAssertTrue((discover["supportedVersions"] as? [String])?.contains("2026-07-28") == true)
        XCTAssertNotNil(discover["ttlMs"] as? Int)
        XCTAssertEqual(discover["cacheScope"] as? String, "public")
        XCTAssertEqual(((discover["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] as? [String: Any])?["version"] as? String, "1.0")

        let list = send(server, request(2, "tools/list", ["_meta": modernMeta]))!["result"] as! [String: Any]
        XCTAssertEqual(list["resultType"] as? String, "complete")
        XCTAssertNotNil(list["ttlMs"])
        XCTAssertNotNil(list["cacheScope"])
        let tool = (list["tools"] as! [[String: Any]])[0]
        XCTAssertEqual(tool["name"] as? String, "echo")
        XCTAssertEqual((tool["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, true)

        let call = send(server, request(3, "tools/call", ["name": "echo", "arguments": ["text": "hi"], "_meta": modernMeta]))!["result"] as! [String: Any]
        XCTAssertEqual(call["resultType"] as? String, "complete")
        XCTAssertEqual((call["structuredContent"] as? [String: Any])?["count"] as? Int, 2)
        XCTAssertEqual(((call["content"] as? [[String: Any]])?.first?["text"] as? String), #"{"count":2,"text":"hi"}"#)
        // 新版里没有 ping
        XCTAssertEqual((send(server, request(4, "ping", ["_meta": modernMeta]))!["error"] as? [String: Any])?["code"] as? Int, -32601)
    }

    func testModernUnsupportedVersion() {
        let r = send(makeServer(), request(7, "tools/list", ["_meta": ["io.modelcontextprotocol/protocolVersion": "2099-01-01"]]))!
        let error = r["error"] as! [String: Any]
        XCTAssertEqual(error["code"] as? Int, -32022)
        let data = error["data"] as! [String: Any]
        XCTAssertEqual(data["requested"] as? String, "2099-01-01")
        XCTAssertEqual(data["supported"] as? [String], MCPServer.supportedVersions)
    }

    func testStructuredContentOnlyFrom20250618() {
        let old = makeServer()
        _ = send(old, request(1, "initialize", ["protocolVersion": "2025-03-26"]))
        let r1 = send(old, request(2, "tools/call", ["name": "echo", "arguments": ["text": "a"]]))!["result"] as! [String: Any]
        XCTAssertNil(r1["structuredContent"])
        XCTAssertNil(r1["resultType"])
        XCTAssertNotNil(r1["content"])

        let new = makeServer()
        _ = send(new, request(1, "initialize", ["protocolVersion": "2025-06-18"]))
        let r2 = send(new, request(2, "tools/call", ["name": "echo", "arguments": ["text": "a"]]))!["result"] as! [String: Any]
        XCTAssertNotNil(r2["structuredContent"])
    }

    func testErrorsAndNotifications() {
        let server = makeServer()
        // 通知、客户端发来的回复：不回
        XCTAssertNil(server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertNil(server.handle(line: #"{"jsonrpc":"2.0","id":5,"result":{}}"#))
        XCTAssertNil(server.handle(line: "   "))
        // 解析错误：id 为 null
        let parse = try! JSONSerialization.jsonObject(with: Data(server.handle(line: "{nope")!.utf8)) as! [String: Any]
        XCTAssertEqual((parse["error"] as? [String: Any])?["code"] as? Int, -32700)
        XCTAssertTrue(parse["id"] is NSNull)
        // 不是 JSON-RPC 2.0
        XCTAssertEqual((send(server, ["id": 1, "method": "ping"])!["error"] as? [String: Any])?["code"] as? Int, -32600)
        // 不认识的方法、工具
        XCTAssertEqual((send(server, request(1, "resources/read"))!["error"] as? [String: Any])?["code"] as? Int, -32601)
        XCTAssertEqual((send(server, request(2, "tools/call", ["name": "missing"]))!["error"] as? [String: Any])?["code"] as? Int, -32602)
        // 工具自己的错误：isError，模型能看到原因
        let r = send(server, request(3, "tools/call", ["name": "echo", "arguments": [String: Any]()]))!["result"] as! [String: Any]
        XCTAssertEqual(r["isError"] as? Bool, true)
        XCTAssertEqual((r["content"] as? [[String: Any]])?.first?["text"] as? String, "`text` is required.")
        XCTAssertNil(r["structuredContent"])
        // 字符串 id 原样返回
        XCTAssertEqual(send(server, request("abc", "ping"))?["id"] as? String, "abc")
    }

    func testBatchRequests() {
        let server = makeServer()
        let line = #"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/initialized"},{"jsonrpc":"2.0","id":2,"method":"tools/list"}]"#
        let replies = try! JSONSerialization.jsonObject(with: Data(server.handle(line: line)!.utf8)) as! [[String: Any]]
        XCTAssertEqual(replies.count, 2)
        XCTAssertEqual(replies.compactMap { $0["id"] as? Int }, [1, 2])
        XCTAssertNil(server.handle(line: #"[{"jsonrpc":"2.0","method":"notifications/initialized"}]"#))
    }

    func testArguments() {
        let json = try! JSONSerialization.jsonObject(with: Data(#"{"n":5,"s":"7","b":true,"bs":"yes","z":0,"list":["a","",1],"one":"x","blank":"  "}"#.utf8)) as! [String: Any]
        let a = MCPArguments(json)
        XCTAssertEqual(a.int("n"), 5)
        XCTAssertEqual(a.int("s"), 7)
        XCTAssertNil(a.int("b"))            // true 不当成 1
        XCTAssertEqual(a.bool("b"), true)
        XCTAssertEqual(a.bool("bs"), true)
        XCTAssertEqual(a.bool("z"), false)
        XCTAssertEqual(a.strings("list"), ["a"])
        XCTAssertEqual(a.strings("one"), ["x"])
        XCTAssertNil(a.string("blank"))
        XCTAssertNil(a.string("missing"))
    }

    // MARK: Pomelo 的工具

    private func tools() -> [MCPTool] {
        let r = root!
        return PomeloMCP.tools { PomeloMCPSettings(projectRoots: [r]) }
    }

    private func run(_ name: String, _ args: [String: Any] = [:]) throws -> MCPToolResult {
        try tools().first { $0.name == name }!.run(MCPArguments(args))
    }

    func testToolDefinitionsAreWellFormed() {
        let list = tools()
        XCTAssertEqual(list.count, 10)
        XCTAssertTrue(list.contains { $0.name == "ai_usage" })   // 只检查定义：运行它会读本机真实的会话记录
        XCTAssertEqual(Set(list.map(\.name)).count, list.count)
        for t in list {
            XCTAssertNotNil(t.name.range(of: "^[a-z][a-z_]*$", options: .regularExpression), t.name)
            XCTAssertFalse(t.description.isEmpty)
            XCTAssertEqual(t.inputSchema["type"] as? String, "object")
            let props = t.inputSchema["properties"] as? [String: Any]
            XCTAssertNotNil(props, t.name)
            for req in (t.inputSchema["required"] as? [String]) ?? [] { XCTAssertNotNil(props?[req], "\(t.name).\(req)") }
            XCTAssertTrue(JSONSerialization.isValidJSONObject(t.definition), t.name)
        }
        // 整个 tools/list 能编码，且两次一样（方便客户端缓存）
        let server = PomeloMCP.server(version: "1") { PomeloMCPSettings(projectRoots: []) }
        let a = server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        XCTAssertEqual(a, server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#))
    }

    func testListProjectsToolSearchesGivenRoots() throws {
        write("code/web/.git/HEAD", "ref: refs/heads/main\n")
        write("code/web/package.json", #"{"engines":{"node":">=20"}}"#)
        write("code/api/.git/HEAD", "ref: refs/heads/dev\n")
        write("code/api/go.mod", "module x\n\ngo 1.22\n")
        let all = try run("list_projects", ["roots": [Paths.join(root, "code")]])
        XCTAssertFalse(all.isError)
        let out = all.structured as! [String: Any]
        XCTAssertEqual(out["total"] as? Int, 2)
        let web = (out["projects"] as! [[String: Any]]).first { $0["name"] as? String == "web" }!
        XCTAssertEqual(web["branch"] as? String, "main")
        XCTAssertEqual((web["declaredVersions"] as? [[String: Any]])?.first?["spec"] as? String, ">=20")

        let filtered = try run("list_projects", ["roots": [Paths.join(root, "code")], "query": "GO"]).structured as! [String: Any]
        XCTAssertEqual((filtered["projects"] as! [[String: Any]]).map { $0["name"] as? String }, ["api"])

        XCTAssertThrowsError(try run("list_projects", ["roots": [Paths.join(root, "nope")]]))
    }

    func testProjectDetailsForFolderWithoutGit() throws {
        write("proj/package.json", #"{"engines":{"node":">=18"}}"#)
        write("proj/src/index.js", "")
        let r = try run("project_details", ["path": Paths.join(root, "proj/src")])
        XCTAssertFalse(r.isError, r.text)
        let out = r.structured as! [String: Any]
        // 没有 .git：就用传进来的目录
        XCTAssertEqual(out["isGitRepo"] as? Bool, false)
        XCTAssertEqual(out["path"] as? String, Paths.join(root, "proj/src"))
        XCTAssertThrowsError(try run("project_details", ["path": Paths.join(root, "missing")]))
        XCTAssertThrowsError(try run("project_details", [:]))

        let r2 = try run("project_details", ["path": Paths.join(root, "proj")]).structured as! [String: Any]
        let versions = r2["versions"] as! [[String: Any]]
        XCTAssertEqual(versions.first?["language"] as? String, "node")
        XCTAssertEqual(versions.first?["spec"] as? String, ">=18")
        XCTAssertEqual(r2["stacks"] as? [String], ["Node"])
    }

    func testUnknownArgumentsBecomeToolErrors() {
        XCTAssertThrowsError(try run("dev_environment", ["language": "cobol"]))
        XCTAssertThrowsError(try run("dev_services", ["kind": "printers"]))
        XCTAssertThrowsError(try run("installed_packages", ["category": "fonts"]))
    }

    func testSecretsMaskedInCommandLines() {
        let masked = SecretMask.commandLine("node server.js --token abc123 API_KEY=s3cr3t https://me:pw@example.com/hook?sig=xyz --port 3000")
        XCTAssertFalse(masked.contains("abc123"))
        XCTAssertFalse(masked.contains("s3cr3t"))
        XCTAssertFalse(masked.contains("pw@"))
        XCTAssertFalse(masked.contains("sig=xyz"))
        XCTAssertTrue(masked.contains("--port 3000"))
        XCTAssertTrue(masked.hasPrefix("node server.js --token "))
        XCTAssertEqual(SecretMask.commandLine("/usr/bin/python3 -m http.server 8000"), "/usr/bin/python3 -m http.server 8000")
    }
}
