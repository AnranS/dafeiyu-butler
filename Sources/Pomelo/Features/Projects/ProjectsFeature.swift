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
    var confirm = false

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
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        phase = .scanning
        progress = nil
        let roots = self.roots
        Task {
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

    func delete() {
        let items = checkedArtifacts
        phase = .deleting
        Task {
            let report = await Task.detached(priority: .userInitiated) { () -> RemovalReport in
                let remover = Remover()
                var r = RemovalReport()
                // 构建产物可以重新生成，直接删除（移到废纸篓并不能腾出空间）
                for a in items { r.merge(remover.remove(CleanTarget(path: a.path), method: .permanent, origin: .user)) }
                return r
            }.value
            let gone = Set(items.map(\.path).filter { !Paths.exists($0) })
            self.projects = self.projects.compactMap { p in
                var p = p
                p.artifacts.removeAll { gone.contains($0.path) }
                return p.artifacts.isEmpty ? nil : p
            }
            self.checked.subtract(gone)
            self.resultSheet = ReportBox(report: report)
            self.app.recordCleanup(module: AppSection.projects.titleKey, report: report, items: gone.count)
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
                                      disabled: vm.roots.isEmpty) { vm.scan() }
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
        .sheet(item: $vm.resultSheet) { box in ResultSheet(report: box.report) { vm.resultSheet = nil } }
        .confirmationDialog("删除 \(vm.checkedArtifacts.count) 个目录（\(ByteFormat.string(vm.checkedSize))）？",
                            isPresented: $vm.confirm, titleVisibility: .visible) {
            Button("删除", role: .destructive) { vm.delete() }
        } message: {
            Text("这些目录会被直接删除（不进废纸篓）。构建产物下次编译时会自动生成；node_modules、虚拟环境、Pods 等需要重新执行安装命令。")
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(vm.projects.count) 个项目，共 \(ByteFormat.string(vm.totalSize))").font(.uiCallout.weight(.medium))
                Spacer()
                Toggle("只显示 \(vm.inactiveDays) 天未活动的项目", isOn: $vm.onlyInactive)
                Button("勾选不活跃项目") { vm.selectInactive() }
                Button("全不选") { vm.checked = [] }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            List {
                ForEach(vm.visible) { p in
                    let expanded = vm.expanded.contains(p.id)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Checkbox(state: vm.state(p)) { vm.toggle(p) }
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
                        }
                        if expanded {
                            ForEach(p.artifacts) { a in
                                HStack(spacing: 8) {
                                    Checkbox(state: vm.checked.contains(a.path) ? .on : .off) { vm.toggle(a) }
                                    Image(systemName: "folder").foregroundStyle(Theme.ink3)
                                    Text(a.path.hasPrefix(p.path) ? String(a.path.dropFirst(p.path.count + 1)) : Paths.display(a.path))
                                        .font(.uiCaption).lineLimit(1).truncationMode(.middle)
                                    Pill(text: a.kind)
                                    Spacer()
                                    Text(ByteFormat.string(a.size)).font(.uiCaption.monospacedDigit()).foregroundStyle(Theme.ink3)
                                    Button { FinderActions.reveal(a.path) } label: { Image(systemName: "magnifyingglass") }
                                        .buttonStyle(.borderless)
                                }
                                .padding(.leading, 36)
                            }
                        }
                    }
                    .padding(.vertical, 3)
                }
            }
            .listStyle(.inset)
            ActionBar {
                Text("只删除依赖与构建目录，源代码不会被触碰").font(.uiCaption).foregroundStyle(Theme.ink3)
            } trailing: {
                Text("已勾选 \(vm.checkedArtifacts.count) 个 · \(ByteFormat.string(vm.checkedSize))").foregroundStyle(Theme.ink3)
                PrimaryButton(title: L("删除所选"), symbol: "trash", disabled: vm.checked.isEmpty || vm.phase == .deleting) {
                    vm.confirm = true
                }
            }
        }
    }
}
