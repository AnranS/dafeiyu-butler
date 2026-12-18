import Foundation

// 项目（git 仓库）：在项目目录里找出所有仓库，读分支、远程地址、技术栈、版本声明；
// 改动数 / 领先落后用 `git --no-optional-locks status`（不会在仓库里留下锁文件，不打扰正在用 git 的你）。
// 在别人的仓库里跑 git 要防着仓库自带的配置（见 guardArguments）。

public struct RepoInfo: Codable, Sendable, Identifiable, Hashable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var branch: String?
    /// 分离 HEAD 时的短提交号
    public var detachedHead: String?
    public var remote: String?
    /// 远程仓库的网页地址
    public var webURL: String?
    public var lastActivity: Date?
    public var stacks: [String] = []
    public var requirements: [VersionRequirement] = []
    public var isWorktree = false

    public init(name: String, path: String, isWorktree: Bool = false) {
        self.name = name
        self.path = path
        self.isWorktree = isWorktree
    }
}

public struct RepoStatus: Codable, Sendable, Hashable {
    /// 改动的文件（含暂存、冲突）
    public var changed = 0
    public var untracked = 0
    public var ahead = 0
    public var behind = 0
    public var upstream: String?
    public var isClean: Bool { changed == 0 && untracked == 0 }

    public init(changed: Int = 0, untracked: Int = 0, ahead: Int = 0, behind: Int = 0, upstream: String? = nil) {
        self.changed = changed
        self.untracked = untracked
        self.ahead = ahead
        self.behind = behind
        self.upstream = upstream
    }
}

public enum Repos {
    /// 不进去找的目录
    static let skip: Set<String> = ["node_modules", "Library", ".Trash", "Applications", "Pictures", "Music", "Movies",
                                    "target", "build", "dist", ".build", "DerivedData", "Pods", "vendor", "venv", ".venv",
                                    "__pycache__", ".gradle", ".next", ".nuxt", "out", "bin", "obj", ".cache", "go", "Caches"]

    /// 在 roots 下找仓库（找到一个仓库就不再往里找），maxDepth 层以内
    public static func find(roots: [String], maxDepth: Int = 6, cancel: CancelToken) -> [RepoInfo] {
        let found = Locked([String]())
        let queue = WorkQueue<(String, Int)>()
        for r in roots where Paths.isDirectory(r) { queue.push((r, 0)) }
        runWorkers(count: WalkTuning.workers, name: "repos") { _ in
            let reader = BulkDirectoryReader()
            while let (dir, depth) = queue.pop() {
                if cancel.isCancelled { queue.stop(); break }
                var entries: [BulkEntry] = []
                reader.forEach(dir) { entries.append($0) }
                let isRepo = entries.contains(where: { $0.name == ".git" })
                if isRepo { found.withLock { $0.append(dir) } }
                // 找到仓库就不再往里找；但项目目录本身是仓库时（例如用 git 管理主目录里的配置文件）照样往下找
                if (!isRepo || depth == 0) && depth < maxDepth {
                    var subdirs: [(String, Int)] = []
                    for e in entries where e.kind == .directory && !e.isMountPoint {
                        if e.name.hasPrefix(".") || skip.contains(e.name) || PackageTypes.isPackage(name: e.name) { continue }
                        subdirs.append((Paths.join(dir, e.name), depth + 1))
                    }
                    queue.push(contentsOf: subdirs)
                }
                queue.done()
            }
        }
        if cancel.isCancelled { return [] }
        let paths = found.withLock { $0 }
        let infos = Locked([RepoInfo]())
        DispatchQueue.concurrentPerform(iterations: paths.count) { i in
            if let info = info(at: paths[i]) { infos.withLock { $0.append(info) } }
        }
        return infos.withLock { $0 }.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
    }

    /// 读一个仓库的基本信息（只读文件，不运行 git）
    public static func info(at path: String) -> RepoInfo? {
        let dotGit = Paths.join(path, ".git")
        var gitDir = dotGit
        var worktree = false
        if !Paths.isDirectory(dotGit) {
            // 工作树 / 子模块：.git 是一个文件，里面写着 gitdir: …
            guard let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
                  let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
            let p = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            gitDir = p.hasPrefix("/") ? p : Paths.canonical(Paths.join(path, p))
            worktree = true
        }
        var info = RepoInfo(name: Paths.name(path), path: path, isWorktree: worktree)
        let head = (try? String(contentsOfFile: Paths.join(gitDir, "HEAD"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if head.hasPrefix("ref: refs/heads/") { info.branch = String(head.dropFirst("ref: refs/heads/".count)) }
        else if head.count >= 7 { info.detachedHead = String(head.prefix(7)) }
        // 工作树的配置在主仓库里（commondir 指向它）
        var configDir = gitDir
        if let common = try? String(contentsOfFile: Paths.join(gitDir, "commondir"), encoding: .utf8) {
            let c = common.trimmingCharacters(in: .whitespacesAndNewlines)
            configDir = c.hasPrefix("/") ? c : Paths.canonical(Paths.join(gitDir, c))
        }
        if let config = try? String(contentsOfFile: Paths.join(configDir, "config"), encoding: .utf8) {
            info.remote = remoteURL(config).map(withoutCredentials)
            info.webURL = info.remote.flatMap(webURL)
        }
        let candidates = ["index", "HEAD", "FETCH_HEAD", "logs/HEAD"].map { Paths.join(gitDir, $0) }
        info.lastActivity = candidates.compactMap(Paths.modificationDate).max()
        info.stacks = stacks(in: path)
        info.requirements = ProjectVersions.requirements(in: path)
        return info
    }

    /// .git/config 里 origin（没有就第一个 remote）的 url
    static func remoteURL(_ config: String) -> String? {
        var current: String?
        var urls: [(String, String)] = []
        for raw in config.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[remote \"") {
                current = String(line.dropFirst("[remote \"".count).prefix { $0 != "\"" })
            } else if line.hasPrefix("[") {
                current = nil
            } else if let c = current, line.hasPrefix("url") , let eq = line.firstIndex(of: "=") {
                urls.append((c, line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)))
            }
        }
        return urls.first { $0.0 == "origin" }?.1 ?? urls.first?.1
    }

    /// https://user:token@host/… → https://host/…（远程地址里可能带着访问令牌，不保存、不显示）
    public static func withoutCredentials(_ remote: String) -> String {
        guard remote.hasPrefix("https://") || remote.hasPrefix("http://"), let scheme = remote.range(of: "://") else { return remote }
        let rest = remote[scheme.upperBound...]
        let hostEnd = rest.firstIndex(of: "/") ?? rest.endIndex
        guard let at = rest[..<hostEnd].lastIndex(of: "@") else { return remote }
        return String(remote[..<scheme.upperBound]) + rest[rest.index(after: at)...]
    }

    /// git@github.com:me/repo.git → https://github.com/me/repo
    public static func webURL(_ remote: String) -> String? {
        var r = remote
        if r.hasSuffix(".git") { r.removeLast(4) }
        if r.hasPrefix("https://") || r.hasPrefix("http://") { return withoutCredentials(r) }
        if r.hasPrefix("ssh://") {
            r.removeFirst("ssh://".count)
            if let at = r.firstIndex(of: "@") { r = String(r[r.index(after: at)...]) }
            // host:port/path → host/path
            if let slash = r.firstIndex(of: "/") {
                let host = r[..<slash].split(separator: ":").first.map(String.init) ?? ""
                return "https://\(host)\(r[slash...])"
            }
            return nil
        }
        // scp 写法：user@host:path
        if let at = r.firstIndex(of: "@"), let colon = r[at...].firstIndex(of: ":") {
            return "https://\(r[r.index(after: at)..<colon])/\(r[r.index(after: colon)...])"
        }
        return nil
    }

    /// 根目录里的标志文件 → 技术栈
    public static func stacks(in dir: String) -> [String] {
        let names = Set(Paths.children(dir))
        var out: [String] = []
        func has(_ n: String) -> Bool { names.contains(n) }
        func hasSuffix(_ s: String) -> Bool { names.contains { $0.hasSuffix(s) } }
        if has("package.json") { out.append(has("bun.lockb") || has("bun.lock") ? "Bun" : has("deno.json") ? "Deno" : "Node") }
        else if has("deno.json") || has("deno.jsonc") { out.append("Deno") }
        if has("Cargo.toml") { out.append("Rust") }
        if has("go.mod") { out.append("Go") }
        if has("pyproject.toml") || has("requirements.txt") || has("setup.py") || has("uv.lock") { out.append("Python") }
        if has("Package.swift") { out.append("Swift") }
        if hasSuffix(".xcodeproj") || hasSuffix(".xcworkspace") || has("project.yml") { out.append("Xcode") }
        if has("build.gradle") || has("build.gradle.kts") || has("settings.gradle") || has("settings.gradle.kts") { out.append("Gradle") }
        if has("pom.xml") { out.append("Maven") }
        if has("pubspec.yaml") { out.append("Flutter") }
        if has("Gemfile") { out.append("Ruby") }
        if has("composer.json") { out.append("PHP") }
        if hasSuffix(".csproj") || hasSuffix(".sln") || hasSuffix(".fsproj") { out.append(".NET") }
        if has("CMakeLists.txt") { out.append("CMake") }
        if has("Dockerfile") || has("compose.yml") || has("compose.yaml") || has("docker-compose.yml") || has("docker-compose.yaml") {
            out.append("Docker")
        }
        return out
    }

    // MARK: 状态

    /// 改动数、领先 / 落后（约几十毫秒；大仓库可能更久）。出错、或者仓库的配置没法保证安全时返回 nil
    public static func status(_ path: String, env: LoginEnvironment) -> RepoStatus? {
        guard let git = usableGit(env), let guarded = guardArguments(path, git: git, env: env) else { return nil }
        // --ignore-submodules=dirty：不进子模块里再跑一遍 git status（子模块自己的配置同样不可信，而且名字我们事先不知道）。
        // 子模块指向的提交变了照样算改动，只是不再统计子模块工作区里还没提交的修改
        var args = guarded + ["-C", path, "status", "--porcelain=v2", "--branch", "--ignore-submodules=dirty"]
        // 主目录本身是仓库时不统计未跟踪的文件（否则要把整个主目录走一遍）
        if Paths.canonical(path) == Paths.canonical(Paths.home) { args.append("--untracked-files=no") }
        let r = Shell.run(git, args, timeout: 10, environment: gitEnvironment(env, path: path))
        guard r.ok else { return nil }
        return parseStatus(r.stdout)
    }

    /// 最近几次提交（git log），带着和 status 一样的防护。format 是 git 的 --format 写法；出错或仓库不可信时返回 nil
    public static func recentLog(_ path: String, count: Int, format: String, env: LoginEnvironment,
                                 timeout: TimeInterval = 8) -> String? {
        guard let git = usableGit(env), let guarded = guardArguments(path, git: git, env: env) else { return nil }
        let args = guarded + ["-C", path, "log", "-\(max(1, count))", "--no-show-signature", "--format=\(format)"]
        let r = Shell.run(git, args, timeout: timeout, environment: gitEnvironment(env, path: path))
        return r.ok ? r.stdout : nil
    }

    // MARK: 能不能跑 git

    /// 能用的 git。/usr/bin/git 只是个壳：没装命令行开发者工具时，一运行系统就弹“要不要安装”的对话框。
    /// 这里的调用都是自动触发的（项目页一显示、小组件一刷新、MCP 一查询），不能替用户把这个框一遍遍弹出来
    static func usableGit(_ env: LoginEnvironment) -> String? {
        guard let git = env.which("git") else { return nil }
        if git == "/usr/bin/git" && !hasDeveloperTools() { return nil }
        return git
    }

    private static let developerToolsCheck = Locked<(at: Date, ok: Bool)?>(nil)

    /// 装没装命令行开发者工具（xcode-select -p 指向的目录在不在）。要起一个进程，结果留一分钟
    static func hasDeveloperTools(maxAge: TimeInterval = 60) -> Bool {
        if let c = developerToolsCheck.withLock({ $0 }), Date().timeIntervalSince(c.at) < maxAge { return c.ok }
        let ok = ToolchainScanner.developerDirectory() != nil
        developerToolsCheck.withLock { $0 = (Date(), ok) }
        return ok
    }

    // MARK: 防着仓库自带的配置

    /// 在别人的仓库里跑 git 之前要带上的参数（放在子命令前面）。
    ///
    /// 仓库自己的配置（.git/config）是仓库的一部分：解压一个下载来的项目压缩包，里面的 .git/config 就是别人写的。
    /// 而 git status / log 会照着配置去执行命令，实测这几样都会：
    /// - core.fsmonitor = <命令>；
    /// - filter.<名字>.clean / process（配合 .gitattributes，文件一变就跑）；
    /// - log.showSignature + gpg.program（提交带签名时）；
    /// - 子模块里的同类配置（status 会进子模块再跑一遍）；
    /// - partial clone 缺对象时的按需下载（远程地址、core.sshCommand 都写在配置里）。
    /// “项目”页一显示、小组件一刷新、MCP 一查询就会自动跑 status，等于解压完压缩包就替别人执行了命令，所以全部关掉：
    /// 前两样和签名用 -c 盖掉，子模块不进去（--ignore-submodules=dirty），按需下载在环境变量里禁掉（gitEnvironment）。
    /// 返回 nil 表示没法保证安全（配置读不出来、filter 的名字没法用 -c 表达、配了 LFS 扩展），这个仓库就不跑 git
    static func guardArguments(_ path: String, git: String, env: LoginEnvironment) -> [String]? {
        guard let drivers = untrustedFilterDrivers(path, git: git, env: env) else { return nil }
        var args = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "log.showSignature=false"]
        for name in drivers {
            // -c 的写法是“键=值”，git 按第一个等号切开：名字里带等号就表达不了
            if name.isEmpty || name.contains("=") || name.contains("\n") { return nil }
            args += ["-c", "filter.\(name).clean=", "-c", "filter.\(name).smudge=",
                     "-c", "filter.\(name).process=", "-c", "filter.\(name).required=false"]
        }
        return args
    }

    /// 跑 git 用的环境变量：
    /// - 不许按需下载、不许走任何传输协议（GIT_ALLOW_PROTOCOL 设成空 = 一个都不允许）、不弹输入框；
    /// - 不许往上级目录找仓库（GIT_CEILING_DIRECTORIES）：path/.git 不是个完整的仓库时，git 默认会一路往上找，
    ///   找到的是外面那层仓库、用的是外面那层的配置——那就不是我们检查过的那一份了
    static func gitEnvironment(_ env: LoginEnvironment, path: String) -> [String: String] {
        var e = env.processEnvironment
        e["GIT_OPTIONAL_LOCKS"] = "0"
        e["GIT_NO_LAZY_FETCH"] = "1"
        e["GIT_ALLOW_PROTOCOL"] = ""
        e["GIT_TERMINAL_PROMPT"] = "0"
        let parent = Paths.parent(path)
        if parent.hasPrefix("/"), !parent.contains(":") {
            // 放在最前面：列表里空项后面的目录 git 不再解析符号链接，排在用户自己设的后面可能就对不上了
            e["GIT_CEILING_DIRECTORIES"] = [parent, e["GIT_CEILING_DIRECTORIES"]].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ":")
        }
        return e
    }

    /// git-lfs 的标准写法：跑的是用户自己装的 git-lfs，可以放行（置空的话 LFS 仓库里的文件会被误报成“有改动”）
    static let stockLFSFilters: [String: Set<String>] = [
        "clean": ["git-lfs clean -- %f"],
        "smudge": ["git-lfs smudge -- %f", "git-lfs smudge --skip -- %f"],
        "process": ["git-lfs filter-process", "git-lfs filter-process --skip"],
    ]

    /// 仓库自己的配置里定义的、不是 git-lfs 标准写法的 filter 的名字；nil 表示这个仓库不能跑 git。
    /// 绝大多数仓库的配置里压根没有这些东西，看一眼文件就知道（hasPlainConfig），不用多起一个进程；
    /// 其余的让 git 自己把生效的配置列出来——include 进来的文件、工作树、.git 是个文件……这些怎么解析交给 git，
    /// 我们自己照着猜的话，猜的和它实际用的不一致就漏了
    static func untrustedFilterDrivers(_ path: String, git: String, env: LoginEnvironment) -> [String]? {
        if hasPlainConfig(path) { return [] }
        let r = Shell.run(git, ["-C", path, "config", "-z", "--show-scope", "--get-regexp", #"^(filter\..*\.(clean|smudge|process)|lfs\..*)$"#],
                          timeout: 10, environment: gitEnvironment(env, path: path))
        if r.status == 1, !r.timedOut { return [] }   // 一条都没匹配上
        guard r.ok else { return nil }
        return parseFilterDrivers(r.stdout)
    }

    /// 仓库的配置是不是“一眼就能看完”：.git 是个普通目录（不是工作树、子模块那种指向别处的文件，也没有 commondir），
    /// 配置文件里没出现 filter、include、lfs 这几个词。这几个都是段名，git 的语法里段名没法转义，藏不住。
    /// 拿不准的一律返回 false，走“问 git”那条路
    static func hasPlainConfig(_ path: String) -> Bool {
        let gitDir = Paths.join(path, ".git")
        guard Paths.isDirectory(gitDir), !Paths.exists(Paths.join(gitDir, "commondir")),
              let config = FileManager.default.contents(atPath: Paths.join(gitDir, "config")) else { return false }
        var texts = [config]
        let worktreeConfig = Paths.join(gitDir, "config.worktree")
        if Paths.exists(worktreeConfig) {
            guard let data = FileManager.default.contents(atPath: worktreeConfig) else { return false }
            texts.append(data)
        }
        for data in texts {
            let text = String(decoding: data, as: UTF8.self).lowercased()
            if text.contains("filter") || text.contains("include") || text.contains("lfs") { return false }
        }
        return true
    }

    /// 解析 `git config -z --show-scope --get-regexp` 的输出（作用域 \0 键 \n 值 \0 ……），挑出不可信的 filter 名字。
    /// 仓库自己配了 git-lfs 扩展（lfs.extension.<名字>.clean = 命令）时返回 nil：
    /// 那是让 git-lfs 在处理文件时再去跑的命令，哪怕 filter 本身是用户全局配置里的标准写法也一样会被带着跑
    static func parseFilterDrivers(_ output: String) -> [String]? {
        let fields = output.split(separator: "\0", omittingEmptySubsequences: false)
        var seen = Set<String>()
        var names: [String] = []
        var i = 0
        while i + 1 < fields.count {
            let scope = fields[i], entry = fields[i + 1]
            i += 2
            // 用户自己的全局 / 系统配置和命令行参数可信；仓库的（local、worktree，以及认不出来的作用域）不可信
            if scope == "global" || scope == "system" || scope == "command" { continue }
            let key: Substring, value: Substring
            if let newline = entry.firstIndex(of: "\n") {
                key = entry[..<newline]
                value = entry[entry.index(after: newline)...]
            } else {
                key = entry
                value = ""
            }
            if key.lowercased().hasPrefix("lfs.extension.") { return nil }
            guard key.hasPrefix("filter."), let dot = key.lastIndex(of: "."), dot > key.index(key.startIndex, offsetBy: 6) else { continue }
            let name = String(key[key.index(key.startIndex, offsetBy: 7)..<dot])
            let kind = String(key[key.index(after: dot)...])
            if stockLFSFilters[kind]?.contains(String(value)) == true { continue }
            if seen.insert(name).inserted { names.append(name) }
        }
        return names
    }

    /// 一批仓库的状态（最多同时跑 concurrency 个 git，避免把磁盘占满）
    public static func statuses(_ paths: [String], env: LoginEnvironment, concurrency: Int = 6) -> [String: RepoStatus] {
        let next = Locked(0)
        let out = Locked([String: RepoStatus]())
        runWorkers(count: min(concurrency, max(1, paths.count)), name: "repo-status") { _ in
            while true {
                let i = next.withLock { n -> Int in defer { n += 1 }; return n }
                guard i < paths.count else { break }
                if let s = status(paths[i], env: env) { out.withLock { $0[paths[i]] = s } }
            }
        }
        return out.withLock { $0 }
    }

    static func parseStatus(_ text: String) -> RepoStatus {
        var s = RepoStatus()
        for line in text.split(separator: "\n") {
            if line.hasPrefix("# branch.upstream ") { s.upstream = String(line.dropFirst("# branch.upstream ".count)) }
            else if line.hasPrefix("# branch.ab ") {
                for part in line.dropFirst("# branch.ab ".count).split(separator: " ") {
                    if part.hasPrefix("+") { s.ahead = Int(part.dropFirst()) ?? 0 }
                    if part.hasPrefix("-") { s.behind = Int(part.dropFirst()) ?? 0 }
                }
            }
            else if line.hasPrefix("1 ") || line.hasPrefix("2 ") || line.hasPrefix("u ") { s.changed += 1 }
            else if line.hasPrefix("? ") { s.untracked += 1 }
        }
        return s
    }

    // MARK: 缓存

    public static var cacheFile: String { Brand.support("repos.json") }

    public static func loadCache() -> [RepoInfo] {
        guard let data = FileManager.default.contents(atPath: cacheFile) else { return [] }
        var list = (try? JSONDecoder().decode([RepoInfo].self, from: data)) ?? []
        // 旧版本写的缓存里远程地址可能还带着令牌
        for i in list.indices { list[i].remote = list[i].remote.map(withoutCredentials) }
        return list
    }

    public static func saveCache(_ repos: [RepoInfo]) {
        try? FileManager.default.createDirectory(atPath: Paths.parent(cacheFile), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(repos) { try? data.write(to: URL(fileURLWithPath: cacheFile), options: .atomic) }
    }
}
