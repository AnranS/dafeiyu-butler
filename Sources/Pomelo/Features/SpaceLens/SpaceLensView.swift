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
                if vm.phase != .scanning {
                    Menu {
                        Button("主目录") { vm.scan(path: Paths.home) }
                        Button("整个磁盘（\(model.disk.volumeName)）") { vm.scan(path: SpaceLensViewModel.dataVolume) }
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

    private var idle: some View {
        VStack(spacing: 26) {
            Spacer()
            HeroIcon(symbol: "circle.hexagongrid.fill")
            Text("看清楚是什么占满了磁盘").font(.uiTitle2.weight(.semibold))
            Text("以方块图展示每个文件夹的大小，逐层点进去，找到真正占空间的东西。")
                .foregroundStyle(Theme.ink3)
            HStack(spacing: 14) {
                PrimaryButton(title: L("分析主目录"), symbol: "house") { vm.scan(path: Paths.home) }
                Button("分析整个磁盘") { vm.scan(path: SpaceLensViewModel.dataVolume) }.controlSize(.large)
                Button("选择文件夹…") {
                    if let p = FinderActions.chooseFolders(message: L("选择要分析的文件夹"), multiple: false).first { vm.scan(path: p) }
                }
                .controlSize(.large)
            }
            DiskSummaryCard(disk: model.disk).frame(maxWidth: 560)
            FullDiskAccessBanner().frame(maxWidth: 760)
            Spacer()
        }
        .padding(30)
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
                        if vm.unaccountedBytes > 1_000_000_000 {
                            Text("另有约 \(ByteFormat.string(vm.unaccountedBytes)) 未能统计（系统文件、无权限目录、本地快照等）")
                                .font(.uiCaption).foregroundStyle(Theme.ink3)
                        }
                    }
                } trailing: {
                    if let sel = vm.selected, sel.kind != .aggregate {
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
                .onTapGesture(count: 2) { vm.open(child) }
                .contextMenu {
                    if child.kind != .aggregate {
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

    @State private var hover: Tile?
    @State private var hoverPoint: CGPoint = .zero

    var body: some View {
        GeometryReader { geo in
            let tiles = layout(in: CGRect(origin: .zero, size: geo.size))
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
                            let highlighted = t.node.id == selectedID || hover?.top.id == t.node.id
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
                if let hover {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hover.node.displayName).font(.uiCaption.weight(.semibold)).lineLimit(1)
                        Text(ByteFormat.string(hover.node.size)).font(.uiCaption2).foregroundStyle(Theme.ink3)
                        if hover.depth > 0 {
                            Text("位于 \(hover.top.displayName)").font(.uiCaption2).foregroundStyle(Theme.ink3).lineLimit(1)
                        }
                    }
                    .padding(8)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line, lineWidth: 1))
                    .frame(maxWidth: 260, alignment: .leading)
                    .offset(x: min(hoverPoint.x + 14, max(0, geo.size.width - 270)), y: min(hoverPoint.y + 14, max(0, geo.size.height - 70)))
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    hoverPoint = p
                    hover = tiles.last { $0.rect.contains(p) }
                case .ended:
                    hover = nil
                }
            }
            .onTapGesture { location in
                if let t = tiles.first(where: { $0.depth == 0 && $0.rect.contains(location) }) {
                    onSelect(t.top)
                }
            }
        }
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
