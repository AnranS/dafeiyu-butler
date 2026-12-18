import AppKit
import PomeloCore
import SwiftUI

/// 菜单栏图标：左边是形象头像（彩色，可在设置里关掉），右边是选中的指标。
/// 菜单栏标签只显示一张图（放两张只出来第一张），所以头像和字由 MonitorModel 画在同一张图里
struct MenuBarIcon: View {
    let monitor: MonitorModel
    let prefs: Preferences

    var body: some View {
        if let img = monitor.menuBarImage {
            Image(nsImage: img)
        } else {
            Image(nsImage: SkinMenuBarAvatar.image(prefs.themeSkin))
        }
    }
}

/// 菜单栏面板的外壳：面板关着的时候把里面的内容整个卸掉，只留一块同样大小的空白占位。
/// MenuBarExtra 的窗口打开过一次之后一直留着，关闭只是隐藏，里面的 onDisappear 不会触发——不卸掉的话，
/// 每次采样整块面板都会在看不见的地方重排重画（数字滚动、头像动画都在 CPU 上画），常驻后台时白白占着半个核。
/// 卸掉之后内容的 onAppear / onDisappear 也就跟着面板的开关走了（进程列表只在面板开着时采样）
struct MonitorPopoverHost: View {
    @Environment(AppModel.self) private var model
    /// 内容上一次的高度：卸掉后按这个高度占位，下次打开时面板大小不跳
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        let monitor = model.monitor
        ZStack {
            if monitor.popoverMounted {
                MonitorPopover()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            } else {
                Color.clear.frame(width: MonitorPopover.width, height: contentHeight > 0 ? contentHeight : 420)
            }
        }
        // 背景一直留着（静态的图层，不花 CPU）：面板一出来就有底，不会先闪一下空白
        .background(GlassBackdrop(dim: 0.5))
        .environment(\.windowOnScreen, monitor.popoverOnScreen)
        .background(WindowVisibilityReader { onScreen in
            monitor.popoverWindowChanged(onScreen: onScreen)
            // 面板在后台时不刷新外置盘的剩余空间、不读 token 账本，打开时补一次
            if onScreen {
                model.refreshVolumes()
                model.aiUsage.glance()
            }
        })
    }
}

/// 点开菜单栏后的监控面板。从上到下：标题栏、风扇、温度、六个系统小块（带清理）、CPU 占用排行、亮度 / 控制 / AI 余量，
/// 最底下是开机多久和两个圆钮（设置、退出）。各段之间一条细线隔开，不再一张张卡片叠着，一眼扫下来更顺
struct MonitorPopover: View {
    static let width: CGFloat = 400

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    /// 中间可滚动部分的实际内容高度（先按最大值，量到之后再收缩）
    @State private var cardsHeight: CGFloat = .greatestFiniteMagnitude

    var monitor: MonitorModel { model.monitor }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
            if let version = model.updates.availableVersion {
                Button { NSWorkspace.shared.open(model.updates.downloadPage) } label: {
                    Label(L("有新版本 \(version)，点这里下载"), systemImage: "arrow.down.circle.fill")
                        .font(.uiCaption.weight(.semibold)).foregroundStyle(Theme.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
            Hairline()
            if let s = monitor.snapshot {
                // 标题栏和底栏固定，中间超过最大高度时滚动
                ScrollView {
                    sections(s)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardsHeight = $0 }
                }
                .frame(height: min(cardsHeight, maxCardsHeight))
                .scrollIndicators(.automatic)
                Hairline()
                footer(s)
                    .padding(.horizontal, 16).padding(.vertical, 10)
            } else {
                BreathOrb(size: 70).frame(maxWidth: .infinity).frame(height: 200)
            }
        }
        .frame(width: MonitorPopover.width)
        .onAppear {
            monitor.beginDetail()
            model.display.refresh()   // 用户可能按过显示器上的按钮，打开时重新读一次
            model.controls.watch("panel", true)
        }
        .onDisappear {
            monitor.endDetail()
            model.controls.watch("panel", false)
        }
    }

    /// 中间各段。第一段上面不画分隔线（标题栏下面已经有一条）
    private func sections(_ s: MonitorSnapshot) -> some View {
        let hasAgents = !model.agentSessions.sessions.isEmpty
        let hasFans = !s.sensors.fans.isEmpty
        return VStack(spacing: 0) {
            // 有智能体会话时放在最上面（在等你的要一眼看到）
            if hasAgents {
                section(first: true) { AgentSessionsCard { openMain(.aiUsage) } }
            }
            if hasFans {
                section(first: !hasAgents, spacing: 12) {
                    FanRow(fans: s.sensors.fans)
                    FanModeRow(compact: true) { model.settingsTab = .fans; openMain(.settings) }
                }
            }
            section(first: !hasAgents && !hasFans) { thermal(s) }
            section { systemGrid(s) }
            section { TopAppsSection(snapshot: s) }
            if !model.display.items.isEmpty { section { brightness } }
            section { controls }
            if !model.aiUsage.accounts.isEmpty || model.aiUsage.tokens?.tools.isEmpty == false { section { aiSection } }
        }
    }

    /// 中间部分最高 560pt；屏幕矮时再缩，给菜单栏和面板上下留出空间
    private var maxCardsHeight: CGFloat {
        let visible = NSScreen.main?.visibleFrame.height ?? 900
        return max(260, min(560, visible - 200))
    }

    // MARK: 顶部

    private var header: some View {
        HStack(spacing: 8) {
            MascotView(size: 26, mood: mascotMood, celebrate: model.history.entries.first?.id)
            Text(verbatim: ThemeSkin.current.appName).font(.uiHeadline)
            Spacer()
            // macOS 26+ 几个按钮都是液态玻璃，挨得近时会融在一起
            GlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    // 收起 / 展开菜单栏上的数字（收起后只留头像）
                    Button { model.monitor.toggleCollapsed() } label: {
                        Image(systemName: model.prefs.menuBarCollapsed ? "chevron.left.2" : "chevron.right.2")
                            .foregroundStyle(Theme.ink3)
                    }
                    .buttonStyle(IconCircleButtonStyle())
                    .help(model.prefs.menuBarCollapsed ? L("展开菜单栏上的数字（右键点菜单栏图标也可以）")
                                                         : L("收起菜单栏上的数字，只留头像（右键点菜单栏图标也可以）"))
                    Button { model.mouse.toggleEnabled() } label: {
                        Image(systemName: model.mouse.settings.enabled ? "computermouse.fill" : "computermouse")
                            .foregroundStyle(model.mouse.running ? Theme.accent : Theme.ink3)
                    }
                    .buttonStyle(IconCircleButtonStyle())
                    .help(model.mouse.settings.enabled ? "鼠标增强（平滑滚动、侧键）：\(model.mouse.statusText)，点击关闭"
                                                        : "鼠标增强（平滑滚动、侧键）：\(model.mouse.statusText)，点击打开")
                }
                .fixedSize()
            }
            // 版本号 + 箭头：点一下打开主窗口
            Button { openMain(nil) } label: {
                HStack(spacing: 4) {
                    Text(verbatim: "v\(Brand.version)").font(.geistMono(10.5, .medium)).foregroundStyle(Theme.ink3)
                    Image(systemName: "chevron.right").font(.system(size: 9.5, weight: .bold)).foregroundStyle(Theme.ink2)
                }
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(Capsule().fill(Theme.overlay(0.06)))
                .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("打开主窗口")
            .accessibilityLabel(Text("打开主窗口"))
        }
    }

    /// 大肥鱼的状态：扫描 / 清理时干饭，CPU 很烫或很忙时冒汗
    private var mascotMood: MascotView.Mood {
        if model.junk.phase == .scanning || model.junk.phase == .cleaning { return .eating }
        if monitor.isHot { return .hot }
        return .idle
    }

    // MARK: 温度

    private func thermal(_ s: MonitorSnapshot) -> some View {
        let unit = model.prefs.tempUnit
        let range = model.prefs.thermalRange
        let hasBattery = s.battery != nil
        let peak = monitor.thermalHistory.peak(range, now: Date().timeIntervalSince1970)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("温度").font(.uiCallout.weight(.semibold))
                if let peak {
                    Text(L("最高 \(unit.format(peak))")).font(.uiCaption).monospacedDigit()
                        .foregroundStyle(peak >= 90 ? Theme.danger : peak >= 75 ? Theme.warn : Theme.ink3)
                        .help("所选时间里最热的一个读数")
                }
                ThrottleIndicator(state: s.thermalState)
                Spacer(minLength: 4)
                ThermalRangePills(range: Binding(get: { model.prefs.thermalRange }, set: { model.prefs.thermalRange = $0 }))
            }
            ThermalLegend(sensors: s.sensors, unit: unit, hasBattery: hasBattery)
            ThermalChart(history: monitor.thermalHistory, range: range, unit: unit, plotHeight: 92,
                         showsFans: !s.sensors.fans.isEmpty, hasBattery: hasBattery)
        }
    }

    // MARK: 系统小块

    private func systemGrid(_ s: MonitorSnapshot) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) { cpuBlock(s); memoryBlock(s) }
            HStack(spacing: 8) { networkBlock(s); gpuBlock(s) }
            HStack(spacing: 8) { storageBlock(s); PowerBlock(snapshot: s) }
            cleanRow(s)
        }
    }

    private func cpuBlock(_ s: MonitorSnapshot) -> some View {
        SystemBlock(symbol: "cpu", title: "CPU", color: Theme.cpu, number: "\(Int((s.cpu.total * 100).rounded()))", unit: "%",
                    caption: L("用户 \(pct(s.cpu.user)) · 系统 \(pct(s.cpu.system))")) {
            CoreBarsCanvas(cores: s.cpu.perCore, info: s.cpuInfo)
        }
        .help(s.cpuInfo.tiers.count == 2
              ? L("\(s.cpuInfo.model)。小条是每个核心的使用率（青色：\(s.cpuInfo.tiers[1].title)，蓝色：\(s.cpuInfo.tiers[0].title)）")
              : L("\(s.cpuInfo.model)。小条是每个核心的使用率"))
    }

    private func memoryBlock(_ s: MonitorSnapshot) -> some View {
        let m = s.memory
        let v = UsedTotal.split(used: m.used, total: m.total, binary: true)
        return SystemBlock(symbol: "memorychip", title: L("内存"), color: Theme.memory, number: v.number, unit: v.unit,
                           numberColor: m.pressure == .normal ? Theme.ink : m.pressure == .warning ? Theme.warn : Theme.danger,
                           caption: L("压力\(m.pressure.title) · 交换 \(ByteFormat.string(m.swapUsed))")) {
            DotMatrixCanvas(fraction: m.usedFraction, color: Theme.memory)
        }
        .help(L("App 内存 \(ByteFormat.string(m.app))，联动 \(ByteFormat.string(m.wired))，被压缩 \(ByteFormat.string(m.compressed))，缓存文件 \(ByteFormat.string(m.cached))"))
    }

    private func networkBlock(_ s: MonitorSnapshot) -> some View {
        let down = Self.splitUnit(SpeedFormat.full(s.network.download))
        return SystemBlock(symbol: "arrow.down.circle", title: L("网络"), color: Theme.download, number: down.number, unit: down.unit,
                           caption: L("↑ \(SpeedFormat.full(s.network.upload)) · 共下载 \(ByteFormat.string(Int64(s.network.totalDown)))")) {
            DotActivityCanvas(down: monitor.downHistory, up: monitor.upHistory)
        }
        .help(L("上面一行是下载，下面一行是上传（越亮越快）。开机以来上传 \(ByteFormat.string(Int64(s.network.totalUp)))，下载 \(ByteFormat.string(Int64(s.network.totalDown)))"))
    }

    private func gpuBlock(_ s: MonitorSnapshot) -> some View {
        let g = s.gpu
        let name = g.map { g in g.cores.map { L("\($0) 核") } ?? g.name } ?? "GPU"
        return SystemBlock(symbol: "square.stack.3d.up", title: "GPU", color: Theme.gpu, number: "\(Int(((g?.utilization ?? 0) * 100).rounded()))", unit: "%",
                           caption: L("\(name) · 显存 \(ByteFormat.string(g?.memoryInUse ?? 0))")) {
            AreaSparkCanvas(values: monitor.gpuHistory, maxValue: 1, color: Theme.gpu)
        }
        .help(g.map { L("渲染 \(pct($0.renderer)) · Tiler \(pct($0.tiler))") } ?? L("读不到 GPU"))
    }

    private func storageBlock(_ s: MonitorSnapshot) -> some View {
        let v = UsedTotal.split(used: s.disk.total - s.disk.free, total: s.disk.total, binary: false)
        return SystemBlock(symbol: "internaldrive", title: L("存储"), color: Theme.disk, number: v.number, unit: v.unit,
                           numberColor: lowSpace(s) ? Theme.danger : Theme.ink,
                           caption: L("读 \(SpeedFormat.full(s.diskIO.read)) · 写 \(SpeedFormat.full(s.diskIO.write))")) {
            AreaSparkCanvas(values: monitor.diskReadHistory, color: Theme.disk, second: monitor.diskWriteHistory)
        }
        .help(L("\(s.disk.volumeName)：已用 / 总共。曲线是读（青）和写（粉）的速度"))
    }

    /// 剩余空间 + 智能清理；外置硬盘、U 盘、网络共享的剩余空间列在下面
    private func cleanRow(_ s: MonitorSnapshot) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                if lowSpace(s) {
                    Label(L("磁盘空间不足，只剩 \(ByteFormat.string(s.disk.free))"), systemImage: "exclamationmark.triangle.fill")
                        .font(.uiCaption.weight(.semibold)).foregroundStyle(Theme.danger)
                } else if model.junk.phase == .results && model.junk.totalSize > 0 {
                    Text("上次扫描可清理 \(ByteFormat.string(model.junk.totalSize))").font(.uiCaption).foregroundStyle(Theme.ink3)
                } else {
                    Text("可用 \(ByteFormat.string(s.disk.free))").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                Spacer()
                PrimaryButton(title: L("智能清理"), symbol: "sparkles") { startCleaning() }
            }
            ForEach(model.volumes.prefix(4)) { v in
                VolumePanelRow(volume: v)
            }
        }
        .padding(.top, 2)
    }

    private func lowSpace(_ s: MonitorSnapshot) -> Bool {
        s.disk.free < 20_000_000_000 || Double(s.disk.free) < Double(s.disk.total) * 0.1
    }

    // MARK: 亮度

    private var brightness: some View {
        let d = model.display
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                sectionTitle(L("亮度"), symbol: "sun.max")
                Spacer()
                Button { openMain(.display) } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("显示器设置")
            }
            ForEach(d.items) { item in
                HStack(spacing: 8) {
                    Text(item.device.name).font(.uiCaption).foregroundStyle(Theme.ink2)
                        .lineLimit(1).frame(width: 84, alignment: .leading)
                    Slider(value: Binding(get: { item.brightness ?? 0 }, set: { d.setBrightness($0, for: item.id) }), in: 0...100)
                        .controlSize(.mini).tint(Theme.amber).disabled(item.brightness == nil)
                    Text(item.brightness.map { "\(Int($0.rounded()))%" } ?? "—")
                        .font(.geistMono(10.5)).foregroundStyle(Theme.ink3).frame(width: 32, alignment: .trailing)
                }
            }
        }
    }

    // MARK: 控制（保持唤醒、音频输出）

    private var controls: some View {
        let c = model.controls
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                sectionTitle(L("控制"), symbol: "switch.2")
                if let end = c.awakeUntil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(KeepAwake.remainingText(until: end, now: context.date)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                    }
                }
                Spacer()
                Button { openMain(.controls) } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("控制中心")
            }
            HStack(spacing: 6) {
                awakeChip(.display, symbol: "sun.max.fill")
                awakeChip(.system, symbol: "bolt.fill")
                Menu {
                    ForEach(KeepAwake.durations, id: \.self) { minutes in
                        Button {
                            c.setAwakeMinutes(minutes ?? 0)
                        } label: {
                            if (minutes ?? 0) == c.awakeMinutes { Label(KeepAwake.durationTitle(minutes), systemImage: "checkmark") }
                            else { Text(KeepAwake.durationTitle(minutes)) }
                        }
                    }
                } label: {
                    Text(KeepAwake.durationTitle(c.awakeMinutes == 0 ? nil : c.awakeMinutes)).font(.uiCaption)
                }
                .menuStyle(.borderlessButton).fixedSize().help("保持唤醒多久")
                Spacer(minLength: 0)
            }
            if let output = c.audio.defaultOutput {
                HStack(spacing: 8) {
                    Button { c.toggleMute(input: false) } label: {
                        Image(systemName: c.audio.outputMuted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11)).foregroundStyle(c.audio.outputMuted == true ? Theme.danger : Theme.ink2).frame(width: 16)
                    }
                    .buttonStyle(.plain).disabled(c.audio.outputMuted == nil).help(c.audio.outputMuted == true ? "取消静音" : "静音")
                    Menu {
                        ForEach(c.audio.outputs) { device in
                            Button {
                                c.select(device, input: false)
                            } label: {
                                if device.isDefaultOutput { Label(device.name, systemImage: "checkmark") } else { Text(verbatim: device.name) }
                            }
                        }
                    } label: {
                        Text(verbatim: output.name).font(.uiCaption).lineLimit(1).truncationMode(.middle)
                    }
                    .menuStyle(.borderlessButton).frame(width: 110, alignment: .leading).help("换一个输出设备")
                    if let volume = c.audio.outputVolume {
                        Slider(value: Binding(get: { Double(volume) }, set: { c.setVolume(Float($0), input: false) }), in: 0...1)
                            .controlSize(.mini).tint(Theme.pink)
                        Text("\(Int((volume * 100).rounded()))%").font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                            .frame(width: 32, alignment: .trailing)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private func awakeChip(_ mode: KeepAwakeMode, symbol: String) -> some View {
        let c = model.controls
        let on = c.awakeMode == mode
        return Button { c.toggleAwake(mode) } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                Text(mode.title).font(.uiCaption)
            }
            .foregroundStyle(on ? Theme.amber : Theme.ink2)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(on ? Theme.amber.opacity(0.16) : Theme.rail.opacity(0.6)))
            .overlay(Capsule().strokeBorder(on ? Theme.amber.opacity(0.45) : Theme.line, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(mode == .display ? "屏幕不变暗、不关，电脑也不睡" : "电脑不睡，屏幕照常可以关")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: AI 余量

    /// 最紧张的几个额度窗口 + 今天的 token；点一下打开“AI 用量”
    private var aiSection: some View {
        let ai = model.aiUsage
        let rows = ai.accounts.flatMap { a in a.planWindows.map { (a, $0) } }.sorted { $0.1.usedPercent > $1.1.usedPercent }.prefix(3)
        // 整段是个按钮（键盘走得到、旁白也知道它能点）
        return Button { openMain(.aiUsage) } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    sectionTitle(L("AI 余量"), symbol: "chart.bar.xaxis")
                    Spacer()
                    if let t = ai.tokens?.today.total.total {
                        Text(L("今日 \(TokenFormat.short(t)) token")).font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                    let (a, w) = r
                    let color = w.usedPercent >= 99.95 ? Theme.danger : w.usedPercent >= AIQuota.warnPercent ? Theme.warn : Theme.accent
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(verbatim: "\(a.name) · \(AIQuota.windowTitle(w.minutes))").font(.uiCaption).foregroundStyle(Theme.ink2).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(AIQuota.resetText(w.resetsAt)).font(.uiCaption2).foregroundStyle(Theme.ink3).lineLimit(1)
                            Text(L("剩 \(Int(w.remainingPercent.rounded()))%")).font(.geistMono(11, .semibold)).foregroundStyle(color)
                        }
                        MeterBar(fraction: w.usedPercent / 100, color: color)
                    }
                }
                if rows.isEmpty {
                    Text("没有读到订阅额度：Codex 用过就有，Claude Code 要接入状态栏").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("打开“AI 用量”")
        .accessibilityHint(Text("打开“AI 用量”"))
    }

    // MARK: 底部

    private func footer(_ s: MonitorSnapshot) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock").font(.system(size: 10.5))
            Text(L("已运行 \(Self.uptimeText(s.uptime))")).lineLimit(1)
            Spacer()
            GlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    Button { openMain(.settings) } label: { Image(systemName: "gearshape").foregroundStyle(Theme.ink2) }
                        .buttonStyle(IconCircleButtonStyle()).help("设置")
                    Button { AppDelegate.quitCompletely() } label: { Image(systemName: "power").foregroundStyle(Theme.ink2) }
                        .buttonStyle(IconCircleButtonStyle())
                        .help(L("彻底退出\(ThemeSkin.current.appName)（包括菜单栏监控）"))
                }
                .fixedSize()
            }
        }
        .font(.uiCaption).foregroundStyle(Theme.ink3)
    }

    // MARK: 组件

    /// 一段：左右留 16pt，上下 12pt；除了第一段，上面一条细线
    private func section<Content: View>(first: Bool = false, spacing: CGFloat = 8, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: spacing) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .overlay(alignment: .top) {
                if !first { Hairline().padding(.horizontal, 16) }
            }
    }

    private func sectionTitle(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.uiCallout.weight(.semibold))
    }

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    /// “1.2 MB/s” → (“1.2”, “MB/s”)
    static func splitUnit(_ text: String) -> (number: String, unit: String) {
        guard let space = text.lastIndex(of: " ") else { return (text, "") }
        return (String(text[..<space]), String(text[text.index(after: space)...]))
    }

    /// 5 天 21 小时 25 分钟
    static func uptimeText(_ t: TimeInterval) -> String {
        let d = Int(t) / 86400, h = (Int(t) % 86400) / 3600, m = (Int(t) % 3600) / 60
        return d > 0 ? L("\(d) 天 \(h) 小时 \(m) 分钟") : h > 0 ? L("\(h) 小时 \(m) 分钟") : L("\(m) 分钟")
    }

    // MARK: 动作

    private func openMain(_ section: AppSection?) {
        if let section { model.section = section }
        model.showMainWindow(open: { openWindow(id: "main") })
    }

    private func startCleaning() {
        openMain(.junk)
        if model.junk.phase == .idle { model.junk.startScan() }
    }
}

/// 一像素的细线（分隔面板里的各段）
struct Hairline: View {
    var body: some View {
        Rectangle().fill(Theme.line).frame(height: 1).allowsHitTesting(false)
    }
}

/// 简单的折线图
struct Sparkline: View {
    let values: [Double]
    let maxValue: Double
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let step = w / CGFloat(MonitorModel.historyLength - 1)
            let points = values.enumerated().map { i, v in
                CGPoint(x: w - CGFloat(values.count - 1 - i) * step,
                        y: h - CGFloat(min(1, v / max(maxValue, 0.000_001))) * (h - 2) - 1)
            }
            if points.count > 1, let first = points.first, let last = points.last {
                let line = Self.smooth(points)
                ZStack {
                    // 曲线下方：同色渐变，越往下越透明
                    Path { p in
                        p.addPath(line)
                        p.addLine(to: CGPoint(x: last.x, y: h))
                        p.addLine(to: CGPoint(x: first.x, y: h))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.32), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                    line.stroke(color, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    // 最新的值：一个带柔光的小圆点
                    Circle().fill(color).frame(width: 4, height: 4)
                        .shadow(color: color.opacity(0.8), radius: 3)
                        .position(last)
                }
            }
        }
    }

    /// Catmull-Rom 样条：曲线经过每个采样点，拐角处平滑
    static func smooth(_ pts: [CGPoint]) -> Path {
        var p = Path()
        guard let first = pts.first else { return p }
        p.move(to: first)
        guard pts.count > 2 else {
            pts.dropFirst().forEach { p.addLine(to: $0) }
            return p
        }
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            p.addCurve(to: p2, control1: c1, control2: c2)
        }
        return p
    }
}

/// 转动的风扇小图标（风扇控制那一行的标题用）。转动交给 Core Animation（见 LayerLoop）：系统的旋转符号动画（symbolEffect）
/// 每一帧都要主线程更新，风扇一直在转的机器上，面板和监控页开着就一直占 CPU
struct SpinningFan: View {
    let spinning: Bool
    /// 图标字号（内容在独立的图层里，读不到外面的字体，要写明）
    var size: CGFloat = 10.5

    var body: some View {
        let side = (size * 1.5).rounded()
        LayerLoop(spinning ? [.spin(duration: 2.4)] : [], width: side, height: side) {
            Image(systemName: "fanblades").font(.system(size: size)).foregroundStyle(Theme.fan)
        }
        .frame(width: side, height: side)
        .allowsHitTesting(false)
    }
}
