import AppKit
import DafeiyuWidgetUI
import QuartzCore
import SwiftUI

// 奶蛙形象主题的两样东西（配色见 DafeiyuWidgetUI/Palette.swift 的 NaiwaPalette）：
//   · NaiwaArt    奶蛙头像：网上流行的奶蛙表情包抠图（Resources/Widgets/naiwa-*.png，背景透明），放在随深浅色变化的圆角底上
//                 平时是托腮思考的基础版，扫描 / 清理时是捧腹大笑，CPU 很烫时是红色的“愤怒模式”
//   · NaijieLayer 奶节氛围背景：奶黄 / 奶橙 / 嫩绿的光晕慢慢漂移（“今日奶条”横幅的渐变），奶泡慢慢往上飘；
//                 深色外观里，暗处偶尔睁开一双绿眼睛、眨一下再隐去（“探头偷看的奶蛙”）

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

// MARK: - 奶节氛围背景

/// 奶节氛围：三团漂移的光晕（主题色、奶橙、嫩绿），几颗慢慢上浮的奶泡；
/// 深色外观里，暗处偶尔睁开一双绿眼睛，眨一下再隐去。
struct NaijieLayer: NSViewRepresentable {
    var dark: Bool
    var animated: Bool

    func makeNSView(context: Context) -> NaijieView { NaijieView() }

    func updateNSView(_ v: NaijieView, context: Context) {
        let glows = resolvedColors(ThemeSkin.naiwa.glows, dark: dark)
        let foam = resolvedColors([Theme.dyn(NaiwaPalette.belly, NaiwaPalette.orange)], dark: dark)[0]
        v.configure(.init(glows: glows, foam: foam, dark: dark, animated: animated))
    }
}

final class NaijieView: NSView {
    struct Config: Equatable {
        var glows: [CGColor]
        var foam: CGColor
        var dark: Bool
        var animated: Bool
    }

    private static let glowSpecs: [AmbientGlow.Spec] = [
        (0.16, 0.10, 0.55, 1), (0.92, 0.38, 0.45, 0.75), (0.45, 1.02, 0.55, 0.8),
    ]
    /// 奶泡：横向位置、直径、上浮时长、相位（固定的值，每次打开都一样）
    private static let foamSpecs: [(x: CGFloat, d: CGFloat, duration: Double, phase: Double)] = [
        (0.10, 7, 19, 0.15), (0.24, 4.5, 23, 0.6), (0.43, 9, 17, 0.85), (0.61, 5, 21, 0.35),
        (0.77, 8, 25, 0.7), (0.90, 4, 20, 0.95), (0.33, 6, 27, 0.25),
    ]
    /// 暗处的眼睛（只在深色外观）：位置、眼睛直径、一次出现的周期、相位
    private static let eyeSpecs: [(x: CGFloat, y: CGFloat, d: CGFloat, period: Double, phase: Double)] = [
        (0.86, 0.16, 9, 23, 0.10), (0.12, 0.58, 8, 29, 0.55), (0.70, 0.82, 10, 31, 0.80), (0.38, 0.30, 7, 37, 0.35),
    ]

    private var glowLayers: [CAGradientLayer] = []
    private var foamLayers: [CALayer] = []
    private var eyePairs: [CALayer] = []
    private var config: Config?
    private var laidOutSize: CGSize = .zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        glowLayers = AmbientGlow.makeLayers(Self.glowSpecs.count, in: root)
        foamLayers = Self.foamSpecs.map { _ in
            let f = CALayer()
            // 奶泡上的一点高光
            let shine = CALayer()
            f.addSublayer(shine)
            root.addSublayer(f)
            return f
        }
        eyePairs = Self.eyeSpecs.map { _ in
            let pair = CALayer()
            for _ in 0..<2 {
                let eye = CALayer()
                eye.addSublayer(CALayer())   // 瞳孔
                pair.addSublayer(eye)
            }
            root.addSublayer(pair)
            return pair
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
        let w = bounds.width, h = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // 深色下光晕要淡：奶节的图标都是干净的黑底，光晕一浓整片会发橄榄色
        AmbientGlow.layout(glowLayers, specs: Self.glowSpecs, colors: c.glows, alpha: c.dark ? 0.13 : 0.26,
                           animated: c.animated, in: bounds.size)

        // 奶泡：实心的小圆，带一点高光，从底部慢慢浮上去，边走边轻轻左右摆
        for (i, f) in foamLayers.enumerated() {
            let s = Self.foamSpecs[i]
            f.bounds = CGRect(x: 0, y: 0, width: s.d, height: s.d)
            f.cornerRadius = s.d / 2
            f.backgroundColor = c.foam.copy(alpha: c.dark ? 0.16 : 0.20)
            f.borderWidth = 0.6
            f.borderColor = c.foam.copy(alpha: c.dark ? 0.32 : 0.35)
            if let shine = f.sublayers?.first {
                let d = s.d * 0.32
                shine.frame = CGRect(x: s.d * 0.56, y: s.d * 0.52, width: d, height: d)
                shine.cornerRadius = d / 2
                shine.backgroundColor = CGColor(gray: 1, alpha: c.dark ? 0.45 : 0.7)
            }
            f.position = CGPoint(x: w * s.x, y: -10)
            f.removeAllAnimations()
            f.isHidden = !c.animated
            guard c.animated else { continue }
            let x = w * s.x
            let rise = CAKeyframeAnimation(keyPath: "position")
            rise.values = [CGPoint(x: x, y: -10), CGPoint(x: x + 5, y: h * 0.32), CGPoint(x: x - 6, y: h * 0.64),
                           CGPoint(x: x + 2, y: h + 10)].map { NSValue(point: $0) }
            rise.calculationMode = .cubic
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.12, 0.78, 1]
            let group = CAAnimationGroup()
            group.animations = [rise, fade]
            group.duration = s.duration
            group.repeatCount = .infinity
            group.beginTime = CACurrentMediaTime() - s.duration * s.phase
            f.add(slowAnimation(group, maxFPS: 24), forKey: "rise")
        }

        // 暗处的眼睛：一双绿圈黑瞳的小眼睛，慢慢睁开，眨一下，再隐去；大部分时间看不见
        let eyeGreen = CGColor(srgbRed: 0xA8 / 255.0, green: 0xD8 / 255.0, blue: 0x6E / 255.0, alpha: 1)
        let pupil = CGColor(srgbRed: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x10 / 255.0, alpha: 1)
        for (i, pair) in eyePairs.enumerated() {
            let s = Self.eyeSpecs[i]
            let gap = s.d * 0.5
            pair.bounds = CGRect(x: 0, y: 0, width: s.d * 2 + gap, height: s.d)
            pair.position = CGPoint(x: w * s.x, y: h * (1 - s.y))
            for (k, eye) in (pair.sublayers ?? []).enumerated() {
                eye.frame = CGRect(x: CGFloat(k) * (s.d + gap), y: 0, width: s.d, height: s.d)
                eye.cornerRadius = s.d / 2
                eye.backgroundColor = eyeGreen
                if let p = eye.sublayers?.first {
                    let pd = s.d * 0.52
                    p.frame = CGRect(x: (s.d - pd) / 2 + s.d * 0.06, y: (s.d - pd) / 2, width: pd, height: pd)
                    p.cornerRadius = pd / 2
                    p.backgroundColor = pupil
                }
                eye.removeAllAnimations()
            }
            pair.removeAllAnimations()
            pair.opacity = 0
            pair.isHidden = !(c.dark && c.animated)
            guard c.dark && c.animated else { continue }
            // 一个周期里：前 70% 隐身，然后慢慢睁开（亮度到 0.55），停一会儿，再隐去
            let show = CAKeyframeAnimation(keyPath: "opacity")
            show.values = [0, 0, 0.55, 0.55, 0]
            show.keyTimes = [0, 0.70, 0.76, 0.93, 1]
            show.duration = s.period
            show.repeatCount = .infinity
            show.beginTime = CACurrentMediaTime() - s.period * s.phase
            pair.add(slowAnimation(show, maxFPS: 20), forKey: "show")
            // 睁开以后眨一下眼（两只眼一起压扁再弹回）
            let blink = CAKeyframeAnimation(keyPath: "transform.scale.y")
            blink.values = [1, 1, 0.1, 1, 1]
            blink.keyTimes = [0, 0.84, 0.855, 0.87, 1]
            blink.duration = s.period
            blink.repeatCount = .infinity
            blink.beginTime = show.beginTime
            for eye in pair.sublayers ?? [] { eye.add(slowAnimation(blink, maxFPS: 30), forKey: "blink") }
        }
        CATransaction.commit()
    }
}
