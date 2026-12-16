import PomeloCore
import QuickLook
import SwiftUI

struct SpaceLensView: View {
    @Environment(AppModel.self) private var model
    @Bindable var vm: SpaceLensViewModel
    @State private var previewURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .spaceLens) {
                if vm.phase != .scanning, vm.deleting == nil {
                    Menu {
                        Button("主目录") { vm.scan(path: Paths.home) }
                        Button("整个磁盘（\(model.disk.volumeName)）") { vm.scan(path: SpaceLensViewModel.dataVolume) }
                        // 外置硬盘、U 盘、网络共享
                        if !model.volumes.isEmpty {
                            Divider()
                            ForEach(model.volumes) { v in
                                Button {
                                    vm.scan(path: v.mountPath)
                                } label: {
                                    Label(L("\(v.name)（可用 \(ByteFormat.string(v.free))）"), systemImage: v.symbol)
                                }
                            }
                        }
                        Divider()
                        Button("选择文件夹…") {
                            if let p = FinderActions.chooseFolders(message: L("选择要分析的文件夹"), multiple: false).first {
                                vm.scan(path: p)
                            }
                        }
                    } label: {
                        Label(vm.phase == .ready ? "重新扫描" : "选择位置", systemImage: "scope")
                    }
                    .fixedSize()
                }
            }
            switch vm.phase {
            case .idle:
                idle
            case .scanning:
                ScanningView(title: L("正在分析“\(vm.rootTitle)”…"),
                             detail: vm.progress.map { Paths.display($0.currentPath) } ?? "",
                             bigNumber: ByteFormat.string(vm.progress?.bytes ?? 0),
                             onCancel: { vm.cancelScan() })
                    .overlay(alignment: .bottom) {
                        Text("已扫描 \(vm.progress?.files ?? 0) 个文件、\(vm.progress?.directories ?? 0) 个文件夹")
                            .font(.uiCaption).foregroundStyle(Theme.ink3).monospacedDigit().padding(.bottom, 30)
                    }
            case .ready:
                ready
            }
        }
        .quickLookPreview($previewURL)
        .alert("未能删除", isPresented: Binding(get: { vm.failureMessage != nil }, set: { if !$0 { vm.failureMessage = nil } })) {
            Button("好") { vm.failureMessage = nil }
        } message: {
            Text(vm.failureMessage ?? "")
        }
        .confirmationDialog("删除“\(vm.pendingDelete?.displayName ?? "")”？",
                            isPresented: Binding(get: { vm.pendingDelete != nil }, set: { if !$0 { vm.pendingDelete = nil } }),
                            titleVisibility: .visible) {
            if let node = vm.pendingDelete {
                Button("移到废纸篓") { vm.delete(node, permanent: false) }
                Button("立即删除（不可恢复）", role: .destructive) { vm.delete(node, permanent: true) }
            }
        } message: {
            if let node = vm.pendingDelete {
                Text("\(Paths.display(node.path))\n\(ByteFormat.string(node.size))")
            }
        }
    }

    /// 外置盘多的时候一屏放不下，所以整页可以滚动；内容少时仍然上下居中
    private var idle: some View {
        GeometryReader { geo in
            ScrollView {
                idleContent.frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
        .onAppear { model.refreshVolumes() }
    }

    private var idleContent: some View {
        VStack(spacing: 26) {
            Spacer()
            HeroIcon(symbol: "circle.hexagongrid.fill")
            Text("看清楚是什么占满了磁盘").font(.uiTitle2.weight(.semibold))
            Text("以方块图展示每个文件夹的大小，逐层点进去，找到真正占空间的东西。")
                .foregroundStyle(Theme.ink3)
            if let last = vm.lastScan, vm.resultsReleased {
                lastScanCard(last).frame(maxWidth: 560)
            }
            HStack(spacing: 14) {
                PrimaryButton(title: L("分析主目录"), symbol: "house") { vm.scan(path: Paths.home) }
                Button("分析整个磁盘") { vm.scan(path: SpaceLensViewModel.dataVolume) }.controlSize(.large)
                Button("选择文件夹…") {
                    if let p = FinderActions.chooseFolders(message: L("选择要分析的文件夹"), multiple: false).first { vm.scan(path: p) }
                }
                .controlSize(.large)
            }
            DiskSummaryCard(disk: model.disk).frame(maxWidth: 560)
            if !model.volumes.isEmpty {
                VolumeListCard(volumes: model.volumes) { vm.scan(path: $0.mountPath) }.frame(maxWidth: 560)
            }
            FullDiskAccessBanner().frame(maxWidth: 760)
            Spacer()
        }
        .padding(30)
    }

    /// 之前分析过、结果已经释放（窗口收起了一阵子，或者重新扫描中途停了）：说清楚上次看的是什么，一键再来一遍
    private func lastScanCard(_ last: SpaceLensViewModel.LastScan) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("上次分析的是“\(last.title)”").font(.uiCallout.weight(.semibold))
                Text("\(ByteFormat.string(last.size)) · \(last.fileCount) 个文件 · \(DateText.relative(last.finished))")
                    .font(.uiCaption).foregroundStyle(Theme.ink2).monospacedDigit()
                Text("分析结果不会一直占着内存：窗口收起一会儿、或者重新扫描时就释放了。")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                vm.scan(path: last.path)
            } label: {
                Label("重新分析", systemImage: "arrow.clockwise")
            }
            .controlSize(.large)
        }
        .padding(14)
        .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    @ViewBuilder
    private var ready: some View {
        if let current = vm.current {
            let _ = vm.version
            VStack(spacing: 0) {
                breadcrumb(current)
                HStack(spacing: 0) {
                    SpaceLensList(vm: vm, node: current, previewURL: $previewURL)
                        .frame(width: 400)
                    Divider()
                    TreemapView(node: current, version: vm.version, selectedID: vm.selectedID) { node in
                        if node.isContainer { vm.open(node) } else { vm.selectedID = node.id }
                    }
                    .padding(10)
                }
                ActionBar {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(vm.rootTitle) · \(ByteFormat.string(vm.root?.size ?? 0)) · \(vm.root?.fileCount ?? 0) 个文件 · 用时 \(Int(vm.scanDuration)) 秒")
                            .font(.uiCaption)
                        if let v = vm.scannedVolume {
                            // 分析的是一整个外置盘：顺便说一下这个盘还剩多少
                            Text("\(v.summary) · 可用 \(ByteFormat.string(v.free)) / 共 \(ByteFormat.string(v.total))（剩余 \(v.freePercent)%）")
                                .font(.uiCaption).foregroundStyle(v.isLow ? Theme.danger : Theme.ink3)
                        }
                        if vm.unaccountedBytes > 1_000_000_000 {
                            Text("另有约 \(ByteFormat.string(vm.unaccountedBytes)) 未能统计（系统文件、无权限目录、本地快照等）")
                                .font(.uiCaption).foregroundStyle(Theme.ink3)
                        }
                    }
                } trailing: {
                    if let name = vm.deleting {
                        ProgressView().controlSize(.small)
                        Text("正在删除“\(name)”…").font(.uiCallout).lineLimit(1)
                    } else if let sel = vm.selected, sel.kind != .aggregate {
                        Text("\(sel.displayName) · \(ByteFormat.string(sel.size))").font(.uiCallout).lineLimit(1)
                        Button("在访达中显示") { FinderActions.reveal(Paths.canonical(sel.path)) }
                        if vm.isProtectedLibrary(sel) {
                            Text("图库请在对应 App 中管理").font(.uiCaption).foregroundStyle(Theme.ink3)
                        } else {
                            Button("删除…") { vm.pendingDelete = sel }
                        }
                    }
                }
            }
        }
    }

    private func breadcrumb(_ node: FSNode) -> some View {
        HStack(spacing: 4) {
            Button { vm.up() } label: { Image(systemName: "chevron.left") }
                .disabled(node.parent == nil)
                .buttonStyle(.borderless)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(Array(node.lineage.enumerated()), id: \.offset) { idx, n in
                        if idx > 0 { Image(systemName: "chevron.compact.right").foregroundStyle(Theme.ink4) }
                        Button {
                            vm.open(n)
                        } label: {
                            Text(idx == 0 ? vm.rootTitle : n.name)
                                .font(.uiCallout.weight(n === node ? .semibold : .regular))
                                .snapsFontWeight(on: n === node)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(n === node ? Color.pomelo.opacity(0.12) : .clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Spacer()
            Text(ByteFormat.string(node.size)).font(.uiCallout.weight(.semibold)).monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Divider() }
    }
}

struct SpaceLensList: View {
    @Bindable var vm: SpaceLensViewModel
    let node: FSNode
    @Binding var previewURL: URL?

    var body: some View {
        let _ = vm.version
        let total = max(node.size, 1)
        List(selection: $vm.selectedID) {
            ForEach(Array(node.children.prefix(500).enumerated()), id: \.element.id) { idx, child in
                HStack(spacing: 8) {
                    Circle().fill(TreemapPalette.color(idx)).frame(width: 8, height: 8)
                    if child.kind == .aggregate {
                        Image(systemName: "ellipsis.circle").frame(width: 20)
                    } else {
                        FileIcon(path: Paths.canonical(child.path), size: 20)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(child.displayName).lineLimit(1).truncationMode(.middle)
                            if child.isUnreadable { Image(systemName: "lock.fill").font(.uiCaption2).foregroundStyle(Theme.warn).help("无法读取（权限不足）") }
                        }
                        GeometryReader { g in
                            Capsule().fill(TreemapPalette.color(idx).opacity(0.7))
                                .frame(width: max(2, g.size.width * CGFloat(Double(child.size) / Double(total))))
                        }
                        .frame(height: 4)
                    }
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(ByteFormat.string(child.size)).font(.uiCallout.monospacedDigit())
                        Text(String(format: "%.1f%%", Double(child.size) * 100 / Double(total)))
                            .font(.uiCaption2.monospacedDigit()).foregroundStyle(Theme.ink3)
                    }
                    if child.isContainer {
                        Button { vm.open(child) } label: { Image(systemName: "chevron.right").foregroundStyle(Theme.ink3) }
                            .buttonStyle(.borderless)
                    }
                }
                .padding(.vertical, 2)
                .tag(child.id)
                .contentShape(Rectangle())
                // 双击：文件夹进去；“其余 N 个较小的文件”再多列一些出来
                .onTapGesture(count: 2) { if child.kind == .aggregate { vm.listMore() } else { vm.open(child) } }
                .help(child.kind == .aggregate ? L("双击再列出 200 个") : "")
                .contextMenu {
                    if child.kind == .aggregate {
                        Button("再列出 200 个文件") { vm.listMore() }
                    } else {
                        let p = Paths.canonical(child.path)
                        if child.isContainer { Button("打开") { vm.open(child) } }
                        Button("在访达中显示") { FinderActions.reveal(p) }
                        Button("快速查看") { previewURL = URL(fileURLWithPath: p) }
                        Button("拷贝路径") { FinderActions.copyPath(p) }
                        if !vm.isProtectedLibrary(child) {
                            Divider()
                            Button("删除…") { vm.pendingDelete = child }
                        }
                    }
                }
            }
        }
        .listStyle(.inset)
        .onKeyPress(.space) {
            if let sel = vm.selected, sel.kind != .aggregate {
                previewURL = URL(fileURLWithPath: Paths.canonical(sel.path))
                return .handled
            }
            return .ignored
        }
        // ↩ / ⌘↓ 进入选中的文件夹，⌘↑ 回上一级（和访达一样）；空格仍然是快速查看
        .onKeyPress(.return) { vm.enterSelected() ? .handled : .ignored }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            let done = press.key == .upArrow ? vm.leaveCurrent() : vm.enterSelected()
            return done ? .handled : .ignored
        }
    }
}

/// 树图配色：与全局调色板一致（不用红色，红色只表示危险）
enum TreemapPalette {
    static let colors: [Color] = Theme.categorical
    static func color(_ i: Int) -> Color { colors[i % colors.count] }
}

/// 两层方块图：第一层是当前文件夹的子项，第二层画出大文件夹内部的结构。
struct TreemapView: View {
    let node: FSNode
    let version: Int
    let selectedID: ObjectIdentifier?
    let onSelect: (FSNode) -> Void

    struct Tile {
        let node: FSNode
        let top: FSNode
        let rect: CGRect
        let depth: Int
        let colorIndex: Int
    }

    /// 鼠标停在哪一块上。单独放在一个可观察对象里：鼠标每动一下只有提示气泡跟着重画；
    /// 方块图本身只在“停在哪个顶层方块上”变了的时候才重画（以前每动一下都把几百个方块重新排一遍、重画一遍）
    @Observable
    final class Hover {
        var tile: Tile?
        var point: CGPoint = .zero
        /// 高亮的顶层方块
        var topID: ObjectIdentifier?
    }

    /// 排好的方块：节点、内容版本、大小都没变就直接用上一次的
    final class LayoutCache {
        var key: (ObjectIdentifier, Int, CGSize)?
        var tiles: [Tile] = []
    }

    @State private var hover = Hover()
    @State private var cache = LayoutCache()

    var body: some View {
        GeometryReader { geo in
            let tiles = cachedLayout(size: geo.size)
            let highlightID = hover.topID
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for t in tiles {
                        let base = t.node.kind == .aggregate ? Theme.ink4 : TreemapPalette.color(t.colorIndex)
                        let r = t.rect.insetBy(dx: t.depth == 0 ? 1 : 0.5, dy: t.depth == 0 ? 1 : 0.5)
                        guard r.width > 0.5, r.height > 0.5 else { continue }
                        let path = Path(roundedRect: r, cornerRadius: t.depth == 0 ? 6 : 3)
                        let opacity = t.depth == 0 ? 0.30 : (t.node.isContainer ? 0.55 : 0.80)
                        ctx.fill(path, with: .color(base.opacity(opacity)))
                        if t.depth == 0 {
                            let highlighted = t.node.id == selectedID || highlightID == t.node.id
                            ctx.stroke(path, with: .color(highlighted ? Theme.ink : base.opacity(0.5)), lineWidth: highlighted ? 2 : 1)
                            if r.width > 70 && r.height > 34 {
                                let title = Text(t.node.displayName).font(.geist(11, .semibold)).foregroundStyle(Theme.ink)
                                let size = Text(ByteFormat.string(t.node.size)).font(.geist(10)).foregroundStyle(Theme.ink3)
                                ctx.draw(title, at: CGPoint(x: r.minX + 6, y: r.minY + 4), anchor: .topLeading)
                                ctx.draw(size, at: CGPoint(x: r.minX + 6, y: r.minY + 18), anchor: .topLeading)
                            }
                        } else {
                            ctx.stroke(path, with: .color(Theme.page.opacity(0.6)), lineWidth: 0.5)
                        }
                    }
                }
                TreemapTooltip(hover: hover, bounds: geo.size)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let t = tiles.last { $0.rect.contains(p) }
                    hover.point = p
                    if hover.tile?.node !== t?.node { hover.tile = t }
                    if hover.topID != t?.top.id { hover.topID = t?.top.id }
                case .ended:
                    if hover.tile != nil { hover.tile = nil }
                    if hover.topID != nil { hover.topID = nil }
                }
            }
            .onTapGesture { location in
                if let t = tiles.first(where: { $0.depth == 0 && $0.rect.contains(location) }) {
                    onSelect(t.top)
                }
            }
        }
    }

    private func cachedLayout(size: CGSize) -> [Tile] {
        let key = (ObjectIdentifier(node), version, size)
        if let k = cache.key, k == key { return cache.tiles }
        let tiles = layout(in: CGRect(origin: .zero, size: size))
        cache.key = key
        cache.tiles = tiles
        return tiles
    }

    private func layout(in rect: CGRect) -> [Tile] {
        let _ = version
        let children = node.children.filter { $0.size > 0 }.prefix(300)
        let rects = Treemap.layout(values: children.map { Double($0.size) }, in: rect)
        var tiles: [Tile] = []
        for (i, child) in children.enumerated() {
            let r = rects[i]
            guard r.width >= 2, r.height >= 2 else { continue }
            tiles.append(Tile(node: child, top: child, rect: r, depth: 0, colorIndex: i))
            // 第二层：留出标题区域
            if child.isContainer && r.width > 60 && r.height > 50 {
                let inner = CGRect(x: r.minX + 3, y: r.minY + 30, width: r.width - 6, height: r.height - 33)
                let sub = child.children.filter { $0.size > 0 }.prefix(120)
                let subRects = Treemap.layout(values: sub.map { Double($0.size) }, in: inner)
                for (j, s) in sub.enumerated() where subRects[j].width >= 2 && subRects[j].height >= 2 {
                    tiles.append(Tile(node: s, top: child, rect: subRects[j], depth: 1, colorIndex: i))
                }
            }
        }
        return tiles
    }
}

/// 鼠标旁边的提示气泡：跟着鼠标走，单独一个视图，不带着方块图一起重画
private struct TreemapTooltip: View {
    let hover: TreemapView.Hover
    let bounds: CGSize

    var body: some View {
        if let tile = hover.tile {
            VStack(alignment: .leading, spacing: 2) {
                Text(tile.node.displayName).font(.uiCaption.weight(.semibold)).lineLimit(1)
                Text(ByteFormat.string(tile.node.size)).font(.uiCaption2).foregroundStyle(Theme.ink3)
                if tile.depth > 0 {
                    Text("位于 \(tile.top.displayName)").font(.uiCaption2).foregroundStyle(Theme.ink3).lineLimit(1)
                }
            }
            .padding(8)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line, lineWidth: 1))
            .frame(maxWidth: 260, alignment: .leading)
            .offset(x: min(hover.point.x + 14, max(0, bounds.width - 270)), y: min(hover.point.y + 14, max(0, bounds.height - 70)))
            .allowsHitTesting(false)
        }
    }
}
