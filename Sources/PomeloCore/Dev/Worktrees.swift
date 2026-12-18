import Foundation

// worktree（git 工作树）：同一个仓库同时检出好几个分支，每个分支一个文件夹。让 AI 工具并排干几件事时很常用，
// 用完了却很少有人记得删：一个 worktree 连着 node_modules 动辄几个 GB。
// 这里列出每个仓库的 worktree、看它干不干净、领先落后多少、合没合进基准分支，新建到固定的位置，以及安全地移除。
// 想法来自 Orca（stablyai/orca）和 T3 Code（pingdotgg/t3code）的 worktree 管理，用 Swift 重新实现。
//
// 所有 git 命令都走 Repos.runGit：和“项目”页查状态一样防着仓库自带的配置（见 Repos.guardArguments），
// 另外关掉钩子、子模块递归和自动 gc——这里有会改东西的命令（worktree add / remove、update-ref、config），
// 仓库里的 post-checkout、reference-transaction 钩子都是别人写的脚本，不能替人跑。
// 都是阻塞调用（带超时），只在后台线程上用。

/// `git worktree list --porcelain` 的一项
public struct WorktreeEntry: Codable, Sendable, Hashable {
    public var path: String
    /// 检出的提交（完整的提交号）；裸仓库没有
    public var head: String?
    /// 分支的短名字（refs/heads/ 后面那段）；分离 HEAD 时为 nil
    public var branch: String?
    public var isDetached = false
    public var isBare = false
    public var isLocked = false
    public var lockReason: String?
    /// 文件夹已经不在了（或者指向的 gitdir 不对），git worktree prune 会清掉它的记录
    public var isPrunable = false
    public var prunableReason: String?
    /// 第一项是主工作区（仓库本身）
    public var isMain = false

    public init(path: String) { self.path = path }
}

/// 合没合进基准分支
public enum WorktreeMergeState: String, Codable, Sendable, CaseIterable {
    /// HEAD 已经在基准分支里（普通合并、快进）
    case merged
    /// 每个提交在基准分支里都有内容一样的一份（rebase 合并、cherry-pick）
    case upstream
    /// 把它合进基准分支，结果和基准分支一模一样（压缩合并）
    case squashMerged
    /// 从建好以后还没有提交过（HEAD 就在基准分支上）
    case noNewCommits
    case notMerged
    /// 判断不了：找不到基准分支、git 出错或超时
    case unknown

    /// 有“已经合并”的证据
    public var isMerged: Bool { self == .merged || self == .upstream || self == .squashMerged }
    /// 移除它不会丢提交（合并过，或者压根没有新提交）
    public var losesNoCommits: Bool { isMerged || self == .noNewCommits }

    public var title: String {
        switch self {
        case .merged: return L("已合并")
        case .upstream: return L("已合并（变基）")
        case .squashMerged: return L("已合并（压缩）")
        case .noNewCommits: return L("没有新提交")
        case .notMerged: return L("未合并")
        case .unknown: return L("不确定")
        }
    }
}

/// 一个 worktree 的全部信息（主工作区不在这里面，它就是仓库本身）
public struct WorktreeInfo: Codable, Sendable, Hashable, Identifiable {
    public enum Origin: String, Codable, Sendable {
        /// 普通的 worktree
        case git
        /// Claude Code 自己建的（<仓库>/.claude/worktrees/…）
        case claudeCode
        /// 大肥鱼管家建的（设置里的 worktree 位置下面）
        case dafeiyu
    }

    public var id: String { path }
    /// 主仓库的路径
    public var repo: String
    public var path: String
    public var head: String?
    public var branch: String?
    public var isDetached = false
    public var isLocked = false
    public var lockReason: String?
    public var isPrunable = false
    public var prunableReason: String?
    /// 拿来比较的基准分支（main、origin/main……）
    public var base: String?
    /// 基准分支是 git config branch.<分支>.base 里写的（否则是仓库的默认分支）
    public var baseFromConfig = false
    public var ahead: Int?
    public var behind: Int?
    /// 改动的文件（含暂存、冲突）、未跟踪的文件；nil = 没查到
    public var changed: Int?
    public var untracked: Int?
    public var merge: WorktreeMergeState = .unknown
    /// 文件夹占的空间、其中删掉能腾出来的（只算只有一个硬链接的文件）
    public var sizeBytes: Int64?
    public var reclaimableBytes: Int64?
    public var lastActivity: Date?
    public var origin: Origin = .git
    /// 分支是 main / master / 默认分支这类，永远不删
    public var isProtectedBranch = false

    public init(repo: String, path: String) {
        self.repo = repo
        self.path = path
    }

    public var name: String { Paths.name(path) }
    public var statusKnown: Bool { changed != nil }
    public var dirtyCount: Int { (changed ?? 0) + (untracked ?? 0) }
    public var isDirty: Bool { dirtyCount > 0 }
    /// 分支名（分离 HEAD 时是短提交号）
    public var label: String { branch ?? head.map { "@" + $0.prefix(7) } ?? name }
}

/// 一个仓库和它的 worktree
public struct RepoWorktrees: Codable, Sendable, Hashable {
    public var repo: String
    /// 仓库的默认分支（origin/main、main……），拿来当没写 base 的 worktree 的基准
    public var defaultBranch: String?
    /// 不含主工作区
    public var worktrees: [WorktreeInfo]
    /// 能不能认出压缩合并（git 2.38 起才有 merge-tree --write-tree；仓库自己配了合并驱动时也不做）
    public var squashDetection = false

    public init(repo: String, defaultBranch: String? = nil, worktrees: [WorktreeInfo] = []) {
        self.repo = repo
        self.defaultBranch = defaultBranch
        self.worktrees = worktrees
    }
}

/// 移除一个 worktree 的结果
public struct WorktreeRemoval: Codable, Sendable, Hashable {
    public var path: String
    public var repo: String
    public var branch: String?
    public var branchDeleted = false
    /// 分支为什么留着
    public var branchKept: String?
    /// 估计腾出来的空间（只算只有一个硬链接的文件）
    public var freedBytes: Int64 = 0
    public var merge: WorktreeMergeState = .unknown

    public init(path: String, repo: String, branch: String? = nil) {
        self.path = path
        self.repo = repo
        self.branch = branch
    }
}

/// 新建的 worktree
public struct CreatedWorktree: Codable, Sendable, Hashable {
    public var repo: String
    public var path: String
    public var branch: String
    public var base: String
    /// 按 .worktreeinclude 复制过去的文件 / 文件夹（相对路径）
    public var copied: [String] = []
    /// 没复制的：相对路径和原因
    public var skipped: [String: String] = [:]
}

public enum WorktreeError: Error, Equatable, CustomStringConvertible {
    case gitUnavailable
    case notARepo(String)
    case notFound(String)
    case isMain(String)
    case locked(String?)
    case dirty(changed: Int, untracked: Int)
    case statusUnknown
    case notMerged(WorktreeMergeState, base: String?)
    case badName(String)
    case baseNotFound(String)
    case pathTaken(String)
    case gitFailed(String)

    public var description: String {
        switch self {
        case .gitUnavailable: return L("没法安全地运行 git（没有装命令行开发者工具，或者这个仓库的配置里有没法关掉的命令）")
        case .notARepo(let p): return L("不是 git 仓库：\(Paths.display(p))")
        case .notFound(let p): return L("这个仓库里没有这个 worktree：\(Paths.display(p))")
        case .isMain(let p): return L("\(Paths.display(p)) 是仓库本身（主工作区），不能当 worktree 移除")
        case .locked(let r): return L("这个 worktree 被锁定了") + (r.map { L("：\($0)") } ?? "") + L("。先用 git worktree unlock 解锁")
        case .dirty(let c, let u): return L("还有 \(c + u) 处没提交的改动（\(c) 个改过的文件、\(u) 个未跟踪的文件）")
        case .statusUnknown: return L("查不到它的 git 状态，不知道有没有没提交的改动")
        case .notMerged(let s, let base):
            return s == .unknown ? L("判断不了它有没有合并（找不到基准分支或者 git 出错）")
                : L("还没有合并到 \(base ?? L("基准分支"))")
        case .badName(let n): return L("这个名字不能当分支名：\(n)")
        case .baseNotFound(let b): return L("找不到基准分支：\(b)")
        case .pathTaken(let p): return L("这个位置已经有东西了：\(Paths.display(p))")
        case .gitFailed(let msg): return L("git 出错：\(msg)")
        }
    }

    /// 给 MCP（模型）看的英文
    public var english: String {
        switch self {
        case .gitUnavailable: return "git cannot be run safely here (Command Line Tools missing, or the repository config contains commands that cannot be disabled)."
        case .notARepo(let p): return "Not a git repository: \(p)"
        case .notFound(let p): return "No such worktree in this repository: \(p). Call list_worktrees to see the worktrees."
        case .isMain(let p): return "\(p) is the repository itself (the main worktree), not a linked worktree."
        case .locked(let r): return "The worktree is locked\(r.map { " (\($0))" } ?? ""). The user has to unlock it first."
        case .dirty(let c, let u): return "Refused: the worktree has uncommitted changes (\(c) changed, \(u) untracked files). Commit or discard them first; Dafeiyu never force-removes over MCP."
        case .statusUnknown: return "Refused: could not read the worktree's git status, so it might have uncommitted changes."
        case .notMerged(let s, let base):
            return s == .unknown ? "Refused: could not prove that the branch is merged (base branch not found or git failed)."
                : "Refused: the branch is not merged into \(base ?? "its base branch") yet (state: \(s.rawValue)). Only clean, merged worktrees can be removed over MCP."
        case .badName(let n): return "Not a valid branch name: \(n)"
        case .baseNotFound(let b): return "Base branch not found: \(b)"
        case .pathTaken(let p): return "Something already exists at \(p)."
        case .gitFailed(let msg): return "git failed: \(msg)"
        }
    }
}

// MARK: - 安全地跑 git

extension Repos {
    /// 在 guardArguments 之外再加的：钩子、子模块递归、自动 gc、分页器都关掉
    static let worktreeHardening = ["-c", "core.hooksPath=/dev/null", "-c", "submodule.recurse=false", "-c", "gc.auto=0",
                                    "-c", "maintenance.auto=false", "-c", "core.pager=cat", "-c", "advice.detachedHead=false"]

    /// 在 path 里跑一条 git 子命令，带着和 status 一样的防护。git 用不了、或者仓库的配置没法保证安全时返回 nil
    static func runGit(_ path: String, _ args: [String], env: LoginEnvironment, timeout: TimeInterval = 15) -> ShellResult? {
        guard let git = usableGit(env), let guarded = guardArguments(path, git: git, env: env) else { return nil }
        var e = gitEnvironment(env, path: path)
        e["GIT_PAGER"] = "cat"
        e["GIT_EDITOR"] = "true"
        e["GIT_MERGE_AUTOEDIT"] = "no"
        return Shell.run(git, guarded + worktreeHardening + ["-C", path] + args, timeout: timeout, environment: e)
    }

    /// 仓库自己的配置（不是用户全局的）里有没有合并驱动（merge.<名字>.driver = 命令）。
    /// merge-tree 判断压缩合并时会照着 .gitattributes 去跑这些命令，有的话就不做这一步。nil = 查不了
    static func hasUntrustedMergeDrivers(_ path: String, git: String, env: LoginEnvironment) -> Bool? {
        let gitDir = Paths.join(path, ".git")
        if Paths.isDirectory(gitDir), !Paths.exists(Paths.join(gitDir, "commondir")),
           let data = FileManager.default.contents(atPath: Paths.join(gitDir, "config")),
           !Paths.exists(Paths.join(gitDir, "config.worktree")) {
            let text = String(decoding: data, as: UTF8.self).lowercased()
            if !text.contains("merge") && !text.contains("include") { return false }
        }
        let r = Shell.run(git, ["-C", path, "config", "-z", "--show-scope", "--get-regexp", #"^merge\..*\.driver$"#],
                          timeout: 10, environment: gitEnvironment(env, path: path))
        if r.status == 1, !r.timedOut { return false }
        guard r.ok else { return nil }
        let fields = r.stdout.split(separator: "\0", omittingEmptySubsequences: false)
        var i = 0
        while i + 1 < fields.count {
            let scope = fields[i]
            i += 2
            if scope != "global" && scope != "system" && scope != "command" { return true }
        }
        return false
    }

    private static let gitVersions = Locked([String: [Int]]())

    /// git 的版本号 [主, 次, 修订]（结果按 git 的路径留着）
    static func gitVersion(_ git: String, env: LoginEnvironment) -> [Int]? {
        if let v = gitVersions.withLock({ $0[git] }) { return v }
        let r = Shell.run(git, ["--version"], timeout: 10, environment: gitEnvironment(env, path: Paths.home))
        guard r.ok, let v = parseGitVersion(r.stdout) else { return nil }
        gitVersions.withLock { $0[git] = v }
        return v
    }

    /// “git version 2.39.5 (Apple Git-154)” → [2, 39, 5]
    static func parseGitVersion(_ text: String) -> [Int]? {
        guard let word = text.split(separator: " ").first(where: { $0.first?.isNumber == true }) else { return nil }
        let parts = word.split(separator: ".").prefix(3).map { Int($0.prefix { $0.isNumber }) ?? 0 }
        return parts.isEmpty ? nil : parts
    }

    static func gitAtLeast(_ v: [Int]?, _ major: Int, _ minor: Int) -> Bool {
        guard let v, let a = v.first else { return false }
        let b = v.count > 1 ? v[1] : 0
        return a > major || (a == major && b >= minor)
    }
}

// MARK: - worktree

public enum Worktrees {
    /// 新 worktree 默认放的地方：~/worktrees/<仓库>/<名字>
    public static var defaultRoot: String { Paths.join(Paths.home, "worktrees") }

    /// 永远不删的分支名（另外还有仓库的默认分支、远程 HEAD 指向的分支）
    static let alwaysProtected: Set<String> = ["main", "master", "trunk", "develop", "dev", "default"]

    // MARK: 解析

    /// 解析 `git worktree list --porcelain [-z]`：一项一段，段与段之间空一行（-z 时是空字段）。
    /// 第一段是主工作区。不带 -z 时锁定原因里的换行会被写成 C 风格的带引号字符串
    public static func parsePorcelain(_ text: String, nulSeparated: Bool) -> [WorktreeEntry] {
        let fields = text.split(separator: nulSeparated ? "\0" : "\n", omittingEmptySubsequences: false).map(String.init)
        var out: [WorktreeEntry] = []
        var current: WorktreeEntry?
        func flush() {
            if var e = current {
                e.isMain = out.isEmpty
                out.append(e)
            }
            current = nil
        }
        for field in fields {
            if field.isEmpty { flush(); continue }
            let (key, value): (String, String?) = {
                guard let sp = field.firstIndex(of: " ") else { return (field, nil) }
                return (String(field[..<sp]), String(field[field.index(after: sp)...]))
            }()
            if key == "worktree" {
                flush()
                current = WorktreeEntry(path: value ?? "")
                continue
            }
            guard current != nil else { continue }
            switch key {
            case "HEAD": current?.head = value
            case "branch":
                if let v = value { current?.branch = v.hasPrefix("refs/heads/") ? String(v.dropFirst("refs/heads/".count)) : v }
            case "detached": current?.isDetached = true
            case "bare": current?.isBare = true
            case "locked":
                current?.isLocked = true
                current?.lockReason = value.map { nulSeparated ? $0 : unquote($0) }.flatMap { $0.isEmpty ? nil : $0 }
            case "prunable":
                current?.isPrunable = true
                current?.prunableReason = value.map { nulSeparated ? $0 : unquote($0) }.flatMap { $0.isEmpty ? nil : $0 }
            default: break
            }
        }
        flush()
        return out
    }

    /// "on usb\ndisk" → on usb（换行）disk；没有引号的原样返回
    static func unquote(_ s: String) -> String {
        guard s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") else { return s }
        var out = ""
        var it = s.dropFirst().dropLast().makeIterator()
        while let c = it.next() {
            guard c == "\\", let n = it.next() else { out.append(c); continue }
            switch n {
            case "n": out.append("\n")
            case "t": out.append("\t")
            case "\"": out.append("\"")
            case "\\": out.append("\\")
            default: out.append(n)
            }
        }
        return out
    }

    // MARK: 名字

    /// 分支名 / 文件夹名：只留 [a-z0-9._-]，别的字符变成 -，最长 48 个字符；
    /// 也避开 git 不认的写法（开头的 - 和 .、连着的 ..、结尾的 .lock）。全被滤掉了返回空字符串
    public static func slug(_ text: String, maxLength: Int = 48) -> String {
        var out = ""
        var lastDash = false
        for ch in text.lowercased().unicodeScalars {
            let ok = (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") || ch == "." || ch == "_" || ch == "-"
            if ok && ch != "-" {
                out.unicodeScalars.append(ch)
                lastDash = false
            } else if !lastDash && !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        while out.contains("..") { out = out.replacingOccurrences(of: "..", with: ".") }
        func trim(_ s: String) -> String {
            var s = Substring(s)
            while let f = s.first, "-._".contains(f) { s = s.dropFirst() }
            while let l = s.last, "-.".contains(l) { s = s.dropLast() }
            return String(s)
        }
        out = trim(out)
        if out.count > maxLength { out = trim(String(out.prefix(maxLength))) }
        while out.hasSuffix(".lock") { out = trim(String(out.dropLast(5))) }
        return out
    }

    /// 已经被占用时在后面加 -2、-3……（仍然不超过 maxLength）
    public static func uniqueSlug(_ slug: String, maxLength: Int = 48, taken: (String) -> Bool) -> String {
        if !taken(slug) { return slug }
        var n = 2
        while true {
            let suffix = "-\(n)"
            var head = String(slug.prefix(maxLength - suffix.count))
            while let l = head.last, "-.".contains(l) { head.removeLast() }
            let candidate = head + suffix
            if !taken(candidate) { return candidate }
            n += 1
        }
    }

    /// 能不能当基准分支 / 引用名传给 git（不能是 - 开头的选项、不能带空白和控制字符、不是 a..b 这种范围）
    static func isPlausibleRef(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 255, !s.hasPrefix("-"), !s.contains(".."), !s.contains("@{") else { return false }
        return s.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value != 0x7F && !"~^:?*[\\".unicodeScalars.contains($0) }
    }

    // MARK: 找仓库

    /// worktree 文件夹 → 主仓库（读 .git 文件和 commondir，不跑 git）；不是 worktree 时就是它自己（是仓库的话）
    public static func mainRepo(of path: String) -> String? {
        let dotGit = Paths.join(path, ".git")
        if Paths.isDirectory(dotGit) { return path }
        guard let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        let p = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        let gitDir = p.hasPrefix("/") ? p : Paths.canonical(Paths.join(path, p))
        guard let common = try? String(contentsOfFile: Paths.join(gitDir, "commondir"), encoding: .utf8) else { return nil }
        let c = common.trimmingCharacters(in: .whitespacesAndNewlines)
        let commonDir = (c.hasPrefix("/") ? c : Paths.join(gitDir, c))
        let resolved = Paths.realpath(commonDir) ?? commonDir
        return Paths.name(resolved) == ".git" ? Paths.parent(resolved) : nil
    }

    /// 往上找到 path 所在的仓库，返回它的主工作区（path 可以是 worktree 里的任何一个文件夹）
    public static func repo(containing path: String) -> String? {
        var dir = path
        while dir != "/" && !dir.isEmpty {
            if Paths.exists(Paths.join(dir, ".git")) { return mainRepo(of: dir) }
            dir = Paths.parent(dir)
        }
        return nil
    }

    /// 仓库里登记了几个 worktree（数 .git/worktrees 下的文件夹，不跑 git；页面上要不要显示“展开”看它）
    public static func linkedCount(repo: String) -> Int {
        let dir = Paths.join(repo, ".git/worktrees")
        guard Paths.isDirectory(dir) else { return 0 }
        return Paths.children(dir).filter { !$0.hasPrefix(".") && Paths.isDirectory(Paths.join(dir, $0)) }.count
    }

    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        return (Paths.realpath(a) ?? a) == (Paths.realpath(b) ?? b)
    }

    // MARK: 列出

    /// git worktree list（第一项是主工作区）
    public static func list(repo: String, env: LoginEnvironment) -> [WorktreeEntry]? {
        guard let git = Repos.usableGit(env) else { return nil }
        // -z 从 git 2.36 起才有：锁定原因里有换行也能原样拿到
        let z = Repos.gitAtLeast(Repos.gitVersion(git, env: env), 2, 36)
        guard let r = Repos.runGit(repo, ["worktree", "list", "--porcelain"] + (z ? ["-z"] : []), env: env), r.ok else { return nil }
        return parsePorcelain(r.stdout, nulSeparated: z)
    }

    /// 引用 → 提交号；不存在时为 nil
    static func resolve(_ ref: String, in repo: String, env: LoginEnvironment) -> String? {
        guard isPlausibleRef(ref) || isOID(ref) else { return nil }
        guard let r = Repos.runGit(repo, ["rev-parse", "--verify", "--quiet", ref + "^{commit}"], env: env), r.ok else { return nil }
        let oid = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return isOID(oid) ? oid : nil
    }

    static func isOID(_ s: String) -> Bool {
        (s.count == 40 || s.count == 64) && s.allSatisfy { $0.isHexDigit }
    }

    static func branchExists(_ branch: String, in repo: String, env: LoginEnvironment) -> Bool {
        guard isPlausibleRef(branch) else { return false }
        return Repos.runGit(repo, ["show-ref", "--verify", "--quiet", "refs/heads/" + branch], env: env)?.ok == true
    }

    static func config(_ key: String, in repo: String, env: LoginEnvironment) -> String? {
        guard let r = Repos.runGit(repo, ["config", "--get", key], env: env), r.ok else { return nil }
        let v = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    /// 仓库的默认分支：远程 origin 的 HEAD（origin/main）→ init.defaultBranch → main / master → 主工作区当前的分支
    public static func defaultBranch(repo: String, mainBranch: String?, env: LoginEnvironment) -> String? {
        if let r = Repos.runGit(repo, ["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"], env: env), r.ok {
            let ref = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if ref.hasPrefix("refs/remotes/") {
                let short = String(ref.dropFirst("refs/remotes/".count))
                if resolve(short, in: repo, env: env) != nil { return short }
            }
        }
        if let d = config("init.defaultBranch", in: repo, env: env), branchExists(d, in: repo, env: env) { return d }
        for name in ["main", "master"] where branchExists(name, in: repo, env: env) { return name }
        return mainBranch
    }

    /// 基准分支：branch.<分支>.base 里写的（还在的话），否则仓库的默认分支
    static func base(for branch: String?, repo: String, defaultBranch: String?, env: LoginEnvironment) -> (ref: String, fromConfig: Bool)? {
        if let b = branch, let configured = config("branch.\(b).base", in: repo, env: env), isPlausibleRef(configured),
           resolve(configured, in: repo, env: env) != nil {
            return (configured, true)
        }
        return defaultBranch.map { ($0, false) }
    }

    /// 受保护的分支名：常见的主干名字、默认分支、远程 HEAD 指向的分支、init.defaultBranch
    static func protectedBranches(repo: String, defaultBranch: String?, env: LoginEnvironment) -> Set<String> {
        var set = alwaysProtected
        if let d = defaultBranch {
            set.insert(d)
            if let slash = d.firstIndex(of: "/") { set.insert(String(d[d.index(after: slash)...])) }
        }
        if let d = config("init.defaultBranch", in: repo, env: env) { set.insert(d) }
        if let r = Repos.runGit(repo, ["for-each-ref", "--format=%(symref)", "refs/remotes"], env: env), r.ok {
            for line in r.stdout.split(separator: "\n") where line.hasPrefix("refs/remotes/") {
                let rest = line.dropFirst("refs/remotes/".count)
                if let slash = rest.firstIndex(of: "/") { set.insert(String(rest[rest.index(after: slash)...])) }
            }
        }
        return set
    }

    // MARK: 合没合并

    /// 判断 head 合没合进 base，顺便数领先 / 落后。
    /// - 普通合并 / 快进：merge-base --is-ancestor（这里用 rev-list 数出来的“领先 0 个”）；
    ///   刚建好、一次都没提交过的也是领先 0 个，用分支的 reflog 区分（只有“建立”那一条）；
    /// - 变基合并 / cherry-pick：rev-list --cherry-mark 里这边每个提交都标着 =（基准分支里有内容一样的提交）；
    /// - 压缩合并：merge-tree --write-tree 把它合进基准分支，结果的树和基准分支的树一样（git 2.38 起）
    static func mergeState(repo: String, head: String, branch: String?, base: String, squash: Bool,
                           env: LoginEnvironment) -> (state: WorktreeMergeState, ahead: Int?, behind: Int?) {
        guard isOID(head), let baseOID = resolve(base, in: repo, env: env) else { return (.unknown, nil, nil) }
        guard let counts = Repos.runGit(repo, ["rev-list", "--left-right", "--count", "\(baseOID)...\(head)"], env: env, timeout: 20),
              counts.ok else { return (.unknown, nil, nil) }
        let nums = counts.stdout.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" }).compactMap { Int($0) }
        guard nums.count == 2 else { return (.unknown, nil, nil) }
        let behind = nums[0], ahead = nums[1]
        if ahead == 0 {
            // 分支的 reflog 只有“建立”那一条：从来没动过（刚建好）；分离 HEAD 的直接算没有新提交
            guard let b = branch else { return (.noNewCommits, ahead, behind) }
            if let r = Repos.runGit(repo, ["rev-list", "--walk-reflogs", "--count", "refs/heads/" + b], env: env), r.ok,
               let n = Int(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)), n <= 1 {
                return (.noNewCommits, ahead, behind)
            }
            return (.merged, ahead, behind)
        }
        if let r = Repos.runGit(repo, ["rev-list", "--cherry-mark", "--right-only", "--no-merges", "\(baseOID)...\(head)"],
                                env: env, timeout: 30), r.ok {
            let marks = r.stdout.split(separator: "\n").map { $0.first }
            if !marks.isEmpty && marks.allSatisfy({ $0 == "=" }) { return (.upstream, ahead, behind) }
        }
        if squash, let r = Repos.runGit(repo, ["merge-tree", "--write-tree", "--no-messages", baseOID, head], env: env, timeout: 30),
           r.status == 0, !r.timedOut,
           let tree = r.stdout.split(separator: "\n").first.map(String.init), isOID(tree),
           let baseTree = Repos.runGit(repo, ["rev-parse", "--verify", "--quiet", baseOID + "^{tree}"], env: env),
           baseTree.ok, baseTree.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == tree {
            return (.squashMerged, ahead, behind)
        }
        return (.notMerged, ahead, behind)
    }

    /// 能不能做压缩合并的判断
    static func canDetectSquash(repo: String, env: LoginEnvironment) -> Bool {
        guard let git = Repos.usableGit(env), Repos.gitAtLeast(Repos.gitVersion(git, env: env), 2, 38) else { return false }
        return Repos.hasUntrustedMergeDrivers(repo, git: git, env: env) == false
    }

    // MARK: 全部信息

    /// 一个仓库的所有 worktree（不含主工作区）：状态、基准分支、领先落后、合没合并；sizes 为 true 时再量占用的空间（慢一些）。
    /// root 是大肥鱼管家放新 worktree 的地方（标出哪些是自己建的）
    public static func inspect(repo: String, env: LoginEnvironment, sizes: Bool = false, root: String? = nil) -> RepoWorktrees? {
        guard let entries = list(repo: repo, env: env), let main = entries.first else { return nil }
        let mainPath = main.path
        var out = RepoWorktrees(repo: mainPath)
        let linked = entries.filter { !$0.isMain }
        guard !linked.isEmpty else { return out }
        out.defaultBranch = defaultBranch(repo: mainPath, mainBranch: main.branch, env: env)
        out.squashDetection = canDetectSquash(repo: mainPath, env: env)
        let protected = protectedBranches(repo: mainPath, defaultBranch: out.defaultBranch, env: env)
        let squash = out.squashDetection
        let defaultBranch = out.defaultBranch
        let rootReal = root.map { Paths.realpath($0) ?? $0 }
        let results = Locked([Int: WorktreeInfo]())
        let next = Locked(0)
        runWorkers(count: min(4, linked.count), name: "worktrees") { _ in
            while true {
                let i = next.withLock { n -> Int in defer { n += 1 }; return n }
                guard i < linked.count else { break }
                let info = describe(linked[i], repo: mainPath, defaultBranch: defaultBranch, protected: protected, squash: squash,
                                    sizes: sizes, rootReal: rootReal, env: env)
                results.withLock { $0[i] = info }
            }
        }
        let map = results.withLock { $0 }
        out.worktrees = linked.indices.compactMap { map[$0] }
        return out
    }

    static func describe(_ e: WorktreeEntry, repo: String, defaultBranch: String?, protected: Set<String>, squash: Bool,
                         sizes: Bool, rootReal: String?, env: LoginEnvironment) -> WorktreeInfo {
        var w = WorktreeInfo(repo: repo, path: e.path)
        w.head = e.head
        w.branch = e.branch
        w.isDetached = e.isDetached
        w.isLocked = e.isLocked
        w.lockReason = e.lockReason
        w.isPrunable = e.isPrunable
        w.prunableReason = e.prunableReason
        if e.path.contains("/.claude/worktrees/") {
            w.origin = .claudeCode
        } else if let rootReal, Paths.isDescendant(Paths.realpath(e.path) ?? e.path, of: rootReal) {
            w.origin = .dafeiyu
        }
        if let b = e.branch { w.isProtectedBranch = protected.contains(b) }
        // 文件夹都不在了：只剩一条记录，别的都查不了
        guard !e.isPrunable, Paths.isDirectory(e.path) else { return w }
        if let s = Repos.status(e.path, env: env) {
            w.changed = s.changed
            w.untracked = s.untracked
        }
        w.lastActivity = Repos.info(at: e.path)?.lastActivity
        if let base = base(for: e.branch, repo: repo, defaultBranch: defaultBranch, env: env) {
            w.base = base.ref
            w.baseFromConfig = base.fromConfig
            if let head = e.head {
                let m = mergeState(repo: repo, head: head, branch: e.branch, base: base.ref, squash: squash, env: env)
                w.merge = m.state
                w.ahead = m.ahead
                w.behind = m.behind
            }
        }
        // 它的分支就是基准分支本身（比如在 worktree 里检出了 release 分支）：也不删
        if let b = e.branch, let base = w.base, b == base || base.hasSuffix("/" + b) { w.isProtectedBranch = true }
        if sizes {
            let f = SizeCalculator().footprint(of: e.path)
            w.sizeBytes = f.bytes
            w.reclaimableBytes = f.unshared
        }
        return w
    }

    /// 只查一个 worktree（任务卡片上“交给 AI”的那个）；不在这个仓库的 worktree 列表里时为 nil
    public static func inspectOne(path: String, repo: String? = nil, env: LoginEnvironment, root: String? = nil) -> WorktreeInfo? {
        guard let repoPath = repo ?? mainRepo(of: path), let entries = list(repo: repoPath, env: env), let main = entries.first,
              let entry = entries.first(where: { !$0.isMain && same($0.path, path) }) else { return nil }
        let defaultBranch = defaultBranch(repo: main.path, mainBranch: main.branch, env: env)
        return describe(entry, repo: main.path, defaultBranch: defaultBranch,
                        protected: protectedBranches(repo: main.path, defaultBranch: defaultBranch, env: env),
                        squash: canDetectSquash(repo: main.path, env: env), sizes: false,
                        rootReal: root.map { Paths.realpath($0) ?? $0 }, env: env)
    }

    /// 量一个 worktree 占的空间（列表先出来，空间在后台慢慢量）
    public static func measure(_ path: String, cancel: CancelToken? = nil) -> (bytes: Int64, reclaimable: Int64) {
        let f = SizeCalculator().footprint(of: path, cancel: cancel)
        return (f.bytes, f.unshared)
    }

    // MARK: 和基准分支比改了多少

    public struct DiffSummary: Codable, Sendable, Hashable {
        /// 改动的文件数（含还没提交的修改和未跟踪的文件）
        public var files: Int
        public var added: Int
        public var removed: Int
        /// 其中未跟踪（新建还没 git add）的文件，它们的行数不算在 +/- 里
        public var untracked: Int
        public var base: String

        public init(files: Int, added: Int, removed: Int, untracked: Int, base: String) {
            self.files = files
            self.added = added
            self.removed = removed
            self.untracked = untracked
            self.base = base
        }
    }

    /// 从和基准分支分开的地方（merge-base）到现在的工作区：改了几个文件、加了几行、删了几行。
    /// 用 git diff --numstat <merge-base>，包括还没提交的修改；不用外部 diff 程序、不做 textconv（仓库的配置里可能写着命令）
    public static func diffSummary(path: String, base: String, env: LoginEnvironment) -> DiffSummary? {
        guard let baseOID = resolve(base, in: path, env: env),
              let mb = Repos.runGit(path, ["merge-base", baseOID, "HEAD"], env: env), mb.ok else { return nil }
        let fork = mb.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOID(fork), let r = Repos.runGit(path, ["diff", "--numstat", "--no-ext-diff", "--no-textconv", "--no-color", "--no-renames", fork],
                                               env: env, timeout: 30), r.ok else { return nil }
        var s = DiffSummary(files: 0, added: 0, removed: 0, untracked: 0, base: base)
        for line in r.stdout.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 2)
            guard parts.count == 3 else { continue }
            s.files += 1
            s.added += Int(parts[0]) ?? 0
            s.removed += Int(parts[1]) ?? 0
        }
        if let st = Repos.status(path, env: env) {
            s.untracked = st.untracked
            s.files += st.untracked
        }
        return s
    }

    // MARK: 新建

    /// 新建一个 worktree：放在 root/<仓库名>/<名字>，新分支从 base 分出来（不跟踪远程分支），
    /// 在 git config 里记下 branch.<分支>.base（以后拿它判断合没合并），再按 .worktreeinclude 复制被忽略的文件（.env 之类）。
    /// 名字和分支名都只留 [a-z0-9._-]、最长 48 个字符，被占用了加 -2、-3
    public static func create(repo: String, branch requested: String, base requestedBase: String?, root: String,
                              env: LoginEnvironment) throws -> CreatedWorktree {
        guard Repos.usableGit(env) != nil else { throw WorktreeError.gitUnavailable }
        guard let entries = list(repo: repo, env: env), let main = entries.first, !main.isBare else {
            throw Paths.isDirectory(repo) ? WorktreeError.gitUnavailable : WorktreeError.notARepo(repo)
        }
        let mainPath = main.path
        let base: String
        if let b = requestedBase?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty {
            base = b
        } else if let d = defaultBranch(repo: mainPath, mainBranch: main.branch, env: env) {
            base = d
        } else {
            throw WorktreeError.baseNotFound(L("默认分支"))
        }
        guard isPlausibleRef(base) || isOID(base), let baseOID = resolve(base, in: mainPath, env: env) else {
            throw WorktreeError.baseNotFound(base)
        }
        let clean = slug(requested)
        guard !clean.isEmpty else { throw WorktreeError.badName(requested) }
        let repoSlug = slug(Paths.name(mainPath)).isEmpty ? "repo" : slug(Paths.name(mainPath))
        let parent = Paths.join(Paths.expand(root), repoSlug)
        let name = uniqueSlug(clean) { candidate in
            Paths.exists(Paths.join(parent, candidate)) || branchExists(candidate, in: mainPath, env: env)
        }
        let path = Paths.join(parent, name)
        guard Repos.runGit(mainPath, ["check-ref-format", "--branch", name], env: env)?.ok == true else {
            throw WorktreeError.badName(name)
        }
        do {
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        } catch {
            throw WorktreeError.pathTaken(parent)
        }
        guard let r = Repos.runGit(mainPath, ["worktree", "add", "--no-track", "-b", name, "--", path, baseOID], env: env, timeout: 180) else {
            throw WorktreeError.gitUnavailable
        }
        guard r.ok else { throw WorktreeError.gitFailed(firstLine(r)) }
        // 记下基准分支（写的是分支名，不是提交号：基准分支往前走了，比较的也跟着走）
        _ = Repos.runGit(mainPath, ["config", "--local", "branch.\(name).base", base], env: env)
        var out = CreatedWorktree(repo: mainPath, path: path, branch: name, base: base)
        let copied = copyIncludes(from: mainPath, to: path)
        out.copied = copied.copied
        out.skipped = copied.skipped
        return out
    }

    static func firstLine(_ r: ShellResult) -> String {
        if r.timedOut { return L("超时") }
        let text = (r.stderr.isEmpty ? r.stdout : r.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        let line = text.split(separator: "\n").first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") } ?? text.split(separator: "\n").first
        return line.map(String.init) ?? L("退出码 \(r.status)")
    }

    // MARK: .worktreeinclude

    /// 按仓库根目录的 .worktreeinclude（Orca 的约定：一行一个被 git 忽略的相对路径，比如 .env、.env.local）
    /// 把文件 / 文件夹复制进新的 worktree。用 FileManager.copyItem：APFS 上是克隆，几乎不占空间、一下就好。
    /// 只认字面路径（不支持通配符）；不存在的跳过；不往仓库外面读（路径里的符号链接解析完必须还在仓库里），
    /// 也不往 worktree 外面写；目标已经有了就不覆盖
    public static func copyIncludes(from repo: String, to worktree: String) -> (copied: [String], skipped: [String: String]) {
        let file = Paths.join(repo, ".worktreeinclude")
        var st = stat()
        guard lstat(file, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= 64 * 1024,
              let text = try? String(contentsOfFile: file, encoding: .utf8) else { return ([], [:]) }
        let repoReal = Paths.realpath(repo) ?? repo
        let wtReal = Paths.realpath(worktree) ?? worktree
        var copied: [String] = []
        var skipped: [String: String] = [:]
        var seen = Set<String>()
        for raw in text.split(whereSeparator: \.isNewline) {
            var rel = raw.trimmingCharacters(in: .whitespaces)
            if rel.isEmpty || rel.hasPrefix("#") { continue }
            while rel.hasPrefix("./") { rel.removeFirst(2) }
            while rel.count > 1 && rel.hasSuffix("/") { rel.removeLast() }
            guard seen.insert(rel).inserted else { continue }
            let parts = rel.split(separator: "/", omittingEmptySubsequences: false)
            if rel.hasPrefix("/") || rel.hasPrefix("~") || parts.contains("..") || parts.contains("") || parts.contains(".") {
                skipped[rel] = L("只能写仓库里的相对路径")
                continue
            }
            if rel.contains(where: { "*?[".contains($0) }) {
                skipped[rel] = L("不支持通配符，一行写一个路径")
                continue
            }
            if parts.first == ".git" {
                skipped[rel] = L("不复制 .git 里的东西")
                continue
            }
            let src = Paths.join(repo, rel)
            guard Paths.exists(src) else { skipped[rel] = L("不存在"); continue }
            // 路径上任何一段是符号链接、解析到仓库外面的，都不读
            guard let srcReal = Paths.realpath(src), Paths.isDescendant(srcReal, of: repoReal),
                  !Paths.isSameOrDescendant(srcReal, of: Paths.join(repoReal, ".git")) else {
                skipped[rel] = L("指向仓库外面（符号链接），不复制")
                continue
            }
            let dst = Paths.join(worktree, rel)
            if Paths.exists(dst) { skipped[rel] = L("新的 worktree 里已经有了"); continue }
            // 往上找到已经存在的那一层：它解析完必须还在 worktree 里（被跟踪的符号链接可能指到别处）
            var existing = Paths.parent(dst)
            while !Paths.exists(existing) && existing.count > worktree.count { existing = Paths.parent(existing) }
            guard let existingReal = Paths.realpath(existing), Paths.isSameOrDescendant(existingReal, of: wtReal) else {
                skipped[rel] = L("目标位置指向 worktree 外面，不复制")
                continue
            }
            do {
                try FileManager.default.createDirectory(atPath: Paths.parent(dst), withIntermediateDirectories: true)
                try FileManager.default.copyItem(atPath: src, toPath: dst)
                copied.append(rel)
            } catch {
                skipped[rel] = error.localizedDescription
            }
        }
        return (copied, skipped)
    }

    // MARK: 移除

    /// 移除一个 worktree：git worktree remove（不加 --force，除非 force；有没提交的改动时 git 自己会拒绝）。
    /// - requireMerged：必须有“不会丢提交”的证据（合并过或者没有新提交）而且干净才移除——MCP、命令行、批量清理都这样；
    ///   App 里单个移除由用户自己确认，可以是 false
    /// - deleteBranch：移除后顺便删掉分支，但只在有合并的证据、分支不受保护、别的 worktree 没检出它的时候，
    ///   用 git update-ref -d refs/heads/<分支> <原来的提交号>：分支这期间被挪动过就不删
    public static func remove(path rawPath: String, repo: String? = nil, force: Bool = false, deleteBranch: Bool = true,
                              requireMerged: Bool, measure: Bool = true, env: LoginEnvironment) throws -> WorktreeRemoval {
        guard Repos.usableGit(env) != nil else { throw WorktreeError.gitUnavailable }
        var path = Paths.expand(rawPath)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard let repoPath = repo ?? mainRepo(of: path) else { throw WorktreeError.notFound(path) }
        guard let entries = list(repo: repoPath, env: env), let main = entries.first else { throw WorktreeError.notARepo(repoPath) }
        if same(main.path, path) { throw WorktreeError.isMain(path) }
        guard let entry = entries.first(where: { same($0.path, path) }) else { throw WorktreeError.notFound(path) }
        if entry.isLocked { throw WorktreeError.locked(entry.lockReason) }
        let defaultBranch = defaultBranch(repo: main.path, mainBranch: main.branch, env: env)
        let protected = protectedBranches(repo: main.path, defaultBranch: defaultBranch, env: env)
        let info = describe(entry, repo: main.path, defaultBranch: defaultBranch, protected: protected,
                            squash: canDetectSquash(repo: main.path, env: env), sizes: false, rootReal: nil, env: env)
        if !force {
            guard info.statusKnown || entry.isPrunable else { throw WorktreeError.statusUnknown }
            if info.isDirty { throw WorktreeError.dirty(changed: info.changed ?? 0, untracked: info.untracked ?? 0) }
        }
        if requireMerged && !info.merge.losesNoCommits { throw WorktreeError.notMerged(info.merge, base: info.base) }
        var out = WorktreeRemoval(path: entry.path, repo: main.path, branch: entry.branch)
        out.merge = info.merge
        if measure && !entry.isPrunable { out.freedBytes = SizeCalculator().footprint(of: entry.path).unshared }
        if entry.isPrunable {
            // 文件夹已经不在了：只剩记录，prune 掉
            guard let r = Repos.runGit(main.path, ["worktree", "prune"], env: env), r.ok else {
                throw WorktreeError.gitFailed(L("git worktree prune 失败"))
            }
        } else {
            guard let r = Repos.runGit(main.path, ["worktree", "remove"] + (force ? ["--force"] : []) + ["--", entry.path],
                                       env: env, timeout: 120) else { throw WorktreeError.gitUnavailable }
            guard r.ok else { throw WorktreeError.gitFailed(firstLine(r)) }
        }
        guard deleteBranch, let branch = entry.branch, let head = entry.head else { return out }
        if !info.merge.losesNoCommits {
            out.branchKept = L("分支还没合并，留着")
        } else if info.isProtectedBranch {
            out.branchKept = L("\(branch) 是受保护的分支，不删")
        } else if let rest = list(repo: main.path, env: env), rest.contains(where: { $0.branch == branch }) {
            out.branchKept = L("别的 worktree 正检出着 \(branch)，不删")
        } else if Self.deleteBranch(branch, expected: head, repo: main.path, env: env) {
            out.branchDeleted = true
        } else {
            out.branchKept = L("分支在这期间动过（或者删不掉），留着")
        }
        return out
    }

    /// 删分支：git update-ref -d refs/heads/<分支> <原来的提交号>。分支已经不在 expected 上（这期间有人提交、重置过）就不删
    static func deleteBranch(_ branch: String, expected: String, repo: String, env: LoginEnvironment) -> Bool {
        guard isPlausibleRef(branch), isOID(expected) else { return false }
        return Repos.runGit(repo, ["update-ref", "-d", "refs/heads/" + branch, expected], env: env)?.ok == true
    }

    /// git worktree prune：清掉文件夹已经不在的那些记录（锁定的不动）。返回清掉了哪几条
    @discardableResult
    public static func prune(repo: String, env: LoginEnvironment) throws -> [String] {
        guard let before = list(repo: repo, env: env) else { throw WorktreeError.gitUnavailable }
        guard let main = before.first else { throw WorktreeError.notARepo(repo) }
        guard let r = Repos.runGit(main.path, ["worktree", "prune"], env: env), r.ok else {
            throw WorktreeError.gitFailed(L("git worktree prune 失败"))
        }
        let after = Set((list(repo: main.path, env: env) ?? []).map(\.path))
        return before.filter { $0.isPrunable && !after.contains($0.path) }.map(\.path)
    }

    // MARK: 批量清理

    /// 清理“已合并的 worktree”之前的预览：哪些会移除、能腾出多少、哪些留着和为什么
    public struct CleanupPlan: Sendable {
        public var remove: [WorktreeInfo] = []
        public var keep: [(worktree: WorktreeInfo, reason: String)] = []
        /// 文件夹已经不在了，只剩记录（git worktree prune）
        public var stale: [WorktreeInfo] = []
        public var freedBytes: Int64 { remove.reduce(0) { $0 + ($1.reclaimableBytes ?? 0) } }
        public var isEmpty: Bool { remove.isEmpty && stale.isEmpty }
        public init() {}
    }

    /// 只挑干净、有合并证据（合并、变基合并、压缩合并）、没锁定的；没有新提交的留着（可能刚建好、马上要用）
    public static func cleanupPlan(_ repos: [RepoWorktrees]) -> CleanupPlan {
        var plan = CleanupPlan()
        for r in repos {
            for w in r.worktrees {
                if w.isPrunable { plan.stale.append(w); continue }
                if let reason = keepReason(w) { plan.keep.append((w, reason)) } else { plan.remove.append(w) }
            }
        }
        return plan
    }

    /// 批量清理时为什么留着它；nil = 可以移除
    public static func keepReason(_ w: WorktreeInfo) -> String? {
        if w.isLocked { return L("已锁定") + (w.lockReason.map { L("：\($0)") } ?? "") }
        guard w.statusKnown else { return L("查不到 git 状态") }
        if w.isDirty { return L("有 \(w.dirtyCount) 处没提交的改动") }
        switch w.merge {
        case .merged, .upstream, .squashMerged: return nil
        case .noNewCommits: return L("还没有新提交（可能刚建好）")
        case .notMerged: return L("还没合并到 \(w.base ?? L("基准分支"))") + (w.ahead.map { L("（领先 \($0) 个提交）") } ?? "")
        case .unknown: return w.base == nil ? L("找不到基准分支，判断不了") : L("判断不了有没有合并")
        }
    }
}
