import AppKit
import DafeiyuWidgetUI
import QuartzCore
import SwiftUI

// 奶蛙形象主题的两样东西（配色见 DafeiyuWidgetUI/Palette.swift 的 NaiwaPalette）：
//   · NaiwaFace   用形状画出来的奶蛙头像：荷叶色圆角底上探出半个奶黄的脑袋，一对凸起的浅绿大眼睛，一字嘴；
//                 能眨眼、半眯眼、吐舌头（动起来由 MascotView 驱动）
//   · PondLayer   荷塘背景：漂移的光晕、慢慢转的荷叶、一圈圈散开的水波，深色外观里还有几只萤火虫
// 都是矢量绘制，不用图片素材。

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
            NaiwaFace(size: size)
        }
    }

    /// 大肥鱼的图（Resources/Widgets 里的 PNG），找不到时用 App 图标
    static func dafeiyuImage(_ name: String) -> Image {
        if let img = DafeiyuArt.image(name) ?? DafeiyuArt.image("dafeiyu-avatar") { return Image(nsImage: img) }
        return Image(nsImage: NSApp.applicationIconImage)
    }
}

// MARK: - 奶蛙头像

/// 画出来的奶蛙：荷叶色圆角底，下半截身子沉在水里（被底边裁掉），露出奶白的肚皮顶；
/// 一对凸起的眼眶里是浅绿虹膜、黑瞳孔和一点高光；一字嘴，表情淡定。
struct NaiwaFace: View {
    var size: CGFloat
    /// 闭眼（眨眼的那一下）
    var blink = false
    /// 半眯眼（太热）
    var sleepy = false
    /// 舌头伸出来多少：0～1
    var tongue: CGFloat = 0

    private static let butter = Color(dfyHex: NaiwaPalette.butter)
    private static let shade = Color(dfyHex: NaiwaPalette.butterShade)
    private static let milk = Color(dfyHex: NaiwaPalette.milk)
    private static let iris = Color(dfyHex: NaiwaPalette.eye)
    private static let rim = Color(dfyHex: NaiwaPalette.eyeRim)
    private static let pupil = Color(dfyHex: NaiwaPalette.pupil)
    private static let tongueColor = Color(dfyHex: NaiwaPalette.tongue)

    var body: some View {
        let s = size
        let tile = RoundedRectangle(cornerRadius: s * 0.26, style: .continuous)
        ZStack {
            tile.fill(LinearGradient(colors: [Theme.dyn(NaiwaPalette.leaf), Theme.dyn(NaiwaPalette.leafDeep)],
                                     startPoint: .top, endPoint: .bottom))
            // 脑袋和身子
            Ellipse()
                .fill(LinearGradient(colors: [Self.butter, Self.shade], startPoint: .top, endPoint: .bottom))
                .frame(width: s * 0.88, height: s * 0.64)
                .position(x: s * 0.5, y: s * 0.74)
            // 肚皮
            Ellipse()
                .fill(Self.milk)
                .frame(width: s * 0.52, height: s * 0.30)
                .position(x: s * 0.5, y: s * 1.02)
            // 舌头：从嘴里往下伸
            Capsule()
                .fill(Self.tongueColor)
                .frame(width: s * 0.12, height: s * 0.26)
                .scaleEffect(x: 1, y: max(0.001, tongue), anchor: .top)
                .position(x: s * 0.5, y: s * (0.705 + 0.13))
                .opacity(tongue > 0.01 ? 1 : 0)
            // 一字嘴
            Capsule()
                .fill(Self.pupil)
                .frame(width: s * 0.20, height: max(1, s * 0.034))
                .position(x: s * 0.5, y: s * 0.705)
            eye(s).position(x: s * 0.29, y: s * 0.41)
            eye(s).position(x: s * 0.71, y: s * 0.41)
        }
        .frame(width: s, height: s)
        .clipShape(tile)
    }

    private func eye(_ s: CGFloat) -> some View {
        let d = s * 0.27
        return ZStack {
            // 凸起的眼眶，和身子同色
            Circle().fill(Self.butter).frame(width: s * 0.37, height: s * 0.37)
            ZStack {
                Circle().fill(Self.iris)
                Circle().strokeBorder(Self.rim, lineWidth: max(0.5, s * 0.016))
                Circle().fill(Self.pupil).frame(width: d * 0.5, height: d * 0.5)
                Circle().fill(Self.milk).frame(width: d * 0.18, height: d * 0.18).offset(x: d * 0.1, y: -d * 0.12)
            }
            .frame(width: d, height: d)
            .overlay(alignment: .top) {
                // 眼皮：半眯眼时盖住上半截
                Rectangle().fill(Self.shade).frame(height: sleepy ? d * 0.5 : 0)
            }
            .clipShape(Circle())
            .scaleEffect(x: 1, y: blink ? 0.1 : 1)
        }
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
