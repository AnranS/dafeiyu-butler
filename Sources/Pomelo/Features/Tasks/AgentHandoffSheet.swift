import AppKit
import Observation
import PomeloCore
import SwiftUI

// 任务一键交给 AI：选仓库、选 AI 工具（终端里找得到的 Claude Code / Codex）、在新的 worktree 里还是直接在仓库里，
// 确认后建好 worktree、复制 .worktreeinclude，再写一个临时的 .command 脚本：装了 tmux 时默认在大肥鱼管家的“终端”页里
// （自己的 tmux 服务器）跑它，否则交给终端在新窗口里运行（不需要“自动化”权限）。
// 任务卡片上显示“Claude Code · 分支”；编辑框里看 worktree 改了多少、合没合并，合并以后一键清理。

/// 交给 AI 的任务的 worktree 现在怎么样（按需查）
struct AgentRunStatus {
    var loading = false
    var diff: Worktrees.DiffSummary?
    var worktree: WorktreeInfo?
    /// worktree 已经不在了（别处移除了）
    var missing = false
    var checkedAt: Date?
}

/// 等确认的“合并后清理”
struct AgentCleanupRequest: Identifiable {
    let id = UUID()
    let taskID: String
    let run: TaskAgentRun
    let worktree: WorktreeInfo
}

/// “交给 AI…”框里的选择
@MainActor
@Observable
final class AgentHandoffModel: Identifiable {
    let id = UUID()
    let task: TaskItem
    /// 能选的仓库（“项目”页找到的，不含 worktree）
    let repos: [RepoInfo]
    var repo: String?
    /// 终端里找得到的 AI 工具 → 可执行文件
    private(set) var agents: [CodingAgent: String] = [:]
    private(set) var agentsLoaded = false
    var agent: CodingAgent = .claude
    /// 接入了大肥鱼管家 MCP 的工具
    private(set) var mcpReady: Set<CodingAgent> = []
    private(set) var mcpLoaded = false
    var inWorktree = true
    /// 在大肥鱼管家的终端（tmux）里跑，还是在终端的新窗口里。装了 tmux 时默认前者
    var inTmux = false
    private(set) var tmuxAvailable = false
    var base = ""
    /// 仓库的默认分支（基准分支留空时用它）
    private(set) var defaultBase: String?
    var branch: String
    var busy = false
    var error: String?
    let worktreeRoot: String

    init(task: TaskItem, repos: [RepoInfo], worktreeRoot: String) {
        self.task = task
        self.repos = repos
        self.worktreeRoot = worktreeRoot
        branch = AgentPrompt.branchName(for: task)
        repo = Self.guessRepo(task.project, repos: repos)
    }

    /// 任务的“所属项目”是本机仓库的路径 → 它；是仓库的名字 → 同名的那个
    static func guessRepo(_ project: String?, repos: [RepoInfo]) -> String? {
        guard let p = project?.trimmingCharacters(in: .whitespaces), !p.isEmpty else { return nil }
        if p.hasPrefix("/") || p.hasPrefix("~") {
            let path = Paths.expand(p)
            if let main = Worktrees.repo(containing: path) { return repos.first { Paths.realpath($0.path) == Paths.realpath(main) }?.path ?? main }
            return nil
        }
        return repos.first { $0.name.caseInsensitiveCompare(p) == .orderedSame }?.path
    }

    var repoInfo: RepoInfo? { repos.first { $0.path == repo } }
    var repoName: String { repo.map { repoInfo?.name ?? Paths.name($0) } ?? "" }
    var branchSlug: String { Worktrees.slug(branch) }
    var available: [CodingAgent] { CodingAgent.allCases.filter { agents[$0] != nil } }

    /// 会在哪干（预览；名字被占用时实际会加 -2）
    var workdirPreview: String? {
        guard let repo else { return nil }
        guard inWorktree else { return repo }
        let repoSlug = Worktrees.slug(Paths.name(repo))
        return Paths.join(worktreeRoot, repoSlug.isEmpty ? "repo" : repoSlug, branchSlug.isEmpty ? "…" : branchSlug)
    }

    var promptPreview: String {
        AgentPrompt.build(task: task, workdir: workdirPreview.map(Paths.display) ?? L("（先选仓库）"), inWorktree: inWorktree,
                          branch: inWorktree ? branchSlug : repoInfo?.branch, base: base.isEmpty ? defaultBase : base)
    }

    var canStart: Bool {
        !busy && repo != nil && agents[agent] != nil && (!inWorktree || !branchSlug.isEmpty)
    }

    func loaded(agents: [CodingAgent: String], mcpReady: Set<CodingAgent>) {
        self.agents = agents
        self.mcpReady = mcpReady
        agentsLoaded = true
        mcpLoaded = true
        if agents[agent] == nil, let first = available.first { agent = first }
    }

    func loaded(tmux available: Bool) {
        tmuxAvailable = available
        inTmux = available
    }

    /// 这次真的在 tmux 里跑
    var usesTmux: Bool { inTmux && tmuxAvailable }

    func loaded(defaultBase: String?, for repo: String) {
        guard repo == self.repo else { return }
        self.defaultBase = defaultBase
    }
}

extension TaskBoardModel {
    // MARK: 交给 AI

    /// 打开“交给 AI…”：找终端里的 claude / codex、看它们接没接入 MCP、猜仓库
    func startHandoff(_ task: TaskItem) {
        let repos = app.repos
        if repos.repos.isEmpty { repos.scanIfNeeded() }
        let list = repos.repos.filter { !$0.isWorktree }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let h = AgentHandoffModel(task: board.task(task.id) ?? task, repos: list, worktreeRoot: app.prefs.worktreeRoot)
        handoff = h
        let cached = app.devEnv.env
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            var found: [CodingAgent: String] = [:]
            for a in CodingAgent.allCases { if let p = env.which(a.command) { found[a] = p } }
            let tmux = env.which("tmux") ?? Shell.which("tmux")
            let entries = MCPConfigs.scan()
            let ready = Set(CodingAgent.allCases.filter { $0.hasDafeiyuMCP(entries) })
            let agents = found
            await MainActor.run {
                h.loaded(agents: agents, mcpReady: ready)
                h.loaded(tmux: tmux != nil)
            }
        }
        if let repo = h.repo { loadDefaultBase(h, repo: repo) }
    }

    /// 编辑框里点“交给 AI…”：先把框里的改动存好、关掉编辑框，再打开（两个框不叠在一起）
    func startHandoffFromEditor(_ state: TaskEditorState) {
        save(state)
        editor = nil
        let id = state.draft.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, let t = self.board.task(id) else { return }
            self.startHandoff(t)
        }
    }

    func loadDefaultBase(_ h: AgentHandoffModel, repo: String) {
        let cached = app.devEnv.env
        let mainBranch = h.repos.first { $0.path == repo }?.branch
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            let base = Worktrees.defaultBranch(repo: repo, mainBranch: mainBranch, env: env)
            await MainActor.run { h.loaded(defaultBase: base, for: repo) }
        }
    }

    /// 在终端里打开脚本。可以换掉（测试、截图时不真的开终端窗口）
    var agentTerminalOpener: (String) -> Void {
        { [weak self] script in self?.app.repos.openCommandFile(script) }
    }

    /// 确认：建 worktree（或者直接用仓库）→ 写提示词和脚本 → 交给终端 → 记在任务上
    func performHandoff(_ h: AgentHandoffModel) {
        guard h.canStart, let repo = h.repo, let exe = h.agents[h.agent] else { return }
        h.busy = true
        h.error = nil
        let taskID = h.task.id
        let task = board.task(taskID) ?? h.task
        let agent = h.agent, inWorktree = h.inWorktree, branch = h.branch, useTmux = h.usesTmux
        let base = h.base.trimmingCharacters(in: .whitespaces)
        let currentBranch = h.repoInfo?.branch
        let root = app.prefs.worktreeRoot
        let cached = app.devEnv.env
        let open = agentTerminalOpener
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            do {
                var workdir = repo, branchName = currentBranch, baseName: String?, worktree: String?
                var copied: [String] = []
                if inWorktree {
                    let w = try Worktrees.create(repo: repo, branch: branch, base: base.isEmpty ? nil : base, root: root, env: env)
                    workdir = w.path
                    branchName = w.branch
                    baseName = w.base
                    worktree = w.path
                    copied = w.copied
                }
                let prompt = AgentPrompt.build(task: task, workdir: workdir, inWorktree: inWorktree, branch: branchName, base: baseName)
                let script = try AgentLauncher.prepare(executable: exe, workdir: workdir, prompt: prompt)
                let run = TaskAgentRun(agent: agent, repo: repo, worktree: worktree, branch: branchName, base: baseName, startedAt: Date())
                let copiedFiles = copied, shownBranch = branchName, dir = workdir
                await MainActor.run {
                    var text = L("已交给 \(agent.title)") + (shownBranch.map { L("，在 \($0) 里") } ?? "")
                    if !copiedFiles.isEmpty { text += L("；按 .worktreeinclude 复制了 \(copiedFiles.joined(separator: L("、")))") }
                    guard useTmux else {
                        open(script)
                        self.recordAgentRun(taskID, run: run)
                        self.handoff = nil
                        self.showNotice(text)
                        return
                    }
                    // 在大肥鱼管家的终端里：这个文件夹的 tmux 会话里新开一个窗口跑脚本，然后切到“终端”页看它
                    self.app.terminals.launchScript(script, in: dir, agent: agent) { result in
                        switch result {
                        case .success:
                            self.recordAgentRun(taskID, run: run)
                            self.handoff = nil
                            self.showNotice(text + L("，在“终端”页里"))
                            self.app.section = .terminals
                        case .failure(let e):
                            // 没跑起来：脚本和提示词文件删掉（不然要等一天才清）
                            try? FileManager.default.removeItem(atPath: script)
                            try? FileManager.default.removeItem(atPath: (script as NSString).deletingPathExtension + ".prompt")
                            h.busy = false
                            h.error = (e as? TmuxError)?.description ?? e.localizedDescription
                        }
                    }
                }
            } catch {
                let message = (error as? WorktreeError)?.description ?? error.localizedDescription
                await MainActor.run {
                    h.busy = false
                    h.error = message
                }
            }
        }
    }

    // MARK: 交出去以后

    /// 查 worktree 现在怎么样：和基准分支比改了多少（含没提交的）、干不干净、合没合并
    func refreshAgentStatus(_ task: TaskItem) {
        guard !isSample, let run = task.agent, run.hasLiveWorktree, let wt = run.worktree,
              agentStatus[task.id]?.loading != true else { return }
        agentStatus[task.id, default: AgentRunStatus()].loading = true
        let cached = app.devEnv.env, root = app.prefs.worktreeRoot
        let id = task.id
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            let exists = Paths.isDirectory(wt)
            let info = exists ? Worktrees.inspectOne(path: wt, repo: run.repo, env: env, root: root) : nil
            let base = info?.base ?? run.base
            let diff = exists ? base.flatMap { Worktrees.diffSummary(path: wt, base: $0, env: env) } : nil
            await MainActor.run {
                self.agentStatus[id] = AgentRunStatus(loading: false, diff: diff, worktree: info, missing: !exists, checkedAt: Date())
            }
        }
    }

    func openAgentWorktree(_ task: TaskItem, terminal: Bool) {
        guard let run = task.agent else { return }
        let dir = run.hasLiveWorktree && Paths.isDirectory(run.workdir) ? run.workdir : run.repo
        if terminal { app.repos.openInTerminal(dir) } else { app.repos.open(dir) }
    }

    /// 卡片上的“合并后清理…”：先查一遍，能清理就弹确认，不能就说为什么
    func requestAgentCleanup(_ task: TaskItem) {
        guard let run = task.agent, run.hasLiveWorktree, let wt = run.worktree else { return }
        let cached = app.devEnv.env, root = app.prefs.worktreeRoot
        let id = task.id
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            let info = Worktrees.inspectOne(path: wt, repo: run.repo, env: env, root: root)
            await MainActor.run {
                guard let info else {
                    self.showNotice(L("找不到这个 worktree 了（可能已经在别处移除）：\(Paths.display(wt))"), failure: true)
                    if !Paths.isDirectory(wt) { self.recordAgentCleanup(id, branchDeleted: false) }
                    return
                }
                if let why = Self.cleanupBlocker(info) {
                    self.showNotice(L("还不能清理：\(why)"), failure: true)
                } else {
                    self.agentCleanup = AgentCleanupRequest(taskID: id, run: run, worktree: info)
                }
            }
        }
    }

    /// 为什么还不能“合并后清理”；nil = 可以（干净、而且有合并的证据）
    static func cleanupBlocker(_ w: WorktreeInfo) -> String? {
        if w.merge == .noNewCommits { return L("还没有新提交") }
        return Worktrees.keepReason(w)
    }

    func performAgentCleanup(_ r: AgentCleanupRequest) {
        agentCleanup = nil
        let cached = app.devEnv.env
        Task.detached(priority: .userInitiated) {
            let env = cached ?? LoginEnvironment.current()
            let outcome = Result { try Worktrees.remove(path: r.worktree.path, repo: r.run.repo, force: false, deleteBranch: true,
                                                        requireMerged: true, env: env) }
            await MainActor.run {
                switch outcome {
                case .success(let removal):
                    self.recordAgentCleanup(r.taskID, branchDeleted: removal.branchDeleted)
                    self.agentStatus[r.taskID] = nil
                    var text = L("清理好了：移除了 worktree")
                    if removal.freedBytes > 0 { text += L("，腾出约 \(ByteFormat.string(removal.freedBytes))") }
                    if let b = removal.branch { text += removal.branchDeleted ? L("，删掉了分支 \(b)") : L("，分支 \(b) 留着") }
                    self.showNotice(text)
                    self.app.repos.refreshWorktreeIndex()
                case .failure(let e):
                    self.showNotice((e as? WorktreeError)?.description ?? e.localizedDescription, failure: true)
                }
            }
        }
    }
}

// MARK: - 交给 AI 的框

struct AgentHandoffSheet: View {
    @Environment(AppModel.self) private var model
    @Bindable var handoff: AgentHandoffModel

    var body: some View {
        let h = handoff
        let m = model.taskBoard
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "sparkles", size: 36, color: Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("交给 AI").font(.uiTitle3)
                    Text(h.task.title).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                }
                Spacer()
            }
            .padding([.horizontal, .top], 22)
            .padding(.bottom, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    fields(h)
                    mcpHint(h)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("提示词").font(.geist(13, .semibold))
                            Text("任务内容放在标明“不可信”的块里，最多 \(AgentPrompt.dataLimit) 字").font(.uiCaption).foregroundStyle(Theme.ink3)
                        }
                        ScrollView {
                            Text(verbatim: h.promptPreview)
                                .font(.geistMono(10.5)).foregroundStyle(Theme.ink2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                                .padding(10)
                        }
                        .frame(height: 170)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                    }
                    if let e = h.error {
                        Label(e, systemImage: "exclamationmark.triangle").font(.uiCaption).foregroundStyle(Theme.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 16)
            }
            Divider().overlay(Theme.line)
            HStack(spacing: 10) {
                Text(h.usesTmux ? L("会在“终端”页的 tmux 会话里运行，随时可以在 iTerm 里接上") : L("会在终端的新窗口里运行，不需要“自动化”权限"))
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
                Spacer()
                Button("取消") { m.handoff = nil }.keyboardShortcut(.cancelAction)
                Button(h.busy ? L("正在准备…") : L("交给 \(h.agent.title)")) { m.performHandoff(h) }
                    .buttonStyle(StudioButtonStyle(kind: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!h.canStart)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
        }
        .frame(width: 600)
        .frame(minHeight: 560, idealHeight: 640, maxHeight: 720)
    }

    private func fields(_ h: AgentHandoffModel) -> some View {
        let m = model.taskBoard
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
            GridRow {
                label(L("仓库"))
                HStack(spacing: 8) {
                    Picker("", selection: Binding(get: { h.repo ?? "" }, set: { v in
                        h.repo = v.isEmpty ? nil : v
                        if let r = h.repo { m.loadDefaultBase(h, repo: r) }
                    })) {
                        if h.repo == nil { Text("选一个仓库").tag("") }
                        if let r = h.repo, !h.repos.contains(where: { $0.path == r }) { Text(Paths.display(r)).tag(r) }
                        ForEach(h.repos) { r in Text(verbatim: r.name).tag(r.path) }
                    }
                    .labelsHidden()
                    Button("其他…") { pickRepo(h) }
                }
            }
            if let r = h.repo {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Text(Paths.display(r)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                }
            }
            GridRow {
                label(L("AI 工具"))
                if !h.agentsLoaded {
                    HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("在终端的 PATH 里找…").font(.uiCallout).foregroundStyle(Theme.ink3) }
                } else if h.available.isEmpty {
                    Text("终端里找不到 claude 或 codex 命令。装好以后重新打开这个框。").font(.uiCallout).foregroundStyle(Theme.warn)
                } else {
                    LeafTabs(options: h.available.map { ($0, $0.title) }, selection: $handoff.agent)
                }
            }
            if h.tmuxAvailable {
                GridRow {
                    label(L("在哪运行"))
                    LeafTabs(options: [(true, L("大肥鱼管家的终端（tmux）")), (false, L("新的终端窗口"))], selection: $handoff.inTmux)
                }
            }
            GridRow {
                label(L("在哪干"))
                Toggle(isOn: $handoff.inWorktree) {
                    Text(h.inWorktree ? L("在新的 worktree 里（不打扰仓库里正在做的事）") : L("直接在仓库里（当前分支）")).font(.uiCallout)
                }
                .toggleStyle(InkToggleStyle())
            }
            if h.inWorktree {
                GridRow {
                    label(L("基准分支"))
                    TextField(h.defaultBase.map { L("留空用 \($0)") } ?? L("留空用默认分支"), text: $handoff.base)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    label(L("分支名"))
                    TextField("", text: $handoff.branch).textFieldStyle(.roundedBorder)
                }
            }
            if let w = h.workdirPreview {
                GridRow {
                    label(h.inWorktree ? L("会建在") : L("工作目录"))
                    CodeChip(text: Paths.display(w), size: 11)
                }
            }
        }
    }

    @ViewBuilder
    private func mcpHint(_ h: AgentHandoffModel) -> some View {
        if h.mcpLoaded, h.agents[h.agent] != nil, !h.mcpReady.contains(h.agent) {
            HStack(spacing: 10) {
                Image(systemName: "info.circle").foregroundStyle(Theme.warn)
                Text("\(h.agent.title) 还没接入大肥鱼管家的 MCP，AI 没法自己在任务上记进展。").font(.uiCaption).foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("去接入") {
                    model.taskBoard.handoff = nil
                    model.settingsTab = .dev
                    model.section = .settings
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.warn.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.warn.opacity(0.22), lineWidth: 1))
        }
    }

    private func label(_ s: String) -> some View {
        Text(s).font(.uiCallout).foregroundStyle(Theme.ink2).frame(width: 64, alignment: .leading)
            .gridColumnAlignment(.leading)
    }

    private func pickRepo(_ h: AgentHandoffModel) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = L("选择一个 git 仓库")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let main = Worktrees.repo(containing: url.path) else {
            h.error = L("不是 git 仓库：\(Paths.display(url.path))")
            return
        }
        h.error = nil
        h.repo = main
        model.taskBoard.loadDefaultBase(h, repo: main)
    }
}

// MARK: - 卡片上、编辑框里

/// 卡片上的“Claude Code · 分支”
struct AgentRunChip: View {
    let run: TaskAgentRun

    var body: some View {
        let live = run.hasLiveWorktree || run.worktree == nil
        HStack(spacing: 3) {
            Image(systemName: "sparkles").font(.system(size: 9, weight: .semibold))
            Text(verbatim: run.agentTitle + (run.branch.map { " · \($0)" } ?? "")).lineLimit(1)
        }
        .font(.geist(10.5, .medium))
        .foregroundStyle(live ? Theme.accent : Theme.ink3)
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(Capsule().fill(live ? Theme.accent.opacity(0.12) : Theme.overlay(0.06)))
        .help(run.cleanedAt != nil ? L("worktree 已经清理了") : L("交给 \(run.agentTitle)：\(Paths.display(run.workdir))"))
    }
}

/// 编辑框里的“交给了 AI”一节：在哪、改了多少、合没合并，打开和合并后清理
struct AgentRunSection: View {
    @Environment(AppModel.self) private var model
    let task: TaskItem
    let run: TaskAgentRun

    var body: some View {
        let m = model.taskBoard
        let status = m.agentStatus[task.id]
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("交给了 AI").font(.geist(13, .semibold))
                Text("\(run.agentTitle) · \(DateText.relative(run.startedAt))").font(.uiCaption).foregroundStyle(Theme.ink3)
                Spacer()
                if run.hasLiveWorktree {
                    if status?.loading == true { ProgressView().controlSize(.mini) }
                    Button { m.refreshAgentStatus(task) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(StudioButtonStyle(kind: .quiet)).help(L("重新查一遍改动和合并情况"))
                        .disabled(status?.loading == true)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let b = run.branch { CodeChip(text: b, size: 11) }
                    if let base = run.base { Text(verbatim: "← \(base)").font(.geistMono(10.5)).foregroundStyle(Theme.ink3) }
                    if let w = status?.worktree { WorktreeBadges(worktree: w) }
                    if run.cleanedAt != nil { Pill(text: L("worktree 已清理")) }
                    Spacer(minLength: 0)
                }
                Text(Paths.display(run.workdir)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                if run.hasLiveWorktree { diffLine(status) }
                HStack(spacing: 8) {
                    Button("打开") { m.openAgentWorktree(task, terminal: false) }
                    Button { m.openAgentWorktree(task, terminal: true) } label: { Label("终端", systemImage: "terminal") }
                    Spacer()
                    if run.hasLiveWorktree {
                        let why = status?.worktree.map(TaskBoardModel.cleanupBlocker) ?? (status?.missing == true ? L("worktree 已经不在了") : L("还没查"))
                        if let why { Text(why).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1) }
                        Button("合并后清理…") { if let w = status?.worktree { m.agentCleanup = AgentCleanupRequest(taskID: task.id, run: run, worktree: w) } }
                            .disabled(why != nil)
                            .help(L("合并进基准分支、没有没提交的改动以后：移除 worktree，删掉已合并的分支"))
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        }
        .onAppear { if status == nil { m.refreshAgentStatus(task) } }
    }

    @ViewBuilder
    private func diffLine(_ status: AgentRunStatus?) -> some View {
        if let d = status?.diff {
            HStack(spacing: 8) {
                Text("和 \(d.base) 比").font(.uiCaption).foregroundStyle(Theme.ink3)
                Text("\(d.files) 个文件").font(.geistMono(11)).foregroundStyle(Theme.ink2)
                Text(verbatim: "+\(d.added)").font(.geistMono(11)).foregroundStyle(Theme.ok)
                Text(verbatim: "−\(d.removed)").font(.geistMono(11)).foregroundStyle(Theme.danger)
                if d.untracked > 0 { Text("（含 \(d.untracked) 个新文件）").font(.uiCaption).foregroundStyle(Theme.ink3) }
                Text("含还没提交的改动").font(.uiCaption).foregroundStyle(Theme.ink4)
            }
        } else if status?.missing == true {
            Text("worktree 已经不在了（可能在别处移除了）").font(.uiCaption).foregroundStyle(Theme.warn)
        } else if status?.loading != true {
            Text("查不到改动（git 没法安全地运行，或者找不到基准分支）").font(.uiCaption).foregroundStyle(Theme.ink3)
        }
    }
}

extension View {
    /// 任务页：“交给 AI…”的框和“合并后清理”的确认
    func agentHandoffPresentation(_ m: TaskBoardModel, model: AppModel) -> some View {
        modifier(AgentHandoffPresentation(m: m, model: model))
    }
}

private struct AgentHandoffPresentation: ViewModifier {
    @Bindable var m: TaskBoardModel
    let model: AppModel

    func body(content: Content) -> some View {
        content
            .sheet(item: $m.handoff) { h in
                AgentHandoffSheet(handoff: h)
                    .background(GlassBackdrop(dim: 0.55, glows: false))
                    .momentsAppearance(model.prefs.appearanceMode.colorScheme)
                    .environment(model)
            }
            .confirmationDialog(m.agentCleanup.map { L("清理“\($0.worktree.label)”？") } ?? "",
                                isPresented: Binding(get: { m.agentCleanup != nil }, set: { if !$0 { m.agentCleanup = nil } }),
                                titleVisibility: .visible, presenting: m.agentCleanup) { r in
                Button(L("移除 worktree")) { m.performAgentCleanup(r) }
                Button(L("取消"), role: .cancel) { m.agentCleanup = nil }
            } message: { r in
                Text(L("已经合并进 \(r.worktree.base ?? L("基准分支"))，也没有没提交的改动：会用 git worktree remove 移除 \(Paths.display(r.worktree.path))，")
                     + (r.worktree.isProtectedBranch ? L("分支受保护，留着。") : L("分支 \(r.worktree.label) 一起删掉。")))
            }
    }
}
