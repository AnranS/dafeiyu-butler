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
    /// 数字变化时逐位滚动（“减弱动态效果”时直接跳变）
    func rollingNumber(_ value: Double) -> some View { modifier(RollingNumber(value: value)) }
}

private struct RollingNumber: ViewModifier {
    let value: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .identity : .numericText(value: value))
            .animation(reduceMotion ? nil : Motion.easeSlow, value: value)
    }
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

/// 深海氛围：三团缓慢漂移、呼吸的光晕，几道从水面斜照下来的光线，几个慢慢上浮的气泡。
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

    /// 光晕：相对位置（左上为原点）、相对大小、强度
    private static let glowSpecs: [AmbientGlow.Spec] = [
        (0.18, 0.12, 0.55, 1), (0.92, 0.30, 0.45, 1), (0.55, 1.02, 0.50, 0.6),
    ]
    /// 光线：从顶部哪里照下来、宽度、倾斜角度
    private static let raySpecs: [(x: CGFloat, width: CGFloat, angle: CGFloat)] = [
        (0.14, 0.20, 0.36), (0.38, 0.12, 0.33), (0.64, 0.24, 0.30),
    ]
    /// 气泡：横向位置、直径、上浮时长（固定的值，每次打开都一样，不会忽多忽少）
    private static let bubbleSpecs: [(x: CGFloat, d: CGFloat, duration: Double, phase: Double)] = [
        (0.12, 5, 17, 0.1), (0.27, 3.5, 21, 0.55), (0.46, 7, 15, 0.8), (0.63, 4, 19, 0.3),
        (0.78, 6, 23, 0.65), (0.90, 3, 18, 0.95), (0.35, 4.5, 25, 0.2),
    ]

    private var glowLayers: [CAGradientLayer] = []
    private let rayLayers = DeepSeaView.raySpecs.map { _ in CAGradientLayer() }
    private let bubbleLayers = DeepSeaView.bubbleSpecs.map { _ in CALayer() }
    private var config: Config?
    private var laidOutSize: CGSize = .zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        glowLayers = AmbientGlow.makeLayers(Self.glowSpecs.count, in: root)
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
        for b in bubbleLayers { root.addSublayer(b) }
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

        AmbientGlow.layout(glowLayers, specs: Self.glowSpecs, colors: c.glows, alpha: c.dark ? 0.30 : 0.20,
                           animated: c.animated, in: bounds.size)

        // 光线：从顶部斜照下来，越往下越淡，亮度缓慢起伏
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
            if c.animated {
                let shimmer = CABasicAnimation(keyPath: "opacity")
                shimmer.fromValue = 0.35
                shimmer.toValue = 1
                shimmer.duration = 9 + Double(i) * 3
                shimmer.autoreverses = true
                shimmer.repeatCount = .infinity
                shimmer.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                shimmer.beginTime = CACurrentMediaTime() - Double(i) * 4
                r.add(slowAnimation(shimmer), forKey: "shimmer")
            }
        }

        // 气泡：从底部慢慢浮上去，边走边轻轻左右摆，靠近顶部时消失
        for (i, b) in bubbleLayers.enumerated() {
            let s = Self.bubbleSpecs[i]
            b.bounds = CGRect(x: 0, y: 0, width: s.d, height: s.d)
            b.cornerRadius = s.d / 2
            b.borderWidth = 0.8
            // 深色下是白色气泡；浅色背景上白色看不见，改用主题色
            let tone = c.dark ? c.ray : (c.glows.first ?? c.ray)
            b.borderColor = tone.copy(alpha: c.dark ? 0.32 : 0.35)
            b.backgroundColor = tone.copy(alpha: c.dark ? 0.06 : 0.06)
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
        CATransaction.commit()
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
        let still = reduceMotion
        let skin = ThemeSkin.current
        Group {
            switch skin {
            case .dafeiyu: dafeiyu(still: still)
            case .naiwa: naiwa(still: still)
            }
        }
        .overlay(alignment: .topTrailing) {
            if mood == .hot && !still && skin == .dafeiyu {
                // 汗珠往下滑、变淡，然后瞬间回到起点再来一次
                Image(systemName: "drop.fill")
                    .font(.system(size: size * 0.3))
                    .foregroundStyle(Theme.mist)
                    .phaseAnimator([false, true]) { c, down in
                        c.offset(x: size * 0.08, y: down ? size * 0.32 : -size * 0.02).opacity(down ? 0 : 0.95)
                    } animation: { down in down ? .easeIn(duration: 1.1) : nil }
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            CelebrationBurst(size: size, trigger: celebrate, enabled: !still, hearts: skin == .naiwa)
        }
        .help(help(skin))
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

    // MARK: 大肥鱼

    @ViewBuilder private func dafeiyu(still: Bool) -> some View {
        let face = SkinAvatar.dafeiyuImage(mood == .eating ? "dafeiyu-meal" : "dafeiyu-avatar")
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
        if still {
            face
        } else if mood == .eating {
            // 干饭：一压一弹
            bob(face.phaseAnimator([false, true]) { c, squash in
                c.scaleEffect(x: squash ? 1.06 : 1, y: squash ? 0.93 : 1, anchor: .bottom)
            } animation: { _ in .easeInOut(duration: 0.26) })
        } else {
            bob(face)
        }
    }

    // MARK: 奶蛙

    @ViewBuilder private func naiwa(still: Bool) -> some View {
        switch (mood, still) {
        case (.eating, false):
            // 捧腹大笑：笑得一抖一抖
            bob(NaiwaArt(size: size, pose: .laugh).phaseAnimator([false, true]) { c, shake in
                c.scaleEffect(x: shake ? 1.05 : 0.98, y: shake ? 0.94 : 1.02, anchor: .bottom)
                    .rotationEffect(.degrees(shake ? -4 : 3), anchor: .bottom)
            } animation: { _ in .easeInOut(duration: 0.16) })
        case (.hot, false):
            // 愤怒模式：隔一会儿跺跺脚（左右快速晃三下）
            bob(NaiwaArt(size: size, pose: .angry).phaseAnimator([0, 1, 2, 3, 4]) { c, step in
                c.offset(x: [0, 1, -1, 1, 0][step] * size * 0.05)
            } animation: { step in step == 1 ? .easeOut(duration: 0.06).delay(1.4) : .easeInOut(duration: 0.06) })
        case (.eating, true):
            NaiwaArt(size: size, pose: .laugh)
        case (.hot, true):
            NaiwaArt(size: size, pose: .angry)
        default:
            // 平时：托腮思考，轻轻浮动
            if still { NaiwaArt(size: size, pose: .calm) } else { bob(NaiwaArt(size: size, pose: .calm)) }
        }
    }

    /// 平时：上下浮动、轻轻摆头
    private func bob(_ v: some View) -> some View {
        v.phaseAnimator([false, true]) { c, up in
            c.offset(y: up ? -size * 0.05 : size * 0.05).rotationEffect(.degrees(up ? 3 : -3))
        } animation: { _ in .easeInOut(duration: 2.6) }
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
