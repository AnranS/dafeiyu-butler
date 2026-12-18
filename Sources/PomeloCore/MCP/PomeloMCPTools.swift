import Foundation

/// 和 App 共用的设置（CLI 从 App 的偏好设置里读）
public struct PomeloMCPSettings: Sendable {
    public var projectRoots: [String]
    public var ignoredPaths: [String]
    /// 任务看板的文件（默认 Application Support 里那份；环境变量 DAFEIYU_TASKS_FILE 可以换）
    public var tasksFile: String
    /// 笔记的文件夹（默认 Application Support 里那个；环境变量 DAFEIYU_NOTES_DIR 可以换）
    public var notesDirectory: String
    /// 新建的 worktree 放在哪（默认 ~/worktrees，设置 › 开发 里可以改）
    public var worktreeRoot: String
    /// 跑 git 用的登录环境（nil = 解析用户的登录 shell；测试里换成隔离的）
    public var environment: LoginEnvironment?
    /// 终端页的 tmux 服务器（tmux -L 的名字；测试里换成一次性的）
    public var tmuxSocket: String = TmuxServer.defaultSocketName

    public init(projectRoots: [String], ignoredPaths: [String] = [], tasksFile: String = TaskStore.defaultPath,
                notesDirectory: String = NoteStore.defaultDirectory, worktreeRoot: String = Worktrees.defaultRoot,
                environment: LoginEnvironment? = nil) {
        self.projectRoots = projectRoots
        self.ignoredPaths = ignoredPaths
        self.tasksFile = tasksFile
        self.notesDirectory = notesDirectory
        self.worktreeRoot = worktreeRoot
        self.environment = environment
    }
}

/// 大肥鱼管家给 AI 工具（Claude Code、Cursor、Codex……）用的 MCP 服务器：查询本机的开发环境（只读），
/// 用户自己的任务看板（列任务、该做什么、新建、更新、记进展、完成；不能删），
/// 以及用户自己的笔记（列、搜、读，新建、追加、改写、数据库加一行；不能删，改写正文前留旧版本）。
public enum PomeloMCP {
    // l10n:keep 下面是英文，只带中文名
    public static let instructions = """
    Dafeiyu (大肥鱼管家) is a macOS utility that knows this Mac's developer environment and keeps the user's personal task board \
    and notes. All tools are read-only (they inspect; they never install, delete, stop or change anything) except the task tools \
    create_task, update_task, log_progress and complete_task, which only change the user's own Dafeiyu task board, the note \
    tools create_note, append_to_note, update_note and add_database_row, which only change the user's own Dafeiyu notes (no task \
    or note can be deleted over MCP), and the git worktree tools create_worktree and remove_worktree described below. Prefer the read-only tools over guessing or running many shell commands: \
    dev_environment (which Node/Python/Go/Rust/Java/... versions are installed and which one the user's login shell actually uses), \
    dev_doctor (PATH and toolchain problems, with exact fix commands), list_projects / project_details (the user's git repositories, \
    declared tool versions, running dev servers, build artifacts), listening_ports (what is using a port), dev_services \
    (Homebrew services, Docker/colima containers, LaunchAgents), installed_packages (editor extensions, Homebrew, global packages, \
    MCP servers of other AI tools), disk_overview (free space and what can be safely cleaned), system_status (CPU, memory, \
    temperatures, top processes), ai_usage (how much of the user's AI coding subscriptions is left and their token consumption). Secrets are masked in command lines and MCP configs. To change something (install or switch \
    versions, fix PATH, clean files, stop processes) suggest the command to the user, or point them to the Dafeiyu app, which \
    shows exactly what will run and asks for confirmation. Task board: when the user asks what to do next, call task_agenda; \
    list_tasks / get_task to look tasks up; create_task when the user asks you to remember or plan something; while you work \
    on a task, call log_progress after each meaningful step (it can tick checklist items and set a percentage) and \
    complete_task when it is finished. The user sees every task change live in the Dafeiyu app, marked as made by an AI tool. \
    Notes are the user's Notion-like pages and databases, stored as Markdown files on this Mac: search_notes or list_notes to \
    find a note, get_note to read it as Markdown (for a database: its columns and rows); append_to_note to add to a page, \
    create_note for a new page, update_note to rename or rewrite one (the previous version is kept in its history), \
    add_database_row to add a row to a database. The user sees note changes live in the Dafeiyu app. \
    Git worktrees: list_worktrees shows the worktrees of a repository (or of all the user's repositories) with their branch, \
    base branch, ahead/behind, uncommitted changes and whether they are merged (including rebase and squash merges); \
    create_worktree makes a new branch and worktree in the user's standard worktree folder and returns its path; \
    remove_worktree removes a worktree only when it is clean and merged (it refuses otherwise and never forces; the branch \
    is deleted only when merged and never for main/master/default branches). create_worktree and remove_worktree are the only \
    tools that change anything outside Dafeiyu's own data, and they only touch git worktrees. \
    Terminals: list_terminals shows the terminals on Dafeiyu's Terminals page (its own tmux server): folder, running command, and \
    whether a Claude Code / Codex session in them is waiting for the user — metadata only, never screen contents.
    """

    public static func server(version: String, settings: @escaping @Sendable () -> PomeloMCPSettings) -> MCPServer {
        MCPServer(name: Brand.mcpServerName, title: "Dafeiyu (大肥鱼管家)", version: version, instructions: instructions, tools: tools(settings: settings))  // l10n:keep
    }

    /// 顺序固定（规范建议 tools/list 的结果稳定，方便客户端缓存）
    public static func tools(settings: @escaping @Sendable () -> PomeloMCPSettings) -> [MCPTool] {
        [devEnvironment, devDoctor, listProjects(settings), projectDetails, listeningPorts, devServices, installedPackages,
         diskOverview(settings), systemStatus, aiUsage]
            // 任务看板的工具排在后面（加在后面，前面的顺序不变）
            + taskTools(store: { TaskStore(path: settings().tasksFile) })
            // 笔记的工具接在任务后面
            + noteTools(store: { NoteStore(directory: settings().notesDirectory) })
            // worktree 的工具接在后面
            + worktreeTools(settings)
            // 终端的工具接在最后
            + terminalTools(settings)
    }

    // MARK: - dev_environment

    static let languageAliases: [String: ToolKind] = [
        "nodejs": .node, "node.js": .node, "js": .node, "npm": .node, "python3": .python, "py": .python, "pip": .python,
        "cargo": .rust, "rustc": .rust, "golang": .go, "jdk": .java, "jvm": .java, ".net": .dotnet, "csharp": .dotnet,
        "c#": .dotnet, "gem": .ruby, "xcode": .swift, "android-sdk": .android, "adb": .android,
    ]

    static func toolKind(_ s: String) -> ToolKind? {
        let k = s.lowercased()
        return ToolKind(rawValue: k) ?? languageAliases[k]
    }

    struct InstallOut: Encodable {
        let version: String
        let source: String
        let path: String
        let active: Bool?
        let isDefault: Bool?
        let size: String?
        let note: String?
    }

    struct ToolchainOut: Encodable {
        let language: String
        let name: String
        let activeVersion: String?
        let activePath: String?
        let installs: [InstallOut]
        let details: [String: String]?
    }

    struct EnvOut: Encodable {
        let shell: String
        let shellStartupMs: Int
        let devtoolsHome: String?
        let path: [String]
        let shellError: String?
        let toolchains: [ToolchainOut]
        let notInstalled: [String]
        /// 编程智能体的命令行（只在没指定 language 时给）
        var codingAgents: [CodingAgentOut]?
    }

    struct CodingAgentOut: Encodable {
        let name: String
        let command: String
        let path: String?
        let version: String?
        /// true / false；nil = 这个工具没有只读的登录状态命令，或者没看懂
        let signedIn: Bool?
        let signInMethod: String?
        let installCommand: String?
    }

    static let devEnvironment = MCPTool(
        name: "dev_environment", title: L("开发环境"),
        description: """
        Developer toolchains on this Mac as the user's login shell resolves them (same PATH as their terminal): for Node.js, \
        Python, Rust, Go, Java, .NET, Ruby, Deno, Bun, Swift/Xcode and the Android SDK — the active version and path, every \
        installed version with its source (Homebrew, uv, rustup, nvm, fnm, pyenv, SDKMAN, system, dafeiyu, ...), plus the \
        shell, PATH and DEVTOOLS_HOME. Without `language` it also lists the AI coding agent CLIs on PATH (Claude Code, Codex, \
        Antigravity, Gemini CLI, Cursor Agent, OpenCode, Kimi) with their version and whether they are signed in (from each \
        tool's own read-only status command; no credentials are read). Use it before suggesting install/upgrade commands or \
        when a command resolves to an unexpected version.
        """,
        inputSchema: MCPSchema.object([
            "language": MCPSchema.string("Only this toolchain: node, python, rust, go, java, dotnet, ruby, deno, bun, swift or android (aliases such as nodejs, golang, jdk also work)."),
            "include_sizes": MCPSchema.boolean("Also measure the disk usage of each installation (slower). Default false."),
        ])
    ) { args in
        var kinds = ToolKind.allCases
        if let l = args.string("language") {
            guard let k = toolKind(l) else {
                throw MCPToolError("Unknown language '\(l)'. Use one of: \(ToolKind.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            kinds = [k]
        }
        let env = LoginEnvironment.current()
        let allLanguages = args.string("language") == nil
        var list: [Toolchain] = [], agents: [CodingAgentCLI] = []
        let group = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            list = ToolchainScanner(env: env).scan(kinds: kinds, sizes: args.bool("include_sizes") ?? false)
        }
        if allLanguages { DispatchQueue.global(qos: .userInitiated).async(group: group) { agents = CodingAgents.scan(env: env) } }
        group.wait()
        let installed = list.filter(\.isInstalled)
        var out = EnvOut(
            shell: env.shell, shellStartupMs: Int(env.startupTime * 1000), devtoolsHome: env.devtoolsHome, path: env.path,
            shellError: env.error,
            toolchains: installed.map { t in
                ToolchainOut(language: t.kind.rawValue, name: t.kind.title, activeVersion: t.activeVersion, activePath: t.activePath,
                             installs: t.installs.map { i in
                                 InstallOut(version: i.version, source: i.source.rawValue, path: i.path, active: i.isActive ? true : nil,
                                            isDefault: i.isDefault ? true : nil, size: i.size.map(ByteFormat.string), note: i.note)
                             },
                             details: t.details.isEmpty ? nil : Dictionary(t.details.map { ($0.title, $0.value) }, uniquingKeysWith: { a, _ in a }))
            },
            notInstalled: list.filter { !$0.isInstalled }.map(\.kind.rawValue))
        if allLanguages {
            out.codingAgents = agents.map { a in
                CodingAgentOut(name: a.name, command: a.command, path: a.path, version: a.version,
                               signedIn: a.auth == .signedIn ? true : a.auth == .signedOut ? false : nil,
                               signInMethod: a.authDetail, installCommand: a.isInstalled ? nil : a.installCommand)
            }
        }
        return try .json(out)
    }

    // MARK: - dev_doctor

    struct FixOut: Encodable {
        let action: String
        let commands: [String]?
        let requiresAdmin: Bool?
        let paths: [String]?
    }

    struct FindingOut: Encodable {
        let severity: String
        let title: String
        let detail: String
        let items: [String]?
        let fix: FixOut?
    }

    struct DoctorOut: Encodable {
        let problems: Int
        let warnings: Int
        let findings: [FindingOut]
    }

    static let severityNames = ["ok", "info", "warning", "problem"]

    static let devDoctor = MCPTool(
        name: "dev_doctor", title: L("开发环境体检"),
        description: """
        Health check of the developer environment: shell startup time, duplicate or missing PATH entries, Homebrew shadowed by \
        /usr/bin (so python3/pip3 resolve to old system versions), commands installed several times, pip3 not matching python3, \
        JAVA_HOME vs java, JDKs that /usr/libexec/java_home cannot find, missing ANDROID_HOME, missing Command Line Tools, \
        broken command links, git identity. Each finding has a severity and, when Dafeiyu knows one, the exact fix. Read-only.
        """,
        inputSchema: MCPSchema.object([
            "only_issues": MCPSchema.boolean("Only warnings and problems (skip ok/info findings). Default false."),
        ])
    ) { args in
        let env = LoginEnvironment.current()
        var findings = Doctor.run(env: env, toolchains: ToolchainScanner(env: env).scan(sizes: false))
        if args.bool("only_issues") == true { findings = findings.filter { $0.severity >= .warning } }
        let envFile = DevPaths.envFile(env)
        return try .json(DoctorOut(
            problems: findings.filter { $0.severity == .problem }.count,
            warnings: findings.filter { $0.severity == .warning }.count,
            findings: findings.map { f in
                var fix: FixOut?
                switch f.fix {
                case .managed(let option)?:
                    fix = FixOut(action: L("Dafeiyu can enable '\(option.rawValue)' in the block it manages in \(Paths.display(envFile)) (Dafeiyu › Dev Environment (开发环境) › Health check (体检) › Fix (修复))."),
                                 commands: nil, requiresAdmin: nil, paths: nil)
                case .command(let title, let commands, let admin)?:
                    fix = FixOut(action: title, commands: commands.map { $0.map(Shell.quote).joined(separator: " ") },
                                 requiresAdmin: admin ? true : nil, paths: nil)
                case .trash(let title, let paths)?:
                    fix = FixOut(action: "\(title) (move to Trash)", commands: nil, requiresAdmin: nil, paths: Array(paths.prefix(50)))
                case nil:
                    fix = nil
                }
                return FindingOut(severity: severityNames[f.severity.rawValue], title: f.title, detail: f.detail,
                                  items: f.items.isEmpty ? nil : Array(f.items.prefix(30)), fix: fix)
            }))
    }

    // MARK: - list_projects

    struct RequirementOut: Encodable {
        let language: String
        let spec: String
        let file: String
    }

    struct StatusOut: Encodable {
        let changedFiles: Int
        let untrackedFiles: Int
        let ahead: Int
        let behind: Int
        let upstream: String?

        init(_ s: RepoStatus) {
            changedFiles = s.changed
            untrackedFiles = s.untracked
            ahead = s.ahead
            behind = s.behind
            upstream = s.upstream
        }
    }

    struct ProjectOut: Encodable {
        let name: String
        let path: String
        let branch: String?
        let detachedHead: String?
        let stacks: [String]
        let declaredVersions: [RequirementOut]?
        let webURL: String?
        let lastActivity: Date?
        let worktree: Bool?
        let status: StatusOut?
    }

    struct ProjectsOut: Encodable {
        let roots: [String]
        let total: Int
        let returned: Int
        let projects: [ProjectOut]
    }

    static func listProjects(_ settings: @escaping @Sendable () -> PomeloMCPSettings) -> MCPTool {
        MCPTool(
            name: "list_projects", title: L("项目列表"),
            description: """
            Git repositories in the user's project folders (the folders configured in Dafeiyu, the home folder by default), most \
            recently active first: name, path, branch, tech stack, declared tool versions (.nvmrc, .python-version, go.mod, \
            rust-toolchain.toml, package.json engines, ...), web URL of the remote and last activity. Use `query` to find a project \
            by name, path, branch or stack; `with_status` adds uncommitted changes and ahead/behind counts (runs git status).
            """,
            inputSchema: MCPSchema.object([
                "query": MCPSchema.string("Case-insensitive filter on name, path, branch, stack or remote."),
                "limit": MCPSchema.integer("Maximum number of projects to return (default 30).", minimum: 1, maximum: 500),
                "with_status": MCPSchema.boolean("Include git status (changed/untracked files, ahead/behind). Default false."),
                "roots": MCPSchema.strings("Search these folders instead of the configured project folders."),
            ])
        ) { args in
            let custom = args.strings("roots")?.map(Paths.expand)
            if let custom, let missing = custom.first(where: { !Paths.isDirectory($0) }) {
                throw MCPToolError("Not a folder: \(missing)")
            }
            let roots = custom ?? settings().projectRoots
            var list = loadRepos(roots: roots, useCache: custom == nil)
            if let q = args.string("query")?.lowercased() {
                list = list.filter { r in
                    [r.name, r.path, r.branch ?? "", r.stacks.joined(separator: " "), r.remote ?? ""].contains { $0.lowercased().contains(q) }
                }
            }
            let shown = Array(list.prefix(min(max(args.int("limit") ?? 30, 1), 500)))
            let statuses = args.bool("with_status") == true ? Repos.statuses(shown.map(\.path), env: LoginEnvironment.current()) : [:]
            return try .json(ProjectsOut(roots: roots, total: list.count, returned: shown.count, projects: shown.map { r in
                ProjectOut(name: r.name, path: r.path, branch: r.branch, detachedHead: r.detachedHead, stacks: r.stacks,
                           declaredVersions: r.requirements.isEmpty ? nil : r.requirements.map { RequirementOut(language: $0.kind.rawValue, spec: $0.spec, file: $0.file) },
                           webURL: r.webURL, lastActivity: r.lastActivity, worktree: r.isWorktree ? true : nil,
                           status: statuses[r.path].map(StatusOut.init))
            }))
        }
    }

    /// App 10 分钟内找过就用它的结果，否则重新找（并更新 App 的缓存）
    static func loadRepos(roots: [String], useCache: Bool) -> [RepoInfo] {
        if useCache, let date = Paths.modificationDate(Repos.cacheFile), Date().timeIntervalSince(date) < 600 {
            let cached = Repos.loadCache()
            if !cached.isEmpty { return cached }
        }
        let list = Repos.find(roots: roots, cancel: CancelToken())
        if useCache { Repos.saveCache(list) }
        return list
    }

    // MARK: - project_details

    struct VersionCheckOut: Encodable {
        let language: String
        let spec: String
        let file: String
        /// 本机装的版本里有没有满足的（判断不了时为空）
        let satisfied: Bool?
        let installedMatching: [String]
        let activeVersion: String?
        let activeSatisfies: Bool?
    }

    struct PortOut: Encodable {
        let port: Int
        let pid: Int32
        let process: String
        let command: String?
        let cwd: String?
        let container: String?
        let localOnly: Bool
        let system: Bool?
    }

    struct ArtifactOut: Encodable {
        let name: String
        let kind: String
        let path: String
        let size: String
        let bytes: Int64
    }

    struct CommitOut: Encodable {
        let hash: String
        let date: String
        let subject: String
    }

    struct ProjectDetailsOut: Encodable {
        let name: String
        let path: String
        let isGitRepo: Bool
        let branch: String?
        let detachedHead: String?
        let webURL: String?
        let remote: String?
        let lastActivity: Date?
        let status: StatusOut?
        let recentCommits: [CommitOut]?
        let stacks: [String]
        let versions: [VersionCheckOut]
        let listeningPorts: [PortOut]
        let buildArtifacts: [ArtifactOut]
        let buildArtifactsTotal: String
    }

    /// 往上找 .git（传进来的可能是项目里的某个子目录）
    static func gitRoot(of path: String) -> String? {
        var dir = path
        while dir != "/" && !dir.isEmpty {
            if Paths.exists(Paths.join(dir, ".git")) { return dir }
            dir = Paths.parent(dir)
        }
        return nil
    }

    static func portOut(_ p: ListeningPort) -> PortOut {
        PortOut(port: p.port, pid: p.pid, process: p.process, command: p.command.map(SecretMask.commandLine), cwd: p.cwd,
                container: p.container, localOnly: p.isLocalOnly, system: p.isProtected ? true : nil)
    }

    static let projectDetails = MCPTool(
        name: "project_details", title: L("项目详情"),
        description: """
        Everything Dafeiyu knows about one project folder: git branch, remote, uncommitted changes, ahead/behind and the last \
        commits; tech stack; declared tool versions (.nvmrc, .python-version, go.mod, ...) and whether a matching version is \
        installed and active on this Mac; processes listening on ports that were started from this folder; and build \
        artifacts (node_modules, target, .venv, build, ...) with their sizes. Accepts the project folder or any folder inside it.
        """,
        inputSchema: MCPSchema.object([
            "path": MCPSchema.string("Absolute path of the project folder, or of any folder inside it (~ is expanded)."),
        ], required: ["path"])
    ) { args in
        guard let raw = args.string("path") else { throw MCPToolError("`path` is required.") }
        var path = Paths.expand(raw)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard Paths.isDirectory(path) else { throw MCPToolError("Not a folder: \(raw)") }
        let root = gitRoot(of: path) ?? path
        let env = LoginEnvironment.current()
        let info = Repos.info(at: root)
        let requirements = info?.requirements ?? ProjectVersions.requirements(in: root)

        // 互不相关的几件事并行做
        let toolchains = Locked([Toolchain]())
        let status = Locked<RepoStatus?>(nil)
        let commits = Locked<[CommitOut]?>(nil)
        let ports = Locked([ListeningPort]())
        let artifacts = Locked([ProjectArtifact]())
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        let kinds = Array(Set(requirements.map(\.kind)))
        if !kinds.isEmpty {
            queue.async(group: group) { toolchains.withLock { $0 = ToolchainScanner(env: env).scan(kinds: kinds, sizes: false) } }
        }
        if info != nil {
            queue.async(group: group) { status.withLock { $0 = Repos.status(root, env: env) } }
            queue.async(group: group) {
                // 和 status 一样带着防护跑（仓库自带的配置不可信，见 Repos.guardArguments）
                guard let log = Repos.recentLog(root, count: 5, format: "%h%x09%cr%x09%s", env: env) else { return }
                let list = log.split(separator: "\n").compactMap { line -> CommitOut? in
                    let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
                    guard parts.count == 3 else { return nil }
                    return CommitOut(hash: String(parts[0]), date: String(parts[1]), subject: String(parts[2]))
                }
                commits.withLock { $0 = list }
            }
        }
        queue.async(group: group) {
            let inside = Ports.listening().filter { p in p.cwd.map { $0 == root || $0.hasPrefix(root + "/") } ?? false }
            ports.withLock { $0 = inside }
        }
        queue.async(group: group) {
            let found = ProjectArtifactFinder.find(roots: [root], cancel: CancelToken(), progress: { _ in })
            artifacts.withLock { $0 = found.flatMap(\.artifacts).sorted { $0.size > $1.size } }
        }
        group.wait()

        let chains = toolchains.withLock { $0 }
        let versions = requirements.map { req -> VersionCheckOut in
            let t = chains.first { $0.kind == req.kind }
            let installed = Array(Set((t?.installs.map(\.version) ?? []) + [t?.activeVersion].compactMap { $0 })).sorted()
            let results = installed.map { ($0, ProjectVersions.satisfies($0, spec: req.spec)) }
            let matching = results.filter { $0.1 == true }.map(\.0)
            let satisfied: Bool? = !matching.isEmpty ? true : (results.contains { $0.1 == nil } ? nil : false)
            return VersionCheckOut(language: req.kind.rawValue, spec: req.spec, file: req.file, satisfied: satisfied,
                                   installedMatching: matching, activeVersion: t?.activeVersion,
                                   activeSatisfies: t?.activeVersion.flatMap { ProjectVersions.satisfies($0, spec: req.spec) })
        }
        let arts = artifacts.withLock { $0 }
        return try .json(ProjectDetailsOut(
            name: Paths.name(root), path: root, isGitRepo: info != nil, branch: info?.branch, detachedHead: info?.detachedHead,
            webURL: info?.webURL, remote: info?.remote.map(Repos.withoutCredentials), lastActivity: info?.lastActivity,
            status: status.withLock { $0 }.map(StatusOut.init), recentCommits: commits.withLock { $0 },
            stacks: info?.stacks ?? Repos.stacks(in: root), versions: versions,
            listeningPorts: ports.withLock { $0 }.map(portOut),
            buildArtifacts: arts.prefix(40).map { ArtifactOut(name: $0.name, kind: $0.kind, path: $0.path, size: ByteFormat.string($0.size), bytes: $0.size) },
            buildArtifactsTotal: ByteFormat.string(arts.reduce(0) { $0 + $1.size })))
    }

    // MARK: - listening_ports

    struct PortsOut: Encodable {
        let ports: [PortOut]
        let note: String?
    }

    static let listeningPorts = MCPTool(
        name: "listening_ports", title: L("监听端口"),
        description: """
        TCP ports listening on this Mac: owning process and pid, full command line (secrets masked), working directory (shows \
        which project started it) and the Docker/colima container behind a forwarded port. Use it to find what occupies a port \
        or which dev servers are running. Processes marked `system` belong to macOS or security/VPN software.
        """,
        inputSchema: MCPSchema.object([
            "port": MCPSchema.integer("Only this port.", minimum: 1, maximum: 65535),
        ])
    ) { args in
        var list = Ports.listening()
        let port = args.int("port")
        if let port { list = list.filter { $0.port == port } }
        if !list.isEmpty {
            let containers = Containers.scan(env: LoginEnvironment.current())
            for c in containers.containers {
                for hostPort in c.hostPorts {
                    for i in list.indices where list[i].port == hostPort && list[i].container == nil { list[i].container = c.name }
                }
            }
        }
        return try .json(PortsOut(ports: list.map(portOut),
                                  note: list.isEmpty ? (port.map { "Nothing is listening on port \($0)." } ?? "No listening TCP ports.") : nil))
    }

    // MARK: - dev_services

    struct BrewServiceOut: Encodable {
        let name: String
        let status: String
        let running: Bool
        let user: String?
    }

    struct EngineOut: Encodable {
        let name: String
        let running: Bool
        let detail: String?
    }

    struct ContainerOut: Encodable {
        let name: String
        let image: String
        let state: String
        let status: String
        let ports: String?
        let composeProject: String?
        let composeDir: String?
    }

    struct LaunchAgentOut: Encodable {
        let label: String
        let program: String?
        let running: Bool
        let pid: Int32?
        let loaded: Bool
        let runAtLoad: Bool
        let keepAlive: Bool
        let lastExitCode: Int32?
        let plist: String
    }

    struct ServicesOut: Encodable {
        let homebrewServices: [BrewServiceOut]?
        let containerEngines: [EngineOut]?
        let containers: [ContainerOut]?
        let containerError: String?
        let launchAgents: [LaunchAgentOut]?
    }

    static let devServices = MCPTool(
        name: "dev_services", title: L("服务与容器"),
        description: """
        Background services for development: Homebrew services (`brew services`), container engines (Docker Desktop, colima, \
        OrbStack) and their containers with compose project, state and ports, and the user's LaunchAgents \
        (~/Library/LaunchAgents) with whether they are loaded or running.
        """,
        inputSchema: MCPSchema.object([
            "kind": MCPSchema.string("Which services to list (default all).", oneOf: ["all", "homebrew", "containers", "launch_agents"]),
        ])
    ) { args in
        let kind = args.string("kind")?.lowercased() ?? "all"
        guard ["all", "homebrew", "brew", "containers", "docker", "launch_agents", "launchagents"].contains(kind) else {
            throw MCPToolError("Unknown kind '\(kind)'. Use all, homebrew, containers or launch_agents.")
        }
        let env = LoginEnvironment.current()
        let wantBrew = kind == "all" || kind == "homebrew" || kind == "brew"
        let wantContainers = kind == "all" || kind == "containers" || kind == "docker"
        let wantAgents = kind == "all" || kind == "launch_agents" || kind == "launchagents"
        let brew = Locked<[BrewService]?>(nil)
        let containers = Locked<ContainersScan?>(nil)
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        if wantBrew { queue.async(group: group) { brew.withLock { $0 = BrewServices.list(env: env) ?? [] } } }
        if wantContainers { queue.async(group: group) { containers.withLock { $0 = Containers.scan(env: env) } } }
        let agents = wantAgents ? LaunchAgents.scan() : nil
        group.wait()
        let c = containers.withLock { $0 }
        return try .json(ServicesOut(
            homebrewServices: brew.withLock { $0 }?.map { BrewServiceOut(name: $0.name, status: $0.status, running: $0.isRunning, user: $0.user) },
            containerEngines: c?.engines.map { EngineOut(name: $0.name, running: $0.running, detail: $0.detail) },
            containers: c?.containers.map {
                ContainerOut(name: $0.name, image: $0.image, state: $0.state, status: $0.status, ports: $0.ports.isEmpty ? nil : $0.ports,
                             composeProject: $0.project, composeDir: $0.projectDir)
            },
            containerError: c?.error,
            launchAgents: agents?.map {
                LaunchAgentOut(label: $0.label, program: $0.program.map(SecretMask.commandLine), running: $0.pid != nil, pid: $0.pid,
                               loaded: $0.loaded, runAtLoad: $0.runAtLoad, keepAlive: $0.keepAlive, lastExitCode: $0.lastExit, plist: $0.plist)
            }))
    }

    // MARK: - installed_packages

    struct EditorOut: Encodable {
        let id: String
        let name: String
        let cli: String?
        let extensions: Int
    }

    struct ExtensionOut: Encodable {
        let id: String
        let name: String
        /// 编辑器 → 版本
        let versions: [String: String]
    }

    struct BrewOut: Encodable {
        let available: Bool
        let error: String?
        let outdated: [String]
        let formulae: [String]
        let casks: [String]
        let installedOnRequest: [String]
    }

    struct GlobalOut: Encodable {
        let manager: String
        let name: String
        let version: String?
        let binaries: [String]?
    }

    struct MCPEntryOut: Encodable {
        let client: String
        let name: String
        let scope: String
        let transport: String
        let command: String
        let envKeys: [String]?
    }

    struct PackagesOut: Encodable {
        let editors: [EditorOut]?
        let editorExtensions: [ExtensionOut]?
        let oldExtensionVersionsLeftOver: Int?
        let homebrew: BrewOut?
        let globalPackages: [GlobalOut]?
        let mcpServers: [MCPEntryOut]?
    }

    static let installedPackages = MCPTool(
        name: "installed_packages", title: L("扩展与包"),
        description: """
        Installed developer packages: VS Code / Cursor / Windsurf / ... editor extensions (version per editor), Homebrew formulae \
        and casks (outdated ones, installed on request vs as a dependency), global npm / pnpm / bun / uv / pipx / cargo / go / \
        dotnet packages, and MCP servers configured in Claude Code, Claude Desktop, Cursor, VS Code, Windsurf, Gemini CLI and \
        Codex (name, transport and command only; environment and header values are never returned).
        """,
        inputSchema: MCPSchema.object([
            "category": MCPSchema.string("Which packages to list (default all).", oneOf: ["all", "editors", "homebrew", "global", "mcp"]),
            "query": MCPSchema.string("Case-insensitive filter on package / extension / server names."),
        ])
    ) { args in
        let category = args.string("category")?.lowercased() ?? "all"
        guard ["all", "editors", "homebrew", "global", "mcp"].contains(category) else {
            throw MCPToolError("Unknown category '\(category)'. Use all, editors, homebrew, global or mcp.")
        }
        let q = args.string("query")?.lowercased()
        func keep(_ names: String...) -> Bool { q.map { q in names.contains { $0.lowercased().contains(q) } } ?? true }
        let env = LoginEnvironment.current()
        let editors = Locked<EditorExtensionsScan?>(nil)
        let brew = Locked<BrewScan?>(nil)
        let globals = Locked<[GlobalPackage]?>(nil)
        let group = DispatchGroup()
        let queue = DispatchQueue.global(qos: .userInitiated)
        if category == "all" || category == "editors" {
            queue.async(group: group) { editors.withLock { $0 = EditorExtensions.scan(env: env, sizes: false) } }
        }
        if category == "all" || category == "homebrew" {
            queue.async(group: group) { brew.withLock { $0 = Homebrew.scan(env: env, sizes: false) } }
        }
        if category == "all" || category == "global" {
            queue.async(group: group) { globals.withLock { $0 = GlobalPackages.scan(env: env) } }
        }
        let mcp = category == "all" || category == "mcp" ? MCPConfigs.scan() : nil
        group.wait()

        let e = editors.withLock { $0 }
        let b = brew.withLock { $0 }
        let extensions: [ExtensionOut]? = e.map { scan in
            scan.byIdentifier.compactMap { id, list -> ExtensionOut? in
                guard let first = list.first, keep(id, first.displayName) else { return nil }
                return ExtensionOut(id: id, name: first.displayName,
                                    versions: Dictionary(list.map { ($0.editor, $0.version) }, uniquingKeysWith: { a, _ in a }))
            }.sorted { $0.id < $1.id }
        }
        let brewOut: BrewOut? = b.map { s in
            let pkgs = s.packages.filter { keep($0.name) }
            return BrewOut(available: s.available, error: s.error,
                           outdated: pkgs.filter(\.outdated).map { "\($0.name) \($0.version) → \($0.latest ?? "?")" },
                           formulae: pkgs.filter { !$0.isCask }.map { "\($0.name) \($0.version)" },
                           casks: pkgs.filter(\.isCask).map { "\($0.name) \($0.version)" },
                           installedOnRequest: pkgs.filter { !$0.isCask && $0.onRequest }.map(\.name))
        }
        return try .json(PackagesOut(
            editors: e?.editors.map { ed in
                EditorOut(id: ed.id, name: ed.name, cli: ed.cli, extensions: e?.extensions.filter { $0.editor == ed.id }.count ?? 0)
            },
            editorExtensions: extensions,
            oldExtensionVersionsLeftOver: e.map { $0.leftovers.count },
            homebrew: brewOut,
            globalPackages: globals.withLock { $0 }?.filter { keep($0.name) }.map {
                GlobalOut(manager: $0.manager, name: $0.name, version: $0.version, binaries: $0.binaries.isEmpty ? nil : $0.binaries)
            },
            mcpServers: mcp?.filter { keep($0.name) }.map {
                MCPEntryOut(client: $0.client, name: $0.name, scope: $0.scope == "用户" ? "user" : $0.scope, transport: $0.transport,
                            command: $0.summary, envKeys: $0.envKeys.isEmpty ? nil : $0.envKeys)
            }))
    }

    // MARK: - disk_overview

    struct DiskOut: Encodable {
        let volume: String
        let total: String
        let free: String
        let used: String
        let purgeable: String
        let usedPercent: Int
        let freeBytes: Int64
    }

    struct CategoryOut: Encodable {
        let category: String
        let title: String
        let size: String
        let bytes: Int64
        let items: Int
    }

    struct JunkItemOut: Encodable {
        let title: String
        let category: String
        let detail: String?
        let size: String
        let bytes: Int64
        /// safe：缓存日志，默认勾选；caution：删了要重新下载 / 编译；risky：个人数据，默认不勾选、移到废纸篓
        let safety: String
        let selectedByDefault: Bool
        let note: String?
    }

    struct CleanableOut: Encodable {
        let total: String
        let selectedByDefault: String
        let categories: [CategoryOut]
        let largestItems: [JunkItemOut]
    }

    struct ArtifactProjectOut: Encodable {
        let name: String
        let path: String
        let size: String
        let bytes: Int64
        let daysInactive: Int
        let artifacts: [String]
    }

    /// 启动盘以外的卷：外置硬盘、U 盘、网络共享
    struct VolumeOut: Encodable {
        let name: String
        let mountPath: String
        let kind: String
        let fileSystem: String
        let total: String
        let free: String
        let freePercent: Int
        let freeBytes: Int64
        let readOnly: Bool
    }

    struct DiskOverviewOut: Encodable {
        let disk: DiskOut
        let otherVolumes: [VolumeOut]?
        let fullDiskAccess: Bool
        let cleanable: CleanableOut
        let projectBuildArtifacts: [ArtifactProjectOut]?
        let projectBuildArtifactsTotal: String?
        let howToClean: String
    }

    static func diskOverview(_ settings: @escaping @Sendable () -> PomeloMCPSettings) -> MCPTool {
        MCPTool(
            name: "disk_overview", title: L("磁盘与可清理空间"),
            description: """
            Disk capacity and free space of the startup disk and of any external drives and network shares (otherVolumes), \
            plus what Dafeiyu's Smart Clean scan finds that can be cleaned on the startup disk (app and browser caches, \
            developer caches such as Xcode DerivedData, simulators, npm/pnpm/pip/Gradle/Go/Cargo/Homebrew/Docker, logs, \
            installers, Trash, ...), grouped by category with sizes and safety. Optionally also build artifacts \
            (node_modules, target, .venv, ...) in the user's projects. Takes a few seconds to tens of seconds. Nothing is deleted.
            """,
            inputSchema: MCPSchema.object([
                "include_projects": MCPSchema.boolean("Also scan project folders for build artifacts (slower). Default false."),
                "max_items": MCPSchema.integer("How many of the largest cleanable items to list (default 15).", minimum: 0, maximum: 200),
            ])
        ) { args in
            let s = settings()
            let disk = DiskInfo.current()
            let others = Volumes.mounted().filter { $0.kind != .startup }
            let fda = Permissions.hasFullDiskAccess()
            let projects = Locked<[DevProject]?>(nil)
            let group = DispatchGroup()
            if args.bool("include_projects") == true {
                DispatchQueue.global(qos: .userInitiated).async(group: group) {
                    let list = ProjectArtifactFinder.find(roots: s.projectRoots, cancel: CancelToken(), progress: { _ in })
                    projects.withLock { $0 = list.sorted { $0.size > $1.size } }
                }
            }
            let ctx = JunkContext(catalog: AppCatalog.load(), ignoredPaths: s.ignoredPaths, hasFullDiskAccess: fda)
            let items = JunkScanner(context: ctx).scan(progress: { _ in }, cancel: CancelToken()).sorted { $0.size > $1.size }
            group.wait()
            let categories = JunkCategory.allCases.compactMap { c -> CategoryOut? in
                let list = items.filter { $0.category == c }
                guard !list.isEmpty else { return nil }
                let size = list.reduce(Int64(0)) { $0 + $1.size }
                return CategoryOut(category: c.rawValue, title: c.title, size: ByteFormat.string(size), bytes: size, items: list.count)
            }.sorted { $0.bytes > $1.bytes }
            let safety = ["safe", "caution", "risky"]
            let maxItems = min(max(args.int("max_items") ?? 15, 0), 200)
            let total = items.reduce(Int64(0)) { $0 + $1.size }
            let selected = items.filter(\.selectedByDefault).reduce(Int64(0)) { $0 + $1.size }
            let p = projects.withLock { $0 }
            return try .json(DiskOverviewOut(
                disk: DiskOut(volume: disk.volumeName, total: ByteFormat.string(disk.total), free: ByteFormat.string(disk.free),
                              used: ByteFormat.string(disk.used), purgeable: ByteFormat.string(disk.purgeable),
                              usedPercent: Int((disk.usedFraction * 100).rounded()), freeBytes: disk.free),
                otherVolumes: others.isEmpty ? nil : others.map { v in
                    VolumeOut(name: v.name, mountPath: v.mountPath, kind: v.kind.rawValue, fileSystem: v.fileSystemName,
                              total: ByteFormat.string(v.total), free: ByteFormat.string(v.free), freePercent: v.freePercent,
                              freeBytes: v.free, readOnly: v.isReadOnly)
                },
                fullDiskAccess: fda,
                cleanable: CleanableOut(
                    total: ByteFormat.string(total), selectedByDefault: ByteFormat.string(selected), categories: categories,
                    largestItems: items.prefix(maxItems).map { it in
                        JunkItemOut(title: it.title, category: it.category.rawValue, detail: it.detail.isEmpty ? nil : it.detail,
                                    size: ByteFormat.string(it.size), bytes: it.size, safety: safety[min(it.safety.rawValue, 2)],
                                    selectedByDefault: it.selectedByDefault, note: it.note)
                    }),
                projectBuildArtifacts: p?.prefix(15).map { pr in
                    ArtifactProjectOut(name: pr.name, path: pr.path, size: ByteFormat.string(pr.size), bytes: pr.size,
                                       daysInactive: pr.daysInactive, artifacts: pr.artifacts.map(\.name))
                },
                projectBuildArtifactsTotal: p.map { ByteFormat.string($0.reduce(Int64(0)) { $0 + $1.size }) },
                howToClean: L("Review and clean in Dafeiyu › Smart Clean (智能清理) (`open \"dafeiyu://junk?scan=1\"`) and Project Cleanup (项目清理) (`open \"dafeiyu://projects?scan=1\"`). Dafeiyu asks for confirmation, and personal data goes to the Trash first.")
                    + (fda ? "" : " Without Full Disk Access some locations (Mail, Safari, some app containers) could not be measured.")))
        }
    }

    // MARK: - system_status

    struct ProcOut: Encodable {
        let pid: Int32
        let name: String
        let cpuPercent: Double
        let memory: String
    }

    struct SystemOut: Encodable {
        let cpuPercent: Int
        let cpu: String
        let loadAverage: [Double]
        let memoryUsed: String
        let memoryTotal: String
        let memoryPressure: String
        let compressedMemory: String
        let swapUsed: String
        let gpu: String?
        let gpuPercent: Int?
        let cpuTemperature: Double?
        let gpuTemperature: Double?
        let fanRPM: [Int]?
        let thermalState: String
        let network: String
        let diskIO: String
        let battery: String?
        let uptime: String
        let topByCPU: [ProcOut]
        let topByMemory: [ProcOut]
    }

    static let systemStatus = MCPTool(
        name: "system_status", title: L("系统状态"),
        description: """
        Current load of this Mac, sampled over about one second: CPU and GPU usage, memory used and pressure, swap, \
        temperatures and fans, thermal state, network and disk throughput, battery, uptime, and the top processes by CPU and \
        by memory. Use it to diagnose a slow, hot or noisy Mac.
        """,
        inputSchema: MCPSchema.object()
    ) { _ in
        let sampler = SystemSampler()
        _ = sampler.sample(includeProcesses: true)
        Thread.sleep(forTimeInterval: 1.0)
        let s = sampler.sample(includeProcesses: true)
        func procs(_ list: [ProcessStat]) -> [ProcOut] {
            list.prefix(8).map { ProcOut(pid: $0.pid, name: $0.name, cpuPercent: ($0.cpu * 10).rounded() / 10, memory: ByteFormat.string($0.memory)) }
        }
        func rate(_ bytesPerSecond: Double) -> String { ByteFormat.string(Int64(bytesPerSecond)) + "/s" }
        let info = s.cpuInfo
        let uptime = Int(s.uptime)
        return try .json(SystemOut(
            cpuPercent: Int((s.cpu.total * 100).rounded()),
            cpu: info.tiers.isEmpty ? "\(info.model), \(info.logicalCores) cores"
                : "\(info.model), " + info.tiers.map { "\($0.count) \($0.name.lowercased())" }.joined(separator: " + ") + " cores",
            loadAverage: s.loadAverage.map { ($0 * 100).rounded() / 100 },
            memoryUsed: ByteFormat.string(s.memory.used), memoryTotal: ByteFormat.string(s.memory.total),
            memoryPressure: s.memory.pressure.title, compressedMemory: ByteFormat.string(s.memory.compressed),
            swapUsed: ByteFormat.string(s.memory.swapUsed),
            gpu: s.gpu.map { g in g.cores.map { "\(g.name) (\($0) cores)" } ?? g.name },
            gpuPercent: s.gpu.map { Int(($0.utilization * 100).rounded()) },
            cpuTemperature: s.sensors.cpu.map { ($0 * 10).rounded() / 10 }, gpuTemperature: s.sensors.gpu.map { ($0 * 10).rounded() / 10 },
            fanRPM: s.sensors.fans.isEmpty ? nil : s.sensors.fans.map { Int($0.rpm) },
            thermalState: s.thermalTitle,
            network: "↓ \(rate(s.network.download))  ↑ \(rate(s.network.upload))",
            diskIO: "read \(rate(s.diskIO.read)), write \(rate(s.diskIO.write))",
            battery: s.battery.map { b in
                "\(b.level)%" + (b.isCharging ? ", charging" : b.onAC ? ", on power" : ", on battery")
                    + (b.minutesRemaining.map { ", \($0 / 60)h\($0 % 60)m left" } ?? "")
            },
            uptime: uptime >= 86_400 ? "\(uptime / 86_400)d \(uptime % 86_400 / 3600)h" : "\(uptime / 3600)h \(uptime % 3600 / 60)m",
            topByCPU: procs(s.topCPU), topByMemory: procs(s.topMemory)))
    }
}

extension PomeloMCP {
    // MARK: - ai_usage

    struct AIUsageOut: Encodable {
        struct Window: Encodable {
            let window: String
            let model: String?
            let usedPercent: Double
            let remainingPercent: Double
            let resetsAt: Date?
            let resetsIn: String?
            /// ahead / behind / on_track（和按时间均匀消耗相比）
            let pace: String?
            let expectedPercentNow: Double?
            let runsOutIn: String?
        }

        struct Account: Encodable {
            let name: String
            let provider: String
            let plan: String?
            let sampledAt: Date
            let sources: [String]
            let windows: [Window]
        }

        struct Range: Encodable {
            let total: Int64
            let claudeCode: Int64
            let codex: Int64
            let antigravity: Int64
            let input: Int64
            let output: Int64
            let cacheWrite: Int64
            let cacheRead: Int64
            let requests: Int64
        }

        struct Model: Encodable {
            let tool: String
            let model: String
            let tokens: Int64
            let requests: Int64
        }

        let subscriptions: [Account]
        let tokensToday: Range
        let tokensLast7Days: Range
        let tokensLast30Days: Range
        let modelsLast7Days: [Model]
        /// 按 API 标准价折算（美元），订阅实际不按这个收费
        struct Cost: Encodable {
            let today: Double
            let last7Days: Double
            let last30Days: Double
            let unpricedModels: [String]
        }
        let apiCostEstimateUSD: Cost
        let note: String
    }

    static let aiUsage = MCPTool(
        name: "ai_usage", title: L("AI 用量"),
        description: """
        How much of the user's AI coding subscriptions is left on this Mac (Codex, Claude Code, Antigravity via Persona): for each \
        5-hour / weekly window the used and remaining percent, when it resets, whether usage runs ahead of an even pace, and when it \
        would run out at the current rate. Also token consumption of Claude Code, Codex and Antigravity (Gemini) today and in the \
        last 7 / 30 days (input, output, cache write, cache read, requests) and the top models, plus what that usage would cost at \
        the public API list prices (an estimate; subscriptions are not billed this way, and models without a known price, such as \
        Gemini, are listed in unpricedModels instead). Read from local files only; no credentials are read or sent. Use it before \
        starting a long task to check the remaining quota.
        """,
        inputSchema: MCPSchema.object()
    ) { _ in
        let now = Date()
        let accounts = AIQuota.collect(now: now)
        let tokens = AITokenLedger().refresh(now: now)
        func range(_ s: AITokenSummary.Split) -> AIUsageOut.Range {
            let t = s.total
            return AIUsageOut.Range(total: t.total, claudeCode: s.claude.total, codex: s.codex.total, antigravity: s.antigravity.total,
                                    input: t.input, output: t.output, cacheWrite: t.cacheWrite, cacheRead: t.cacheRead,
                                    requests: t.requests)
        }
        func duration(_ secs: TimeInterval) -> String {
            let m = max(1, Int((secs / 60).rounded(.up)))
            return m < 60 ? "\(m)m" : m < 1440 ? "\(m / 60)h \(m % 60)m" : "\(m / 1440)d \(m % 1440 / 60)h"
        }
        let subs = accounts.map { a in
            AIUsageOut.Account(
                name: a.name, provider: a.provider, plan: a.plan, sampledAt: a.sampledAt, sources: a.sources.map(\.rawValue),
                windows: a.windows.map { w in
                    let pace = AIQuota.pace(w, now: now)
                    return AIUsageOut.Window(
                        window: w.label, model: w.model, usedPercent: (w.usedPercent * 10).rounded() / 10,
                        remainingPercent: (w.remainingPercent * 10).rounded() / 10, resetsAt: w.resetsAt,
                        resetsIn: w.resetsAt.map { duration($0.timeIntervalSince(now)) },
                        pace: pace.map { $0.state == .onTrack ? "on_track" : $0.state.rawValue },
                        expectedPercentNow: pace.map { ($0.expected * 10).rounded() / 10 },
                        runsOutIn: AIQuota.projectedExhaustion(w, now: now).map { duration($0.timeIntervalSince(now)) })
                })
        }
        let prices = AIPricing.table()
        let costs = [tokens.modelsToday, tokens.modelsWeek, tokens.modelsMonth].map { AIPricing.estimate($0, table: prices) }
        let cents = { (v: Double) in (v * 100).rounded() / 100 }
        return try .json(AIUsageOut(
            subscriptions: subs, tokensToday: range(tokens.today), tokensLast7Days: range(tokens.week), tokensLast30Days: range(tokens.month),
            modelsLast7Days: tokens.modelsWeek.prefix(10).map { .init(tool: $0.tool.rawValue, model: $0.model, tokens: $0.counts.total, requests: $0.counts.requests) },
            apiCostEstimateUSD: .init(today: cents(costs[0].total), last7Days: cents(costs[1].total), last30Days: cents(costs[2].total),
                                      unpricedModels: Array(Set(costs[2].unpriced)).sorted()),
            note: subs.isEmpty
                ? "No subscription quota found. Codex writes it into its session logs once used; Claude Code only passes it to a status line command (set it to `dafeiyu statusline`). API-key or gateway logins have no subscription quota."
                : "Codex numbers update only while Codex is used; sampledAt says how old they are."))
    }
}

/// 命令行里像密钥的部分打码（--token xxx、KEY=xxx、长随机串、URL 里的查询参数和账号密码）
public enum SecretMask {
    public static func commandLine(_ command: String) -> String {
        let parts = command.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        return MCPConfigs.maskArgs(parts).map { part in
            guard part.contains("://") else { return part }
            return MCPConfigs.maskURL(Repos.withoutCredentials(part))
        }.joined(separator: " ")
    }
}
