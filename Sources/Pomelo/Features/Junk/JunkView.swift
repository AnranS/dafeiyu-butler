import PomeloCore
import SwiftUI

struct JunkView: View {
    @Environment(AppModel.self) private var model
    @Bindable var vm: JunkViewModel

    var body: some View {
        VStack(spacing: 0) {
            switch vm.phase {
            case .idle:
                JunkIdleView(vm: vm)
            case .scanning:
                ModuleHeader(section: .junk)
                ScanningView(title: L("正在扫描可清理的文件…"),
                             detail: vm.progress?.phase ?? "",
                             fraction: vm.progress?.fraction,
                             bigNumber: ByteFormat.string(vm.progress?.foundBytes ?? 0),
                             onCancel: { vm.cancelScan() })
            case .results:
                if vm.items.isEmpty {
                    ModuleHeader(section: .junk)
                    EmptyResultView(title: L("非常干净"), message: L("没有发现可以清理的文件。"), symbol: "sparkles")
                    PrimaryButton(title: L("重新扫描"), symbol: "arrow.clockwise") { vm.startScan() }.padding(.bottom, 40)
                } else {
                    JunkResultsView(vm: vm)
                }
            case .cleaning:
                ModuleHeader(section: .junk)
                // 清理可以中途停下（手上这个文件删完就停）；按了之后按钮收起来，等它停稳
                ScanningView(title: vm.stoppingClean ? L("正在停止…") : L("正在清理…"), detail: vm.cleanProgress?.title ?? "",
                             fraction: vm.cleanProgress?.fraction,
                             bigNumber: ByteFormat.string(vm.cleanProgress?.freedBytes ?? 0),
                             onCancel: vm.stoppingClean ? nil : { vm.cancelClean() })
            case .done:
                if let report = vm.report {
                    CleanResultView(report: report, onDone: { vm.finish() },
                                    onEmptyTrash: report.trashedBytes > 0 ? { await vm.emptyTrash() } : nil)
                        .safeAreaInset(edge: .top, spacing: 0) {
                            VStack(spacing: 6) {
                                if vm.stoppedEarly {
                                    Label(L("清理中途停下了，没清到的都没有动。点“完成”后会重新扫描一遍"), systemImage: "stop.circle")
                                        .font(.uiCallout).foregroundStyle(Theme.ink3)
                                }
                                // “退出并清理”时有应用没退掉：它的条目没清，说清楚是哪个、多少
                                if let note = vm.heldBackNote {
                                    Label(note, systemImage: "exclamationmark.triangle")
                                        .font(.uiCallout).foregroundStyle(Theme.warn)
                                        .multilineTextAlignment(.center)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: 620)
                                }
                            }
                            .padding(.top, vm.stoppedEarly || vm.heldBackNote != nil ? 22 : 0)
                        }
                }
            }
        }
        .sheet(isPresented: $vm.showConfirm) {
            JunkConfirmSheet(vm: vm)
                .background(GlassBackdrop(dim: 0.55, glows: false))
                .momentsAppearance(model.prefs.appearanceMode.colorScheme)
        }
    }
}

// MARK: - 首页

struct JunkIdleView: View {
    @Environment(AppModel.self) private var model
    let vm: JunkViewModel

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .junk)
            ScrollView {
                VStack(spacing: 28) {
                    HStack(alignment: .center, spacing: 44) {
                        HeroScanButton(title: L("扫描")) { vm.startScan() }
                        VStack(alignment: .leading, spacing: 16) {
                            DiskSummaryCard(disk: model.disk)
                            Text("将扫描以下位置，按安全程度自动勾选：")
                                .font(.uiCallout).foregroundStyle(Theme.ink3)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], alignment: .leading, spacing: 10) {
                                ForEach(JunkCategory.allCases) { c in
                                    Label {
                                        Text(c.title).foregroundStyle(Theme.ink2).lineLimit(1).minimumScaleFactor(0.85)
                                    } icon: {
                                        Image(systemName: c.symbol).foregroundStyle(c.tint)
                                    }
                                    .font(.uiCallout)
                                }
                            }
                        }
                        .frame(maxWidth: 520)
                    }
                    .padding(.top, 30)

                    FullDiskAccessBanner().frame(maxWidth: 760)

                    VStack(alignment: .leading, spacing: 8) {
                        Label("安全原则", systemImage: "checkmark.shield").font(.uiHeadline)
                        Text("· 只默认勾选可自动重新生成的缓存和日志；网站数据、聊天图片、模拟器、依赖缓存等需要你手动确认。")
                        Text("· 聊天文件、安装包、设备备份等个人数据默认移到废纸篓，可以恢复。")
                        Text("· iCloud 云盘、钥匙串、照片图库、邮件数据库、聊天记录数据库永远不会被触碰。")
                    }
                    .font(.uiCallout)
                    .foregroundStyle(Theme.ink3)
                    .frame(maxWidth: 760, alignment: .leading)

                    if model.history.totalFreed > 0 {
                        Text(verbatim: L("\(ThemeSkin.current.appName)已累计为你释放 \(ByteFormat.string(model.history.totalFreed))"))
                            .font(.uiCallout).foregroundStyle(Theme.ink3)
                    }
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 30)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

// MARK: - 结果

struct JunkResultsView: View {
    @Bindable var vm: JunkViewModel

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .junk,
                         subtitle: L("共发现 \(ByteFormat.string(vm.totalSize))，用时 \(Int(vm.scanDuration)) 秒")) {
                Button {
                    vm.startScan()
                } label: { Label("重新扫描", systemImage: "arrow.clockwise") }
            }
            HStack(spacing: 0) {
                categoryList
                    .frame(width: 290)
                Divider()
                if let cat = vm.focusedCategory {
                    JunkCategoryDetail(vm: vm, category: cat)
                } else {
                    Spacer()
                }
            }
            ActionBar {
                Button("恢复推荐勾选") { vm.selectRecommended() }
                Button("全不选") { vm.selected = [] }
            } trailing: {
                Text("已选择 \(vm.selectedItems.count) 项").foregroundStyle(Theme.ink3)
                PrimaryButton(title: L("清理 \(ByteFormat.string(vm.selectedSize))"), symbol: "sparkles",
                              disabled: vm.selected.isEmpty) { vm.prepareClean() }
            }
        }
    }

    private var categoryList: some View {
        List(selection: Binding(get: { vm.focusedCategory }, set: { vm.focusedCategory = $0 })) {
            ForEach(vm.categories) { c in
                HStack(spacing: 10) {
                    Checkbox(state: vm.state(for: c.category), label: c.category.title) { vm.toggle(category: c.category) }
                    SymbolTile(symbol: c.category.symbol, size: 28, color: c.category.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.category.title).font(.uiCallout.weight(.medium))
                        Text("\(c.items.count) 项 · 已选 \(ByteFormat.string(vm.selectedSize(in: c.category)))")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                    Text(c.totalSize == 0 && c.items.contains { !$0.sizeKnown } ? L("大小未知") : ByteFormat.string(c.totalSize))
                        .font(.uiCallout.monospacedDigit()).foregroundStyle(Theme.ink3)
                }
                .padding(.vertical, 4)
                .tag(c.category)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }
}

struct JunkCategoryDetail: View {
    @Bindable var vm: JunkViewModel
    let category: JunkCategory

    var body: some View {
        let list = vm.items(in: category)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(category.title).font(.uiTitle3.weight(.semibold))
                    Text(category.summary).font(.uiCallout).foregroundStyle(Theme.ink3)
                }
                Spacer()
                Button(vm.state(for: category) == .on ? "全不选" : "全选") { vm.toggle(category: category) }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            Divider()
            List {
                ForEach(list) { item in
                    JunkItemRow(vm: vm, item: item)
                        .listRowSeparator(.visible)
                }
            }
            .listStyle(.inset)
        }
    }
}

struct JunkItemRow: View {
    @Bindable var vm: JunkViewModel
    let item: JunkItem

    var isExpanded: Bool { vm.expanded.contains(item.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Checkbox(state: vm.selected.contains(item.id) ? .on : .off, label: item.title) { vm.toggle(item) }
                HintIcon(hint: item.icon, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.title).font(.uiCallout.weight(.medium)).lineLimit(1)
                        if item.safety != .safe { SafetyBadge(safety: item.safety) }
                        if item.targets.contains(where: { $0.target.needsAdmin }) || item.commands.contains(where: \.needsAdmin) {
                            Pill(text: L("需管理员"), color: Color.pomelo)
                        }
                        if item.preferTrash { Pill(text: L("移到废纸篓"), color: Color.pomelo) }
                    }
                    if !item.detail.isEmpty {
                        Text(item.detail).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                    }
                    if let note = item.note {
                        Text(note).font(.uiCaption).foregroundStyle(item.safety == .safe ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.warn))
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                Text(item.sizeKnown ? ByteFormat.string(item.size) : L("大小未知"))
                    .font(.uiCallout.monospacedDigit())
                    .foregroundStyle(item.sizeKnown ? .primary : Theme.ink3)
                if !item.targets.isEmpty {
                    Button {
                        if isExpanded { vm.expanded.remove(item.id) } else { vm.expanded.insert(item.id) }
                    } label: {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .foregroundStyle(Theme.ink3)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("查看包含的位置")
                }
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(item.targets.prefix(200), id: \.target.path) { t in
                        HStack(spacing: 8) {
                            Image(systemName: t.target.mode == .contents ? "folder" : "doc")
                                .foregroundStyle(Theme.ink3).frame(width: 16)
                            Text(Paths.display(t.target.path)).font(.uiCaption).lineLimit(1).truncationMode(.middle)
                                .textSelection(.enabled)
                            if t.target.mode == .contents { Pill(text: L("清空内容")) }
                            if let d = t.target.olderThanDays { Pill(text: L("\(d) 天前的")) }
                            Spacer()
                            Text(ByteFormat.string(t.size)).font(.uiCaption.monospacedDigit()).foregroundStyle(Theme.ink3)
                            Button { FinderActions.reveal(t.target.path) } label: { Image(systemName: "magnifyingglass") }
                                .buttonStyle(.borderless)
                                .help("在访达中显示")
                        }
                    }
                    if item.targets.count > 200 {
                        Text("… 还有 \(item.targets.count - 200) 个位置").font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                .padding(.leading, 66)
                .padding(.bottom, 4)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .contextMenu {
            if let first = item.targets.first {
                Button("在访达中显示") { FinderActions.reveal(first.target.path) }
                Button("拷贝路径") { FinderActions.copyPath(first.target.path) }
                Divider()
                Button("以后忽略此位置") {
                    for t in item.targets where !vm.app.prefs.ignoredPaths.contains(t.target.path) {
                        vm.app.prefs.ignoredPaths.append(t.target.path)
                    }
                    vm.items.removeAll { $0.id == item.id }
                    vm.selected.remove(item.id)
                }
            }
        }
    }
}

// MARK: - 确认

struct JunkConfirmSheet: View {
    @Environment(AppModel.self) private var model
    @Bindable var vm: JunkViewModel
    @State private var quitApps = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "sparkles", size: 40, color: .pomelo)
                VStack(alignment: .leading, spacing: 2) {
                    Text("确认清理 \(ByteFormat.string(vm.selectedSize))").font(.uiTitle3.weight(.semibold))
                    Text("共 \(vm.selectedItems.count) 项").foregroundStyle(Theme.ink3)
                }
            }

            if !vm.runningApps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("以下应用正在运行，清理它们的缓存前最好先退出：", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.warn)
                    Text(vm.runningApps.map(\.name).joined(separator: L("、"))).font(.uiCallout.weight(.medium))
                    Toggle("清理前自动退出这些应用", isOn: $quitApps)
                }
            }

            if !vm.cautionSelected.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("你勾选了以下需要留意的项目：").font(.uiCallout.weight(.semibold))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(vm.cautionSelected) { item in
                                HStack {
                                    SafetyBadge(safety: item.safety)
                                    Text(item.title).lineLimit(1)
                                    Spacer()
                                    Text(ByteFormat.string(item.size)).monospacedDigit().foregroundStyle(Theme.ink3)
                                }
                                .font(.uiCallout)
                            }
                        }
                    }
                    .frame(maxHeight: 150)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                if vm.selectedItems.contains(where: \.preferTrash) {
                    Label(model.prefs.trashUserData ? "个人数据类项目会移到废纸篓，可以恢复" : "个人数据类项目将被直接删除",
                          systemImage: "trash")
                }
                Label("缓存与日志会被直接删除，应用需要时会自动重新生成", systemImage: "arrow.triangle.2.circlepath")
                if vm.needsAdmin {
                    Label("部分系统级项目需要输入管理员密码", systemImage: "lock")
                }
            }
            .font(.uiCallout)
            .foregroundStyle(Theme.ink3)

            HStack {
                Spacer()
                Button("取消") { vm.showConfirm = false }
                    .keyboardShortcut(.cancelAction)
                // ui-moments「长按确认」：按住约 1 秒才开始清理，避免误点
                HoldToConfirm(title: L("按住开始清理"), symbol: "sparkles", width: 176) {
                    vm.clean(quitApps: quitApps && !vm.runningApps.isEmpty)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
        .onAppear { quitApps = model.prefs.quitAppsBeforeCleaning }
    }
}

extension JunkCategory {
    /// 每个分类一个固定颜色（取自全局调色板）
    var tint: Color {
        let i = JunkCategory.allCases.firstIndex(of: self) ?? 0
        return Theme.categorical[i % Theme.categorical.count]
    }
}
