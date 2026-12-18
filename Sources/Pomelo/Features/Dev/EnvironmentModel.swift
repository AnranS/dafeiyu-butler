import AppKit
import Observation
import PomeloCore

/// “开发环境”页：检测工具链、体检、托管的 env.sh、安装 / 切换 / 卸载版本
@MainActor
@Observable
final class EnvironmentModel {
    enum Phase { case idle, scanning, ready }

    private(set) var phase: Phase = .idle
    private(set) var env: LoginEnvironment?
    private(set) var toolchains: [Toolchain] = []
    private(set) var findings: [DoctorFinding] = []
    private(set) var managed = ManagedEnvConfig()
    private(set) var lastScan: Date?
    /// 编程智能体的命令行（Claude Code、Codex……）：版本、登录状态。工具链检测完再查，结果按可执行文件缓存
    private(set) var codingAgents: [CodingAgentCLI] = []
    private(set) var agentsScanning = false
    /// 操作后的一句说明（例如“已写入 env.sh，新开的终端生效”）。“开发环境”和“扩展与包”两页都显示它
    var notice: String?
    /// 上面这句说的是“没成”时记下原话：页面据此用警示的样子显示。别处直接给 notice 赋值的按普通说明算
    @ObservationIgnored private var failedNotice: String?
    var noticeKind: NoticeKind { notice != nil && notice == failedNotice ? .failure : .info }

    /// 普通说明（已写入、已移到废纸篓…）
    func inform(_ text: String) {
        failedNotice = nil
        notice = text
    }

    /// 没成、或者写进去了却没生效：用警示的样子显示
    func fail(_ text: String) {
        failedNotice = text
        notice = text
    }

    var mirror: DevMirror {
        didSet { UserDefaults.standard.set(mirror.rawValue, forKey: "devMirror") }
    }

    // 可安装的版本（打开菜单时才去取）
    private(set) var nodeReleases: [NodeDist.Release]?
    private(set) var goReleases: [GoDist.Release]?
    private(set) var pythonVersions: [String]?
    private(set) var loadingReleases: Set<ToolKind> = []
    private(set) var releaseError: String?

    @ObservationIgnored unowned let app: AppModel
    var tasks: DevTaskCenter { app.tasks }

    init(app: AppModel) {
        self.app = app
        mirror = DevMirror(rawValue: UserDefaults.standard.string(forKey: "devMirror") ?? "") ?? DevMirror.suggested
    }

    // MARK: 检测

    var devRoot: String { env.map(DevPaths.root) ?? DevPaths.defaultRoot }
    var hasDevRoot: Bool { env?.devtoolsHome != nil }
    var envFile: String { env.map(DevPaths.envFile) ?? Paths.join(DevPaths.defaultRoot, "env.sh") }
    var envFileExists: Bool { Paths.exists(envFile) }

    func toolchain(_ kind: ToolKind) -> Toolchain? { toolchains.first { $0.kind == kind } }

    var problems: [DoctorFinding] { findings.filter { $0.severity >= .warning } }

    /// 重新检测（refreshEnv：重新跑一次登录 shell）
    func scan(refreshEnv: Bool = true) {
        guard phase != .scanning else { return }
        phase = .scanning
        Task.detached(priority: .userInitiated) {
            let env = LoginEnvironment.current(refresh: refreshEnv)
            let list = ToolchainScanner(env: env).scan()
            let findings = Doctor.run(env: env, toolchains: list)
            let managed = ManagedEnv.read(DevPaths.envFile(env))
            await MainActor.run {
                self.env = env
                self.toolchains = list
                self.findings = findings
                self.managed = managed
                self.lastScan = Date()
                self.phase = .ready
                self.scanCodingAgents(env: env, refreshAuth: refreshEnv)
                // Python 能装哪些版本要问 uv，得等登录环境解析出来。第一次打开页面时环境还没好，
                // 以前就不去取了，“安装新版本”菜单一直停在“正在获取版本列表…”
                if (self.pythonVersions ?? []).isEmpty, env.which("uv") != nil { self.loadReleases(.python) }
            }
        }
    }

    /// 查一遍编程智能体（每个命令最多等 3 秒，一起跑）。refreshAuth：重新问登录状态（否则用 10 分钟内问过的）
    func scanCodingAgents(env: LoginEnvironment, refreshAuth: Bool) {
        guard !agentsScanning else { return }
        agentsScanning = true
        Task.detached(priority: .utility) {
            let list = CodingAgents.scan(env: env, refreshAuth: refreshAuth)
            await MainActor.run {
                self.codingAgents = list
                self.agentsScanning = false
            }
        }
    }

    #if DEBUG
    /// 调试截图用的示例（不运行任何命令）
    func loadCodingAgentsSample() {
        codingAgents = [
            CodingAgentCLI(name: "Claude Code", command: "claude", path: "/Users/demo/.local/bin/claude", version: "2.1.0",
                           auth: .signedIn, authDetail: L("Claude 订阅账号")),
            CodingAgentCLI(name: "Codex", command: "codex", path: "/opt/homebrew/bin/codex", version: "0.120.0", auth: .signedIn, authDetail: "ChatGPT"),
            CodingAgentCLI(name: "Gemini CLI", command: "gemini", path: "/opt/homebrew/bin/gemini", version: "0.20.0", auth: .unsupported),
            CodingAgentCLI(name: "Cursor Agent", command: "cursor-agent", path: "/Users/demo/.local/bin/cursor-agent", version: "2026.01.01",
                           auth: .signedOut),
            CodingAgentCLI(name: "Antigravity", command: "agy", installNote: L("在 Antigravity 应用里安装 agy 命令")),
            CodingAgentCLI(name: "OpenCode", command: "opencode", installCommand: "curl -fsSL https://opencode.ai/install | bash"),
        ]
    }
    #endif

    func scanIfNeeded() {
        if lastScan == nil || Date().timeIntervalSince(lastScan!) > 300 { scan(refreshEnv: lastScan != nil) }
    }

    // MARK: 托管的 env.sh

    /// 修改托管配置：先确认（列出要写的内容），备份后写入，重新检测并核对是否生效
    func changeManaged(_ title: String, _ body: (inout ManagedEnvConfig) -> Void, verify: (@MainActor (LoginEnvironment) -> String?)? = nil) {
        var next = managed
        body(&next)
        guard next != managed else { return }
        guard envFileExists else {
            fail(L("还没有开发环境目录：先在上面点“建立开发环境目录”"))
            return
        }
        let file = envFile
        let root = devRoot
        let preview = ManagedEnv.render(next, root: root).split(separator: "\n")
            .filter { !$0.hasPrefix("  ") && !$0.hasPrefix("dafeiyu_path_ensure()") && $0 != "}" && !$0.hasPrefix("#") }
            .joined(separator: "\n")
        tasks.ask(title, message: L("会修改 \(Paths.display(file)) 里大肥鱼管家托管的那一段（先自动备份），新打开的终端生效。"),
                  detail: next.isEmpty ? L("（删除托管段）") : preview, button: L("写入")) { [weak self] in
            guard let self else { return }
            do {
                let backup = try ManagedEnv.apply(next, file: file, root: root)
                self.managed = next
                self.inform(L("已写入 \(Paths.display(file))，备份在 \(Paths.display(backup))。新打开的终端窗口生效。"))
                self.rescanAndVerify(verify)
            } catch {
                self.fail(L("写入失败：\(error.localizedDescription)"))
            }
        }
    }

    private func rescanAndVerify(_ verify: (@MainActor (LoginEnvironment) -> String?)?) {
        scan(refreshEnv: true)
        guard let verify else { return }
        Task { @MainActor in
            while phase == .scanning { try? await Task.sleep(nanoseconds: 200_000_000) }
            if let env, let problem = verify(env) { fail(problem) }
        }
    }

    /// 体检的“修复”
    func fix(_ f: DoctorFinding) {
        switch f.fix {
        case .managed(.dedupePath)?:
            changeManaged(L("PATH 自动去重"), { $0.dedupePath = true })
        case .managed(.homebrewBeforeSystem)?:
            changeManaged(L("把 Homebrew 挪到系统目录前面"), { $0.homebrewBeforeSystem = true }) { env in
                let brew = "/opt/homebrew/bin"
                guard let bi = env.path.firstIndex(of: brew), let si = env.path.firstIndex(of: "/usr/bin") else { return nil }
                return bi < si ? nil : L("已写入，但新的终端里 Homebrew 仍排在 /usr/bin 后面：可能被 shell 配置文件后面的设置覆盖了。")
            }
        case .managed(.androidHome)?:
            guard let sdk = env.flatMap({ ToolchainScanner(env: $0).androidSDKRoot }) else { return }
            changeManaged(L("设置 ANDROID_HOME"), { $0.androidHome = sdk })
        case .command(let title, let commands, let admin)?:
            let detail = commands.map { $0.map(Shell.quote).joined(separator: " ") }.joined(separator: "\n")
            tasks.ask(title, message: admin ? L("需要管理员密码，会执行：") : L("会执行："), detail: detail, button: L("执行")) { [weak self] in
                guard let self else { return }
                if admin {
                    self.tasks.runAdmin(title, commands: commands, prompt: L("大肥鱼管家要\(title)")) { _ in self.scan(refreshEnv: false) }
                } else if let env = self.env {
                    for c in commands { self.tasks.run(title, argv: c, env: env) { _ in self.scan(refreshEnv: false) } }
                }
            }
        case .trash(let title, let paths)?:
            tasks.ask(title, message: L("这些失效的链接会移到废纸篓（可以恢复）："), detail: paths.map(Paths.display).joined(separator: "\n"),
                      button: L("移到废纸篓"), destructive: true) { [weak self] in
                for p in paths { try? FileManager.default.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil) }
                self?.scan(refreshEnv: false)
            }
        case nil:
            break
        }
    }

    /// 没有开发环境目录时：新建并在 shell 配置文件里 source 它
    func initializeDevRoot() {
        guard let env else { return }
        let root = DevPaths.defaultRoot
        let rcFiles = ManagedEnv.shellRCFiles(shell: env.shell)
        tasks.ask(L("建立开发环境目录"), message: L("会新建 \(Paths.display(root))（放大肥鱼管家安装的 Node、Go 等），并在下面的文件末尾加一行 source（先备份）："),
                  detail: rcFiles.map(Paths.display).joined(separator: "\n"), button: L("建立")) { [weak self] in
            do {
                let changed = try ManagedEnv.initialize(root: root, shell: env.shell)
                self?.inform(L("已建立。改动的文件：\(changed.map(Paths.display).joined(separator: L("、")))。新打开的终端生效。"))
                self?.scan(refreshEnv: true)
            } catch {
                self?.fail(L("建立失败：\(error.localizedDescription)"))
            }
        }
    }

    // MARK: 可安装的版本

    func loadReleases(_ kind: ToolKind) {
        guard !loadingReleases.contains(kind) else { return }
        loadingReleases.insert(kind)
        releaseError = nil
        let mirror = mirror
        let env = env
        Task.detached {
            do {
                switch kind {
                case .node:
                    let r = NodeDist.featured(try await NodeDist.releases(mirror: mirror))
                    await MainActor.run { self.nodeReleases = r }
                case .go:
                    let r = GoDist.featured(try await GoDist.releases(mirror: mirror))
                    await MainActor.run { self.goReleases = r }
                case .python:
                    // 登录环境还没解析出来就先不取（检测完会再来一次），别把“没取到”当成结果记下来
                    guard let env else { break }
                    let r = VersionCommands.uvAvailable(env: env)
                    await MainActor.run { self.pythonVersions = r }
                default:
                    break
                }
            } catch {
                await MainActor.run { self.releaseError = L("取不到版本列表：\(error.localizedDescription)") }
            }
            await MainActor.run { _ = self.loadingReleases.remove(kind) }
        }
    }

    // MARK: 安装 / 切换 / 卸载

    func installNode(_ release: NodeDist.Release, makeDefault: Bool) {
        let root = devRoot, mirror = mirror
        tasks.run(L("安装 Node.js \(release.version)"), detail: L("下载官方发行包 → 校验 SHA-256 → 解压到 \(Paths.display(Paths.join(root, "node", release.version)))")) { log, cancel in
            _ = try await NodeDist.install(release.version, root: root, mirror: mirror, cancel: cancel, log: log)
        } then: { [weak self] ok in
            guard let self, ok else { return }
            if makeDefault { self.setDefaultNode(release.version) } else { self.scan(refreshEnv: false) }
        }
    }

    func installGo(_ release: GoDist.Release, makeDefault: Bool) {
        let root = devRoot, mirror = mirror
        tasks.run(L("安装 Go \(release.number)"), detail: L("下载官方发行包 → 校验 SHA-256 → 解压到 \(Paths.display(Paths.join(root, "go", release.number)))")) { log, cancel in
            _ = try await GoDist.install(release, root: root, mirror: mirror, cancel: cancel, log: log)
        } then: { [weak self] ok in
            guard let self, ok else { return }
            if makeDefault { self.setDefaultGo(release.number) } else { self.scan(refreshEnv: false) }
        }
    }

    func installPython(_ version: String, makeDefault: Bool) {
        guard let env else { return }
        let argv = makeDefault ? VersionCommands.uvInstallDefault(version) : VersionCommands.uvInstall(version)
        tasks.run(L("安装 Python \(version)"), argv: argv, env: env, extraEnv: mirror.toolEnvironment) { [weak self] _ in self?.scan(refreshEnv: false) }
    }

    func installRust(_ toolchain: String) {
        guard let env else { return }
        tasks.run(L("安装 Rust \(toolchain)"), argv: VersionCommands.rustupInstall(toolchain), env: env, extraEnv: mirror.toolEnvironment) { [weak self] _ in
            self?.scan(refreshEnv: false)
        }
    }

    func updateRust() {
        guard let env else { return }
        tasks.run(L("更新 Rust 工具链"), argv: VersionCommands.rustupUpdate, env: env, extraEnv: mirror.toolEnvironment) { [weak self] _ in
            self?.scan(refreshEnv: false)
        }
    }

    func installBrew(_ formula: String) {
        guard let env else { return }
        tasks.run(L("用 Homebrew 安装 \(formula)"), argv: VersionCommands.brewInstall(formula), env: env) { [weak self] _ in self?.scan(refreshEnv: false) }
    }

    func setDefaultNode(_ key: String?) {
        changeManaged(key.map { L("默认使用 Node.js \($0)") } ?? L("不再指定默认 Node.js"), { $0.node = key }) { [devRoot] env in
            guard let key else { return nil }
            let expected = Paths.join(devRoot, "node", key, "bin/node")
            return env.which("node") == expected ? nil
                : L("已写入，但新的终端里 node 仍是 \(env.which("node").map(Paths.display) ?? L("（找不到）"))：可能被 shell 配置文件后面的设置（nvm 等）覆盖了。")
        }
    }

    func setDefaultGo(_ key: String?) {
        changeManaged(key.map { L("默认使用 Go \($0)") } ?? L("不再指定默认 Go"), { $0.go = key }) { [devRoot] env in
            guard let key else { return nil }
            let expected = Paths.join(devRoot, "go", key, "bin/go")
            return env.which("go") == expected ? nil : L("已写入，但新的终端里 go 仍是 \(env.which("go").map(Paths.display) ?? L("（找不到）"))。")
        }
    }

    func setJavaHome(_ path: String?) {
        changeManaged(path.map { L("JAVA_HOME 设为 \(Paths.display($0))") } ?? L("不再托管 JAVA_HOME"), { $0.javaHome = path }) { env in
            guard let path else { return nil }
            return env["JAVA_HOME"] == path ? nil
                : L("已写入，但新的终端里 JAVA_HOME 仍是 \(env["JAVA_HOME"].map(Paths.display) ?? L("空"))：shell 配置文件里后面还有一行 export JAVA_HOME，把它删掉或改成同一个即可。")
        }
    }

    /// 设为默认：Node / Go 写托管配置，Python 用 uv --default，Rust 用 rustup default，Java 设 JAVA_HOME
    func setDefault(_ kind: ToolKind, _ install: ToolInstall) {
        guard let env else { return }
        switch (kind, install.source) {
        case (.node, .dafeiyu): setDefaultNode(install.key)
        case (.go, .dafeiyu): setDefaultGo(install.key)
        case (.java, _): setJavaHome(install.path)
        case (.python, .uv):
            tasks.run(L("默认使用 Python \(install.version)"), argv: VersionCommands.uvInstallDefault(install.version), env: env,
                      extraEnv: mirror.toolEnvironment) { [weak self] _ in self?.scan(refreshEnv: false) }
        case (.rust, .rustup):
            if let name = install.key {
                tasks.run(L("默认使用 Rust \(name)"), argv: VersionCommands.rustupDefault(name), env: env) { [weak self] _ in self?.scan(refreshEnv: false) }
            }
        default:
            break
        }
    }

    func canSetDefault(_ kind: ToolKind, _ install: ToolInstall) -> Bool {
        switch (kind, install.source) {
        case (.node, .dafeiyu), (.go, .dafeiyu), (.python, .uv), (.rust, .rustup): return true
        case (.java, _): return true
        default: return false
        }
    }

    func isDefault(_ kind: ToolKind, _ install: ToolInstall) -> Bool {
        switch kind {
        case .node: return install.source == .dafeiyu && install.key == managed.node
        case .go: return install.source == .dafeiyu && install.key == managed.go
        case .java: return managed.javaHome == install.path
        default: return install.isDefault
        }
    }

    /// 卸载：大肥鱼管家装的 / Android 组件移到废纸篓，uv / rustup / Homebrew 用各自的命令
    func uninstall(_ kind: ToolKind, _ install: ToolInstall) {
        guard let env else { return }
        let size = install.size.map { L("（\(ByteFormat.string($0))）") } ?? ""
        switch install.source {
        case .dafeiyu, .androidSDK:
            tasks.ask(L("删除 \(kind.title) \(install.version)"), message: L("会把这个目录移到废纸篓\(size)，可以恢复："),
                      detail: Paths.display(install.path), button: L("移到废纸篓"), destructive: true) { [weak self] in
                guard let self else { return }
                do {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: install.path), resultingItemURL: nil)
                    if kind == .node, self.managed.node == install.key { self.setDefaultNode(nil) }
                    if kind == .go, self.managed.go == install.key { self.setDefaultGo(nil) }
                    self.inform(L("已移到废纸篓：\(Paths.display(install.path))"))
                } catch {
                    self.fail(L("删除失败：\(error.localizedDescription)"))
                }
                self.scan(refreshEnv: false)
            }
        case .uv, .rustup, .homebrew:
            guard let key = install.key else { return }
            let argv: [String] = switch install.source {
            case .uv: VersionCommands.uvUninstall(key)
            case .rustup: VersionCommands.rustupUninstall(key)
            default: VersionCommands.brewUninstall(key)
            }
            tasks.ask(L("卸载 \(kind.title) \(install.version)"), message: L("会执行下面的命令\(size)："), detail: argv.map(Shell.quote).joined(separator: " "),
                      button: L("卸载"), destructive: true) { [weak self] in
                self?.tasks.run(L("卸载 \(kind.title) \(install.version)"), argv: argv, env: env) { _ in self?.scan(refreshEnv: false) }
            }
        default:
            break
        }
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// 用默认编辑器打开 env.sh
    func openEnvFile() {
        NSWorkspace.shared.open(URL(fileURLWithPath: envFile))
    }
}
