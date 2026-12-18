import AppKit
import Observation
import PomeloCore
import SwiftUI

// “项目”页上的 worktree：每个仓库下面展开看它的 worktree（分支、基准分支、领先落后、改动、合没合并、大小、最近活动），
// 打开、移除；“清理 worktree…”先列出会移除哪些、腾出多少、哪些留着和为什么，确认了再一个个移除（移除前再核对一遍）。
// git 都在后台线程上跑（见 PomeloCore 的 Worktrees），展开时才查，不轮询。

/// 一个仓库的 worktree 查到哪了
struct RepoWorktreesState {
    var loading = false
    var result: RepoWorktrees?
    var error: String?
}

/// 等用户确认的单个移除：先确认一次；有没提交的改动时再确认一次（会用 --force，改动找不回来）
struct WorktreeRemovalRequest: Identifiable {
    enum Stage { case confirm, dirty }
    let id = UUID()
    let worktree: WorktreeInfo
    var stage: Stage = .confirm
}

/// “新建 worktree…”
struct NewWorktreeRequest: Identifiable {
    let id = UUID()
    let repo: String
    let name: String
}

extension ReposModel {
    private var cachedEnv: LoginEnvironment? { app.devEnv.env }
    var worktreeRoot: String { app.prefs.worktreeRoot }

    // MARK: 有哪些仓库带着 worktree

    /// 数一遍每个仓库的 .git/worktrees（只读文件夹，不跑 git），再把 worktree 那几行挂到主仓库下面
    func refreshWorktreeIndex() {
        guard !sample else { return }
        let list = repos
        Task.detached(priority: .utility) {
            var byReal: [String: String] = [:]
            var counts: [String: Int] = [:]
            for r in list where !r.isWorktree {
                byReal[Paths.realpath(r.path) ?? r.path] = r.path
                let n = Worktrees.linkedCount(repo: r.path)
                if n > 0 { counts[r.path] = n }
            }
            var parents: [String: String] = [:]
            for r in list where r.isWorktree {
                if let main = Worktrees.mainRepo(of: r.path), let p = byReal[Paths.realpath(main) ?? main] { parents[r.path] = p }
            }
            let foundCounts = counts, foundParents = parents
            await MainActor.run {
                if self.worktreeCounts != foundCounts { self.worktreeCounts = foundCounts }
                if self.worktreeParents != foundParents { self.worktreeParents = foundParents }
            }
        }
    }

    func toggleWorktrees(_ repo: String) {
        withAnimation(Motion.ease) {
            if expandedWorktrees.contains(repo) {
                expandedWorktrees.remove(repo)
            } else {
                expandedWorktrees.insert(repo)
                if worktreeStates[repo]?.result == nil { loadWorktrees(repo) }
            }
        }
    }

    // MARK: 查

    /// 查一个仓库的 worktree：先出列表（状态、合没合并），占用的空间再在后台一个个量
    func loadWorktrees(_ repo: String) {
        guard !sample, worktreeStates[repo]?.loading != true else { return }
        worktreeStates[repo, default: RepoWorktreesState()].loading = true
        worktreeStates[repo]?.error = nil
        let cached = cachedEnv, root = worktreeRoot
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            let result = Worktrees.inspect(repo: repo, env: env, sizes: false, root: root)
            await MainActor.run {
                self.worktreeStates[repo]?.loading = false
                if let result {
                    self.worktreeStates[repo]?.result = result
                    let n = result.worktrees.count
                    if n == 0 { self.worktreeCounts[repo] = nil } else { self.worktreeCounts[repo] = n }
                } else {
                    self.worktreeStates[repo]?.error = L("没法安全地运行 git：没装命令行开发者工具，或者这个仓库的配置里有没法关掉的命令")
                }
            }
            guard let result else { return }
            for w in result.worktrees where !w.isPrunable {
                let size = Worktrees.measure(w.path)
                await MainActor.run {
                    guard let i = self.worktreeStates[repo]?.result?.worktrees.firstIndex(where: { $0.path == w.path }) else { return }
                    self.worktreeStates[repo]?.result?.worktrees[i].sizeBytes = size.bytes
                    self.worktreeStates[repo]?.result?.worktrees[i].reclaimableBytes = size.reclaimable
                }
            }
        }
    }

    func showWorktreeNotice(_ text: String, failure: Bool = false) {
        worktreeNotice = text
        worktreeNoticeIsFailure = failure
    }

    // MARK: 移除一个

    func requestRemove(_ w: WorktreeInfo) {
        if w.isLocked {
            showWorktreeNotice(L("“\(w.label)”被锁定了") + (w.lockReason.map { L("：\($0)") } ?? "") + L("。先在终端里 git worktree unlock 再移除"), failure: true)
            return
        }
        worktreeRemoval = WorktreeRemovalRequest(worktree: w)
    }

    /// 第一次确认之后：有改动的再问一次
    func confirmRemoval(_ r: WorktreeRemovalRequest) {
        if r.stage == .confirm && (r.worktree.isDirty || !r.worktree.statusKnown) && !r.worktree.isPrunable {
            // 等第一个确认框收起来再弹第二个
            worktreeRemoval = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                var next = r
                next.stage = .dirty
                self?.worktreeRemoval = next
            }
            return
        }
        worktreeRemoval = nil
        performRemove(r.worktree, force: r.stage == .dirty)
    }

    func performRemove(_ w: WorktreeInfo, force: Bool) {
        let cached = cachedEnv
        let repo = w.repo
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            let outcome = Result { try Worktrees.remove(path: w.path, repo: repo, force: force, deleteBranch: true, requireMerged: false, env: env) }
            await MainActor.run {
                switch outcome {
                case .success(let r):
                    var text = L("已移除 \(w.label)")
                    if r.freedBytes > 0 { text += L("，腾出约 \(ByteFormat.string(r.freedBytes))") }
                    if let b = r.branch { text += r.branchDeleted ? L("；分支 \(b) 已合并，一起删了") : L("；分支 \(b) 留着（\(r.branchKept ?? "")）") }
                    self.showWorktreeNotice(text)
                case .failure(let e):
                    self.showWorktreeNotice((e as? WorktreeError)?.description ?? e.localizedDescription, failure: true)
                }
                self.loadWorktrees(repo)
            }
        }
    }

    /// git worktree prune：清掉文件夹已经不在的记录
    func pruneWorktrees(_ repo: String) {
        let cached = cachedEnv
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            let outcome = Result { try Worktrees.prune(repo: repo, env: env) }
            await MainActor.run {
                switch outcome {
                case .success(let list): self.showWorktreeNotice(L("清掉了 \(list.count) 条失效的 worktree 记录"))
                case .failure(let e): self.showWorktreeNotice((e as? WorktreeError)?.description ?? e.localizedDescription, failure: true)
                }
                self.loadWorktrees(repo)
            }
        }
    }

    // MARK: 新建

    func createWorktree(repo: String, branch: String, base: String?) {
        let cached = cachedEnv, root = worktreeRoot
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            let outcome = Result { try Worktrees.create(repo: repo, branch: branch, base: base, root: root, env: env) }
            await MainActor.run {
                switch outcome {
                case .success(let w):
                    var text = L("已新建 \(w.branch)（从 \(w.base) 分出来）：\(Paths.display(w.path))")
                    if !w.copied.isEmpty { text += L("；复制了 \(w.copied.joined(separator: L("、")))") }
                    self.showWorktreeNotice(text)
                    self.worktreeCounts[repo, default: 0] += 1
                    self.expandedWorktrees.insert(repo)
                    self.loadWorktrees(repo)
                case .failure(let e):
                    self.showWorktreeNotice((e as? WorktreeError)?.description ?? e.localizedDescription, failure: true)
                }
            }
        }
    }

    // MARK: 批量清理

    /// repos 为 nil：所有带 worktree 的仓库
    func startCleanup(repos scope: [String]?) {
        let list = scope ?? worktreeCounts.keys.sorted()
        let cleanup = WorktreeCleanupModel(repos: list, scopeName: scope?.count == 1 ? scope.map { Paths.name($0[0]) } : nil)
        worktreeCleanup = cleanup
        guard !sample else { return }
        let cached = cachedEnv, root = worktreeRoot
        let token = cleanup.cancel
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            var results: [RepoWorktrees] = []
            var failed: [String] = []
            for repo in list {
                if token.isCancelled { return }
                if let r = Worktrees.inspect(repo: repo, env: env, sizes: true, root: root) { results.append(r) } else { failed.append(repo) }
            }
            let plan = Worktrees.cleanupPlan(results)
            let failedRepos = failed
            await MainActor.run { cleanup.ready(plan, failedRepos: failedRepos) }
        }
    }

    func runCleanup(_ c: WorktreeCleanupModel) {
        let items = c.plan.remove.filter { c.selected.contains($0.path) }
        let staleRepos = c.pruneStale ? Array(Set(c.plan.stale.map { $0.repo })).sorted() : []
        guard !items.isEmpty || !staleRepos.isEmpty else { return }
        c.begin(total: items.count + staleRepos.count)
        let cached = cachedEnv
        let token = c.cancel
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            for (i, w) in items.enumerated() {
                if token.isCancelled { break }
                // 移除前再核对一遍：这期间有了新改动、分支被挪过、不再是“已合并”，都不动
                let outcome = Result { try Worktrees.remove(path: w.path, repo: w.repo, force: false, deleteBranch: true, requireMerged: true, env: env) }
                await MainActor.run {
                    switch outcome {
                    case .success(let r): c.removed.append(r)
                    case .failure(let e): c.skipped.append((w, (e as? WorktreeError)?.description ?? e.localizedDescription))
                    }
                    c.progress = i + 1
                }
            }
            for repo in staleRepos where !token.isCancelled {
                let pruned = (try? Worktrees.prune(repo: repo, env: env)) ?? []
                await MainActor.run {
                    c.pruned += pruned
                    c.progress += 1
                }
            }
            await MainActor.run {
                c.finish()
                let freed = c.removed.reduce(Int64(0)) { $0 + $1.freedBytes }
                if !c.removed.isEmpty {
                    var report = RemovalReport()
                    report.freedBytes = freed
                    report.removedCount = c.removed.count
                    self.app.recordCleanup(module: LKey("清理 worktree"), report: report, items: c.removed.count)
                }
                for repo in Set(items.map(\.repo) + staleRepos) where self.worktreeStates[repo] != nil { self.loadWorktrees(repo) }
                self.refreshWorktreeIndex()
            }
        }
    }
}

/// “清理 worktree…”的预览和结果
@MainActor
@Observable
final class WorktreeCleanupModel: Identifiable {
    enum Phase { case scanning, preview, running, done }

    let id = UUID()
    let repos: [String]
    /// 只清理一个仓库时是它的名字
    let scopeName: String?
    private(set) var phase: Phase = .scanning
    private(set) var plan = Worktrees.CleanupPlan()
    private(set) var failedRepos: [String] = []
    var selected: Set<String> = []
    /// 顺便清掉失效的记录（git worktree prune）
    var pruneStale = true
    private(set) var total = 0
    var progress = 0
    var removed: [WorktreeRemoval] = []
    var pruned: [String] = []
    var skipped: [(worktree: WorktreeInfo, reason: String)] = []
    @ObservationIgnored let cancel = CancelToken()

    init(repos: [String], scopeName: String?) {
        self.repos = repos
        self.scopeName = scopeName
    }

    func ready(_ plan: Worktrees.CleanupPlan, failedRepos: [String]) {
        self.plan = plan
        self.failedRepos = failedRepos
        selected = Set(plan.remove.map(\.path))
        phase = .preview
    }

    func begin(total: Int) {
        self.total = total
        progress = 0
        phase = .running
    }

    func finish() { phase = .done }

    var selectedItems: [WorktreeInfo] { plan.remove.filter { selected.contains($0.path) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + ($1.reclaimableBytes ?? 0) } }
    var freedBytes: Int64 { removed.reduce(0) { $0 + $1.freedBytes } }
    var canRun: Bool { !selectedItems.isEmpty || (pruneStale && !plan.stale.isEmpty) }
}

// MARK: - 视图

/// 仓库名旁边的“⑂ 3 ›”：展开 / 收起它的 worktree
struct WorktreeToggle: View {
    let count: Int
    let expanded: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 9.5, weight: .semibold))
                Text(L("\(count) 个 worktree")).font(.geist(10.5, .medium))
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .foregroundStyle(expanded ? Theme.accent : Theme.ink2)
            .padding(.horizontal, 7)
            .frame(height: 19)
            .background(expanded ? Theme.accent.opacity(0.14) : Theme.raised, in: shape)
            .overlay(shape.strokeBorder(expanded ? Theme.accent.opacity(0.3) : Theme.line, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(expanded ? L("收起 worktree") : L("展开看它的 worktree"))
        .accessibilityLabel(L("\(count) 个 worktree"))
    }
}

/// 列表上面的一行：几个仓库带着 worktree、一共几个，和“清理 worktree…”
struct WorktreeSummaryBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.repos
        let total = m.worktreeCounts.values.reduce(0, +)
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3)
            Text("\(m.worktreeCounts.count) 个仓库带着 worktree，一共 \(total) 个").font(.uiCallout).foregroundStyle(Theme.ink2)
            Spacer()
            Button("清理 worktree…") { m.startCleanup(repos: nil) }
                .help(L("找出所有干净、已经合并的 worktree，先看一遍再移除"))
        }
    }
}

/// 展开后的 worktree 列表
struct RepoWorktreeList: View {
    @Environment(AppModel.self) private var model
    let repo: String

    var body: some View {
        let m = model.repos
        let state = m.worktreeStates[repo]
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("worktree").font(.geist(11.5, .semibold)).foregroundStyle(Theme.ink2)
                if let base = state?.result?.defaultBranch {
                    Text("默认基准 \(base)").font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                }
                if state?.loading == true { ProgressView().controlSize(.mini) }
                Spacer()
                let stale = state?.result?.worktrees.filter(\.isPrunable).count ?? 0
                if stale > 0 {
                    Button("清掉 \(stale) 条失效记录") { m.pruneWorktrees(repo) }
                        .buttonStyle(StudioButtonStyle(kind: .quiet))
                        .help(L("文件夹已经不在了，只剩 git 里的记录（git worktree prune）"))
                }
                Button("清理已合并的…") { m.startCleanup(repos: [repo]) }
                    .buttonStyle(StudioButtonStyle(kind: .quiet))
                Button { m.loadWorktrees(repo) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(StudioButtonStyle(kind: .quiet))
                    .help(L("重新查一遍"))
                    .disabled(state?.loading == true)
            }
            .padding(.vertical, 6)
            if let error = state?.error {
                Label(error, systemImage: "exclamationmark.triangle").font(.uiCaption).foregroundStyle(Theme.warn)
                    .padding(.vertical, 6)
            } else if let r = state?.result {
                if r.worktrees.isEmpty {
                    Text("没有别的 worktree 了。").font(.uiCaption).foregroundStyle(Theme.ink3).padding(.vertical, 6)
                }
                ForEach(r.worktrees) { w in
                    WorktreeRow(worktree: w)
                    if w.id != r.worktrees.last?.id { Divider().overlay(Theme.line) }
                }
            } else {
                Text("正在查 worktree 的改动和合并情况…").font(.uiCaption).foregroundStyle(Theme.ink3).padding(.vertical, 6)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.overlay(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .padding(.leading, 28)
        .padding(.trailing, 16)
        .padding(.bottom, 12)
    }
}

/// 一个 worktree：分支、基准、状态标签、大小、最近活动、操作
struct WorktreeRow: View {
    @Environment(AppModel.self) private var model
    let worktree: WorktreeInfo
    @State private var hover = false

    var body: some View {
        let m = model.repos
        let w = worktree
        HStack(spacing: 12) {
            Image(systemName: w.isDetached ? "circle.dotted" : "arrow.triangle.branch")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3).frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: w.label).font(.geistMono(12, .medium)).lineLimit(1)
                    if let base = w.base {
                        Text(verbatim: "← \(base)").font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1)
                            .help(w.baseFromConfig ? L("基准分支（git config branch.\(w.branch ?? "").base）") : L("基准分支：仓库的默认分支"))
                    }
                    WorktreeBadges(worktree: w)
                }
                Text(Paths.display(w.path)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let size = w.sizeBytes {
                Text(ByteFormat.string(size)).font(.geistMono(11)).foregroundStyle(Theme.ink3)
                    .help(L("能腾出约 \(ByteFormat.string(w.reclaimableBytes ?? 0))（只算没有别处硬链接的文件）"))
            } else if !w.isPrunable {
                ProgressView().controlSize(.mini).help(L("正在量占用的空间"))
            }
            Text(DateText.relative(w.lastActivity)).font(.uiCaption).foregroundStyle(Theme.ink3).frame(minWidth: 52, alignment: .trailing)
            HStack(spacing: 4) {
                if !w.isPrunable {
                    Button("打开") { m.open(w.path) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                        .help(L("用 \(m.editor?.name ?? L("默认应用")) 打开"))
                    Button { m.openInTerminal(w.path) } label: { Image(systemName: "terminal") }
                        .buttonStyle(StudioButtonStyle(kind: .quiet)).help(L("在 \(m.terminal?.name ?? L("终端")) 里打开"))
                }
                Menu {
                    if !w.isPrunable {
                        Section("打开") {
                            ForEach(m.editors) { e in Button("用 \(e.name) 打开") { m.open(w.path, with: e) } }
                            Button("在“终端”页里打开") { model.terminals.openWorkspace(w.path) }
                            Button("在终端里运行 Claude Code") { m.openClaude(w.path) }
                            Button("在访达中显示") { m.reveal(w.path) }
                        }
                    }
                    Button("复制路径") { m.copyPath(w.path) }
                    Divider()
                    if w.isPrunable {
                        Button("清掉失效记录") { m.pruneWorktrees(w.repo) }
                    } else {
                        Button("移除…", role: .destructive) { m.requestRemove(w) }.disabled(w.isLocked)
                    }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            .opacity(hover ? 1 : 0.7)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { if !w.isPrunable { m.open(w.path) } }
    }
}

/// 状态标签：合并、改动、领先落后、锁定、谁建的
struct WorktreeBadges: View {
    let worktree: WorktreeInfo

    var body: some View {
        let w = worktree
        HStack(spacing: 4) {
            if w.isPrunable {
                Pill(text: L("文件夹不在了"), color: Theme.danger).help(w.prunableReason ?? "")
            } else {
                if w.isDirty { Pill(text: L("\(w.dirtyCount) 处改动"), color: Theme.warn) }
                switch w.merge {
                case .merged, .upstream, .squashMerged: Pill(text: w.merge.title, color: Theme.ok)
                case .noNewCommits: Pill(text: w.merge.title)
                case .notMerged, .unknown: EmptyView()
                }
                if let a = w.ahead, a > 0, !w.merge.isMerged { Pill(text: "↑\(a)", color: Theme.accent).help(L("比基准分支多 \(a) 个提交")) }
                if let b = w.behind, b > 0 { Pill(text: "↓\(b)", color: Theme.sky).help(L("基准分支上有 \(b) 个它还没有的提交")) }
                if w.isLocked { Pill(text: L("已锁定"), color: Theme.warn).help(w.lockReason ?? "") }
            }
            switch w.origin {
            case .claudeCode: Pill(text: "Claude Code")
            case .dafeiyu: Pill(text: L("大肥鱼建的"))
            case .git: EmptyView()
            }
        }
    }
}

// MARK: - 移除确认、新建

private struct WorktreeDialogs: ViewModifier {
    @Environment(AppModel.self) private var model
    @Bindable var m: ReposModel

    func body(content: Content) -> some View {
        let r = m.worktreeRemoval
        content
            .confirmationDialog(r.map { L("移除 worktree“\($0.worktree.label)”？") } ?? "",
                                isPresented: Binding(get: { r?.stage == .confirm }, set: { if !$0 && m.worktreeRemoval?.stage == .confirm { m.worktreeRemoval = nil } }),
                                titleVisibility: .visible, presenting: r) { req in
                Button(L("移除"), role: .destructive) { m.confirmRemoval(req) }
                Button(L("取消"), role: .cancel) { m.worktreeRemoval = nil }
            } message: { req in
                Text(Self.message(req.worktree))
            }
            .confirmationDialog(r.map { L("“\($0.worktree.label)”还有没提交的改动") } ?? "",
                                isPresented: Binding(get: { r?.stage == .dirty }, set: { if !$0 && m.worktreeRemoval?.stage == .dirty { m.worktreeRemoval = nil } }),
                                titleVisibility: .visible, presenting: r) { req in
                Button(L("丢弃改动并移除"), role: .destructive) { m.confirmRemoval(req) }
                Button(L("取消"), role: .cancel) { m.worktreeRemoval = nil }
            } message: { req in
                Text(req.worktree.statusKnown
                     ? L("\(req.worktree.dirtyCount) 处改动（含未跟踪的文件）会用 git worktree remove --force 一起删掉，找不回来。")
                     : L("查不到它的 git 状态，可能有没提交的改动；继续会用 git worktree remove --force，删掉的找不回来。"))
            }
            .sheet(item: $m.newWorktreeRequest) { req in
                NewWorktreeSheet(request: req)
                    .background(GlassBackdrop(dim: 0.55, glows: false))
                    .momentsAppearance(model.prefs.appearanceMode.colorScheme)
                    .environment(model)
            }
    }

    static func message(_ w: WorktreeInfo) -> String {
        var lines = [L("会运行 git worktree remove，删掉 \(Paths.display(w.path))") + (w.sizeBytes.map { L("（\(ByteFormat.string($0))，被 git 忽略的文件也在内）") } ?? "") + L("。")]
        if let b = w.branch {
            if w.isProtectedBranch {
                lines.append(L("分支 \(b) 受保护，不会删。"))
            } else if w.merge.losesNoCommits {
                lines.append(L("分支 \(b) 已经合并（或者没有新提交），会一起删掉。"))
            } else {
                lines.append(L("分支 \(b) 还没合并，会留着，以后还能检出。"))
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension View {
    /// “项目”页的 worktree 移除确认（两步）和“新建 worktree…”
    func worktreeRemovalDialogs(_ m: ReposModel) -> some View { modifier(WorktreeDialogs(m: m)) }
}

/// 新建 worktree：分支名、基准分支
struct NewWorktreeSheet: View {
    @Environment(AppModel.self) private var model
    let request: NewWorktreeRequest
    @State private var branch = ""
    @State private var base = ""

    var body: some View {
        let m = model.repos
        let slug = Worktrees.slug(branch)
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "arrow.triangle.branch", size: 36, color: Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("新建 worktree").font(.uiTitle3)
                    Text(request.name).font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Text("分支名").font(.uiCallout).foregroundStyle(Theme.ink2)
                    TextField("比如 fix-login-timeout", text: $branch).textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("基准分支").font(.uiCallout).foregroundStyle(Theme.ink2)
                    TextField("留空用默认分支", text: $base).textFieldStyle(.roundedBorder)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                if !slug.isEmpty {
                    Text("会建在 \(Paths.display(Paths.join(m.worktreeRoot, Worktrees.slug(request.name), slug)))")
                        .font(.geistMono(11)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle)
                }
                Text("名字只留小写字母、数字和 . _ -（最长 48 个字符），被占用了自动加 -2。仓库根目录有 .worktreeinclude 的话，按它复制 .env 这类被忽略的文件。")
                    .font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("取消") { m.newWorktreeRequest = nil }.keyboardShortcut(.cancelAction)
                Button("新建") {
                    m.newWorktreeRequest = nil
                    m.createWorktree(repo: request.repo, branch: branch, base: base.trimmingCharacters(in: .whitespaces).isEmpty ? nil : base)
                }
                .buttonStyle(StudioButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(slug.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 480)
    }
}

// MARK: - 清理

struct WorktreeCleanupSheet: View {
    @Environment(AppModel.self) private var model
    let cleanup: WorktreeCleanupModel

    var body: some View {
        let c = cleanup
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "arrow.triangle.branch", size: 36, color: Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("清理已合并的 worktree").font(.uiTitle3)
                    Text(c.scopeName.map { L("仓库 \($0)") } ?? L("“项目”页里所有带 worktree 的仓库（\(c.repos.count) 个）"))
                        .font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                }
                Spacer()
            }
            .padding([.horizontal, .top], 22)
            .padding(.bottom, 14)
            Divider().overlay(Theme.line)
            Group {
                switch c.phase {
                case .scanning:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在检查每个 worktree 的改动、合并情况和占用的空间…").font(.uiCallout).foregroundStyle(Theme.ink3)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .preview: preview(c)
                case .running:
                    VStack(spacing: 12) {
                        ProgressView(value: Double(c.progress), total: Double(max(1, c.total)))
                            .frame(width: 260)
                        Text("正在移除… \(c.progress)/\(c.total)").font(.uiCallout).foregroundStyle(Theme.ink3).monospacedDigit()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .done: results(c)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(Theme.line)
            footer(c)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
        }
        .frame(width: 660, height: 560)
    }

    // MARK: 预览

    private func preview(_ c: WorktreeCleanupModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if c.plan.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("没有可以清理的 worktree").font(.geist(14, .semibold))
                        Text("只清理干净、已经合并进基准分支的（普通合并、变基合并、压缩合并都认）。下面是留着的和原因。")
                            .font(.uiCallout).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !c.plan.remove.isEmpty {
                    section(L("会移除"), detail: L("\(c.selectedItems.count) 个，约腾出 \(ByteFormat.string(c.selectedBytes))")) {
                        ForEach(c.plan.remove) { w in
                            HStack(spacing: 10) {
                                Checkbox(state: c.selected.contains(w.path) ? .on : .off, label: w.label) {
                                    if c.selected.contains(w.path) { c.selected.remove(w.path) } else { c.selected.insert(w.path) }
                                }
                                cleanupLine(w)
                                Spacer(minLength: 8)
                                Text(ByteFormat.string(w.reclaimableBytes ?? 0)).font(.geistMono(11)).foregroundStyle(Theme.ink2)
                                    .help(L("占用 \(ByteFormat.string(w.sizeBytes ?? 0))，删掉能腾出的只算没有别处硬链接的文件"))
                            }
                        }
                    }
                }
                if !c.plan.stale.isEmpty {
                    section(L("失效的记录"), detail: L("文件夹已经不在了，只剩 git 里的记录")) {
                        HStack(spacing: 10) {
                            Checkbox(state: c.pruneStale ? .on : .off, label: L("清掉失效的记录")) { c.pruneStale.toggle() }
                            Text("清掉 \(c.plan.stale.count) 条（git worktree prune）").font(.uiCallout)
                        }
                        ForEach(c.plan.stale) { w in
                            Text(Paths.display(w.path)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                                .padding(.leading, 26)
                        }
                    }
                }
                if !c.plan.keep.isEmpty {
                    section(L("留着"), detail: L("\(c.plan.keep.count) 个")) {
                        ForEach(Array(c.plan.keep.enumerated()), id: \.offset) { _, item in
                            HStack(spacing: 10) {
                                Image(systemName: "pause.circle").font(.system(size: 11)).foregroundStyle(Theme.ink4).frame(width: 16)
                                cleanupLine(item.worktree)
                                Spacer(minLength: 8)
                                Text(item.reason).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                            }
                        }
                    }
                }
                if !c.failedRepos.isEmpty {
                    Label(L("这些仓库没法安全地运行 git，没检查：\(c.failedRepos.map(Paths.display).joined(separator: L("、")))"),
                          systemImage: "exclamationmark.triangle").font(.uiCaption).foregroundStyle(Theme.warn)
                }
            }
            .padding(22)
        }
    }

    private func cleanupLine(_ w: WorktreeInfo) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(verbatim: w.label).font(.geistMono(12, .medium)).lineLimit(1)
                Text(verbatim: Paths.name(w.repo)).font(.geist(11)).foregroundStyle(Theme.ink3).lineLimit(1)
                WorktreeBadges(worktree: w)
            }
            Text(Paths.display(w.path)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
        }
    }

    private func section(_ title: String, detail: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.geist(13, .semibold))
                Text(detail).font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            content()
        }
    }

    // MARK: 结果

    private func results(_ c: WorktreeCleanupModel) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Theme.ok)
                    Text("移除了 \(c.removed.count) 个 worktree，约腾出 \(ByteFormat.string(c.freedBytes))").font(.geist(15, .semibold))
                }
                ForEach(c.removed, id: \.path) { r in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Paths.display(r.path)).font(.geistMono(11)).lineLimit(1).truncationMode(.middle)
                        if let b = r.branch {
                            Text(r.branchDeleted ? L("分支 \(b) 一起删了") : L("分支 \(b) 留着：\(r.branchKept ?? "")"))
                                .font(.uiCaption).foregroundStyle(Theme.ink3)
                        }
                    }
                }
                if !c.pruned.isEmpty {
                    Text("清掉了 \(c.pruned.count) 条失效的记录").font(.uiCallout).foregroundStyle(Theme.ink2)
                }
                if !c.skipped.isEmpty {
                    Text("跳过了 \(c.skipped.count) 个（移除前又核对了一遍，情况变了）").font(.geist(13, .semibold)).foregroundStyle(Theme.warn)
                    ForEach(Array(c.skipped.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Paths.display(item.worktree.path)).font(.geistMono(11)).lineLimit(1).truncationMode(.middle)
                            Text(item.reason).font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 底部

    private func footer(_ c: WorktreeCleanupModel) -> some View {
        let m = model.repos
        return HStack(spacing: 10) {
            if c.phase == .preview {
                Text("移除前会再核对一遍，情况变了的跳过。分支合并过的一起删（main、master 和默认分支不删）。")
                    .font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            switch c.phase {
            case .scanning, .preview:
                Button("取消") {
                    c.cancel.cancel()
                    m.worktreeCleanup = nil
                }
                .keyboardShortcut(.cancelAction)
                if c.phase == .preview {
                    Button(L("移除 \(c.selectedItems.count) 个")) { m.runCleanup(c) }
                        .buttonStyle(StudioButtonStyle(kind: .primary))
                        .disabled(!c.canRun)
                }
            case .running:
                Button("停止") { c.cancel.cancel() }
            case .done:
                Button("完成") { m.worktreeCleanup = nil }
                    .buttonStyle(StudioButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

#if DEBUG
extension ReposModel {
    /// 截图用的示例 worktree（编的仓库和路径，不跑 git）
    static func sampleWorktrees(repo: String, now: Date) -> RepoWorktrees {
        let wtRoot = Paths.join(Paths.home, "worktrees/demo-app")
        func w(_ branch: String, _ merge: WorktreeMergeState, ahead: Int = 0, behind: Int = 0, changed: Int = 0, untracked: Int = 0,
               size: Int64, hours: Double, origin: WorktreeInfo.Origin = .dafeiyu, path: String? = nil) -> WorktreeInfo {
            var x = WorktreeInfo(repo: repo, path: path ?? Paths.join(wtRoot, branch))
            x.branch = branch
            x.head = "3f2a9c1d0e8b7a6f5e4d3c2b1a0f9e8d7c6b5a4f"
            x.base = "origin/main"
            x.baseFromConfig = origin == .dafeiyu
            x.merge = merge
            x.ahead = ahead
            x.behind = behind
            x.changed = changed
            x.untracked = untracked
            x.sizeBytes = size
            x.reclaimableBytes = size * 3 / 4
            x.lastActivity = now.addingTimeInterval(-hours * 3600)
            x.origin = origin
            return x
        }
        var r = RepoWorktrees(repo: repo, defaultBranch: "origin/main")
        r.squashDetection = true
        r.worktrees = [
            w("upgrade-deps", .notMerged, ahead: 3, changed: 2, untracked: 1, size: 412_000_000, hours: 0.3),
            w("fix-login-timeout", .squashMerged, behind: 4, size: 1_350_000_000, hours: 30),
            w("docs-onboarding", .merged, behind: 9, size: 96_000_000, hours: 72),
            w("try-new-parser", .noNewCommits, size: 388_000_000, hours: 2, origin: .claudeCode,
              path: Paths.join(repo, ".claude/worktrees/try-new-parser")),
        ]
        return r
    }
}
#endif
