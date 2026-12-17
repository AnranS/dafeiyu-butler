import AppKit
import PomeloCore
import QuickLookThumbnailing
import SwiftUI

// MARK: - 访达操作

enum FinderActions {
    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    static func open(_ path: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    static func copyPath(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }

    /// 选择文件夹
    @MainActor
    static func chooseFolders(message: String, multiple: Bool = true) -> [String] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = multiple
        panel.message = message
        panel.prompt = L("选择")
        panel.directoryURL = URL(fileURLWithPath: Paths.home)
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.map(\.path)
    }
}

// MARK: - 图标

/// 文件和应用的图标。用 NSCache（有上限，内存紧张时系统会清掉一部分），键里带文件的修改时间，
/// 应用更新换了图标后会重新取。列表里的小图标（rowIcon）在后台线程画成对应尺寸的位图，主线程上只取缓存。
@MainActor
final class IconCache {
    static let shared = IconCache()

    private final class Box {
        let image: NSImage
        init(_ image: NSImage) { self.image = image }
    }

    /// 系统给的原始图标（各种尺寸都有，画的时候才栅格化）：按数量限制
    private let full: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 400
        return c
    }()
    /// 画好的小图标：按像素字节数限制（22pt@2x 一个约 7.7 KB）
    private let rows: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.totalCostLimit = 12 << 20
        return c
    }()
    /// 路径 → 最近一次看到的修改时间（列表重画时不用每次都 stat）
    private var stamps: [String: (mtime: Double, checked: Date)] = [:]
    private var loading: [String: Task<NSImage?, Never>] = [:]

    /// 主窗口的界面拆掉之后调：图标再用到时现取
    func purge() {
        full.removeAllObjects()
        rows.removeAllObjects()
        stamps.removeAll()
    }

    func icon(forPath path: String) -> NSImage {
        let key = "\(path)|\(stamp(path))" as NSString
        if let b = full.object(forKey: key) { return b.image }
        let i = NSWorkspace.shared.icon(forFile: path)
        full.setObject(Box(i), forKey: key)
        return i
    }

    func icon(forBundleID bid: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) else { return nil }
        return icon(forPath: url.path)
    }

    /// 已经画好的小图标（没有时返回 nil，调用 loadRowIcon 在后台画）
    func cachedRowIcon(_ path: String, pixels: Int) -> NSImage? {
        rows.object(forKey: rowKey(path, pixels))?.image
    }

    /// 在后台线程把图标画成 pixels×pixels 的位图并缓存；同一个图标同时只画一次
    func loadRowIcon(_ path: String, points: CGFloat, pixels: Int) async -> NSImage? {
        let key = rowKey(path, pixels)
        if let b = rows.object(forKey: key) { return b.image }
        let k = key as String
        if let t = loading[k] { return await t.value }
        let task = Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard let cg = IconCache.render(path, pixels: pixels) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: points, height: points))
        }
        loading[k] = task
        let image = await task.value
        loading[k] = nil
        if let image { rows.setObject(Box(image), forKey: key, cost: pixels * pixels * 4) }
        return image
    }

    private func rowKey(_ path: String, _ pixels: Int) -> NSString {
        "\(pixels)|\(path)|\(stamp(path))" as NSString
    }

    /// 文件的修改时间（30 秒内不重复 stat）
    private func stamp(_ path: String) -> Double {
        let now = Date()
        if let s = stamps[path], now.timeIntervalSince(s.checked) < 30 { return s.mtime }
        var st = stat()
        let mtime = stat(path, &st) == 0 ? Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9 : 0
        if stamps.count > 4000 { stamps.removeAll(keepingCapacity: true) }
        stamps[path] = (mtime, now)
        return mtime
    }

    /// NSWorkspace 取图标、NSImage 画到位图上都可以在后台线程做（绘图上下文是每个线程自己的）
    nonisolated static func render(_ path: String, pixels: Int) -> CGImage? {
        let icon = NSWorkspace.shared.icon(forFile: path)
        guard pixels > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        icon.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }
}

/// 列表里的文件 / 应用图标：先显示缓存里画好的，没有时占个位，在后台画好再换上
struct AsyncFileIcon: View {
    let path: String
    var size: CGFloat = 22
    @Environment(\.displayScale) private var scale
    @State private var loaded: (path: String, image: NSImage)?

    var body: some View {
        let px = max(1, Int((size * scale).rounded()))
        let image = IconCache.shared.cachedRowIcon(path, pixels: px) ?? (loaded?.path == path ? loaded?.image : nil)
        Group {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).fill(Theme.soft)
            }
        }
        .frame(width: size, height: size)
        .task(id: "\(px)|\(path)") {
            guard IconCache.shared.cachedRowIcon(path, pixels: px) == nil else { return }
            if let img = await IconCache.shared.loadRowIcon(path, points: size, pixels: px) { loaded = (path, img) }
        }
    }
}

struct HintIcon: View {
    let hint: IconHint
    var size: CGFloat = 28

    var body: some View {
        switch hint {
        case .app(let bid):
            if let img = IconCache.shared.icon(forBundleID: bid) {
                Image(nsImage: img).resizable().interpolation(.high).frame(width: size, height: size)
            } else {
                SymbolTile(symbol: "app.dashed", size: size)
            }
        case .file(let path):
            Image(nsImage: IconCache.shared.icon(forPath: path)).resizable().frame(width: size, height: size)
        case .symbol(let s):
            SymbolTile(symbol: s, size: size)
        }
    }
}

/// 图标底座：深色圆角；传入颜色时图标着色并带一层同色淡底
struct SymbolTile: View {
    let symbol: String
    var size: CGFloat = 28
    var color: Color = .secondary

    var body: some View {
        let tinted = color != .secondary
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(tinted ? color.opacity(0.16) : Theme.raised)
            .overlay(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .strokeBorder(tinted ? color.opacity(0.28) : Theme.line, lineWidth: 1))
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(tinted ? color : Theme.ink))
    }
}

struct FileIcon: View {
    let path: String
    var size: CGFloat = 20
    var body: some View {
        Image(nsImage: IconCache.shared.icon(forPath: path)).resizable().frame(width: size, height: size)
    }
}

/// 异步生成的 Quick Look 缩略图。
struct ThumbnailView: View {
    let path: String
    var size: CGFloat = 64
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(nsImage: IconCache.shared.icon(forPath: path)).resizable().aspectRatio(contentMode: .fit).padding(size * 0.15)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: path) { image = await ThumbnailCache.shared.thumbnail(path: path, size: size) }
    }
}

actor ThumbnailCache {
    static let shared = ThumbnailCache()
    /// 有上限：最多 600 张、约 96 MB（相似照片的 280pt 缩略图在 2x 屏上一张 1.2 MB 左右）。
    /// 不设上限的 NSCache 只在系统内存吃紧时才清，翻过一大组照片之后几百 MB 会一直占着
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 600
        c.totalCostLimit = 96 << 20
        return c
    }()

    /// 主窗口的界面拆掉之后调：缩略图只有界面用，再打开时现取
    func purge() { cache.removeAllObjects() }

    func thumbnail(path: String, size: CGFloat) async -> NSImage? {
        let key = "\(path)#\(Int(size))" as NSString
        if let i = cache.object(forKey: key) { return i }
        let scale = await MainActor.run { NSScreen.main?.backingScaleFactor ?? 2 }
        let req = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: size, height: size),
                                               scale: scale, representationTypes: .thumbnail)
        guard let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) else { return nil }
        let img = rep.nsImage
        let cg = rep.cgImage
        cache.setObject(img, forKey: key, cost: max(1, cg.width * cg.height * 4))
        return img
    }
}

// MARK: - 勾选框

enum CheckState { case on, off, mixed }

/// 勾选框：未选是 1.2px 描边方块，选中是白色墨水方块 + 黑色对勾（对勾用描线动画画出）。
/// 看得见的方块是 16pt，四周各多出 4pt 也算点中（24pt 的点击范围），排版上仍按 16pt 占位；
/// 是个按钮，开着“键盘导航”时能用 Tab 选中、空格勾选；读屏念 label 和勾选状态
struct Checkbox: View {
    let state: CheckState
    var disabled = false
    /// 读屏念的名字：这一个勾的是什么（文件名、分类名…）。不传就只念“勾选框”和状态
    var label: String = ""
    let action: () -> Void
    @State private var hover = false

    /// 看得见的方块边长
    private static let box: CGFloat = 16
    /// 点击范围比方块每边多出来的宽度
    private static let slop: CGFloat = 4

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(state == .off ? (hover ? Theme.glow : Color.clear) : Theme.accent)
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(state == .off ? (hover ? Theme.ink3 : Theme.ink4) : Color.clear, lineWidth: 1.2)
                if state == .mixed {
                    Capsule().fill(Theme.onAccent).frame(width: 8, height: 2)
                }
                CheckStroke()
                    .trim(from: 0, to: state == .on ? 1 : 0)
                    .stroke(Theme.onAccent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .frame(width: 13, height: 13)
            }
            .frame(width: Self.box, height: Self.box)
            .animation(Motion.spring(0.35), value: state)
            .animation(Motion.ease, value: hover)
            .padding(Self.slop)
            .contentShape(Rectangle())
            // 键盘选中时的焦点环贴着看得见的方块，不画到点击范围的边上
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 6, style: .continuous).inset(by: Self.slop - 2))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        // 多出来的点击范围不占排版的位置
        .padding(-Self.slop)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .accessibilityLabel(label.isEmpty ? L("勾选框") : label)
        .accessibilityValue(state == .on ? L("已勾选") : state == .mixed ? L("部分勾选") : L("未勾选"))
        .accessibilityAddTraits(.isToggle)
    }
}

extension CheckState {
    init(selected: Int, total: Int) {
        if selected == 0 { self = .off } else if selected >= total { self = .on } else { self = .mixed }
    }
}

// MARK: - 标签

struct SafetyBadge: View {
    let safety: Safety
    var body: some View {
        Pill(text: safety.label, color: color)
    }
    private var color: Color {
        switch safety {
        case .safe: return Theme.ok
        case .caution: return Theme.warn
        case .risky: return Theme.danger
        }
    }
}

/// 小标签：ui-moments 的 chip（深色胶囊 + 1px 描边 + 可选色点）
/// 命令、路径这类“给机器看的字”：等宽小字放进一个浅色小块，和正文分开，一眼看出哪段是可以复制去用的。
/// 太长时从中间省略（头尾都留着），鼠标停上去看全文，可以选中复制
struct CodeChip: View {
    let text: String
    /// 前面加一个灰色的“$”：表示这是一条命令
    var prompt = false
    var size: CGFloat = 11

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        HStack(spacing: 5) {
            if prompt { Text(verbatim: "$").foregroundStyle(Theme.ink4) }
            Text(verbatim: text).foregroundStyle(Theme.ink2)
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
        }
        .font(.geistMono(size))
        .padding(.horizontal, 6)
        .frame(height: size + 9)
        .background(Theme.overlay(0.06), in: shape)
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
        .help(text)
    }
}

/// 小标签。带颜色的是状态标签：浅色底配同色字（“运行中”绿、“已停用”黄……），一眼看出状态；
/// 不带颜色的是普通标签：灰底灰字。小圆角（6pt），比胶囊更利落，排成一排时也不显得臃肿
struct Pill: View {
    let text: String
    var color: Color = .secondary
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let tinted = color != .secondary
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(text)
            .font(.geist(10.5, .medium))
            .lineLimit(1)
            .padding(.horizontal, 7)
            .frame(height: 19)
            .foregroundStyle(tinted ? color : Theme.ink2)
            .background(tinted ? color.opacity(scheme == .dark ? 0.16 : 0.13) : Theme.raised, in: shape)
            .overlay(shape.strokeBorder(tinted ? color.opacity(scheme == .dark ? 0.26 : 0.22) : Theme.line, lineWidth: 1))
    }
}

// MARK: - 磁盘

/// 磁盘占用条：--rail 轨道 + 墨水填充；可清除部分用淡墨
struct DiskUsageBar: View {
    let disk: DiskInfo
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let total = max(Double(disk.total), 1)
            let usedW = w * CGFloat(Double(disk.used) / total)
            let purgeW = w * CGFloat(Double(disk.purgeable) / total)
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.rail)
                HStack(spacing: 0) {
                    Rectangle().fill(Theme.fill(usageColor)).frame(width: max(0, usedW - purgeW))
                    Rectangle().fill(usageColor.opacity(0.35)).frame(width: purgeW)
                }
                .clipShape(Capsule())
                // 已用空间几乎每次采样都差几个字节：按千分之一取整，看得出变化时才过渡（不然每 2 秒白白重画 0.7 秒）
                .animation(Motion.easeSlow, value: Int((Double(disk.used) / total * 1000).rounded()))
            }
        }
        .frame(height: height)
    }

    var usageColor: Color {
        disk.usedFraction > 0.92 ? Theme.danger : Theme.disk
    }
}

struct DiskSummaryCard: View {
    let disk: DiskInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Eyebrow(text: disk.volumeName)
                Spacer()
                Text("\(Int((disk.usedFraction * 100).rounded()))%").font(.geistMono(11)).foregroundStyle(Theme.ink3)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(ByteFormat.string(disk.free)).font(.geist(28, .semibold)).tracking(-0.8)
                    .rollingNumber(Double(disk.free), shown: ByteFormat.string(disk.free))
                Text("可用").font(.geist(13)).foregroundStyle(Theme.ink3)
            }
            DiskUsageBar(disk: disk, height: 6)
            HStack(spacing: 16) {
                legend(color: DiskUsageBar(disk: disk).usageColor, text: L("已用 \(ByteFormat.string(disk.used - disk.purgeable))"))
                if disk.purgeable > 0 {
                    legend(color: DiskUsageBar(disk: disk).usageColor.opacity(0.35), text: L("可清除 \(ByteFormat.string(disk.purgeable))"))
                }
                legend(color: Theme.rail, text: L("总容量 \(ByteFormat.string(disk.total))"))
            }
            .font(.uiCaption)
            .foregroundStyle(Theme.ink3)
        }
        .padding(16)
        .studioCard()
    }

    func legend(color: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
        }
    }
}

// MARK: - 按钮与进度

struct PrimaryButton: View {
    let title: String
    var symbol: String? = nil
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
        }
        .buttonStyle(StudioButtonStyle(kind: .primary))
        .disabled(disabled)
    }
}

/// 大号“开始扫描”：ui-moments 的呼吸球，文字放在中心墨点上
struct HeroScanButton: View {
    let title: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HeroScanLabel(title: title, hover: hover)
        }
        .buttonStyle(HeroPressStyle())
        .onHover { hover = $0 }
        .frame(width: 240, height: 240)
    }
}

/// 扫描按钮的样子：呼吸球 + 文字。呼吸球是图层视图（SwiftUI 的 scaleEffect 对它不起作用），
/// 所以悬停放大、按下缩小都算成一个倍数传给它，文字用同一个倍数
private struct HeroScanLabel: View {
    let title: String
    let hover: Bool
    @Environment(\.heroPressed) private var pressed

    var body: some View {
        let scale: CGFloat = (hover ? 1.03 : 1) * (pressed ? 0.95 : 1)
        ZStack {
            BreathOrb(size: 210, coreRange: 0.9...1, glassCore: true, scale: scale)
            Text(title)
                .font(.geist(20, .semibold))
                // 很亮的主题色上用深色字（奶蛙）
                .foregroundStyle(ThemeAccent.current.prefersDarkText ? Theme.onAccent : .white)
                .shadow(color: Theme.shade(ThemeAccent.current.prefersDarkText ? 0 : 0.25), radius: 2, y: 1)
                .scaleEffect(scale)
                .animation(Motion.spring(0.45), value: scale)
        }
        .opacity(pressed ? 0.85 : 1)
        .animation(pressed ? Motion.press : Motion.release, value: pressed)
        .contentShape(Circle().scale(0.6))
    }
}

private struct HeroPressedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 扫描按钮是否正被按着（HeroPressStyle 传给按钮的内容）
    fileprivate var heroPressed: Bool {
        get { self[HeroPressedKey.self] }
        set { self[HeroPressedKey.self] = newValue }
    }
}

/// 扫描按钮的按压效果：不加底色，只把“按着”告诉内容，由内容自己缩放、变淡
private struct HeroPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.heroPressed, configuration.isPressed)
    }
}

/// 只缩放不加底色的按压效果（45ms 按下，回弹松开）
struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(configuration.isPressed ? Motion.press : Motion.release, value: configuration.isPressed)
    }
}

/// ui-moments Download Ring 的圆环：轨道 + 进度弧。进度弧从尾到头由淡到浓，头部一个小光点，进度越高越亮；
/// 数值变化时整条弧（连同渐变和光点）平滑过渡。没有进度时是转动的短弧。
struct ProgressRing: View {
    var fraction: Double?
    var lineWidth: CGFloat = 10
    var color: Color = Theme.accent
    @State private var spin = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(Theme.rail, lineWidth: lineWidth)
            if let fraction {
                // 数值变化的过渡交给 Core Animation（TickLayers.swift）：圆环常常每次采样都在变，
                // 用 SwiftUI 的动画过渡的话每一帧都要在本进程里重画。截图用的调试渲染走静态的 RingArc
                if TickLayers.drawsStatically {
                    RingArc(fraction: max(0.01, min(1, fraction)), lineWidth: lineWidth, color: color)
                } else {
                    TickRingArc(fraction: fraction, lineWidth: lineWidth, color: color)
                }
            } else {
                RingArc(fraction: 0.24, lineWidth: lineWidth, color: color)
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(.linear(duration: 1).repeatForever(autoreverses: false), value: spin)
                    .onAppear { if !reduceMotion { spin = true } }
            }
        }
    }
}

/// 进度弧本身。实现 Animatable：动画过程中每一帧都按当时的进度重新算渐变范围和光点位置
private struct RingArc: View, Animatable {
    var fraction: Double
    let lineWidth: CGFloat
    let color: Color

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        GeometryReader { g in
            // Circle().stroke 的描边中线就在圆的路径上（半径 = 边长一半），光点也放在这条线上
            let r = min(g.size.width, g.size.height) / 2
            // 圆头会伸出起点一点：渐变从起点前面开始，免得尾巴上出现一个亮头
            let cap = Double(lineWidth / 2 / max(r, 1)) * 180 / .pi + 2
            let sweep = 360 * fraction
            let head = Angle.degrees(sweep - 90)
            ZStack {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(AngularGradient(colors: [color.opacity(0.3), color],
                                            center: .center,
                                            startAngle: .degrees(-cap),
                                            endAngle: .degrees(min(sweep, 360 - cap))),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Circle()
                    .fill(color)
                    .frame(width: lineWidth, height: lineWidth)
                    .shadow(color: color.opacity(0.2 + 0.6 * fraction), radius: lineWidth * 0.8)
                    .position(x: g.size.width / 2 + r * CGFloat(cos(head.radians)),
                              y: g.size.height / 2 + r * CGFloat(sin(head.radians)))
            }
        }
    }
}

struct ScanningView: View {
    let title: String
    let detail: String
    var fraction: Double? = nil
    var bigNumber: String? = nil
    var onCancel: (() -> Void)? = nil
    /// 所在窗口是不是当前（接收键盘的）窗口
    @Environment(\.controlActiveState) private var activeState
    /// 从什么时候开始的：标题旁边显示已经过了多久（等的时候知道它还在动、动了多久）
    @State private var started = Date()

    /// “8s”“1:05”“1:02:03”
    static func elapsedText(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return String(format: "%d:%02d", s / 60, s % 60) }
        return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }

    var body: some View {
        VStack(spacing: 26) {
            ZStack {
                if let fraction {
                    TideProgress(fraction: fraction, size: 168)
                } else {
                    BreathOrb(size: 150)
                }
            }
            .frame(width: 190, height: 190)
            VStack(spacing: 8) {
                if let bigNumber {
                    Text(bigNumber).font(.geist(30, .semibold)).tracking(-0.9).monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(Motion.ease, value: bigNumber)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.geist(15, .semibold))
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(verbatim: Self.elapsedText(context.date.timeIntervalSince(started)))
                            .font(.geistMono(12)).foregroundStyle(Theme.ink3).monospacedDigit()
                    }
                }
                Text(detail).font(.geistMono(11)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: 520)
            }
            if let onCancel {
                // Esc = 停止。只在这个窗口是当前窗口时才算：在菜单栏面板、弹出的表单里按 Esc 是关它们自己，
                // 不能顺带把后面窗口里的扫描 / 清理停了。没有“停止”按钮的地方（onCancel 为空）Esc 什么都不做
                Button("停止", action: onCancel)
                    .keyboardShortcut(activeState == .key ? KeyboardShortcut.cancelAction : nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 模块标题

/// 页面标题：ui-moments 的 hero（大字 620 + 负字距，下方一行 --c-fg-2 说明）
struct ModuleHeader<Trailing: View>: View {
    let section: AppSection
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(section.title).font(.geist(26, .semibold)).tracking(-0.6)
                Text(subtitle ?? section.subtitle).font(.geist(13)).foregroundStyle(Theme.ink3)
                    .lineLimit(1)
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 28)
        .padding(.top, 26)
        .padding(.bottom, 16)
    }
}

extension ModuleHeader where Trailing == EmptyView {
    init(section: AppSection, subtitle: String? = nil) {
        self.init(section: section, subtitle: subtitle) { EmptyView() }
    }
}

/// 底部操作栏：悬浮的玻璃条
struct ActionBar<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: () -> Leading
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            leading()
            Spacer()
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassPanel(cornerRadius: 24)
        .shadow(color: Theme.shade(0.3), radius: 14, y: 6)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .padding(.top, 4)
    }
}

/// 完全磁盘访问权限提示
struct FullDiskAccessBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.hasFullDiskAccess {
            HStack(spacing: 12) {
                SymbolTile(symbol: "lock.shield", size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text("建议开启“完全磁盘访问权限”").font(.geist(13, .semibold))
                    Text("否则邮件、Safari、微信等受保护目录无法扫描，结果会偏少。点“打开系统设置”后，把访达中选中的大肥鱼管家拖进列表并打开开关，再重新打开大肥鱼管家。")
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                Spacer()
                Button("打开系统设置") { Permissions.openFullDiskAccessSettingsAndRevealApp() }
                Button("重新检测") { model.hasFullDiskAccess = Permissions.hasFullDiskAccess() }
            }
            .padding(14)
            .studioCard(cornerRadius: 14)
        }
    }
}

/// 可编辑的文件夹列表
struct FolderListEditor: View {
    @Binding var paths: [String]
    var message = L("选择要扫描的文件夹")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(paths, id: \.self) { p in
                HStack(spacing: 8) {
                    FileIcon(path: p, size: 18)
                    Text(Paths.display(p)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button {
                        paths.removeAll { $0 == p }
                    } label: { Image(systemName: "minus.circle.fill").foregroundStyle(Theme.ink3) }
                        .buttonStyle(.plain)
                        .help("从列表里移除")
                        .accessibilityLabel(L("从列表里移除 \(Paths.display(p))"))
                }
                .font(.uiCallout)
            }
            Button {
                for p in FinderActions.chooseFolders(message: message) where !paths.contains(p) { paths.append(p) }
            } label: { Label("添加文件夹…", systemImage: "plus") }
                .buttonStyle(StudioButtonStyle(kind: .quiet))
        }
    }
}

/// 清空废纸篓（永久删除里面的所有内容），几个结果页共用
enum TrashEmptier {
    static func run() async -> RemovalReport {
        await Task.detached(priority: .userInitiated) {
            Remover().remove(CleanTarget(path: Paths.join(Paths.home, ".Trash"), mode: .contents, allowUnlock: true),
                             method: .permanent, origin: .rule)
        }.value
    }

    /// 把清空的结果并进之前那次清理的报告：全删掉了才去掉“已移到废纸篓”那一块；没删掉的列进失败项目，按钮留着可以再试
    static func merge(_ emptied: RemovalReport, into report: inout RemovalReport) {
        report.freedBytes += emptied.freedBytes
        if emptied.failures.isEmpty && emptied.permissionDenied.isEmpty {
            report.trashedBytes = 0
        } else {
            report.failures += emptied.failures
        }
    }

    /// 确认框里的说明：废纸篓里现在有多少个项目（读不到就不写数目）
    @MainActor static var confirmMessage: String {
        L10n.sentences(SystemCommands.trashCount.map { L("废纸篓里的 \($0) 个项目会被永久删除，") } ?? L("废纸篓里的所有项目会被永久删除，"),
                       L("无法恢复。"))
    }
}

/// 结果页：清理完成（白色墨水圆 + 描线画出的对勾，对应 Download Ring 的完成态）
struct CleanResultView: View {
    let report: RemovalReport
    var onDone: () -> Void
    /// 清空废纸篓（永久删除，包括以前放进去的东西）：点了先确认，执行期间按钮换成进度
    var onEmptyTrash: (() async -> Void)? = nil

    @State private var showFailures = false
    @State private var drawn = false
    @State private var confirmEmptyTrash = false
    @State private var emptyingTrash = false

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle().fill(report.failures.isEmpty ? Theme.ok : Theme.warn).frame(width: 76, height: 76)
                if report.failures.isEmpty {
                    CheckStroke()
                        .trim(from: 0, to: drawn ? 1 : 0)
                        .stroke(Theme.onAccent, style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round))
                        .frame(width: 38, height: 38)
                } else {
                    Image(systemName: "exclamationmark").font(.system(size: 30, weight: .bold)).foregroundStyle(Theme.onAccent)
                }
            }
            .scaleEffect(drawn ? 1 : 0.6)
            .onAppear { withAnimation(Motion.spring(0.55)) { drawn = true } }
            if report.freedBytes > 0 {
                Text("已释放 \(ByteFormat.string(report.freedBytes))")
                    .font(.geist(30, .semibold)).tracking(-0.9)
            } else if report.trashedBytes == 0 {
                Text("清理完成").font(.geist(30, .semibold)).tracking(-0.9)
            }
            if report.trashedBytes > 0 {
                VStack(spacing: 6) {
                    Text("\(ByteFormat.string(report.trashedBytes)) 已移到废纸篓")
                        .font(report.freedBytes > 0 ? .uiTitle3 : .geist(26, .semibold))
                    Text("清空废纸篓后才会真正释放这部分空间").font(.uiCallout).foregroundStyle(Theme.ink3)
                    if onEmptyTrash != nil {
                        if emptyingTrash {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在清空废纸篓…").font(.uiCallout).foregroundStyle(Theme.ink3)
                            }
                            .padding(.top, 4)
                        } else {
                            Button("立即清空废纸篓") { confirmEmptyTrash = true }.padding(.top, 4)
                        }
                    }
                }
            }
            if !report.failures.isEmpty {
                VStack(spacing: 8) {
                    Button(showFailures ? "隐藏未能清理的项目" : "有 \(report.failures.count) 个项目未能清理（查看）") {
                        showFailures.toggle()
                    }
                    .buttonStyle(StudioButtonStyle(kind: .quiet))
                    if showFailures {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(report.failures.prefix(300).enumerated()), id: \.offset) { _, f in
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(Paths.display(f.path)).font(.uiCaption).lineLimit(1).truncationMode(.middle)
                                        Text(f.reason).font(.uiCaption2).foregroundStyle(Theme.ink3)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                        }
                        .frame(maxWidth: 620, maxHeight: 220)
                        .momentCard(cornerRadius: 10)
                    }
                }
            }
            PrimaryButton(title: L("完成"), action: onDone).padding(.top, 6)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
        // 清空废纸篓会连以前放进去的东西一起永久删除，先问一句（和启动器里的“清空废纸篓”一样）
        .confirmationDialog(L("清空废纸篓？"), isPresented: $confirmEmptyTrash, titleVisibility: .visible) {
            Button(L("清空废纸篓"), role: .destructive) {
                guard let onEmptyTrash, !emptyingTrash else { return }
                emptyingTrash = true
                Task {
                    await onEmptyTrash()
                    emptyingTrash = false
                }
            }
        } message: {
            Text(TrashEmptier.confirmMessage)
        }
    }
}

/// 简单的空状态（同一套圆形图标 + 标题 + 灰色说明）
struct EmptyResultView: View {
    let title: String
    let message: String
    var symbol = "checkmark.seal"
    var body: some View {
        VStack(spacing: 14) {
            HeroIcon(symbol: symbol)
            Text(title).font(.geist(17, .semibold))
            Text(message).font(.uiCallout).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Form 分组下方的说明文字（系统默认在多行时会右对齐，这里固定左对齐）
struct FooterNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.uiCaption).foregroundStyle(Theme.ink3)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
