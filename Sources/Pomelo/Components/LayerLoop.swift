import AppKit
import QuartzCore
import SwiftUI

// 循环动画（头像浮动、呼吸球…）交给 Core Animation。
//
// SwiftUI 自己的循环动画（repeatForever / phaseAnimator）每一帧都要在主线程把整个窗口的显示列表过一遍：
// 窗口里只要有一处在动，停在空闲页上也要占掉四分之一个核；窗口被别的窗口挡住时没有帧率限制，会涨到大半个核。
// 这里把要动的那一小块内容放进单独的图层，动作由系统渲染进程按图层变换来做，App 自己一帧都不用算。
// “减弱动态效果”打开、或者窗口不在屏幕上时，动作停掉。

/// 一个循环动作：图层在几个“姿势”之间来回（位移、旋转、缩放都绕 anchor 进行）
struct LoopMotion: Equatable {
    struct Pose: Equatable {
        /// 位移（点，向右 / 向下为正）
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        /// 旋转（度，顺时针为正）
        var degrees: CGFloat = 0
        var scaleX: CGFloat = 1
        var scaleY: CGFloat = 1
        var opacity: CGFloat = 1
    }

    var poses: [Pose]
    /// 每个姿势的时间点（0…1）；不给就均匀分布
    var keyTimes: [Double]? = nil
    /// 从第一个姿势走到最后一个的时长（autoreverses 时再原路返回，一个来回是两倍）
    var duration: Double
    var autoreverses = true
    var timing: CAMediaTimingFunctionName = .easeInEaseOut
    /// 开始前先等一会儿（期间停在第一个姿势）
    var delay: Double = 0
    /// 转动 / 缩放的中心（0…1，左上为原点）
    var anchor = UnitPoint.center
    var maxFPS: Float = 30

    static let none = LoopMotion(poses: [], duration: 0)

    /// 上下浮动、轻轻摆头
    static func bob(offset: CGFloat, degrees: CGFloat, duration: Double) -> LoopMotion {
        LoopMotion(poses: [Pose(dy: offset, degrees: -degrees), Pose(dy: -offset, degrees: degrees)], duration: duration)
    }

    /// 呼吸：在 from ↔ to 倍之间缩放
    static func breathe(from: CGFloat, to: CGFloat, duration: Double, delay: Double = 0) -> LoopMotion {
        LoopMotion(poses: [Pose(scaleX: from, scaleY: from), Pose(scaleX: to, scaleY: to)], duration: duration, delay: delay)
    }

    /// 底边不动：横向从 x.lowerBound 变到 x.upperBound 的同时，纵向从 y.upperBound 压到 y.lowerBound，
    /// 还可以从 degrees.upperBound 晃到 degrees.lowerBound（干饭时一压一弹、笑得一抖一抖）
    static func squash(x: ClosedRange<CGFloat>, y: ClosedRange<CGFloat>, degrees: ClosedRange<CGFloat> = 0...0,
                       duration: Double) -> LoopMotion {
        LoopMotion(poses: [Pose(degrees: degrees.upperBound, scaleX: x.lowerBound, scaleY: y.upperBound),
                           Pose(degrees: degrees.lowerBound, scaleX: x.upperBound, scaleY: y.lowerBound)],
                   duration: duration, anchor: .bottom, maxFPS: 60)
    }

    /// 隔一会儿左右快速晃几下（跺脚）
    static func stomp(offset: CGFloat, pause: Double, step: Double = 0.06) -> LoopMotion {
        let total = pause + step * 4
        return LoopMotion(poses: [0, 0, offset, -offset, offset, 0].map { Pose(dx: $0) },
                          keyTimes: [0, pause / total, (pause + step) / total, (pause + step * 2) / total,
                                     (pause + step * 3) / total, 1],
                          duration: total, autoreverses: false, maxFPS: 60)
    }

    /// 匀速转圈（每 15° 一个姿势：相邻姿势之间是直线过渡，隔得太远中心会晃）
    static func spin(duration: Double) -> LoopMotion {
        LoopMotion(poses: stride(from: 0, through: 360, by: 15).map { Pose(degrees: CGFloat($0)) },
                   duration: duration, autoreverses: false, timing: .linear)
    }

    /// 往下滑、变淡，然后瞬间回到起点再来一次（汗珠）
    static func drip(from: CGFloat, to: CGFloat, duration: Double) -> LoopMotion {
        LoopMotion(poses: [Pose(dy: from, opacity: 0.95), Pose(dy: to, opacity: 0)], duration: duration,
                   autoreverses: false, timing: .easeIn)
    }
}

/// 把内容放进单独的图层做循环动作。motions 从外到内最多两层（外层浮动、里层一压一弹这种组合）。
/// 内容在一个独立的宿主视图里，读不到外面的环境值（字体、前景色等要在内容里自己写明；深浅色跟着窗口，不受影响）。
/// SwiftUI 的 scaleEffect / rotationEffect 对 AppKit 视图不起作用，所以整体缩放（按钮悬停、按下的反馈）用 scale 传进来
struct LayerLoop<Content: View>: NSViewRepresentable {
    var motions: [LoopMotion]
    var width: CGFloat
    var height: CGFloat
    /// 整体缩放（带一点回弹地过渡过去）
    var scale: CGFloat = 1
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowOnScreen) private var onScreen

    init(_ motions: [LoopMotion], width: CGFloat, height: CGFloat, scale: CGFloat = 1,
         @ViewBuilder content: @escaping () -> Content) {
        self.motions = motions
        self.width = width
        self.height = height
        self.scale = scale
        self.content = content
    }

    func makeNSView(context: Context) -> LoopHostView { LoopHostView() }

    func updateNSView(_ v: LoopHostView, context: Context) {
        v.setContent(AnyView(content()))
        v.configure(motions, active: !reduceMotion && onScreen, freeze: context.environment.loopFreeze)
        v.setScale(scale, animated: !reduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LoopHostView, context: Context) -> CGSize? {
        CGSize(width: width, height: height)
    }
}

private struct LoopFreezeKey: EnvironmentKey {
    static let defaultValue: Double? = nil
}

extension EnvironmentValues {
    /// 调试截图用：把循环动作定在第几秒（nil = 正常播放）
    var loopFreeze: Double? {
        get { self[LoopFreezeKey.self] }
        set { self[LoopFreezeKey.self] = newValue }
    }
}

/// LayerLoop 的 AppKit 部分：几层“舞台”视图套着一个 SwiftUI 宿主视图，动画加在舞台的图层上。
/// 视图的图层归 AppKit 管，锚点固定在角上（改了也会被改回去），所以“绕某一点转 / 缩放”直接算成变换矩阵
final class LoopHostView: NSView {
    private final class Stage: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    /// 最外层：整体缩放（悬停 / 按下）
    private let scaler = Stage()
    private let outer = Stage()
    private let inner = Stage()
    private let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    private var motions: [LoopMotion] = []
    private var active = false
    private var freeze: Double?
    private var scale: CGFloat = 1
    private var laidOutSize: CGSize = .zero
    private var dirty = true

    override var isFlipped: Bool { true }
    /// 纯展示，点击穿过去交给外面的 SwiftUI 视图
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // 大小由外面给，内容不参与自动布局
        hosting.sizingOptions = []
        var parent: NSView = self
        for stage in [scaler, outer, inner] {
            stage.wantsLayer = true
            parent.addSubview(stage)
            parent = stage
        }
        parent.addSubview(hosting)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setContent(_ view: AnyView) {
        hosting.rootView = view
    }

    func configure(_ motions: [LoopMotion], active: Bool, freeze: Double? = nil) {
        guard motions != self.motions || active != self.active || freeze != self.freeze else { return }
        self.motions = motions
        self.active = active
        self.freeze = freeze
        dirty = true
        needsLayout = true
    }

    func setScale(_ value: CGFloat, animated: Bool) {
        guard abs(value - scale) > 0.0001 else { return }
        let old = scale
        scale = value
        guard let layer = scaler.layer, !dirty else { return }   // 还没摆好的话，apply() 里会按新的值设
        let from = layer.presentation()?.transform ?? Self.matrix(.init(scaleX: old, scaleY: old), anchor: .center, in: layer)
        let to = Self.matrix(.init(scaleX: value, scaleY: value), anchor: .center, in: layer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = to
        CATransaction.commit()
        guard animated else { return }
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: to)
        spring.damping = 14
        spring.stiffness = 220
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "scale")
    }

    override func layout() {
        super.layout()
        if abs(bounds.width - laidOutSize.width) > 0.5 || abs(bounds.height - laidOutSize.height) > 0.5 { dirty = true }
        if dirty { apply() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // 图层离开窗口时动画会被系统拿掉，回来后重新加上
        if window != nil {
            dirty = true
            needsLayout = true
        }
    }

    private func apply() {
        guard bounds.width > 0.5, bounds.height > 0.5 else { return }
        dirty = false
        laidOutSize = bounds.size
        let rect = CGRect(origin: .zero, size: bounds.size)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, stage) in [scaler, outer, inner].enumerated() {
            let motion = i >= 1 && i - 1 < motions.count ? motions[i - 1] : .none
            stage.frame = rect
            guard let layer = stage.layer else { continue }
            layer.removeAllAnimations()
            layer.opacity = 1
            layer.transform = i == 0 ? Self.matrix(.init(scaleX: scale, scaleY: scale), anchor: .center, in: layer)
                                     : CATransform3DIdentity
            guard active || freeze != nil, motion.poses.count > 1 else { continue }
            let move = CAKeyframeAnimation(keyPath: "transform")
            move.values = motion.poses.map { NSValue(caTransform3D: Self.matrix($0, anchor: motion.anchor, in: layer)) }
            layer.add(Self.timed(move, motion, freeze: freeze), forKey: "loop")
            if motion.poses.contains(where: { $0.opacity != 1 }) {
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = motion.poses.map { NSNumber(value: Double($0.opacity)) }
                layer.add(Self.timed(fade, motion, freeze: freeze), forKey: "fade")
            }
        }
        hosting.frame = rect
        CATransaction.commit()
    }

    /// 一个姿势对应的图层变换：绕 anchor 缩放、旋转，再位移。
    /// 图层的变换是绕它自己的锚点算的（AppKit 管的图层锚点在角上），所以先把 anchor 挪到锚点、变换完再挪回去
    private static func matrix(_ p: LoopMotion.Pose, anchor: UnitPoint, in layer: CALayer) -> CATransform3D {
        let size = layer.bounds.size
        let ax = size.width * (anchor.x - layer.anchorPoint.x), ay = size.height * (anchor.y - layer.anchorPoint.y)
        let t = CGAffineTransform(translationX: -ax, y: -ay)
            .concatenating(CGAffineTransform(scaleX: p.scaleX, y: p.scaleY))
            .concatenating(CGAffineTransform(rotationAngle: p.degrees * .pi / 180))
            .concatenating(CGAffineTransform(translationX: ax + p.dx, y: ay + p.dy))
        return CATransform3DMakeAffineTransform(t)
    }

    private static func timed(_ a: CAKeyframeAnimation, _ m: LoopMotion, freeze: Double?) -> CAKeyframeAnimation {
        if let keyTimes = m.keyTimes { a.keyTimes = keyTimes.map { NSNumber(value: $0) } }
        a.timingFunctions = Array(repeating: CAMediaTimingFunction(name: m.timing), count: max(1, m.poses.count - 1))
        a.duration = m.duration
        a.autoreverses = m.autoreverses
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: m.maxFPS, preferred: m.maxFPS)
        if let freeze {
            // 调试截图：定在第 freeze 秒
            a.speed = 0
            a.timeOffset = max(0, freeze - m.delay)
        } else if m.delay > 0 {
            a.beginTime = CACurrentMediaTime() + m.delay
            a.fillMode = .backwards
        }
        return a
    }
}
