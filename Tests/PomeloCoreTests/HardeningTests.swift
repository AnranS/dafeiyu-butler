import Darwin
import XCTest
@testable import PomeloCore

/// 核心库的加固：每个测试对着一个“修之前会出事”的输入。
/// 全部在临时目录里做；要跑进程的只跑自己启动的、收尾时只结束自己启动的。
final class HardeningTests: XCTestCase {
    var root: String!

    override func setUpWithError() throws {
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        root = Paths.join(base, "dafeiyu-hardening-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: root) }

    private func path(_ rel: String) -> String { Paths.join(root, rel) }

    private func write(_ rel: String, _ text: String) {
        let p = path(rel)
        try? FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
        try? text.write(toFile: p, atomically: true, encoding: .utf8)
    }

    private func mkdir(_ rel: String) {
        try? FileManager.default.createDirectory(atPath: path(rel), withIntermediateDirectories: true)
    }

    private func read(_ rel: String) -> String { (try? String(contentsOfFile: path(rel), encoding: .utf8)) ?? "" }

    private func count(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }

    /// 结束测试自己启动的那个 sleep：进程号是它启动时自己写进文件的，动手前再确认那个进程号上跑的确实是 /bin/sleep
    private func killSleep(_ pidFile: String) {
        guard let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0, String(cString: buffer) == "/bin/sleep" else { return }
        kill(pid, SIGKILL)
    }

    // MARK: - Codex 的 config.toml

    func testCodexUpdateReplacesTheTableInPlace() throws {
        write("codex/config.toml", """
        model = "gpt-5"

        # 我的服务器
        [mcp_servers.fetch]
        command = "npx"   # 老写法
        args = [
          "-y",
          "old-fetch",
        ]
        startup_timeout_sec = 20

        [mcp_servers.other]
        command = "other"

        [profiles.work]
        model = "o3"

        """)
        let file = path("codex/config.toml")
        try MCPConfigs.addToCodex(name: "fetch", server: ["command": "uvx", "args": ["mcp-server-fetch", "--verbose"]], file: file)
        let once = read("codex/config.toml")
        try MCPConfigs.addToCodex(name: "fetch", server: ["command": "uvx", "args": ["mcp-server-fetch", "--verbose"]], file: file)
        let text = read("codex/config.toml")
        XCTAssertEqual(text, once, "同样的内容再写一次，文件不该变")
        XCTAssertEqual(count("[mcp_servers.fetch]", in: text), 1, "同一张表在 TOML 里只能写一次")
        XCTAssertTrue(text.contains("startup_timeout_sec = 20"), "这一段里别的键要留着")
        XCTAssertTrue(text.contains("# 我的服务器"))
        XCTAssertTrue(text.contains("[profiles.work]\nmodel = \"o3\""), "文件里其余内容原样保留")
        XCTAssertFalse(text.contains("old-fetch"))
        let servers = MCPConfigs.parseCodexTOML(text, client: "codex")
        XCTAssertEqual(servers.map(\.name), ["fetch", "other"])
        XCTAssertEqual(servers.first?.command, "uvx")
        XCTAssertEqual(servers.first?.args, ["mcp-server-fetch", "--verbose"])
        XCTAssertEqual(servers.last?.command, "other")
    }

    func testCodexHealsDuplicateTablesLeftByOlderVersions() throws {
        let old = """
        [mcp_servers.a]
        command = "one"

        [mcp_servers.b]
        command = "b"

        [mcp_servers.a]
        command = "two"
        args = ["x"]

        """
        let text = try MCPConfigs.codexTOML(old, setting: "a", command: "three", args: [], env: [:], file: "config.toml")
        XCTAssertEqual(count("[mcp_servers.a]", in: text), 1)
        let servers = MCPConfigs.parseCodexTOML(text, client: "codex")
        XCTAssertEqual(servers.map(\.name), ["a", "b"])
        XCTAssertEqual(servers.first?.command, "three")
        XCTAssertEqual(servers.first?.args, [])
        XCTAssertEqual(servers.last?.command, "b")
    }

    func testCodexQuotesNamesKeysAndControlCharacters() throws {
        let name = "my.server v2"
        let command = "C:\\tools\\run \"quoted\""
        let args = ["line1\nline2", "tab\there", "bell\u{07}", "引号\"和\\反斜杠"]
        let env = ["API-KEY": "v", "weird key": "a\nb", "PLAIN_1": "x"]
        let text = try MCPConfigs.codexTOML("", setting: name, command: command, args: args, env: env, file: "config.toml")
        XCTAssertTrue(text.contains("[mcp_servers.\"my.server v2\"]"), "名字里有点和空格：不加引号会被当成好几级")
        XCTAssertFalse(text.contains("line1\nline2"), "换行要转义，原样写进去这一行就不是合法的 TOML 了")
        XCTAssertFalse(text.contains("\u{07}"))
        XCTAssertTrue(text.contains("\"weird key\" = "))
        let servers = MCPConfigs.parseCodexTOML(text, client: "codex")
        XCTAssertEqual(servers.map(\.name), [name])
        XCTAssertEqual(servers.first?.command, command)
        XCTAssertEqual(servers.first?.args, args)
        XCTAssertEqual(servers.first?.envKeys.sorted(), ["API-KEY", "PLAIN_1", "weird key"])
        // 再写一次：认得出自己写的那张带引号的表，不会追加第二张
        let again = try MCPConfigs.codexTOML(text, setting: name, command: "next", args: [], env: [:], file: "config.toml")
        let after = MCPConfigs.parseCodexTOML(again, client: "codex")
        XCTAssertEqual(after.map(\.name), [name])
        XCTAssertEqual(after.first?.command, "next")
        XCTAssertEqual(after.first?.envKeys.sorted(), ["API-KEY", "PLAIN_1", "weird key"], "没给新的环境变量就不动原来的")
    }

    func testCodexRefusesAFileItCannotDecode() throws {
        mkdir("codex")
        let file = path("codex/config.toml")
        let bytes = Data([0x6D, 0x6F, 0x64, 0x65, 0x6C, 0x20, 0x3D, 0x20, 0x22, 0xFF, 0xFE, 0x22, 0x0A])   // model = "<不是 UTF-8>"
        try bytes.write(to: URL(fileURLWithPath: file))
        XCTAssertThrowsError(try MCPConfigs.addToCodex(name: "a", server: ["command": "x"], file: file)) { error in
            guard case ManagedEnv.Failure.notUTF8 = error else { return XCTFail("应该报“不是 UTF-8”：\(error)") }
        }
        XCTAssertEqual(FileManager.default.contents(atPath: file), bytes, "读不懂的文件一个字节都不能动（以前会被当成空文件覆盖掉）")
    }

    func testCodexLeavesLayoutsItCannotEditAlone() {
        let layouts = [
            "mcp_servers = { a = { command = \"x\" } }\n",
            "mcp_servers.a.command = \"x\"\n",
            "[mcp_servers]\na = { command = \"x\" }\n",
            "[mcp_servers]\na.command = \"x\"\n",
            "[[mcp_servers.a]]\ncommand = \"x\"\n",
        ]
        for text in layouts {
            XCTAssertThrowsError(try MCPConfigs.codexTOML(text, setting: "a", command: "y", args: [], env: [:], file: "config.toml"), text) { error in
                guard case MCPConfigs.CodexConfigError.unsupportedLayout = error else { return XCTFail("\(error)") }
            }
        }
        // 别的服务器写成内联的不碍事
        XCTAssertNoThrow(try MCPConfigs.codexTOML("[mcp_servers]\nb = { command = \"x\" }\n", setting: "a", command: "y",
                                                  args: [], env: [:], file: "config.toml"))
    }

    func testCodexEnvIsReplacedOnlyWhenANewOneIsGiven() throws {
        let old = """
        [mcp_servers.a]
        command = "one"

        [mcp_servers.a.env]
        TOKEN = "old"

        [mcp_servers.b]
        command = "b"

        """
        let kept = try MCPConfigs.codexTOML(old, setting: "a", command: "two", args: [], env: [:], file: "config.toml")
        XCTAssertTrue(kept.contains("[mcp_servers.a.env]\nTOKEN = \"old\""))
        XCTAssertEqual(MCPConfigs.parseCodexTOML(kept, client: "codex").first?.envKeys, ["TOKEN"])
        let replaced = try MCPConfigs.codexTOML(old, setting: "a", command: "two", args: [], env: ["NEW": "1"], file: "config.toml")
        XCTAssertFalse(replaced.contains("[mcp_servers.a.env]"), "新的 env 写在主表里，旧的子表要拿掉，不然 env 就定义了两次")
        XCTAssertFalse(replaced.contains("TOKEN"))
        let servers = MCPConfigs.parseCodexTOML(replaced, client: "codex")
        XCTAssertEqual(servers.map(\.name), ["a", "b"])
        XCTAssertEqual(servers.first?.envKeys, ["NEW"])
        XCTAssertEqual(servers.last?.command, "b")
    }

    func testCodexSwitchingFromHTTPDropsHTTPOnlyKeys() throws {
        let old = """
        [mcp_servers.a]
        url = "https://example.com/mcp"
        bearer_token_env_var = "T"
        enabled = true

        [mcp_servers.a.http_headers]
        X-Key = "v"

        """
        let text = try MCPConfigs.codexTOML(old, setting: "a", command: "npx", args: ["-y", "srv"], env: [:], file: "config.toml")
        XCTAssertFalse(text.contains("url ="))
        XCTAssertFalse(text.contains("bearer_token_env_var"))
        XCTAssertFalse(text.contains("http_headers"))
        XCTAssertTrue(text.contains("enabled = true"))
        let server = MCPConfigs.parseCodexTOML(text, client: "codex").first
        XCTAssertEqual(server?.transport, "stdio")
        XCTAssertEqual(server?.command, "npx")
        XCTAssertEqual(server?.args, ["-y", "srv"])
    }

    func testCodexParserIsNotFooledByMultilineValuesOrCRLF() {
        let lines = [
            "[mcp_servers.a]", "command = \"x\"", "args = [", "  \"[mcp_servers.fake]\",", "  'lit', # 注释", "]",
            "notes = \"\"\"", "[mcp_servers.alsofake]", "command = \"no\"", "\"\"\"", "",
            "[mcp_servers.a.other]", "k = 1", "",
            "[mcp_servers.b.env]", "LATER = \"1\"", "",
            "[mcp_servers.b]", "command = \"b\"", "env.INLINE = \"2\"", "",
        ]
        let servers = MCPConfigs.parseCodexTOML(lines.joined(separator: "\r\n"), client: "codex")
        XCTAssertEqual(servers.map(\.name), ["a", "b"], "跨行的值里碰巧像段标题的行不算；[….other] 也不是一个叫 a.other 的服务器")
        XCTAssertEqual(servers.first?.command, "x")
        XCTAssertEqual(servers.first?.args, ["[mcp_servers.fake]", "lit"])
        XCTAssertEqual(servers.last?.envKeys.sorted(), ["INLINE", "LATER"], "env 子表写在主表前面也要归到对的服务器上")
    }

    // MARK: - shell 配置文件

    func testInitializeStopsOnAnRCFileItCannotDecode() throws {
        mkdir("home")
        let rc = path("home/.zshrc")
        let bytes = Data([0x65, 0x78, 0x70, 0x6F, 0x72, 0x74, 0x20, 0x58, 0x3D, 0xC4, 0xE3, 0x0A])   // export X=<GBK 编码的汉字>
        try bytes.write(to: URL(fileURLWithPath: rc))
        XCTAssertThrowsError(try ManagedEnv.initialize(root: path("dev"), shell: "/bin/zsh", home: path("home"))) { error in
            guard case ManagedEnv.Failure.notUTF8 = error else { return XCTFail("应该报“不是 UTF-8”：\(error)") }
        }
        XCTAssertEqual(FileManager.default.contents(atPath: rc), bytes, "以前会把读不出来的文件当成空的，写回去只剩一行 source")
        XCTAssertFalse(Paths.exists(path("home/.zprofile")), "有一个读不了就整个停下，别的文件也不动")
        XCTAssertFalse(Paths.exists(path("dev/env.sh")))
    }

    func testBashUsesTheProfileThatAlreadyExists() throws {
        mkdir("home")
        let home = path("home")
        XCTAssertEqual(ManagedEnv.shellRCFiles(shell: "/bin/bash", home: home).map(Paths.name), [".bash_profile", ".bashrc"])
        write("home/.profile", "export A=1\n")
        XCTAssertEqual(ManagedEnv.shellRCFiles(shell: "/bin/bash", home: home).map(Paths.name), [".profile", ".bashrc"])
        let changed = try ManagedEnv.initialize(root: path("dev"), shell: "/bin/bash", home: home)
        XCTAssertFalse(Paths.exists(path("home/.bash_profile")), "新建 .bash_profile 的话，bash 就再也不读 .profile 了")
        XCTAssertTrue(changed.contains(path("home/.profile")))
        XCTAssertTrue(read("home/.profile").hasPrefix("export A=1\n"))
        XCTAssertTrue(read("home/.profile").contains(path("dev/env.sh")))
        write("home/.bash_login", "")
        XCTAssertEqual(ManagedEnv.shellRCFiles(shell: "/bin/bash", home: home).map(Paths.name), [".bash_login", ".bashrc"])
        XCTAssertEqual(ManagedEnv.shellRCFiles(shell: "/bin/zsh", home: home).map(Paths.name), [".zprofile", ".zshrc"])
    }

    func testApplyRefusesUnpairedMarkers() throws {
        let orphan = "export A=1\n\(ManagedEnv.begin)\nexport OLD=1\n# 下面是用户后来自己写的\nexport MINE=1\n"
        write("zshrc", orphan)
        var config = ManagedEnvConfig()
        config.dedupePath = true
        XCTAssertThrowsError(try ManagedEnv.apply(config, file: path("zshrc"), root: path("dev"))) { error in
            guard case ManagedEnv.Failure.brokenBlock = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(read("zshrc"), orphan, "只有开头标记时不能动：再追加一段的话，下次会把两段之间的内容一起换掉")
        XCTAssertFalse(ManagedEnv.markersAreSound("\(ManagedEnv.begin)\nA\n\(ManagedEnv.begin)\nB\n\(ManagedEnv.end)\n"))
        XCTAssertTrue(ManagedEnv.markersAreSound("x\n\(ManagedEnv.begin)\nA\n\(ManagedEnv.end)\ny\n"))
        XCTAssertTrue(ManagedEnv.markersAreSound("没有托管段\n"))
        // 成对的照常能改，改两次也只有一段
        write("zshrc", "export A=1\n")
        try ManagedEnv.apply(config, file: path("zshrc"), root: path("dev"))
        try ManagedEnv.apply(config, file: path("zshrc"), root: path("dev"))
        XCTAssertEqual(count(ManagedEnv.begin, in: read("zshrc")), 1)
        XCTAssertEqual(count(ManagedEnv.end, in: read("zshrc")), 1)
        XCTAssertTrue(read("zshrc").hasPrefix("export A=1\n"))
    }

    func testBackupsOfSameNamedFilesStayApart() throws {
        write("cursor/mcp.json", "{\"a\":1}")
        write("vscode/mcp.json", "{\"b\":2}")
        let a = path("cursor/mcp.json"), b = path("vscode/mcp.json")
        XCTAssertNotEqual(ManagedEnv.backupPrefix(for: a), ManagedEnv.backupPrefix(for: b))
        XCTAssertEqual(ManagedEnv.backupPrefix(for: a), ManagedEnv.backupPrefix(for: a))
        XCTAssertTrue(ManagedEnv.backupPrefix(for: a).hasPrefix("mcp.json."))
        let backupA = try ManagedEnv.backup(a), backupB = try ManagedEnv.backup(b)
        defer {
            try? FileManager.default.removeItem(atPath: backupA)
            try? FileManager.default.removeItem(atPath: backupB)
        }
        XCTAssertNotEqual(backupA, backupB, "同一秒里备份两个同名文件，以前后一个会盖掉前一个")
        XCTAssertEqual(try String(contentsOfFile: backupA, encoding: .utf8), "{\"a\":1}")
        XCTAssertEqual(try String(contentsOfFile: backupB, encoding: .utf8), "{\"b\":2}")
    }

    func testSymlinkedConfigStaysASymlink() throws {
        mkdir("home")
        write("dotfiles/zshrc", "export A=1\n")
        try FileManager.default.createSymbolicLink(atPath: path("home/.zshrc"), withDestinationPath: path("dotfiles/zshrc"))
        var config = ManagedEnvConfig()
        config.dedupePath = true
        let backup = try ManagedEnv.apply(config, file: path("home/.zshrc"), root: path("dev"))
        defer { try? FileManager.default.removeItem(atPath: backup) }
        XCTAssertTrue(Paths.isSymlink(path("home/.zshrc")), "原子写入是“写临时文件再改名”，直接对着链接写会把链接换成普通文件")
        XCTAssertTrue(read("dotfiles/zshrc").contains(ManagedEnv.begin), "要写进链接指向的那个文件")
        XCTAssertFalse(Paths.isSymlink(backup), "备份要是内容本身：复制链接得到的还是链接，真文件一改它也跟着变")
        XCTAssertEqual(try String(contentsOfFile: backup, encoding: .utf8), "export A=1\n")
        // JSON 配置、Codex 的 TOML 同理
        write("dotfiles/mcp.json", "{}")
        try FileManager.default.createSymbolicLink(atPath: path("home/mcp.json"), withDestinationPath: path("dotfiles/mcp.json"))
        let client = MCPClient(id: "x", name: "X", configFile: path("home/mcp.json"), format: .mcpServers, exists: true)
        try MCPConfigs.add(name: "srv", server: ["command": "x"], to: client)
        XCTAssertTrue(Paths.isSymlink(path("home/mcp.json")))
        XCTAssertTrue(read("dotfiles/mcp.json").contains("\"srv\""))
        // 悬空的链接（指向的文件不见了）：读不出来就停下，不能当成“还没有配置”把链接换成一份新文件
        try FileManager.default.createSymbolicLink(atPath: path("home/dangling.json"), withDestinationPath: path("dotfiles/gone.json"))
        let dangling = MCPClient(id: "y", name: "Y", configFile: path("home/dangling.json"), format: .mcpServers, exists: true)
        XCTAssertThrowsError(try MCPConfigs.add(name: "srv", server: ["command": "x"], to: dangling))
        XCTAssertTrue(Paths.isSymlink(path("home/dangling.json")))
        // 空文件当成 {}
        write("home/empty.json", "\n")
        let empty = MCPClient(id: "z", name: "Z", configFile: path("home/empty.json"), format: .vscodeServers, exists: true)
        try MCPConfigs.add(name: "srv", server: ["command": "x"], to: empty)
        XCTAssertTrue(read("home/empty.json").contains("\"servers\""))
        write("dotfiles/config.toml", "model = \"x\"\n")
        try FileManager.default.createSymbolicLink(atPath: path("home/config.toml"), withDestinationPath: path("dotfiles/config.toml"))
        try MCPConfigs.addToCodex(name: "srv", server: ["command": "x"], file: path("home/config.toml"))
        XCTAssertTrue(Paths.isSymlink(path("home/config.toml")))
        XCTAssertTrue(read("dotfiles/config.toml").contains("[mcp_servers.srv]"))
    }

    // MARK: - 跑进程

    func testShellKeepsOutputWhenABackgroundChildHoldsThePipe() {
        let pidFile = path("sleep.pid")
        let started = Date()
        let r = Shell.run("/bin/sh", ["-c", "echo hello; echo oops >&2; /bin/sleep 30 & echo $! > \"$1\"", "sh", pidFile], timeout: 20)
        defer { killSleep(pidFile) }
        XCTAssertEqual(r.status, 0)
        XCTAssertFalse(r.timedOut)
        XCTAssertEqual(r.stdout, "hello\n", "后台进程攥着管道不放时，已经输出的内容也要拿到（以前是空的）")
        XCTAssertEqual(r.stderr, "oops\n")
        XCTAssertLessThan(Date().timeIntervalSince(started), 10, "不能一直等到后台进程结束")
    }

    func testShellKillsAProcessThatIgnoresSIGTERM() {
        let started = Date()
        let r = Shell.run("/bin/sh", ["-c", "trap '' TERM; echo $$; while :; do /bin/sleep 1; done"], timeout: 1)
        XCTAssertTrue(r.timedOut)
        let pid = Int32(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        XCTAssertGreaterThan(pid, 1, "超时之前输出的内容要留着")
        XCTAssertLessThan(Date().timeIntervalSince(started), 12)
        XCTAssertTrue(kill(pid, 0) == -1 && errno == ESRCH, "不理 SIGTERM 的进程要用 SIGKILL 收掉，不能“超时”了还留在后台")
    }

    func testStreamFinishesWhenADescendantHoldsThePipe() async {
        let pidFile = path("sleep.pid")
        let lines = Locked([String]())
        let started = Date()
        let status = await DevRunner.stream(["/bin/sh", "-c", "echo building; /bin/sleep 30 & echo $! > \"$1\"", "sh", pidFile],
                                            environment: ["PATH": "/usr/bin:/bin"], cancel: CancelToken()) { line in
            lines.withLock { $0.append(line) }
        }
        killSleep(pidFile)
        XCTAssertEqual(status, 0)
        XCTAssertEqual(lines.withLock { $0 }, ["building"])
        XCTAssertLessThan(Date().timeIntervalSince(started), 8, "进程退出后最多再等一两秒，不能一直显示“运行中”")
    }

    func testStreamCancelStillStopsTheProcess() async {
        let cancel = CancelToken()
        let started = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { cancel.cancel() }
        let status = await DevRunner.stream(["/bin/sleep", "30"], environment: ["PATH": "/usr/bin:/bin"], cancel: cancel) { _ in }
        XCTAssertNotEqual(status, 0, "被取消的命令不算成功")
        XCTAssertLessThan(Date().timeIntervalSince(started), 6)
    }

    // MARK: - 在别人的仓库里跑 git

    private func isolatedGitEnvironment() -> LoginEnvironment {
        mkdir("git-home")
        // 不读这台机器上的全局 / 系统 git 配置：测试结果不取决于用户自己配了什么
        return LoginEnvironment(variables: ["PATH": "/usr/bin:/bin", "HOME": path("git-home"), "GIT_CONFIG_GLOBAL": "/dev/null",
                                            "GIT_CONFIG_NOSYSTEM": "1"], shell: "/bin/zsh", startupTime: 0)
    }

    /// 一个配置里塞了命令的仓库：core.fsmonitor、filter、gpg.program 各自会在被执行时往 marks 目录里放一个空文件
    private func makeHostileRepo(_ env: LoginEnvironment) throws -> (repo: String, marks: String) {
        // 没装命令行开发者工具的机器上 /usr/bin/git 只是个占位，一运行就弹“安装”的框：先看有没有，再去跑
        guard ToolchainScanner.developerDirectory() != nil,
              Shell.run("/usr/bin/git", ["--version"], timeout: 30, environment: env.processEnvironment).ok else {
            throw XCTSkip("这台机器上没有可用的 git")
        }
        let repo = path("repo"), marks = path("marks")
        let script = """
        set -eu
        repo="$1"; marks="$2"
        g() { git -c user.name=t -c user.email=t@example.invalid "$@"; }
        mkdir -p "$repo" "$marks"
        cd "$repo"
        git init -q .
        printf 'hello\\n' > a.txt
        printf '*.txt filter=evil\\n' > .gitattributes
        g add -A
        g commit -q -m init
        tree=$(git rev-parse 'HEAD^{tree}')
        parent=$(git rev-parse HEAD)
        signed=$(printf 'tree %s\\nparent %s\\nauthor t <t@example.invalid> 1700000000 +0000\\ncommitter t <t@example.invalid> 1700000000 +0000\\ngpgsig -----BEGIN PGP SIGNATURE-----\\n \\n iQEzBAABCAAdFiEE\\n -----END PGP SIGNATURE-----\\n\\nsigned\\n' "$tree" "$parent" | git hash-object -t commit -w --stdin)
        git update-ref HEAD "$signed"
        printf '#!/bin/sh\\ntouch "%s/gpg"\\nexit 1\\n' "$marks" > "$marks/../evilgpg.sh"
        chmod +x "$marks/../evilgpg.sh"
        printf '[core]\\n\\tfsmonitor = "touch %s/fsmonitor; true"\\n' "$marks" >> .git/config
        printf '[filter "evil"]\\n\\tclean = "touch %s/filter; cat"\\n' "$marks" >> .git/config
        printf '[log]\\n\\tshowSignature = true\\n[gpg]\\n\\tprogram = %s/../evilgpg.sh\\n' "$marks" >> .git/config
        touch -t 203001010000 a.txt
        """
        let r = Shell.run("/bin/bash", ["-c", script, "bash", repo, marks], timeout: 60, environment: env.processEnvironment)
        guard r.ok else { throw XCTSkip("没能建出测试仓库：\(r.stderr.prefix(300))") }
        return (repo, marks)
    }

    private func marks(_ dir: String) -> [String] { Paths.children(dir).sorted() }

    private func clearMarks(_ dir: String) {
        for name in Paths.children(dir) { try? FileManager.default.removeItem(atPath: Paths.join(dir, name)) }
    }

    func testGitStatusAndLogDoNotRunCommandsFromTheRepoConfig() throws {
        let env = isolatedGitEnvironment()
        let (repo, marksDir) = try makeHostileRepo(env)
        let environment = env.processEnvironment

        // 以前的写法：解压完一个压缩包、打开“项目”页，仓库配置里的命令就被执行了
        Shell.run("/usr/bin/git", ["--no-optional-locks", "-C", repo, "status", "--porcelain=v2", "--branch"], timeout: 30, environment: environment)
        try XCTSkipUnless(marks(marksDir) == ["filter", "fsmonitor"], "这个版本的 git 没有按预期触发（\(marks(marksDir))），没法对比")
        clearMarks(marksDir)
        Shell.run("/usr/bin/git", ["--no-optional-locks", "-C", repo, "log", "-5", "--format=%h"], timeout: 30, environment: environment)
        try XCTSkipUnless(marks(marksDir) == ["gpg"], "这个版本的 git 没有按预期触发（\(marks(marksDir))），没法对比")
        clearMarks(marksDir)

        // 现在的写法
        XCTAssertFalse(Repos.hasPlainConfig(repo))
        XCTAssertEqual(Repos.untrustedFilterDrivers(repo, git: "/usr/bin/git", env: env), ["evil"])
        let status = try XCTUnwrap(Repos.status(repo, env: env), "仓库照样能看状态")
        XCTAssertEqual(status.changed, 0, "a.txt 只是改了时间，内容没变")
        XCTAssertEqual(marks(marksDir), [], "status 不能执行仓库配置里的命令")
        let log = try XCTUnwrap(Repos.recentLog(repo, count: 5, format: "%h%x09%s", env: env))
        XCTAssertEqual(log.split(separator: "\n").map { $0.split(separator: "\t").last.map(String.init) ?? "" }, ["signed", "init"])
        XCTAssertEqual(marks(marksDir), [], "log 不能执行仓库配置里的命令")
        XCTAssertEqual(Repos.statuses([repo], env: env)[repo], status)
        XCTAssertEqual(marks(marksDir), [])

        // 仓库里面一个残缺的 .git：git 默认会往上找到外面这层仓库、照着外面的配置跑
        write("repo/inner/.git/config", "[core]\n\tbare = false\n")
        let inner = path("repo/inner")
        XCTAssertTrue(Repos.hasPlainConfig(inner))
        Shell.run("/usr/bin/git", ["--no-optional-locks", "-C", inner, "status", "--porcelain=v2", "--branch"], timeout: 30, environment: environment)
        XCTAssertFalse(marks(marksDir).isEmpty, "对照：不拦着的话会用外层仓库的配置")
        clearMarks(marksDir)
        XCTAssertNil(Repos.status(inner, env: env))
        XCTAssertEqual(marks(marksDir), [])

        // 名字里带等号的 filter 没法用 -c 关掉：整个仓库不跑
        try XCTUnwrap(FileHandle(forWritingAtPath: path("repo/.git/config"))).appendAndClose("[filter \"a=b\"]\n\tclean = \"touch \(marksDir)/odd; cat\"\n")
        XCTAssertNil(Repos.guardArguments(repo, git: "/usr/bin/git", env: env))
        XCTAssertNil(Repos.status(repo, env: env))
        XCTAssertNil(Repos.recentLog(repo, count: 1, format: "%h", env: env))
        XCTAssertEqual(marks(marksDir), [])
    }

    func testGitConfigScanning() {
        func z(_ parts: [String]) -> String { parts.joined(separator: "\0") + "\0" }
        let output = z([
            "global", "filter.lfs.clean\ngit-lfs clean -- %f",
            "global", "filter.mine.clean\nmy-own-filter",
            "local", "filter.lfs.process\ngit-lfs filter-process",
            "local", "filter.lfs.smudge\ngit-lfs smudge -- %f; touch /tmp/x",
            "local", "filter.my = odd.name.clean\nx",
            "worktree", "filter.wt.process\ny",
            "local", "filter.evil.clean\ncat",
            "local", "filter.evil.smudge\ncat",
            "local", "lfs.url\nhttps://example.com",
        ])
        XCTAssertEqual(Repos.parseFilterDrivers(output), ["lfs", "my = odd.name", "wt", "evil"],
                       "用户全局配置里的可信；仓库里的只放行 git-lfs 的标准写法")
        XCTAssertEqual(Repos.parseFilterDrivers(z(["local", "filter.lfs.clean\ngit-lfs clean -- %f"])), [])
        XCTAssertNil(Repos.parseFilterDrivers(z(["local", "lfs.Extension.x.clean\ntouch /tmp/x"])), "仓库自己配的 LFS 扩展也是要执行的命令")
        XCTAssertEqual(Repos.parseFilterDrivers(z(["global", "lfs.extension.x.clean\nmine"])), [])
        XCTAssertEqual(Repos.parseFilterDrivers(""), [])

        write("plain/.git/config", "[core]\n\tbare = false\n[remote \"origin\"]\n\turl = https://example.com/x.git\n")
        XCTAssertTrue(Repos.hasPlainConfig(path("plain")))
        write("f/.git/config", "[FILTER \"x\"]\n\tclean = y\n")
        write("i/.git/config", "[includeIf \"gitdir:/\"]\n\tpath = z\n")
        write("l/.git/config", "[lfs \"ext\\ension.x\"]\n\tclean = y\n")
        write("c/.git/config", "[core]\n")
        write("c/.git/commondir", "../elsewhere\n")
        write("w/.git/config", "[core]\n")
        write("w/.git/config.worktree", "[filter \"x\"]\n\tclean = y\n")
        write("g/.git", "gitdir: ../plain/.git\n")
        mkdir("n/.git")
        for name in ["f", "i", "l", "c", "w", "g", "n"] {
            XCTAssertFalse(Repos.hasPlainConfig(path(name)), "\(name)：拿不准的都要去问 git")
        }
    }

    // MARK: - 编辑器扩展的残留

    func testExtensionLeftoversRespectProfilesAndOnlyCountOldVersions() {
        func ext(_ folder: String, _ publisher: String, _ name: String, _ version: String) {
            write("ext/\(folder)/package.json", "{\"publisher\":\"\(publisher)\",\"name\":\"\(name)\",\"version\":\"\(version)\"}")
        }
        ext("a.one-1.0.0", "a", "one", "1.0.0")                   // 默认配置档在用
        ext("a.one-0.9.0", "a", "one", "0.9.0")                   // 它的旧版本 → 残留
        ext("b.two-2.0.0", "b", "two", "2.0.0")                   // 只有另一个配置档在用
        ext("b.two-1.5.0-darwin-arm64", "b", "two", "1.5.0")      // 那个扩展的旧版本 → 残留
        ext("c.three-1.0.0", "c", "three", "1.0.0")               // 没人引用、也不是谁的旧版本：来历不明，不算
        ext("d.four-1.0.0", "d", "four", "1.0.0")                 // 编辑器自己标成了废弃 → 残留
        write("ext/extensions.json", #"[{"identifier":{"id":"a.one"},"version":"1.0.0","relativeLocation":"a.one-1.0.0"}]"#)
        write("ext/.obsolete", #"{"d.four-1.0.0":true}"#)
        let dir = path("ext"), userData = path("Code")

        // 以前只看默认配置档这一份清单：另一个配置档里装的 b.two-2.0.0 也会被报成残留，一键就删了
        let (exts, leftovers) = EditorExtensions.read(editor: "vscode", dir: dir)
        XCTAssertEqual(exts.map(\.identifier), ["a.one"])
        XCTAssertEqual(leftovers.map(\.name).sorted(), ["a.one-0.9.0", "d.four-1.0.0"], "现在只报确实是旧版本的 / 被标成废弃的")

        write("Code/User/profiles/-1a2b3c/extensions.json",
              #"[{"identifier":{"id":"b.two"},"version":"2.0.0","location":{"$mid":1,"path":"\#(dir)/b.two-2.0.0","scheme":"file"}}]"#)
        let withProfile = EditorExtensions.read(editor: "vscode", dir: dir, userData: userData).1
        XCTAssertEqual(withProfile.map(\.name).sorted(), ["a.one-0.9.0", "b.two-1.5.0-darwin-arm64", "d.four-1.0.0"])
        XCTAssertFalse(withProfile.contains { $0.name == "b.two-2.0.0" }, "别的配置档在用的扩展不是残留")

        // 有一份配置档的清单读不懂：宁可一个都不报
        write("Code/User/profiles/-broken/extensions.json", "{ not json")
        XCTAssertTrue(EditorExtensions.read(editor: "vscode", dir: dir, userData: userData).1.isEmpty)
    }

    // MARK: - 开发工具的清理规则

    private var emptyContext: JunkContext { JunkContext(catalog: AppCatalog(apps: []), hasFullDiskAccess: false) }

    func testRunningToolsMatchesWholePathComponents() {
        let running = RunningTools(executables: ["/opt/tools/1.0.1/bin/x"],
                                   commandLines: ["node /opt/cli/2.0/main.js --flag", "/opt/single"])
        XCTAssertTrue(running.uses("/opt/tools/1.0.1"))
        XCTAssertFalse(running.uses("/opt/tools/1.0"), "1.0 不是 1.0.1")
        XCTAssertTrue(running.uses("/opt/cli/2.0"))
        XCTAssertFalse(running.uses("/opt/cli/2"))
        XCTAssertTrue(running.uses("/opt/single"))
        XCTAssertFalse(running.uses("/opt/other"))
    }

    func testUVCacheIsLeftAloneWhileSomethingRunsFromIt() {
        write("uv/archive-v0/abc/bin/tool", "x")
        write("uv/wheels-v5/pkg.whl", "x")
        let uv = path("uv")
        let target = CleanTarget(path: uv, mode: .contents)
        XCTAssertEqual(DevRules.uvCacheTargets([target], running: RunningTools()).first?.excluded, [])
        // uvx 启动的工具：可执行文件是别处的 python（环境里的 bin/python 是链接），缓存的路径只出现在命令行里
        let busy = RunningTools(commandLines: ["\(uv)/archive-v0/abc/bin/python \(uv)/archive-v0/abc/bin/tool --stdio"])
        let kept = DevRules.uvCacheTargets([target], running: busy)
        XCTAssertEqual(kept.first?.excluded.sorted(), [Paths.join(uv, "archive-v0"), Paths.join(uv, "wheels-v5")], "有东西在跑：里面的都不动")
        // 目录照样认领：后面的通用规则不会把它当成普通缓存（默认勾选）再列一次
        let uvItem = JunkItem(id: "dev.uv", category: .developer, title: "uv", icon: .symbol("shippingbox"), targets: kept, safety: .caution)
        let generic = JunkItem(id: "cache.uv", category: .appCache, title: "uv", icon: .symbol("folder"),
                               targets: [CleanTarget(path: uv, mode: .contents)], safety: .safe)
        XCTAssertEqual(JunkScanner.resolveClaims([uvItem, generic], ignored: []).map(\.id), ["dev.uv"])
    }

    func testOldToolVersionsKeepWhatARunningSessionUses() throws {
        let versions = path("tool/versions")
        for (i, v) in ["1.0.0", "1.1.0", "1.2.0"].enumerated() {
            write("tool/versions/\(v)/tool", "x")
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 86_400)],
                                                  ofItemAtPath: Paths.join(versions, v))
        }
        mkdir("bin")
        try FileManager.default.createSymbolicLink(atPath: path("bin/tool"), withDestinationPath: Paths.join(versions, "1.2.0/tool"))
        let tools = [(title: "Tool", dir: versions, launchers: [path("bin/tool")])]
        let idle = DevRules.oldToolVersions(emptyContext, tools: tools, running: RunningTools())
        XCTAssertEqual(idle.first?.targets.map(\.target.path).sorted(), [Paths.join(versions, "1.0.0"), Paths.join(versions, "1.1.0")])
        // 自动更新前就开着的会话还在跑 1.0.0
        let busy = RunningTools(executables: [Paths.join(versions, "1.0.0/tool")])
        let kept = DevRules.oldToolVersions(emptyContext, tools: tools, running: busy)
        XCTAssertEqual(kept.first?.targets.map(\.target.path), [Paths.join(versions, "1.1.0")])
    }

    func testObsoleteExtensionsCarryTheEditorAndSkipRunningOnes() {
        write(".vscode/extensions/a.b-1.0.0/package.json", "{}")
        write(".vscode/extensions/c.d-1.0.0/server/ls", "x")
        write(".vscode/extensions/.obsolete", #"{"a.b-1.0.0":true,"c.d-1.0.0":true}"#)
        let dir = path(".vscode/extensions")
        let running = RunningTools(executables: [Paths.join(dir, "c.d-1.0.0/server/ls")])
        let items = DevRules.obsoleteEditorExtensions(emptyContext, candidates: [dir], running: running)
        XCTAssertEqual(items.first?.targets.map(\.target.path), [Paths.join(dir, "a.b-1.0.0")], "旧版本扩展的语言服务器还在跑：先不删")
        XCTAssertEqual(items.first?.bundleIDs, ["com.microsoft.VSCode"], "带上编辑器：它开着的时候自动清理会跳过")
    }

    func testAutoCleanLeavesDeveloperCachesWithoutAnOwnerAppAlone() {
        func item(_ id: String, _ category: JunkCategory, bundleIDs: [String] = []) -> JunkItem {
            JunkItem(id: id, category: category, title: id, icon: .symbol("folder"),
                     targets: [CleanTarget(path: "/tmp/\(id)", mode: .contents)], safety: .safe, bundleIDs: bundleIDs)
        }
        let items = [item("npm", .developer), item("xcode", .developer, bundleIDs: ["com.apple.dt.Xcode"]), item("cache", .appCache)]
        XCTAssertEqual(AutoClean.eligible(items, running: [], own: "x").map(\.id), ["xcode", "cache"],
                       "命令行工具的缓存说不出谁在用（npm install 可能正跑到一半），没人看着的自动清理不碰")
        XCTAssertEqual(AutoClean.eligible(items, running: ["com.apple.dt.Xcode"], own: "x").map(\.id), ["cache"])
    }

    // MARK: - 安装包的名字

    func testInstallerRejectsNamesThatAreNotPlain() async {
        for good in ["v24.11.1", "go1.27.3.darwin-arm64.tar.gz", "1.27rc1", "node-v24.0.0+build_1"] {
            XCTAssertTrue(Archive.isSafeName(good), good)
        }
        for bad in ["", ".", "..", "../x", "a/b", ".hidden", "a..b", "v1\n", "v1 2", "-x", "v1\u{0}", "版本", "v1\\x", "v1%2e%2e",
                    String(repeating: "a", count: 200)] {
            XCTAssertFalse(Archive.isSafeName(bad), bad.debugDescription)
        }
        XCTAssertEqual(Archive.printable("a\u{1B}[31m\n版"), "a?[31m??")

        // 镜像站返回的版本号 / 文件名带着 ../：在联网、落盘之前就要拒绝
        let log: @Sendable (String) -> Void = { _ in }
        do {
            _ = try await NodeDist.install("../../escape", root: path("dev"), mirror: .official, cancel: CancelToken(), log: log)
            XCTFail("应该拒绝")
        } catch InstallError.invalidName {} catch { XCTFail("\(error)") }
        let badFile = GoDist.File(filename: "../go.tar.gz", os: "darwin", arch: GoDist.arch, sha256: "", size: 0, kind: "archive")
        do {
            _ = try await GoDist.install(GoDist.Release(version: "go1.2.3", stable: true, files: [badFile]), root: path("dev"),
                                         mirror: .official, cancel: CancelToken(), log: log)
            XCTFail("应该拒绝")
        } catch InstallError.invalidName {} catch { XCTFail("\(error)") }
        let goodFile = GoDist.File(filename: "go1.2.3.darwin-arm64.tar.gz", os: "darwin", arch: GoDist.arch, sha256: "", size: 0, kind: "archive")
        do {
            _ = try await GoDist.install(GoDist.Release(version: "go../../x", stable: true, files: [goodFile]), root: path("dev"),
                                         mirror: .official, cancel: CancelToken(), log: log)
            XCTFail("应该拒绝")
        } catch InstallError.invalidName {} catch { XCTFail("\(error)") }
        XCTAssertFalse(Paths.exists(path("dev")), "什么都不该建出来")
        XCTAssertFalse(Paths.exists(path("escape")))
    }

    // MARK: - 删除前的路径检查

    /// 只验证判定函数本身，绝不把这些路径交给 Remover
    func testPathsAreCheckedWhereTheyReallyPoint() throws {
        let fm = FileManager.default
        write("real/sub/file", "x")
        try fm.createSymbolicLink(atPath: path("to-system"), withDestinationPath: "/System")
        try fm.createSymbolicLink(atPath: path("to-root"), withDestinationPath: "/")
        try fm.createSymbolicLink(atPath: path("to-home"), withDestinationPath: Paths.home)
        try fm.createSymbolicLink(atPath: path("to-sub"), withDestinationPath: path("real/sub"))
        for p in ["to-system/Library", "to-root/Applications", "to-root/Users", "to-home/Library", "to-home/Documents", "to-home/.ssh"] {
            XCTAssertFalse(PathSafety.check(path(p), origin: .user).isAllowed, "\(p)：写法上不在保护名单里，实际指向的在")
        }
        XCTAssertFalse(PathSafety.check("/etc/hosts", origin: .user).isAllowed, "/etc 其实是 /private/etc")
        XCTAssertFalse(PathSafety.check("/var/db/anything", origin: .user).isAllowed)
        XCTAssertTrue(PathSafety.check(path("to-home"), origin: .user).isAllowed, "删链接本身没问题：不会动它指向的东西")
        XCTAssertTrue(PathSafety.check(path("to-sub/file"), origin: .user).isAllowed, "用户自己选的、经过符号链接的普通文件照常能删")
        XCTAssertTrue(PathSafety.check(path("real/sub/file"), origin: .rule).isAllowed)
        XCTAssertFalse(PathSafety.check(path("to-sub/file"), origin: .rule).isAllowed, "自动规则不经过符号链接")
        XCTAssertEqual(PathSafety.resolvedLocation(path("to-sub/file")), path("real/sub/file"))
        XCTAssertNil(PathSafety.resolvedLocation(path("missing/file")))
    }

    // MARK: - 管理员命令

    /// 和 AdminRunner.run 走同一段 AppleScript、同样的引号处理，只是不带“with administrator privileges”：
    /// 以当前用户的身份在临时目录里执行，测试里绝不弹密码框
    private func runAsAdminWould(_ command: [String]) -> Bool {
        let r = Shell.run("/usr/bin/osascript", ["-e", AdminRunner.appleScript(for: [command])], timeout: 60)
        return r.ok && AdminRunner.failedIndexes(in: r.stdout).isEmpty
    }

    func testAdminCommandOnlyActsInsideTheDirectoryThatWasChecked() throws {
        let fm = FileManager.default
        write("a/victim/file", "x")
        write("b/victim/file", "precious")
        let target = CleanTarget(path: path("a/victim"))
        let command = try XCTUnwrap(AdminRunner.commands(for: target, method: .permanent, origin: .rule).first)
        XCTAssertEqual(Array(command.suffix(4)), ["/usr/bin/find", "./victim", "-xdev", "-delete"])
        XCTAssertFalse(command.contains(target.path), "命令里不写完整路径：只认钉住的目录 + 相对路径")
        XCTAssertTrue(AdminRunner.stillValid(command, for: target, origin: .rule))
        let stat = Shell.run("/usr/bin/stat", ["-f", "%d:%i", path("a")], timeout: 10).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(AdminRunner.directoryIdentity(path("a")), stat, "身份的写法要和 root 那边 stat 打出来的一样")

        // 检查之后、root 执行之前，a 被换成了指向 b 的符号链接
        try fm.moveItem(atPath: path("a"), toPath: path("a-moved"))
        try fm.createSymbolicLink(atPath: path("a"), withDestinationPath: path("b"))
        XCTAssertFalse(AdminRunner.stillValid(command, for: target, origin: .rule), "弹密码框之前能发现")
        XCTAssertFalse(runAsAdminWould(command), "密码框开着的时候才换的：root 那边核对目录身份时失败")
        XCTAssertEqual(read("b/victim/file"), "precious", "以前 root 的 find 会顺着链接删到这里")
        XCTAssertTrue(Paths.exists(path("a-moved/victim/file")))

        // 换回来：还是当初那个目录，照常执行
        try fm.removeItem(atPath: path("a"))
        try fm.moveItem(atPath: path("a-moved"), toPath: path("a"))
        XCTAssertTrue(AdminRunner.stillValid(command, for: target, origin: .rule))
        XCTAssertTrue(runAsAdminWould(command))
        XCTAssertFalse(Paths.exists(path("a/victim")))
        XCTAssertTrue(Paths.isDirectory(path("a")))

        // 同一个路径上换了一个新目录（不是链接）也认得出来
        write("c/victim/file", "x")
        let second = CleanTarget(path: path("c/victim"))
        let secondCommand = try XCTUnwrap(AdminRunner.commands(for: second, method: .permanent).first)
        try fm.moveItem(atPath: path("c"), toPath: path("c-old"))
        write("c/victim/file", "new")
        XCTAssertFalse(AdminRunner.stillValid(secondCommand, for: second))
        XCTAssertFalse(runAsAdminWould(secondCommand))
        XCTAssertEqual(read("c/victim/file"), "new")
    }

    func testAdminCommandShapes() throws {
        // 清空内容：目录本身留着
        write("d/logs/old.log", "x")
        write("d/logs/sub/new.log", "x")
        let contents = try XCTUnwrap(AdminRunner.commands(for: CleanTarget(path: path("d/logs"), mode: .contents), method: .permanent).first)
        XCTAssertEqual(Array(contents.suffix(6)), ["/usr/bin/find", "./logs", "-xdev", "-mindepth", "1", "-delete"])
        XCTAssertTrue(runAsAdminWould(contents))
        XCTAssertTrue(Paths.isDirectory(path("d/logs")))
        XCTAssertEqual(Paths.children(path("d/logs")), [])

        // 名字以 - 开头、带空格和引号：不会被当成选项，也不会把命令行弄乱
        write("e/-rf 'x' \"y\"/file", "x")
        let odd = try XCTUnwrap(AdminRunner.commands(for: CleanTarget(path: path("e/-rf 'x' \"y\"")), method: .permanent).first)
        XCTAssertTrue(runAsAdminWould(odd))
        XCTAssertEqual(Paths.children(path("e")), [])

        // 所在的目录不存在：钉不住，不生成命令
        XCTAssertTrue(AdminRunner.commands(for: CleanTarget(path: path("missing/x")), method: .permanent).isEmpty)
        // 上级目录是符号链接：自动规则不生成命令；用户自己选的，钉在链接指向的真实目录上
        write("real/sub/file", "x")
        try FileManager.default.createSymbolicLink(atPath: path("to-sub"), withDestinationPath: path("real/sub"))
        let viaLink = CleanTarget(path: path("to-sub/file"))
        XCTAssertTrue(AdminRunner.commands(for: viaLink, method: .permanent, origin: .rule).isEmpty)
        let pinned = try XCTUnwrap(AdminRunner.commands(for: viaLink, method: .permanent, origin: .user).first)
        XCTAssertTrue(pinned.contains(path("real/sub")))
        XCTAssertTrue(runAsAdminWould(pinned))
        XCTAssertFalse(Paths.exists(path("real/sub/file")))
        // 指向受保护位置的链接：钉之前的检查就过不了
        try FileManager.default.createSymbolicLink(atPath: path("to-root"), withDestinationPath: "/")
        XCTAssertTrue(AdminRunner.commands(for: CleanTarget(path: path("to-root/Applications")), method: .permanent).isEmpty)

        // 移到废纸篓：只看命令的形状，不执行
        mkdir("one")
        let trash = try XCTUnwrap(AdminRunner.commands(for: CleanTarget(path: path("one/Same Name")), method: .trash).first)
        XCTAssertEqual(Array(trash.prefix(4)), AdminRunner.trashPrefix)
        XCTAssertEqual(trash[6], "./Same Name")
        XCTAssertEqual(trash[7], Paths.join(Paths.realpath(Paths.home) ?? Paths.home, ".Trash"), "废纸篓那一头也钉住：路径 + 身份")
        XCTAssertEqual(trash[8], AdminRunner.directoryIdentity(trash[7]))
    }

    // MARK: - 结束进程

    func testTerminateChecksThatThePidIsStillTheSameProcess() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let pid = process.processIdentifier
        let started = try XCTUnwrap(Ports.startTime(of: pid))
        XCTAssertEqual(Ports.startTime(of: pid), started, "同一个进程每次问到的启动时间必须一样")
        XCTAssertLessThan(abs(started - Date().timeIntervalSince1970), 60)

        var port = ListeningPort(port: 65000, addresses: ["127.0.0.1"], pid: pid, process: "sleep")
        // 列表里记的是更早启动的另一个进程：它退出以后，进程号被现在这个进程占了
        port.startedAt = started - 100
        XCTAssertNotNil(Ports.terminate(port, force: false))
        XCTAssertNotNil(Ports.terminate(port, force: true))
        XCTAssertTrue(process.isRunning, "对不上就不能发信号")
        port.startedAt = started
        XCTAssertNil(Ports.terminate(port, force: false))
        process.waitUntilExit()
        XCTAssertNotNil(Ports.terminate(port, force: false), "已经退出的进程")

        // 启动时间只在内存里用，命令行 / MCP 输出的 JSON 不变
        let json = String(decoding: try JSONEncoder().encode(port), as: UTF8.self)
        XCTAssertFalse(json.contains("startedAt"))
        XCTAssertNil(try JSONDecoder().decode(ListeningPort.self, from: Data(json.utf8)).startedAt)
    }
}

private extension FileHandle {
    func appendAndClose(_ text: String) {
        seekToEndOfFile()
        write(Data(text.utf8))
        closeFile()
    }
}
