import CoreGraphics
import Foundation
import PomeloCore

// 新增的命令（显示器亮度、开发环境……）。main.swift 先交给这里处理，不认识的命令再走原来的分支。

enum ExtraCommands {
    static let usage = L("""

      env                    开发环境：各语言当前版本、已装版本、来源、占用
      doctor                 开发环境体检：PATH、Homebrew 顺序、被挡住的命令、JDK、Android……
      repos [路径…]          项目（git 仓库）：分支、改动、技术栈、版本声明（默认 设置里的项目目录 / 主目录）
      extensions             编辑器扩展（VS Code、Cursor……）、Homebrew、全局包、各 AI 工具的 MCP 服务器
      ports                  正在监听的端口：进程、命令行、工作目录、对应的容器
      services               Homebrew 服务、容器、后台任务（LaunchAgents）
      mcp                    MCP 服务器（stdio）：让 Claude Code、Cursor 等 AI 工具只读地查询开发环境、项目、端口、服务、磁盘，
                             以及列任务、记进展、读写笔记（只改大肥鱼管家自己的任务看板和笔记，不能删）
      display                显示器列表：调节方式、亮度、对比度
      brightness [值] [显示器]  查看 / 设置亮度：60 设为 60%，+10 / -10 相对调节；显示器可写名字的一部分或编号（默认全部）
      ai                     AI 用量：订阅额度还剩多少（Codex、Claude Code……）、什么时候重置，今天 / 7 天 / 30 天的 token 消耗
      statusline [-- 命令]   Claude Code 的状态栏命令：把订阅额度存给大肥鱼管家，显示一行状态；-- 后面接原来的状态栏命令
      agents                 编程智能体：Claude Code、Codex 等命令行的版本和登录状态，以及正在进行的会话
                             （会话要先在 设置 › 开发 › 智能体状态提醒 里打开）
      hook <claude|codex>    智能体的钩子命令：由 Claude Code / Codex 调用，记下会话的状态，不用手动运行
      terminals              “终端”页的终端（大肥鱼管家自己的 tmux 服务器）：目录、在跑什么、里面的智能体在不在等你（不显示画面内容）
      speedtest [disk|net] [--size 256m|1g|4g] [--path 目录] [--server nearby|apple]
                             测速：磁盘的顺序和 4K 随机读写（默认启动盘、1 GB，测完删除测试文件）；
                             网络的下载、上传和响应能力（macOS 自带的 networkQuality，约 20 秒）。不写 disk / net 就都测。
                             网络默认连就近节点（上传仍交给苹果分配的节点），--server apple 全部连苹果分配的节点
    """) + "\n" + AudioCommand.usage + "\n" + StartupCommand.usage + "\n" + SysInfoCommand.usage + "\n" + TasksCommand.usage
        + "\n" + NotesCommand.usage + "\n" + WorktreeCommand.usage + "\n" + FansCommand.usage

    /// 处理了返回 true
    static func handle(_ cmd: String, _ args: [String], json: Bool) -> Bool {
        switch cmd {
        case "env":
            devEnv(json: json)
        case "doctor":
            doctor(json: json)
        case "repos":
            repos(roots: args.count > 2 ? args.dropFirst(2).map(Paths.expand) : nil, json: json)
        case "extensions", "ext":
            extensions(json: json)
        case "ports":
            ports(json: json)
        case "services":
            services(json: json)
        case "display", "displays":
            display(json: json)
        case "brightness":
            brightness(args: Array(args.dropFirst(2)), json: json)
        case "ai", "usage":
            ai(json: json)
        case "statusline":
            statusLine(args: Array(CommandLine.arguments.dropFirst(2)))
        case "agents", "agent":
            agents(json: json)
        case "terminals", "terminal":
            terminals(json: json)
        case "speedtest", "speed":
            speedTest(args: Array(args.dropFirst(2)), json: json)
        case "tasks", "task", "todo":
            TasksCommand.run(Array(args.dropFirst(2)), json: json)
        case "notes", "note":
            NotesCommand.run(Array(args.dropFirst(2)), json: json)
        case "worktree", "worktrees", "wt":
            WorktreeCommand.run(Array(args.dropFirst(2)), json: json)
        case "sysinfo", "info":
            SysInfoCommand.run(Array(args.dropFirst(2)), json: json)
        case "startup", "login-items":
            StartupCommand.run(Array(args.dropFirst(2)), json: json)
        case "audio", "sound":
            AudioCommand.run(Array(args.dropFirst(2)), json: json)
        case "fans", "fan":
            FansCommand.run(json: json)
        default:
            return false
        }
        return true
    }

    // MARK: 开发环境

    struct EnvJSON: Encodable {
        let schema = JSONOut.schema
        let shell: String
        let shellStartup: Double
        let devtoolsHome: String?
        let path: [String]
        let toolchains: [Toolchain]
        /// 编程智能体的命令行：版本、登录状态
        let codingAgents: [CodingAgentCLI]
    }

    static func devEnv(json: Bool) {
        let env = LoginEnvironment.current()
        var list: [Toolchain] = [], agents: [CodingAgentCLI] = []
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) { list = ToolchainScanner(env: env).scan() }
        DispatchQueue.global(qos: .userInitiated).async(group: group) { agents = CodingAgents.scan(env: env) }
        group.wait()
        if json {
            JSONOut.emit(EnvJSON(shell: env.shell, shellStartup: env.startupTime, devtoolsHome: env.devtoolsHome,
                                 path: env.path, toolchains: list, codingAgents: agents))
            return
        }
        defer { printCodingAgents(agents) }
        print(L("shell \(env.shell)（启动 \(Int(env.startupTime * 1000)) ms）  开发环境目录 \(env.devtoolsHome.map(Paths.display) ?? L("未设置"))"))
        if let e = env.error { print("⚠️ \(e)") }
        for t in list where t.isInstalled {
            print(L("\n== \(t.kind.title)  当前 \(t.activeVersion ?? "—")  \(t.activePath.map(Paths.display) ?? "")"))
            for d in t.details { print(L("   \(d.title)：\(d.value)")) }
            for i in t.installs {
                let flags = [i.isActive ? L("当前") : nil, i.isDefault ? L("默认") : nil, i.removable ? L("可管理") : nil, i.note].compactMap { $0 }
                print("   \(i.isActive ? "●" : "○") \(pad(i.version, 18)) \(pad(i.source.title, 10)) \(pad(i.size.map(ByteFormat.string) ?? "", 9)) \(Paths.display(i.path))  \(flags.joined(separator: " · "))")
            }
        }
    }

    struct DoctorJSON: Encodable {
        let schema = JSONOut.schema
        let findings: [DoctorFinding]
    }

    static func doctor(json: Bool) {
        let env = LoginEnvironment.current()
        let list = Doctor.run(env: env, toolchains: ToolchainScanner(env: env).scan(sizes: false))
        if json {
            JSONOut.emit(DoctorJSON(findings: list))
            return
        }
        let marks: [DoctorFinding.Severity: String] = [.ok: "✓", .info: "·", .warning: "!", .problem: "✗"]
        for f in list {
            print("\(marks[f.severity] ?? "") [\(f.severity.title)] \(f.title)")
            print("    \(f.detail)")
            for i in f.items.prefix(12) { print("      - \(i)") }
            if f.items.count > 12 { print(L("      … 还有 \(f.items.count - 12) 项")) }
            switch f.fix {
            case .managed(let o)?: print(L("    修复：在托管的 env.sh 里打开 \(o.rawValue)"))
            case .command(let title, let cmds, let admin)?:
                print(L("    修复：\(title)\(admin ? L("（需要管理员密码）") : "")"))
                for c in cmds { print("      $ \(c.map(Shell.quote).joined(separator: " "))") }
            case .trash(let title, let paths)?: print(L("    修复：\(title)（\(paths.count) 个）"))
            case nil: break
            }
        }
    }

    // MARK: 编程智能体

    static func printCodingAgents(_ agents: [CodingAgentCLI]) {
        print(L("\n== 编程智能体"))
        for a in agents {
            guard let path = a.path else {
                print(L("   ○ \(pad(a.name, 14)) 没有安装  \(a.installCommand.map { "$ \($0)" } ?? a.installNote ?? "")"))
                continue
            }
            let auth: String
            switch a.auth {
            case .signedIn: auth = L("已登录") + (a.authDetail.map { " · \($0)" } ?? "")
            case .signedOut: auth = L("未登录")
            case .unknown: auth = L("登录状态未知")
            case .unsupported: auth = ""
            }
            print("   ● \(pad(a.name, 14)) \(pad(a.version ?? "?", 20)) \(pad(auth, 22)) \(Paths.display(path))")
        }
    }

    static func terminals(json: Bool) {
        let list = TerminalList.load(environment: LoginEnvironment.current())
        if json {
            struct J: Encodable {
                let schema = JSONOut.schema
                let list: TerminalsListJSON
                func encode(to encoder: Encoder) throws {
                    try list.encode(to: encoder)
                    var c = encoder.container(keyedBy: K.self)
                    try c.encode(schema, forKey: .schema)
                }
                enum K: String, CodingKey { case schema }
            }
            JSONOut.emit(J(list: list))
            return
        }
        guard list.tmuxInstalled else {
            print(L("没有找到 tmux：先运行 brew install tmux（“终端”页用 tmux 跑终端）"))
            return
        }
        if list.terminals.isEmpty {
            print(L("还没有终端：在大肥鱼管家的“终端”页里新建（dafeiyu://terminals）"))
            return
        }
        print(L("== 终端（tmux -L \(TmuxServer.defaultSocketName)）"))
        for t in list.terminals {
            let state = t.agentStatus.flatMap(AgentStatus.init(rawValue:))?.title ?? (t.exited == true ? L("已退出") : (t.running ? t.command : ""))
            print("   \(pad(t.pane, 5)) \(pad(t.title, 28)) \(pad(state, 10)) \(Paths.display(t.path))  · \(t.session)")
            if let w = t.waitingFor { print("         \(AgentHookInput.clip(w, 100) ?? "")") }
        }
        print(L("\n在 iTerm 里接上：tmux -L \(TmuxServer.defaultSocketName) attach -t <会话>"))
    }

    static func agents(json: Bool) {
        let env = LoginEnvironment.current()
        let clis = CodingAgents.scan(env: env, refreshAuth: true)
        let table = AgentSessionTable.load()
        if json {
            struct Session: Encodable {
                let agent: String
                let sessionID: String
                let cwd: String?
                let status: String
                let since: Date
                let updated: Date
                let preview: String?
                let app: String?
            }
            struct J: Encodable {
                let schema = JSONOut.schema
                let codingAgents: [CodingAgentCLI]
                let sessions: [Session]
            }
            JSONOut.emit(J(codingAgents: clis, sessions: table.sorted.map {
                Session(agent: $0.agent.rawValue, sessionID: $0.sessionID, cwd: $0.cwd, status: $0.status.rawValue,
                        since: $0.since, updated: $0.updated, preview: $0.preview, app: $0.appName)
            }))
            return
        }
        printCodingAgents(clis)
        print(L("\n== 会话"))
        let sessions = table.sorted
        if sessions.isEmpty {
            print("   " + L("没有正在进行的会话（要先在 设置 › 开发 › 智能体状态提醒 里打开 Claude Code / Codex 的钩子）"))
        }
        for s in sessions {
            let project = AgentSessionText.project(cwd: s.cwd)
            print("   \(pad(s.agent.title, 12)) \(pad(s.status.title, 8)) \(pad(project, 24)) \(DateText.relative(s.updated))"
                  + (s.appName.map { "  · \($0)" } ?? ""))
            if let p = s.preview { print("      \(AgentHookInput.clip(p, 100) ?? "")") }
        }
    }

    // MARK: 扩展与包

    struct ExtensionsJSON: Encodable {
        let schema = JSONOut.schema
        let editors: EditorExtensionsScan
        let homebrew: BrewScan
        let globalPackages: [GlobalPackage]
        let mcpServers: [MCPServerEntry]
    }

    static func extensions(json: Bool) {
        let env = LoginEnvironment.current()
        var editors = EditorExtensionsScan(), brew = BrewScan(available: false), globals: [GlobalPackage] = []
        let group = DispatchGroup()
        let q = DispatchQueue.global(qos: .userInitiated)
        q.async(group: group) { editors = EditorExtensions.scan(env: env) }
        q.async(group: group) { brew = Homebrew.scan(env: env) }
        q.async(group: group) { globals = GlobalPackages.scan(env: env) }
        group.wait()
        var mcp = MCPConfigs.scan()
        if json {
            for i in mcp.indices { mcp[i].rawJSON = nil }   // 原始配置里可能有密钥
            JSONOut.emit(ExtensionsJSON(editors: editors, homebrew: brew, globalPackages: globals, mcpServers: mcp))
            return
        }
        print(L("== 编辑器扩展"))
        for e in editors.editors {
            let list = editors.extensions.filter { $0.editor == e.id }
            let size = list.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
            print(L("  \(pad(e.name, 12)) \(list.count) 个扩展  \(ByteFormat.string(size))  命令行 \(e.cli.map(Paths.display) ?? L("未找到"))"))
        }
        for (id, list) in editors.byIdentifier.sorted(by: { $0.key < $1.key }) {
            let first = list[0]
            print("    \(pad(first.displayName, 34)) \(pad(first.version, 12)) \(list.map(\.editor).sorted().joined(separator: ","))  \(id)")
        }
        let leftover = editors.leftovers.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        if !editors.leftovers.isEmpty { print(L("  旧版本残留 \(editors.leftovers.count) 个，\(ByteFormat.string(leftover))")) }
        print(L("\n== Homebrew  \(brew.packages.count) 个（\(brew.packages.filter { $0.isCask }.count) 个 cask），\(brew.outdatedCount) 个可以升级"))
        for p in brew.packages where p.outdated { print("    ↑ \(p.name) \(p.version) → \(p.latest ?? "?")") }
        let leaves = brew.packages.filter { !$0.isCask && $0.onRequest && $0.dependents.isEmpty }.map(\.name)
        print(L("  自己装的（没被依赖）：\(leaves.joined(separator: " "))"))
        if let e = brew.error { print("  ⚠️ \(e)") }
        print(L("\n== 全局包"))
        for p in globals { print("  \(pad(p.manager, 7)) \(pad(p.name, 28)) \(p.version ?? "")  \(p.binaries.joined(separator: " "))") }
        print(L("\n== MCP 服务器"))
        for m in mcp {
            print("  \(pad(m.client, 15)) \(pad(m.name, 18)) \(pad(m.transport, 6)) \(m.scope == "用户" ? "" : "[\(Paths.display(m.scope))] ")\(m.summary)\(m.envKeys.isEmpty ? "" : "  env: \(m.envKeys.joined(separator: ","))")")
        }
    }

    // MARK: 项目

    static func repos(roots: [String]?, json: Bool) {
        let env = LoginEnvironment.current()
        let saved = UserDefaults(suiteName: Brand.bundleID)?.stringArray(forKey: "projectRoots")
        let list = Repos.find(roots: roots ?? saved ?? [Paths.home], cancel: CancelToken())
        let statuses = Repos.statuses(list.map(\.path), env: env)
        if json {
            struct Item: Encodable { let repo: RepoInfo; let status: RepoStatus? }
            struct J: Encodable { let schema = JSONOut.schema; let repos: [Item] }
            JSONOut.emit(J(repos: list.map { Item(repo: $0, status: statuses[$0.path]) }))
            return
        }
        for r in list {
            let s = statuses[r.path]
            var flags: [String] = []
            if let s {
                if s.changed + s.untracked > 0 { flags.append("✱\(s.changed + s.untracked)") }
                if s.ahead > 0 { flags.append("↑\(s.ahead)") }
                if s.behind > 0 { flags.append("↓\(s.behind)") }
            }
            print("  \(pad(r.name, 26)) \(pad(r.branch ?? r.detachedHead.map { "@" + $0 } ?? "?", 18)) \(pad(flags.joined(separator: " "), 12)) \(pad(r.stacks.joined(separator: ","), 14)) \(DateText.relative(r.lastActivity))  \(Paths.display(r.path))")
        }
        print(L("\(list.count) 个仓库"))
    }

    // MARK: 端口与服务

    static func ports(json: Bool) {
        var list = Ports.listening()
        let containers = Containers.scan(env: LoginEnvironment.current())
        for c in containers.containers {
            for port in c.hostPorts {
                for i in list.indices where list[i].port == port { list[i].container = c.name }
            }
        }
        if json {
            struct J: Encodable { let schema = JSONOut.schema; let ports: [ListeningPort] }
            JSONOut.emit(J(ports: list))
            return
        }
        for p in list {
            let where_ = p.container.map { L("容器 \($0)") } ?? p.cwd.map(Paths.display) ?? ""
            print("  \(pad(String(p.port), 6)) \(pad(p.isLocalOnly ? L("本机") : L("所有网卡"), 8)) \(pad(p.process, 18)) pid \(pad(String(p.pid), 7)) \(p.isProtected ? L("[系统] ") : "")\(where_)")
            if let c = p.command { print("         \(c.prefix(140))") }
        }
    }

    static func services(json: Bool) {
        let env = LoginEnvironment.current()
        let brew = BrewServices.list(env: env) ?? []
        let containers = Containers.scan(env: env)
        let agents = LaunchAgents.scan()
        if json {
            struct J: Encodable {
                let schema = JSONOut.schema
                let brewServices: [BrewService]
                let containers: ContainersScan
                let launchAgents: [LaunchAgent]
            }
            JSONOut.emit(J(brewServices: brew, containers: containers, launchAgents: agents))
            return
        }
        print(L("== Homebrew 服务"))
        for s in brew { print("  \(pad(s.name, 20)) \(s.status)") }
        print(L("\n== 容器"))
        for e in containers.engines { print(L("  引擎 \(e.name)：\(e.running ? L("运行中") : L("已停止"))  \(e.detail ?? "")")) }
        if let e = containers.error { print("  ⚠️ \(e)") }
        for c in containers.containers {
            print("  \(c.isRunning ? "●" : "○") \(pad(c.name, 36)) \(pad(c.image, 24)) \(c.status)  \(c.project.map { "[\($0)]" } ?? "")  \(c.ports)")
        }
        print(L("\n== 后台任务（~/Library/LaunchAgents）"))
        for a in agents {
            let state = a.pid.map { L("运行中 pid \($0)") } ?? (a.loaded ? L("已加载") : L("未加载"))
            print("  \(pad(a.label, 44)) \(pad(state, 16)) \(a.isProtected ? L("[受保护] ") : "")\(a.program.map { String($0.prefix(70)) } ?? "")")
        }
    }

    // MARK: 显示器

    struct DisplayJSON: Encodable {
        struct Item: Encodable {
            let id: UInt32
            let name: String
            let main: Bool
            let builtin: Bool
            let resolution: String
            let method: String
            let brightness: Int?
            let contrast: Int?
        }
        let schema = JSONOut.schema
        let ddcAvailable: Bool
        let displays: [Item]
    }

    static func displayItems(_ service: DisplayBrightnessService) -> [DisplayJSON.Item] {
        service.currentDevices.map { d in
            DisplayJSON.Item(id: d.id, name: d.name, main: d.isMain, builtin: d.isBuiltin, resolution: d.resolutionText,
                             method: d.method.rawValue,
                             brightness: service.brightness(of: d.id).map { Int(($0 * 100).rounded()) },
                             contrast: d.supportsContrast ? service.contrast(of: d.id).map { Int(($0 * 100).rounded()) } : nil)
        }
    }

    static func display(json: Bool) {
        let service = DisplayBrightnessService.shared
        service.refresh()
        let items = displayItems(service)
        if json {
            JSONOut.emit(DisplayJSON(ddcAvailable: DisplayBrightnessService.ddcAvailable, displays: items))
            return
        }
        for d in items {
            let b = d.brightness.map { "\($0)%" } ?? L("读不到")
            let c = d.contrast.map { L("  对比度 \($0)%") } ?? ""
            print(L("\(d.main ? "*" : " ") [\(d.id)] \(pad(d.name, 14)) \(pad(BrightnessMethod(rawValue: d.method)?.title ?? d.method, 10)) 亮度 \(b)\(c)  \(d.resolution)"))
        }
    }

    static func brightness(args: [String], json: Bool) {
        let service = DisplayBrightnessService.shared
        let devices = service.refresh()
        guard let value = args.first else {
            display(json: json)
            return
        }
        let relative = value.hasPrefix("+") || value.hasPrefix("-")
        guard let number = Double(value) else {
            if json { JSONOut.fail(L("亮度要写 0–100 的数字，或 +10 / -10")) }
            print(L("亮度要写 0–100 的数字，或 +10 / -10"))
            exit(1)
        }
        var targets = devices
        if args.count > 1 {
            let key = args[1].lowercased()
            targets = devices.filter { String($0.id) == key || $0.name.lowercased().contains(key) }
            guard !targets.isEmpty else {
                if json { JSONOut.fail(L("没有找到显示器：\(args[1])")) }
                print(L("没有找到显示器：\(args[1])"))
                exit(1)
            }
        }
        for d in targets {
            let current = service.brightness(of: d.id) ?? 0.5
            let target = min(100, max(0, relative ? current * 100 + number : number)) / 100
            let after = service.setBrightnessAndWait(target, of: d.id)
            if !json {
                print(L("\(d.name)：\(Int((current * 100).rounded()))% → \(after.map { "\(Int(($0 * 100).rounded()))%" } ?? L("读不到"))"))
            }
        }
        if json { JSONOut.emit(DisplayJSON(ddcAvailable: DisplayBrightnessService.ddcAvailable, displays: displayItems(service))) }
    }

    // MARK: AI 用量

    // MARK: 测速

    static func speedTest(args: [String], json: Bool) {
        let words = Set(args.filter { !$0.hasPrefix("-") }.map { $0.lowercased() })
        let wantDisk = words.isEmpty || words.contains("disk")
        let wantNet = words.isEmpty || words.contains("net") || words.contains("network")
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        var size = DiskSpeedTest.defaultSize
        if let text = value("--size")?.lowercased() {
            let n = Int64(text.dropLast(text.last?.isLetter == true ? 1 : 0)) ?? 0
            size = text.hasSuffix("g") ? n << 30 : n << 20
            guard size >= 16 << 20 && size <= 64 << 30 else { fail(L("测试大小写成 256m、1g 这样，16 MB 到 64 GB 之间")) }
        }
        let tty = isatty(STDOUT_FILENO) != 0 && !json
        struct J: Encodable {
            let schema = JSONOut.schema
            var disk: DiskSpeedResult?
            var network: NetworkSpeedResult?
            var errors: [String] = []
        }
        var out = J()

        if wantDisk {
            var volume = DiskSpeedTest.volumes().first!
            if let raw = value("--path") {
                let path = Paths.expand(raw)
                guard let v = DiskSpeedTest.volume(at: path) else { fail(L("不是文件夹：\(path)")) }
                volume = v
            }
            if !json { print(L("磁盘测速：\(volume.name)，测试文件 \(SpeedText.size(size))（测完删除）")) }
            do {
                let r = try DiskSpeedTest.run(directory: volume.directory, volumeName: volume.name, size: size,
                                              available: volume.free, total: volume.total, progress: { p in
                    guard tty else { return }
                    print("\r  \(p.phase.title) \(SpeedText.disk(p.mbps))\u{1B}[K", terminator: "")
                    fflush(stdout)
                })
                if tty { print("\r\u{1B}[K", terminator: "") }
                out.disk = r
                if !json {
                    print("  " + pad(L("顺序写入"), 18) + SpeedText.disk(r.seqWrite))
                    print("  " + pad(L("顺序读取"), 18) + SpeedText.disk(r.seqRead))
                    print("  " + pad(L("4K 随机写入"), 18) + SpeedText.disk(r.randomWrite) + "  " + L("\(Int(DiskSpeedResult.iops(r.randomWrite)).formatted()) 次/秒"))
                    print("  " + pad(L("4K 随机读取"), 18) + SpeedText.disk(r.randomRead) + "  " + L("\(Int(DiskSpeedResult.iops(r.randomRead)).formatted()) 次/秒"))
                }
            } catch {
                if tty { print("\r\u{1B}[K", terminator: "") }
                let message = (error as? DiskSpeedError)?.message ?? error.localizedDescription
                out.errors.append(message)
                if !json { print("  " + message) }
            }
        }

        if wantNet {
            var server = NetworkSpeedServer.nearby
            if let raw = value("--server") {
                guard let s = NetworkSpeedServer(rawValue: raw.lowercased()) else { fail(L("--server 写 nearby（就近节点）或 apple（苹果分配）")) }
                server = s
            }
            if !json {
                print(server == .nearby && NetworkSpeedTest.supportsNearby
                      ? L("网络测速：下载连就近节点、上传连苹果分配的节点，约 20 秒…")
                      : L("网络测速：连苹果分配的节点，同时测下载和上传，约 20 秒…"))
            }
            do {
                let r = try NetworkSpeedTest.run(server: server)
                out.network = r
                if !json {
                    if r.fellBack == true { print("  " + L("就近节点没测成，这次用的是苹果分配的节点")) }
                    print("  " + pad(L("下载"), 18) + SpeedText.network(r.download) + "  " + r.downloadServerTitle)
                    print("  " + pad(L("上传"), 18) + SpeedText.network(r.upload) + "  " + r.appleEndpointTitle)
                    if let rpm = r.responsiveness {
                        print("  " + pad(L("响应能力"), 18) + "\(NetworkSpeedTest.Grade(rpm: rpm).title) · \(Int(rpm.rounded())) RPM" +
                              (r.loadedLatency.map { L("（忙时延迟 \(Int($0.rounded())) 毫秒）") } ?? ""))
                    }
                    if let ms = r.idleLatency { print("  " + pad(L("空闲延迟"), 18) + L("\(Int(ms.rounded())) 毫秒")) }
                    if let i = r.interfaceTitle { print("  " + pad(L("网络"), 18) + i) }
                }
            } catch {
                let message = (error as? NetworkSpeedError)?.message ?? error.localizedDescription
                out.errors.append(message)
                if !json { print("  " + message) }
            }
        }
        if json { JSONOut.emit(out) }
        if !out.errors.isEmpty { exit(1) }
    }

    private static func pad(_ s: String, _ width: Int) -> String {
        // 中文按两个字符宽
        let w = s.reduce(0) { $0 + ($1.unicodeScalars.first.map { $0.value > 0x2E80 ? 2 : 1 } ?? 1) }
        return s + String(repeating: " ", count: max(1, width - w))
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
        exit(2)
    }

    static func ai(json: Bool) {
        // Antigravity 的额度要问 agy 自己（存的超过 5 分钟才问）
        AIQuota.refreshAgyUsageIfStale()
        let accounts = AIQuota.collect()
        let tokens = AITokenLedger().refresh()
        let prices = AIPricing.table()
        let costs = [tokens.modelsToday, tokens.modelsWeek, tokens.modelsMonth].map { AIPricing.estimate($0, table: prices) }
        if json {
            struct Cost: Encodable {
                let today: Double
                let last7Days: Double
                let last30Days: Double
                let unpricedModels: [String]
                let pricesUpdated = AIPricing.updated
            }
            struct J: Encodable {
                let schema = JSONOut.schema
                let accounts: [AIQuotaAccount]
                let tokens: AITokenSummary
                /// 按 API 标准价折算（美元）
                let apiCostEstimateUSD: Cost
            }
            let round = { (v: Double) in (v * 100).rounded() / 100 }
            JSONOut.emit(J(accounts: accounts, tokens: tokens, apiCostEstimateUSD: Cost(
                today: round(costs[0].total), last7Days: round(costs[1].total), last30Days: round(costs[2].total),
                unpricedModels: Array(Set(costs[2].unpriced)).sorted())))
            return
        }
        print(L("订阅余量"))
        if accounts.isEmpty {
            print("  " + L("没有读到。Codex 用过一次就会有；Claude Code 要把状态栏命令设成 dafeiyu statusline。"))
        }
        let now = Date()
        for a in accounts {
            let plan = a.plan.map { a.name.lowercased().contains($0.lowercased()) ? "" : " (\($0))" } ?? ""
            print("  \(a.name)\(plan)  · \(AIQuota.ageText(a.sampledAt, now: now))")
            for w in a.windows {
                var line = "    \(pad(AIQuota.windowTitle(w.minutes) + (w.model.map { " · \($0)" } ?? ""), 18)) "
                line += L("剩 \(Int(w.remainingPercent.rounded()))%") + "  " + AIQuota.resetText(w.resetsAt, now: now)
                if let pace = AIQuota.pace(w, now: now), pace.state == .ahead { line += "  " + L("用得偏快") }
                if let at = AIQuota.projectedExhaustion(w, now: now) {
                    line += "  " + L("照现在的速度，约 \(AIQuota.durationText(at.timeIntervalSince(now)))后用完（重置之前）")
                }
                print(line)
            }
        }
        print("")
        // Antigravity 只在找到过它的记录时列出来
        let listed = tokens.listedTools
        print(L("Token 消耗") + "  (" + listed.map(\.title).joined(separator: " / ") + ")")
        for (title, split) in [(L("今天"), tokens.today), (L("近 7 天"), tokens.week), (L("近 30 天"), tokens.month)] {
            let t = split.total
            let perTool = listed.map { "\($0 == .claude ? "Claude" : $0.title) \(pad(TokenFormat.short(split[$0].total), 10))" }
                .joined(separator: " ")
            print("  \(pad(title, 10)) \(pad(TokenFormat.short(t.total), 12)) \(perTool) "
                  + L("输出 \(TokenFormat.short(t.output)) · 缓存读 \(TokenFormat.short(t.cacheRead))"))
        }
        print("  " + L("按 API 标准价折算：今天 \(CostFormat.usd(costs[0].total)) · 近 7 天 \(CostFormat.usd(costs[1].total)) · 近 30 天 \(CostFormat.usd(costs[2].total))"))
        let unpriced = Array(Set(costs[2].unpriced)).sorted()
        if !unpriced.isEmpty {
            print("  " + L("没有价格、没算进去的模型：\(unpriced.joined(separator: ", "))"))
        }
        let top = tokens.modelsWeek.prefix(6)
        if !top.isEmpty {
            print("")
            print(L("近 7 天按模型"))
            for r in top {
                print("  \(pad(TokenFormat.modelName(r.model, tool: r.tool), 22)) \(pad(TokenFormat.short(r.counts.total), 12)) "
                      + pad(costs[1].byModel[r.id].map(CostFormat.usd) ?? "—", 10) + L("\(TokenFormat.grouped(r.counts.requests)) 次"))
            }
        }
        let projects = tokens.projectsWeek.prefix(8)
        if !projects.isEmpty {
            print("")
            print(L("近 7 天按项目"))
            for p in projects {
                let name = p.path.isEmpty ? L("（没读到项目目录）") : Paths.display(p.path)
                print("  \(pad(name, 40)) \(pad(TokenFormat.short(p.total), 12)) " + p.costText)
            }
        }
        print("")
        print(L("费用按官方 API 标准价（价格表 \(AIPricing.updated)）折算，订阅用户实际不按这个付费；缓存写入按 5 分钟缓存价。可以在 \(Paths.display(AIPricing.overridesPath)) 里补充或修改价格。"))
    }

    /// Claude Code 的状态栏命令：stdin 是状态栏输入（JSON）。存下 rate_limits，再输出一行；
    /// `statusline -- 原来的命令` 时把同样的输入交给原来的命令，输出它的结果
    static func statusLine(args: [String]) {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        var name: String?
        if let i = args.firstIndex(of: "--name"), i + 1 < args.count { name = args[i + 1] }
        ClaudeStatusLine.save(input, name: name)
        if let dash = args.firstIndex(of: "--"), dash + 1 < args.count {
            let command = args[(dash + 1)...].joined(separator: " ")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", command]
            let stdin = Pipe()
            p.standardInput = stdin
            do {
                try p.run()
                stdin.fileHandleForWriting.write(input)
                try? stdin.fileHandleForWriting.close()
                p.waitUntilExit()
                exit(p.terminationStatus)
            } catch {
                print(ClaudeStatusLine.line(input))
                return
            }
        }
        print(ClaudeStatusLine.line(input))
    }
}
