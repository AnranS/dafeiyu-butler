import Charts
import PomeloCore
import SwiftUI

/// 主窗口中的“系统监控”页：与菜单栏共享同一个采样器，打开时额外采样进程列表。
struct MonitorPage: View {
    @Environment(AppModel.self) private var model
    @State private var sortOrder = [KeyPathComparator(\ProcessStat.cpu, order: .reverse)]
    @State private var search = ""
    @State private var selection: Int32?
    @State private var counting = false
    /// 调试：离屏渲染时不使用滚动视图和表格
    var previewMode = false

    private var monitor: MonitorModel { model.monitor }

    var body: some View {
        if previewMode, let s = monitor.snapshot {
            VStack(spacing: 14) {
                summaryRow(s)
                HStack(alignment: .top, spacing: 14) { cpuChart(s); gpuChart(s) }
                HStack(alignment: .top, spacing: 14) { memoryChart(s); sensorChart(s) }
                HStack(alignment: .top, spacing: 14) { networkChart(s); diskChart(s) }
            }
            .padding(24)
            .frame(width: 1100)
        } else {
            page
        }
    }

    private var page: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .monitor) {
                HStack(spacing: 12) {
                    Toggle("在菜单栏显示", isOn: Binding(get: { model.prefs.showMenuBarMonitor },
                                                    set: { model.setMenuBarMonitor(enabled: $0) }))
                        .font(.uiCallout)
                        .foregroundStyle(Theme.ink2)
                        .fixedSize()
                    LeafTabs(options: [(1.0, L("1 秒")), (2.0, L("2 秒")), (5.0, L("5 秒"))],
                             selection: Binding(get: { model.prefs.monitorInterval }, set: {
                                 model.prefs.monitorInterval = $0
                                 monitor.start()
                             }), itemWidth: 46)
                }
            }
            if let s = monitor.snapshot {
                ScrollView {
                    VStack(spacing: 14) {
                        summaryRow(s)
                        HStack(alignment: .top, spacing: 14) {
                            cpuChart(s)
                            gpuChart(s)
                        }
                        HStack(alignment: .top, spacing: 14) {
                            memoryChart(s)
                            sensorChart(s)
                        }
                        HStack(alignment: .top, spacing: 14) {
                            networkChart(s)
                            diskChart(s)
                        }
                        processTable(s)
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
                .defaultScrollAnchor(.top)
            } else {
                VStack(spacing: 16) {
                    BreathOrb(size: 90)
                    Text("正在采样…").font(.uiCallout).foregroundStyle(Theme.ink3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { setCounting(model.mainWindowVisible) }
        .onDisappear { setCounting(false) }
        // 窗口被关到后台时暂停进程采样，回到前台再恢复
        .onChange(of: model.mainWindowVisible) { _, visible in setCounting(visible) }
    }

    /// 是否作为“详情查看者”（需要采样进程列表）；保证 begin / end 成对
    private func setCounting(_ on: Bool) {
        if on && !counting { monitor.beginDetail(); counting = true }
        else if !on && counting { monitor.endDetail(); counting = false }
    }

    // MARK: 概览

    private func summaryRow(_ s: MonitorSnapshot) -> some View {
        let disk = s.disk
        let lowSpace = disk.free < 20_000_000_000 || Double(disk.free) < Double(disk.total) * 0.1
        return HStack(spacing: 14) {
            tile(symbol: "cpu", title: "CPU", value: pct(s.cpu.total),
                 detail: "\(s.cpuInfo.model.replacingOccurrences(of: "Apple ", with: "")) · \(s.cpuInfo.efficiencyCores > 0 ? "\(s.cpuInfo.performanceCores)P + \(s.cpuInfo.efficiencyCores)E" : L("\(s.cpuInfo.logicalCores) 核"))", color: Theme.cpu,
                 fraction: s.cpu.total)
            if let g = s.gpu {
                tile(symbol: "rectangle.3.group", title: "GPU", value: pct(g.utilization),
                     detail: L("\(g.cores.map { L("\($0) 核") } ?? g.name) · 显存 \(ByteFormat.string(g.memoryInUse))"), color: Theme.gpu,
                     fraction: g.utilization)
            }
            tile(symbol: "memorychip", title: L("内存"), value: pct(s.memory.usedFraction),
                 detail: L("\(ByteFormat.string(s.memory.used)) / \(ByteFormat.string(s.memory.total)) · 压力\(s.memory.pressure.title)"),
                 color: s.memory.pressure == .normal ? Theme.memory : s.memory.pressure == .warning ? Theme.warn : Theme.danger,
                 fraction: s.memory.usedFraction)
            tile(symbol: "internaldrive", title: L("磁盘可用"), value: ByteFormat.string(disk.free),
                 detail: lowSpace ? L("空间不足，建议清理") : L("共 \(ByteFormat.string(disk.total))，可清除 \(ByteFormat.string(disk.purgeable))"),
                 color: lowSpace ? Theme.danger : Theme.disk, fraction: disk.usedFraction)
            tile(symbol: "network", title: L("网络"), value: "↓ " + SpeedFormat.full(s.network.download),
                 detail: "↑ " + SpeedFormat.full(s.network.upload), color: Theme.download, fraction: nil)
            if let t = s.sensors.cpu {
                tile(symbol: "thermometer.medium", title: L("CPU 温度"), value: "\(Int(t.rounded()))°C",
                     detail: s.sensors.fans.isEmpty ? L("散热\(s.thermalTitle)") : s.sensors.fans.map { "\(Int($0.rpm))" }.joined(separator: " / ") + " RPM",
                     color: t >= 90 ? Theme.danger : t >= 75 ? Theme.warn : Theme.temperature, fraction: min(1, t / 105))
            }
            if let b = s.battery {
                tile(symbol: b.isCharging ? "battery.100percent.bolt" : "battery.75percent", title: L("电池"), value: "\(b.level)%",
                     detail: b.isCharging ? L("充电中") : b.onAC ? L("已接电源") : b.minutesRemaining.map { L("约 \($0 / 60) 小时 \($0 % 60) 分") } ?? L("使用电池"),
                     color: b.level <= 20 ? Theme.danger : Theme.battery, fraction: Double(b.level) / 100)
            }
        }
    }

    private func tile(symbol: String, title: String, value: String, detail: String, color: Color, fraction: Double?) -> some View {
        // ui-moments 小卡片：等宽眉标 + 大数字（负字距）+ 细进度条 + 灰色说明
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
                Eyebrow(text: title)
            }
            Text(value).font(.geist(24, .semibold)).tracking(-0.6).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(.numericText())
                .animation(Motion.easeSlow, value: value)
            MeterBar(fraction: fraction ?? 0, color: color, height: 5)
                .opacity(fraction == nil ? 0 : 1)
            Text(detail).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 14)
    }

    // MARK: 曲线

    private func cpuChart(_ s: MonitorSnapshot) -> some View {
        chartCard(title: L("CPU 使用率"), trailing: s.loadAverage.count == 3
                  ? L("负载 ") + s.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: " / ") : "", index: 1) {
            HistoryChart(series: [.init(name: "CPU", values: monitor.cpuHistory.map { $0 * 100 }, color: Theme.cpu)],
                         interval: model.prefs.monitorInterval, maxY: 100) { "\(Int($0))%" }
                .frame(height: 150)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    Text("每个核心").font(.uiCaption).foregroundStyle(Theme.ink3)
                    if s.cpuInfo.efficiencyCores > 0 {
                        legendDot(Theme.cpuEfficiency, L("能效核 \(s.cpuInfo.efficiencyCores)"))
                        legendDot(Theme.cpu, L("性能核 \(s.cpuInfo.performanceCores)"))
                    }
                    Spacer()
                    Text("用户 \(pct(s.cpu.user)) · 系统 \(pct(s.cpu.system))").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(Array(s.cpu.perCore.enumerated()), id: \.offset) { i, v in
                        let isE = i < s.cpuInfo.efficiencyCores
                        VStack(spacing: 2) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 2).fill(Theme.rail)
                                RoundedRectangle(cornerRadius: 2).fill(isE ? Theme.cpuEfficiency : Theme.cpu).frame(height: max(1, 34 * v))
                            }
                            .frame(height: 34)
                            Text(isE ? "E\(i + 1)" : "P\(i + 1 - s.cpuInfo.efficiencyCores)").font(.geist(8)).foregroundStyle(Theme.ink3)
                        }
                    }
                }
            }
        }
    }

    private func gpuChart(_ s: MonitorSnapshot) -> some View {
        let g = s.gpu
        return chartCard(title: L("GPU 使用率"), trailing: g.map { $0.name + ($0.cores.map { L(" · \($0) 核") } ?? "") } ?? "", index: 2) {
            HistoryChart(series: [.init(name: "GPU", values: monitor.gpuHistory.map { $0 * 100 }, color: Theme.gpu)],
                         interval: model.prefs.monitorInterval, maxY: 100) { "\(Int($0))%" }
                .frame(height: 150)
            if let g {
                HStack(spacing: 16) {
                    gpuMeter(L("渲染器"), g.renderer, Theme.gpu)
                    gpuMeter("Tiler", g.tiler, Theme.gpuTiler)
                }
                HStack(spacing: 16) {
                    Label("显存使用 \(ByteFormat.string(g.memoryInUse))", systemImage: "memorychip")
                    Label("已分配 \(ByteFormat.string(g.memoryAllocated))", systemImage: "square.stack.3d.up")
                    Spacer()
                    if let t = s.sensors.gpu { Label("\(Int(t.rounded()))°C", systemImage: "thermometer.medium") }
                }
                .font(.uiCaption).foregroundStyle(Theme.ink3)
            } else {
                Text("无法读取 GPU 信息").font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        }
    }

    private func gpuMeter(_ title: String, _ v: Double, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.uiCaption).foregroundStyle(Theme.ink3)
            MeterBar(fraction: v, color: color, height: 5)
            Text(pct(v)).font(.uiCaption).monospacedDigit().frame(width: 36, alignment: .trailing)
        }
    }

    private func sensorChart(_ s: MonitorSnapshot) -> some View {
        let t = s.sensors
        return chartCard(title: L("温度与风扇"), trailing: L("散热状态：\(s.thermalTitle)"), index: 4) {
            if t.cpu == nil && t.gpu == nil {
                Text("无法读取温度传感器").font(.uiCaption).foregroundStyle(Theme.ink3).frame(height: 150)
            } else {
                HistoryChart(series: [
                    .init(name: "CPU", values: monitor.cpuTempHistory, color: Theme.temperature),
                    .init(name: "GPU", values: monitor.gpuTempHistory, color: Theme.gpu),
                ], interval: model.prefs.monitorInterval, maxY: 110) { "\(Int($0))°" }
                    .frame(height: 150)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    tempLine(L("性能核"), t.cpu, max: t.cpuMax)
                    tempLine(L("能效核"), t.efficiencyCores)
                    tempLine("GPU", t.gpu)
                    tempLine(L("电池"), t.battery)
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    if t.fans.isEmpty {
                        Text("没有风扇（被动散热）").foregroundStyle(Theme.ink3)
                    }
                    ForEach(t.fans) { f in
                        HStack(spacing: 6) {
                            SpinningFan(spinning: f.rpm > 0)
                            Text("风扇 \(f.index + 1)").foregroundStyle(Theme.ink3)
                            Text("\(Int(f.rpm)) RPM").monospacedDigit()
                        }
                        MeterBar(fraction: f.level, color: Theme.fan, height: 5)
                        Text("\(Int(f.minRPM)) – \(Int(f.maxRPM)) RPM").font(.uiCaption2).foregroundStyle(Theme.ink3)
                    }
                }
            }
            .font(.uiCaption)
        }
    }

    private func tempLine(_ title: String, _ v: Double?, max: Double? = nil) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.ink3).frame(width: 44, alignment: .leading)
            Text(v.map { "\(Int($0.rounded()))°C" } ?? "—").monospacedDigit()
                .foregroundStyle(v.map { $0 >= 90 ? Theme.danger : $0 >= 75 ? Theme.warn : Theme.ink } ?? Theme.ink3)
            if let max { Text("最高 \(Int(max.rounded()))°").foregroundStyle(Theme.ink3) }
        }
    }

    private func legendDot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
        }
        .font(.uiCaption).foregroundStyle(Theme.ink3)
    }

    private func memoryChart(_ s: MonitorSnapshot) -> some View {
        let m = s.memory
        let free = max(0, m.total - m.used - m.cached)
        let parts: [(String, Int64, Color)] = [
            (L("App 内存"), m.app, Theme.series[0]), (L("联动内存"), m.wired, Theme.series[1]), (L("被压缩"), m.compressed, Theme.series[2]),
            (L("缓存文件"), m.cached, Theme.series[3]), (L("空闲"), free, Theme.rail),
        ]
        return chartCard(title: L("内存"), trailing: L("交换 \(ByteFormat.string(m.swapUsed))"), index: 3) {
            HistoryChart(series: [.init(name: L("内存"), values: monitor.memoryHistory.map { $0 * 100 }, color: Theme.memory)],
                         interval: model.prefs.monitorInterval, maxY: 100) { "\(Int($0))%" }
                .frame(height: 150)
            GeometryReader { g in
                HStack(spacing: 1) {
                    ForEach(parts, id: \.0) { p in
                        Rectangle().fill(p.2).frame(width: max(0, g.size.width * CGFloat(Double(p.1) / Double(max(m.total, 1)))))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .frame(height: 10)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 5) {
                        Circle().fill(p.2).frame(width: 8, height: 8)
                        Text(p.0).foregroundStyle(Theme.ink3)
                        Text(ByteFormat.string(p.1)).monospacedDigit()
                    }
                    .font(.uiCaption)
                }
            }
        }
    }

    private func networkChart(_ s: MonitorSnapshot) -> some View {
        chartCard(title: L("网络"),
                  trailing: L("开机以来 ↑ \(ByteFormat.string(Int64(s.network.totalUp)))  ↓ \(ByteFormat.string(Int64(s.network.totalDown)))"), index: 5) {
            HistoryChart(series: [
                .init(name: L("下载"), values: monitor.downHistory, color: Theme.download),
                .init(name: L("上传"), values: monitor.upHistory, color: Theme.upload),
            ], interval: model.prefs.monitorInterval, maxY: nil) { SpeedFormat.compact($0) }
                .frame(height: 150)
        }
    }

    private func diskChart(_ s: MonitorSnapshot) -> some View {
        chartCard(title: L("磁盘读写"), trailing: L("读 \(SpeedFormat.full(s.diskIO.read))  写 \(SpeedFormat.full(s.diskIO.write))"), index: 6) {
            HistoryChart(series: [
                .init(name: L("读取"), values: monitor.diskReadHistory, color: Theme.disk),
                .init(name: L("写入"), values: monitor.diskWriteHistory, color: Theme.diskWrite),
            ], interval: model.prefs.monitorInterval, maxY: nil) { SpeedFormat.compact($0) }
                .frame(height: 150)
        }
    }

    private func chartCard<Content: View>(title: String, trailing: String, index: Int? = nil,
                                          @ViewBuilder content: () -> Content) -> some View {
        // ui-moments 卡片结构：上面是 #161618 的“舞台”放图表，下面一条标题栏
        MomentCard(title: title, subtitle: trailing, stagePadding: 14) {
            VStack(alignment: .leading, spacing: 12) { content() }
        } accessory: {
            if let index {
                Text(String(format: "%02d", index)).font(.geistMono(11, .medium)).foregroundStyle(Theme.ink4)
            }
        }
    }

    // MARK: 进程

    private func processTable(_ s: MonitorSnapshot) -> some View {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let rows = s.processes.filter { q.isEmpty || $0.name.lowercased().contains(q) || "\($0.pid)" == q }
            .sorted(using: sortOrder)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("进程").font(.uiHeadline)
                Text("\(rows.count) 个（当前用户）").font(.uiCaption).foregroundStyle(Theme.ink3)
                Spacer()
                TextField("搜索进程名或 PID", text: $search).textFieldStyle(.roundedBorder).frame(width: 220)
            }
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("进程", value: \.name) { p in
                    HStack(spacing: 8) {
                        if let app = p.appPath {
                            Image(nsImage: IconCache.shared.icon(forPath: app)).resizable().frame(width: 16, height: 16)
                        } else {
                            Image(systemName: "terminal").frame(width: 16, height: 16).foregroundStyle(Theme.ink3)
                        }
                        Text(p.name).lineLimit(1).truncationMode(.middle)
                    }
                }
                TableColumn("CPU", value: \.cpu) { p in
                    Text(String(format: "%.1f%%", p.cpu)).monospacedDigit()
                        .foregroundStyle(p.cpu >= 50 ? Theme.danger : p.cpu >= 20 ? Theme.warn : Theme.ink)
                }
                .width(80)
                TableColumn("内存", value: \.memory) { p in
                    Text(ByteFormat.string(p.memory)).monospacedDigit()
                }
                .width(90)
                TableColumn("PID", value: \.pid) { p in
                    Text("\(p.pid)").monospacedDigit().foregroundStyle(Theme.ink3)
                }
                .width(70)
            }
            .contextMenu(forSelectionType: Int32.self) { ids in
                if let pid = ids.first, let p = s.processes.first(where: { $0.pid == pid }), let app = p.appPath {
                    Button("在访达中显示所属应用") { FinderActions.reveal(app) }
                }
            }
            .frame(height: 360)
            Text("只列出当前用户可读取的进程。CPU 为占单个核心的百分比，多线程进程可以超过 100%。")
                .font(.uiCaption).foregroundStyle(Theme.ink3)
        }
        .padding(14)
        .studioCard(index: 7)
    }

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
}

/// 历史曲线（Swift Charts）。横轴为“多少秒前”。
struct HistoryChart: View {
    struct Series: Identifiable {
        var id: String { name }
        let name: String
        let values: [Double]
        let color: Color
    }

    let series: [Series]
    let interval: Double
    let maxY: Double?
    let format: (Double) -> String

    var body: some View {
        let span = Double(MonitorModel.historyLength - 1) * interval
        let peak = max(series.flatMap(\.values).max() ?? 0, 1)
        Chart {
            ForEach(series) { s in
                ForEach(Array(s.values.enumerated()), id: \.offset) { i, v in
                    let x = Double(i - (s.values.count - 1)) * interval
                    // 面积：同色渐变，越往下越透明（渐变按整个绘图区对齐，多条曲线的淡出位置一致）
                    AreaMark(x: .value("时间", x), y: .value("数值", v), series: .value("系列", s.name), stacking: .unstacked)
                        .foregroundStyle(LinearGradient(colors: [s.color.opacity(0.34), s.color.opacity(0.02)],
                                                        startPoint: .top, endPoint: .bottom))
                        .alignsMarkStylesWithPlotArea()
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("时间", x), y: .value("数值", v))
                        .foregroundStyle(by: .value("系列", s.name))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.monotone)
                }
            }
        }
        .chartForegroundStyleScale(domain: series.map(\.name), range: series.map(\.color))
        .chartLegend(series.count > 1 ? .visible : .hidden)
        .chartLegend(position: .bottom, alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                ForEach(series) { s in
                    HStack(spacing: 5) {
                        Capsule().fill(s.color).frame(width: 10, height: 3)
                        Text(s.name).font(.geist(11)).foregroundStyle(Theme.ink3)
                    }
                }
            }
        }
        .chartXScale(domain: -span...0)
        .chartYScale(domain: 0...(maxY ?? peak * 1.15))
        .chartXAxis {
            AxisMarks(values: .stride(by: span / 5)) { v in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel {
                    let secs = Int(-(v.as(Double.self) ?? 0))
                    Text(secs == 0 ? "现在" : secs >= 60 ? "\(secs / 60) 分钟前" : "\(secs) 秒前")
                        .font(.geistMono(9.5)).foregroundStyle(Theme.ink4)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel { Text(format(v.as(Double.self) ?? 0)).font(.geistMono(9.5)).foregroundStyle(Theme.ink4) }
            }
        }
    }
}
