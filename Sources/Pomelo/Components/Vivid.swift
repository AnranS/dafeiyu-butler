import AppKit
import DafeiyuWidgetUI
import PomeloCore
import QuartzCore
import SwiftUI

// 让界面“活”起来的几样效果，跟着当前形象主题（ThemeSkin）的配色走，不另起一套风格：
//   · AmbientLayer     背景氛围（窗口和菜单栏面板的底）：大肥鱼是深海（DeepSeaLayer），奶蛙是奶节氛围（NaijieLayer，Naiwa.swift）
//   · MascotView       会动的头像：平时轻轻浮动，扫描 / 清理时干饭，CPU 很烫时冒汗，清理完庆祝一下
//   · rollingNumber    数字变化时逐位滚动
//   · Theme.fill       进度条、圆环用的同色渐变
// 持续动画在打开“减弱动态效果”时一律静止；背景动画交给 Core Animation（在系统渲染进程里跑），并把帧率压到 15fps 左右。

// MARK: - 数字滚动

extension View {
    /// 数字变化时逐位滚动（“减弱动态效果”时直接跳变）。
    /// 只给**不常变**的数字用（磁盘可用空间、清理结果、累计用量）：滚动的那 0.7 秒里，文字每一帧都要在本进程里重新栅格化
    /// （带模糊的逐位过渡），每 2 秒跳一次的实时读数（网速、CPU 占用）套上它，面板开着就是十几个百分点的 CPU。
    /// - Parameter shown: 屏幕上实际显示的那串字。给了它就只在这串字变了的时候才滚——底下的数值每次采样都在变
    ///   （可用空间差几 KB）、显示出来却还是同一个 “182.3 GB” 时，不白起一轮动画
    func rollingNumber(_ value: Double, shown: String? = nil) -> some View { modifier(RollingNumber(value: value, shown: shown)) }
}

private struct RollingNumber: ViewModifier {
    let value: Double
    let shown: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let shown {
            content
                .contentTransition(reduceMotion ? .identity : .numericText(value: value))
                .animation(reduceMotion ? nil : Motion.easeSlow, value: shown)
        } else {
            content
                .contentTransition(reduceMotion ? .identity : .numericText(value: value))
                .animation(reduceMotion ? nil : Motion.easeSlow, value: value)
        }
    }
}

// MARK: - 字重

extension View {
    /// 字重跟着 value 变的文字 / 图标（选中的那一项加粗）：变的那一下不做过渡，直接换。
    ///
    /// 字重放在动画里变，SwiftUI 会去插值字形的轮廓，这种过渡它交给 GPU（RenderBox）来画：每次都要临时申请
    /// 300 MB 左右的显存池、一秒多以后才还回去——侧边栏每换一页、分段控件每点一下，内存占用就冲高一次。
    /// 颜色、底色的渐变不受影响（它们不走这条路），所以只把“变粗”这一下从动画里拿出来
    func snapsFontWeight<V: Equatable>(on value: V) -> some View { animation(nil, value: value) }
}

// MARK: - 渐变

extension Theme {
    /// 进度条：同一个颜色从淡到浓（尾部淡、头部亮）
    static func fill(_ color: Color, axis: Axis = .horizontal) -> LinearGradient {
        LinearGradient(colors: [color.opacity(0.55), color],
                       startPoint: axis == .horizontal ? .leading : .bottom,
                       endPoint: axis == .horizontal ? .trailing : .top)
    }
}

// MARK: - 背景氛围

/// 当前形象主题的背景氛围：大肥鱼是深海，奶蛙是奶节氛围
struct AmbientLayer: View {
    var dark: Bool
    var animated: Bool

    var body: some View {
        switch ThemeSkin.current {
        case .dafeiyu: DeepSeaLayer(dark: dark, animated: animated)
        case .naiwa: NaijieLayer(dark: dark, animated: animated)
        }
    }
}

/// 按深浅外观把动态颜色取成具体的 CGColor（Core Animation 图层不认动态颜色）
@MainActor func resolvedColors(_ colors: [Color], dark: Bool) -> [CGColor] {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
    var out: [CGColor] = []
    appearance.performAsCurrentDrawingAppearance {
        out = colors.map { NSColor($0).cgColor }
    }
    return out
}

/// 两种背景共用的光晕：几团径向渐变，沿小圈慢慢漂移、轻微呼吸，每团的周期都不一样
enum AmbientGlow {
    typealias Spec = (x: CGFloat, y: CGFloat, size: CGFloat, strength: CGFloat)

    static func layout(_ layers: [CAGradientLayer], specs: [Spec], colors: [CGColor], alpha: CGFloat,
                       animated: Bool, in bounds: CGSize) {
        let w = bounds.width, h = bounds.height
        for (i, g) in layers.enumerated() {
            let s = specs[i]
            let size = max(w, h) * s.size
            let color = colors[min(i, colors.count - 1)]
            g.colors = [color.copy(alpha: alpha * s.strength) ?? color, color.copy(alpha: 0) ?? color]
            g.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            // 图层坐标原点在左下，所以 y 要翻过来
            g.position = CGPoint(x: w * s.x, y: h * (1 - s.y))
            g.removeAllAnimations()
            guard animated else { continue }
            let ax = w * 0.06, ay = h * 0.05
            let p = g.position
            let drift = CAKeyframeAnimation(keyPath: "position")
            drift.values = [p, CGPoint(x: p.x + ax, y: p.y - ay * 0.6), CGPoint(x: p.x + ax * 0.3, y: p.y + ay),
                            CGPoint(x: p.x - ax, y: p.y + ay * 0.2), p].map { NSValue(point: $0) }
            drift.calculationMode = .cubic
            drift.duration = 26 + Double(i) * 7
            drift.repeatCount = .infinity
            g.add(slowAnimation(drift), forKey: "drift")
            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.fromValue = 0.92
            breathe.toValue = 1.08
            breathe.duration = 15 + Double(i) * 4
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            g.add(slowAnimation(breathe), forKey: "breathe")
        }
    }

    static func makeLayers(_ n: Int, in root: CALayer) -> [CAGradientLayer] {
        (0..<n).map { _ in
            let g = CAGradientLayer()
            g.type = .radial
            g.startPoint = CGPoint(x: 0.5, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 1)
            root.addSublayer(g)
            return g
        }
    }
}

/// 慢动作不需要 60 / 120fps：压低帧率，省电
func slowAnimation<A: CAAnimation>(_ a: A, maxFPS: Float = 15) -> A {
    a.preferredFrameRateRange = CAFrameRateRange(minimum: 8, maximum: maxFPS, preferred: maxFPS)
    a.isRemovedOnCompletion = false
    return a
}

// MARK: - 深海（大肥鱼）

/// 深海氛围，从下往上叠：
///   五团很大、很柔的光沿各自的慢轨道流动、呼吸，叠在一起颜色互相晕开（像 mesh gradient 的“极光”）；
///   上浅下深的景深；水面透下来的焦散光纹（两层错开漂移，像水面在晃）；几道斜照下来、轻轻摆动的光束；
///   远近两层慢慢下沉的“海雪”光点；几个上浮的气泡；最上面一层细颗粒压住渐变的色带。
/// 全部是 Core Animation 图层和低帧率的图层动画（在系统的渲染进程里合成，本进程不逐帧画、也不占显存），
/// 窗口看不见、或者“减弱动态效果”时都停下来。
struct DeepSeaLayer: NSViewRepresentable {
    var dark: Bool
    var animated: Bool

    func makeNSView(context: Context) -> DeepSeaView { DeepSeaView() }

    func updateNSView(_ v: DeepSeaView, context: Context) {
        let glows = resolvedColors(ThemeSkin.dafeiyu.glows, dark: dark)
        v.configure(.init(glows: glows, ray: CGColor(gray: 1, alpha: 1), dark: dark, animated: animated))
    }
}

final class DeepSeaView: NSView {
    struct Config: Equatable {
        var glows: [CGColor]
        var ray: CGColor
        var dark: Bool
        var animated: Bool
    }

    /// 极光：中心（相对位置，左上为原点）、大小（相对长边）、用哪个颜色（0 主题色 1 雾蓝 2 海藻 3 深靛 4 亮青）、强度、
    /// 轨道的横纵幅度、绕一圈多久、起始相位
    private static let auroraSpecs: [(x: CGFloat, y: CGFloat, size: CGFloat, color: Int, strength: CGFloat,
                                      rx: CGFloat, ry: CGFloat, period: Double, phase: Double)] = [
        (0.32, 0.02, 0.62, 0, 1.0, 0.07, 0.05, 74, 0.0),
        (0.92, 0.24, 0.55, 1, 0.8, 0.05, 0.08, 88, 0.3),
        (0.62, 1.04, 0.66, 2, 0.9, 0.09, 0.04, 97, 0.6),
        (0.04, 0.72, 0.50, 3, 0.75, 0.05, 0.07, 112, 0.15),
        (0.55, 0.42, 0.38, 4, 0.32, 0.13, 0.09, 63, 0.45),
    ]
    /// 光束：从顶部哪里照下来、宽度、倾斜角度
    private static let raySpecs: [(x: CGFloat, width: CGFloat, angle: CGFloat)] = [
        (0.14, 0.20, 0.36), (0.38, 0.12, 0.33), (0.64, 0.24, 0.30),
    ]
    /// 焦散光纹的两层：种子、一格多大（点）、漂移方向（整格）、走一格要多久
    private static let causticSpecs: [(seed: UInt64, side: CGFloat, dx: CGFloat, dy: CGFloat, duration: Double)] = [
        (0xCA05_71C1, 300, 1, 0, 80), (0xCA05_71C2, 390, -1, -1, 110),
    ]
    /// 海雪：远处的小而淡、慢；近处的大一点、亮一点、快一点。用固定种子生成，每次打开都一样
    private static let snowSpecs: [(x: CGFloat, d: CGFloat, alpha: Float, duration: Double, phase: Double, sway: CGFloat, drift: CGFloat)] = {
        var rng = SplitMix(0x5EA5_1CE5)
        func r(_ a: Double, _ b: Double) -> Double { a + (b - a) * rng.unit() }
        let far = (0..<9).map { _ in
            (x: CGFloat(r(0.02, 0.98)), d: CGFloat(r(1.1, 1.8)), alpha: Float(r(0.22, 0.36)), duration: r(60, 95),
             phase: r(0, 1), sway: CGFloat(r(6, 14)), drift: CGFloat(r(-30, 30)))
        }
        let near = (0..<4).map { _ in
            (x: CGFloat(r(0.05, 0.95)), d: CGFloat(r(2.2, 3.0)), alpha: Float(r(0.30, 0.42)), duration: r(38, 55),
             phase: r(0, 1), sway: CGFloat(r(10, 22)), drift: CGFloat(r(-45, 45)))
        }
        return far + near
    }()
    /// 气泡：横向位置、直径、上浮时长（固定的值，每次打开都一样，不会忽多忽少）
    private static let bubbleSpecs: [(x: CGFloat, d: CGFloat, duration: Double, phase: Double)] = [
        (0.12, 5, 17, 0.1), (0.46, 7, 15, 0.8), (0.78, 6, 23, 0.65), (0.90, 3, 18, 0.95), (0.35, 4.5, 25, 0.2),
    ]

    private let auroraLayers = DeepSeaView.auroraSpecs.map { _ -> CAGradientLayer in
        let g = CAGradientLayer()
        g.type = .radial
        g.startPoint = CGPoint(x: 0.5, y: 0.5)
        g.endPoint = CGPoint(x: 1, y: 1)
        return g
    }
    private let depthLayer = CAGradientLayer()
    private let causticGroup = CALayer()
    private let causticMask = CAGradientLayer()
    private let causticLayers = DeepSeaView.causticSpecs.map { _ in TiledLayer() }
    private let rayLayers = DeepSeaView.raySpecs.map { _ in CAGradientLayer() }
    private let snowLayers = DeepSeaView.snowSpecs.map { _ in CALayer() }
    private let bubbleLayers = DeepSeaView.bubbleSpecs.map { _ in CALayer() }
    private let grainLayer = TiledLayer()
    private var config: Config?
    private var laidOutSize: CGSize = .zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        for g in auroraLayers { root.addSublayer(g) }
        root.addSublayer(depthLayer)
        // 焦散光纹只在上半部分，越往下越淡（用渐变当遮罩）
        causticGroup.mask = causticMask
        for c in causticLayers { causticGroup.addSublayer(c) }
        root.addSublayer(causticGroup)
        for r in rayLayers {
            r.anchorPoint = CGPoint(x: 0.5, y: 1)
            // 光束两侧柔和地淡出，不是硬边的斜条
            let soft = CAGradientLayer()
            soft.startPoint = CGPoint(x: 0, y: 0.5)
            soft.endPoint = CGPoint(x: 1, y: 0.5)
            soft.colors = [CGColor(gray: 1, alpha: 0), CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)]
            r.mask = soft
            root.addSublayer(r)
        }
        for s in snowLayers { root.addSublayer(s) }
        for b in bubbleLayers { root.addSublayer(b) }
        root.addSublayer(grainLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 纯装饰，不接收点击
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ c: Config) {
        guard c != config else { return }
        config = c
        rebuild()
    }

    override func layout() {
        super.layout()
        if abs(bounds.width - laidOutSize.width) > 0.5 || abs(bounds.height - laidOutSize.height) > 0.5 { rebuild() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        layer?.contentsScale = scale
        layer?.sublayers?.forEach { $0.contentsScale = scale }
    }

    private func rebuild() {
        guard let c = config, bounds.width > 1, bounds.height > 1 else { return }
        laidOutSize = bounds.size
        let w = bounds.width, h = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutAurora(c, w: w, h: h)
        layoutDepth(c, w: w, h: h)
        layoutCaustics(c, w: w, h: h)
        layoutRays(c, w: w, h: h)
        layoutSnow(c, w: w, h: h)
        layoutBubbles(c, w: w, h: h)
        layoutGrain(c)
        CATransaction.commit()
    }

    // MARK: 极光

    /// 主题色本身偏浅，直接拿来当光会发灰（像烟）：提一点饱和度；第 3、4 个颜色由主题色、雾蓝调出来
    private static func auroraColors(_ c: Config) -> [CGColor] {
        func tuned(_ color: CGColor?, sat: CGFloat, bright: CGFloat) -> CGColor {
            guard let color, let ns = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return CGColor(gray: 1, alpha: 1) }
            return NSColor(hue: ns.hueComponent, saturation: min(1, ns.saturationComponent * sat),
                           brightness: min(1, ns.brightnessComponent * bright), alpha: 1).cgColor
        }
        let g = c.glows
        let accent = g.first, mist = g.count > 1 ? g[1] : g.first, weed = g.count > 2 ? g[2] : g.first
        return [tuned(accent, sat: 1.25, bright: 1), tuned(mist, sat: 1.35, bright: 1), tuned(weed, sat: 1.25, bright: 1),
                tuned(accent, sat: 1.5, bright: 0.72), tuned(mist, sat: 1.6, bright: 1.05)]
    }

    /// 五团光各走各的慢轨道（李萨如曲线，首尾相接）、各自呼吸，周期都不一样，所以颜色的交叠一直在变、不会重复
    private func layoutAurora(_ c: Config, w: CGFloat, h: CGFloat) {
        let colors = Self.auroraColors(c)
        let base: CGFloat = c.dark ? 0.26 : 0.17
        for (i, g) in auroraLayers.enumerated() {
            let s = Self.auroraSpecs[i]
            let color = colors[s.color]
            let a = base * s.strength
            // 接近高斯的衰减：中心实、边缘拖得很长，几团叠在一起才不会有“圆片”的边
            g.colors = [color.copy(alpha: a) ?? color, color.copy(alpha: a * 0.55) ?? color,
                        color.copy(alpha: a * 0.18) ?? color, color.copy(alpha: 0) ?? color]
            g.locations = [0, 0.35, 0.65, 1]
            let size = max(w, h) * s.size
            g.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            let center = CGPoint(x: w * s.x, y: h * (1 - s.y))
            g.position = center
            g.removeAllAnimations()
            guard c.animated else { continue }
            let path = CAKeyframeAnimation(keyPath: "position")
            let steps = 8
            path.values = (0...steps).map { k -> NSValue in
                let t = Double(k) / Double(steps) * 2 * .pi + s.phase * 2 * .pi
                return NSValue(point: CGPoint(x: center.x + w * s.rx * CGFloat(sin(t)),
                                              y: center.y - h * s.ry * CGFloat(sin(2 * t + 0.7))))
            }
            path.calculationMode = .cubic
            path.duration = s.period
            path.repeatCount = .infinity
            g.add(slowAnimation(path), forKey: "flow")
            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.fromValue = 0.88
            breathe.toValue = 1.12
            breathe.duration = 26 + Double(i) * 5
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.beginTime = CACurrentMediaTime() - s.phase * 20
            g.add(slowAnimation(breathe), forKey: "breathe")
            let glow = CABasicAnimation(keyPath: "opacity")
            glow.fromValue = 0.72
            glow.toValue = 1
            glow.duration = 31 + Double(i) * 6
            glow.autoreverses = true
            glow.repeatCount = .infinity
            glow.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            glow.beginTime = CACurrentMediaTime() - s.phase * 30
            g.add(slowAnimation(glow), forKey: "glow")
        }
    }

    // MARK: 景深、焦散、光束

    /// 景深：上面靠近水面，透一点亮；下面更深更暗，四角压一点。静止
    private func layoutDepth(_ c: Config, w: CGFloat, h: CGFloat) {
        depthLayer.frame = CGRect(x: 0, y: 0, width: w, height: h)
        depthLayer.startPoint = CGPoint(x: 0.5, y: 1)
        depthLayer.endPoint = CGPoint(x: 0.5, y: 0)
        let surface = c.glows.count > 1 ? c.glows[1] : c.ray
        if c.dark {
            depthLayer.colors = [surface.copy(alpha: 0.08) ?? surface, surface.copy(alpha: 0) ?? surface,
                                 CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.28)]
        } else {
            let deep = c.glows.first ?? surface
            depthLayer.colors = [CGColor(gray: 1, alpha: 0.30), CGColor(gray: 1, alpha: 0),
                                 deep.copy(alpha: 0) ?? deep, deep.copy(alpha: 0.09) ?? deep]
        }
        depthLayer.locations = [0, 0.38, 0.6, 1]
    }

    /// 焦散光纹：两层不同大小的光纹往不同方向慢慢漂，叠在一起不停地变，像水面透下来的晃动的光
    private func layoutCaustics(_ c: Config, w: CGFloat, h: CGFloat) {
        let top = h * 0.40
        causticGroup.frame = CGRect(x: 0, y: top, width: w, height: h - top)
        causticMask.frame = causticGroup.bounds
        causticMask.startPoint = CGPoint(x: 0.5, y: 1)
        causticMask.endPoint = CGPoint(x: 0.5, y: 0)
        causticMask.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0.35), CGColor(gray: 0, alpha: 0)]
        causticMask.locations = [0, 0.4, 1]
        // 深色下是白色的光；浅色背景上白色看不见，用主题色
        let tone = (c.dark ? c.ray : (c.glows.first ?? c.ray)).converted(to: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                                          intent: .defaultIntent, options: nil)
        let comps = tone?.components ?? [1, 1, 1, 1]
        let rgb = (comps[0], comps.count > 2 ? comps[1] : comps[0], comps.count > 2 ? comps[2] : comps[0])
        for (i, layer) in causticLayers.enumerated() {
            let spec = Self.causticSpecs[i]
            layer.frame = causticGroup.bounds
            // 光纹要“感觉得到、注意不到”：标题文字压在上面也不花
            layer.opacity = c.dark ? (i == 0 ? 0.055 : 0.04) : (i == 0 ? 0.065 : 0.045)
            layer.stop()
            let key = "caustic-\(spec.seed)-\(Int(rgb.0 * 255))-\(Int(rgb.1 * 255))-\(Int(rgb.2 * 255))"
            // 纹理按一格的 3/4 生成、放大显示：光纹本来就是柔的，看不出差别，生成快将近一倍
            let px = Int(spec.side * 0.75)
            let animated = c.animated
            SeaTextures.load(key, make: { SeaTextures.caustic(pixels: px, seed: spec.seed, rgb: rgb) }) { [weak layer] img in
                guard let layer else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.layout(side: spec.side, image: img)
                if animated { layer.drift(dx: spec.dx, dy: spec.dy, duration: spec.duration) }
                CATransaction.commit()
            }
        }
    }

    /// 光束：从顶部斜照下来，越往下越淡，亮度缓慢起伏、跟着水面轻轻摆
    private func layoutRays(_ c: Config, w: CGFloat, h: CGFloat) {
        for (i, r) in rayLayers.enumerated() {
            let s = Self.raySpecs[i]
            let alpha: CGFloat = c.dark ? 0.07 : 0.5
            r.colors = [c.ray.copy(alpha: alpha) ?? c.ray, c.ray.copy(alpha: alpha * 0.35) ?? c.ray, c.ray.copy(alpha: 0) ?? c.ray]
            r.locations = [0, 0.45, 1]
            r.startPoint = CGPoint(x: 0.5, y: 1)
            r.endPoint = CGPoint(x: 0.5, y: 0)
            r.bounds = CGRect(x: 0, y: 0, width: w * s.width, height: h * 1.05)
            r.mask?.frame = r.bounds
            // 斜过来以后上沿的角会往下掉：起点放得比顶边高一些，免得露出硬边
            r.position = CGPoint(x: w * s.x, y: h + w * s.width * sin(s.angle) / 2 + 6)
            r.setAffineTransform(CGAffineTransform(rotationAngle: s.angle))
            r.opacity = 1
            r.removeAllAnimations()
            guard c.animated else { continue }
            let shimmer = CABasicAnimation(keyPath: "opacity")
            shimmer.fromValue = 0.35
            shimmer.toValue = 1
            shimmer.duration = 9 + Double(i) * 3
            shimmer.autoreverses = true
            shimmer.repeatCount = .infinity
            shimmer.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            shimmer.beginTime = CACurrentMediaTime() - Double(i) * 4
            r.add(slowAnimation(shimmer), forKey: "shimmer")
            let sway = CABasicAnimation(keyPath: "transform.rotation.z")
            sway.fromValue = s.angle - 0.025
            sway.toValue = s.angle + 0.025
            sway.duration = 17 + Double(i) * 5
            sway.autoreverses = true
            sway.repeatCount = .infinity
            sway.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sway.beginTime = CACurrentMediaTime() - Double(i) * 6
            r.add(slowAnimation(sway), forKey: "sway")
        }
    }

    // MARK: 海雪、气泡、颗粒

    /// 海雪：一颗颗小光点从上面慢慢沉下去，边走边左右飘
    private func layoutSnow(_ c: Config, w: CGFloat, h: CGFloat) {
        let tone = c.dark ? c.ray : (c.glows.first ?? c.ray)
        for (i, layer) in snowLayers.enumerated() {
            let s = Self.snowSpecs[i]
            layer.bounds = CGRect(x: 0, y: 0, width: s.d, height: s.d)
            layer.cornerRadius = s.d / 2
            layer.backgroundColor = tone.copy(alpha: 1)
            layer.removeAllAnimations()
            let x = w * s.x
            // 不动的时候（减弱动态效果）就停在半路上
            layer.position = CGPoint(x: x + s.drift * CGFloat(s.phase), y: h * CGFloat(1 - s.phase))
            layer.opacity = s.alpha * (c.dark ? 1 : 0.8)
            guard c.animated else { continue }
            let path = CAKeyframeAnimation(keyPath: "position")
            path.values = [CGPoint(x: x, y: h + 8), CGPoint(x: x + s.sway + s.drift * 0.33, y: h * 0.66),
                           CGPoint(x: x - s.sway + s.drift * 0.66, y: h * 0.33), CGPoint(x: x + s.drift, y: -8)]
                .map { NSValue(point: $0) }
            path.calculationMode = .cubic
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, layer.opacity, layer.opacity, 0]
            fade.keyTimes = [0, 0.1, 0.86, 1]
            let group = CAAnimationGroup()
            group.animations = [path, fade]
            group.duration = s.duration
            group.repeatCount = .infinity
            group.beginTime = CACurrentMediaTime() - s.duration * s.phase
            layer.add(slowAnimation(group, maxFPS: 20), forKey: "sink")
        }
    }

    /// 气泡：从底部慢慢浮上去，边走边轻轻左右摆，靠近顶部时消失
    private func layoutBubbles(_ c: Config, w: CGFloat, h: CGFloat) {
        for (i, b) in bubbleLayers.enumerated() {
            let s = Self.bubbleSpecs[i]
            b.bounds = CGRect(x: 0, y: 0, width: s.d, height: s.d)
            b.cornerRadius = s.d / 2
            b.borderWidth = 0.8
            // 深色下是白色气泡；浅色背景上白色看不见，改用主题色
            let tone = c.dark ? c.ray : (c.glows.first ?? c.ray)
            b.borderColor = tone.copy(alpha: c.dark ? 0.32 : 0.35)
            b.backgroundColor = tone.copy(alpha: 0.06)
            b.position = CGPoint(x: w * s.x, y: -10)
            b.removeAllAnimations()
            b.isHidden = !c.animated
            guard c.animated else { continue }
            let x = w * s.x
            let rise = CAKeyframeAnimation(keyPath: "position")
            rise.values = [CGPoint(x: x, y: -10), CGPoint(x: x + 6, y: h * 0.3), CGPoint(x: x - 5, y: h * 0.62),
                           CGPoint(x: x + 3, y: h + 10)].map { NSValue(point: $0) }
            rise.calculationMode = .cubic
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.12, 0.75, 1]
            let group = CAAnimationGroup()
            group.animations = [rise, fade]
            group.duration = s.duration
            group.repeatCount = .infinity
            group.beginTime = CACurrentMediaTime() - s.duration * s.phase   // 一打开就有几个在半路上
            b.add(slowAnimation(group, maxFPS: 24), forKey: "rise")
        }
    }

    /// 细颗粒：静止的。一个颗粒一个点（Retina 上一个颗粒占 2×2 个像素，不会细到看不见）
    private func layoutGrain(_ c: Config) {
        grainLayer.frame = bounds
        grainLayer.opacity = c.dark ? 0.05 : 0.035
        SeaTextures.load("grain", make: { SeaTextures.grain(pixels: 128, seed: 0x6EA1) }) { [weak self] img in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.grainLayer.layout(side: 128, image: img)
            CATransaction.commit()
        }
    }
}

// MARK: - 会动的头像

/// 当前形象主题的头像：
///   · 大肥鱼：平时在水里轻轻浮动；扫描 / 清理时换成干饭图“嚼嚼嚼”；CPU 很烫时冒汗；清理完冒一串气泡
///   · 奶蛙：平时是托腮思考的基础版、轻轻浮动；扫描 / 清理时捧腹大笑、笑得直抖；CPU 很烫时切换“愤怒模式”（变红、跺脚）；
///     清理完冒一串爱心
/// 每当有一次新的清理记录（任何模块）就庆祝一下。
struct MascotView: View {
    enum Mood: Equatable { case idle, eating, hot }

    var size: CGFloat = 26
    var mood: Mood = .idle
    /// 变化时庆祝一下（传最新一条清理记录的 id）
    var celebrate: UUID? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let skin = ThemeSkin.current
        // 浮动、干饭这些循环动作交给 Core Animation（见 LayerLoop）：SwiftUI 自己做的话，窗口开着就一直占 CPU。
        // “减弱动态效果”时、窗口不在屏幕上时 LayerLoop 自己会停
        LayerLoop(motions(skin), width: size, height: size) { art(skin) }
            .frame(width: size, height: size)
            .allowsHitTesting(false)
            .overlay(alignment: .topTrailing) {
                if mood == .hot && !reduceMotion && skin == .dafeiyu {
                    // 汗珠往下滑、变淡，然后瞬间回到起点再来一次
                    let drop = size * 0.3
                    LayerLoop([.drip(from: -size * 0.02, to: size * 0.32, duration: 1.1)], width: drop * 1.4, height: drop * 1.4) {
                        Image(systemName: "drop.fill")
                            .font(.system(size: drop))
                            .foregroundStyle(Theme.mist)
                    }
                    .frame(width: drop * 1.4, height: drop * 1.4)
                    .offset(x: size * 0.08 + drop * 0.2, y: -drop * 0.2)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .top) {
                CelebrationBurst(size: size, trigger: celebrate, enabled: !reduceMotion, hearts: skin == .naiwa)
            }
            // 头像本身不接收点击，说明文字挂在一块透明的面上
            .overlay { Color.clear.contentShape(Rectangle()).help(help(skin)) }
    }

    private func help(_ skin: ThemeSkin) -> String {
        switch (skin, mood) {
        case (.dafeiyu, .eating): return L("大肥鱼正在干饭（扫描 / 清理中）")
        case (.dafeiyu, .hot): return L("大肥鱼热得冒汗：CPU 温度或占用很高")
        case (.naiwa, .eating): return L("奶蛙笑着干饭（扫描 / 清理中）")
        case (.naiwa, .hot): return L("奶蛙切换愤怒模式：CPU 温度或占用很高")
        default: return skin.appName
        }
    }

    /// 头像的画面（静止的一张；动作在 motions 里）
    @ViewBuilder private func art(_ skin: ThemeSkin) -> some View {
        switch skin {
        case .dafeiyu:
            // 平时是头像，扫描 / 清理时换成干饭图
            SkinAvatar.dafeiyuImage(mood == .eating ? "dafeiyu-meal" : "dafeiyu-avatar")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
        case .naiwa:
            // 平时托腮思考，扫描 / 清理时捧腹大笑，CPU 很烫时是愤怒模式
            NaiwaArt(size: size, pose: mood == .eating ? .laugh : mood == .hot ? .angry : .calm)
        }
    }

    /// 动作：外层都是上下浮动、轻轻摆头；里层按状态加一个
    private func motions(_ skin: ThemeSkin) -> [LoopMotion] {
        let bob = LoopMotion.bob(offset: size * 0.05, degrees: 3, duration: 2.6)
        switch (skin, mood) {
        case (.dafeiyu, .eating):
            // 干饭：一压一弹
            return [bob, .squash(x: 1...1.06, y: 0.93...1, duration: 0.26)]
        case (.naiwa, .eating):
            // 捧腹大笑：笑得一抖一抖
            return [bob, .squash(x: 0.98...1.05, y: 0.94...1.02, degrees: -4...3, duration: 0.16)]
        case (.naiwa, .hot):
            // 愤怒模式：隔一会儿跺跺脚（左右快速晃三下）
            return [bob, .stomp(offset: size * 0.05, pause: 1.4)]
        default:
            return [bob]
        }
    }
}

/// 清理完成时从头像头顶冒出的一串气泡（奶蛙是一串爱心）
private struct CelebrationBurst: View {
    let size: CGFloat
    let trigger: UUID?
    let enabled: Bool
    var hearts = false

    private struct Burst { var rise: CGFloat = 0; var opacity: Double = 0 }
    private static let specs: [(dx: CGFloat, d: CGFloat, delay: CGFloat)] = [
        (-0.30, 0.20, 0), (0.05, 0.28, 0.12), (0.32, 0.16, 0.22), (-0.08, 0.13, 0.32), (0.20, 0.22, 0.4),
    ]

    var body: some View {
        if enabled {
            KeyframeAnimator(initialValue: Burst(), trigger: trigger) { v in
                ZStack {
                    ForEach(Array(Self.specs.enumerated()), id: \.offset) { _, s in
                        let t = max(0, min(1, (v.rise - s.delay) / (1 - s.delay)))
                        Group {
                            if hearts {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: size * s.d * 1.1))
                                    .foregroundStyle(Color(dfyHex: NaiwaPalette.heart))
                            } else {
                                Circle()
                                    .strokeBorder(Theme.mist, lineWidth: 1)
                                    .background(Circle().fill(Theme.mist.opacity(0.15)))
                                    .frame(width: size * s.d, height: size * s.d)
                            }
                        }
                        .offset(x: size * s.dx + sin(t * 6) * size * 0.05, y: -t * size * 1.3)
                        .opacity(v.opacity * (t > 0 ? 1 : 0))
                    }
                }
                .allowsHitTesting(false)
            } keyframes: { _ in
                KeyframeTrack(\.rise) {
                    LinearKeyframe(0, duration: 0.01)
                    CubicKeyframe(1, duration: 1.7)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(1, duration: 0.05)
                    LinearKeyframe(1, duration: 1.1)
                    LinearKeyframe(0, duration: 0.55)
                }
            }
        }
    }
}
