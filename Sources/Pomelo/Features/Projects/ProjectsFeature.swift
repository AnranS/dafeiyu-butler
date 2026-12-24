import Observation
import PomeloCore
import SwiftUI

@MainActor
@Observable
final class ProjectsViewModel {
    enum Phase { case idle, scanning, ready, deleting }

    @ObservationIgnored unowned let app: AppModel

    var phase: Phase = .idle
    var projects: [DevProject] = []
    var checked: Set<String> = []
    var expanded: Set<String> = []
    var onlyInactive = false
    var inactiveDays = 30
    var progress: ProjectArtifactFinder.Progress?
    var resultSheet: ReportBox?
    /// 等用户确认的删除
    var deleteRequest: DeleteRequest?
    /// 正在删除时的进度（底部操作栏显示它）
    private(set) var deleting: DeleteProgress?

    @ObservationIgnored private var cancel = CancelToken()

    init(app: AppModel) { self.app = app }

    var roots: [String] {
        get { app.prefs.projectRoots }
        set { app.prefs.projectRoots = newValue }
    }

    var visible: [DevProject] {
        onlyInactive ? projects.filter { $0.daysInactive >= inactiveDays } : projects
    }

    var totalSize: Int64 { projects.reduce(0) { $0 + $1.size } }

    var checkedArtifacts: [ProjectArtifact] { projects.flatMap(\.artifacts).filter { checked.contains($0.path) } }
    var checkedSize: Int64 { checkedArtifacts.reduce(0) { $0 + $1.size } }

    func scan() {
        // 正在删除时不能重新扫描：删除结束后要按原来的列表收尾
        guard phase != .deleting else { return }
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        phase = .scanning
        progress = nil
        let roots = self.roots
        Task { [self] in
            let result = await Task.detached(priority: .userInitiated) {
                ProjectArtifactFinder.find(roots: roots, cancel: token) { p in
                    onMain { [weak self] in self?.progress = p }
                }
            }.value
            guard !token.isCancelled else { return }
            self.projects = result
            self.selectInactive()
            self.phase = .ready
        }
    }

    func cancelScan() {
        cancel.cancel()
        phase = projects.isEmpty ? .idle : .ready
    }

    /// 默认只勾选 30 天未活动的项目
    func selectInactive() {
        checked = Set(projects.filter { $0.daysInactive >= inactiveDays }.flatMap { $0.artifacts.map(\.path) })
    }

    func state(_ p: DevProject) -> CheckState {
        CheckState(selected: p.artifacts.filter { checked.contains($0.path) }.count, total: p.artifacts.count)
    }

    func toggle(_ p: DevProject) {
        if state(p) == .on { for a in p.artifacts { checked.remove(a.path) } }
        else { for a in p.artifacts { checked.insert(a.path) } }
    }

    func toggle(_ a: ProjectArtifact) {
        if checked.contains(a.path) { checked.remove(a.path) } else { checked.insert(a.path) }
    }

    /// 点“删除所选”：先弹确认框
    func requestDelete() {
        let items = checkedArtifacts
        guard phase == .ready, !items.isEmpty else { return }
        deleteRequest = DeleteRequest(
            count: items.count, bytes: checkedSize, method: .permanent, unit: .directories,
            detail: L("这些目录会被直接删除（不进废纸篓）。构建产物下次编译时会自动生成；node_modules、虚拟环境、Pods 等需要重新执行安装命令。"))
    }

    func delete() {
        // 正在删的时候不能再来一次
        guard phase == .ready else { return }
        let items = checkedArtifacts
        guard !items.isEmpty else { return }
        // 构建产物可以重新生成，直接删除（移到废纸篓并不能腾出空间）
        let progress = DeleteProgress(method: .permanent)
        deleting = progress
        phase = .deleting
        Task {
            // 列表可能是很久以前扫出来的：轮到哪个目录，就先确认它现在还是“产物”
            // （还是个真目录、旁边的项目文件还在）。对不上的不删
            let outcome = await DeleteFlow.run(progress, total: items.count, steps: items.map { a -> DeleteFlow.Step in
                { ProjectArtifactFinder.recheck([a]) }
            })
            let dropped = outcome.gone.union(outcome.plan.invalid)
            self.projects = self.projects.compactMap { p in
                var p = p
                p.artifacts.removeAll { dropped.contains($0.path) }
                return p.artifacts.isEmpty ? nil : p
            }
            self.checked.formIntersection(Set(self.projects.flatMap { $0.artifacts.map(\.path) }))
            self.resultSheet = ReportBox(report: outcome.report, note: outcome.note(unit: .directories))
            self.app.recordCleanup(module: AppSection.projects.titleKey, report: outcome.report, items: outcome.gone.count)
            self.deleting = nil
            self.phase = .ready
        }
    }
}

struct ProjectsView: View {
    @Bindable var vm: ProjectsViewModel
    @State private var showRoots = false

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .projects) {
                HStack(spacing: 10) {
                    Button { showRoots.toggle() } label: {
                        Label(vm.roots.count == 1 ? Paths.display(vm.roots[0]) : L("\(vm.roots.count) 个位置"), systemImage: "folder")
                    }
                    .popover(isPresented: $showRoots) {
                        FolderListEditor(paths: Binding(get: { vm.roots }, set: { vm.roots = $0 }),
                                         message: L("选择存放代码的文件夹")).padding().frame(width: 360)
                    }
                    if vm.phase != .scanning {
                        PrimaryButton(title: vm.phase == .idle ? L("开始扫描") : L("重新扫描"), symbol: "magnifyingglass",
                                      disabled: vm.roots.isEmpty || vm.phase == .deleting) { vm.scan() }
                    }
                }
            }
            switch vm.phase {
            case .idle:
                VStack(spacing: 18) {
                    Spacer()
                    HeroIcon(symbol: "hammer.fill")
                    Text("清理项目里的依赖与构建产物").font(.uiTitle2.weight(.semibold))
                    Text("node_modules、Rust/Maven 的 target、Gradle 的 build 和 .gradle、Python 虚拟环境、Pods、.next、DerivedData……\n只识别有对应项目文件（如 package.json、Cargo.toml）的目录，默认只勾选 30 天没有动过的项目。")
                        .multilineTextAlignment(.center).foregroundStyle(Theme.ink3).frame(maxWidth: 640)
                    PrimaryButton(title: L("开始扫描"), symbol: "magnifyingglass") { vm.scan() }
                    Spacer()
                }
                .padding(30)
            case .scanning:
                ScanningView(title: L("正在查找项目…"), detail: vm.progress.map { Paths.display($0.currentPath) } ?? "",
                             bigNumber: vm.progress.map { "\($0.directories)" }, onCancel: { vm.cancelScan() })
            case .ready, .deleting:
                if vm.projects.isEmpty {
                    EmptyResultView(title: L("没有找到可清理的项目产物"), message: L("可以添加其他存放代码的文件夹后重新扫描。"))
                } else {
                    results
                }
            }
        }
        .sheet(item: $vm.resultSheet) { box in ResultSheet(report: box.report, note: box.note) { vm.resultSheet = nil } }
        .deleteConfirmation($vm.deleteRequest) { _ in vm.delete() }
    }

    private var results: some View {
        let busy = vm.phase == .deleting
        return VStack(spacing: 0) {
            HStack {
                Text("\(vm.projects.count) 个项目，共 \(ByteFormat.string(vm.totalSize))").font(.uiCallout.weight(.medium))
                Spacer()
                Toggle("只显示 \(vm.inactiveDays) 天未活动的项目", isOn: $vm.onlyInactive)
                Button("勾选不活跃项目") { vm.selectInactive() }
                Button("全不选") { vm.checked = [] }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            .disabled(busy)
            List {
                ForEach(vm.visible) { p in
                    let expanded = vm.expanded.contains(p.id)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Checkbox(state: vm.state(p), label: p.path == Paths.home ? L("主目录") : p.name) { vm.toggle(p) }
                            FileIcon(path: p.path, size: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(p.path == Paths.home ? L("主目录") : p.name).font(.uiCallout.weight(.medium))
                                    if p.isGitRepo { Pill(text: "Git", color: Theme.ink3) }
                                    if p.daysInactive < vm.inactiveDays { Pill(text: L("近期活跃"), color: Theme.warn) }
                                }
                                Text("\(Paths.display(p.path)) · \(p.daysInactive == 0 ? L("今天") : L("\(p.daysInactive) 天前"))有改动")
                                    .font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Text(p.artifacts.prefix(3).map(\.name).joined(separator: L("、")) + (p.artifacts.count > 3 ? L(" 等") : ""))
                                .font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                            Text(ByteFormat.string(p.size)).font(.uiCallout.monospacedDigit()).frame(width: 80, alignment: .trailing)
                            Button {
                                if expanded { vm.expanded.remove(p.id) } else { vm.expanded.insert(p.id) }
                            } label: {
                                Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0)).foregroundStyle(Theme.ink3)
                                    .frame(width: 20, height: 20).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(expanded ? "收起" : "展开")
                        }
                        if expanded {
                            ForEach(p.artifacts) { a in
                                HStack(spacing: 8) {
                                    Checkbox(state: vm.checked.contains(a.path) ? .on : .off, label: Paths.display(a.path)) { vm.toggle(a) }
                                    Image(systemName: "folder").foregroundStyle(Theme.ink3)
                                    Text(a.path.hasPrefix(p.path) ? String(a.path.dropFirst(p.path.count + 1)) : Paths.display(a.path))
                                        .font(.uiCaption).lineLimit(1).truncationMode(.middle)
                                    Pill(text: a.kind)
                                    Spacer()
                                    Text(ByteFormat.string(a.size)).font(.uiCaption.monospacedDigit()).foregroundStyle(Theme.ink3)
                                    Button { FinderActions.reveal(a.path) } label: { Image(systemName: "magnifyingglass") }
                                        .buttonStyle(.borderless).help("在访达中显示")
                                }
                                .padding(.leading, 36)
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
            .listStyle(.inset)
            .lockedWhileDeleting(busy)
            ActionBar {
                Text("只删除依赖与构建目录，源代码不会被触碰").font(.uiCaption).foregroundStyle(Theme.ink3)
            } trailing: {
                if let progress = vm.deleting {
                    DeletingBar(progress: progress)
                } else {
                    Text("已勾选 \(vm.checkedArtifacts.count) 个 · \(ByteFormat.string(vm.checkedSize))").foregroundStyle(Theme.ink3)
                    PrimaryButton(title: L("删除所选"), symbol: "trash", disabled: vm.checked.isEmpty) {
                        vm.requestDelete()
                    }
                }
            }
        }
    }
}
