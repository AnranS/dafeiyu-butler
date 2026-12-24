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
    /// 等用户确认的删除
    var deleteRequest: DeleteRequest?
    /// 正在删除时的进度（底部操作栏显示它）
    private(set) var deleting: DeleteProgress?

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
        // 正在删除时不能重新扫描：删除结束后要按原来的分组收尾
        guard phase != .deleting else { return }
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        phase = .scanning
        progress = nil
        let roots = self.roots, minSize = self.minSize, hidden = includeHidden
        Task { [self] in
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

    /// 再次确认每组都留了至少一个
    private func everyGroupKeepsOne() -> Bool {
        for g in groups where g.files.allSatisfy({ marked.contains($0.path) }) {
            warning = L("“\(g.files[0].name)”这一组所有副本都被勾选了，请至少保留一个")
            return false
        }
        return true
    }

    /// 点“移到废纸篓”：先弹确认框
    func requestDelete() {
        let files = markedFiles
        guard phase == .ready, !files.isEmpty, everyGroupKeepsOne() else { return }
        deleteRequest = DeleteRequest(count: files.count, bytes: markedReclaimable, method: .trash)
    }

    func delete() {
        // 正在删的时候不能再来一次
        guard phase == .ready, everyGroupKeepsOne() else { return }
        let marked = self.marked
        let plans = groups.compactMap { g -> StaleCheck.Group? in
            let remove = g.files.filter { marked.contains($0.path) }
            guard !remove.isEmpty else { return nil }
            return StaleCheck.Group(remove: remove.map { .init(path: $0.path, stamp: $0.stamp) },
                                    keep: g.files.filter { !marked.contains($0.path) }.map { .init(path: $0.path, stamp: $0.stamp) })
        }
        guard !plans.isEmpty else { return }
        let progress = DeleteProgress(method: .trash)
        deleting = progress
        phase = .deleting
        Task {
            // 结果可能是很久以前扫出来的：轮到哪一组，就先核对这一组。要删的那份变过就不删；
            // 同一组里打算留下的那几份都变了或没了，这一组一个也不删（剩下的可能是唯一的原件）
            let outcome = await DeleteFlow.run(progress, total: plans.reduce(0) { $0 + $1.remove.count },
                                               steps: plans.map { g -> DeleteFlow.Step in { StaleCheck.plan(groups: [g]) } })
            // 删掉的、扫描后变过的都不再是这一组的成员；只剩一份的组也就不是“重复”了
            let dropped = outcome.gone.union(outcome.plan.invalid)
            self.groups = self.groups.compactMap { g in
                var g = g
                g.files.removeAll { dropped.contains($0.path) }
                return g.files.count > 1 ? g : nil
            }
            self.marked.formIntersection(Set(self.groups.flatMap { $0.files.map(\.path) }))
            // 打算留下的那份变了、被拿出这一组之后，剩下的可能全是勾着的：这一组的勾去掉，重新决定留哪个
            for g in self.groups where g.files.allSatisfy({ self.marked.contains($0.path) }) {
                for f in g.files { self.marked.remove(f.path) }
            }
            self.resultSheet = ReportBox(report: outcome.report, note: outcome.note())
            self.app.recordCleanup(module: AppSection.duplicates.titleKey, report: outcome.report, items: outcome.gone.count)
            self.deleting = nil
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
                                      disabled: vm.roots.isEmpty || vm.phase == .deleting) { vm.scan() }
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
        .sheet(item: $vm.resultSheet) { box in ResultSheet(report: box.report, note: box.note) { vm.resultSheet = nil } }
        .deleteConfirmation($vm.deleteRequest) { _ in vm.delete() }
        .alert(vm.warning ?? "", isPresented: Binding(get: { vm.warning != nil }, set: { if !$0 { vm.warning = nil } })) {
            Button("好") { vm.warning = nil }
        }
    }

    private var results: some View {
        let busy = vm.phase == .deleting
        return VStack(spacing: 0) {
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
            .disabled(busy)
            List {
                ForEach(vm.groups) { g in
                    DuplicateGroupRow(vm: vm, group: g, previewURL: $previewURL)
                }
            }
            .listStyle(.inset)
            .lockedWhileDeleting(busy)
            ActionBar {
                Text("只自动勾选照片、视频、文档等；勾选的文件会移到废纸篓，每组至少保留一份").font(.uiCaption).foregroundStyle(Theme.ink3)
            } trailing: {
                if let progress = vm.deleting {
                    DeletingBar(progress: progress)
                } else {
                    Text("已勾选 \(vm.marked.count) 个 · 可释放 \(ByteFormat.string(vm.markedReclaimable))").foregroundStyle(Theme.ink3)
                    PrimaryButton(title: L("移到废纸篓"), symbol: "trash", disabled: vm.marked.isEmpty) {
                        vm.requestDelete()
                    }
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
                Checkbox(state: vm.groupState(group), label: group.files[0].name) { vm.toggleGroup(group) }
                ThumbnailView(path: group.files[0].path, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(group.files[0].name).font(.uiCallout.weight(.medium)).lineLimit(1)
                        if !group.isUserContent { Pill(text: L("请确认用途后手动勾选"), color: Theme.warn) }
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
                .help(isExpanded ? "收起" : "展开")
            }
            if isExpanded {
                ForEach(group.files) { f in
                    HStack(spacing: 8) {
                        Checkbox(state: vm.marked.contains(f.path) ? .on : .off, label: Paths.display(f.path)) { vm.toggle(f, in: group) }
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
    var warning: String?
    /// 等用户确认的删除
    var deleteRequest: DeleteRequest?
    /// 正在删除时的进度（底部操作栏显示它）
    private(set) var deleting: DeleteProgress?

    @ObservationIgnored private var cancel = CancelToken()

    init(app: AppModel) { self.app = app }

    var roots: [String] {
        get { app.prefs.similarRoots }
        set { app.prefs.similarRoots = newValue }
    }

    var markedSize: Int64 { groups.flatMap(\.images).filter { marked.contains($0.path) }.reduce(0) { $0 + $1.fileSize } }

    func scan() {
        // 正在删除时不能重新扫描：删除结束后要按原来的分组收尾
        guard phase != .deleting else { return }
        cancel.cancel()
        let token = CancelToken()
        cancel = token
        phase = .scanning
        progress = nil
        let roots = self.roots, sens = sensitivity
        Task { [self] in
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
        } else {
            // 每组至少保留一张（和重复文件页一样说明原因，不能点了没反应）
            warning = L("每组至少需要保留一个文件")
        }
    }

    /// 换了相似度：已经有结果（或正在扫）就按新的相似度重新扫一遍，免得上面选的和下面列的对不上
    func sensitivityChanged() {
        if phase == .ready || phase == .scanning { scan() }
    }

    /// 点“移到废纸篓”：先弹确认框
    func requestDelete() {
        let count = groups.flatMap(\.images).filter { marked.contains($0.path) }.count
        guard phase == .ready, count > 0 else { return }
        deleteRequest = DeleteRequest(count: count, bytes: markedSize, method: .trash, unit: .photos)
    }

    func delete() {
        // 正在删的时候不能再来一次
        guard phase == .ready else { return }
        let marked = self.marked
        let plans = groups.compactMap { g -> StaleCheck.Group? in
            let remove = g.images.filter { marked.contains($0.path) }
            guard !remove.isEmpty else { return nil }
            return StaleCheck.Group(remove: remove.map { .init(path: $0.path, stamp: $0.stamp) },
                                    keep: g.images.filter { !marked.contains($0.path) }.map { .init(path: $0.path, stamp: $0.stamp) })
        }
        guard !plans.isEmpty else { return }
        let progress = DeleteProgress(method: .trash)
        deleting = progress
        phase = .deleting
        Task {
            // 结果可能是很久以前扫出来的：轮到哪一组，就先核对这一组。要删的那张变过就不删；
            // 同一组里打算留下的都变了或没了，这一组一张也不删
            let outcome = await DeleteFlow.run(progress, total: plans.reduce(0) { $0 + $1.remove.count },
                                               steps: plans.map { g -> DeleteFlow.Step in { StaleCheck.plan(groups: [g]) } })
            let dropped = outcome.gone.union(outcome.plan.invalid)
            self.groups = self.groups.compactMap { g in
                var g = g
                g.images.removeAll { dropped.contains($0.path) }
                return g.images.count > 1 ? g : nil
            }
            self.marked.formIntersection(Set(self.groups.flatMap { $0.images.map(\.path) }))
            // 打算留下的那张变了、被拿出这一组之后，剩下的可能全是勾着的：这一组的勾去掉，重新决定留哪张
            for g in self.groups where g.images.allSatisfy({ self.marked.contains($0.path) }) {
                for img in g.images { self.marked.remove(img.path) }
            }
            self.resultSheet = ReportBox(report: outcome.report, note: outcome.note())
            self.app.recordCleanup(module: AppSection.similarPhotos.titleKey, report: outcome.report, items: outcome.gone.count)
            self.deleting = nil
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
                        .disabled(vm.phase == .deleting)
                        .onChange(of: vm.sensitivity) { vm.sensitivityChanged() }
                    Button { showRoots.toggle() } label: { Label("\(vm.roots.count) 个位置", systemImage: "folder") }
                        .popover(isPresented: $showRoots) {
                            FolderListEditor(paths: Binding(get: { vm.roots }, set: { vm.roots = $0 })).padding().frame(width: 360)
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
                    let busy = vm.phase == .deleting
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(vm.groups) { g in
                                SimilarGroupCard(vm: vm, group: g, previewURL: $previewURL)
                            }
                        }
                        .padding(20)
                    }
                    .lockedWhileDeleting(busy)
                    ActionBar {
                        Button("照片每组只保留最佳") { vm.autoSelect() }.disabled(busy)
                        Button("全不选") { vm.marked = [] }.disabled(busy)
                    } trailing: {
                        if let progress = vm.deleting {
                            DeletingBar(progress: progress)
                        } else {
                            Text("已勾选 \(vm.marked.count) 张 · \(ByteFormat.string(vm.markedSize))").foregroundStyle(Theme.ink3)
                            PrimaryButton(title: L("移到废纸篓"), symbol: "trash", disabled: vm.marked.isEmpty) {
                                vm.requestDelete()
                            }
                        }
                    }
                }
            }
        }
        .quickLookPreview($previewURL)
        .sheet(item: $vm.resultSheet) { box in ResultSheet(report: box.report, note: box.note) { vm.resultSheet = nil } }
        .deleteConfirmation($vm.deleteRequest) { _ in vm.delete() }
        .alert(vm.warning ?? "", isPresented: Binding(get: { vm.warning != nil }, set: { if !$0 { vm.warning = nil } })) {
            Button("好") { vm.warning = nil }
        }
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
                                Checkbox(state: isMarked ? .on : .off, label: URL(fileURLWithPath: img.path).lastPathComponent) { vm.toggle(img, in: group) }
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
