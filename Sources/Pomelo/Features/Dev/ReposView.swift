import AppKit
import Observation
import PomeloCore
import SwiftUI

/// 编辑器 / 终端（用哪个打开项目）
struct DevApp: Identifiable, Hashable {
    let id: String      // bundle id
    let name: String
    let url: URL

    static let editorCandidates: [(String, String)] = [
        ("com.microsoft.VSCode", "VS Code"), ("com.todesktop.230313mzl4w4u92", "Cursor"), ("dev.zed.Zed", "Zed"),
        ("com.exafunction.windsurf", "Windsurf"), ("com.google.antigravity", "Antigravity"), ("com.microsoft.VSCodeInsiders", "VS Code Insiders"),
        ("com.vscodium", "VSCodium"), ("com.apple.dt.Xcode", "Xcode"), ("com.sublimetext.4", "Sublime Text"),
        ("com.jetbrains.intellij", "IntelliJ IDEA"), ("com.jetbrains.WebStorm", "WebStorm"), ("com.jetbrains.pycharm", "PyCharm"),
        ("com.jetbrains.goland", "GoLand"), ("com.jetbrains.rustrover", "RustRover"), ("com.google.android.studio", "Android Studio"),
    ]
    static let terminalCandidates: [(String, String)] = [
        ("com.apple.Terminal", L("终端")), ("com.googlecode.iterm2", "iTerm"), ("com.mitchellh.ghostty", "Ghostty"),
        ("dev.warp.Warp-Stable", "Warp"), ("com.github.wez.wezterm", "WezTerm"), ("net.kovidgoyal.kitty", "kitty"),
    ]

    static func installed(_ list: [(String, String)]) -> [DevApp] {
        list.compactMap { id, name in NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { DevApp(id: id, name: name, url: $0) } }
    }
}

@MainActor
@Observable
final class ReposModel {
    enum Sort: String, CaseIterable { case activity, opened, name }

    private(set) var repos: [RepoInfo] = Repos.loadCache()
    private(set) var statuses: [String: RepoStatus] = [:]
    private(set) var scanning = false
    private(set) var lastScan: Date?
    var search = ""
    var sort: Sort = .activity
    private(set) var editors: [DevApp] = DevApp.installed(DevApp.editorCandidates)
    private(set) var terminals: [DevApp] = DevApp.installed(DevApp.terminalCandidates)

    var preferredEditor: String? {
        didSet { UserDefaults.standard.set(preferredEditor, forKey: "preferredEditor") }
    }
    var preferredTerminal: String? {
        didSet { UserDefaults.standard.set(preferredTerminal, forKey: "preferredTerminal") }
    }

    // worktree（见 WorktreesView.swift）
    /// 仓库里登记了几个 worktree（数 .git/worktrees，不跑 git）；只有大于 0 的
    var worktreeCounts: [String: Int] = [:]
    /// worktree 那一行 → 它的主仓库（主仓库也在列表里时，worktree 不单独占一行，收在主仓库下面）
    var worktreeParents: [String: String] = [:]
    /// 展开了 worktree 的仓库
    var expandedWorktrees: Set<String> = []
    /// 查到的 worktree：仓库路径 → 状态（展开时才查，不轮询）
    var worktreeStates: [String: RepoWorktreesState] = [:]
    var worktreeRemoval: WorktreeRemovalRequest?
    var newWorktreeRequest: NewWorktreeRequest?
    var worktreeCleanup: WorktreeCleanupModel?
    var worktreeNotice: String?
    var worktreeNoticeIsFailure = false
    /// 调试截图用的示例数据：不跑 git、不读写磁盘
    @ObservationIgnored var sample = false

    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private var opened: [String: Double] = (UserDefaults.standard.dictionary(forKey: "repoOpened") as? [String: Double]) ?? [:]
    @ObservationIgnored private var statusQueue: [String] = []
    @ObservationIgnored private var statusRunning = 0
    @ObservationIgnored private var requested = Set<String>()
    var tasks: DevTaskCenter { app.tasks }
    private var env: LoginEnvironment { app.devEnv.env ?? LoginEnvironment.current() }

    init(app: AppModel) {
        self.app = app
        preferredEditor = UserDefaults.standard.string(forKey: "preferredEditor")
        preferredTerminal = UserDefaults.standard.string(forKey: "preferredTerminal")
    }

    var editor: DevApp? { editors.first { $0.id == preferredEditor } ?? editors.first }
    var terminal: DevApp? { terminals.first { $0.id == preferredTerminal } ?? terminals.first }

    var roots: [String] { app.prefs.projectRoots }

    // MARK: 扫描

    func scanIfNeeded() {
        guard !sample else { return }
        if lastScan == nil || Date().timeIntervalSince(lastScan!) > 600 { scan() } else if worktreeCounts.isEmpty { refreshWorktreeIndex() }
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        let roots = roots
        Task.detached(priority: .utility) {
            let list = Repos.find(roots: roots, cancel: CancelToken())
            Repos.saveCache(list)
            await MainActor.run {
                self.repos = list
                self.scanning = false
                self.lastScan = Date()
                // 已经查过状态的仓库重新查一次
                self.requested.removeAll()
                self.refreshWorktreeIndex()
            }
        }
    }

    /// 行出现在屏幕上时再查它的 git 状态（最多同时 4 个）
    func requestStatus(_ path: String) {
        guard !sample, requested.insert(path).inserted else { return }
        statusQueue.append(path)
        pump()
    }

    private func pump() {
        while statusRunning < 4, !statusQueue.isEmpty {
            let path = statusQueue.removeFirst()
            statusRunning += 1
            let cached = app.devEnv.env
            Task.detached(priority: .utility) {
                // 还没解析过登录环境时要跑一次登录 shell，放在后台做
                let env = cached ?? LoginEnvironment.current()
                let s = Repos.status(path, env: env)
                await MainActor.run {
                    if let s { self.statuses[path] = s }
                    self.statusRunning -= 1
                    self.pump()
                }
            }
        }
    }

    var visible: [RepoInfo] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        // 不搜索时，主仓库也在列表里的 worktree 收在主仓库下面（展开看），不单独占一行
        let filtered = q.isEmpty ? repos.filter { worktreeParents[$0.path] == nil } : repos.filter {
            $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q) || $0.stacks.contains { $0.lowercased().contains(q) }
                || ($0.branch ?? "").lowercased().contains(q)
        }
        switch sort {
        case .activity: return filtered.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
        case .name: return filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .opened: return filtered.sorted { (opened[$0.path] ?? 0, $0.lastActivity ?? .distantPast) > (opened[$1.path] ?? 0, $1.lastActivity ?? .distantPast) }
        }
    }

    func lastOpened(_ path: String) -> Date? { opened[path].map { Date(timeIntervalSince1970: $0) } }

    private func markOpened(_ path: String) {
        opened[path] = Date().timeIntervalSince1970
        if opened.count > 300 {
            for (k, _) in opened.sorted(by: { $0.value < $1.value }).prefix(opened.count - 300) { opened[k] = nil }
        }
        UserDefaults.standard.set(opened, forKey: "repoOpened")
    }

    // MARK: 打开

    /// 用编辑器打开（Xcode 优先打开工程文件）
    func open(_ path: String, with app: DevApp? = nil) {
        guard let a = app ?? editor else {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
            return
        }
        var target = URL(fileURLWithPath: path)
        if a.id == "com.apple.dt.Xcode" {
            let names = Paths.children(path)
            if let ws = names.first(where: { $0.hasSuffix(".xcworkspace") }) ?? names.first(where: { $0.hasSuffix(".xcodeproj") }) {
                target = URL(fileURLWithPath: Paths.join(path, ws))
            } else if names.contains("Package.swift") {
                target = URL(fileURLWithPath: Paths.join(path, "Package.swift"))
            }
        }
        NSWorkspace.shared.open([target], withApplicationAt: a.url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        markOpened(path)
    }

    func openInTerminal(_ path: String) {
        guard let t = terminal else { return }
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: t.url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        markOpened(path)
    }

    /// 在终端里运行一条命令（终端 / iTerm 能直接运行 .command；其他终端交给系统的“终端”）
    func runInTerminal(_ command: String, cwd: String?) {
        guard let file = try? ScriptCommands.terminalCommandFile(cwd: cwd, command: command) else { return }
        openCommandFile(file)
        if let cwd { markOpened(cwd) }
    }

    /// 用终端打开一个 .command 文件（新窗口里运行它）。设置里选的是终端 / iTerm 就用它，别的终端交给系统的“终端”
    func openCommandFile(_ file: String) {
        let runner = terminals.first { $0.id == preferredTerminal && ["com.apple.Terminal", "com.googlecode.iterm2"].contains($0.id) }
            ?? terminals.first { $0.id == "com.apple.Terminal" }
        if let runner {
            NSWorkspace.shared.open([URL(fileURLWithPath: file)], withApplicationAt: runner.url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        } else {
            NSWorkspace.shared.open(URL(fileURLWithPath: file))
        }
    }

    func openClaude(_ path: String) { runInTerminal("claude", cwd: path) }

    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

    /// 用设置的编辑器打开一个文件（脚本等）；没有编辑器时在访达中显示——不直接“打开”，免得 .sh 被关联到终端时直接运行
    func edit(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if let editor {
            NSWorkspace.shared.open([url], withApplicationAt: editor.url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        } else {
            reveal(path)
        }
    }

    func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    func git(_ path: String, _ args: [String], title: String) {
        tasks.run(title, argv: ["git", "-C", path] + args, env: env) { [weak self] _ in
            self?.requested.remove(path)
            self?.requestStatus(path)
        }
    }

    /// 项目要求的版本有没有装
    func requirementState(_ r: VersionRequirement) -> Bool? {
        guard let t = app.devEnv.toolchain(r.kind) else { return nil }
        let versions = t.installs.map(\.version) + [t.activeVersion].compactMap { $0 }
        var unknown = false
        for v in versions {
            switch ProjectVersions.satisfies(v, spec: r.spec) {
            case true?: return true
            case nil: unknown = true
            default: break
            }
        }
        return unknown ? nil : false
    }
}

// MARK: - 页面

struct ReposView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.repos
        VStack(spacing: 0) {
            ModuleHeader(section: .repos, subtitle: L("在 \(m.roots.map(Paths.display).joined(separator: L("、"))) 里找到 \(m.repos.count) 个 git 仓库")) {
                HStack(spacing: 10) {
                    TextField("搜索项目、路径、分支、技术栈", text: $m.search).textFieldStyle(.roundedBorder).frame(width: 220)
                        .pageSearchField()   // ⌘F
                    LeafTabs(options: [(ReposModel.Sort.activity, L("最近活动")), (.opened, L("最近打开")), (.name, L("名称"))], selection: $m.sort)
                    Menu {
                        Section("用这个编辑器打开") {
                            ForEach(m.editors) { e in
                                Button { m.preferredEditor = e.id } label: {
                                    if e.id == m.editor?.id { Label(e.name, systemImage: "checkmark") } else { Text(e.name) }
                                }
                            }
                        }
                        Section("终端") {
                            ForEach(m.terminals) { t in
                                Button { m.preferredTerminal = t.id } label: {
                                    if t.id == m.terminal?.id { Label(t.name, systemImage: "checkmark") } else { Text(t.name) }
                                }
                            }
                        }
                    } label: { Label(m.editor?.name ?? L("编辑器"), systemImage: "chevron.left.forwardslash.chevron.right") }
                        .menuStyle(.borderlessButton).fixedSize()
                    Button { m.scan() } label: { Label(m.scanning ? "扫描中…" : "重新扫描", systemImage: "arrow.clockwise") }
                        .disabled(m.scanning)
                }
            }
            if m.repos.isEmpty {
                if m.scanning {
                    ScanningView(title: L("正在找 git 仓库…"), detail: m.roots.map(Paths.display).joined(separator: L("、")))
                } else {
                    EmptyResultView(title: L("没有找到 git 仓库"), message: L("项目目录可以在 设置 › 开发 里修改（和“项目清理”共用）。"),
                                    symbol: "folder.badge.questionmark")
                }
            } else {
                ScrollView {
                    // 有 worktree 的仓库：一行汇总和“清理 worktree…”（不放在顶上那一排：窗口窄的时候那里已经很挤了）
                    if !m.worktreeCounts.isEmpty {
                        WorktreeSummaryBar()
                            .padding(.horizontal, 24)
                            .padding(.top, 20)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(m.visible) { repo in
                            RepoRow(repo: repo)
                            Divider().overlay(Theme.line)
                        }
                    }
                    .padding(.vertical, 4)
                    .studioCard()
                    .padding(.horizontal, 24)
                    .padding(.vertical, m.worktreeCounts.isEmpty ? 24 : 12)
                    .padding(.bottom, m.worktreeCounts.isEmpty ? 0 : 12)
                }
            }
        }
        .pinnedNotice(m.worktreeNotice, kind: m.worktreeNoticeIsFailure ? .failure : .info) { m.worktreeNotice = nil }
        .worktreeRemovalDialogs(m)
        .sheet(item: $m.worktreeCleanup) { cleanup in
            WorktreeCleanupSheet(cleanup: cleanup)
                .background(GlassBackdrop(dim: 0.55, glows: false))
                .momentsAppearance(model.prefs.appearanceMode.colorScheme)
                .environment(model)
        }
        .onAppear {
            m.scanIfNeeded()
            if model.devEnv.toolchains.isEmpty { model.devEnv.scanIfNeeded() }
        }
    }
}

private struct RepoRow: View {
    @Environment(AppModel.self) private var model
    let repo: RepoInfo
    @State private var hover = false

    var body: some View {
        let m = model.repos
        VStack(alignment: .leading, spacing: 0) {
            row(m)
            if m.expandedWorktrees.contains(repo.path) {
                RepoWorktreeList(repo: repo.path)
                    .transition(.opacity)
            }
        }
    }

    private func row(_ m: ReposModel) -> some View {
        let status = m.statuses[repo.path]
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(repo.name).font(.geist(14, .semibold))
                    if let b = repo.branch ?? repo.detachedHead.map({ "@" + $0 }) {
                        Label(b, systemImage: "arrow.triangle.branch").font(.geistMono(11)).foregroundStyle(Theme.ink2).lineLimit(1)
                    }
                    if let s = status {
                        if s.changed + s.untracked > 0 {
                            Pill(text: L("\(s.changed + s.untracked) 处改动"), color: Theme.warn)
                        }
                        if s.ahead > 0 { Pill(text: L("↑\(s.ahead) 未推送"), color: Theme.accent) }
                        if s.behind > 0 { Pill(text: "↓\(s.behind)", color: Theme.sky) }
                    }
                    if repo.isWorktree { Pill(text: L("工作树")) }
                    if let n = m.worktreeCounts[repo.path] {
                        WorktreeToggle(count: n, expanded: m.expandedWorktrees.contains(repo.path)) { m.toggleWorktrees(repo.path) }
                    }
                }
                HStack(spacing: 6) {
                    Text(Paths.display(repo.path)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                    ForEach(repo.stacks, id: \.self) { s in
                        Text(s).font(.geist(10.5, .medium)).foregroundStyle(Theme.ink2)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Theme.overlay(0.07)))
                    }
                    ForEach(repo.requirements) { r in
                        let ok = m.requirementState(r)
                        Text("\(r.kind.title) \(r.spec)").font(.geistMono(10)).foregroundStyle(ok == false ? Theme.danger : (ok == true ? Theme.ok : Theme.ink3))
                            .help(ok == false ? "\(r.file) 要求 \(r.kind.title) \(r.spec)，本机没有符合的版本（到“开发环境”里安装）" : "\(r.file) 要求 \(r.kind.title) \(r.spec)")
                    }
                }
            }
            Spacer(minLength: 12)
            Text(DateText.relative(repo.lastActivity)).font(.uiCaption).foregroundStyle(Theme.ink3)
            HStack(spacing: 4) {
                Button("打开") { m.open(repo.path) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                    .help("用 \(m.editor?.name ?? L("默认应用")) 打开")
                Button { m.openInTerminal(repo.path) } label: { Image(systemName: "terminal") }
                    .buttonStyle(StudioButtonStyle(kind: .quiet)).help("在 \(m.terminal?.name ?? L("终端")) 里打开")
                Menu {
                    Section("打开") {
                        ForEach(m.editors) { e in Button("用 \(e.name) 打开") { m.open(repo.path, with: e) } }
                        Button("在“终端”页里打开") { model.terminals.openWorkspace(repo.path) }
                        Button("在终端里运行 Claude Code") { m.openClaude(repo.path) }
                        Button("在访达中显示") { m.reveal(repo.path) }
                        if let web = repo.webURL, let url = URL(string: web) { Button("打开仓库网页") { NSWorkspace.shared.open(url) } }
                        Button("复制路径") { m.copyPath(repo.path) }
                    }
                    Section("git") {
                        Button("git fetch") { m.git(repo.path, ["fetch", "--prune"], title: L("\(repo.name)：git fetch")) }
                        Button("git pull --ff-only") { m.git(repo.path, ["pull", "--ff-only"], title: L("\(repo.name)：git pull")) }
                    }
                    Section("worktree") {
                        Button("新建 worktree…") { m.newWorktreeRequest = NewWorktreeRequest(repo: repo.path, name: repo.name) }
                        if m.worktreeCounts[repo.path] != nil {
                            Button("清理已合并的 worktree…") { m.startCleanup(repos: [repo.path]) }
                        }
                    }
                    Button("清理构建产物…") { model.section = .projects }
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            .opacity(hover ? 1 : 0.7)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { m.open(repo.path) }
        .onAppear { m.requestStatus(repo.path) }
    }
}

#if DEBUG
extension ReposModel {
    /// 截图用的示例项目和 worktree（名字、路径都是编的，不跑 git、不读写缓存）
    func loadSample() {
        sample = true
        let now = Date()
        let code = Paths.join(Paths.home, "code")
        func repo(_ name: String, _ branch: String, _ stacks: [String], hours: Double) -> RepoInfo {
            var r = RepoInfo(name: name, path: Paths.join(code, name))
            r.branch = branch
            r.stacks = stacks
            r.lastActivity = now.addingTimeInterval(-hours * 3600)
            return r
        }
        let demo = repo("demo-app", "main", ["Node", "Docker"], hours: 0.2)
        repos = [demo, repo("notes-api", "feat/search", ["Go"], hours: 5), repo("design-tokens", "main", ["Node"], hours: 30),
                 repo("infra-scripts", "main", ["Python"], hours: 200)]
        statuses = [demo.path: RepoStatus(changed: 0, untracked: 0, ahead: 1, behind: 0, upstream: "origin/main"),
                    repos[1].path: RepoStatus(changed: 3, untracked: 1, ahead: 0, behind: 2, upstream: "origin/feat/search")]
        lastScan = now
        let wt = Self.sampleWorktrees(repo: demo.path, now: now)
        worktreeCounts = [demo.path: wt.worktrees.count, repos[1].path: 1]
        worktreeStates = [demo.path: RepoWorktreesState(loading: false, result: wt, error: nil)]
        expandedWorktrees = [demo.path]
    }
}
#endif
