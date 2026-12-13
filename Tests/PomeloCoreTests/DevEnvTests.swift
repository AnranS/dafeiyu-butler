import XCTest
@testable import PomeloCore

final class DevEnvTests: XCTestCase {
    var root: String!

    override func setUpWithError() throws {
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        root = Paths.join(base, "pomelo-dev-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    func mkdir(_ rel: String) -> String {
        let p = Paths.join(root, rel)
        try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        return p
    }

    func write(_ rel: String, _ text: String) {
        let p = Paths.join(root, rel)
        try? FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
        try? text.write(toFile: p, atomically: true, encoding: .utf8)
    }

    // MARK: 登录环境

    func testParseLoginEnvironmentOutput() {
        let out = "oh-my-zsh banner\n" + LoginEnvironment.startMarker + "PATH=/a:/b\0HOME=/Users/x\0WEIRD=a=b\0" + LoginEnvironment.endMarker + "\nbye"
        let vars = LoginEnvironment.parse(out)
        XCTAssertEqual(vars?["PATH"], "/a:/b")
        XCTAssertEqual(vars?["WEIRD"], "a=b")
        XCTAssertNil(LoginEnvironment.parse("no markers here"))
    }

    func testWhichFollowsPathOrder() throws {
        let a = mkdir("a"), b = mkdir("b")
        for dir in [a, b] {
            let tool = Paths.join(dir, "tool")
            FileManager.default.createFile(atPath: tool, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
        }
        let env = LoginEnvironment(variables: ["PATH": "\(a):\(b):\(a)"], shell: "/bin/zsh", startupTime: 0)
        XCTAssertEqual(env.which("tool"), Paths.join(a, "tool"))
        XCTAssertEqual(env.whichAll("tool"), [Paths.join(a, "tool"), Paths.join(b, "tool")])
        XCTAssertNil(env.which("missing"))
    }

    // MARK: 托管的 env.sh

    /// 在真实的 zsh / bash 里 source 托管段，返回之后的 PATH
    func runShell(_ shell: String, path: String, file: String, times: Int = 1) -> String {
        let sources = Array(repeating: "source \(Shell.quote(file))", count: times).joined(separator: "; ")
        let args = shell.hasSuffix("zsh") ? ["-f", "-c"] : ["--noprofile", "--norc", "-c"]
        let script = "PATH=\(Shell.quote(path)); \(sources); type dafeiyu_path_ensure >/dev/null 2>&1 && echo LEAK; printf %s \"$PATH\""
        return Shell.run(shell, args + [script], timeout: 10).stdout
    }

    func testManagedBlockReordersPathInZshAndBash() throws {
        let node = mkdir("dev/node/v24.0.0/bin"), go = mkdir("dev/go/1.27.3/bin")
        let brew = mkdir("brew/bin"), brewS = mkdir("brew/sbin")
        let mine = mkdir("mine/bin")
        var c = ManagedEnvConfig()
        c.dedupePath = true
        c.homebrewBeforeSystem = true
        c.node = "v24.0.0"
        c.go = "1.27.3"
        let file = Paths.join(root, "env.sh")
        try ManagedEnv.render(c, root: Paths.join(root, "dev"), homebrewPrefix: Paths.join(root, "brew")).write(toFile: file, atomically: true, encoding: .utf8)
        // Homebrew 在系统目录后面（/etc/paths.d 的典型情况），自己的目录在最前面，还有重复
        let start = "\(mine):/usr/local/bin:/usr/bin:/bin:\(brew):\(mine)"

        let zsh = runShell("/bin/zsh", path: start, file: file)
        XCTAssertEqual(zsh, "\(mine):\(node):\(go):\(brew):\(brewS):/usr/local/bin:/usr/bin:/bin")
        // 再 source 一次结果不变（.zprofile 和 .zshrc 各 source 一次）
        XCTAssertEqual(runShell("/bin/zsh", path: start, file: file, times: 2), zsh)

        // bash 没有 typeset -U：只调整顺序，重复的用户目录保留
        let bash = runShell("/bin/bash", path: start, file: file)
        XCTAssertEqual(bash, "\(mine):\(node):\(go):\(brew):\(brewS):/usr/local/bin:/usr/bin:/bin:\(mine)")
        XCTAssertEqual(runShell("/bin/bash", path: start, file: file, times: 2), bash)

        // Homebrew 已经在系统目录前面：不动
        let good = "\(brew):/usr/bin:/bin"
        var only = ManagedEnvConfig()
        only.homebrewBeforeSystem = true
        try ManagedEnv.render(only, root: root, homebrewPrefix: Paths.join(root, "brew")).write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(runShell("/bin/zsh", path: good, file: file), "\(brew):\(brewS):/usr/bin:/bin")
    }

    func testManagedBlockMergeAndRemove() throws {
        let original = "# 用户自己的配置\nexport FOO=1\n"
        var c = ManagedEnvConfig()
        c.dedupePath = true
        let merged = ManagedEnv.merged(original, config: c, root: root)
        XCTAssertTrue(merged.hasPrefix(original))
        XCTAssertTrue(merged.contains(ManagedEnv.begin) && merged.contains(ManagedEnv.end))
        XCTAssertEqual(ManagedEnv.parse(merged), c)

        // 再次写入：替换而不是重复追加
        c.javaHome = "/Library/Java/JavaVirtualMachines/x.jdk/Contents/Home"
        let again = ManagedEnv.merged(merged, config: c, root: root)
        XCTAssertEqual(again.components(separatedBy: ManagedEnv.begin).count, 2)
        XCTAssertEqual(ManagedEnv.parse(again).javaHome, c.javaHome)

        // 全部关掉：托管段删干净，恢复原样
        XCTAssertEqual(ManagedEnv.merged(again, config: ManagedEnvConfig(), root: root), original)

        // 改名前（Pomelo）写的托管段：照样读得出来，下次写入时整段换成新标记
        let legacy = original + "\n# >>> Pomelo 托管 >>>\n# pomelo-config: {\"dedupePath\":true,\"node\":\"v22.1.0\"}\npomelo_path_ensure() {\n}\n# <<< Pomelo 托管 <<<\n"
        XCTAssertEqual(ManagedEnv.parse(legacy).node, "v22.1.0")
        XCTAssertTrue(ManagedEnv.parse(legacy).dedupePath)
        let upgraded = ManagedEnv.merged(legacy, config: c, root: root)
        XCTAssertFalse(upgraded.contains("Pomelo 托管") || upgraded.contains("pomelo"))
        XCTAssertEqual(upgraded.components(separatedBy: ManagedEnv.begin).count, 2)
        XCTAssertEqual(ManagedEnv.parse(upgraded), c)

        // 写文件：先备份
        let file = Paths.join(root, "env.sh")
        try original.write(toFile: file, atomically: true, encoding: .utf8)
        let backup = try ManagedEnv.apply(c, file: file, root: root)
        XCTAssertEqual(try String(contentsOfFile: backup, encoding: .utf8), original)
        XCTAssertTrue(ManagedEnv.hasBlock(file))
        try? FileManager.default.removeItem(atPath: backup)
    }

    func testInitializeCreatesEnvFileAndSourcesIt() throws {
        let home = mkdir("home")
        write("home/.zshrc", "export A=1\n")
        let devRoot = Paths.join(home, "Library/Developer/dev-environment")
        let changed = try ManagedEnv.initialize(root: devRoot, shell: "/bin/zsh", home: home)
        XCTAssertTrue(changed.contains(Paths.join(devRoot, "env.sh")))
        let zshrc = try String(contentsOfFile: Paths.join(home, ".zshrc"), encoding: .utf8)
        XCTAssertTrue(zshrc.hasPrefix("export A=1\n"))
        XCTAssertTrue(zshrc.contains("source '\(devRoot)/env.sh'"))
        XCTAssertTrue(Paths.exists(Paths.join(home, ".zprofile")))
        // 再来一次不会重复添加
        XCTAssertTrue(try ManagedEnv.initialize(root: devRoot, shell: "/bin/zsh", home: home).isEmpty)
        // 新建的 env.sh 可以直接 source
        let out = Shell.run("/bin/zsh", ["-f", "-c", "PATH=/usr/bin:/bin; source \(Shell.quote(Paths.join(devRoot, "env.sh"))); printf %s \"$DEVTOOLS_HOME|$PATH\""], timeout: 10).stdout
        XCTAssertEqual(out, "\(devRoot)|\(devRoot)/bin:/usr/bin:/bin")
    }

    // MARK: 项目版本

    func testProjectVersionFiles() {
        write("p/.nvmrc", "v20\n")
        write("p/package.json", #"{"name":"x","engines":{"node":">=18"}}"#)
        write("p/.python-version", "3.12\n")
        write("p/pyproject.toml", "[project]\nname = \"x\"\nrequires-python = \">=3.11,<3.13\"\n")
        write("p/go.mod", "module x\n\ngo 1.22\n\ntoolchain go1.22.3\n")
        write("p/rust-toolchain.toml", "[toolchain]\nchannel = \"1.75\"\n")
        write("p/.tool-versions", "nodejs 20.11.1\nruby 3.3.0\n# comment\n")
        write("p/global.json", #"{"sdk":{"version":"8.0.100"}}"#)
        let reqs = ProjectVersions.requirements(in: Paths.join(root, "p"))
        func specs(_ k: ToolKind) -> [String] { reqs.filter { $0.kind == k }.map(\.spec) }
        XCTAssertEqual(specs(.node), ["v20", ">=18", "20.11.1"])
        XCTAssertEqual(specs(.python), ["3.12", ">=3.11,<3.13"])
        XCTAssertEqual(Set(specs(.go)), [">=1.22", "1.22.3"])
        XCTAssertEqual(specs(.rust), ["1.75"])
        XCTAssertEqual(specs(.ruby), ["3.3.0"])
        XCTAssertEqual(specs(.dotnet), ["8.0.100"])
    }

    func testVersionMatching() {
        let cases: [(String, String, Bool?)] = [
            ("20.11.1", "20", true), ("21.0.0", "20", false), ("20.11.1", "v20", true),
            ("18.2.0", ">=18", true), ("16.0.0", ">=18", false),
            ("3.12.4", ">=3.11,<3.13", true), ("3.13.0", ">=3.11,<3.13", false), ("3.10.1", ">=3.11,<3.13", false),
            ("20.1.0", "^20.0.0", true), ("21.0.0", "^20.0.0", false), ("19.9.0", "^20.0.0", false),
            ("0.3.5", "^0.3.1", true), ("0.4.0", "^0.3.1", false),
            ("3.11.9", "~=3.11", true), ("4.0.0", "~=3.11", false), ("1.2.9", "~1.2.3", true), ("1.3.0", "~1.2.3", false),
            ("18.0.0", ">=16 || >=20", true), ("14.0.0", ">=16 || >=20", false),
            ("20.0.0", "lts/*", nil), ("1.80.0", "stable", nil), ("1.22.5", ">=1.22", true),
        ]
        for (v, spec, expected) in cases {
            XCTAssertEqual(ProjectVersions.satisfies(v, spec: spec), expected, "\(v) vs \(spec)")
        }
    }

    // MARK: 版本号

    func testVersionExtractionAndComparison() {
        XCTAssertEqual(ToolchainScanner.extractVersion("Python 3.12.16"), "3.12.16")
        XCTAssertEqual(ToolchainScanner.extractVersion("go version go1.27.3 darwin/arm64"), "1.27.3")
        XCTAssertEqual(ToolchainScanner.extractVersion("rustc 1.92.0 (ded5c06cf 2025-12-08)"), "1.92.0")
        XCTAssertEqual(ToolchainScanner.extractVersion("openjdk version \"21.0.5\" 2024-10-15"), "21.0.5")
        XCTAssertEqual(ToolchainScanner.extractVersion("v26.13.0"), "26.13.0")
        XCTAssertTrue(compareVersions("1.10.0", "1.9.9"))
        XCTAssertFalse(compareVersions("1.9", "1.10"))
        XCTAssertFalse(compareVersions("2.0", "2.0.0"))
    }

    func testFeaturedReleases() {
        let node = [("v26.2.0", nil), ("v26.1.0", nil), ("v25.9.0", nil), ("v24.11.1", "Krypton"), ("v24.10.0", "Krypton"),
                    ("v22.21.0", "Jod"), ("v20.19.5", "Iron"), ("v18.20.8", "Hydrogen"), ("v16.20.2", "Gallium")]
            .map { NodeDist.Release(version: $0.0, date: "", lts: $0.1) }
        // 当前版 + 最近的 LTS（每个大版本只取最新一版）
        XCTAssertEqual(NodeDist.featured(node).map(\.version), ["v26.2.0", "v24.11.1", "v22.21.0", "v20.19.5"])

        let file = GoDist.File(filename: "go.darwin-\(GoDist.arch).tar.gz", os: "darwin", arch: GoDist.arch, sha256: "x", size: 1, kind: "archive")
        let go = ["go1.27.3", "go1.27.2", "go1.26.9", "go1.25.0"].map { GoDist.Release(version: $0, stable: true, files: [file]) }
            + [GoDist.Release(version: "go1.28rc1", stable: false, files: [file])]
        XCTAssertEqual(GoDist.featured(go, count: 2).map(\.number), ["1.27.3", "1.26.9"])
    }

    // MARK: 体检

    func testDoctorPathFindings() {
        let a = mkdir("a")
        let env = LoginEnvironment(variables: ["PATH": "\(a):/usr/bin:\(a):\(Paths.join(root, "gone"))", "HOME": root],
                                   shell: "/bin/zsh", startupTime: 2.0)
        let findings = Doctor.path(env)
        let dup = findings.first { $0.id == "path-dup" }
        XCTAssertEqual(dup?.severity, .warning)
        XCTAssertEqual(dup?.fix, .managed(.dedupePath))
        XCTAssertEqual(findings.first { $0.id == "path-missing" }?.items.count, 1)
        XCTAssertEqual(Doctor.shellStartup(env).severity, .problem)
        // bash 没有自动去重的办法：不给修复
        let bashEnv = LoginEnvironment(variables: env.variables, shell: "/bin/bash", startupTime: 0.1)
        XCTAssertNil(Doctor.path(bashEnv).first { $0.id == "path-dup" }?.fix)
    }
}

/// 真实下载安装（需要网络，手动开启）：装到临时目录，不碰开发环境目录
///   POMELO_NETWORK_TEST=1 swift test --filter InstallerNetworkTests
final class InstallerNetworkTests: XCTestCase {
    func testNodeAndGoInstallFromMirror() async throws {
        guard ProcessInfo.processInfo.environment["POMELO_NETWORK_TEST"] == "1" else { throw XCTSkip("设置 POMELO_NETWORK_TEST=1 才运行") }
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        let root = Paths.join(base, "pomelo-install-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let mirror = DevMirror(rawValue: ProcessInfo.processInfo.environment["POMELO_MIRROR"] ?? "china") ?? .china
        let lines = Locked([String]())
        let log: @Sendable (String) -> Void = { l in lines.withLock { $0.append(l) } }

        let node = NodeDist.featured(try await NodeDist.releases(mirror: mirror))
        XCTAssertFalse(node.isEmpty)
        // 装最小的那个 LTS 大版本里最新的一版
        let pick = node.last!
        let dir = try await NodeDist.install(pick.version, root: root, mirror: mirror, cancel: CancelToken(), log: log)
        let out = Shell.run(Paths.join(dir, "bin/node"), ["--version"], timeout: 20).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(out, pick.version)
        // 再装一次：已经装过
        do {
            _ = try await NodeDist.install(pick.version, root: root, mirror: mirror, cancel: CancelToken(), log: log)
            XCTFail("应该报已安装")
        } catch InstallError.exists {}

        let go = GoDist.featured(try await GoDist.releases(mirror: mirror), count: 2)
        XCTAssertEqual(go.count, 2)
        let goDir = try await GoDist.install(go[0], root: root, mirror: mirror, cancel: CancelToken(), log: log)
        let goOut = Shell.run(Paths.join(goDir, "bin/go"), ["version"], timeout: 30).stdout
        XCTAssertTrue(goOut.contains(go[0].version), goOut)
        print("NETWORK node \(pick.version) go \(go[0].number) via \(mirror.rawValue)\n" + lines.withLock { $0 }.filter { !$0.hasPrefix("已下载") }.joined(separator: "\n"))
    }
}

extension DevEnvTests {
    func testTomlValuesIgnoreTrailingComments() {
        XCTAssertEqual(ProjectVersions.tomlValue("requires-python = \"==3.12.*\"  # 共用环境一直是 3.12\n", key: "requires-python"), "==3.12.*")
        XCTAssertEqual(ProjectVersions.tomlValue("channel = '1.75' # pinned\n", key: "channel"), "1.75")
        XCTAssertEqual(ProjectVersions.tomlValue("channel = stable # x\n", key: "channel"), "stable")
        XCTAssertEqual(ProjectVersions.satisfies("3.12.16", spec: "==3.12.*"), true)
        XCTAssertEqual(ProjectVersions.satisfies("3.13.0", spec: "==3.12.*"), false)
    }
}
