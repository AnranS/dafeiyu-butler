import AppKit
import PomeloCore
import QuartzCore
import SwiftUI

// 电源的流向：适配器 → 整机 → 电池，三个小圆点之间两条流动的虚线。
// 接着电源在充电：适配器流向整机、整机流向电池；用电池时：电池流向整机，适配器那一段是灰的；台式机只有适配器 → 整机。
// 线越粗、流得越快，功率越大。流动是 Core Animation 的虚线相位动画（系统渲染进程去动），只在看得见时动，
// “减弱动态效果”时是静止的虚线。

struct PowerFlowView: View {
    let power: PowerStat
    var hasBattery: Bool
    var batteryLevel: Int?
    var large = false
    /// 小一号（菜单栏面板的小块里）
    var compact = false

    var body: some View {
        let node: CGFloat = large ? 28 : compact ? 17 : 22
        HStack(alignment: .top, spacing: 0) {
            nodeView(symbol: "powerplug.fill", color: power.onAC ? Theme.amber : Theme.ink4, value: power.adapter,
                     caption: power.onAC ? nil : L("未接"), size: node)
            FlowLine(watts: power.adapter ?? (hasBattery ? 0 : power.system ?? 0), direction: power.onAC ? 1 : 0,
                     color: Theme.amber, large: large)
                .frame(height: node)
            nodeView(symbol: "cpu", color: Theme.cpu, value: power.system, caption: nil, size: node)
            if hasBattery {
                FlowLine(watts: abs(power.battery ?? 0), direction: power.charging ? 1 : power.discharging ? -1 : 0,
                         color: power.discharging ? Theme.warn : Theme.battery, large: large)
                    .frame(height: node)
                nodeView(symbol: batterySymbol, color: power.discharging ? Theme.warn : Theme.battery,
                         value: power.battery.map { abs($0) < 0.05 ? 0 : $0 }, caption: nil, size: node, signed: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText))
    }

    private var batterySymbol: String {
        if power.charging { return "battery.100percent.bolt" }
        switch batteryLevel ?? 75 {
        case 76...: return "battery.100percent"
        case 51...: return "battery.75percent"
        case 26...: return "battery.50percent"
        default: return "battery.25percent"
        }
    }

    private func nodeView(symbol: String, color: Color, value: Double?, caption: String?, size: CGFloat, signed: Bool = false) -> some View {
        VStack(spacing: compact ? 2 : 3) {
            ZStack {
                Circle().fill(color.opacity(0.14))
                Circle().strokeBorder(color.opacity(0.4), lineWidth: 1)
                Image(systemName: symbol).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(color)
            }
            .frame(width: size, height: size)
            Text(verbatim: caption ?? value.map { Self.watts($0, signed: signed) } ?? "—")
                .font(.geistMono(large ? 10.5 : compact ? 9 : 9.5, .medium)).foregroundStyle(caption == nil ? Theme.ink2 : Theme.ink4)
                .lineLimit(1).fixedSize()
        }
        .frame(minWidth: size + 8)
    }

    /// “31W”“4.2W”“+15W”
    static func watts(_ w: Double, signed: Bool = false) -> String {
        let sign = signed && w > 0.05 ? "+" : ""
        return sign + (abs(w) < 10 ? String(format: "%.1fW", w) : String(format: "%.0fW", w))
    }

    private var accessibilityText: String {
        var parts: [String] = []
        if let a = power.adapter { parts.append(L("适配器 \(Self.watts(a))")) }
        if let s = power.system { parts.append(L("整机 \(Self.watts(s))")) }
        if let b = power.battery { parts.append(b > 0.1 ? L("充电 \(Self.watts(b))") : b < -0.1 ? L("放电 \(Self.watts(-b))") : L("电池不充不放")) }
        return parts.joined(separator: L("，"))
    }
}

/// 两个点之间的一段流动虚线。direction：1 往右流，-1 往左流，0 不流（灰的）
private struct FlowLine: View {
    let watts: Double
    let direction: Int
    let color: Color
    var large = false
    @Environment(\.windowOnScreen) private var onScreen
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 线宽：0 瓦 1 点，越大越粗，最粗 3 点
    var width: CGFloat { direction == 0 ? 1 : CGFloat(1.2 + min(1.8, watts / 40)) }
    /// 虚线流一个周期的时间：功率越大越快
    var period: Double { max(0.35, 1.4 - min(1, watts / 60)) }

    var body: some View {
        let tint = direction == 0 ? Theme.ink4.opacity(0.6) : color
        Group {
            if TickLayers.drawsStatically {
                Canvas { ctx, size in
                    var p = Path()
                    p.move(to: CGPoint(x: 3, y: size.height / 2))
                    p.addLine(to: CGPoint(x: size.width - 3, y: size.height / 2))
                    ctx.stroke(p, with: .color(tint), style: StrokeStyle(lineWidth: width, lineCap: .round, dash: [0.1, 4.5]))
                }
            } else {
                FlowLineLayer(color: NSColor(tint), width: width, direction: direction, period: period,
                              active: onScreen && !reduceMotion && direction != 0)
            }
        }
        .frame(minWidth: large ? 28 : 16, maxWidth: .infinity)
    }
}

private struct FlowLineLayer: NSViewRepresentable {
    var color: NSColor
    var width: CGFloat
    var direction: Int
    var period: Double
    var active: Bool

    func makeNSView(context: Context) -> FlowLineView { FlowLineView() }

    func updateNSView(_ v: FlowLineView, context: Context) {
        v.configure(color: color, width: width, direction: direction, period: period, active: active)
    }
}

final class FlowLineView: NSView {
    private let line = CAShapeLayer()
    private var color = NSColor.clear
    private var width: CGFloat = 0
    private var direction = 0
    private var period: Double = 0
    private var active = false
    private var laidOutSize = CGSize.zero
    /// 一个虚线周期的长度（圆点 + 间隔）
    private let cycle: CGFloat = 4.6

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        line.fillColor = nil
        line.lineCap = .round
        line.lineDashPattern = [0.1, NSNumber(value: Double(cycle) - 0.1)]
        layer?.addSublayer(line)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(color: NSColor, width: CGFloat, direction: Int, period: Double, active: Bool) {
        let restart = direction != self.direction || active != self.active || abs(period - self.period) > 0.08
        let restyle = color != self.color || abs(width - self.width) > 0.05
        self.color = color
        self.width = width
        self.direction = direction
        self.period = period
        self.active = active
        if restyle { applyStyle() }
        if restart { animate() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { animate() }
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize else { return }
        laidOutSize = bounds.size
        TickLayers.withoutActions {
            line.frame = bounds
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 3, y: bounds.midY))
            path.addLine(to: CGPoint(x: max(3, bounds.width - 3), y: bounds.midY))
            line.path = path
        }
        animate()
    }

    private func applyStyle() {
        TickLayers.withoutActions {
            line.strokeColor = TickLayers.resolve(color, in: self)
            line.lineWidth = width
        }
    }

    private func animate() {
        line.removeAnimation(forKey: "flow")
        guard active, window != nil, bounds.width > 0 else { return }
        let a = CABasicAnimation(keyPath: "lineDashPhase")
        // 相位减小，虚线往前（往右）走
        a.fromValue = 0
        a.toValue = direction >= 0 ? -cycle : cycle
        a.duration = period
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        line.add(a, forKey: "flow")
    }
}
