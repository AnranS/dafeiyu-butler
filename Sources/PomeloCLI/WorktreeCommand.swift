import Foundation
import PomeloCore

/// `dafeiyu worktree`：git worktree 的列表、新建、移除（和 App、MCP 用同一套规则：只移除干净、合并过的，不加 --force）
enum WorktreeCommand {
    static let usage = L("""
      worktree [list] [仓库]  git worktree：分支、基准分支、领先 / 落后、没提交的改动、合没合并（含变基、压缩合并）、占用的空间
                             （不写仓库：当前目录所在的仓库；不在仓库里就列出项目目录里所有有 worktree 的仓库）
      worktree add <仓库> <分支名> [--base 分支]
                             新建分支和 worktree，放在 设置 › 开发 里的 worktree 位置（默认 ~/worktrees/<仓库>/<名字>），
                             复制 .worktreeinclude 里列的被忽略文件
      worktree remove <路径> [--keep-branch]
                             移除一个干净、已经合并的 worktree，顺便删掉已合并的分支（main、master、默认分支永远不删）；
                             有没提交的改动或者没合并时拒绝
    """)

    static func run(_ args: [String], json: Bool) {
        var rest = args
        let sub = rest.first.map { $0.hasPrefix("-") ? "list" : $0.lowercased() } ?? "list"
        if let first = rest.first, !first.hasPrefix("-"), ["list", "ls", "add", "new", "create", "remove", "rm", "help", "-h", "--help"].contains(first.lowercased()) {
            rest.removeFirst()
        }
        let opts = Options(rest)
        let env = LoginEnvironment.current()
        let settings = MCPCommand.settings()
        switch sub {
        case "add", "new", "create": add(opts, settings: settings, env: env, json: json)
        case "remove", "rm": remove(opts, env: env, json: json)
        case "help", "-h", "--help": print(usage)
        default:
            // 第一个参数不是子命令：当成 list 的仓库路径
            list(sub == "list" || sub == "ls" ? opts.positional.first : args.first, settings: settings, env: env, json: json)
        }
    }

    static func fail(_ message: String, json: Bool) -> Never { TasksCommand.fail(message, json: json) }

    /// --base 分支 这样带值的选项、--keep-branch 这样的开关，其余是位置参数
    struct Options {
        var values: [String: String] = [:]
        var flags = Set<String>()
        var positional: [String] = []

        init(_ args: [String]) {
            var i = 0
            while i < args.count {
                let a = args[i]
                if a == "--base", i + 1 < args.count {
                    values[a] = args[i + 1]
                    i += 2
                } else if a.hasPrefix("--") {
                    flags.insert(a)
                    i += 1
                } else {
                    positional.append(a)
                    i += 1
                }
            }
        }

        func value(_ k: String) -> String? { values[k] }
    }

    static func repo(_ raw: String, json: Bool) -> String {
        do { return try PomeloMCP.repoArgument(raw) } catch { fail("\(error)", json: json) }
    }

    // MARK: list

    struct ListOut: Encodable {
        let schema = JSONOut.schema
        let worktreeRoot: String
        let repos: [RepoWorktreesJSON]
    }

    static func list(_ raw: String?, settings: PomeloMCPSettings, env: LoginEnvironment, json: Bool) {
        let repos: [String]
        if let raw {
            repos = [repo(Paths.expand(raw), json: json)]
        } else if let here = Worktrees.repo(containing: FileManager.default.currentDirectoryPath) {
            repos = [here]
        } else {
            repos = PomeloMCP.reposWithWorktrees(roots: settings.projectRoots)
        }
        let results = repos.compactMap { Worktrees.inspect(repo: $0, env: env, sizes: true, root: settings.worktreeRoot) }
        if json {
            JSONOut.emit(ListOut(worktreeRoot: settings.worktreeRoot, repos: results.map(RepoWorktreesJSON.init)))
            return
        }
        if results.isEmpty {
            print(L("没有找到 worktree（新建：dafeiyu worktree add <仓库> <分支名>）"))
            return
        }
        for r in results {
            print("\n== \(Paths.display(r.repo))" + (r.defaultBranch.map { L("  默认分支 \($0)") } ?? ""))
            if r.worktrees.isEmpty { print(L("  （没有别的 worktree）")) }
            for w in r.worktrees {
                var flags: [String] = [w.merge.title]
                if w.isDirty { flags.append(L("\(w.dirtyCount) 处改动")) }
                if let a = w.ahead, a > 0 { flags.append("↑\(a)") }
                if let b = w.behind, b > 0 { flags.append("↓\(b)") }
                if w.isLocked { flags.append(L("已锁定")) }
                if w.isPrunable { flags.append(L("文件夹不在了")) }
                let size = w.sizeBytes.map(ByteFormat.string) ?? ""
                print("  \(pad(w.label, 28)) \(pad(w.base.map { "← " + $0 } ?? "", 16)) \(pad(flags.joined(separator: " "), 22)) \(pad(size, 9)) \(DateText.relative(w.lastActivity))  \(Paths.display(w.path))")
            }
        }
    }

    // MARK: add

    struct AddOut: Encodable {
        let schema = JSONOut.schema
        let worktree: CreatedWorktree
    }

    static func add(_ o: Options, settings: PomeloMCPSettings, env: LoginEnvironment, json: Bool) {
        guard o.positional.count >= 2 else { fail(L("用法：dafeiyu worktree add <仓库> <分支名> [--base 分支]"), json: json) }
        let repoPath = repo(o.positional[0], json: json)
        do {
            let w = try Worktrees.create(repo: repoPath, branch: o.positional[1], base: o.value("--base"), root: settings.worktreeRoot, env: env)
            if json { JSONOut.emit(AddOut(worktree: w)); return }
            print(L("已新建  \(w.branch)（从 \(w.base) 分出来）  \(w.path)"))
            if !w.copied.isEmpty { print(L("复制了  \(w.copied.joined(separator: L("、")))")) }
            for (rel, why) in w.skipped.sorted(by: { $0.key < $1.key }) { print(L("没复制  \(rel)：\(why)")) }
        } catch {
            fail("\(error)", json: json)
        }
    }

    // MARK: remove

    struct RemoveOut: Encodable {
        let schema = JSONOut.schema
        let removal: WorktreeRemoval
    }

    static func remove(_ o: Options, env: LoginEnvironment, json: Bool) {
        guard let raw = o.positional.first else { fail(L("用法：dafeiyu worktree remove <路径> [--keep-branch]"), json: json) }
        do {
            let r = try Worktrees.remove(path: Paths.expand(raw), force: false, deleteBranch: !o.flags.contains("--keep-branch"),
                                         requireMerged: true, env: env)
            if json { JSONOut.emit(RemoveOut(removal: r)); return }
            print(L("已移除  \(Paths.display(r.path))（约腾出 \(ByteFormat.string(r.freedBytes))）"))
            if let b = r.branch {
                print(r.branchDeleted ? L("删掉了分支 \(b)") : L("分支 \(b) 留着：\(r.branchKept ?? L("按要求保留"))"))
            }
        } catch {
            fail("\(error)", json: json)
        }
    }
}
