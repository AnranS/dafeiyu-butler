import PomeloCore
import SwiftUI

/// 主窗口中的“系统监控”页：与菜单栏共享同一个采样器，打开时额外采样进程列表。
struct MonitorPage: View {
    @Environment(AppModel.self) private var model
    /// 调试：离屏渲染时不使用滚动视图和表格
    var previewMode = false

    private var monitor: MonitorModel { model.monitor }

    var body: some View {
        if previewMode, let s = monitor.snapshot {
            VStack(spacing: 14) {
                summaryRow(s)
                HStack(alignment: .top, spacing: 14) { cpuChart(s); gpuChart(s) }
                thermalCard(s)
                HStack(alignment: .top, spacing: 14) { memoryChart(s); powerCard(s) }
                HStack(alignment: .top, spacing: 14) { networkChart(s); diskChart(s) }
                appsCard(s)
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
                        thermalCard(s)
                        HStack(alignment: .top, spacing: 14) {
                            memoryChart(s)
                            powerCard(s)
                        }
                        HStack(alignment: .top, spacing: 14) {
                            networkChart(s)
                            diskChart(s)
                        }
                        appsCard(s)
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
        // 页面看不见（切到别的页、窗口关到后台、被完全挡住、最小化）时暂停进程采样和界面刷新，看得见了再恢复
        .whileOnScreen { visible in
            if visible { monitor.beginDetail() } else { monitor.endDetail() }
        }
    }

    // MARK: 概览

    private func summaryRow(_ s: MonitorSnapshot) -> some View {
        let disk = s.disk
        let lowSpace = disk.free < 20_000_000_000 || Double(disk.free) < Double(disk.total) * 0.1
        return HStack(spacing: 14) {
            tile(symbol: "cpu", title: "CPU", value: pct(s.cpu.total),
                 detail: "\(s.cpuInfo.model.replacingOccurrences(of: "Apple ", with: "")) · \(s.cpuInfo.shortSummary)", color: Theme.cpu,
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
                 color: lowSpace ? Theme.danger : Theme.disk, fraction: disk.usedFraction, rolls: true)
            tile(symbol: "network", title: L("网络"), value: "↓ " + SpeedFormat.full(s.network.download),
                 detail: "↑ " + SpeedFormat.full(s.network.upload), color: Theme.download, fraction: nil)
            if let t = s.sensors.cpu {
                tile(symbol: "thermometer.medium", title: L("CPU 温度"), value: model.prefs.tempUnit.format(t),
                     detail: s.sensors.fans.isEmpty ? L("散热\(s.thermalTitle)") : s.sensors.fans.map { "\(Int($0.rpm))" }.joined(separator: " / ") + " RPM",
                     color: t >= 90 ? Theme.danger : t >= 75 ? Theme.warn : Theme.temperature, fraction: min(1, t / 105))
            }
            if let b = s.battery {
                tile(symbol: b.isCharging ? "battery.100percent.bolt" : "battery.75percent", title: L("电池"), value: "\(b.level)%",
                     detail: b.isCharging ? L("充电中") : b.onAC ? L("已接电源") : b.minutesRemaining.map { L("约 \($0 / 60) 小时 \($0 % 60) 分") } ?? L("使用电池"),
                     color: b.level <= 20 ? Theme.danger : Theme.battery, fraction: Double(b.level) / 100, rolls: true)
            }
        }
    }

    /// - Parameter rolls: 数字变化时逐位滚动。只给不常变的读数（磁盘可用、电量）开；每次采样都变的（CPU、内存、网速、温度）
    ///   直接换字——滚动动画每一帧都要重新栅格化文字，开着这一页就是十几个百分点的 CPU
    private func tile(symbol: String, title: String, value: String, detail: String, color: Color, fraction: Double?,
                      rolls: Bool = false) -> some View {
        // ui-moments 小卡片：等宽眉标 + 大数字（负字距）+ 细进度条 + 灰色说明
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
                Eyebrow(text: title)
            }
            Text(value).font(.geist(24, .semibold)).tracking(-0.6).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
                .contentTransition(rolls ? .numericText() : .identity)
                .animation(rolls ? Motion.easeSlow : nil, value: value)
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
                    // 慢的一组在前，和下面小条的顺序一样
                    ForEach(Array(s.cpuInfo.tiers.enumerated()).reversed(), id: \.offset) { tier, group in
                        legendDot(Theme.cpuTier(tier), "\(group.title) \(group.count)")
                    }
                    Spacer()
                    Text("用户 \(pct(s.cpu.user)) · 系统 \(pct(s.cpu.system))").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                HStack(alignment: .bottom, spacing: 3) {
                    // 按分组排（不是按编号）：M5 Pro / Max / Ultra 上两组核心的编号是交错的
                    let slots = s.cpuInfo.coreSlots(count: s.cpu.perCore.count)
                    ForEach(slots, id: \.index) { slot in
                        VStack(spacing: 2) {
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 2).fill(Theme.rail)
                                RoundedRectangle(cornerRadius: 2).fill(Theme.cpuTier(slot.tier))
                                    .frame(height: max(1, 34 * s.cpu.perCore[slot.index]))
                            }
                            .frame(height: 34)
                            // 核心多的时候（30 个核心每个只有十来个点宽）“P12”放不下、会折成两行：只写组内的编号，哪一组看颜色
                            Text(slots.count > 16 ? "\(slot.number)" : slot.label).font(.geist(8)).foregroundStyle(Theme.ink3)
                                .lineLimit(1).minimumScaleFactor(0.6)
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
                    if let t = s.sensors.gpu { Label(model.prefs.tempUnit.format(t), systemImage: "thermometer.medium") }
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

    /// 温度与风扇：一小时的温度曲线（CPU、GPU、SSD、电池）+ 下面一条风扇转速，两个风扇卡片，各个传感器的读数
    private func thermalCard(_ s: MonitorSnapshot) -> some View {
        let t = s.sensors
        let unit = model.prefs.tempUnit
        let range = model.prefs.thermalRange
        let hasBattery = s.battery != nil
        let peak = monitor.thermalHistory.peak(range, now: Date().timeIntervalSince1970)
        return chartCard(title: L("温度与风扇"), trailing: L("散热状态：\(s.thermalTitle)"), index: 3) {
            HStack(spacing: 10) {
                ThermalLegend(sensors: t, unit: unit, hasBattery: hasBattery)
                Spacer(minLength: 8)
                if let peak {
                    Text(L("最高 \(unit.format(peak))")).font(.uiCaption).monospacedDigit()
                        .foregroundStyle(peak >= 90 ? Theme.danger : peak >= 75 ? Theme.warn : Theme.ink3)
                }
                ThrottleIndicator(state: s.thermalState)
                ThermalRangePills(range: Binding(get: { model.prefs.thermalRange }, set: { model.prefs.thermalRange = $0 }))
            }
            if t.cpu == nil && t.gpu == nil && t.ssd == nil {
                Text("无法读取温度传感器").font(.uiCaption).foregroundStyle(Theme.ink3).frame(height: 150)
            } else {
                ThermalChart(history: monitor.thermalHistory, range: range, unit: unit, plotHeight: 170,
                             showsFans: !t.fans.isEmpty, hasBattery: hasBattery)
            }
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    if t.fans.isEmpty {
                        Text("没有风扇（被动散热）").font(.uiCaption).foregroundStyle(Theme.ink3)
                    } else {
                        FanRow(fans: t.fans, large: true)
                        FanModeRow(compact: false) { model.settingsTab = .fans; model.section = .settings }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(t.rows(cpu: s.cpuInfo, hasBattery: hasBattery), id: \.title) { row in
                        tempLine(row.title, row.value, max: row.max)
                    }
                }
                .font(.uiCaption)
                .frame(width: 190, alignment: .leading)
            }
        }
    }

    private func tempLine(_ title: String, _ v: Double?, max: Double? = nil) -> some View {
        let unit = model.prefs.tempUnit
        return HStack {
            Text(title).foregroundStyle(Theme.ink3).frame(width: 44, alignment: .leading)
            Text(v.map { unit.format($0) } ?? "—").monospacedDigit()
                .foregroundStyle(v.map { $0 >= 90 ? Theme.danger : $0 >= 75 ? Theme.warn : Theme.ink } ?? Theme.ink3)
            if let max { Text("最高 \(unit.short(max))").foregroundStyle(Theme.ink3) }
        }
    }

    /// 电源：电从哪来、往哪去（适配器 → 整机 → 电池）+ 几个读数
    private func powerCard(_ s: MonitorSnapshot) -> some View {
        let p = s.power
        let b = s.battery
        let status = b.map { b in b.isCharging ? L("充电中") : b.onAC ? L("已接电源") : b.minutesRemaining.map { L("约 \($0 / 60) 小时 \($0 % 60) 分") } ?? L("使用电池") }
        return chartCard(title: L("电源"), trailing: b.map { "\($0.level)% · " + (status ?? "") } ?? L("台式机，没有电池"), index: 5) {
            if let p, p.system != nil || p.adapter != nil || p.battery != nil {
                PowerFlowView(power: p, hasBattery: b != nil, batteryLevel: b?.level, large: true)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
                VStack(alignment: .leading, spacing: 5) {
                    if let w = p.system { powerLine(L("整机在用"), PowerFlowView.watts(w)) }
                    if p.onAC {
                        powerLine(L("适配器"), (p.adapter.map { PowerFlowView.watts($0) } ?? "—") + (p.adapterRated.map { L("（额定 \($0)W）") } ?? ""))
                    }
                    if let w = p.battery {
                        powerLine(L("电池"), w > 0.1 ? L("在充 \(PowerFlowView.watts(w))") : w < -0.1 ? L("在放 \(PowerFlowView.watts(-w))") : L("不充也不放"))
                    }
                    if let h = p.health { powerLine(L("最大容量"), "\(h)%") }
                    if let c = p.cycleCount { powerLine(L("循环次数"), p.designCycles.map { L("\(c) 次（设计寿命 \($0) 次）") } ?? L("\(c) 次")) }
                }
                .font(.uiCaption)
            } else {
                Text("这台 Mac 读不到功率").font(.uiCaption).foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity, minHeight: 150)
            }
        }
    }

    private func powerLine(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.ink3)
            Spacer()
            Text(value).monospacedDigit()
        }
    }

    /// 应用占用：按应用合计（Helper 算在主应用头上），可以直接退出普通应用
    private func appsCard(_ s: MonitorSnapshot) -> some View {
        chartCard(title: L("应用占用"), trailing: L("同一个应用的 Helper 进程算在一起"), index: 8) {
            TopAppsSection(snapshot: s, large: true)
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
        return chartCard(title: L("内存"), trailing: L("交换 \(ByteFormat.string(m.swapUsed))"), index: 4) {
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
                  trailing: L("开机以来 ↑ \(ByteFormat.string(Int64(s.network.totalUp)))  ↓ \(ByteFormat.string(Int64(s.network.totalDown)))"), index: 6) {
            HistoryChart(series: [
                .init(name: L("下载"), values: monitor.downHistory, color: Theme.download),
                .init(name: L("上传"), values: monitor.upHistory, color: Theme.upload),
            ], interval: model.prefs.monitorInterval, maxY: nil) { SpeedFormat.compact($0) }
                .frame(height: 150)
        }
    }

    private func diskChart(_ s: MonitorSnapshot) -> some View {
        chartCard(title: L("磁盘读写"), trailing: L("读 \(SpeedFormat.full(s.diskIO.read))  写 \(SpeedFormat.full(s.diskIO.write))"), index: 7) {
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
        // 排序、搜索、选中的行记在 MonitorModel 里：切到别的页再回来、主窗口关久了界面被拆掉重建，都还是原来的样子
        @Bindable var table = monitor
        let q = table.tableSearch.trimmingCharacters(in: .whitespaces).lowercased()
        let rows = s.processes.filter { q.isEmpty || $0.name.lowercased().contains(q) || "\($0.pid)" == q }
            .sorted(using: table.tableSort)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("进程").font(.uiHeadline)
                Text("\(rows.count) 个（当前用户）").font(.uiCaption).foregroundStyle(Theme.ink3)
                Spacer()
                TextField("搜索进程名或 PID", text: $table.tableSearch).textFieldStyle(.roundedBorder).frame(width: 220)
                    .pageSearchField()   // ⌘F
            }
            // 右上角是卡片的编号“07”：搜索框给它让出位置
            .padding(.trailing, 30)
            // 自己画的列表（不用系统表格）：系统表格自带一整块不透明的深色底和斑马纹，在玻璃卡片里很突兀
            ProcessList(rows: rows, sort: $table.tableSort, selection: $table.tableSelection)
                .frame(height: 360)
            Text("只列出当前用户可读取的进程。CPU 为占单个核心的百分比，多线程进程可以超过 100%。")
                .font(.uiCaption).foregroundStyle(Theme.ink3)
        }
        .padding(14)
        .studioCard(index: 9)
    }

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
}

/// 历史曲线，横轴为“多少秒前”。自己用路径画（网格线、渐变面积、曲线、坐标轴文字），不用 Swift Charts：
/// 那个每次刷新要把几千个点逐个重建，6 张图一起刷新时渲染缓存会占掉约 300 MB 内存、十几个百分点的 CPU
struct HistoryChart: View {
    /// 横轴上“多久以前”的文字。刻度落在 59 秒、119 秒这种位置上时按半分钟取整，
    /// 不然会出现“1 分钟前”旁边紧挨着“59 秒前”
    static func agoLabel(_ secs: Int) -> String {
        if secs <= 0 { return L("现在") }
        if secs < 55 { return L("\(secs) 秒前") }
        let minutes = (Double(secs) / 30).rounded() / 2
        if minutes == minutes.rounded() { return L("\(Int(minutes)) 分钟前") }
        return L("\(String(format: "%.1f", minutes)) 分钟前")
    }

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
        let top = maxY ?? peak * 1.15
        let ticks = Self.ticks(upTo: top)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                // 纵轴文字：和对应的网格线对齐
                GeometryReader { g in
                    ForEach(ticks, id: \.self) { v in
                        Text(format(v)).font(.geistMono(9.5)).foregroundStyle(Theme.ink4)
                            .fixedSize()
                            .frame(width: g.size.width, alignment: .trailing)
                            .position(x: g.size.width / 2, y: g.size.height * (1 - v / top))
                    }
                }
                .frame(width: labelWidth(ticks))
                GeometryReader { g in
                    plot(in: g.size, top: top, ticks: ticks)
                }
            }
            // 横轴文字：6 个刻度，最右边是“现在”
            HStack(spacing: 0) {
                Color.clear.frame(width: labelWidth(ticks) + 6, height: 1)
                GeometryReader { g in
                    ForEach(0..<6, id: \.self) { i in
                        let secs = Int(span * Double(5 - i) / 5)
                        Text(Self.agoLabel(secs))
                            .font(.geistMono(9.5)).foregroundStyle(Theme.ink4)
                            .fixedSize()
                            // 两头的文字往里靠，不伸出图外
                            .frame(width: 80, alignment: i == 0 ? .leading : i == 5 ? .trailing : .center)
                            .position(x: g.size.width * CGFloat(i) / 5 + (i == 0 ? 40 : i == 5 ? -40 : 0), y: 6)
                    }
                }
                .frame(height: 12)
            }
            if series.count > 1 {
                HStack(spacing: 14) {
                    ForEach(series) { s in
                        HStack(spacing: 5) {
                            Capsule().fill(s.color).frame(width: 10, height: 3)
                            Text(s.name).font(.geist(11)).foregroundStyle(Theme.ink3)
                        }
                    }
                }
                .padding(.leading, labelWidth(ticks) + 6)
                .padding(.top, 2)
            }
        }
    }

    /// 图本身：网格线 + 每条曲线（渐变面积和线）
    private func plot(in size: CGSize, top: Double, ticks: [Double]) -> some View {
        let w = size.width, h = size.height
        let step = w / CGFloat(MonitorModel.historyLength - 1)
        return ZStack {
            Path { p in
                for v in ticks {
                    let y = h * (1 - v / top)
                    p.move(to: CGPoint(x: 0, y: y))
                    p.addLine(to: CGPoint(x: w, y: y))
                }
                for i in 0...5 {
                    let x = w * CGFloat(i) / 5
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addLine(to: CGPoint(x: x, y: h))
                }
            }
            .stroke(Theme.line, lineWidth: 1)
            ForEach(series) { s in
                let points = s.values.enumerated().map { i, v in
                    CGPoint(x: w - CGFloat(s.values.count - 1 - i) * step, y: h * (1 - CGFloat(min(max(v, 0), top) / top)))
                }
                if points.count > 1, let first = points.first, let last = points.last {
                    let line = Sparkline.smooth(points)
                    // 面积：同色渐变，越往下越透明（渐变按整个绘图区对齐，多条曲线的淡出位置一致）
                    Path { p in
                        p.addPath(line)
                        p.addLine(to: CGPoint(x: last.x, y: h))
                        p.addLine(to: CGPoint(x: first.x, y: h))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [s.color.opacity(0.34), s.color.opacity(0.02)],
                                         startPoint: UnitPoint(x: 0.5, y: 0), endPoint: UnitPoint(x: 0.5, y: 1)))
                    line.stroke(s.color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(width: w, height: h)
        .clipped()
    }

    /// 纵轴文字那一列的宽度：按最长的那个算（等宽字体，每个字符约 5.8pt）
    private func labelWidth(_ ticks: [Double]) -> CGFloat {
        let longest = ticks.map { format($0).count }.max() ?? 2
        return CGFloat(longest) * 5.8 + 2
    }

    /// 纵轴刻度：0 到 top 之间取 4 段左右的整数刻度（步长是 1 / 2 / 2.5 / 5 × 10ⁿ）
    static func ticks(upTo top: Double) -> [Double] {
        guard top > 0, top.isFinite else { return [0] }
        let raw = top / 4
        let magnitude = pow(10, floor(log10(raw)))
        let step = [1, 2, 2.5, 5, 10].map { $0 * magnitude }.first { $0 >= raw } ?? raw
        return stride(from: 0, through: top * 1.0001, by: step).map { $0 }
    }
}

/// 进程列表：表头点一下按这一列排序（再点一下反过来），悬停高亮，点一下选中，右键在访达中显示所属应用。
/// 透明底、细分隔线，和周围的玻璃卡片一个样子
private struct ProcessList: View {
    let rows: [ProcessStat]
    @Binding var sort: [KeyPathComparator<ProcessStat>]
    @Binding var selection: Int32?

    enum Column: CaseIterable {
        case name, cpu, memory, pid

        var title: String {
            switch self {
            case .name: return L("进程")
            case .cpu: return "CPU"
            case .memory: return L("内存")
            case .pid: return "PID"
            }
        }

        var width: CGFloat? {
            switch self {
            case .name: return nil
            case .cpu: return 76
            case .memory: return 84
            case .pid: return 66
            }
        }

        /// 第一次点这一列时的方向：名字从 A 到 Z，数字从大到小
        var comparator: KeyPathComparator<ProcessStat> {
            switch self {
            case .name: return KeyPathComparator(\ProcessStat.name, order: .forward)
            case .cpu: return KeyPathComparator(\ProcessStat.cpu, order: .reverse)
            case .memory: return KeyPathComparator(\ProcessStat.memory, order: .reverse)
            case .pid: return KeyPathComparator(\ProcessStat.pid, order: .reverse)
            }
        }
    }

    private var current: (Column, SortOrder)? {
        guard let first = sort.first else { return nil }
        guard let column = Column.allCases.first(where: { $0.comparator.keyPath == first.keyPath }) else { return nil }
        return (column, first.order)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.line).frame(height: 1)
            if rows.isEmpty {
                Text("没有符合条件的进程").font(.uiCaption).foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(rows, id: \.pid) { p in
                            ProcessListRow(process: p, selected: selection == p.pid) { selection = p.pid }
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 4)
                }
                .scrollIndicators(.automatic)
            }
        }
        .background(Theme.overlay(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 0) {
            ForEach(Column.allCases, id: \.self) { column in
                let active = current?.0 == column
                Button {
                    if active, let order = current?.1 {
                        var c = column.comparator
                        c.order = order == .forward ? .reverse : .forward
                        sort = [c]
                    } else {
                        sort = [column.comparator]
                    }
                } label: {
                    HStack(spacing: 4) {
                        if column != .name { Spacer(minLength: 0) }
                        Text(column.title)
                        if active {
                            Image(systemName: current?.1 == .forward ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        if column == .name { Spacer(minLength: 0) }
                    }
                    .font(.uiCaption.weight(active ? .semibold : .regular))
                    .foregroundStyle(active ? Theme.ink : Theme.ink3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: column.width)
                .frame(maxWidth: column.width == nil ? .infinity : nil)
                .help(L("按“\(column.title)”排序"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
    }
}

private struct ProcessListRow: View {
    let process: ProcessStat
    let selected: Bool
    let select: () -> Void
    @State private var hover = false

    var body: some View {
        let p = process
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                if let app = p.appPath {
                    Image(nsImage: IconCache.shared.icon(forPath: app)).resizable().frame(width: 16, height: 16)
                } else {
                    Image(systemName: "terminal").font(.system(size: 11)).frame(width: 16, height: 16).foregroundStyle(Theme.ink3)
                }
                Text(verbatim: p.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(String(format: "%.1f%%", p.cpu))
                .foregroundStyle(p.cpu >= 50 ? Theme.danger : p.cpu >= 20 ? Theme.warn : Theme.ink)
                .frame(width: 76, alignment: .trailing)
            Text(ByteFormat.string(p.memory)).foregroundStyle(Theme.ink2)
                .frame(width: 84, alignment: .trailing)
            Text(verbatim: "\(p.pid)").foregroundStyle(Theme.ink3)
                .frame(width: 66, alignment: .trailing)
        }
        .font(.uiCallout).monospacedDigit()
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            if selected {
                shape.fill(Theme.accent.opacity(0.16)).overlay(shape.strokeBorder(Theme.accent.opacity(0.3), lineWidth: 1))
            } else if hover {
                shape.fill(Theme.overlay(0.06))
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(perform: select)
        .contextMenu {
            if let app = p.appPath {
                Button(L("在访达中显示所属应用")) { FinderActions.reveal(app) }
            }
            Button(L("复制进程名")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(p.name, forType: .string)
            }
            Button(L("复制 PID")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(p.pid)", forType: .string)
            }
        }
    }
}
