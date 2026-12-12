import Foundation

// 项目（git 仓库）：在项目目录里找出所有仓库，读分支、远程地址、技术栈、版本声明；
// 改动数 / 领先落后用 `git --no-optional-locks status`（不会在仓库里留下锁文件，不打扰正在用 git 的你）。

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
}

public struct RepoStatus: Codable, Sendable, Hashable {
    /// 改动的文件（含暂存、冲突）
    public var changed = 0
    public var untracked = 0
    public var ahead = 0
    public var behind = 0
    public var upstream: String?
    public var isClean: Bool { changed == 0 && untracked == 0 }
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
        runWorkers(count: 8, name: "repos") { _ in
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

    /// 改动数、领先 / 落后（约几十毫秒；大仓库可能更久）
    public static func status(_ path: String, env: LoginEnvironment) -> RepoStatus? {
        var args = ["--no-optional-locks", "-C", path, "status", "--porcelain=v2", "--branch"]
        // 主目录本身是仓库时不统计未跟踪的文件（否则要把整个主目录走一遍）
        if Paths.canonical(path) == Paths.canonical(Paths.home) { args.append("--untracked-files=no") }
        let r = env.run("git", args, timeout: 10)
        guard r.ok else { return nil }
        return parseStatus(r.stdout)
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

    public static var cacheFile: String { Paths.lib("Application Support/Pomelo/repos.json") }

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
