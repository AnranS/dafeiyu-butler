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
    var resultSheet: ReportBox?
    var confirmPermanent = false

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
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        phase = .scanning
        checked = []
        let roots = self.roots
        let minSize = Int64(minSizeMB) * 1_000_000
        Task {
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

    func delete(permanent: Bool) {
        let targets = checkedFiles
        guard !targets.isEmpty else { return }
        phase = .deleting
        Task {
            let report = await Task.detached(priority: .userInitiated) { () -> RemovalReport in
                let remover = Remover()
                var r = RemovalReport()
                for f in targets {
                    r.merge(remover.remove(CleanTarget(path: f.path), method: permanent ? .permanent : .trash, origin: .user))
                }
                return r
            }.value
            let gone = Set(targets.map(\.id).filter { !Paths.exists($0) })
            self.files.removeAll { gone.contains($0.id) }
            self.checked.subtract(gone)
            self.resultSheet = ReportBox(report: report)
            self.app.recordCleanup(module: AppSection.largeFiles.titleKey, report: report, items: gone.count)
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
                results
            }
        }
        .quickLookPreview($previewURL)
        .sheet(item: $vm.resultSheet) { box in
            ResultSheet(report: box.report) { vm.resultSheet = nil }
        }
        .confirmationDialog("直接删除 \(vm.checkedFiles.count) 个文件（\(ByteFormat.string(vm.checkedSize))）？",
                            isPresented: $vm.confirmPermanent, titleVisibility: .visible) {
            Button("直接删除，不可恢复", role: .destructive) { vm.delete(permanent: true) }
        } message: {
            Text("文件不会进入废纸篓。若不确定，请改用“移到废纸篓”。")
        }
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
                              disabled: vm.roots.isEmpty) { vm.scan() }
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
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("类型", selection: $vm.kindFilter) {
                    Text("全部类型").tag(FileKind?.none)
                    ForEach(FileKind.allCases) { k in Label(k.title, systemImage: k.symbol).tag(FileKind?.some(k)) }
                }
                .frame(width: 150)
                Picker("位置", selection: $vm.locationFilter) {
                    ForEach(LargeFilesViewModel.LocationFilter.allCases) { Text(L10n.lookup($0.rawValue)).tag($0) }
                }
                .frame(width: 140)
                Picker("时间", selection: $vm.ageFilter) {
                    ForEach(LargeFilesViewModel.AgeFilter.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 150)
                Spacer()
                Text("\(rows.count) 个文件，共 \(ByteFormat.string(rows.reduce(0) { $0 + $1.size }))")
                    .font(.uiCallout).foregroundStyle(Theme.ink3)
            }
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            Table(rows, selection: $vm.tableSelection, sortOrder: $vm.sortOrder) {
                TableColumn("") { (f: LargeFile) in
                    Checkbox(state: vm.checked.contains(f.id) ? .on : .off, disabled: f.isMediaLibrary) { vm.toggle(f) }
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

            ActionBar {
                Text("空格键快速查看 · 双击在访达中显示").font(.uiCaption).foregroundStyle(Theme.ink3)
            } trailing: {
                if vm.checkedFiles.contains(where: { $0.location == .appData }) {
                    Label("包含应用数据，删除可能影响应用", systemImage: "exclamationmark.triangle")
                        .font(.uiCaption).foregroundStyle(Theme.warn)
                }
                Text("已勾选 \(vm.checkedFiles.count) 个 · \(ByteFormat.string(vm.checkedSize))").foregroundStyle(Theme.ink3)
                Button("直接删除…") { vm.confirmPermanent = true }
                    .disabled(vm.checked.isEmpty || vm.phase == .deleting)
                PrimaryButton(title: L("移到废纸篓"), symbol: "trash", disabled: vm.checked.isEmpty || vm.phase == .deleting) {
                    vm.delete(permanent: false)
                }
            }
        }
    }
}

struct ReportBox: Identifiable {
    let id = UUID()
    let report: RemovalReport
}

/// 删除完成后的结果弹窗（含“清空废纸篓”）。
struct ResultSheet: View {
    @Environment(AppModel.self) private var model
    let report: RemovalReport
    let onDone: () -> Void
    @State private var current: RemovalReport?

    var body: some View {
        let r = current ?? report
        CleanResultView(report: r, onDone: onDone, onEmptyTrash: r.trashedBytes > 0 ? {
            Task {
                let emptied = await Task.detached {
                    Remover().remove(CleanTarget(path: Paths.join(Paths.home, ".Trash"), mode: .contents, allowUnlock: true),
                                     method: .permanent, origin: .rule)
                }.value
                var updated = r
                updated.freedBytes += emptied.freedBytes
                updated.trashedBytes = 0
                current = updated
                model.recordCleanup(module: LKey("清空废纸篓"), report: emptied, items: 1)
            }
        } : nil)
        .frame(width: 540, height: 440)
        .background(GlassBackdrop(dim: 0.55, glows: false))
        .momentsAppearance(model.prefs.appearanceMode.colorScheme)
    }
}
