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
    /// 点了“重新读取”，还没读完（按钮转圈）。页面自己在后台对列表时不转
    private(set) var reloading = false
    var search = ""
    var sortKey: SortKey = .size
    var selectedAppID: String?
    var leftovers: [Leftover] = []
    var checkedLeftovers: Set<String> = []
    var loadingLeftovers = false
    /// “应用本体”那一行的勾：勾着是卸载，去掉就只清除数据
    var includeApp = true
    /// 确认框问的这一次要不要连应用本体一起移走（“仅清除数据”按钮不动上面的勾，只把这里设成 false）
    var removeAppOnConfirm = true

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

    /// 正在读的时候又来了一次请求：读完再照这个来一遍（否则刚装好的应用、刚点的“重新读取”会被吞掉）
    @ObservationIgnored private var queuedReload: (force: Bool, freshCatalog: Bool)?

    /// 读已安装的应用。App 常驻后台，列表可能是几天前读的，所以页面每次回到眼前都会调一次：
    /// - 平时：对一遍现在装着哪些应用（应用索引超过 catalogMaxAge 秒才重读）。还在的沿用已经算好的大小，
    ///   只给新出现的应用算大小；删掉的从列表里拿走
    /// - force（点“重新读取”）：应用索引、大小、上次使用时间全部重读
    /// - freshCatalog：只强制重读应用索引（要找的应用不在列表里，多半是刚装的）
    func loadApps(force: Bool = false, freshCatalog: Bool = false, catalogMaxAge: TimeInterval = 30) {
        if force { reloading = true }
        if loadingApps {
            if force || freshCatalog {
                queuedReload = (force || queuedReload?.force == true, freshCatalog || queuedReload?.freshCatalog == true)
            }
            return
        }
        loadingApps = true
        let known = Dictionary(apps.map { ($0.app.path, $0) }, uniquingKeysWith: { a, _ in a })
        Task {
            let catalog = await app.loadCatalog(force: force || freshCatalog, maxAge: catalogMaxAge)
            let own = app.ownBundleID
            let list = AppInventory.uninstallableApps(catalog: catalog, ownBundleID: own)
            // 算过的大小先沿用，列表不会闪成一排“…”
            let next = list.map {
                AppEntry(app: $0, size: known[$0.path]?.size ?? 0, lastUsed: known[$0.path]?.lastUsed, teamID: known[$0.path]?.teamID)
            }
            // 没变就不写：页面每次回到眼前都会跑到这里，白写一次，整个列表就要跟着重算一遍
            if next != self.apps { self.apps = next }
            if let bid = self.pendingBundleID {
                if let e = self.entry(bundleID: bid) {
                    self.pendingBundleID = nil
                    self.select(e.id)
                } else if self.queuedReload == nil {
                    // 后面没有排着的重读了，还是找不到：不等了（留着的话，哪天装上了选中项会突然跳过去）
                    self.pendingBundleID = nil
                }
            }
            let fresh = force ? list : list.filter { known[$0.path] == nil }
            if !fresh.isEmpty {
                let sizes = await Task.detached(priority: .userInitiated) { AppInventory.sizes(of: fresh) }.value
                let used = await Task.detached(priority: .utility) { () -> [String: Date] in
                    var out: [String: Date] = [:]
                    for a in fresh { if let d = AppInventory.lastUsed(a.path) { out[a.path] = d } }
                    return out
                }.value
                // 按现在的列表更新（算大小的这段时间里可能刚卸载了一个，不能把它写回来）
                let measured = Set(fresh.map(\.path))
                self.apps = self.apps.map { e in
                    guard measured.contains(e.app.path) else { return e }
                    return AppEntry(app: e.app, size: sizes[e.app.path] ?? e.size, lastUsed: used[e.app.path])
                }
            }
            self.loadingApps = false
            // 还没选，或者选中的应用已经不在了（在别处被删了）：选第一个
            if self.selectedApp == nil {
                self.selectedAppID = self.visibleApps.first?.id
                self.loadLeftovers()
            }
            if let next = self.queuedReload {
                self.queuedReload = nil
                self.loadApps(force: next.force, freshCatalog: next.freshCatalog)
            } else {
                self.reloading = false
            }
        }
    }

    /// 页面回到眼前（切到这一页、窗口重新打开），或者从别的 App 切回来：多半刚在访达里装了、删了应用，
    /// 把列表对一遍。应用索引几秒内刚读过就不重读（这几个时机常常一起来）。
    /// 正在卸载时不动：输管理员密码的那个框也会让 App 失去、再拿回焦点，这时候换列表会把正在处理的应用换掉
    func refreshWhenBack() {
        guard !working else { return }
        loadApps(catalogMaxAge: 3)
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
            // 列表里没有：多半是列表读完之后才装的，重读一遍应用索引再找
            pendingBundleID = bundleID
            loadApps(freshCatalog: true)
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
        guard !working, let entry = selectedApp else { return }
        let removeApp = removeAppOnConfirm
        let chosen = leftovers.filter { checkedLeftovers.contains($0.path) }
        guard removeApp || !chosen.isEmpty else { return }
        working = true
        Task {
            let report = await Task.detached(priority: .userInitiated) { () -> RemovalReport in
                // 应用不肯退出（比如弹着“要保存吗”）就不往下做，什么都不删
                if removeApp, let refused = Uninstaller.quitBeforeUninstall(entry.app) { return refused }
                return Uninstaller.uninstall(app: removeApp ? entry.app : nil, leftovers: chosen)
            }.value
            self.working = false
            self.resultSheet = ReportBox(report: report)
            self.app.recordCleanup(module: AppSection.uninstaller.titleKey, report: report, items: chosen.count + (removeApp ? 1 : 0))
            // 卸载的这会儿用户可能已经点到别的应用上了：那就不动选中项，也不重读它的相关项目
            let wasSelected = self.selectedAppID == entry.id
            if removeApp && !Paths.exists(entry.app.path) {
                self.apps.removeAll { $0.id == entry.id }
                if self.selectedApp == nil { self.selectedAppID = self.visibleApps.first?.id }
                _ = await self.app.loadCatalog(force: true)
            }
            if wasSelected { self.loadLeftovers() }
        }
    }

    // MARK: 残留

    func loadOrphans() {
        guard !loadingOrphans, !working else { return }
        loadingOrphans = true
        Task {
            // 一定用刚读的应用索引：拿旧索引判断，刚装的应用的数据会被当成“已删除应用的残留”
            let catalog = await app.loadCatalog(force: true)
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
        guard !working, !loadingOrphans else { return }
        let checked = checkedOrphans
        let groups = orphans.compactMap { g -> OrphanGroup? in
            var g = g
            g.items.removeAll { !checked.contains($0.path) }
            return g.items.isEmpty ? nil : g
        }
        guard !groups.isEmpty else { return }
        working = true
        Task {
            // 残留列表可能是很久以前查的：期间把应用装回来了，它的数据就不再是残留。
            // 用刚读的应用索引再对一遍，对应的应用现在装着的那几组不删
            let catalog = await app.loadCatalog(force: true)
            let own = app.ownBundleID
            let (report, stale, gone) = await Task.detached(priority: .userInitiated) { () -> (RemovalReport, Set<String>, Set<String>) in
                let check = OrphanFinder.recheck(groups, catalog: catalog, ownBundleID: own)
                var report = Uninstaller.uninstall(app: nil, leftovers: check.removable)
                report.failures.insert(contentsOf: check.skipped, at: 0)
                let paths = groups.flatMap { $0.items.map(\.path) }
                return (report, check.staleGroups, Set(paths.filter { !Paths.exists($0) }))
            }.value
            self.working = false
            self.resultSheet = ReportBox(report: report, note: stale.isEmpty ? nil : L("\(stale.count) 个应用现在已经装回来了，它们的数据没有动。"))
            self.app.recordCleanup(module: LKey("应用残留"), report: report, items: gone.count)
            self.orphans = self.orphans.compactMap { g in
                if stale.contains(g.id) { return nil }
                var g = g
                g.items.removeAll { gone.contains($0.path) }
                return g.items.isEmpty ? nil : g
            }
            self.checkedOrphans.formIntersection(Set(self.orphans.flatMap { $0.items.map(\.path) }))
        }
    }
}

struct UninstallerView: View {
    @Bindable var vm: UninstallerViewModel
    @Environment(\.windowOnScreen) private var windowOnScreen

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
        // 应用是在别处装、删的，这里不会自己知道：切到这一页、窗口重新打开时对一遍……
        .whileOnScreen { visible in if visible { vm.refreshWhenBack() } }
        // ……窗口一直开着、从访达切回来时也对一遍
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if windowOnScreen { vm.refreshWhenBack() }
        }
        .onChange(of: vm.tab) { if vm.tab == .orphans && !vm.orphansLoaded { vm.loadOrphans() } }
        .sheet(item: $vm.resultSheet) { box in ResultSheet(report: box.report, note: box.note) { vm.resultSheet = nil } }
        .confirmationDialog(confirmTitle, isPresented: $vm.confirmUninstall, titleVisibility: .visible) {
            Button(vm.removeAppOnConfirm ? "卸载" : "清除数据", role: .destructive) { vm.uninstall() }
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
        return vm.removeAppOnConfirm ? L("卸载“\(a.app.name)”？") : L("清除“\(a.app.name)”的数据？")
    }

    private var confirmMessage: String {
        let removeApp = vm.removeAppOnConfirm
        var lines: [String] = []
        if removeApp { lines.append(L("应用本体会移到废纸篓。")) }
        lines.append(L("勾选的 \(vm.checkedLeftovers.count) 个相关项目（\(ByteFormat.string(vm.checkedLeftoverSize))）都会移到废纸篓，可以恢复；系统目录中的项目需要输入管理员密码。"))
        if vm.isSelectedAppRunning && removeApp { lines.append(L("应用正在运行，将先退出它。")) }
        if !removeApp { lines.append(L("清除数据后，应用会回到首次启动时的状态（登录、设置都会丢失）。")) }
        return lines.joined(separator: "\n")
    }

    // MARK: 应用列表

    private var appsTab: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("搜索应用", text: $vm.search).textFieldStyle(.roundedBorder)
                        .pageSearchField()   // ⌘F
                    Picker("", selection: $vm.sortKey) {
                        ForEach(UninstallerViewModel.SortKey.allCases) { Text(L10n.lookup($0.rawValue)).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    // 页面回到眼前时会自己对一遍列表；也可以手动重读（连大小、上次使用时间一起重算）
                    Button { vm.loadApps(force: true) } label: {
                        if vm.reloading {
                            ProgressView().controlSize(.small).frame(width: 16, height: 16)
                        } else {
                            Image(systemName: "arrow.clockwise").frame(width: 16, height: 16)
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(vm.reloading || vm.working)
                    .help("重新读取")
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
                    Checkbox(state: vm.includeApp ? .on : .off, label: L("应用本体")) { vm.includeApp.toggle() }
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
                                    Checkbox(state: vm.checkedLeftovers.contains(l.path) ? .on : .off, label: Paths.display(l.path)) { vm.toggleLeftover(l) }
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
                                        .buttonStyle(.borderless).help("在访达中显示")
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .disabled(vm.working)
            ActionBar {
                Text("合计 \(ByteFormat.string(vm.totalUninstallSize))").font(.uiCallout.weight(.medium))
            } trailing: {
                // “应用本体”那一行的勾说了算：勾着，主按钮是“卸载”，旁边另有“仅清除数据”；
                // 去掉勾，主按钮就是“清除数据”（以前不管勾没勾，点“卸载”都会把应用删掉）
                if vm.includeApp {
                    Button("仅清除数据") {
                        vm.removeAppOnConfirm = false
                        vm.confirmUninstall = true
                    }
                    .disabled(vm.checkedLeftovers.isEmpty || vm.working || entry.isProtected)
                    .help("保留应用，删除它的缓存、设置与数据（相当于重置）")
                }
                PrimaryButton(title: vm.working ? (vm.removeAppOnConfirm ? L("正在卸载…") : L("正在清除…"))
                                                : (vm.includeApp ? L("卸载") : L("清除数据")),
                              symbol: "trash",
                              disabled: vm.working || vm.loadingLeftovers || entry.isProtected
                                  || (!vm.includeApp && vm.checkedLeftovers.isEmpty)) {
                    vm.removeAppOnConfirm = vm.includeApp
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
                        .disabled(vm.working)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
                List {
                    ForEach(vm.orphans) { g in
                        let expanded = vm.expandedOrphans.contains(g.id)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                Checkbox(state: vm.orphanState(g), label: g.displayName) { vm.toggleOrphanGroup(g) }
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
                                .help(expanded ? "收起" : "展开")
                            }
                            if expanded {
                                ForEach(g.items) { l in
                                    HStack(spacing: 8) {
                                        Checkbox(state: vm.checkedOrphans.contains(l.path) ? .on : .off, label: Paths.display(l.path)) {
                                            if vm.checkedOrphans.contains(l.path) { vm.checkedOrphans.remove(l.path) } else { vm.checkedOrphans.insert(l.path) }
                                        }
                                        Text(l.kind.title).font(.uiCaption).foregroundStyle(Theme.ink3).frame(width: 90, alignment: .leading)
                                        Text(Paths.display(l.path)).font(.uiCaption).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(ByteFormat.string(l.size)).font(.uiCaption.monospacedDigit()).foregroundStyle(Theme.ink3)
                                        Button { FinderActions.reveal(l.path) } label: { Image(systemName: "magnifyingglass") }
                                            .buttonStyle(.borderless).help("在访达中显示")
                                    }
                                    .padding(.leading, 30)
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset)
                .disabled(vm.working)
                ActionBar {
                    Text("共 \(vm.orphans.count) 个应用的残留，\(ByteFormat.string(vm.orphans.reduce(0) { $0 + $1.size }))")
                        .font(.uiCallout).foregroundStyle(Theme.ink3)
                } trailing: {
                    if vm.working {
                        ProgressView().controlSize(.small)
                        Text("正在移到废纸篓…").font(.uiCallout)
                    } else {
                        Text("已勾选 \(ByteFormat.string(vm.checkedOrphanItems.reduce(0) { $0 + $1.size }))").foregroundStyle(Theme.ink3)
                        PrimaryButton(title: L("删除所选"), symbol: "trash", disabled: vm.checkedOrphans.isEmpty) {
                            vm.confirmOrphans = true
                        }
                    }
                }
            }
        }
    }
}
