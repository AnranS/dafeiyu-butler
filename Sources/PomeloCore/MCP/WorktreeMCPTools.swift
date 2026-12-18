import Foundation

// MCP 里的 git worktree：list_worktrees（只读）、create_worktree、remove_worktree（写）。
// remove_worktree 只移除干净、而且有合并证据的 worktree，永远不加 --force；分支只在合并过、不是主干分支时才删。
// 输出给模型看，原因都是英文。

/// 一个 worktree 的 JSON（MCP 和命令行 --json 共用；字段只增不改）
public struct WorktreeJSON: Encodable, Sendable {
    let path: String
    let branch: String?
    let head: String?
    let detached: Bool?
    let base: String?
    let baseFromConfig: Bool?
    let ahead: Int?
    let behind: Int?
    let changed: Int?
    let untracked: Int?
    let clean: Bool?
    /// merged / upstream（rebase、cherry-pick）/ squashMerged / noNewCommits / notMerged / unknown
    let merge: String
    let locked: Bool?
    let lockReason: String?
    let prunable: Bool?
    let prunableReason: String?
    let size: String?
    let sizeBytes: Int64?
    let reclaimableBytes: Int64?
    let lastActivity: Date?
    /// git / claudeCode（<仓库>/.claude/worktrees）/ dafeiyu（大肥鱼管家的 worktree 位置）
    let origin: String
    let protectedBranch: Bool?
    /// remove_worktree 能不能移除它
    let removable: Bool
    let notRemovableBecause: String?

    public init(_ w: WorktreeInfo) {
        path = w.path
        branch = w.branch
        head = w.head.map { String($0.prefix(12)) }
        detached = w.isDetached ? true : nil
        base = w.base
        baseFromConfig = w.baseFromConfig ? true : nil
        ahead = w.ahead
        behind = w.behind
        changed = w.changed
        untracked = w.untracked
        clean = w.statusKnown ? !w.isDirty : nil
        merge = w.merge.rawValue
        locked = w.isLocked ? true : nil
        lockReason = w.lockReason
        prunable = w.isPrunable ? true : nil
        prunableReason = w.prunableReason
        size = w.sizeBytes.map(ByteFormat.string)
        sizeBytes = w.sizeBytes
        reclaimableBytes = w.reclaimableBytes
        lastActivity = w.lastActivity
        origin = w.origin.rawValue
        protectedBranch = w.isProtectedBranch ? true : nil
        let why = WorktreeJSON.blocker(w)
        removable = why == nil
        notRemovableBecause = why
    }

    /// remove_worktree 为什么不移除它（英文）；nil = 可以移除
    static func blocker(_ w: WorktreeInfo) -> String? {
        if w.isPrunable { return "its folder is gone; only git's record is left (the user can prune it in Dafeiyu or with git worktree prune)" }
        if w.isLocked { return "locked" + (w.lockReason.map { ": \($0)" } ?? "") }
        guard w.statusKnown else { return "git status could not be read" }
        if w.isDirty { return "uncommitted changes (\(w.changed ?? 0) changed, \(w.untracked ?? 0) untracked)" }
        switch w.merge {
        case .merged, .upstream, .squashMerged, .noNewCommits: return nil
        case .notMerged: return "not merged into \(w.base ?? "its base branch")" + (w.ahead.map { " (\($0) commits ahead)" } ?? "")
        case .unknown: return w.base == nil ? "no base branch found, cannot tell whether it is merged" : "merge state unknown"
        }
    }
}

public struct RepoWorktreesJSON: Encodable, Sendable {
    let repo: String
    let defaultBranch: String?
    let squashMergeDetection: Bool
    let worktrees: [WorktreeJSON]

    public init(_ r: RepoWorktrees) {
        repo = r.repo
        defaultBranch = r.defaultBranch
        squashMergeDetection = r.squashDetection
        worktrees = r.worktrees.map(WorktreeJSON.init)
    }
}

extension PomeloMCP {
    static func worktreeTools(_ settings: @escaping @Sendable () -> PomeloMCPSettings) -> [MCPTool] {
        [listWorktrees(settings), createWorktree(settings), removeWorktree(settings)]
    }

    static func gitEnv(_ settings: PomeloMCPSettings) -> LoginEnvironment { settings.environment ?? LoginEnvironment.current() }

    /// 参数里的路径 → 主仓库（可以是仓库、它的 worktree，或者里面的任何一个文件夹）
    public static func repoArgument(_ raw: String) throws -> String {
        var path = Paths.expand(raw)
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        guard Paths.isDirectory(path) else { throw MCPToolError("Not a folder: \(raw)") }
        guard let main = Worktrees.repo(containing: path) else {
            throw MCPToolError("Not inside a git repository: \(raw)")
        }
        return main
    }

    /// 项目目录里有 worktree 的仓库（主仓库，去重）
    public static func reposWithWorktrees(roots: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for r in loadRepos(roots: roots, useCache: true) {
            guard let main = r.isWorktree ? Worktrees.mainRepo(of: r.path) : r.path else { continue }
            let key = Paths.realpath(main) ?? main
            guard seen.insert(key).inserted, Worktrees.linkedCount(repo: main) > 0 else { continue }
            out.append(main)
        }
        return out
    }

    // MARK: - list_worktrees

    struct WorktreesOut: Encodable {
        let worktreeRoot: String
        let repos: [RepoWorktreesJSON]
        let note: String?
    }

    static func listWorktrees(_ settings: @escaping @Sendable () -> PomeloMCPSettings) -> MCPTool {
        MCPTool(
            name: "list_worktrees", title: L("worktree 列表"),
            description: """
            Git worktrees of one repository, or of every repository in the user's project folders that has any. For each linked \
            worktree: path, branch, base branch (git config branch.<name>.base, else the repository's default branch), commits \
            ahead/behind the base, uncommitted changes, whether it is merged into the base (merged, upstream = rebase/cherry-pick \
            merged, squashMerged, noNewCommits, notMerged, unknown), locked/prunable state, last activity, who created it \
            (Claude Code's .claude/worktrees, Dafeiyu's worktree folder, or plain git) and whether remove_worktree may remove it. \
            Read-only: git runs without hooks, fsmonitor, repo-defined filters or network.
            """,
            inputSchema: MCPSchema.object([
                "repo": MCPSchema.string("A repository path, one of its worktrees, or any folder inside it (~ is expanded). Omit to list every repository with worktrees."),
                "include_sizes": MCPSchema.boolean("Also measure each worktree's disk usage and how much removing it would free (slower). Default false."),
            ])
        ) { args in
            let s = settings()
            let env = gitEnv(s)
            let repos = try args.string("repo").map { [try repoArgument($0)] } ?? reposWithWorktrees(roots: s.projectRoots)
            let sizes = args.bool("include_sizes") ?? false
            var out: [RepoWorktreesJSON] = []
            var failed: [String] = []
            for repo in repos {
                if let r = Worktrees.inspect(repo: repo, env: env, sizes: sizes, root: s.worktreeRoot) {
                    out.append(RepoWorktreesJSON(r))
                } else {
                    failed.append(repo)
                }
            }
            var notes: [String] = []
            if !failed.isEmpty {
                notes.append("git could not be run safely in: \(failed.joined(separator: ", ")) (Command Line Tools missing, or the repository config has commands that cannot be disabled).")
            }
            if args.string("repo") == nil && repos.isEmpty { notes.append("No repository in the project folders has linked worktrees.") }
            return try .json(WorktreesOut(worktreeRoot: s.worktreeRoot, repos: out, note: notes.isEmpty ? nil : notes.joined(separator: " ")))
        }
    }

    // MARK: - create_worktree

    struct CreatedOut: Encodable {
        let worktree: CreatedWorktree
        let note: String
    }

    static func createWorktree(_ settings: @escaping @Sendable () -> PomeloMCPSettings) -> MCPTool {
        MCPTool(
            name: "create_worktree", title: L("新建 worktree"),
            description: """
            Create a new branch and a git worktree for it in the user's standard worktree folder (<worktree root>/<repo>/<name>, \
            ~/worktrees by default) and return its path. The branch name is sanitized to [a-z0-9._-] (max 48 characters) and gets \
            a -2, -3… suffix if taken; it starts from `base` (default: the repository's default branch) without tracking a remote, \
            and the base is recorded in git config branch.<name>.base so merge detection compares against it later. Files listed \
            in the repository's .worktreeinclude (gitignored files such as .env) are copied in. Work in the returned path.
            """,
            inputSchema: MCPSchema.object([
                "repo": MCPSchema.string("The repository (or any folder inside it)."),
                "branch": MCPSchema.string("Name for the new branch, e.g. \"fix-login-timeout\"."),
                "base": MCPSchema.string("Branch or commit to start from (default: the repository's default branch, e.g. origin/main or main)."),
            ], required: ["repo", "branch"]),
            annotations: MCPToolAnnotations(readOnly: false, destructive: false, idempotent: false)
        ) { args in
            let s = settings()
            guard let rawRepo = args.string("repo") else { throw MCPToolError("`repo` is required.") }
            guard let branch = args.string("branch") else { throw MCPToolError("`branch` is required.") }
            let repo = try repoArgument(rawRepo)
            do {
                let w = try Worktrees.create(repo: repo, branch: branch, base: args.string("base"), root: s.worktreeRoot, env: gitEnv(s))
                var note = "Created branch \(w.branch) from \(w.base) at \(w.path)."
                if !w.copied.isEmpty { note += " Copied from .worktreeinclude: \(w.copied.joined(separator: ", "))." }
                return try .json(CreatedOut(worktree: w, note: note))
            } catch let e as WorktreeError {
                throw MCPToolError(e.english)
            }
        }
    }

    // MARK: - remove_worktree

    struct RemovedOut: Encodable {
        let removal: WorktreeRemoval
        let note: String
    }

    static func removeWorktree(_ settings: @escaping @Sendable () -> PomeloMCPSettings) -> MCPTool {
        MCPTool(
            name: "remove_worktree", title: L("移除 worktree"),
            description: """
            Remove a linked git worktree (git worktree remove, never --force) — only when it has no uncommitted changes AND is \
            merged into its base branch (merged, rebase/cherry-pick merged, squash merged) or has no new commits; otherwise it \
            refuses and says why. Its branch is then deleted too (delete_branch, default true) unless it is main/master/the \
            default branch or moved in the meantime. Call list_worktrees first to see which worktrees are removable.
            """,
            inputSchema: MCPSchema.object([
                "path": MCPSchema.string("Path of the worktree to remove (from list_worktrees)."),
                "delete_branch": MCPSchema.boolean("Also delete its branch when it is merged (default true)."),
            ], required: ["path"]),
            annotations: MCPToolAnnotations(readOnly: false, destructive: true, idempotent: true)
        ) { args in
            let s = settings()
            guard let raw = args.string("path") else { throw MCPToolError("`path` is required.") }
            var path = Paths.expand(raw)
            while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
            do {
                let r = try Worktrees.remove(path: path, force: false, deleteBranch: args.bool("delete_branch") ?? true,
                                             requireMerged: true, env: gitEnv(s))
                var note = "Removed the worktree at \(r.path)."
                if let b = r.branch {
                    note += r.branchDeleted ? " Deleted branch \(b)." : " Kept branch \(b)."
                }
                if r.freedBytes > 0 { note += " About \(ByteFormat.string(r.freedBytes)) freed." }
                return try .json(RemovedOut(removal: r, note: note))
            } catch let e as WorktreeError {
                throw MCPToolError(e.english)
            }
        }
    }
}
