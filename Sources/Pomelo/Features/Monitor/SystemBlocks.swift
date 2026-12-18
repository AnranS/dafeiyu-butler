import PomeloCore
import SwiftUI

// 菜单栏面板里两列三行的系统小块：CPU、内存、网络、GPU、存储、电源。
// 每块：图标 + 名字 + 右边的大数字（单位小一号、淡一点），下面一个小图，最下面一行说明。
// 小图都是一个 Canvas 画完（每次采样重画一次，没有过渡动画）：几十个小视图各自布局、各自过渡要贵得多。

struct SystemBlock<Visual: View>: View {
    let symbol: String
    let title: String
    let color: Color
    let number: String
    var unit: String = ""
    var numberColor: Color = Theme.ink
    var caption: String
    @ViewBuilder var visual: () -> Visual

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(color).frame(width: 14)
                Text(title).font(.uiCaption).foregroundStyle(Theme.ink2).lineLimit(1).layoutPriority(1)
                Spacer(minLength: 4)
                NumberUnit(number: number, unit: unit, size: 15, color: numberColor)
            }
            visual().frame(height: 30)
            Text(caption).font(.uiCaption2).foregroundStyle(Theme.ink3).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.overlay(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// “21.4 / 36 GB”拆成大数字和小单位。内存按 1024 进位（和活动监视器一样），磁盘按 1000 进位（和访达一样）
enum UsedTotal {
    static func split(used: Int64, total: Int64, binary: Bool) -> (number: String, unit: String) {
        let base: Double = binary ? 1_073_741_824 : 1_000_000_000
        var div = base, name = "GB"
        if Double(total) >= base * 1000 {
            div = base * (binary ? 1024 : 1000)
            name = "TB"
        }
        func fmt(_ v: Double) -> String {
            v < 10 ? String(format: "%.1f", v) : String(format: "%.0f", v)
        }
        let t = Double(total) / div
        let tText = abs(t - t.rounded()) < 0.05 ? String(format: "%.0f", t) : fmt(t)
        return (fmt(Double(used) / div), "/ \(tText) \(name)")
    }
}

// MARK: - 小图

/// 每个核心一根竖条，按分组排（慢的一组在前），两组之间多空一点
struct CoreBarsCanvas: View {
    let cores: [Double]
    let info: CPUInfo

    var body: some View {
        Canvas { ctx, size in
            let slots = info.coreSlots(count: cores.count)
            guard !slots.isEmpty else { return }
            let breaks = zip(slots, slots.dropFirst()).filter { $0.tier != $1.tier }.count
            let gap: CGFloat = slots.count > 20 ? 1 : 2, groupGap: CGFloat = 5
            let w = max(1, (size.width - gap * CGFloat(slots.count - 1 - breaks) - groupGap * CGFloat(breaks)) / CGFloat(slots.count))
            var x: CGFloat = 0
            var tier = slots[0].tier
            for slot in slots {
                if slot.tier != tier {
                    x += groupGap - gap
                    tier = slot.tier
                }
                let r = min(1.5, w / 2)
                ctx.fill(Path(roundedRect: CGRect(x: x, y: 0, width: w, height: size.height), cornerRadius: r), with: .color(Theme.rail))
                let h = max(1.5, size.height * CGFloat(min(1, max(0, cores[slot.index]))))
                let color = Theme.cpuTier(slot.tier)
                ctx.fill(Path(roundedRect: CGRect(x: x, y: size.height - h, width: w, height: h), cornerRadius: r),
                         with: .linearGradient(Gradient(colors: [color.opacity(0.55), color]),
                                               startPoint: CGPoint(x: 0, y: size.height), endPoint: CGPoint(x: 0, y: size.height - h)))
                x += w + gap
            }
        }
    }
}

/// 一格一格的小方块：用了多少就点亮多少格（从左往右一列一列地亮）
struct DotMatrixCanvas: View {
    let fraction: Double
    let color: Color
    var rows = 3

    var body: some View {
        Canvas { ctx, size in
            let gap: CGFloat = 2.5
            let s = max(2, (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows))
            let cols = max(1, Int((size.width + gap) / (s + gap)))
            let total = cols * rows
            let lit = Int((Double(total) * min(1, max(0, fraction))).rounded())
            for c in 0..<cols {
                for r in 0..<rows {
                    let i = c * rows + r
                    let rect = CGRect(x: CGFloat(c) * (s + gap), y: size.height - CGFloat(r + 1) * s - CGFloat(r) * gap, width: s, height: s)
                    // 亮着的格子越靠后越亮一点
                    let shade = i < lit ? color.opacity(0.55 + 0.45 * Double(i) / Double(max(1, lit))) : Theme.rail
                    ctx.fill(Path(roundedRect: rect, cornerRadius: s * 0.3), with: .color(shade))
                }
            }
        }
    }
}

/// 网络：上下两排小圆点，一个点一次采样，越亮越忙（下载一排、上传一排，最新的在右边）
struct DotActivityCanvas: View {
    let down: [Double]
    let up: [Double]

    var body: some View {
        Canvas { ctx, size in
            let d: CGFloat = 4.5, gap: CGFloat = 3
            let n = max(1, Int((size.width + gap) / (d + gap)))
            let peak = max(1, (down.suffix(n) + up.suffix(n)).max() ?? 1)
            for (row, (values, color)) in [(down, Theme.download), (up, Theme.upload)].enumerated() {
                let tail = Array(values.suffix(n))
                let y = row == 0 ? size.height * 0.3 - d / 2 : size.height * 0.75 - d / 2
                for i in 0..<n {
                    let k = i - (n - tail.count)
                    let v = k >= 0 ? tail[k] : 0
                    let x = CGFloat(i) * (d + gap)
                    let level = sqrt(min(1, v / peak))
                    let rect = CGRect(x: x, y: y, width: d, height: d)
                    ctx.fill(Path(ellipseIn: rect), with: .color(level > 0.02 ? color.opacity(0.18 + 0.82 * level) : Theme.rail))
                }
            }
        }
    }
}

/// 一条带渐变面积的小曲线（GPU）；second 是叠在上面的第二条线（存储的写入）
struct AreaSparkCanvas: View {
    let values: [Double]
    var maxValue: Double? = nil
    let color: Color
    var second: [Double]? = nil
    var secondColor: Color = Theme.diskWrite
    /// 横轴上放几个点（和历史的长度一样，新数据从右边进来）
    var capacity = MonitorModel.historyLength

    var body: some View {
        Canvas { ctx, size in
            let peak = maxValue ?? max(1, ((values + (second ?? [])).max() ?? 1) * 1.15)
            let step = size.width / CGFloat(max(1, capacity - 1))
            func points(_ vs: [Double]) -> [CGPoint] {
                vs.suffix(capacity).enumerated().map { i, v in
                    let n = min(vs.count, capacity)
                    return CGPoint(x: size.width - CGFloat(n - 1 - i) * step,
                                   y: size.height - CGFloat(min(1, max(0, v / peak))) * (size.height - 2) - 1)
                }
            }
            let main = points(values)
            if main.count > 1, let first = main.first, let last = main.last {
                let line = Sparkline.smooth(main)
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                ctx.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.38), color.opacity(0.02)]),
                                                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            if let second {
                let pts = points(second)
                if pts.count > 1 {
                    ctx.stroke(Sparkline.smooth(pts), with: .color(secondColor.opacity(0.9)),
                               style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round, dash: [3, 2]))
                }
            }
        }
    }
}

/// 电源小块：有电池时大数字是电量，台式机是整机功率；小图是电的流向（适配器 → 整机 → 电池）。
/// 鼠标停上去，最下面一行换成电池的最大容量和循环次数
struct PowerBlock: View {
    let snapshot: MonitorSnapshot
    @State private var hover = false

    var body: some View {
        let b = snapshot.battery, p = snapshot.power
        SystemBlock(symbol: symbol, title: L("电源"), color: Theme.battery, number: reading.number, unit: reading.unit,
                    numberColor: b.map { $0.level <= 10 && !$0.onAC ? Theme.danger : $0.level <= 20 && !$0.onAC ? Theme.warn : Theme.ink } ?? Theme.ink,
                    caption: hover && b != nil ? healthText : statusText) {
            if let p, p.system != nil || p.adapter != nil || p.battery != nil {
                PowerFlowView(power: p, hasBattery: b != nil, batteryLevel: b?.level, compact: true)
                    .frame(maxWidth: .infinity)
            } else {
                Text("读不到功率").font(.uiCaption2).foregroundStyle(Theme.ink4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
        .onHover { hover = $0 }
        .help(tooltip)
    }

    private var symbol: String {
        guard let b = snapshot.battery else { return "bolt.fill" }
        return b.isCharging ? "battery.100percent.bolt" : "battery.75percent"
    }

    private var reading: (number: String, unit: String) {
        if let b = snapshot.battery { return ("\(b.level)", "%") }
        if let w = snapshot.power?.system ?? snapshot.sensors.systemPower {
            return (w < 10 ? String(format: "%.1f", w) : String(format: "%.0f", w), "W")
        }
        return ("—", "")
    }

    /// 充电中 / 已接电源 / 还能用多久
    private var statusText: String {
        guard let b = snapshot.battery else {
            return snapshot.power?.system == nil ? L("台式机，没有电池") : L("整机功率")
        }
        if b.isCharging || snapshot.power?.charging == true { return L("充电中") }
        if b.onAC { return L("已接电源，没在充电") }
        if let m = b.minutesRemaining { return L("还能用约 \(m / 60) 小时 \(m % 60) 分") }
        return L("用电池中")
    }

    /// 最大容量 89% · 循环 213 次
    private var healthText: String {
        var parts: [String] = []
        if let h = snapshot.power?.health { parts.append(L("最大容量 \(h)%")) }
        if let c = snapshot.power?.cycleCount { parts.append(L("循环 \(c) 次")) }
        return parts.isEmpty ? statusText : parts.joined(separator: " · ")
    }

    private var tooltip: String {
        var lines: [String] = []
        if let p = snapshot.power {
            if let s = p.system { lines.append(L("整机在用 \(PowerFlowView.watts(s))")) }
            if let a = p.adapter {
                lines.append(p.adapterRated.map { L("适配器送进来 \(PowerFlowView.watts(a))（额定 \($0)W）") } ?? L("适配器送进来 \(PowerFlowView.watts(a))"))
            }
            if let w = p.battery {
                lines.append(w > 0.1 ? L("电池在充 \(PowerFlowView.watts(w))") : w < -0.1 ? L("电池在放 \(PowerFlowView.watts(-w))") : L("电池不充也不放"))
            }
            if let h = p.health { lines.append(L("电池最大容量 \(h)%（按满充容量 ÷ 设计容量算，和系统设置可能差几个百分点）")) }
            if let c = p.cycleCount {
                lines.append(p.designCycles.map { L("循环 \(c) 次（设计寿命 \($0) 次）") } ?? L("循环 \(c) 次"))
            }
        }
        return lines.isEmpty ? L("这台 Mac 读不到功率") : lines.joined(separator: "\n")
    }
}
