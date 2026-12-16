import AppKit
import QuartzCore
import SwiftUI

// 每次采样（默认 2 秒一次）都在变的条形和圆环：CPU、内存、每个核心、温度、磁盘……
//
// 它们以前用 SwiftUI 的隐式动画过渡（0.7 秒）。SwiftUI 的动画每一帧都在本进程的主线程上算，而且这几根条和旁边的
// 文字、阴影画在同一块图层里，动一下整块都要重新栅格化：菜单栏面板开着、或者停在资源监控页上，就是 16%～25% 的 CPU，
// 其中绝大部分花在这几根条的过渡上（把过渡全关掉实测是 3% 左右）。
// 这里把“填充量”画成 Core Animation 图层：过渡由系统渲染进程按图层属性去做，App 自己一帧都不用算；
// 样子（同色渐变、圆头、圆环头上的光点、0.7 秒同一条缓动曲线）和原来一样。
// “减弱动态效果”打开时直接跳到新的值。

enum TickLayers {
    /// 调试渲染（-PomeloRender…，把页面画成图片）时不用图层：截图用的 cacheDisplay 不保证带上自己加的子图层，
    /// 这时退回到 SwiftUI 自己画的静态版本，样子一样、只是没有过渡
    static let drawsStatically = CommandLine.arguments.contains { $0.hasPrefix("-PomeloRender") }

    /// 和 Motion.easeSlow 一样：cubic-bezier(.16, 1, .3, 1)，0.7 秒
    static let duration: CFTimeInterval = 0.7
    static let timing = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)

    /// 图层的一个属性“现在屏幕上是多少”（有过渡正在进行就是过渡到一半的值）。要在改模型值**之前**取
    static func shown(_ layer: CALayer, _ keyPath: String) -> Any? {
        (layer.presentation() ?? layer).value(forKeyPath: keyPath)
    }

    /// 从 from（改模型值之前用 shown 取的）过渡到 to（模型值已经由调用方设成 to）
    static func animate(_ layer: CALayer, _ keyPath: String, from: Any?, to: Any) {
        let a = CABasicAnimation(keyPath: keyPath)
        a.fromValue = from
        a.toValue = to
        a.duration = duration
        a.timingFunction = timing
        // 数值的小幅变化用不着 120 帧
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        layer.add(a, forKey: keyPath)
    }

    /// 改图层的模型值（不带隐式动画）
    static func withoutActions(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    /// 按视图当前的深浅色把颜色定下来（主题色有的跟着外观变）
    static func resolve(_ color: NSColor, in view: NSView, alpha: CGFloat = 1) -> CGColor {
        var out = CGColor(gray: 0, alpha: 0)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            out = (alpha == 1 ? color : color.withAlphaComponent(color.alphaComponent * alpha)).cgColor
        }
        return out
    }
}

/// 条和环刚出现时从 0 长到当前值（只在第一次有了窗口和大小的那一下，之后的变化照常过渡）
struct Intro {
    /// 没开“减弱动态效果”
    var allowed = false
    /// 已经在屏幕上摆好过了（长过一次，或者一出来就是不带动画摆上去的）
    var done = false

    /// 现在该不该长：允许、还没长过、已经放进窗口而且有大小、有值
    func ready(_ view: NSView, fraction: CGFloat) -> Bool {
        allowed && !done && view.window != nil && view.bounds.width > 0 && view.bounds.height > 0 && fraction > 0
    }
}

// MARK: - 条形

/// 条形的填充部分：同色渐变（尾部淡、头部亮，和 Theme.fill 一样），长度 = fraction × 可用长度。
/// 轨道（底色）由外面画；这个视图只管会动的那一段
struct TickBarFill: View {
    var fraction: Double
    var color: Color
    var axis: Axis = .horizontal
    /// 圆角半径；不给就是胶囊（粗细的一半）
    var cornerRadius: CGFloat? = nil
    /// 大于 0 时最短也露出这么长（胶囊条至少露出一个圆点）
    var minLength: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let f = min(1, max(0, fraction.isFinite ? fraction : 0))
        if TickLayers.drawsStatically {
            GeometryReader { g in
                let full = axis == .horizontal ? g.size.width : g.size.height
                let thickness = axis == .horizontal ? g.size.height : g.size.width
                let length = f <= 0 ? 0 : max(minLength, full * f)
                RoundedRectangle(cornerRadius: cornerRadius ?? thickness / 2, style: .circular)
                    .fill(Theme.fill(color, axis: axis))
                    .frame(width: axis == .horizontal ? length : nil, height: axis == .vertical ? length : nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: axis == .horizontal ? .leading : .bottom)
            }
        } else {
            BarLayer(fraction: f, color: NSColor(color), axis: axis, cornerRadius: cornerRadius, minLength: minLength,
                     animated: !reduceMotion)
        }
    }
}

private struct BarLayer: NSViewRepresentable {
    var fraction: Double
    var color: NSColor
    var axis: Axis
    var cornerRadius: CGFloat?
    var minLength: CGFloat
    var animated: Bool

    func makeNSView(context: Context) -> BarLayerView { BarLayerView() }

    func updateNSView(_ v: BarLayerView, context: Context) {
        v.configure(color: color, axis: axis, cornerRadius: cornerRadius, minLength: minLength)
        v.setFraction(CGFloat(fraction), animated: animated && !context.transaction.disablesAnimations)
    }
}

final class BarLayerView: NSView {
    private let fill = CAGradientLayer()
    private var fraction: CGFloat = -1
    private var color = NSColor.clear
    private var axis = Axis.horizontal
    private var cornerRadius: CGFloat?
    private var minLength: CGFloat = 0
    private var laidOutSize = CGSize.zero
    /// 刚出现时从 0 长出来（只一次；“减弱动态效果”时不长）
    private var intro = Intro()

    override var isFlipped: Bool { true }
    /// 纯展示：点击、悬停都交给外面的 SwiftUI 视图
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.masksToBounds = true
        fill.opacity = 0
        layer?.addSublayer(fill)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(color: NSColor, axis: Axis, cornerRadius: CGFloat?, minLength: CGFloat) {
        let geometryChanged = axis != self.axis || cornerRadius != self.cornerRadius || minLength != self.minLength
        let colorChanged = color != self.color
        self.axis = axis
        self.cornerRadius = cornerRadius
        self.minLength = minLength
        self.color = color
        if colorChanged { applyColors() }
        if geometryChanged { apply(animated: false) }
    }

    func setFraction(_ value: CGFloat, animated: Bool) {
        guard abs(value - fraction) > 0.0005 else { return }
        let first = fraction < 0
        fraction = value
        if first { intro.allowed = animated }
        if intro.ready(self, fraction: fraction) {
            apply(animated: true, fromZero: true)
            return
        }
        apply(animated: animated && !first && window != nil)
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        // 第一次有了位置和大小：从 0 长到现在的值
        if intro.ready(self, fraction: fraction) {
            apply(animated: true, fromZero: true)
        } else {
            apply(animated: false)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private func applyColors() {
        TickLayers.withoutActions {
            fill.colors = [TickLayers.resolve(color, in: self, alpha: 0.55), TickLayers.resolve(color, in: self)]
        }
    }

    /// 视图是翻转的（原点在左上、y 向下），子图层的坐标跟着视图走
    private func apply(animated: Bool, fromZero: Bool = false) {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let f = max(0, fraction)
        let horizontal = axis == .horizontal
        let full = horizontal ? size.width : size.height
        let thickness = horizontal ? size.height : size.width
        let length = f <= 0 ? 0 : min(full, max(minLength, full * f))
        let key = horizontal ? "bounds.size.width" : "bounds.size.height"
        let from: Any? = fromZero ? NSNumber(value: 0) : TickLayers.shown(fill, key)
        if window != nil, size.width > 0, size.height > 0 { intro.done = true }
        TickLayers.withoutActions {
            // 横条从左边长出来，竖条从底边长出来：锚点钉在那一边，只改长度
            fill.anchorPoint = horizontal ? CGPoint(x: 0, y: 0.5) : CGPoint(x: 0.5, y: 1)
            fill.position = horizontal ? CGPoint(x: 0, y: size.height / 2) : CGPoint(x: size.width / 2, y: size.height)
            fill.cornerRadius = min(cornerRadius ?? thickness / 2, thickness / 2)
            fill.startPoint = horizontal ? CGPoint(x: 0, y: 0.5) : CGPoint(x: 0.5, y: 1)
            fill.endPoint = horizontal ? CGPoint(x: 1, y: 0.5) : CGPoint(x: 0.5, y: 0)
            if !animated { fill.removeAllAnimations() }
            fill.bounds = CGRect(x: 0, y: 0, width: horizontal ? length : size.width, height: horizontal ? size.height : length)
            // 空的时候整段藏起来；从 0 长出来的那一下也是从 0 长度开始，不会闪
            fill.opacity = f <= 0 ? 0 : 1
            if animated { TickLayers.animate(fill, key, from: from, to: length) }
        }
    }
}

// MARK: - 圆环

/// 进度圆环的弧：沿弧的同色渐变（尾部淡、头部亮）+ 头上的光点，和 RingArc 画出来的一样。
/// 轨道（整圈底色）由外面画
struct TickRingArc: View {
    var fraction: Double
    var lineWidth: CGFloat
    var color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RingLayer(fraction: min(1, max(0.01, fraction.isFinite ? fraction : 0)), lineWidth: lineWidth, color: NSColor(color),
                  animated: !reduceMotion)
    }
}

private struct RingLayer: NSViewRepresentable {
    var fraction: Double
    var lineWidth: CGFloat
    var color: NSColor
    var animated: Bool

    func makeNSView(context: Context) -> RingLayerView { RingLayerView() }

    func updateNSView(_ v: RingLayerView, context: Context) {
        v.configure(color: color, lineWidth: lineWidth)
        v.setFraction(CGFloat(fraction), animated: animated && !context.transaction.disablesAnimations)
    }
}

final class RingLayerView: NSView {
    /// 弧的形状（当遮罩用）：从 12 点方向顺时针
    private let arc = CAShapeLayer()
    /// 被弧遮住的那一层，里面是锥形渐变
    private let arcHost = CALayer()
    private let gradient = CAGradientLayer()
    /// 带着光点转的那一层
    private let spinner = CALayer()
    private let dot = CALayer()
    private var fraction: CGFloat = -1
    private var color = NSColor.clear
    private var lineWidth: CGFloat = 0
    private var laidOutSize = CGSize.zero
    private var intro = Intro()

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // 描边的中线在圆上（半径 = 边长的一半），圆头和光点的光晕会伸出视图一点，不能裁掉
        layer?.masksToBounds = false
        gradient.type = .conic
        arc.fillColor = nil
        arc.strokeColor = CGColor(gray: 0, alpha: 1)
        arc.lineCap = .round
        arcHost.addSublayer(gradient)
        arcHost.mask = arc
        spinner.addSublayer(dot)
        layer?.addSublayer(arcHost)
        layer?.addSublayer(spinner)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(color: NSColor, lineWidth: CGFloat) {
        let widthChanged = lineWidth != self.lineWidth
        let colorChanged = color != self.color
        self.color = color
        self.lineWidth = lineWidth
        if colorChanged { applyColors() }
        if widthChanged { layoutLayers() }
    }

    func setFraction(_ value: CGFloat, animated: Bool) {
        guard abs(value - fraction) > 0.0005 else { return }
        let first = fraction < 0
        fraction = value
        if first { intro.allowed = animated }
        if laidOutSize.width > 0, intro.ready(self, fraction: fraction) {
            applyFraction(animated: true, fromZero: true)
            return
        }
        applyFraction(animated: animated && !first && window != nil)
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        layoutLayers()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    private var radius: CGFloat { min(bounds.width, bounds.height) / 2 }

    /// 圆头会伸出起点一点：渐变从起点前面这么多度开始，免得尾巴上露出一个亮头（和 RingArc 一样）
    private var capDegrees: CGFloat { lineWidth / 2 / max(radius, 1) * 180 / .pi + 2 }

    private func applyColors() {
        TickLayers.withoutActions {
            let full = TickLayers.resolve(color, in: self)
            gradient.colors = [TickLayers.resolve(color, in: self, alpha: 0.3), full, full]
            dot.backgroundColor = full
            dot.shadowColor = full
        }
    }

    private func layoutLayers() {
        let size = bounds.size
        guard size.width > 0, size.height > 0, lineWidth > 0 else { return }
        let r = radius
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        // 往外多留一圈，装得下伸出去的半个线宽
        let pad = lineWidth
        let box = CGRect(x: center.x - r - pad, y: center.y - r - pad, width: (r + pad) * 2, height: (r + pad) * 2)
        let local = CGPoint(x: box.width / 2, y: box.height / 2)
        TickLayers.withoutActions {
            arcHost.frame = box
            arc.frame = arcHost.bounds
            // 坐标是 y 向下的：从 -90°（正上方）开始，角度增大就是顺时针
            let path = CGMutablePath()
            path.addArc(center: local, radius: r, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: false)
            arc.path = path
            arc.lineWidth = lineWidth
            gradient.bounds = arcHost.bounds
            gradient.position = local
            // 锥形渐变：从中心出发，起始方向指向 endPoint，顺时针扫一圈。起始方向 = 正上方再往回退 capDegrees
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            gradient.setAffineTransform(CGAffineTransform(rotationAngle: -capDegrees * .pi / 180))
            spinner.bounds = CGRect(origin: .zero, size: size)
            spinner.position = center
            dot.bounds = CGRect(x: 0, y: 0, width: lineWidth, height: lineWidth)
            dot.cornerRadius = lineWidth / 2
            dot.position = CGPoint(x: center.x, y: center.y - r)
            dot.shadowOffset = .zero
            dot.shadowRadius = lineWidth * 0.8
        }
        // 第一次有了位置和大小：从 0 转到现在的值
        applyFraction(animated: intro.ready(self, fraction: fraction), fromZero: true)
    }

    private func applyFraction(animated: Bool, fromZero: Bool = false) {
        guard fraction >= 0, laidOutSize.width > 0 else { return }
        if window != nil { intro.done = true }
        let f = fraction
        let sweep = 360 * f
        let cap = capDegrees
        // 渐变从“起点前面 cap 度”淡色开始，到弧的头上变成实色（快满一圈时别越过起点）
        let head = NSNumber(value: Double((min(sweep, 360 - cap) + cap) / 360))
        let locations: [NSNumber] = [0, head, 1]
        let angle = f * 2 * .pi
        let glow = Float(0.2 + 0.6 * f)
        let zeroHead = NSNumber(value: Double(cap / 360))
        let was: (Any?, Any?, Any?, Any?) = fromZero && animated
            ? (NSNumber(value: 0), [0, zeroHead, 1] as [NSNumber], NSNumber(value: 0), NSNumber(value: 0.2))
            : (TickLayers.shown(arc, "strokeEnd"), TickLayers.shown(gradient, "locations"),
               TickLayers.shown(spinner, "transform.rotation.z"), TickLayers.shown(dot, "shadowOpacity"))
        TickLayers.withoutActions {
            if !animated {
                for l in [arc, gradient, spinner, dot] as [CALayer] { l.removeAllAnimations() }
            }
            arc.strokeEnd = f
            gradient.locations = locations
            spinner.setValue(angle, forKeyPath: "transform.rotation.z")
            dot.shadowOpacity = glow
            if animated {
                TickLayers.animate(arc, "strokeEnd", from: was.0, to: f)
                TickLayers.animate(gradient, "locations", from: was.1, to: locations)
                TickLayers.animate(spinner, "transform.rotation.z", from: was.2, to: angle)
                TickLayers.animate(dot, "shadowOpacity", from: was.3, to: glow)
            }
        }
    }
}
