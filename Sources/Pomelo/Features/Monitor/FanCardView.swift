import AppKit
import PomeloCore
import QuartzCore
import SwiftUI

// 风扇：每个风扇一张卡片（现在的转速、最低 / 目标 / 最高、在最低到最高之间的位置、跟着转速转的风扇图标），
// 菜单栏面板和监控页共用。
//
// ── 风扇控制的扩展点 ──────────────────────────────────────────────────────────
// 这里只读不写。调速（模式选择、手动滑杆）由风扇控制那部分接进来，接法：
//   1. 风扇控制的模型实现 FanControlSlot（下面），在根视图上 .environment(\.fanControl, 模型) 挂上去
//      （菜单栏面板 MonitorPopoverHost、主窗口 RootView 各挂一次）。没挂的时候是 nil：只显示读数，
//      模式那一行写“自动 · macOS 按温度调节”。
//   2. modePicker(fans:)：整行宽的模式选择（自动 / 静音 / 均衡 / 强力散热 / 手动）和下面一行说明，
//      放在风扇卡片下面（FanModeRow）。
//   3. accessory(for:)：每张风扇卡片最下面的控件（比如手动模式下的转速滑杆），返回 nil 就不显示。
//      单独用 FanCardView 时也可以直接传 accessory 参数。
//   4. targetRPM(for:)：接管以后的目标转速（卡片上“目标”那个数和条上的空心刻度）；返回 nil 用 SMC 读到的系统目标。
// ─────────────────────────────────────────────────────────────────────────────

/// 风扇控制接到界面上的插槽（见文件开头的说明）
@MainActor
protocol FanControlSlot: AnyObject {
    /// 模式选择器和下面一行说明（整行宽）
    func modePicker(fans: [FanStat]) -> AnyView
    /// 某个风扇卡片最下面的控件；没有就返回 nil
    func accessory(for fan: FanStat) -> AnyView?
    /// 接管后的目标转速；nil 表示用系统的目标（SMC）
    func targetRPM(for fan: FanStat) -> Double?
}

extension FanControlSlot {
    func accessory(for fan: FanStat) -> AnyView? { nil }
    func targetRPM(for fan: FanStat) -> Double? { nil }
}

private struct FanControlKey: EnvironmentKey {
    nonisolated(unsafe) static let defaultValue: (any FanControlSlot)? = nil
}

extension EnvironmentValues {
    /// 风扇控制（没接上时是 nil，只显示读数）
    var fanControl: (any FanControlSlot)? {
        get { self[FanControlKey.self] }
        set { self[FanControlKey.self] = newValue }
    }
}

enum FanNames {
    /// 两个风扇的机型（14、16 英寸 MacBook Pro 等）：0 号在左边、1 号在右边；一个风扇就叫“风扇”
    static func title(_ index: Int, count: Int) -> String {
        if count == 1 { return L("风扇") }
        if count == 2 { return index == 0 ? L("左侧风扇") : L("右侧风扇") }
        return L("风扇 \(index + 1)")
    }
}

/// 一张风扇卡片。mirrored：图标放在右边、文字靠右（两个风扇并排时右边那张，图标都在外侧）
struct FanCardView<Accessory: View>: View {
    let fan: FanStat
    var title: String
    var mirrored = false
    /// 大一号（监控页）
    var large = false
    /// 目标转速（风扇控制接管时给；nil 用 fan.targetRPM）
    var target: Double? = nil
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        let align: HorizontalAlignment = mirrored ? .trailing : .leading
        let goal = target ?? fan.targetRPM
        VStack(alignment: align, spacing: large ? 7 : 6) {
            HStack(spacing: large ? 10 : 8) {
                if mirrored { Spacer(minLength: 0) }
                if !mirrored { FanSpinGlyph(fan: fan, size: large ? 30 : 26) }
                VStack(alignment: align, spacing: 1) {
                    Text(title).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                    NumberUnit(number: "\(Int(fan.rpm.rounded()))", unit: "rpm", size: large ? 24 : 21)
                }
                if mirrored { FanSpinGlyph(fan: fan, size: large ? 30 : 26) }
                if !mirrored { Spacer(minLength: 0) }
            }
            FanLevelBar(fan: fan, target: goal)
                .frame(height: 10)
            Text(limitsText(goal)).font(.uiCaption2).foregroundStyle(Theme.ink3).lineLimit(1).minimumScaleFactor(0.8)
            accessory()
        }
        .frame(maxWidth: .infinity, alignment: mirrored ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }

    /// 最低 1350 · 目标 2300 · 最高 5777（整句一个 key：英文里“最高”要译成 Max，和别处的“最高 53°C”不一样）
    private func limitsText(_ goal: Double?) -> String {
        let lo = Int(fan.minRPM.rounded()), hi = Int(fan.maxRPM.rounded())
        if let goal { return L("最低 \(lo) · 目标 \(Int(goal.rounded())) · 最高 \(hi)") }
        return L("最低 \(lo) · 最高 \(hi)")
    }
}

extension FanCardView where Accessory == EmptyView {
    init(fan: FanStat, title: String, mirrored: Bool = false, large: Bool = false, target: Double? = nil) {
        self.init(fan: fan, title: title, mirrored: mirrored, large: large, target: target) { EmptyView() }
    }
}

/// 一排风扇：两个并排（镜像），一个占满，三个以上两列。风扇控制接上时，每张卡片下面放它给的控件
struct FanRow: View {
    let fans: [FanStat]
    var large = false
    @Environment(\.fanControl) private var control

    var body: some View {
        let columns = fans.count == 1 ? 1 : 2
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: large ? 24 : 18, alignment: .top), count: columns),
                  alignment: .leading, spacing: 12) {
            ForEach(fans) { fan in
                FanCardView(fan: fan, title: FanNames.title(fan.index, count: fans.count),
                            mirrored: columns == 2 && fan.index % 2 == 1, large: large, target: control?.targetRPM(for: fan)) {
                    if let extra = control?.accessory(for: fan) { extra }
                }
            }
        }
    }
}

/// 风扇模式那一行：风扇控制接上时是它的模式选择器，没接上时只说明“自动”
struct FanModeRow: View {
    let fans: [FanStat]
    @Environment(\.fanControl) private var control

    var body: some View {
        if let control {
            control.modePicker(fans: fans)
        } else {
            HStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 10.5)).foregroundStyle(Theme.fan)
                Text("自动 · macOS 按温度调节转速").font(.uiCaption).foregroundStyle(Theme.ink3)
                Spacer(minLength: 0)
            }
            .help(L("风扇由系统管理，大肥鱼管家只读转速，不改任何设置"))
        }
    }
}

/// 大号数字 + 小号单位（“2340 rpm”“46 W”）：数字是等宽的，变了直接换（不做滚动动画：每次采样都在变）
struct NumberUnit: View {
    let number: String
    let unit: String
    var size: CGFloat = 20
    var color: Color = Theme.ink

    var body: some View {
        (Text(verbatim: number).font(.geist(size, .semibold)).foregroundColor(color)
            + Text(verbatim: unit.isEmpty ? "" : " " + unit).font(.geist(max(9.5, size * 0.5))).foregroundColor(Theme.ink3))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

/// 转速条：胶囊轨道，从最低转速填到现在的转速，头上一道刻度；系统（或风扇控制）的目标和现在差得多时，目标处画一道淡的刻度
struct FanLevelBar: View {
    let fan: FanStat
    var target: Double?

    var body: some View {
        Canvas { ctx, size in
            let h: CGFloat = 4, y = (size.height - h) / 2
            let track = Path(roundedRect: CGRect(x: 0, y: y, width: size.width, height: h), cornerRadius: h / 2)
            ctx.fill(track, with: .color(Theme.rail))
            let level = CGFloat(fan.level)
            if level > 0 {
                let w = max(h, size.width * level)
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: y, width: w, height: h), cornerRadius: h / 2),
                         with: .linearGradient(Gradient(colors: [Theme.fan.opacity(0.45), Theme.fan]),
                                               startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: w, y: 0)))
            }
            if let target, fan.maxRPM > fan.minRPM, abs(target - fan.rpm) > (fan.maxRPM - fan.minRPM) * 0.03 {
                let tx = size.width * CGFloat(max(0, min(1, (target - fan.minRPM) / (fan.maxRPM - fan.minRPM))))
                ctx.stroke(Path { $0.move(to: CGPoint(x: tx, y: 1)); $0.addLine(to: CGPoint(x: tx, y: size.height - 1)) },
                           with: .color(Theme.ink3), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 1.5]))
            }
            let x = min(size.width - 1, max(1, size.width * level))
            ctx.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: size.height)) },
                       with: .color(Theme.ink), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - 转动的风扇图标

/// 跟着实测转速转的风扇图标。转动是 Core Animation 的旋转（系统渲染进程去转，App 自己一帧都不算）；
/// 转速只在变化超过一成时才改一次动画速度。窗口不在屏幕上、开了“减弱动态效果”、风扇停着时不转。
/// 真实的风扇每秒转几十圈，画出来看不清：按转速在最低到最高之间的位置，映射成每秒 0.35～2 圈
struct FanSpinGlyph: View {
    let fan: FanStat
    var size: CGFloat = 26
    @Environment(\.windowOnScreen) private var onScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    /// 每秒转几圈（0 = 停着）
    static func turnsPerSecond(_ fan: FanStat) -> Double {
        guard fan.rpm > 1 else { return 0 }
        let level = fan.maxRPM > fan.minRPM ? fan.level : min(1, fan.rpm / 6000)
        return 0.35 + 1.65 * level
    }

    var body: some View {
        ZStack {
            Circle().fill(Theme.fan.opacity(0.13))
            Circle().strokeBorder(Theme.fan.opacity(0.28), lineWidth: 1)
            if TickLayers.drawsStatically {
                Image(systemName: "fanblades.fill").font(.system(size: size * 0.56, weight: .medium)).foregroundStyle(Theme.fan)
            } else {
                FanSpinLayer(speed: Self.turnsPerSecond(fan), active: onScreen && !reduceMotion, color: NSColor(Theme.fan),
                             glyphSize: size * 0.56, dark: scheme == .dark)
                    .frame(width: size * 0.8, height: size * 0.8)
            }
        }
        .frame(width: size, height: size)
        .help(fan.rpm > 1 ? L("转速 \(Int(fan.rpm.rounded())) RPM（图标的快慢按转速在最低到最高之间的位置画）") : L("风扇停着"))
    }
}

private struct FanSpinLayer: NSViewRepresentable {
    var speed: Double
    var active: Bool
    var color: NSColor
    var glyphSize: CGFloat
    var dark: Bool

    func makeNSView(context: Context) -> FanSpinView { FanSpinView() }

    func updateNSView(_ v: FanSpinView, context: Context) {
        v.configure(color: color, glyphSize: glyphSize, dark: dark)
        v.setSpeed(active ? speed : 0)
    }
}

final class FanSpinView: NSView {
    private let blades = CALayer()
    private var speed: Double = -1
    private var color = NSColor.clear
    private var glyphSize: CGFloat = 0
    private var dark = true
    private var laidOutSize = CGSize.zero

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        blades.contentsGravity = .resizeAspect
        layer?.addSublayer(blades)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(color: NSColor, glyphSize: CGFloat, dark: Bool) {
        guard color != self.color || glyphSize != self.glyphSize || dark != self.dark else { return }
        self.color = color
        self.glyphSize = glyphSize
        self.dark = dark
        drawGlyph()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        drawGlyph()
    }

    /// 把 SF Symbol 画成一张位图放进图层（图层自己转，内容不用重画）
    private func drawGlyph() {
        guard glyphSize > 0,
              let symbol = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: glyphSize, weight: .medium)) else { return }
        let resolved = TickLayers.resolve(color, in: self)
        let size = symbol.size
        let image = NSImage(size: size, flipped: false) { rect in
            symbol.draw(in: rect)
            NSColor(cgColor: resolved)?.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        let scale = window?.backingScaleFactor ?? 2
        TickLayers.withoutActions {
            blades.contents = image.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: AffineTransform(scale: scale)])
            blades.contentsScale = scale
        }
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        TickLayers.withoutActions {
            blades.bounds = CGRect(origin: .zero, size: bounds.size)
            blades.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        restart()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 图层离开窗口时动画会被系统拿掉，回来后重新加上
        if window != nil {
            drawGlyph()
            restart()
        }
    }

    /// 改转速：变化不到一成就不动（转速每次采样都在小幅抖动，不值得每次都改）
    func setSpeed(_ value: Double) {
        let old = speed
        if old >= 0, (value == 0) == (old == 0), value == 0 || abs(value - old) / max(old, 0.01) < 0.1 { return }
        speed = value
        guard blades.animation(forKey: "spin") != nil, value > 0, old > 0 else {
            restart()
            return
        }
        // 已经在转：从现在的角度接着转，只换快慢（不重新加动画，免得跳一下）
        let now = CACurrentMediaTime()
        let local = blades.convertTime(now, from: nil)
        blades.beginTime = now
        blades.timeOffset = local
        blades.speed = Float(value)
    }

    private func restart() {
        blades.removeAnimation(forKey: "spin")
        blades.speed = 1
        blades.timeOffset = 0
        blades.beginTime = 0
        guard speed > 0, window != nil, bounds.width > 0 else { return }
        let a = CABasicAnimation(keyPath: "transform.rotation.z")
        a.fromValue = 0
        // 视图是翻转的：角度增大看起来是顺时针
        a.toValue = Double.pi * 2
        a.duration = 1
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        blades.add(a, forKey: "spin")
        let now = CACurrentMediaTime()
        blades.beginTime = now
        blades.timeOffset = 0
        blades.speed = Float(speed)
    }
}
