import SwiftUI
import PomeloCore

// 从 UI Moments（https://github.com/guanmo-ai/ui-moments，MIT，© 2026 guanmo-ai）
// 移植的原生 SwiftUI 控件。原作是 HTML/CSS/JS，这里按其尺寸、令牌和缓动重写：
//   MomentCard      ← .ui-item（舞台 + 底部标题条）
//   LeafTabs        ← Leaf Tabs（滑动叶片分段控件）
//   CategoryTabs    ← 画廊顶部分类标签（等宽计数 + 2px 下划线）
//   InkToggleStyle  ← Ink Switch（墨滴开关）
//   HoldToConfirm   ← Hold to Confirm（长按确认）
//   BreathOrb       ← Breath Orb（呼吸球）
//   TideProgress    ← Tide Progress（潮汐进度）

// MARK: - 卡片

/// 卡片：ui-moments 的 16 圆角卡片，表面换成液态玻璃（见 Glass.swift）；
/// 悬停时描边变亮并出现投影（不跟随鼠标发光）
struct MomentCardStyle: ViewModifier {
    var cornerRadius: CGFloat = 16
    var hoverable = false
    @State private var hover = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .clipShape(shape)
            .glassPanel(cornerRadius: cornerRadius)
            .overlay(shape.strokeBorder(Theme.line2.opacity(hover ? 1 : 0), lineWidth: 1))
            .shadow(color: Theme.shade(hover ? 0.45 : 0.22), radius: hover ? 18 : 10, y: hover ? 12 : 6)
            .animation(Motion.ease, value: hover)
            .onHover { if hoverable { hover = $0 } }
    }
}

extension View {
    func momentCard(cornerRadius: CGFloat = 16, hoverable: Bool = false) -> some View {
        modifier(MomentCardStyle(cornerRadius: cornerRadius, hoverable: hoverable))
    }
}

/// 完整的 ui-moments 卡片：上半部分是 #161618 的“舞台”，下面一条标题栏（标题 14/630 + 灰色说明 + 右侧附件）
struct MomentCard<Stage: View, Accessory: View>: View {
    let title: String
    var subtitle: String?
    var stagePadding: CGFloat
    let stage: Stage
    let accessory: Accessory

    init(title: String, subtitle: String? = nil, stagePadding: CGFloat = 16,
         @ViewBuilder stage: () -> Stage, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.stagePadding = stagePadding
        self.stage = stage()
        self.accessory = accessory()
    }

    var body: some View {
        VStack(spacing: 0) {
            stage
                .padding(stagePadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Theme.overlay(0.035))
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.geist(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    if let subtitle {
                        Text(subtitle).font(.geist(11)).foregroundStyle(Theme.ink3).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                accessory
            }
            .padding(.horizontal, 13)
            .frame(minHeight: 58)
        }
        .momentCard(hoverable: true)
    }
}

extension MomentCard where Accessory == EmptyView {
    init(title: String, subtitle: String? = nil, stagePadding: CGFloat = 16, @ViewBuilder stage: () -> Stage) {
        self.init(title: title, subtitle: subtitle, stagePadding: stagePadding, stage: stage) { EmptyView() }
    }
}

/// 小号等宽眉标（ui-moments 的 .eyebrow：Geist Mono 11/500，字距 .1em，--c-fg-3）
struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.geistMono(10.5, .medium))
            .tracking(1.1)
            .foregroundStyle(Theme.ink3)
    }
}

// MARK: - Leaf Tabs（分段控件）

/// 灰色轨道里滑动的“叶片”（带回弹的 spring 曲线）
struct LeafTabs<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var itemWidth: CGFloat? = nil
    /// 选中的那块用主题色实心填充（菜单栏面板里和旁边的主题色小胶囊一致）；默认是玻璃叶片
    var accentThumb = false
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = option.0 == selection
                Button {
                    guard !selected else { return }
                    withAnimation(Motion.spring(0.52)) { selection = option.0 }
                } label: {
                    Text(option.1)
                        .font(.geist(12, selected ? .semibold : .medium))
                        .foregroundStyle(selected ? (accentThumb ? Theme.onAccent : Theme.ink) : Theme.ink3)
                        // 字重直接换，只有底下的滑块做过渡（见 snapsFontWeight）
                        .snapsFontWeight(on: selected)
                        .padding(.horizontal, itemWidth == nil ? 11 : 0)
                        .frame(width: itemWidth, height: 24)
                        .background {
                            if selected {
                                Group {
                                    if accentThumb {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.accent)
                                    } else {
                                        LeafThumb()
                                    }
                                }
                                .matchedGeometryEffect(id: "leaf", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                        .animation(Motion.ease.delay(0.1), value: selected)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .background(RoundedRectangle(cornerRadius: 9.5, style: .continuous).fill(Theme.rail))
    }
}

/// 叶片分段控件里滑动的那块：macOS 26+ 是可交互的液态玻璃，更早的系统是浮起的实色块
private struct LeafThumb: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        if #available(macOS 26.0, *) {
            shape.fill(Theme.raised.opacity(0.5))
                .glassEffect(.regular.interactive(), in: shape)
                .shadow(color: Theme.shade(0.3), radius: 6, y: 3)
        } else {
            shape.fill(Theme.raised)
                .shadow(color: Theme.shade(0.5), radius: 1, y: 1)
                .shadow(color: Theme.shade(0.35), radius: 8, y: 4)
        }
    }
}

// MARK: - 分类标签（下划线）

/// 画廊顶部那排分类：灰字，选中变白加粗，下方 2px 白色短线滑动；可带等宽计数
struct CategoryTabs<Value: Hashable>: View {
    let options: [(Value, String, Int?)]
    @Binding var selection: Value
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 22) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let selected = option.0 == selection
                Button {
                    withAnimation(Motion.spring(0.4)) { selection = option.0 }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(option.1).font(.geist(13.5, selected ? .semibold : .regular))
                        if let count = option.2 {
                            Text("\(count)").font(.geistMono(10.5)).foregroundStyle(selected ? Theme.accent : Theme.ink3)
                        }
                    }
                    .foregroundStyle(selected ? Theme.ink : Theme.ink3)
                    // 字重直接换，只有下划线做过渡（见 snapsFontWeight）
                    .snapsFontWeight(on: selected)
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        if selected {
                            RoundedRectangle(cornerRadius: 1).fill(Theme.accent).frame(height: 2)
                                .matchedGeometryEffect(id: "underline", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 40)
    }
}

// MARK: - Ink Switch（墨滴开关）

/// 关：灰色轨道 + 浮起的圆钮，钮心有一滴墨；开：墨水从钮的位置以圆形扩散填满轨道，墨滴缩回
/// 原作 84×46，这里按高度等比缩放
struct InkToggleStyle: ToggleStyle {
    var height: CGFloat = 22
    /// true：标签靠左、开关推到最右（表单行）；false：标签紧挨开关
    var fill = false

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) {
            configuration.label
            if fill { Spacer(minLength: 0) }
            InkSwitch(isOn: configuration.$isOn, height: height)
        }
        // 读屏和“全键盘控制”把这一整行当成一个系统开关：念这一行的标签和开 / 关，按一下就切换。
        // 里面的 Toggle 写明用系统样式，免得又套回这个样式
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

/// 不加任何装饰的按钮样式：样子完全由内容自己画（墨滴开关）。用按钮而不是点按手势，
/// 是为了在系统设置里打开“键盘导航”后能用 Tab 选中、按空格触发
struct BareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// 同上，但样子由 face 按“是不是正按着”现画（墨滴开关按住时圆钮拉长）
struct PressFaceStyle<Face: View>: ButtonStyle {
    let face: (Bool) -> Face
    func makeBody(configuration: Configuration) -> some View { face(configuration.isPressed) }
}

struct InkSwitch: View {
    @Binding var isOn: Bool
    var height: CGFloat = 22
    /// 单独摆着（旁边没有 Toggle 的标签）时，读屏念的名字
    var label: String? = nil
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false

    var body: some View {
        // 是个按钮：键盘导航能选中（Tab）、空格切换；停用时系统不会触发它。
        // 样子交给按钮样式画，才拿得到“正按着”：按住时圆钮被拉长一点，像被手指压扁
        Button { isOn.toggle() } label: { EmptyView() }
            .buttonStyle(PressFaceStyle { pressed in face(pressed: pressed) })
            .onHover { hover = $0 && enabled }
            .animation(Motion.ease, value: hover)
            // 单独使用时，读屏把它当成一个系统开关（放在 InkToggleStyle 里时由那一整行代表）
            .accessibilityRepresentation {
                Toggle(isOn: $isOn) { Text(verbatim: label ?? "") }.toggleStyle(.switch)
            }
    }

    private func face(pressed: Bool) -> some View {
        let k = height / 46
        let width = 84 * k
        let knob = 36 * k
        let inset = 5 * k
        let travel = 38 * k
        // 按住时拉长的量：开着时往左拉（右边贴着），关着时往右拉
        let stretch = pressed && enabled ? 9 * k : 0
        return ZStack(alignment: .leading) {
            Capsule().fill(Theme.rail)
            // 墨水：以圆钮中心为圆心扩散（clip-path: circle(0 at 23px) → circle(80px at 61px)）
            Circle()
                .fill(Theme.accent)
                .frame(width: isOn ? 160 * k : 0.1, height: isOn ? 160 * k : 0.1)
                .position(x: isOn ? 61 * k : 23 * k, y: height / 2)
                .animation(isOn ? .timingCurve(0.16, 1, 0.3, 1, duration: 0.5) : .easeIn(duration: 0.22), value: isOn)
            Capsule()
                .fill(Theme.raised)
                .frame(width: knob + stretch, height: knob)
                .overlay {
                    // 钮心的墨滴（上宽下窄的水滴）
                    Ellipse()
                        .fill(Theme.accent)
                        .frame(width: 12 * k, height: 12 * k)
                        .scaleEffect(isOn ? 0.001 : 1)
                        .animation(isOn ? .easeIn(duration: 0.22) : Motion.spring(0.42).delay(0.26), value: isOn)
                }
                .shadow(color: Theme.shade(0.5), radius: 1, y: 1)
                .shadow(color: Theme.shade(0.35), radius: 8, y: 4)
                .overlay(Capsule().stroke(Theme.accentSoft, lineWidth: hover ? 4 * k * 2 : 0).padding(-2 * k))
                .offset(x: inset + (isOn ? travel - stretch : 0))
                .animation(Motion.spring(0.52), value: isOn)
                .animation(pressed ? Motion.press : Motion.release, value: pressed)
        }
        .frame(width: width, height: height)
        .clipShape(Capsule())
        .opacity(enabled ? 1 : 0.4)
        .contentShape(Capsule())
        // 键盘选中时的焦点环跟着胶囊的形状
        .contentShape(.focusEffect, Capsule())
    }
}

// MARK: - Hold to Confirm（长按确认）

/// 按住 1.1 秒才执行：按住时左侧开始填充，过半后标签轻微颤动；
/// 完成后按钮收成圆形并画出对勾。提前松手会回弹，并提示“继续按住”。
/// 键盘也一样：系统设置里开着“键盘导航”时能用 Tab 选中，按住空格或回车约 1 秒确认，提前松开就回弹。
struct HoldToConfirm: View {
    let title: String
    var symbol: String = "trash"
    var duration: Double = 1.1
    var width: CGFloat = 168
    var disabled = false
    let action: () -> Void

    @State private var progress: CGFloat = 0
    @State private var holding = false
    @State private var done = false
    @State private var tremble = false
    @State private var hint: String?
    @State private var startedAt = Date.distantPast
    @State private var finishTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Capsule().fill(done ? Theme.accent : Theme.raised)
            GeometryReader { g in
                Rectangle().fill(Theme.accent.opacity(0.32))
                    .frame(width: g.size.width * progress)
            }
            .opacity(done ? 0 : 1)
            HStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                Text(title).font(.geist(13.5, .semibold))
            }
            .foregroundStyle(Theme.ink)
            .offset(x: tremble ? 0.6 : 0)
            .opacity(done ? 0 : 1)
            .blur(radius: done ? 3 : 0)
            CheckStroke()
                .trim(from: 0, to: done ? 1 : 0)
                .stroke(Theme.onAccent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                .frame(width: 20, height: 20)
                .animation(Motion.easeSlow.delay(0.2), value: done)
        }
        .frame(width: done ? 40 : width, height: 40)
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Theme.accent.opacity(done ? 0 : 0.6), lineWidth: 1))
        .scaleEffect(holding ? 0.965 : 1)
        .animation(Motion.spring(0.55), value: done)
        .animation(Motion.spring(0.25), value: holding)
        .opacity(disabled ? 0.4 : 1)
        .overlay(alignment: .top) {
            if let hint {
                Text(hint).font(.geist(11.5)).foregroundStyle(Theme.ink3).fixedSize()
                    .offset(y: -20)
                    .transition(.opacity)
            }
        }
        .contentShape(Capsule())
        .contentShape(.focusEffect, Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !holding { start() } }
                .onEnded { _ in release() }
        )
        .allowsHitTesting(!disabled && !done)
        // 键盘：按下开始计时，松开就回弹（和鼠标按住、松手一样）；按住期间系统发来的重复按键不算
        .focusable(!disabled, interactions: .activate)
        .onKeyPress(keys: [.space, .return], phases: [.down, .repeat, .up]) { press in
            if press.phase == .down {
                if !holding { start() }
            } else if press.phase == .up {
                release()
            }
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityHint("按住约 1 秒确认")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { complete() }
    }

    private func start() {
        guard !done, !disabled else { return }
        holding = true
        startedAt = Date()
        withAnimation(.timingCurve(0.45, 0, 0.6, 1, duration: duration * Double(1 - progress))) { progress = 1 }
        finishTask?.cancel()
        finishTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(duration * 0.55))
            guard !Task.isCancelled else { return }
            withAnimation(.linear(duration: 0.055).repeatForever(autoreverses: true)) { tremble = true }
            try? await Task.sleep(for: .seconds(duration * 0.45))
            guard !Task.isCancelled else { return }
            complete()
        }
    }

    private func release() {
        guard holding else { return }
        holding = false
        finishTask?.cancel()
        withAnimation(.linear(duration: 0.01)) { tremble = false }
        withAnimation(Motion.spring(0.45)) { progress = 0 }
        if Date().timeIntervalSince(startedAt) < 0.24 { say(L("继续按住以确认")) }
    }

    private func complete() {
        holding = false
        withAnimation(.linear(duration: 0.01)) { tremble = false }
        done = true
        progress = 1
        action()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            done = false
            withAnimation(Motion.ease) { progress = 0 }
        }
    }

    private func say(_ text: String) {
        withAnimation(Motion.ease) { hint = text }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(Motion.ease) { if hint == text { hint = nil } }
        }
    }
}

/// 对勾路径（M5 12.5 l4.5 4.5 L19 7.5，24×24 视框）
struct CheckStroke: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        var p = Path()
        p.move(to: CGPoint(x: 5 * sx, y: 12.5 * sy))
        p.addLine(to: CGPoint(x: 9.5 * sx, y: 17 * sy))
        p.addLine(to: CGPoint(x: 19 * sx, y: 7.5 * sy))
        return p
    }
}

// MARK: - Breath Orb（呼吸球）

/// 中心实心墨点 + 两圈淡色细环，8 秒一呼一吸（scale .62 ↔ 1，ease-in-out），三层错开 0.25s。
/// 三层各自是一个图层，呼吸交给 Core Animation（见 LayerLoop），停在这一页时 App 不用每帧重画。
struct BreathOrb: View {
    var size: CGFloat = 130
    /// 中心实心球的呼吸幅度（上面放文字时调小）
    var coreRange: ClosedRange<CGFloat> = 0.62...1
    /// 中心球用彩色液态玻璃（放文字的大按钮用）
    var glassCore = false
    /// 整体缩放（按钮悬停 / 按下的反馈；SwiftUI 的 scaleEffect 对图层视图不起作用，所以从这里传）
    var scale: CGFloat = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            layer(diameter: size * 1.12, range: 0.62...1, delay: 0.5) {
                Circle().strokeBorder(Theme.accent.opacity(0.22), lineWidth: 1.5)
            }
            layer(diameter: size, range: 0.62...1, delay: 0.25) {
                Circle().strokeBorder(Theme.accent.opacity(0.5), lineWidth: 1.5)
            }
            if glassCore {
                // 很亮的主题色（奶蛙的奶条黄等）在深色下半透明会发浑，和浅色外观一样用接近实色
                let solid = scheme == .light || ThemeAccent.current.prefersDarkText
                // 四周留出投影的位置
                layer(diameter: size * 0.52, range: coreRange, delay: 0, margin: 34) {
                    Circle().fill(Theme.accent.opacity(solid ? 0.82 : 0.55))
                        .glassCircle(tint: Theme.accent.opacity(solid ? 0.9 : 0.7), interactive: true)
                        .shadow(color: Theme.accent.opacity(0.45), radius: 24)
                }
            } else {
                layer(diameter: size * 0.52, range: coreRange, delay: 0) { Circle().fill(Theme.accent) }
            }
        }
        .frame(width: size * 1.12, height: size * 1.12)
        .allowsHitTesting(false)
    }

    private func layer(diameter: CGFloat, range: ClosedRange<CGFloat>, delay: Double, margin: CGFloat = 0,
                       @ViewBuilder shape: @escaping () -> some View) -> some View {
        let side = diameter + margin * 2
        // 整体缩放按整个球的中心来：每一层都以自己的中心缩放，三层同心，效果一样
        return LayerLoop([.breathe(from: range.lowerBound, to: range.upperBound, duration: 4, delay: delay)],
                         width: side, height: side, scale: scale) {
            shape().frame(width: diameter, height: diameter).frame(width: side, height: side)
        }
        .frame(width: side, height: side)
    }
}

// MARK: - Tide Progress（潮汐进度）

/// 圆形容器里的水面：两层正弦波（后层淡、前层实），水位用弹簧逼近目标；
/// 百分比文字在水面上下分别是白字 / 黑字
struct TideProgress: View {
    var fraction: Double
    var size: CGFloat = 116
    var label: String? = nil
    @State private var sim = TideSim()
    @Environment(\.windowOnScreen) private var onScreen

    var body: some View {
        // 窗口不在屏幕上时停下来（看不见还每秒画 30 次没有意义）
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !onScreen)) { ctx in
            let _ = sim.step(to: fraction, now: ctx.date)
            Canvas { context, canvasSize in
                let s = canvasSize.width
                let level = sim.level
                let amp = level <= 0.002 || level >= 0.998 ? 0 : sim.slosh
                let tilt = max(-0.25, min(0.25, sim.velocity * 0.5))
                func surface(_ offset: Double, _ amplitude: Double, _ tilt: Double) -> Path {
                    var p = Path()
                    let base = s * (1 - level)
                    p.move(to: CGPoint(x: 0, y: s))
                    var x = 0.0
                    while x <= s {
                        let t = x / s
                        p.addLine(to: CGPoint(x: x, y: base + sin(t * .pi * 2.2 + sim.phase + offset) * amplitude * s + (t - 0.5) * tilt * s))
                        x += 2
                    }
                    p.addLine(to: CGPoint(x: s, y: s))
                    p.closeSubpath()
                    return p
                }
                let text = label ?? "\(Int((level * 100).rounded()))%"
                let font = Font.geist(s * 0.2, .semibold)
                context.fill(surface(1.6, amp * 0.8, -tilt * 0.6), with: .color(Theme.accentSoft))
                context.draw(Text(text).font(font).foregroundColor(Theme.ink), at: CGPoint(x: s / 2, y: s / 2 + 1))
                let front = surface(0, amp, tilt)
                context.fill(front, with: .color(Theme.accent))
                context.clip(to: front)
                context.draw(Text(text).font(font).foregroundColor(Theme.onAccent), at: CGPoint(x: s / 2, y: s / 2 + 1))
            }
        }
        .frame(width: size, height: size)
        .background(Circle().fill(Theme.raised))
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1))
        .shadow(color: Theme.shade(0.5), radius: 1, y: 1)
        .shadow(color: Theme.shade(0.35), radius: 12, y: 8)
    }
}

/// 原作的水位弹簧：a = 46·(target − level) − 10.5·v
final class TideSim {
    var level = 0.0, velocity = 0.0, slosh = 0.02, phase = 0.0
    private var last: Date?

    func step(to target: Double, now: Date) {
        // 第一帧直接落在目标水位，之后用弹簧追随
        guard let previous = last else { last = now; level = target; return }
        let dt = min(0.034, now.timeIntervalSince(previous))
        last = now
        guard dt > 0 else { return }
        let a = 46 * (target - level) - 10.5 * velocity
        velocity += a * dt
        level = max(0, min(1, level + velocity * dt))
        slosh += (0.016 + min(0.09, abs(velocity) * 0.22) - slosh) * min(1, dt * 3.2)
        phase += dt * (2.2 + abs(velocity) * 6)
    }
}

// MARK: - 调试：控件一览（只用于 -PomeloRenderMonitor 离屏渲染）

struct ControlsGallery: View {
    @State private var on = true
    @State private var off = false
    @State private var tab = 1
    @State private var cat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            CategoryTabs(options: [(0, "全部", 36), (1, "核心", 6), (2, "动作", 6)], selection: $cat)  // l10n:keep 调试用的控件展示
            HStack(spacing: 16) {
                MomentCard(title: "Breath Orb", subtitle: "呼吸球") { HeroScanButton(title: "扫描") {}.frame(maxWidth: .infinity) }  // l10n:keep 调试用的控件展示
                    .frame(width: 280, height: 330)
                MomentCard(title: "Tide Progress", subtitle: "潮汐进度") { TideProgress(fraction: 0.62).frame(maxWidth: .infinity, maxHeight: .infinity) }  // l10n:keep 调试用的控件展示
                    .frame(width: 220, height: 330)
                MomentCard(title: "Controls", subtitle: "开关 / 分段 / 长按") {  // l10n:keep 调试用的控件展示
                    VStack(alignment: .leading, spacing: 18) {
                        Toggle("墨滴开关", isOn: $on)  // l10n:keep 调试用的控件展示
                        Toggle("关闭状态", isOn: $off)  // l10n:keep 调试用的控件展示
                        LeafTabs(options: [(0, "1 秒"), (1, "2 秒"), (2, "5 秒")], selection: $tab)  // l10n:keep 调试用的控件展示
                        HoldToConfirm(title: "按住清理") {}  // l10n:keep 调试用的控件展示
                        HStack { Checkbox(state: .on) {}; Checkbox(state: .mixed) {}; Checkbox(state: .off) {}; Pill(text: "安全", color: Theme.ink); Pill(text: "需确认", color: Theme.warn) }  // l10n:keep 调试用的控件展示
                        HStack { PrimaryButton(title: "立即清理", symbol: "sparkles") {}; Button("取消") {} }  // l10n:keep 调试用的控件展示
                    }
                } accessory: {
                    Text("Details ↗").font(.geist(12, .medium)).foregroundStyle(Theme.ink3)
                }
                .frame(width: 300, height: 330)
            }
        }
        .padding(28)
        .background(GlassBackdrop())
    }
}

// MARK: - 细进度条

/// --rail 轨道上的墨水细条（替代系统 ProgressView，所有进度 / 占用条统一用它）
struct MeterBar: View {
    var fraction: Double
    var color: Color = Theme.accent
    var height: CGFloat = 4

    var body: some View {
        // 填充的那一段是 Core Animation 图层（TickLayers.swift）：这种条常常每次采样都在变，
        // 用 SwiftUI 的动画过渡的话每一帧都要在本进程里重画
        ZStack {
            Capsule().fill(Theme.rail)
            TickBarFill(fraction: fraction, color: color, minLength: height)
        }
        .frame(height: height)
    }
}
