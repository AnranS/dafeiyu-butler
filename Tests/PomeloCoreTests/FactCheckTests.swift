import XCTest
@testable import PomeloCore

/// 对照上游的文档 / 源码核对过的两处事实（之前是凭印象写的）：
/// · VS Code 的配置档清单：<userData>/User/profiles/<id>/extensions.json；编辑器自带的配置档在 profiles/builtin/<id>/ 下
///   （vscode 源码 src/vs/platform/userDataProfile/common/userDataProfile.ts 的 profilesHome、SYSTEM_PROFILES_HOME）
/// · Codex 的 mcp_servers.<id>.* 里只对 HTTP 服务器有意义的键（Codex 配置参考）
final class FactCheckTests: XCTestCase {
    var root: String!

    override func setUpWithError() throws {
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        root = Paths.join(base, "dafeiyu-factcheck-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: root) }

    private func path(_ rel: String) -> String { Paths.join(root, rel) }

    private func write(_ rel: String, _ text: String) {
        let p = path(rel)
        try? FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
        try? text.write(toFile: p, atomically: true, encoding: .utf8)
    }

    func testExtensionLeftoversAlsoReadBuiltinProfiles() {
        func ext(_ folder: String, _ publisher: String, _ name: String, _ version: String) {
            write("ext/\(folder)/package.json", "{\"publisher\":\"\(publisher)\",\"name\":\"\(name)\",\"version\":\"\(version)\"}")
        }
        ext("a.one-2.0.0", "a", "one", "2.0.0")     // 默认配置档在用
        ext("a.one-1.0.0", "a", "one", "1.0.0")     // 自带的 Agents 配置档还在用这个旧版本
        ext("a.one-0.5.0", "a", "one", "0.5.0")     // 谁都不用的旧版本 → 残留
        write("ext/extensions.json", #"[{"identifier":{"id":"a.one"},"version":"2.0.0","relativeLocation":"a.one-2.0.0"}]"#)
        let dir = path("ext"), userData = path("Code")

        // 只看 profiles/<id>/ 这一层的话，builtin/agents 那份清单读不到：a.one-1.0.0 会被报成“旧版本残留”
        write("Code/User/profiles/builtin/agents/extensions.json",
              #"[{"identifier":{"id":"a.one"},"version":"1.0.0","relativeLocation":"a.one-1.0.0"}]"#)
        let leftovers = EditorExtensions.read(editor: "vscode", dir: dir, userData: userData).1
        XCTAssertEqual(leftovers.map(\.name), ["a.one-0.5.0"])

        // 这一层的清单读不懂，也一样宁可一个都不报
        write("Code/User/profiles/builtin/broken/extensions.json", "{ not json")
        XCTAssertTrue(EditorExtensions.read(editor: "vscode", dir: dir, userData: userData).1.isEmpty)
    }

    func testCodexSwitchingFromHTTPDropsEveryHTTPOnlyKey() throws {
        let old = """
        [mcp_servers.a]
        url = "https://example.com/mcp"
        bearer_token_env_var = "T"
        http_headers_helper = "print-headers"
        auth = "oauth"
        oauth_resource = "https://example.com"
        scopes = ["read", "write"]
        oauth.callback_port = 4000
        enabled = true
        startup_timeout_sec = 20

        [mcp_servers.a.oauth]
        client_id = "abc"

        [mcp_servers.a.env_http_headers]
        X-Key = "KEY_VAR"

        [mcp_servers.b]
        url = "https://example.org/mcp"
        scopes = ["keep"]

        """
        let text = try MCPConfigs.codexTOML(old, setting: "a", command: "npx", args: ["-y", "srv"], env: [:], file: "config.toml")
        let a = text.components(separatedBy: "[mcp_servers.b]").first ?? ""
        for key in ["url", "bearer_token_env_var", "http_headers_helper", "auth =", "oauth", "scopes", "env_http_headers", "client_id"] {
            XCTAssertFalse(a.contains(key), "\(key) 只对 HTTP 服务器有意义，写成 stdio 以后不该留着")
        }
        XCTAssertTrue(a.contains("enabled = true"))
        XCTAssertTrue(a.contains("startup_timeout_sec = 20"))
        XCTAssertTrue(text.contains("[mcp_servers.b]\nurl = \"https://example.org/mcp\"\nscopes = [\"keep\"]"), "别的服务器原样保留")
        let servers = MCPConfigs.parseCodexTOML(text, client: "codex")
        XCTAssertEqual(servers.map(\.name), ["a", "b"])
        XCTAssertEqual(servers.first?.transport, "stdio")
        XCTAssertEqual(servers.first?.command, "npx")
        XCTAssertEqual(servers.last?.transport, "http")
    }
}
