import Observation
import PomeloCore
import QuickLook
import SwiftUI

@MainActor
@Observable
final class DuplicatesViewModel {
    enum Phase { case idle, scanning, ready, deleting }

    @ObservationIgnored unowned let app: AppModel

    var phase: Phase = .idle
    var groups: [DuplicateGroup] = []
    /// 勾选要删除的文件路径
    var marked: Set<String> = []
    var expanded: Set<String> = []
    var strategy: KeepStrategy = .oldest
    var minSize: Int64 = 1_000_000
    var includeHidden = false
    var progress: DuplicateFinder.Progress?
    var resultSheet: ReportBox?
    var warning: String?

    @ObservationIgnored private var cancel = CancelToken()

    init(app: AppModel) { self.app = app }

    var roots: [String] {
        get { app.prefs.duplicateRoots }
        set { app.prefs.duplicateRoots = newValue }
    }

    var totalWasted: Int64 { groups.reduce(0) { $0 + $1.wasted } }

    var markedFiles: [DuplicateFile] { groups.flatMap(\.files).filter { marked.contains($0.path) } }
    var markedReclaimable: Int64 { markedFiles.reduce(0) { $0 + $1.reclaimable } }

    func scan() {
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        phase = .scanning
        progress = nil
        let roots = self.roots, minSize = self.minSize, hidden = includeHidden
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                DuplicateFinder.find(roots: roots, minSize: minSize, includeHidden: hidden, cancel: token) { p in
                    onMain { [weak self] in self?.progress = p }
                }
            }.value
            guard !token.isCancelled else { return }
            self.groups = result
            self.expanded = Set(result.prefix(3).map(\.id))
            self.applyStrategy()
            self.phase = .ready
        }
    }

    func cancelScan() {
        cancel.cancel()
        phase = groups.isEmpty ? .idle : .ready
    }

    /// 只对照片、视频、文档等用户内容自动勾选；其他类型需要手动确认
    func applyStrategy() {
        marked = Set(groups.filter(\.isUserContent).flatMap { strategy.filesToRemove(in: $0).map(\.path) })
    }

    func toggle(_ file: DuplicateFile, in group: DuplicateGroup) {
        if marked.contains(file.path) {
            marked.remove(file.path)
        } else {
            // 每组至少保留一份
            let others = group.files.filter { $0.path != file.path }
            if others.allSatisfy({ marked.contains($0.path) }) {
                warning = L("每组至少需要保留一个文件")
                return
            }
            marked.insert(file.path)
        }
    }

    func groupState(_ g: DuplicateGroup) -> CheckState {
        CheckState(selected: g.files.filter { marked.contains($0.path) }.count, total: g.files.count - 1)
    }

    func toggleGroup(_ g: DuplicateGroup) {
        if groupState(g) == .off {
            for f in strategy.filesToRemove(in: g) { marked.insert(f.path) }
        } else {
            for f in g.files { marked.remove(f.path) }
        }
    }

    func delete() {
        let files = markedFiles
        guard !files.isEmpty else { return }
        // 再次确认每组都留了至少一个
        for g in groups where g.files.allSatisfy({ marked.contains($0.path) }) {
            warning = L("“\(g.files[0].name)”这一组所有副本都被勾选了，请至少保留一个")
            return
        }
        phase = .deleting
        Task {
            let report = await Task.detached(priority: .userInitiated) { () -> RemovalReport in
                let remover = Remover()
                var r = RemovalReport()
                for f in files { r.merge(remover.remove(CleanTarget(path: f.path), method: .trash, origin: .user)) }
                return r
            }.value
            let gone = Set(files.map(\.path).filter { !Paths.exists($0) })
            self.groups = self.groups.compactMap { g in
                var g = g
                g.files.removeAll { gone.contains($0.path) }
                return g.files.count > 1 ? g : nil
            }
            self.marked.subtract(gone)
            self.resultSheet = ReportBox(report: report)
            self.app.recordCleanup(module: AppSection.duplicates.titleKey, report: report, items: gone.count)
            self.phase = .ready
        }
    }
}

struct DuplicatesView: View {
    @Bindable var vm: DuplicatesViewModel
    @State private var showRoots = false
    @State private var previewURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .duplicates) {
                HStack(spacing: 10) {
                    Picker("最小", selection: $vm.minSize) {
                        Text("≥ 100 KB").tag(Int64(100_000))
                        Text("≥ 1 MB").tag(Int64(1_000_000))
                        Text("≥ 10 MB").tag(Int64(10_000_000))
                        Text("≥ 100 MB").tag(Int64(100_000_000))
                    }
                    .labelsHidden()
                    .frame(width: 110)
                    Button { showRoots.toggle() } label: { Label("\(vm.roots.count) 个位置", systemImage: "folder") }
                        .popover(isPresented: $showRoots) {
                            VStack(alignment: .leading, spacing: 10) {
                                FolderListEditor(paths: Binding(get: { vm.roots }, set: { vm.roots = $0 }))
                                Toggle("包含隐藏文件", isOn: $vm.includeHidden)
                            }
                            .padding().frame(width: 360)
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
                    HeroIcon(symbol: "doc.on.doc.fill")
                    Text("找出内容完全相同的文件").font(.uiTitle2.weight(.semibold))
                    Text("先比较大小，再比较文件头尾，最后逐字节校验（SHA-256），不会误判。\n识别 APFS 克隆副本——它们本来就共享空间，删除并不能腾出空间。")
                        .multilineTextAlignment(.center).foregroundStyle(Theme.ink3)
                    PrimaryButton(title: L("开始扫描"), symbol: "magnifyingglass") { vm.scan() }
                    Spacer()
                }
                .padding(30)
            case .scanning:
                ScanningView(title: L("正在查找重复文件…"), detail: vm.progress?.phase ?? "",
                             fraction: vm.progress?.fraction, onCancel: { vm.cancelScan() })
            case .ready, .deleting:
                if vm.groups.isEmpty {
                    EmptyResultView(title: L("没有发现重复文件"), message: L("所选位置中没有内容相同的文件。"))
                } else {
                    results
                }
            }
        }
        .quickLookPreview($previewURL)
        .sheet(item: $vm.resultSheet) { box in ResultSheet(report: box.report) { vm.resultSheet = nil } }
        .alert(vm.warning ?? "", isPresented: Binding(get: { vm.warning != nil }, set: { if !$0 { vm.warning = nil } })) {
            Button("好") { vm.warning = nil }
        }
    }

    private var results: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(vm.groups.count) 组重复文件，最多可释放 \(ByteFormat.string(vm.totalWasted))")
                    .font(.uiCallout.weight(.medium))
                Spacer()
                Picker("自动选择", selection: $vm.strategy) {
                    ForEach(KeepStrategy.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 200)
                .onChange(of: vm.strategy) { vm.applyStrategy() }
                Button("全不选") { vm.marked = [] }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
            List {
                ForEach(vm.groups) { g in
                    DuplicateGroupRow(vm: vm, group: g, previewURL: $previewURL)
                }
            }
            .listStyle(.inset)
            ActionBar {
                Text("只自动勾选照片、视频、文档等；勾选的文件会移到废纸篓，每组至少保留一份").font(.uiCaption).foregroundStyle(Theme.ink3)
            } trailing: {
                Text("已勾选 \(vm.marked.count) 个 · 可释放 \(ByteFormat.string(vm.markedReclaimable))").foregroundStyle(Theme.ink3)
                PrimaryButton(title: L("移到废纸篓"), symbol: "trash", disabled: vm.marked.isEmpty || vm.phase == .deleting) {
                    vm.delete()
                }
            }
        }
    }
}

struct DuplicateGroupRow: View {
    @Bindable var vm: DuplicatesViewModel
    let group: DuplicateGroup
    @Binding var previewURL: URL?

    var body: some View {
        let isExpanded = vm.expanded.contains(group.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Checkbox(state: vm.groupState(group)) { vm.toggleGroup(group) }
                ThumbnailView(path: group.files[0].path, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(group.files[0].name).font(.uiCallout.weight(.medium)).lineLimit(1)
                        if !group.isUserContent { Pill(text: L("非照片 / 文档，请确认用途"), color: Theme.warn) }
                    }
                    Text("\(group.files.count) 个副本 · 每个 \(ByteFormat.string(group.size)) · \(group.kind.title)")
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                Spacer()
                Text("可释放 \(ByteFormat.string(group.wasted))").font(.uiCallout.monospacedDigit())
                Button {
                    if isExpanded { vm.expanded.remove(group.id) } else { vm.expanded.insert(group.id) }
                } label: {
                    Image(systemName: "chevron.right").rotationEffect(.degrees(isExpanded ? 90 : 0)).foregroundStyle(Theme.ink3)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if isExpanded {
                ForEach(group.files) { f in
                    HStack(spacing: 8) {
                        Checkbox(state: vm.marked.contains(f.path) ? .on : .off) { vm.toggle(f, in: group) }
                        FileIcon(path: f.path, size: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                Text(Paths.display(f.path)).font(.uiCaption).lineLimit(1).truncationMode(.middle)
                                if !vm.marked.contains(f.path) { Pill(text: L("保留"), color: Theme.ok) }
                                if f.isClone { Pill(text: L("APFS 克隆，删除几乎不释放空间"), color: Color.pomelo) }
                            }
                            Text("创建于 \(DateText.full(f.creationDate)) · 修改于 \(DateText.full(f.modificationDate))")
                                .font(.uiCaption2).foregroundStyle(Theme.ink3)
                        }
                        Spacer()
                        Button { previewURL = URL(fileURLWithPath: f.path) } label: { Image(systemName: "eye") }
                            .buttonStyle(.borderless).help("快速查看")
                        Button { FinderActions.reveal(f.path) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.borderless).help("在访达中显示")
                    }
                    .padding(.leading, 30)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 相似照片

@MainActor
@Observable
final class SimilarViewModel {
    enum Phase { case idle, scanning, ready, deleting }

    @ObservationIgnored unowned let app: AppModel

    var phase: Phase = .idle
    var groups: [SimilarImageGroup] = []
    var marked: Set<String> = []
    var sensitivity: SimilarImageFinder.Sensitivity = .normal
    var progress: SimilarImageFinder.Progress?
    var resultSheet: ReportBox?

    @ObservationIgnored private var cancel = CancelToken()

    init(app: AppModel) { self.app = app }

    var roots: [String] {
        get { app.prefs.similarRoots }
        set { app.prefs.similarRoots = newValue }
    }

    var markedSize: Int64 { groups.flatMap(\.images).filter { marked.contains($0.path) }.reduce(0) { $0 + $1.fileSize } }

    func scan() {
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        phase = .scanning
        progress = nil
        let roots = self.roots, sens = sensitivity
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                SimilarImageFinder.find(roots: roots, sensitivity: sens, cancel: token) { p in
                    onMain { [weak self] in self?.progress = p }
                }
            }.value
            guard !token.isCancelled else { return }
            self.groups = result
            self.autoSelect()
            self.phase = .ready
        }
    }

    func cancelScan() {
        cancel.cancel()
        phase = groups.isEmpty ? .idle : .ready
    }

    /// 每组保留最佳的一张，其余勾选（只针对照片 / 截图；素材类图片需手动确认）
    func autoSelect() {
        marked = Set(groups.filter(\.isPhotoGroup).flatMap { g in g.images.filter { $0.path != g.best?.path }.map(\.path) })
    }

    func toggle(_ img: SimilarImage, in g: SimilarImageGroup) {
        if marked.contains(img.path) {
            marked.remove(img.path)
        } else if g.images.filter({ $0.path != img.path }).contains(where: { !marked.contains($0.path) }) {
            marked.insert(img.path)
        }
    }

    func delete() {
        let paths = Array(marked)
        phase = .deleting
        Task {
            let report = await Task.detached(priority: .userInitiated) { () -> RemovalReport in
                let remover = Remover()
                var r = RemovalReport()
                for p in paths { r.merge(remover.remove(CleanTarget(path: p), method: .trash, origin: .user)) }
                return r
            }.value
            let gone = Set(paths.filter { !Paths.exists($0) })
            self.groups = self.groups.compactMap { g in
                var g = g
                g.images.removeAll { gone.contains($0.path) }
                return g.images.count > 1 ? g : nil
            }
            self.marked.subtract(gone)
            self.resultSheet = ReportBox(report: report)
            self.app.recordCleanup(module: AppSection.similarPhotos.titleKey, report: report, items: gone.count)
            self.phase = .ready
        }
    }
}

struct SimilarView: View {
    @Bindable var vm: SimilarViewModel
    @State private var showRoots = false
    @State private var previewURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .similarPhotos) {
                HStack(spacing: 10) {
                    LeafTabs(options: SimilarImageFinder.Sensitivity.allCases.map { ($0, $0.title) }, selection: $vm.sensitivity)
                    Button { showRoots.toggle() } label: { Label("\(vm.roots.count) 个位置", systemImage: "folder") }
                        .popover(isPresented: $showRoots) {
                            FolderListEditor(paths: Binding(get: { vm.roots }, set: { vm.roots = $0 })).padding().frame(width: 360)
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
                    HeroIcon(symbol: "photo.stack.fill")
                    Text("找出相似的照片").font(.uiTitle2.weight(.semibold))
                    Text("使用系统内置的 Vision 图像特征在本机分析，找出连拍、重复保存、轻微裁剪的照片，\n每组自动保留分辨率最高的一张。照片图库（Photos Library）不在扫描范围内，请在“照片”App 中管理。")
                        .multilineTextAlignment(.center).foregroundStyle(Theme.ink3)
                    PrimaryButton(title: L("开始扫描"), symbol: "magnifyingglass") { vm.scan() }
                    Spacer()
                }
                .padding(30)
            case .scanning:
                ScanningView(title: L("正在分析图片…"), detail: vm.progress?.phase ?? "",
                             fraction: vm.progress?.fraction, onCancel: { vm.cancelScan() })
            case .ready, .deleting:
                if vm.groups.isEmpty {
                    EmptyResultView(title: L("没有发现相似照片"), message: L("可以尝试“宽松”相似度，或添加其他文件夹。"))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(vm.groups) { g in
                                SimilarGroupCard(vm: vm, group: g, previewURL: $previewURL)
                            }
                        }
                        .padding(20)
                    }
                    ActionBar {
                        Button("照片每组只保留最佳") { vm.autoSelect() }
                        Button("全不选") { vm.marked = [] }
                    } trailing: {
                        Text("已勾选 \(vm.marked.count) 张 · \(ByteFormat.string(vm.markedSize))").foregroundStyle(Theme.ink3)
                        PrimaryButton(title: L("移到废纸篓"), symbol: "trash", disabled: vm.marked.isEmpty || vm.phase == .deleting) {
                            vm.delete()
                        }
                    }
                }
            }
        }
        .quickLookPreview($previewURL)
        .sheet(item: $vm.resultSheet) { box in ResultSheet(report: box.report) { vm.resultSheet = nil } }
    }
}

struct SimilarGroupCard: View {
    @Bindable var vm: SimilarViewModel
    let group: SimilarImageGroup
    @Binding var previewURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("\(group.images.count) 张相似图片 · 可释放 \(ByteFormat.string(group.reclaimable))")
                    .font(.uiCallout.weight(.medium))
                if !group.isPhotoGroup { Pill(text: L("可能是设计稿 / 素材，未自动勾选"), color: Theme.warn) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(group.images) { img in
                        let isMarked = vm.marked.contains(img.path)
                        VStack(alignment: .leading, spacing: 4) {
                            ZStack(alignment: .topLeading) {
                                ThumbnailView(path: img.path, size: 140)
                                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(isMarked ? Color.pomelo : .clear, lineWidth: 3))
                                    .opacity(isMarked ? 0.65 : 1)
                                    .onTapGesture(count: 2) { previewURL = URL(fileURLWithPath: img.path) }
                                    .onTapGesture { vm.toggle(img, in: group) }
                                Checkbox(state: isMarked ? .on : .off) { vm.toggle(img, in: group) }
                                    .padding(6)
                                    .background(Theme.page.opacity(0.78), in: RoundedRectangle(cornerRadius: 5))
                                    .padding(6)
                                if img.path == group.best?.path {
                                    Pill(text: L("建议保留"), color: Theme.ok)
                                        .padding(4).background(Theme.page.opacity(0.78), in: Capsule())
                                        .padding(6)
                                        .frame(width: 140, alignment: .topTrailing)
                                }
                            }
                            Text(img.name).font(.uiCaption).lineLimit(1).truncationMode(.middle).frame(width: 140, alignment: .leading)
                            Text("\(img.pixelWidth)×\(img.pixelHeight) · \(ByteFormat.string(img.fileSize))")
                                .font(.uiCaption2).foregroundStyle(Theme.ink3)
                        }
                        .contextMenu {
                            Button("快速查看") { previewURL = URL(fileURLWithPath: img.path) }
                            Button("在访达中显示") { FinderActions.reveal(img.path) }
                        }
                    }
                }
            }
        }
        .padding(14)
        .studioCard(cornerRadius: 14)
    }
}
