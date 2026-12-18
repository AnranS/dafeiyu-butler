import PomeloCore
import SwiftUI

// 温度那一块：降频状态的小圆点、时间范围（10 分钟 / 30 分钟 / 1 小时）、几条温度曲线和下面一条风扇转速，
// 鼠标停在图上看那一刻的读数。菜单栏面板和监控页共用。
// 曲线、网格、刻度、风扇条画在同一个 Canvas 里（一个视图一次画完，比一堆小视图省得多）；
// 数据只在温度新读了一次（约 4 秒）时才变，鼠标移动只重画上面那层读数。

/// 一条温度曲线的样子：实线 CPU、实线 GPU、虚线 SSD、点线电池
enum ThermalSeries: CaseIterable, Identifiable {
    case cpu, gpu, ssd, battery

    var id: Self { self }

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .ssd: return "SSD"
        case .battery: return L("电池")
        }
    }

    var color: Color {
        switch self {
        case .cpu: return Theme.temperature
        case .gpu: return Theme.gpu
        case .ssd: return Theme.disk
        case .battery: return Theme.battery
        }
    }

    func style(width: CGFloat) -> StrokeStyle {
        switch self {
        case .cpu: return StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        case .gpu: return StrokeStyle(lineWidth: width * 0.85, lineCap: .round, lineJoin: .round)
        case .ssd: return StrokeStyle(lineWidth: width * 0.8, lineCap: .butt, lineJoin: .round, dash: [4, 3])
        case .battery: return StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: [0.1, 3.4])
        }
    }

    func value(_ b: ThermalHistory.Bucket) -> Double? {
        switch self {
        case .cpu: return b.cpu
        case .gpu: return b.gpu
        case .ssd: return b.ssd
        case .battery: return b.battery
        }
    }

    func value(_ s: SensorStat) -> Double? {
        switch self {
        case .cpu: return s.cpu
        case .gpu: return s.gpu
        case .ssd: return s.ssd
        case .battery: return s.battery
        }
    }
}

// MARK: - 降频状态

/// 降频状态：小圆点（绿 / 黄 / 红）+ 一句话。到了“偏高，可能降频”以上，圆点向外泛起一圈圈波纹（Core Animation，
/// 只在看得见时动；“减弱动态效果”时是一圈静止的光圈）
struct ThrottleIndicator: View {
    let state: ProcessInfo.ThermalState
    var showsText = true

    var color: Color {
        switch state {
        case .nominal: return Theme.ok
        case .fair: return Theme.warn
        default: return Theme.danger
        }
    }

    var text: String {
        switch state {
        case .nominal: return L("未降频")
        case .fair: return L("略热，未降频")
        case .serious: return L("降频中")
        case .critical: return L("严重降频")
        @unknown default: return L("未知")
        }
    }

    var detail: String {
        switch state {
        case .nominal: return L("散热状态正常，CPU、GPU 按满速跑")
        case .fair: return L("温度有点高，系统开始加大散热，还没有降频")
        case .serious: return L("温度偏高，系统正在降低 CPU、GPU 的频率来降温，会变慢一些")
        case .critical: return L("过热，系统大幅降频，可能明显卡顿；看看是谁在占 CPU，或者让电脑歇一会儿")
        @unknown default: return L("读不到散热状态")
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            ZStack {
                if state == .serious || state == .critical {
                    LayerLoop([LoopMotion(poses: [.init(scaleX: 1, scaleY: 1, opacity: 0.75), .init(scaleX: 2.8, scaleY: 2.8, opacity: 0)],
                                          duration: state == .critical ? 1.1 : 1.7, autoreverses: false, timing: .easeOut)],
                              width: 7, height: 7) {
                        Circle().strokeBorder(color, lineWidth: 1.2)
                    }
                }
                Circle().fill(color).frame(width: 7, height: 7)
                    .shadow(color: color.opacity(0.6), radius: state == .nominal ? 0 : 3)
            }
            .frame(width: 9, height: 9)
            if showsText {
                Text(text).font(.uiCaption).foregroundStyle(state == .nominal ? Theme.ink3 : color).lineLimit(1)
            }
        }
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L("散热：\(text)")))
    }
}

// MARK: - 时间范围

/// 10 分 / 30 分 / 1 时：小胶囊，选中的用主题色
struct ThermalRangePills: View {
    @Binding var range: Double

    static let options: [(Double, String)] = [(600, L("10 分")), (1800, L("30 分")), (3600, L("1 时"))]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.options, id: \.0) { option in
                let on = option.0 == range
                Button {
                    range = option.0
                } label: {
                    Text(option.1)
                        .font(.geist(10.5, on ? .semibold : .medium))
                        .snapsFontWeight(on: on)
                        .foregroundStyle(on ? Theme.onAccent : Theme.ink3)
                        .padding(.horizontal, 7)
                        .frame(height: 19)
                        .background(Capsule().fill(on ? Theme.accent : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.rail.opacity(0.7)))
        .fixedSize()   // 一行放不下时让旁边的文字省略，胶囊里的字不缩
        .help(L("温度曲线看最近多久"))
    }
}

// MARK: - 图例

/// 每条曲线一个小样（线型 + 颜色）+ 名字 + 现在的读数；读不到的不列
struct ThermalLegend: View {
    let sensors: SensorStat
    let unit: TemperatureUnit
    var hasBattery = true

    var body: some View {
        HStack(spacing: 12) {
            ForEach(ThermalSeries.allCases.filter { visible($0) }) { series in
                HStack(spacing: 5) {
                    RecordedShape(path: Path { p in
                        p.move(to: CGPoint(x: 1, y: 3))
                        p.addLine(to: CGPoint(x: 13, y: 3))
                    })
                    .stroke(series.color, style: series.style(width: 2))
                    .frame(width: 14, height: 6)
                    Text(series.title).foregroundStyle(Theme.ink3)
                    Text(series.value(sensors).map { unit.short($0) } ?? "—").monospacedDigit().foregroundStyle(Theme.ink2)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.uiCaption2)
        .lineLimit(1)
    }

    private func visible(_ s: ThermalSeries) -> Bool {
        if s == .battery && !hasBattery { return false }
        if s == .ssd || s == .battery { return s.value(sensors) != nil }
        return true
    }
}

// MARK: - 曲线

/// 温度曲线 + 风扇条 + 横轴时间。鼠标停在图上：一条竖线、每条曲线上一个点、旁边一个小框写那一刻的读数
struct ThermalChart: View {
    let history: ThermalHistory
    let range: Double
    let unit: TemperatureUnit
    /// 曲线部分的高度（不含风扇条和时间）
    var plotHeight: CGFloat = 110
    var showsFans = true
    var hasBattery = true
    /// 现在（1970 年起的秒数）。调试截图时固定
    var now: Double = Date().timeIntervalSince1970

    @State private var hoverX: CGFloat?

    static let gutter: CGFloat = 30
    var stripHeight: CGFloat { showsFans ? 16 : 0 }

    var body: some View {
        VStack(spacing: 5) {
            GeometryReader { g in
                let plotWidth = max(10, g.size.width - Self.gutter)
                ThermalPlot(history: history, range: range, unit: unit, plotHeight: plotHeight, stripHeight: stripHeight,
                            hasBattery: hasBattery, now: now.rounded())
                    .equatable()
                    .overlay(alignment: .topLeading) {
                        if let x = hoverX, x <= plotWidth {
                            ThermalHover(history: history, range: range, unit: unit, plotWidth: plotWidth, plotHeight: plotHeight,
                                         totalHeight: g.size.height, x: x, hasBattery: hasBattery, now: now)
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): hoverX = p.x <= plotWidth ? max(0, p.x) : nil
                        case .ended: hoverX = nil
                        }
                    }
            }
            .frame(height: plotHeight + (showsFans ? stripHeight + 6 : 0))
            HStack(spacing: 0) {
                Text(Self.ago(Int(range)))
                Spacer()
                Text(Self.ago(Int(range / 2)))
                Spacer()
                Text("现在")
            }
            .font(.geistMono(9.5))
            .foregroundStyle(Theme.ink4)
            .padding(.trailing, Self.gutter)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(L("温度曲线，从\(Self.ago(Int(range)))到现在")))
    }

    /// “10 分钟前”“1 小时前”
    static func ago(_ secs: Int) -> String {
        if secs >= 3600, secs % 3600 == 0 { return L("\(secs / 3600) 小时前") }
        return HistoryChart.agoLabel(secs)
    }
}

/// 只画数据（ShapeCanvas；Equatable：数据、范围、单位、时间没变就不重画；鼠标移动不会让它重画）
private struct ThermalPlot: View, Equatable {
    let history: ThermalHistory
    let range: Double
    let unit: TemperatureUnit
    let plotHeight: CGFloat
    let stripHeight: CGFloat
    let hasBattery: Bool
    let now: Double

    static func == (a: Self, b: Self) -> Bool {
        a.range == b.range && a.unit == b.unit && a.now == b.now && a.plotHeight == b.plotHeight && a.hasBattery == b.hasBattery
            && a.history.points.count == b.history.points.count && a.history.points.last == b.history.points.last
            && a.history.points.first?.t == b.history.points.first?.t
    }

    /// 每段的宽度（点）：曲线大约 3 点一段，风扇条 40～70 块
    static func bucketCount(width: CGFloat) -> Int { max(20, Int(width / 3)) }
    static func blockCount(width: CGFloat) -> Int { max(20, min(72, Int(width / 7))) }

    var body: some View {
        ShapeCanvas { ctx, size in
            let plotWidth = max(10, size.width - ThermalChart.gutter)
            let buckets = history.buckets(range, count: Self.bucketCount(width: plotWidth), now: now)
            let series = ThermalSeries.allCases.filter { $0 != .battery || hasBattery }
            let scale = ThermalScale(buckets: buckets, series: series, unit: unit)
            func y(_ celsius: Double) -> CGFloat { scale.y(unit.value(celsius), height: plotHeight) }
            // 网格和右边的刻度
            for tick in scale.ticks {
                let yy = scale.y(tick, height: plotHeight)
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: yy)); $0.addLine(to: CGPoint(x: plotWidth, y: yy)) },
                           with: .color(Theme.line), style: StrokeStyle(lineWidth: 1, dash: tick == scale.low ? [] : [2, 3]))
                ctx.draw(Text(verbatim: "\(Int(tick.rounded()))°").font(.geistMono(9.5)).foregroundColor(Theme.ink4),
                         at: CGPoint(x: size.width, y: yy), anchor: .trailing)
            }
            // 每条曲线：按段连起来，中间空了一大截（App 没开、电脑睡着）就断开
            let step = plotWidth / CGFloat(max(1, buckets.count))
            let gap = max(3, Int((45 / (range / Double(max(1, buckets.count)))).rounded(.up)))
            for s in series.reversed() {
                var segments: [[CGPoint]] = []
                var current: [CGPoint] = []
                var lastIndex = -1000
                for (i, b) in buckets.enumerated() {
                    guard let b, let v = s.value(b) else { continue }
                    if i - lastIndex > gap, !current.isEmpty {
                        segments.append(current)
                        current = []
                    }
                    current.append(CGPoint(x: (CGFloat(i) + 0.5) * step, y: y(v)))
                    lastIndex = i
                }
                if !current.isEmpty { segments.append(current) }
                for seg in segments {
                    if seg.count == 1 {
                        ctx.fill(Path(ellipseIn: CGRect(x: seg[0].x - 1.5, y: seg[0].y - 1.5, width: 3, height: 3)), with: .color(s.color))
                        continue
                    }
                    let line = Sparkline.smooth(seg)
                    if s == .cpu {
                        // CPU 下面淡淡一片，越往下越透明
                        var area = line
                        area.addLine(to: CGPoint(x: seg.last!.x, y: plotHeight))
                        area.addLine(to: CGPoint(x: seg.first!.x, y: plotHeight))
                        area.closeSubpath()
                        ctx.fill(area, with: .linearGradient(Gradient(colors: [s.color.opacity(0.22), s.color.opacity(0)]),
                                                            startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: plotHeight)))
                    }
                    ctx.stroke(line, with: .color(s.color), style: s.style(width: 1.8))
                }
            }
            // 风扇条：一排小圆角块，高度和深浅跟着那段时间里风扇转得多快（在最低到最高之间的位置）
            guard stripHeight > 0 else { return }
            let top = plotHeight + 6
            let blocks = history.buckets(range, count: Self.blockCount(width: plotWidth), now: now)
            let bw = plotWidth / CGFloat(blocks.count)
            for (i, b) in blocks.enumerated() {
                let x = CGFloat(i) * bw + 0.75
                if let level = b?.fanLevel {
                    let h = max(2.5, stripHeight * CGFloat(level))
                    // 深浅分五档（同一档合成一个形状）
                    let shade = ((0.35 + 0.65 * level) * 5).rounded(.up) / 5
                    ctx.fill(Path(roundedRect: CGRect(x: x, y: top + stripHeight - h, width: max(1, bw - 1.5), height: h), cornerRadius: 1.5),
                             with: .color(Theme.fan.opacity(min(1, shade))))
                } else {
                    ctx.fill(Path(roundedRect: CGRect(x: x, y: top + stripHeight - 2, width: max(1, bw - 1.5), height: 2), cornerRadius: 1),
                             with: .color(Theme.rail))
                }
            }
            ctx.draw(Text("风扇").font(.geist(9.5)).foregroundColor(Theme.ink4),
                     at: CGPoint(x: size.width, y: top + stripHeight / 2), anchor: .trailing)
        }
    }
}

/// 纵轴的范围和刻度（按显示用的单位）：把可见的读数框住，上下留一点，刻度取整
struct ThermalScale {
    var low: Double
    var high: Double
    var ticks: [Double]

    init(buckets: [ThermalHistory.Bucket?], series: [ThermalSeries], unit: TemperatureUnit) {
        let values = buckets.compactMap { $0 }.flatMap { b in series.compactMap { $0.value(b) } }.map(unit.value)
        var lo = values.min() ?? unit.value(30), hi = values.max() ?? unit.value(60)
        let minSpan = unit.delta(20)
        if hi - lo < minSpan {
            let mid = (hi + lo) / 2
            lo = mid - minSpan / 2
            hi = mid + minSpan / 2
        }
        let raw = (hi - lo) / 3
        let step = [5.0, 10, 20, 25, 50].first { $0 >= raw } ?? 50
        low = (floor((lo - step * 0.15) / step) * step)
        high = (ceil((hi + step * 0.15) / step) * step)
        ticks = stride(from: low, through: high + 0.001, by: step).map { $0 }
    }

    /// 最上面留几个点：最高那条刻度的文字不被切掉一半
    static let topInset: CGFloat = 6

    /// 读数（显示用的单位）在图里的纵坐标
    func y(_ value: Double, height: CGFloat) -> CGFloat {
        Self.topInset + (height - Self.topInset) * CGFloat(1 - (value - low) / max(0.001, high - low))
    }
}

/// 鼠标停着的那一刻：竖线、每条曲线上的点、读数小框
private struct ThermalHover: View {
    let history: ThermalHistory
    let range: Double
    let unit: TemperatureUnit
    let plotWidth: CGFloat
    let plotHeight: CGFloat
    let totalHeight: CGFloat
    let x: CGFloat
    let hasBattery: Bool
    let now: Double

    var body: some View {
        let count = ThermalPlot.bucketCount(width: plotWidth)
        let buckets = history.buckets(range, count: count, now: now.rounded())
        let index = min(count - 1, max(0, Int(x / plotWidth * CGFloat(count))))
        // 鼠标下面这一段没有点：就近找一段有点的（左右 3 段以内）
        let bucket = (0...3).lazy.flatMap { d in [index - d, index + d] }.compactMap { i in buckets.indices.contains(i) ? buckets[i] : nil }.first
        let series = ThermalSeries.allCases.filter { $0 != .battery || hasBattery }
        let scale = ThermalScale(buckets: buckets, series: series, unit: unit)
        let lineX = (CGFloat(index) + 0.5) * plotWidth / CGFloat(count)
        // 竖线在右半边时读数框放在左边，反之放右边
        let right = lineX > plotWidth / 2
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Theme.ink3.opacity(0.6)).frame(width: 1, height: totalHeight).offset(x: lineX)
            if let bucket {
                ForEach(series) { s in
                    if let v = s.value(bucket) {
                        let yy = scale.y(unit.value(v), height: plotHeight)
                        Circle().fill(s.color).frame(width: 6, height: 6)
                            .overlay(Circle().strokeBorder(Theme.page, lineWidth: 1))
                            .offset(x: lineX - 3, y: yy - 3)
                    }
                }
            }
            Group {
                if let bucket {
                    readout(bucket, series: series)
                } else {
                    Text("这段时间没有记录").font(.uiCaption2).foregroundStyle(Theme.ink3)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.page2.opacity(0.96)))
                }
            }
            .fixedSize()
            .padding(.leading, right ? 0 : lineX + 8)
            .padding(.trailing, right ? plotWidth - lineX + 8 : 0)
            .frame(width: plotWidth, alignment: right ? .trailing : .leading)
            .offset(y: 2)
        }
        .frame(width: plotWidth, height: totalHeight, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    private func readout(_ b: ThermalHistory.Bucket, series: [ThermalSeries]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ThermalChart.ago(max(0, Int((now - b.middle).rounded())))).font(.geistMono(9.5)).foregroundStyle(Theme.ink3)
            ForEach(series) { s in
                if let v = s.value(b) {
                    HStack(spacing: 4) {
                        Circle().fill(s.color).frame(width: 5, height: 5)
                        Text(s.title).foregroundStyle(Theme.ink3)
                        Spacer(minLength: 6)
                        Text(unit.format(v)).monospacedDigit()
                    }
                }
            }
            if !b.fans.isEmpty {
                HStack(spacing: 4) {
                    Image(systemName: "fanblades.fill").font(.system(size: 7.5)).foregroundStyle(Theme.fan)
                    Text("风扇").foregroundStyle(Theme.ink3)
                    Spacer(minLength: 6)
                    Text(b.fans.map { "\(Int($0.rounded()))" }.joined(separator: " / ")).monospacedDigit()
                }
            }
        }
        .font(.uiCaption2)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(minWidth: 108)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.page2.opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line2, lineWidth: 1))
        .shadow(color: Theme.shade(0.3), radius: 6, y: 3)
    }
}
