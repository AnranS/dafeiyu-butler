import Observation
import PomeloCore
import QuickLook
import SwiftUI

@MainActor
@Observable
final class LargeFilesViewModel {
    enum Phase { case idle, scanning, ready, deleting }
    enum LocationFilter: String, CaseIterable, Identifiable {
        case all = "全部位置", user = "我的文件", appData = "应用数据"
        var id: String { rawValue }
    }
    enum AgeFilter: Int, CaseIterable, Identifiable {
        case any = 0, month = 30, halfYear = 180, year = 365
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .any: return L("不限时间")
            case .month: return L("1 个月未使用")
            case .halfYear: return L("半年未使用")
            case .year: return L("1 年未使用")
            }
        }
    }

    @ObservationIgnored unowned let app: AppModel

    var phase: Phase = .idle
    var files: [LargeFile] = []
    var checked: Set<String> = []
    var tableSelection: Set<String> = []
    var roots: [String] = [Paths.home]
    var kindFilter: FileKind?
    var locationFilter: LocationFilter = .all
    var ageFilter: AgeFilter = .any
    var sortOrder: [KeyPathComparator<LargeFile>] = [KeyPathComparator(\.size, order: .reverse)]
    var progressText = ""
    var scannedFiles: Int64 = 0
    /// 列表是按多大的下限扫出来的（上面的选项随时能改，说“没有大于 N MB 的文件”时要用扫描那一刻的值）
    private(set) var scannedMinSizeMB = 0
    var resultSheet: ReportBox?
    /// 等用户确认的删除
    var deleteRequest: DeleteRequest?
    /// 正在删除时的进度（底部操作栏显示它）
    private(set) var deleting: DeleteProgress?

    @ObservationIgnored private var cancel = CancelToken()

    init(app: AppModel) { self.app = app }

    var minSizeMB: Int {
        get { app.prefs.largeFileMinMB }
        set { app.prefs.largeFileMinMB = newValue }
    }

    var filtered: [LargeFile] {
        let now = Date()
        return files.filter { f in
            if let k = kindFilter, f.kind != k { return false }
            switch locationFilter {
            case .all: break
            case .user: if f.location == .appData { return false }
            case .appData: if f.location != .appData { return false }
            }
            if ageFilter != .any && now.timeIntervalSince(f.effectiveLastUse) < Double(ageFilter.rawValue) * 86400 { return false }
            return true
        }.sorted(using: sortOrder)
    }

    var checkedFiles: [LargeFile] { files.filter { checked.contains($0.id) } }
    var checkedSize: Int64 { checkedFiles.reduce(0) { $0 + $1.size } }

    func scan() {
        // 正在删除时不能重新扫描：删除结束后要按原来的列表收尾
        guard phase != .deleting else { return }
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        phase = .scanning
        let roots = self.roots
        let minMB = minSizeMB
        let minSize = Int64(minMB) * 1_000_000
        Task { [self] in
            let result = await Task.detached(priority: .userInitiated) {
                LargeFileFinder.find(roots: roots, minSize: minSize, cancel: token) { count, path in
                    onMain { [weak self] in
                        self?.scannedFiles = count
                        self?.progressText = Paths.display(path)
                    }
                }
            }.value
            guard !token.isCancelled else { return }
            self.files = result
            self.scannedMinSizeMB = minMB
            // 勾选等新结果到了才清：点了“重新扫描”又马上“停止”，回到的还是原来的列表，勾不该丢
            self.checked = []
            self.tableSelection = []
            self.phase = .ready
        }
    }

    func cancelScan() {
        cancel.cancel()
        phase = files.isEmpty ? .idle : .ready
    }

    func toggle(_ f: LargeFile) {
        guard !f.isMediaLibrary else { return }
        if checked.contains(f.id) { checked.remove(f.id) } else { checked.insert(f.id) }
    }

    /// 勾上列表里现在显示的全部（图库不能在这里删，不勾）
    func checkAll(_ rows: [LargeFile]) {
        for f in rows where !f.isMediaLibrary { checked.insert(f.id) }
    }

    /// 键盘上按回车：把选中的几行一起勾上；已经全勾着就一起去掉（图库不能在这里删，不算在内）。
    /// 返回 false 表示没有可勾的行（回车照原来的意思处理）
    @discardableResult
    func toggleChecks(of ids: Set<String>) -> Bool {
        let rows = files.filter { ids.contains($0.id) && !$0.isMediaLibrary }.map(\.id)
        guard phase == .ready, !rows.isEmpty else { return false }
        if rows.allSatisfy(checked.contains) { checked.subtract(rows) } else { checked.formUnion(rows) }
        return true
    }

    /// 点“移到废纸篓”或“直接删除…”：先弹确认框
    func requestDelete(permanent: Bool) {
        let targets = checkedFiles
        guard phase == .ready, !targets.isEmpty else { return }
        var cautions: [String] = []
        // 勾选是跨筛选条件累计的：换了类型、位置之后，之前勾的还算数，只是列表里看不到了，这里要说一声
        let visible = Set(filtered.map(\.id))
        let hidden = targets.filter { !visible.contains($0.id) }.count
        if hidden > 0 { cautions.append(L("其中 \(hidden) 个不在当前筛选出的列表里，也会一起处理。")) }
        if targets.contains(where: { $0.location == .appData }) { cautions.append(L("包含应用数据，删除可能影响应用")) }
        deleteRequest = DeleteRequest(count: targets.count, bytes: checkedSize, method: permanent ? .permanent : .trash,
                                      caution: cautions.isEmpty ? nil : cautions.joined(separator: "\n"))
    }

    func delete(permanent: Bool) {
        // 正在删的时候不能再来一次
        guard phase == .ready else { return }
        let targets = checkedFiles
        guard !targets.isEmpty else { return }
        let progress = DeleteProgress(method: permanent ? .permanent : .trash)
        deleting = progress
        phase = .deleting
        Task {
            // 列表可能是很久以前扫出来的：轮到哪个文件，就先核对它，扫描后变过的这次不删
            let outcome = await DeleteFlow.run(progress, total: targets.count, steps: targets.map { f -> DeleteFlow.Step in
                { StaleCheck.plan([StaleCheck.Entry(path: f.path, stamp: f.stamp)]) }
            })
            // 变了但还在的：这一行换成磁盘上现在的样子，去掉勾选，看过新的大小和时间再决定
            let changed = targets.filter { outcome.plan.invalid.contains($0.id) && !outcome.gone.contains($0.id) }
            let fresh = await Task.detached(priority: .userInitiated) { () -> [String: LargeFile] in
                var out: [String: LargeFile] = [:]
                for f in changed { if let r = f.refreshed() { out[f.id] = r } }
                return out
            }.value
            let stale = Set(changed.map(\.id))
            self.files = self.files.compactMap { f in
                if outcome.gone.contains(f.id) { return nil }
                return stale.contains(f.id) ? fresh[f.id] : f
            }
            self.checked.subtract(outcome.gone)
            self.checked.subtract(stale)
            self.tableSelection.formIntersection(Set(self.files.map(\.id)))
            self.resultSheet = ReportBox(report: outcome.report, note: outcome.note())
            self.app.recordCleanup(module: AppSection.largeFiles.titleKey, report: outcome.report, items: outcome.gone.count)
            self.deleting = nil
            self.phase = .ready
        }
    }
}

struct LargeFilesView: View {
    @Environment(AppModel.self) private var model
    @Bindable var vm: LargeFilesViewModel
    @State private var previewURL: URL?
    @State private var showRoots = false

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .largeFiles) {
                controls
            }
            switch vm.phase {
            case .idle:
                idle
            case .scanning:
                ScanningView(title: L("正在查找大于 \(vm.minSizeMB) MB 的文件…"), detail: vm.progressText,
                             bigNumber: "\(vm.scannedFiles)", onCancel: { vm.cancelScan() })
            case .ready, .deleting:
                if vm.files.isEmpty {
                    EmptyResultView(title: L("没有找到大文件"),
                                    message: L("所选位置里没有大于 \(vm.scannedMinSizeMB) MB 的文件。可以调低大小，或添加其他文件夹后重新扫描。"))
                } else {
                    results
                }
            }
        }
        .quickLookPreview($previewURL)
        .sheet(item: $vm.resultSheet) { box in
            ResultSheet(report: box.report, note: box.note) { vm.resultSheet = nil }
        }
        .deleteConfirmation($vm.deleteRequest) { vm.delete(permanent: $0.method == .permanent) }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Picker("最小", selection: Binding(get: { vm.minSizeMB }, set: { vm.minSizeMB = $0 })) {
                ForEach([50, 100, 500, 1000, 5000], id: \.self) { mb in
                    Text(mb >= 1000 ? "≥ \(mb / 1000) GB" : "≥ \(mb) MB").tag(mb)
                }
            }
            .frame(width: 130)
            Button {
                showRoots.toggle()
            } label: {
                Label(vm.roots.count == 1 ? Paths.display(vm.roots[0]) : L("\(vm.roots.count) 个位置"), systemImage: "folder")
            }
            .popover(isPresented: $showRoots) {
                FolderListEditor(paths: $vm.roots).padding().frame(width: 360)
            }
            if vm.phase != .scanning {
                PrimaryButton(title: vm.phase == .idle ? L("开始扫描") : L("重新扫描"), symbol: "magnifyingglass",
                              disabled: vm.roots.isEmpty || vm.phase == .deleting) { vm.scan() }
            }
        }
    }

    private var idle: some View {
        VStack(spacing: 20) {
            Spacer()
            HeroIcon(symbol: "doc.badge.arrow.up.fill")
            Text("找出体积大的文件").font(.uiTitle2.weight(.semibold))
            Text("视频、安装包、虚拟机镜像、模型文件……按大小、类型、上次打开时间筛选，决定是否删除。")
                .foregroundStyle(Theme.ink3).multilineTextAlignment(.center).frame(maxWidth: 520)
            PrimaryButton(title: L("开始扫描"), symbol: "magnifyingglass") { vm.scan() }
            FullDiskAccessBanner().frame(maxWidth: 720)
            Spacer()
        }
        .padding(30)
    }

    private var results: some View {
        let rows = vm.filtered
        let busy = vm.phase == .deleting
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                // 三个筛选按各自最长的那一项定宽：写死宽度的话，英文的“Unused for 6 Months”在 150pt 里会被截断
                Picker("类型", selection: $vm.kindFilter) {
                    Text("全部类型").tag(FileKind?.none)
                    ForEach(FileKind.allCases) { k in Label(k.title, systemImage: k.symbol).tag(FileKind?.some(k)) }
                }
                .fixedSize()
                Picker("位置", selection: $vm.locationFilter) {
                    ForEach(LargeFilesViewModel.LocationFilter.allCases) { Text(L10n.lookup($0.rawValue)).tag($0) }
                }
                .fixedSize()
                Picker("时间", selection: $vm.ageFilter) {
                    ForEach(LargeFilesViewModel.AgeFilter.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                // 勾选只在右键菜单里的话很难发现：筛出一批（比如一年没用过的安装包）后一下全勾上
                Button("全选") { vm.checkAll(rows) }
                    .disabled(rows.isEmpty)
                    .help("勾选列表里的全部文件")
                    .fixedSize()
                Button("全不选") { vm.checked = [] }
                    .disabled(vm.checked.isEmpty)
                    .fixedSize()
                Spacer(minLength: 0)
                // 窗口最窄、英文界面时这一行放不下：统计文字先缩一点，按钮和筛选不让
                Text("\(rows.count) 个文件，共 \(ByteFormat.string(rows.reduce(0) { $0 + $1.size }))")
                    .font(.uiCallout).foregroundStyle(Theme.ink3)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            .disabled(busy)

            Table(rows, selection: $vm.tableSelection, sortOrder: $vm.sortOrder) {
                TableColumn("") { (f: LargeFile) in
                    Checkbox(state: vm.checked.contains(f.id) ? .on : .off, disabled: f.isMediaLibrary, label: f.name) { vm.toggle(f) }
                        .help(f.isMediaLibrary ? "图库请在“照片”“音乐”等 App 中管理，不能在这里删除" : "")
                }
                .width(24)
                TableColumn("名称", value: \.name) { (f: LargeFile) in
                    HStack(spacing: 8) {
                        FileIcon(path: f.path, size: 22)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(f.name).lineLimit(1).truncationMode(.middle)
                                if f.location == .appData { Pill(text: L("应用数据"), color: Theme.warn) }
                                if f.isMediaLibrary { Pill(text: L("图库 · 请在对应 App 中管理"), color: Color.pomelo) }
                            }
                            Text(Paths.display(Paths.parent(f.path))).font(.uiCaption).foregroundStyle(Theme.ink3)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                .width(min: 260, ideal: 420)
                TableColumn("类型") { (f: LargeFile) in Label(f.kind.title, systemImage: f.kind.symbol).font(.uiCallout) }
                    .width(90)
                TableColumn("大小", value: \.size) { (f: LargeFile) in
                    Text(ByteFormat.string(f.size)).monospacedDigit()
                }
                .width(80)
                TableColumn("修改时间", value: \.modificationDate) { (f: LargeFile) in
                    Text(DateText.day(f.modificationDate)).monospacedDigit().foregroundStyle(Theme.ink3)
                }
                .width(95)
                TableColumn("上次使用", value: \.effectiveLastUse) { (f: LargeFile) in
                    Text(DateText.relative(f.effectiveLastUse)).foregroundStyle(Theme.ink3)
                }
                .width(85)
            }
            // 系统表格自带一整块不透明的底色和斑马纹，在玻璃背景上很突兀：去掉，外面套一个和卡片一样的细边框
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(Theme.overlay(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 20)
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first {
                    Button("在访达中显示") { FinderActions.reveal(id) }
                    Button("快速查看") { previewURL = URL(fileURLWithPath: id) }
                    Button("拷贝路径") { FinderActions.copyPath(id) }
                    Divider()
                    Button("勾选所选文件") {
                        for f in vm.files where ids.contains(f.id) && !f.isMediaLibrary { vm.checked.insert(f.id) }
                    }
                    Button("取消勾选所选文件") { for i in ids { vm.checked.remove(i) } }
                }
            } primaryAction: { ids in
                if let id = ids.first { FinderActions.reveal(id) }
            }
            .onKeyPress(.space) {
                if let id = vm.tableSelection.first { previewURL = URL(fileURLWithPath: id); return .handled }
                return .ignored
            }
            // 回车：勾选 / 取消勾选选中的行（勾选框不用非得拿鼠标去点；空格已经是快速查看了）
            .onKeyPress(.return) {
                vm.toggleChecks(of: vm.tableSelection) ? .handled : .ignored
            }
            .lockedWhileDeleting(busy)

            ActionBar {
                // 英文更长：最多折成两行，还放不下再缩一点字号（不限行数的话，窄窗口里会折成三四行把操作栏撑高）
                Text("空格键快速查看 · 回车勾选 · 双击在访达中显示").font(.uiCaption).foregroundStyle(Theme.ink3)
                    .lineLimit(2).minimumScaleFactor(0.8)
            } trailing: {
                if let progress = vm.deleting {
                    DeletingBar(progress: progress)
                } else {
                    if vm.checkedFiles.contains(where: { $0.location == .appData }) {
                        Label("包含应用数据，删除可能影响应用", systemImage: "exclamationmark.triangle")
                            .font(.uiCaption).foregroundStyle(Theme.warn)
                    }
                    Text("已勾选 \(vm.checkedFiles.count) 个 · \(ByteFormat.string(vm.checkedSize))").foregroundStyle(Theme.ink3)
                    Button("直接删除…") { vm.requestDelete(permanent: true) }
                        .disabled(vm.checked.isEmpty)
                    PrimaryButton(title: L("移到废纸篓"), symbol: "trash", disabled: vm.checked.isEmpty) {
                        vm.requestDelete(permanent: false)
                    }
                }
            }
        }
    }
}

struct ReportBox: Identifiable {
    let id = UUID()
    let report: RemovalReport
    /// 结果页顶上的一句提醒（例如“2 个文件在扫描后有变化，已跳过”）
    var note: String? = nil
}

/// 删除完成后的结果弹窗（含“清空废纸篓”）。
struct ResultSheet: View {
    @Environment(AppModel.self) private var model
    let report: RemovalReport
    var note: String? = nil
    let onDone: () -> Void
    @State private var current: RemovalReport?

    var body: some View {
        let r = current ?? report
        VStack(spacing: 0) {
            if let note {
                Label(note, systemImage: "exclamationmark.triangle")
                    .font(.uiCaption).foregroundStyle(Theme.warn)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
            }
            CleanResultView(report: r, onDone: onDone, onEmptyTrash: r.trashedBytes > 0 ? {
                let emptied = await TrashEmptier.run()
                var updated = r
                TrashEmptier.merge(emptied, into: &updated)
                current = updated
                model.recordCleanup(module: LKey("清空废纸篓"), report: emptied, items: 1)
            } : nil)
        }
        .frame(width: 540, height: 440)
        .background(GlassBackdrop(dim: 0.55, glows: false))
        .momentsAppearance(model.prefs.appearanceMode.colorScheme)
    }
}
