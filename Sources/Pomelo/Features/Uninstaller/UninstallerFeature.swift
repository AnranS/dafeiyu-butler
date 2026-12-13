import AppKit
import Observation
import PomeloCore
import SwiftUI

@MainActor
@Observable
final class UninstallerViewModel {
    enum Tab: String, CaseIterable, Identifiable {
        case apps = "已安装的应用", orphans = "已删除应用的残留"
        var id: String { rawValue }
    }
    enum SortKey: String, CaseIterable, Identifiable {
        case size = "按大小", name = "按名称", lastUsed = "按上次使用"
        var id: String { rawValue }
    }

    @ObservationIgnored unowned let app: AppModel

    var tab: Tab = .apps
    var apps: [AppEntry] = []
    var loadingApps = false
    var search = ""
    var sortKey: SortKey = .size
    var selectedAppID: String?
    var leftovers: [Leftover] = []
    var checkedLeftovers: Set<String> = []
    var loadingLeftovers = false
    var includeApp = true

    var orphans: [OrphanGroup] = []
    var checkedOrphans: Set<String> = []
    var expandedOrphans: Set<String> = []
    var loadingOrphans = false
    var orphansLoaded = false

    var working = false
    var confirmUninstall = false
    var confirmOrphans = false
    var resultSheet: ReportBox?

    init(app: AppModel) { self.app = app }

    var visibleApps: [AppEntry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let list = q.isEmpty ? apps : apps.filter {
            $0.app.name.lowercased().contains(q) || $0.app.bundleID.lowercased().contains(q)
        }
        switch sortKey {
        case .size: return list.sorted { $0.size > $1.size }
        case .name: return list.sorted { $0.app.name.localizedStandardCompare($1.app.name) == .orderedAscending }
        case .lastUsed: return list.sorted { ($0.lastUsed ?? .distantPast) < ($1.lastUsed ?? .distantPast) }
        }
    }

    var selectedApp: AppEntry? { apps.first { $0.id == selectedAppID } }

    var checkedLeftoverSize: Int64 {
        leftovers.filter { checkedLeftovers.contains($0.path) }.reduce(0) { $0 + $1.size }
    }

    var totalUninstallSize: Int64 { (includeApp ? (selectedApp?.size ?? 0) : 0) + checkedLeftoverSize }

    func loadApps(force: Bool = false) {
        guard !loadingApps, apps.isEmpty || force else { return }
        loadingApps = true
        Task {
            let catalog = await app.loadCatalog(force: force)
            let own = app.ownBundleID
            let list = AppInventory.uninstallableApps(catalog: catalog, ownBundleID: own)
            self.apps = list.map { AppEntry(app: $0, size: 0, lastUsed: nil) }
            if let bid = self.pendingBundleID {
                self.pendingBundleID = nil
                if let e = self.entry(bundleID: bid) { self.select(e.id) }
            }
            let sizes = await Task.detached(priority: .userInitiated) { AppInventory.sizes(of: list) }.value
            let used = await Task.detached(priority: .utility) { () -> [String: Date] in
                var out: [String: Date] = [:]
                for a in list { if let d = AppInventory.lastUsed(a.path) { out[a.path] = d } }
                return out
            }.value
            self.apps = list.map { AppEntry(app: $0, size: sizes[$0.path] ?? 0, lastUsed: used[$0.path]) }
            self.loadingApps = false
            if self.selectedAppID == nil { self.selectedAppID = self.visibleApps.first?.id; self.loadLeftovers() }
        }
    }

    func select(_ id: String?) {
        selectedAppID = id
        loadLeftovers()
    }

    /// 外部（如 dafeiyu://uninstaller?app=…）指定要查看的应用；列表还没加载时先记下来
    private var pendingBundleID: String?

    private func entry(bundleID: String) -> AppEntry? {
        apps.first { $0.app.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    func select(bundleID: String) {
        tab = .apps
        search = ""
        if let e = entry(bundleID: bundleID) {
            select(e.id)
        } else {
            pendingBundleID = bundleID
            loadApps()
        }
    }

    func loadLeftovers() {
        guard let entry = selectedApp else { leftovers = []; return }
        loadingLeftovers = true
        leftovers = []
        includeApp = true
        let target = entry.app
        Task {
            let catalog = await app.loadCatalog()
            let result = await Task.detached(priority: .userInitiated) { () -> [Leftover] in
                let team = AppInventory.teamID(of: target.path)
                return LeftoverFinder.find(for: target, catalog: catalog, teamID: team)
            }.value
            guard self.selectedAppID == entry.id else { return }
            self.leftovers = result
            self.checkedLeftovers = Set(result.filter(\.selectedByDefault).map(\.path))
            self.loadingLeftovers = false
        }
    }

    func toggleLeftover(_ l: Leftover) {
        if checkedLeftovers.contains(l.path) { checkedLeftovers.remove(l.path) } else { checkedLeftovers.insert(l.path) }
    }

    var isSelectedAppRunning: Bool {
        guard let a = selectedApp else { return false }
        return RunningApps.isRunning(a.app.bundleID)
    }

    func uninstall() {
        guard let entry = selectedApp else { return }
        let removeApp = includeApp
        let chosen = leftovers.filter { checkedLeftovers.contains($0.path) }
        working = true
        Task {
            let report = await Task.detached(priority: .userInitiated) { () -> RemovalReport in
                if removeApp && RunningApps.isRunning(entry.app.bundleID) {
                    _ = RunningApps.quit([entry.app.bundleID], timeout: 10)
                }
                return Uninstaller.uninstall(app: removeApp ? entry.app : nil, leftovers: chosen)
            }.value
            self.working = false
            self.resultSheet = ReportBox(report: report)
            self.app.recordCleanup(module: AppSection.uninstaller.titleKey, report: report, items: chosen.count + (removeApp ? 1 : 0))
            if removeApp && !Paths.exists(entry.app.path) {
                self.apps.removeAll { $0.id == entry.id }
                self.selectedAppID = self.visibleApps.first?.id
                _ = await self.app.loadCatalog(force: true)
            }
            self.loadLeftovers()
        }
    }

    // MARK: 残留

    func loadOrphans() {
        guard !loadingOrphans else { return }
        loadingOrphans = true
        Task {
            let catalog = await app.loadCatalog()
            let own = app.ownBundleID
            let result = await Task.detached(priority: .userInitiated) {
                OrphanFinder.find(catalog: catalog, ownBundleID: own)
            }.value
            self.orphans = result
            // 默认不勾选：是否删除由你决定
            self.checkedOrphans = []
            self.loadingOrphans = false
            self.orphansLoaded = true
        }
    }

    func orphanState(_ g: OrphanGroup) -> CheckState {
        CheckState(selected: g.items.filter { checkedOrphans.contains($0.path) }.count, total: g.items.count)
    }

    func toggleOrphanGroup(_ g: OrphanGroup) {
        if orphanState(g) == .on { for i in g.items { checkedOrphans.remove(i.path) } }
        else { for i in g.items { checkedOrphans.insert(i.path) } }
    }

    var checkedOrphanItems: [Leftover] { orphans.flatMap(\.items).filter { checkedOrphans.contains($0.path) } }

    func deleteOrphans() {
        let items = checkedOrphanItems
        working = true
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                Uninstaller.uninstall(app: nil, leftovers: items)
            }.value
            self.working = false
            self.resultSheet = ReportBox(report: report)
            self.app.recordCleanup(module: LKey("应用残留"), report: report, items: items.count)
            let gone = Set(items.map(\.path).filter { !Paths.exists($0) })
            self.orphans = self.orphans.compactMap { g in
                var g = g
                g.items.removeAll { gone.contains($0.path) }
                return g.items.isEmpty ? nil : g
            }
            self.checkedOrphans.subtract(gone)
        }
    }
}

struct UninstallerView: View {
    @Bindable var vm: UninstallerViewModel

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .uninstaller) {
                LeafTabs(options: UninstallerViewModel.Tab.allCases.map { ($0, L10n.lookup($0.rawValue)) }, selection: $vm.tab)
            }
            switch vm.tab {
            case .apps: appsTab
            case .orphans: orphansTab
            }
        }
        .onAppear { vm.loadApps() }
        .onChange(of: vm.tab) { if vm.tab == .orphans && !vm.orphansLoaded { vm.loadOrphans() } }
        .sheet(item: $vm.resultSheet) { box in ResultSheet(report: box.report) { vm.resultSheet = nil } }
        .confirmationDialog(confirmTitle, isPresented: $vm.confirmUninstall, titleVisibility: .visible) {
            Button(vm.includeApp ? "卸载" : "清除数据", role: .destructive) { vm.uninstall() }
        } message: {
            Text(confirmMessage)
        }
        .confirmationDialog("删除 \(vm.checkedOrphanItems.count) 个残留项目？", isPresented: $vm.confirmOrphans, titleVisibility: .visible) {
            Button("移到废纸篓", role: .destructive) { vm.deleteOrphans() }
        } message: {
            Text("共 \(ByteFormat.string(vm.checkedOrphanItems.reduce(0) { $0 + $1.size }))。这些项目会移到废纸篓，可以恢复。")
        }
    }

    private var confirmTitle: String {
        guard let a = vm.selectedApp else { return "" }
        return vm.includeApp ? L("卸载“\(a.app.name)”？") : L("清除“\(a.app.name)”的数据？")
    }

    private var confirmMessage: String {
        var lines: [String] = []
        if vm.includeApp { lines.append(L("应用本体会移到废纸篓。")) }
        lines.append(L("勾选的 \(vm.checkedLeftovers.count) 个相关项目（\(ByteFormat.string(vm.checkedLeftoverSize))）都会移到废纸篓，可以恢复；系统目录中的项目需要输入管理员密码。"))
        if vm.isSelectedAppRunning && vm.includeApp { lines.append(L("应用正在运行，将先退出它。")) }
        if !vm.includeApp { lines.append(L("清除数据后，应用会回到首次启动时的状态（登录、设置都会丢失）。")) }
        return lines.joined(separator: "\n")
    }

    // MARK: 应用列表

    private var appsTab: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("搜索应用", text: $vm.search).textFieldStyle(.roundedBorder)
                    Picker("", selection: $vm.sortKey) {
                        ForEach(UninstallerViewModel.SortKey.allCases) { Text(L10n.lookup($0.rawValue)).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                }
                .padding(10)
                List(selection: Binding(get: { vm.selectedAppID }, set: { vm.select($0) })) {
                    ForEach(vm.visibleApps) { entry in
                        HStack(spacing: 10) {
                            HintIcon(hint: .file(entry.app.path), size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.app.name).lineLimit(1)
                                Text(entry.lastUsed.map { "上次使用：\(DateText.relative($0))" } ?? "上次使用：未知")
                                    .font(.uiCaption).foregroundStyle(Theme.ink3)
                            }
                            Spacer()
                            Text(entry.size > 0 ? ByteFormat.string(entry.size) : "…").font(.uiCallout.monospacedDigit())
                                .foregroundStyle(Theme.ink3)
                        }
                        .padding(.vertical, 2)
                        .tag(entry.id)
                    }
                }
                .listStyle(.inset)
                .overlay { if vm.loadingApps && vm.apps.isEmpty { ProgressView("正在读取应用列表…") } }
            }
            .frame(width: 340)
            Divider()
            if let entry = vm.selectedApp {
                appDetail(entry)
            } else {
                EmptyResultView(title: L("选择一个应用"), message: L("查看它占用的空间和相关文件"), symbol: "app.dashed")
            }
        }
    }

    private func appDetail(_ entry: AppEntry) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                HintIcon(hint: .file(entry.app.path), size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.app.name).font(.uiTitle2.weight(.semibold))
                        if entry.app.isAppStore { Pill(text: "App Store", color: Color.pomelo) }
                        if vm.isSelectedAppRunning { Pill(text: L("运行中"), color: Theme.warn) }
                    }
                    Text("\(entry.app.bundleID) · 版本 \(entry.app.version ?? L("未知"))").font(.uiCallout).foregroundStyle(Theme.ink3)
                    Text(Paths.display(entry.app.path)).font(.uiCaption).foregroundStyle(Theme.ink3).textSelection(.enabled)
                    Text("应用 \(ByteFormat.string(entry.size)) · 上次使用 \(entry.lastUsed.map { DateText.full($0) } ?? L("未知"))")
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                    if entry.isProtected {
                        Label("这是安全 / 管控 / 网络类软件，直接删除可能残留系统扩展或违反公司 IT 策略。请使用它自带的卸载程序，或联系 IT。",
                              systemImage: "lock.shield")
                            .font(.uiCaption).foregroundStyle(Theme.warn)
                    }
                }
                Spacer()
                Button { FinderActions.reveal(entry.app.path) } label: { Image(systemName: "magnifyingglass") }
                    .help("在访达中显示")
            }
            .padding(20)
            Divider()
            HStack {
                Text("相关文件").font(.uiHeadline)
                if vm.loadingLeftovers { ProgressView().controlSize(.small) }
                Spacer()
                Text("“确定”= 按 bundle id 精确匹配；“很可能”= 按名称匹配；“可能”= 与同开发者其他应用共享")
                    .font(.uiCaption2).foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            List {
                HStack(spacing: 10) {
                    Checkbox(state: vm.includeApp ? .on : .off) { vm.includeApp.toggle() }
                    HintIcon(hint: .file(entry.app.path), size: 22)
                    Text("应用本体").font(.uiCallout)
                    Spacer()
                    Text(ByteFormat.string(entry.size)).font(.uiCallout.monospacedDigit())
                }
                ForEach(Leftover.Kind.allCases, id: \.self) { kind in
                    let items = vm.leftovers.filter { $0.kind == kind }
                    if !items.isEmpty {
                        Section(kind.title) {
                            ForEach(items) { l in
                                HStack(spacing: 10) {
                                    Checkbox(state: vm.checkedLeftovers.contains(l.path) ? .on : .off) { vm.toggleLeftover(l) }
                                    FileIcon(path: l.path, size: 18)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(Paths.display(l.path)).font(.uiCaption).lineLimit(1).truncationMode(.middle)
                                        HStack(spacing: 4) {
                                            Pill(text: l.confidence.label, color: l.confidence == .high ? Theme.ok : l.confidence == .medium ? .blue : Theme.warn)
                                            if l.needsAdmin { Pill(text: L("需管理员"), color: Color.pomelo) }
                                        }
                                    }
                                    Spacer()
                                    Text(ByteFormat.string(l.size)).font(.uiCaption.monospacedDigit()).foregroundStyle(Theme.ink3)
                                    Button { FinderActions.reveal(l.path) } label: { Image(systemName: "magnifyingglass") }
                                        .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            ActionBar {
                Text("合计 \(ByteFormat.string(vm.totalUninstallSize))").font(.uiCallout.weight(.medium))
            } trailing: {
                Button("仅清除数据") {
                    vm.includeApp = false
                    vm.confirmUninstall = true
                }
                .disabled(vm.checkedLeftovers.isEmpty || vm.working || entry.isProtected)
                .help("保留应用，删除它的缓存、设置与数据（相当于重置）")
                PrimaryButton(title: vm.working ? L("正在卸载…") : L("卸载"), symbol: "trash",
                              disabled: vm.working || vm.loadingLeftovers || entry.isProtected) {
                    vm.includeApp = true
                    vm.confirmUninstall = true
                }
            }
        }
    }

    // MARK: 残留

    private var orphansTab: some View {
        VStack(spacing: 0) {
            if vm.loadingOrphans {
                ScanningView(title: L("正在查找已删除应用的残留…"), detail: L("检查 ~/Library 中不属于任何已安装应用的文件"))
            } else if vm.orphans.isEmpty {
                EmptyResultView(title: L("没有发现残留"), message: L("~/Library 中没有找到已删除应用留下的文件。"))
            } else {
                HStack {
                    Text("这些文件以应用标识命名，但对应的应用已不在这台 Mac 上。默认不勾选，请逐项确认。")
                        .font(.uiCallout).foregroundStyle(Theme.ink3)
                    Spacer()
                    Button { vm.loadOrphans() } label: { Label("重新扫描", systemImage: "arrow.clockwise") }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                List {
                    ForEach(vm.orphans) { g in
                        let expanded = vm.expandedOrphans.contains(g.id)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Checkbox(state: vm.orphanState(g)) { vm.toggleOrphanGroup(g) }
                                SymbolTile(symbol: "shippingbox", size: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(g.displayName).font(.uiCallout.weight(.medium))
                                        Pill(text: g.confidence.label, color: g.confidence == .high ? Theme.ok : g.confidence == .medium ? .blue : Theme.warn)
                                    }
                                    Text("\(g.identifier) · \(g.items.count) 项").font(.uiCaption).foregroundStyle(Theme.ink3)
                                }
                                Spacer()
                                Text(ByteFormat.string(g.size)).font(.uiCallout.monospacedDigit())
                                Button {
                                    if expanded { vm.expandedOrphans.remove(g.id) } else { vm.expandedOrphans.insert(g.id) }
                                } label: {
                                    Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0)).foregroundStyle(Theme.ink3)
                                        .frame(width: 20, height: 20).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            if expanded {
                                ForEach(g.items) { l in
                                    HStack(spacing: 8) {
                                        Checkbox(state: vm.checkedOrphans.contains(l.path) ? .on : .off) {
                                            if vm.checkedOrphans.contains(l.path) { vm.checkedOrphans.remove(l.path) } else { vm.checkedOrphans.insert(l.path) }
                                        }
                                        Text(l.kind.title).font(.uiCaption).foregroundStyle(Theme.ink3).frame(width: 90, alignment: .leading)
                                        Text(Paths.display(l.path)).font(.uiCaption).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(ByteFormat.string(l.size)).font(.uiCaption.monospacedDigit()).foregroundStyle(Theme.ink3)
                                        Button { FinderActions.reveal(l.path) } label: { Image(systemName: "magnifyingglass") }
                                            .buttonStyle(.borderless)
                                    }
                                    .padding(.leading, 30)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset)
                ActionBar {
                    Text("共 \(vm.orphans.count) 个应用的残留，\(ByteFormat.string(vm.orphans.reduce(0) { $0 + $1.size }))")
                        .font(.uiCallout).foregroundStyle(Theme.ink3)
                } trailing: {
                    Text("已勾选 \(ByteFormat.string(vm.checkedOrphanItems.reduce(0) { $0 + $1.size }))").foregroundStyle(Theme.ink3)
                    PrimaryButton(title: L("删除所选"), symbol: "trash", disabled: vm.checkedOrphans.isEmpty || vm.working) {
                        vm.confirmOrphans = true
                    }
                }
            }
        }
    }
}
