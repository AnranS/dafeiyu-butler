import AppKit
import DafeiyuWidgetUI
import QuartzCore
import SwiftUI

// 奶蛙形象主题的两样东西（配色见 DafeiyuWidgetUI/Palette.swift 的 NaiwaPalette）：
//   · NaiwaArt    奶蛙头像：网上流行的奶蛙表情包抠图（Resources/Widgets/naiwa-*.png，背景透明），放在随深浅色变化的圆角底上
//                 平时是托腮思考的基础版，扫描 / 清理时是捧腹大笑，CPU 很烫时是红色的“愤怒模式”
//   · PondLayer   荷塘背景：漂移的光晕、慢慢转的荷叶、一圈圈散开的水波，深色外观里还有几只萤火虫

// MARK: - 形象主题的小头像

/// 形象主题选择器里的静态小头像
struct SkinAvatar: View {
    let skin: ThemeSkin
    var size: CGFloat = 22

    var body: some View {
        switch skin {
        case .dafeiyu:
            Self.dafeiyuImage("dafeiyu-avatar")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
        case .naiwa:
            NaiwaArt(size: size, pose: .calm)
        }
    }

    /// 大肥鱼的图（Resources/Widgets 里的 PNG），找不到时用 App 图标
    static func dafeiyuImage(_ name: String) -> Image {
        if let img = DafeiyuArt.image(name) ?? DafeiyuArt.image("dafeiyu-avatar") { return Image(nsImage: img) }
        return Image(nsImage: NSApp.applicationIconImage)
    }
}

// MARK: - 奶蛙头像

/// 奶蛙头像：抠好图的奶蛙放在圆角底上（底色随深浅色变化，图本身不变）
struct NaiwaArt: View {
    enum Pose: String {
        /// 基础版：托腮思考，一字坏笑
        case calm = "naiwa-avatar"
        /// 大笑奶蛙：捧着肚子大笑
        case laugh = "naiwa-laugh"
        /// 愤怒模式：通体变红
        case angry = "naiwa-angry"
    }

    var size: CGFloat
    var pose: Pose

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        ZStack {
            tile.fill(LinearGradient(colors: [Theme.dyn(NaiwaPalette.tile), Theme.dyn(NaiwaPalette.tileDeep)],
                                     startPoint: .top, endPoint: .bottom))
            if let img = DafeiyuArt.image(pose.rawValue) ?? DafeiyuArt.image(Pose.calm.rawValue) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .clipShape(tile)
    }
}

// MARK: - 荷塘背景

/// 荷塘氛围：三团漂移的光晕（主题色、奶黄、荷叶绿），几片慢慢转的荷叶，一圈圈散开的水波；
/// 深色外观（夜里）还有几只忽明忽暗的萤火虫。
struct PondLayer: NSViewRepresentable {
    var dark: Bool
    var animated: Bool

    func makeNSView(context: Context) -> PondView { PondView() }

    func updateNSView(_ v: PondView, context: Context) {
        let glows = resolvedColors(ThemeSkin.naiwa.glows, dark: dark)
        let leaf = resolvedColors([Theme.dyn(NaiwaPalette.leaf), Theme.dyn(NaiwaPalette.vein)], dark: dark)
        v.configure(.init(glows: glows, leaf: leaf[0], vein: leaf[1], dark: dark, animated: animated))
    }
}

final class PondView: NSView {
    struct Config: Equatable {
        var glows: [CGColor]
        var leaf: CGColor
        var vein: CGColor
        var dark: Bool
        var animated: Bool
    }

    private static let glowSpecs: [AmbientGlow.Spec] = [
        (0.16, 0.10, 0.55, 1), (0.90, 0.36, 0.45, 0.8), (0.50, 1.02, 0.55, 0.7),
    ]
    /// 荷叶：相对位置（左上为原点）、直径（相对短边）、缺口朝向（弧度）、转一个来回的周期
    private static let padSpecs: [(x: CGFloat, y: CGFloat, d: CGFloat, notch: CGFloat, period: Double)] = [
        (0.06, 0.92, 0.34, 0.7, 46), (0.95, 0.80, 0.22, 2.5, 38), (0.88, 0.05, 0.15, 4.1, 52), (0.02, 0.40, 0.12, 5.5, 41),
    ]
    /// 水波：中心、最大宽度（相对短边）、一圈的时长、相位
    private static let rippleSpecs: [(x: CGFloat, y: CGFloat, w: CGFloat, duration: Double, phase: Double)] = [
        (0.30, 0.70, 0.44, 7.5, 0.0), (0.72, 0.28, 0.36, 9.0, 0.45), (0.55, 0.94, 0.52, 8.2, 0.7),
    ]
    /// 萤火虫（只在深色外观）：活动范围的中心、半径（相对短边）、绕一圈的时长、相位
    private static let fireflySpecs: [(x: CGFloat, y: CGFloat, r: CGFloat, duration: Double, phase: Double)] = [
        (0.20, 0.30, 0.10, 23, 0.1), (0.76, 0.18, 0.08, 27, 0.5), (0.62, 0.62, 0.12, 31, 0.8),
        (0.12, 0.72, 0.07, 25, 0.3), (0.88, 0.52, 0.09, 29, 0.65), (0.42, 0.12, 0.06, 21, 0.9),
    ]
    /// 每个水波点同时有两圈，一前一后
    private static let ringsPerRipple = 2

    private var glowLayers: [CAGradientLayer] = []
    private var padLayers: [(pad: CAShapeLayer, veins: CAShapeLayer)] = []
    private var ringLayers: [CAShapeLayer] = []
    private var fireflyLayers: [CALayer] = []
    private var config: Config?
    private var laidOutSize: CGSize = .zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        glowLayers = AmbientGlow.makeLayers(Self.glowSpecs.count, in: root)
        padLayers = Self.padSpecs.map { _ in
            let pad = CAShapeLayer()
            let veins = CAShapeLayer()
            veins.fillColor = nil
            veins.lineCap = .round
            pad.addSublayer(veins)
            root.addSublayer(pad)
            return (pad, veins)
        }
        ringLayers = (0..<(Self.rippleSpecs.count * Self.ringsPerRipple)).map { _ in
            let ring = CAShapeLayer()
            ring.fillColor = nil
            ring.lineWidth = 1
            root.addSublayer(ring)
            return ring
        }
        fireflyLayers = Self.fireflySpecs.map { _ in
            let f = CALayer()
            root.addSublayer(f)
            return f
        }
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
        let w = bounds.width, h = bounds.height, short = min(w, h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        AmbientGlow.layout(glowLayers, specs: Self.glowSpecs, colors: c.glows, alpha: c.dark ? 0.24 : 0.22,
                           animated: c.animated, in: bounds.size)

        // 荷叶：带一个缺口的圆，几条叶脉从中心散开；慢慢左右转
        for (i, l) in padLayers.enumerated() {
            let s = Self.padSpecs[i]
            // 大窗口里也别太大：一片最大 200pt
            let r = min(short * s.d, 200) / 2
            let center = CGPoint(x: r, y: r)
            let pad = CGMutablePath()
            pad.move(to: center)
            pad.addArc(center: center, radius: r, startAngle: s.notch + 0.3, endAngle: s.notch - 0.3 + 2 * .pi, clockwise: false)
            pad.closeSubpath()
            let veins = CGMutablePath()
            for k in -2...2 {
                let a = s.notch + .pi + CGFloat(k) * 0.85
                veins.move(to: center)
                veins.addLine(to: CGPoint(x: r + cos(a) * r * 0.82, y: r + sin(a) * r * 0.82))
            }
            l.pad.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
            l.pad.path = pad
            l.pad.fillColor = c.leaf.copy(alpha: c.dark ? 0.42 : 0.32)
            l.pad.strokeColor = c.vein.copy(alpha: c.dark ? 0.22 : 0.28)
            l.pad.lineWidth = 1
            l.veins.frame = l.pad.bounds
            l.veins.path = veins
            l.veins.strokeColor = c.vein.copy(alpha: c.dark ? 0.26 : 0.30)
            l.veins.lineWidth = max(0.8, r * 0.025)
            l.pad.position = CGPoint(x: w * s.x, y: h * (1 - s.y))
            l.pad.removeAllAnimations()
            guard c.animated else { continue }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = -0.12
            turn.toValue = 0.12
            turn.duration = s.period / 2
            turn.autoreverses = true
            turn.repeatCount = .infinity
            turn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            turn.beginTime = CACurrentMediaTime() - s.period * 0.3 * Double(i)
            l.pad.add(slowAnimation(turn), forKey: "turn")
        }

        // 水波：扁扁的椭圆从小到大散开、变淡；每个点两圈一前一后
        let ringColor = c.dark ? CGColor(srgbRed: 0.98, green: 0.96, blue: 0.85, alpha: 0.22) : (c.vein.copy(alpha: 0.38) ?? c.vein)
        for (i, ring) in ringLayers.enumerated() {
            let s = Self.rippleSpecs[i / Self.ringsPerRipple]
            let k = i % Self.ringsPerRipple
            let rw = short * s.w, rh = rw * 0.38
            ring.bounds = CGRect(x: 0, y: 0, width: rw, height: rh)
            ring.path = CGPath(ellipseIn: ring.bounds.insetBy(dx: 1, dy: 1), transform: nil)
            ring.strokeColor = ringColor
            ring.position = CGPoint(x: w * s.x, y: h * (1 - s.y))
            ring.removeAllAnimations()
            ring.isHidden = !c.animated
            guard c.animated else { continue }
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.1
            grow.toValue = 1
            grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 0]
            fade.keyTimes = [0, 0.18, 1]
            let group = CAAnimationGroup()
            group.animations = [grow, fade]
            group.duration = s.duration
            group.repeatCount = .infinity
            group.beginTime = CACurrentMediaTime() - s.duration * s.phase + Double(k) * 1.3
            ring.opacity = 0
            ring.add(slowAnimation(group, maxFPS: 20), forKey: "ripple")
        }

        // 萤火虫：只在夜里（深色外观）出来，绕着一小片地方慢慢飞，忽明忽暗
        for (i, f) in fireflyLayers.enumerated() {
            let s = Self.fireflySpecs[i]
            let d: CGFloat = 3.2
            let glow = CGColor(srgbRed: 0.91, green: 0.96, blue: 0.63, alpha: 1)
            f.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            f.cornerRadius = d / 2
            f.backgroundColor = glow
            f.shadowColor = glow
            f.shadowOpacity = 0.9
            f.shadowRadius = 4
            f.shadowOffset = .zero
            f.shadowPath = CGPath(ellipseIn: f.bounds, transform: nil)
            let center = CGPoint(x: w * s.x, y: h * (1 - s.y))
            f.position = center
            f.removeAllAnimations()
            f.isHidden = !(c.dark && c.animated)
            guard c.dark && c.animated else { continue }
            let r = short * s.r
            let wander = CAKeyframeAnimation(keyPath: "position")
            wander.values = [CGPoint(x: center.x + r, y: center.y), CGPoint(x: center.x + r * 0.2, y: center.y + r * 0.8),
                             CGPoint(x: center.x - r, y: center.y + r * 0.1), CGPoint(x: center.x - r * 0.3, y: center.y - r * 0.9),
                             CGPoint(x: center.x + r, y: center.y)].map { NSValue(point: $0) }
            wander.calculationMode = .cubic
            wander.duration = s.duration
            wander.repeatCount = .infinity
            wander.beginTime = CACurrentMediaTime() - s.duration * s.phase
            f.add(slowAnimation(wander, maxFPS: 20), forKey: "wander")
            let blink = CAKeyframeAnimation(keyPath: "opacity")
            blink.values = [0, 1, 0.35, 1, 0]
            blink.keyTimes = [0, 0.2, 0.5, 0.75, 1]
            blink.duration = 4 + Double(i % 3)
            blink.repeatCount = .infinity
            blink.beginTime = CACurrentMediaTime() - blink.duration * s.phase
            f.add(slowAnimation(blink, maxFPS: 20), forKey: "blink")
        }
        CATransaction.commit()
    }
}
