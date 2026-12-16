import AppKit
import PomeloCore
import QuartzCore
import SwiftUI

// 星空背景：夜空的底色、远中近三层慢慢横移的星星（视差）、两团很淡的星云光、偶尔划过的流星，
// 主窗口里右上方再画一个星座（真实的星表坐标，亮星画大一点，细线连起来）。
// 星座的动效：换星座时旧的淡出，新的星星一颗颗亮起、连线按顺序一笔笔描出来、名字最后浮上来（停几秒再淡出）；
// 平时星星各自一明一暗，隔一会儿有一小段光沿着连线走一遍，整个星座轻轻浮动。
// 星座可以固定一个、跟着日期（今天在哪个星座的日子里），或者隔几分钟换下一个（只在窗口看得见时换）。
// 全部是 Core Animation 图层和低帧率的图层动画；窗口看不见、或者“减弱动态效果”时都停下来。

private struct HidesConstellationKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// 这一屏不画星座、只要星空（官网截图里内容很满的页面用，免得星座的名字压在字上）
    var hidesConstellation: Bool {
        get { self[HidesConstellationKey.self] }
        set { self[HidesConstellationKey.self] = newValue }
    }
}

struct StarSkyLayer: NSViewRepresentable {
    var dark: Bool
    var animated: Bool
    /// 画不画星座（主窗口画；菜单栏面板、启动器这种小窗口只要星空）
    var showsConstellation: Bool
    /// 设置里存的：rotate / season / 星座 id
    var mode: String

    func makeNSView(context: Context) -> StarSkyView { StarSkyView() }

    func updateNSView(_ v: StarSkyView, context: Context) {
        let glows = resolvedColors(ThemeSkin.current.glows, dark: dark)
        v.configure(.init(glows: glows, dark: dark, animated: animated, showsConstellation: showsConstellation, mode: mode))
    }
}

final class StarSkyView: NSView {
    struct Config: Equatable {
        var glows: [CGColor]
        var dark: Bool
        var animated: Bool
        var showsConstellation: Bool
        var mode: String
    }

    /// 自动轮换时隔多久换下一个
    static let rotateInterval: TimeInterval = 240
    /// 轮换到哪一个了（重新打开窗口接着上次的）
    private static let currentKey = "constellationCurrent"

    /// 三层星星：一格多大（点）、多少颗、最大半径（像素，按 2 倍图画）、走一格要多久（秒）、透明度
    private static let starLayerSpecs: [(side: CGFloat, count: Int, maxRadius: CGFloat, duration: Double, alpha: Float)] = [
        (256, 150, 1.3, 900, 0.42), (320, 60, 1.9, 620, 0.55), (400, 16, 2.6, 400, 0.75),
    ]

    private let sky = CAGradientLayer()
    private let nebulae = (0..<2).map { _ -> CAGradientLayer in
        let g = CAGradientLayer()
        g.type = .radial
        g.startPoint = CGPoint(x: 0.5, y: 0.5)
        g.endPoint = CGPoint(x: 1, y: 1)
        return g
    }
    private let starLayers = StarSkyView.starLayerSpecs.map { _ in TiledLayer() }
    private let twinklers = (0..<10).map { _ in CALayer() }
    private let meteor = CAGradientLayer()
    private let figure = ConstellationLayer()
    private var config: Config?
    private var laidOutSize: CGSize = .zero
    private var shownID: String?
    private var rotateTimer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let root = CALayer()
        root.masksToBounds = true
        layer = root
        wantsLayer = true
        root.addSublayer(sky)
        nebulae.forEach { root.addSublayer($0) }
        starLayers.forEach { root.addSublayer($0) }
        twinklers.forEach { root.addSublayer($0) }
        root.addSublayer(meteor)
        root.addSublayer(figure)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 纯装饰，不接收点击
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ c: Config) {
        guard c != config else { return }
        let old = config
        config = c
        // 只是换了星座的模式（比如在设置里选了别的星座）：不重铺整片天，只换星座
        if let old, old.dark == c.dark, old.glows == c.glows, old.animated == c.animated, old.showsConstellation == c.showsConstellation {
            updateConstellation(animatedSwitch: true)
            updateTimer()
            return
        }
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
        figure.contentsScale = scale
        figure.sublayers?.forEach { $0.contentsScale = scale }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 离开窗口就停掉轮换的计时器（不然它会一直拿着这个视图）
        if window == nil { stopTimer() } else { updateTimer() }
    }

    private func rebuild() {
        guard let c = config, bounds.width > 1, bounds.height > 1 else { return }
        laidOutSize = bounds.size
        let w = bounds.width, h = bounds.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutSky(c, w: w, h: h)
        layoutNebulae(c, w: w, h: h)
        layoutStars(c, w: w, h: h)
        layoutTwinklers(c, w: w, h: h)
        layoutMeteor(c, w: w, h: h)
        CATransaction.commit()
        // 只是窗口大小、深浅色变了：星座原地重摆，不再走一遍入场
        updateConstellation(animatedSwitch: false, relayout: true)
        updateTimer()
    }

    // MARK: 星座

    /// 现在该显示哪个星座
    private func wantedConstellation() -> Constellation {
        switch ConstellationMode(raw: config?.mode ?? "rotate") {
        case .fixed(let id): return Constellations.named(id) ?? Constellations.season(for: Date())
        case .season: return Constellations.season(for: Date())
        case .rotate:
            let id = UserDefaults.standard.string(forKey: Self.currentKey) ?? Constellations.season(for: Date()).id
            return Constellations.named(id) ?? Constellations.zodiac[0]
        }
    }

    /// 摆上该显示的星座：换了就旧的淡出、新的入场；第一次出现也走一遍入场。
    /// relayout：还是同一个星座，只是要按新的大小、颜色重摆（不走入场）
    private func updateConstellation(animatedSwitch: Bool, relayout: Bool = false) {
        guard let c = config else { return }
        figure.isHidden = !c.showsConstellation
        guard c.showsConstellation, bounds.width > 1 else { return }
        let want = wantedConstellation()
        if want.id == shownID {
            if relayout {
                figure.show(want, in: constellationFrame(), dark: c.dark, tint: c.glows.first, animated: c.animated, entrance: false)
            }
            return
        }
        let first = shownID == nil
        shownID = want.id
        let frame = constellationFrame()
        let show = { [weak self] in
            guard let self, let c = self.config else { return }
            self.figure.show(want, in: frame, dark: c.dark, tint: c.glows.first, animated: c.animated, entrance: true)
        }
        if animatedSwitch && !first && c.animated {
            figure.hide(completion: show)
        } else {
            show()
        }
    }

    /// 星座摆在右下方：各页的标题、按钮、第一排卡片都在上面，右下角最常是空的；名字在星座下面，留够地方。按窗口大小缩放
    private func constellationFrame() -> CGRect {
        let w = bounds.width, h = bounds.height
        let side = min(w * 0.30, h * 0.42, 380)
        let center = CGPoint(x: w * 0.76, y: max(h * 0.30, side / 2 + 56))
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    /// 自动轮换：只在窗口看得见、而且是轮换模式时计时
    private func updateTimer() {
        stopTimer()
        guard let c = config, c.animated, c.showsConstellation, window != nil,
              ConstellationMode(raw: c.mode) == .rotate else { return }
        let t = Timer(timeInterval: Self.rotateInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        t.tolerance = 20
        RunLoop.main.add(t, forMode: .common)
        rotateTimer = t
    }

    private func stopTimer() {
        rotateTimer?.invalidate()
        rotateTimer = nil
    }

    private func advance() {
        let next = Constellations.next(after: shownID ?? "")
        UserDefaults.standard.set(next.id, forKey: Self.currentKey)
        updateConstellation(animatedSwitch: true)
    }

    // MARK: 天空

    /// 夜空的底色：叠在模糊的桌面和压暗层上面，所以只是半透明地染一层（玻璃的通透感还在）
    private func layoutSky(_ c: Config, w: CGFloat, h: CGFloat) {
        sky.frame = CGRect(x: 0, y: 0, width: w, height: h)
        sky.startPoint = CGPoint(x: 0.5, y: 1)
        sky.endPoint = CGPoint(x: 0.5, y: 0)
        if c.dark {
            sky.colors = [CGColor(srgbRed: 0.02, green: 0.03, blue: 0.07, alpha: 0.62),
                          CGColor(srgbRed: 0.04, green: 0.06, blue: 0.15, alpha: 0.45),
                          CGColor(srgbRed: 0.08, green: 0.10, blue: 0.22, alpha: 0.38)]
        } else {
            // 浅色：黎明前的天色，上面偏蓝、下面一点暖
            sky.colors = [CGColor(srgbRed: 0.91, green: 0.93, blue: 0.98, alpha: 0.55),
                          CGColor(srgbRed: 0.95, green: 0.93, blue: 0.96, alpha: 0.45),
                          CGColor(srgbRed: 0.98, green: 0.94, blue: 0.91, alpha: 0.5)]
        }
        sky.locations = [0, 0.55, 1]
    }

    /// 两团很淡的星云光（主题色和偏紫的一团），慢慢呼吸
    private func layoutNebulae(_ c: Config, w: CGFloat, h: CGFloat) {
        let accent = c.glows.first ?? CGColor(gray: 1, alpha: 1)
        let violet = CGColor(srgbRed: 0.55, green: 0.42, blue: 0.95, alpha: 1)
        let specs: [(x: CGFloat, y: CGFloat, size: CGFloat, color: CGColor, a: CGFloat)] = [
            (0.74, 0.30, 0.75, accent, c.dark ? 0.13 : 0.10), (0.22, 0.88, 0.7, violet, c.dark ? 0.10 : 0.07),
        ]
        for (i, g) in nebulae.enumerated() {
            let s = specs[i]
            g.colors = [s.color.copy(alpha: s.a) ?? s.color, s.color.copy(alpha: s.a * 0.4) ?? s.color, s.color.copy(alpha: 0) ?? s.color]
            g.locations = [0, 0.45, 1]
            let size = max(w, h) * s.size
            g.bounds = CGRect(x: 0, y: 0, width: size, height: size * 0.7)
            g.position = CGPoint(x: w * s.x, y: h * (1 - s.y))
            g.removeAllAnimations()
            guard c.animated else { continue }
            let breathe = CABasicAnimation(keyPath: "opacity")
            breathe.fromValue = 0.65
            breathe.toValue = 1
            breathe.duration = 27 + Double(i) * 9
            breathe.autoreverses = true
            breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            g.add(slowAnimation(breathe), forKey: "breathe")
        }
    }

    /// 三层星星：远的密、小、暗、走得最慢，近的稀、大、亮、走得快一点（视差）。都往左漂，像天在转
    private func layoutStars(_ c: Config, w: CGFloat, h: CGFloat) {
        let gray: CGFloat = c.dark ? 1 : 0.32
        for (i, layer) in starLayers.enumerated() {
            let spec = Self.starLayerSpecs[i]
            layer.frame = CGRect(x: 0, y: 0, width: w, height: h)
            layer.opacity = spec.alpha * (c.dark ? 1 : 0.7)
            layer.stop()
            let animated = c.animated
            SeaTextures.load("stars-\(i)-\(c.dark)", make: {
                SeaTextures.stars(pixels: Int(spec.side * 2), count: spec.count, seed: 0x57A2 + UInt64(i), gray: gray, maxRadius: spec.maxRadius)
            }) { [weak layer] img in
                guard let layer else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.layout(side: spec.side, image: img)
                if animated { layer.drift(dx: -1, dy: 0, duration: spec.duration) }
                CATransaction.commit()
            }
        }
    }

    /// 单独的十颗亮星，各自一明一暗
    private func layoutTwinklers(_ c: Config, w: CGFloat, h: CGFloat) {
        var rng = SplitMix(0x7317)
        let tone = c.dark ? CGColor(gray: 1, alpha: 1) : CGColor(srgbRed: 0.30, green: 0.34, blue: 0.52, alpha: 1)
        for t in twinklers {
            let d = CGFloat(1.4 + rng.unit() * 1.4)
            t.bounds = CGRect(x: 0, y: 0, width: d, height: d)
            t.cornerRadius = d / 2
            t.backgroundColor = tone
            t.shadowColor = tone
            t.shadowRadius = d * 1.6
            t.shadowOpacity = c.dark ? 0.9 : 0
            t.shadowOffset = .zero
            t.shadowPath = CGPath(ellipseIn: t.bounds, transform: nil)
            t.position = CGPoint(x: w * CGFloat(rng.unit()), y: h * CGFloat(rng.unit()))
            t.opacity = 0.8
            t.removeAllAnimations()
            let duration = 2.5 + rng.unit() * 4, phase = rng.unit()
            guard c.animated else { continue }
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 0.15
            a.toValue = 0.95
            a.duration = duration
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            a.beginTime = CACurrentMediaTime() - duration * 2 * phase
            t.add(slowAnimation(a, maxFPS: 24), forKey: "twinkle")
        }
    }

    /// 流星：二十几秒划过一颗，拖着渐隐的尾巴；大部分时间看不见
    private func layoutMeteor(_ c: Config, w: CGFloat, h: CGFloat) {
        let length: CGFloat = min(220, w * 0.18)
        meteor.bounds = CGRect(x: 0, y: 0, width: length, height: 1.6)
        meteor.cornerRadius = 0.8
        meteor.startPoint = CGPoint(x: 0, y: 0.5)
        meteor.endPoint = CGPoint(x: 1, y: 0.5)
        let head = c.dark ? CGColor(gray: 1, alpha: 0.95) : CGColor(srgbRed: 0.3, green: 0.36, blue: 0.6, alpha: 0.8)
        meteor.colors = [head.copy(alpha: 0) ?? head, head]
        meteor.anchorPoint = CGPoint(x: 1, y: 0.5)
        // 从右上往左下斜着划（头在前，尾巴拖在后面）
        meteor.setAffineTransform(CGAffineTransform(rotationAngle: .pi + 0.45))
        meteor.opacity = 0
        meteor.removeAllAnimations()
        guard c.animated else { return }
        let from = CGPoint(x: w * 0.86, y: h * 0.92), to = CGPoint(x: w * 0.56, y: h * 0.72)
        let move = CAKeyframeAnimation(keyPath: "position")
        move.values = [from, from, to, to].map { NSValue(point: $0) }
        move.keyTimes = [0, 0.86, 0.93, 1]
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0, 1, 0, 0]
        fade.keyTimes = [0, 0.86, 0.88, 0.93, 1]
        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = 23
        group.repeatCount = .infinity
        group.beginTime = CACurrentMediaTime() - 12
        meteor.add(slowAnimation(group, maxFPS: 60), forKey: "meteor")
    }
}

/// 一个星座：星星（亮的大、暗的小，带一圈光）、连线、沿连线走的一小段光、名字
final class ConstellationLayer: CALayer {
    private let lines = CAShapeLayer()
    private let flow = CAShapeLayer()
    private let titleText = CATextLayer()
    private let detailText = CATextLayer()
    private var starLayers: [CALayer] = []

    override init() {
        super.init()
        for l in [lines, flow] {
            l.fillColor = nil
            l.lineCap = .round
            l.lineJoin = .round
            addSublayer(l)
        }
        for t in [titleText, detailText] {
            t.alignmentMode = .center
            t.truncationMode = .end
            addSublayer(t)
        }
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 换星座时名字停留几秒
    static let nameHold: Double = 6

    /// 星等 → 半径（点）：零等星 3.2，四等星 1.2
    private static func radius(_ mag: Double) -> CGFloat { CGFloat(min(3.2, max(1.1, 3.3 - 0.52 * mag))) }

    /// 摆上一个星座。animated 时开始一明一暗、光沿连线走、整体轻轻浮动；
    /// entrance 时先入场：星星一颗颗亮起 → 连线一笔笔描出来 → 名字浮上来
    /// 连线平时的亮度（相对入场时）
    static let restingLineOpacity: Float = 0.5

    func show(_ c: Constellation, in box: CGRect, dark: Bool, tint: CGColor?, animated: Bool, entrance: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [self, lines, flow, titleText, detailText] as [CALayer] { l.removeAllAnimations() }
        transform = CATransform3DIdentity
        frame = box
        opacity = 1
        starLayers.forEach { $0.removeFromSuperlayer() }
        starLayers = []
        let pts = c.projected()
        let side = box.width
        // 坐标：左上为原点、y 向下 → 图层坐标（y 向上）
        let positions = pts.map { CGPoint(x: CGFloat($0.x) * side, y: side - CGFloat($0.y) * side) }
        let starColor = dark ? CGColor(gray: 1, alpha: 1) : (tint ?? CGColor(srgbRed: 0.24, green: 0.5, blue: 0.85, alpha: 1))
        let glowColor = dark ? (tint ?? starColor) : starColor

        // 连线：两头各让开一点，不戳进星星里
        let path = CGMutablePath()
        for (a, b) in c.lines where a < positions.count && b < positions.count {
            let p = positions[a], q = positions[b]
            let dx = q.x - p.x, dy = q.y - p.y, len = max(hypot(dx, dy), 0.001)
            let ga = Self.radius(pts[a].mag) + 4, gb = Self.radius(pts[b].mag) + 4
            guard len > ga + gb else { continue }
            path.move(to: CGPoint(x: p.x + dx / len * ga, y: p.y + dy / len * ga))
            path.addLine(to: CGPoint(x: q.x - dx / len * gb, y: q.y - dy / len * gb))
        }
        lines.frame = bounds
        lines.path = path
        // 连线是背景里的东西：要看得出形状，又不能和上面的字抢
        lines.strokeColor = starColor.copy(alpha: dark ? 0.22 : 0.28)
        lines.lineWidth = 0.8
        lines.strokeEnd = 1
        flow.frame = bounds
        flow.path = path
        // 沿着连线走的那一小段光也收着点：它会从正文上划过去
        flow.strokeColor = starColor.copy(alpha: dark ? 0.55 : 0.5)
        flow.lineWidth = 1.1
        flow.strokeStart = 0
        flow.strokeEnd = 0
        flow.shadowColor = glowColor
        flow.shadowRadius = 3
        flow.shadowOpacity = dark ? 0.9 : 0
        flow.shadowOffset = .zero

        // 星星：一圈柔光 + 实心的星
        for (i, p) in positions.enumerated() {
            let r = Self.radius(pts[i].mag)
            let star = CALayer()
            star.bounds = CGRect(x: 0, y: 0, width: r * 2, height: r * 2)
            star.position = p
            star.cornerRadius = r
            star.backgroundColor = starColor
            star.shadowColor = glowColor
            star.shadowOpacity = dark ? 0.95 : 0.5
            star.shadowRadius = r * 2.4
            star.shadowOffset = .zero
            star.shadowPath = CGPath(ellipseIn: star.bounds, transform: nil)
            star.contentsScale = contentsScale
            addSublayer(star)
            starLayers.append(star)
        }

        // 名字：中文名（英文界面是英文名），下面一行拉丁名 · 日期（黄道星座）
        let scale = contentsScale
        let nameColor = dark ? CGColor(gray: 1, alpha: 0.46) : CGColor(srgbRed: 0.14, green: 0.18, blue: 0.27, alpha: 0.45)
        titleText.string = NSAttributedString(string: c.title, attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor(cgColor: nameColor) ?? .white, .kern: 1.5,
        ])
        // 英文界面上面那行已经是英文名，下面只写日期
        let sub = [L10n.isEnglish ? nil : c.latin.uppercased(), c.dateRange].compactMap { $0 }.joined(separator: "  ·  ")
        detailText.string = NSAttributedString(string: sub, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .medium),
            .foregroundColor: NSColor(cgColor: nameColor.copy(alpha: dark ? 0.42 : 0.45) ?? nameColor) ?? .white, .kern: 1.8,
        ])
        titleText.contentsScale = scale
        detailText.contentsScale = scale
        let bottom = (positions.map(\.y).min() ?? 0) - 30
        titleText.frame = CGRect(x: -40, y: bottom - 2, width: side + 80, height: 22)
        detailText.frame = CGRect(x: -40, y: bottom - 20, width: side + 80, height: 14)
        // 名字平时是藏着的：只在换星座入场时浮上来、停几秒再淡出（见 runEntrance）。
        // 一直挂着的话，内容满的页面（系统监控这种）上它会压在图表的字上
        titleText.opacity = 0
        detailText.opacity = 0
        // 连线平时退到一半的亮度：它画在正文后面，智能清理、设置这些页面上会从字中间穿过去。
        // 换星座入场时是完整的亮度，描完停几秒再退下去（和名字一样）
        lines.removeAnimation(forKey: "rest")
        lines.opacity = Self.restingLineOpacity
        CATransaction.commit()

        guard animated else { return }
        let now = CACurrentMediaTime()
        var settled = 0.0
        if entrance {
            settled = runEntrance(c, now: now)
            let rest = CABasicAnimation(keyPath: "opacity")
            rest.fromValue = 1
            rest.toValue = Self.restingLineOpacity
            rest.beginTime = now + settled + 4
            rest.duration = 2.5
            rest.fillMode = .backwards   // 开始之前一直是完整的亮度
            rest.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            lines.add(rest, forKey: "rest")
        }
        // 4. 平时：星星各自一明一暗（种子按星座的 id 定，每次打开节奏都一样）
        var rng = SplitMix(c.id.unicodeScalars.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1.value)) &* 1099511628211 })
        for star in starLayers {
            let d = 2.6 + rng.unit() * 3.4
            let tw = CABasicAnimation(keyPath: "opacity")
            tw.fromValue = 0.62
            tw.toValue = 1
            tw.duration = d
            tw.autoreverses = true
            tw.repeatCount = .infinity
            tw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            tw.beginTime = now + settled + rng.unit() * d
            star.add(slowAnimation(tw, maxFPS: 24), forKey: "twinkle")
        }
        // 5. 隔一会儿有一小段光沿着连线走一遍（走 6 秒，歇 8 秒）
        let travel = 6.0, cycle = 14.0
        let t1 = travel / cycle
        let head = CAKeyframeAnimation(keyPath: "strokeEnd")
        head.values = [0, 0.1, 1, 1]
        head.keyTimes = [0, NSNumber(value: t1 * 0.1), NSNumber(value: t1), 1]
        let tail = CAKeyframeAnimation(keyPath: "strokeStart")
        tail.values = [0, 0, 0.9, 1, 1]
        tail.keyTimes = [0, NSNumber(value: t1 * 0.1), NSNumber(value: t1), NSNumber(value: min(1, t1 + 0.04)), 1]
        let flowGroup = CAAnimationGroup()
        flowGroup.animations = [head, tail]
        flowGroup.duration = cycle
        flowGroup.repeatCount = .infinity
        flowGroup.beginTime = now + settled + 1
        flow.add(slowAnimation(flowGroup, maxFPS: 30), forKey: "flow")
        // 6. 整个星座轻轻浮动
        let float = CABasicAnimation(keyPath: "position")
        float.fromValue = NSValue(point: CGPoint(x: position.x - 4, y: position.y - 3))
        float.toValue = NSValue(point: CGPoint(x: position.x + 4, y: position.y + 3))
        float.duration = 19
        float.autoreverses = true
        float.repeatCount = .infinity
        float.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        add(slowAnimation(float), forKey: "float")
    }

    /// 入场：星星一颗颗亮起 → 连线一笔笔描出来 → 名字浮上来。返回入场一共多久
    private func runEntrance(_ c: Constellation, now: CFTimeInterval) -> Double {
        // 1. 星星一颗颗亮起（带一点回弹）
        for (i, star) in starLayers.enumerated() {
            let pop = CAAnimationGroup()
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.2
            grow.toValue = 1
            pop.animations = [fade, grow]
            pop.duration = 0.7
            pop.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.4, 0.5, 1)
            pop.beginTime = now + 0.09 * Double(i)
            pop.fillMode = .backwards
            star.add(pop, forKey: "in")
        }
        let starsDone = 0.09 * Double(starLayers.count) + 0.3
        // 2. 连线一笔笔描出来
        let drawDuration = min(2.8, 0.28 * Double(c.lines.count) + 0.6)
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = drawDuration
        draw.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        draw.beginTime = now + starsDone
        draw.fillMode = .backwards
        lines.add(draw, forKey: "draw")
        // 3. 名字浮上来，停一会儿，再慢慢淡出（之后只留星星和连线）
        let rise = 0.9, hold = Self.nameHold, fall = 1.4
        let total = rise + hold + fall
        for (k, t) in [titleText, detailText].enumerated() {
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, NSNumber(value: rise / total), NSNumber(value: (rise + hold) / total), 1]
            fade.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1),
                                    CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeInEaseOut)]
            let up = CABasicAnimation(keyPath: "position.y")
            up.fromValue = t.position.y - 6
            up.toValue = t.position.y
            up.duration = rise
            up.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            let g = CAAnimationGroup()
            g.animations = [fade, up]
            g.duration = total
            g.beginTime = now + starsDone + drawDuration * 0.6 + Double(k) * 0.15
            g.fillMode = .backwards
            t.add(g, forKey: "in")
        }
        return starsDone + drawDuration + 0.6
    }

    /// 旧星座淡出（连线收回、整体变淡、略缩小），完了再调 completion
    func hide(completion: @escaping () -> Void) {
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = presentation()?.opacity ?? opacity
        fade.toValue = 0
        let shrink = CABasicAnimation(keyPath: "transform.scale")
        shrink.fromValue = 1
        shrink.toValue = 0.94
        let g = CAAnimationGroup()
        g.animations = [fade, shrink]
        g.duration = 0.8
        g.timingFunction = CAMediaTimingFunction(name: .easeIn)
        g.fillMode = .forwards
        g.isRemovedOnCompletion = false
        add(g, forKey: "out")
        let retract = CABasicAnimation(keyPath: "strokeEnd")
        retract.fromValue = 1
        retract.toValue = 0
        retract.duration = 0.7
        retract.fillMode = .forwards
        retract.isRemovedOnCompletion = false
        lines.add(retract, forKey: "retract")
        CATransaction.commit()
    }
}
