import XCTest
@testable import PomeloCore

final class DevProjectsTests: XCTestCase {
    var root: String!

    override func setUpWithError() throws {
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        root = Paths.join(base, "pomelo-repos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: root) }

    func write(_ rel: String, _ text: String) {
        let p = Paths.join(root, rel)
        try? FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
        try? text.write(toFile: p, atomically: true, encoding: .utf8)
    }

    func testFindReposAndReadInfo() {
        write("code/app/.git/HEAD", "ref: refs/heads/main\n")
        write("code/app/.git/config", "[core]\n\tbare = false\n[remote \"upstream\"]\n\turl = https://github.com/up/app.git\n[remote \"origin\"]\n\turl = git@github.com:me/app.git\n")
        write("code/app/package.json", "{}")
        write("code/app/.nvmrc", "20\n")
        write("code/app/sub/.git/HEAD", "ref: refs/heads/x\n")            // 仓库里面的不再找
        write("code/tool/.git/HEAD", "3f2a9c1d0e8b7a6f5e4d3c2b1a0f9e8d7c6b5a4f\n")   // 分离 HEAD
        write("code/tool/Cargo.toml", "")
        write("code/node_modules/dep/.git/HEAD", "ref: refs/heads/main\n")  // 跳过 node_modules
        write("code/wt/.git", "gitdir: ../app/.git/worktrees/wt\n")        // 工作树
        write("code/app/.git/worktrees/wt/HEAD", "ref: refs/heads/feature\n")
        write("code/app/.git/worktrees/wt/commondir", "../..\n")

        let repos = Repos.find(roots: [Paths.join(root, "code")], cancel: CancelToken())
        XCTAssertEqual(Set(repos.map(\.name)), ["app", "tool", "wt"])
        let app = repos.first { $0.name == "app" }!
        XCTAssertEqual(app.branch, "main")
        XCTAssertEqual(app.remote, "git@github.com:me/app.git")
        XCTAssertEqual(app.webURL, "https://github.com/me/app")
        XCTAssertEqual(app.stacks, ["Node"])
        XCTAssertEqual(app.requirements.first?.spec, "20")
        let tool = repos.first { $0.name == "tool" }!
        XCTAssertNil(tool.branch)
        XCTAssertEqual(tool.detachedHead, "3f2a9c1")
        XCTAssertEqual(tool.stacks, ["Rust"])
        let wt = repos.first { $0.name == "wt" }!
        XCTAssertTrue(wt.isWorktree)
        XCTAssertEqual(wt.branch, "feature")
        XCTAssertEqual(wt.remote, "git@github.com:me/app.git")   // 用主仓库的配置
    }

    /// 项目目录本身是仓库（主目录用 git 管理配置文件）时，照样找到里面的项目
    func testRootThatIsARepoStillFindsNestedRepos() {
        write("home/.git/HEAD", "ref: refs/heads/main\n")
        write("home/code/proj/.git/HEAD", "ref: refs/heads/dev\n")
        let repos = Repos.find(roots: [Paths.join(root, "home")], cancel: CancelToken())
        XCTAssertEqual(Set(repos.map(\.name)), ["home", "proj"])
    }

    func testWebURLs() {
        XCTAssertEqual(Repos.webURL("git@github.com:me/repo.git"), "https://github.com/me/repo")
        XCTAssertEqual(Repos.webURL("https://github.com/me/repo.git"), "https://github.com/me/repo")
        XCTAssertEqual(Repos.webURL("https://user:token@gitlab.com/g/r.git"), "https://gitlab.com/g/r")
        XCTAssertEqual(Repos.webURL("ssh://git@git.example.com:2222/team/r.git"), "https://git.example.com/team/r")
        XCTAssertNil(Repos.webURL("/local/path/repo"))
        // 远程地址里的令牌不保存
        XCTAssertEqual(Repos.withoutCredentials("https://x-access-token:ghp_secret@github.com/me/r.git"), "https://github.com/me/r.git")
        XCTAssertEqual(Repos.withoutCredentials("https://github.com/me/r@v2"), "https://github.com/me/r@v2")
        XCTAssertEqual(Repos.withoutCredentials("git@github.com:me/r.git"), "git@github.com:me/r.git")
    }

    func testStatusParsing() {
        let text = """
        # branch.oid 3f2a9c1
        # branch.head main
        # branch.upstream origin/main
        # branch.ab +2 -1
        1 .M N... 100644 100644 100644 a b README.md
        2 R. N... 100644 100644 100644 a b R100 new.txt\told.txt
        u UU N... 100644 100644 100644 100644 a b c conflict.txt
        ? untracked.txt
        ? other.txt
        """
        let s = Repos.parseStatus(text)
        XCTAssertEqual(s.changed, 3)
        XCTAssertEqual(s.untracked, 2)
        XCTAssertEqual(s.ahead, 2)
        XCTAssertEqual(s.behind, 1)
        XCTAssertEqual(s.upstream, "origin/main")
        XCTAssertFalse(s.isClean)
        XCTAssertTrue(Repos.parseStatus("# branch.head main\n").isClean)
    }

    func testDevTools() {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let ts = DevTools.results(for: "1700000000", timeZone: tz)
        XCTAssertEqual(ts.first?.value, "2023-11-15 06:13:20")
        XCTAssertEqual(ts.first?.alternatives.first?.value, "2023-11-14 22:13:20")   // UTC
        XCTAssertEqual(DevTools.results(for: "1700000000123", timeZone: tz).first?.value, "2023-11-15 06:13:20")
        XCTAssertEqual(DevTools.results(for: "2023-11-15 06:13:20", timeZone: tz).first?.value, "1700000000")
        let now = DevTools.results(for: "now", now: Date(timeIntervalSince1970: 1700000000), timeZone: tz)
        XCTAssertEqual(now.first?.value, "1700000000")

        XCTAssertEqual(DevTools.results(for: "b64 你好 Pomelo").first?.value, "5L2g5aW9IFBvbWVsbw==")
        XCTAssertEqual(DevTools.results(for: "b64d 5L2g5aW9IFBvbWVsbw").first?.value, "你好 Pomelo")   // 缺省的 = 也能解
        XCTAssertEqual(DevTools.results(for: "url a b&c=中").first?.value, "a%20b%26c%3D%E4%B8%AD")
        XCTAssertEqual(DevTools.results(for: "a%20b%26c").first?.value, "a b&c")
        XCTAssertEqual(DevTools.results(for: "md5 abc").first?.value, "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(DevTools.results(for: "sha256 abc").first?.value, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(DevTools.results(for: "0xFF").first?.value, "255")
        XCTAssertEqual(DevTools.results(for: "0b1010").first?.value, "10")
        XCTAssertEqual(DevTools.results(for: "hex 255").first?.value, "0xFF")

        let color = DevTools.results(for: "#f80").first!
        XCTAssertEqual(color.value, "#FF8800")
        XCTAssertEqual(color.alternatives.first?.value, "rgb(255, 136, 0)")
        XCTAssertEqual(color.alternatives[1].value, "hsl(32, 100%, 50%)")
        XCTAssertEqual(DevTools.results(for: "rgb(99, 102, 241)").first?.value, "#6366F1")

        let json = DevTools.results(for: #"{"b":1,"a":[1,2]}"#).first!
        XCTAssertEqual(json.alternatives.first?.value, #"{"a":[1,2],"b":1}"#)
        XCTAssertTrue(json.value.contains("\n"))
        XCTAssertEqual(DevTools.results(for: "json", clipboard: #"[1,2]"#).first?.alternatives.first?.value, "[1,2]")
        XCTAssertTrue(DevTools.results(for: "json", clipboard: "not json").isEmpty)

        XCTAssertEqual(DevTools.results(for: "uuid").first?.value.count, 36)
        XCTAssertTrue(DevTools.results(for: "hello world").isEmpty)   // 普通搜索不出结果
    }

    func testScriptMetadata() throws {
        write("scripts/restart-db.sh", """
        #!/bin/zsh
        # @dafeiyu.title 重启数据库
        # @dafeiyu.subtitle docker compose restart postgres
        # @dafeiyu.mode terminal
        # @dafeiyu.argument 服务名
        # @dafeiyu.confirm 确定？
        # @dafeiyu.cwd ~/Desktop/open-lark
        # @dafeiyu.keywords db 数据库
        docker compose restart "$1"
        """)
        write("scripts/plain.py", "print('hi')\n")
        write("scripts/notes.md", "# 说明\n")
        let list = ScriptCommands.load(from: Paths.join(root, "scripts"))
        XCTAssertEqual(list.map(\.title), ["plain", "重启数据库"])
        let db = list.first { $0.title == "重启数据库" }!
        XCTAssertEqual(db.mode, .terminal)
        XCTAssertEqual(db.argument, "服务名")
        XCTAssertEqual(db.confirm, "确定？")
        XCTAssertEqual(db.cwd, Paths.join(Paths.home, "Desktop/open-lark"))
        XCTAssertEqual(db.keywords, ["db", "数据库"])
        XCTAssertEqual(ScriptCommands.argv(db, argument: "postgres"), [db.path, "postgres"])
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: db.path))   // 自动补上可执行权限
        let plain = list.first { $0.title == "plain" }!
        XCTAssertEqual(plain.mode, .output)
        XCTAssertEqual(ScriptCommands.argv(plain, argument: nil), ["/bin/sh", plain.path])

        let example = try ScriptCommands.createExample(in: Paths.join(root, "scripts"))
        XCTAssertEqual(ScriptCommands.load(from: Paths.join(root, "scripts")).first { $0.path == example }?.title, "示例：看看开发环境")
    }
}

extension DevProjectsTests {
    func testScriptMetadataIgnoresMentionsInProse() {
        let text = """
        #!/bin/zsh
        # @dafeiyu.title 真正的标题
        # 说明：可以写 @dafeiyu.title 改标题
        // @dafeiyu.mode silent
        # @dafeiyu.mode terminal
        """
        let cmd = ScriptCommands.parse(text, path: "/tmp/x.sh")
        XCTAssertEqual(cmd.title, "真正的标题")
        XCTAssertEqual(cmd.mode, .silent)   // 第一次出现的为准
    }

    func testScriptMetadataAcceptsLegacyPomeloTags() {
        let cmd = ScriptCommands.parse("#!/bin/sh\n# @pomelo.title 旧脚本\n# @pomelo.mode terminal\n", path: "/tmp/old.sh")
        XCTAssertEqual(cmd.title, "旧脚本")
        XCTAssertEqual(cmd.mode, .terminal)
    }

    func testToolSourceDecodesLegacyName() throws {
        let decoded = try JSONDecoder().decode([ToolSource].self, from: Data(#"["pomelo","dafeiyu","uv","something-new"]"#.utf8))
        XCTAssertEqual(decoded, [.dafeiyu, .dafeiyu, .uv, .other])
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(ToolSource.dafeiyu), as: UTF8.self), #""dafeiyu""#)
    }
}
