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

/// 点开菜单栏后的监控面板
struct MonitorPopover: View {
    static let width: CGFloat = 380

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var processTab = 0
    /// 卡片区域的实际内容高度（先按最大值，量到之后再收缩）
    @State private var cardsHeight: CGFloat = .greatestFiniteMagnitude

    var monitor: MonitorModel { model.monitor }

    var body: some View {
        VStack(spacing: 10) {
            Group {
                header
                if let version = model.updates.availableVersion {
                    Button { NSWorkspace.shared.open(model.updates.downloadPage) } label: {
                        Label(L("有新版本 \(version)，点这里下载"), systemImage: "arrow.down.circle.fill")
                            .font(.uiCaption.weight(.semibold)).foregroundStyle(Theme.accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 14)
            if let s = monitor.snapshot {
                // 顶部标题栏和底部栏固定，中间的卡片超过最大高度时滚动
                ScrollView {
                    cards(s)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 2)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardsHeight = $0 }
                }
                .frame(height: min(cardsHeight, maxCardsHeight))
                .scrollIndicators(.visible)
                .scrollIndicatorsFlash(onAppear: true)
                footer(s).padding(.horizontal, 14)
            } else {
                BreathOrb(size: 70).frame(maxWidth: .infinity).frame(height: 200)
            }
        }
        .padding(.vertical, 14)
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

    private func cards(_ s: MonitorSnapshot) -> some View {
        VStack(spacing: 10) {
            // 有智能体会话时放在最上面（在等你的要一眼看到）
            if !model.agentSessions.sessions.isEmpty { AgentSessionsCard { openMain(.aiUsage) } }
            diskCard(s)
            if !model.display.items.isEmpty { brightnessCard }
            controlsCard
            HStack(alignment: .top, spacing: 10) {
                cpuCard(s)
                gpuCard(s)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 10) {
                memoryCard(s)
                sensorsCard(s)
            }
            .fixedSize(horizontal: false, vertical: true)
            // 风扇控制（FanControlBar.swift；没有风扇、装不了服务的构建上不显示）
            if model.fanControl.showsControls {
                card { FanControlBar(fans: model.fanControl, compact: true) { model.settingsTab = .fans; openMain(.settings) } }
            }
            networkCard(s)
            if !model.aiUsage.accounts.isEmpty || model.aiUsage.tokens?.tools.isEmpty == false { aiCard }
            processCard(s)
        }
    }

    /// 卡片区域最高 540pt（整个面板约 640pt）；屏幕矮时再缩，给菜单栏和面板上下留出空间
    private var maxCardsHeight: CGFloat {
        let visible = NSScreen.main?.visibleFrame.height ?? 900
        return max(260, min(540, visible - 220))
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
                    Button { openMain(.settings) } label: { Image(systemName: "gearshape") }
                        .buttonStyle(IconCircleButtonStyle()).help("设置")
                    Button("打开主窗口") { openMain(nil) }
                        .controlSize(.small)
                }
                .fixedSize()
            }
        }
    }

    /// 大肥鱼的状态：扫描 / 清理时干饭，CPU 很烫或很忙时冒汗
    private var mascotMood: MascotView.Mood {
        if model.junk.phase == .scanning || model.junk.phase == .cleaning { return .eating }
        if monitor.isHot { return .hot }
        return .idle
    }

    // MARK: 磁盘

    private func diskCard(_ s: MonitorSnapshot) -> some View {
        let lowSpace = s.disk.free < 20_000_000_000 || Double(s.disk.free) < Double(s.disk.total) * 0.1
        return card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(s.disk.volumeName, systemImage: "internaldrive").font(.uiCallout.weight(.semibold))
                    if s.disk.total > 0 {
                        Text(L("剩余 \(Int((Double(s.disk.free) / Double(s.disk.total) * 100).rounded()))%"))
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                    Text("可用 \(ByteFormat.string(s.disk.free))")
                        .font(.uiCallout.weight(.semibold))
                        .rollingNumber(Double(s.disk.free), shown: ByteFormat.string(s.disk.free))
                        .foregroundStyle(lowSpace ? Theme.danger : DiskUsageBar(disk: s.disk).usageColor)
                }
                DiskUsageBar(disk: s.disk, height: 8)
                HStack(spacing: 12) {
                    Label(SpeedFormat.full(s.diskIO.read), systemImage: "arrow.down.doc").help("读取")
                    Label(SpeedFormat.full(s.diskIO.write), systemImage: "arrow.up.doc").help("写入")
                    Spacer()
                    Text("共 \(ByteFormat.string(s.disk.total))")
                }
                .font(.uiCaption).foregroundStyle(Theme.ink3)
                // 外置硬盘、U 盘、网络共享的剩余空间
                ForEach(model.volumes.prefix(4)) { v in
                    VolumePanelRow(volume: v)
                }
                HStack {
                    if model.junk.phase == .results && model.junk.totalSize > 0 {
                        Text("上次扫描可清理 \(ByteFormat.string(model.junk.totalSize))")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    } else if lowSpace {
                        Label("磁盘空间不足", systemImage: "exclamationmark.triangle.fill")
                            .font(.uiCaption.weight(.semibold)).foregroundStyle(Theme.danger)
                    }
                    Spacer()
                    PrimaryButton(title: L("智能清理"), symbol: "sparkles") { startCleaning() }
                }
            }
        }
    }

    // MARK: CPU / 内存

    private func cpuCard(_ s: MonitorSnapshot) -> some View {
        card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    gauge(s.cpu.total, label: "CPU", color: Theme.cpu)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.cpuInfo.model.replacingOccurrences(of: "Apple ", with: "")).foregroundStyle(.primary)
                        Text("用户 \(pct(s.cpu.user)) · 系统 \(pct(s.cpu.system))")
                        if let t = s.sensors.cpu { Text("温度 \(Int(t.rounded()))°C").foregroundStyle(tempColor(t)) }
                    }
                    .font(.uiCaption2).foregroundStyle(Theme.ink3)
                }
                Sparkline(values: monitor.cpuHistory, maxValue: 1, color: Theme.cpu).frame(height: 26)
                coreBars(s.cpu.perCore, info: s.cpuInfo)
            }
        }
    }

    private func gpuCard(_ s: MonitorSnapshot) -> some View {
        card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    gauge(s.gpu?.utilization ?? 0, label: "GPU", color: Theme.gpu)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.gpu.map { g in g.cores.map { L("\($0) 核 GPU") } ?? g.name } ?? "GPU").foregroundStyle(.primary)
                        Text("显存 \(ByteFormat.string(s.gpu?.memoryInUse ?? 0))")
                        if let t = s.sensors.gpu { Text("温度 \(Int(t.rounded()))°C").foregroundStyle(tempColor(t)) }
                    }
                    .font(.uiCaption2).foregroundStyle(Theme.ink3)
                }
                Sparkline(values: monitor.gpuHistory, maxValue: 1, color: Theme.gpu).frame(height: 26)
                if let g = s.gpu {
                    VStack(spacing: 3) {
                        meterRow(L("渲染"), g.renderer, Theme.gpu)
                        meterRow("Tiler", g.tiler, Theme.gpuTiler)
                    }
                    .font(.uiCaption2)
                }
            }
        }
    }

    private func sensorsCard(_ s: MonitorSnapshot) -> some View {
        let t = s.sensors
        return card {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("温度与风扇", systemImage: "thermometer.medium").font(.uiCallout.weight(.semibold))
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(t.rows(cpu: s.cpuInfo, hasBattery: s.battery != nil), id: \.title) { row in
                        tempRow(row.title, row.value)
                    }
                }
                .font(.uiCaption2)
                if t.fans.isEmpty {
                    Text("无风扇（被动散热）").font(.uiCaption2).foregroundStyle(Theme.ink3)
                } else {
                    ForEach(t.fans) { f in
                        HStack(spacing: 6) {
                            SpinningFan(spinning: f.rpm > 0)
                            Text("风扇 \(f.index + 1)").foregroundStyle(Theme.ink3)
                            Spacer()
                            Text("\(Int(f.rpm)) RPM").monospacedDigit()
                        }
                        .font(.uiCaption2)
                    }
                }
                Text("散热状态：\(s.thermalTitle)").font(.uiCaption2)
                    .foregroundStyle(s.thermalState == .nominal ? AnyShapeStyle(Theme.ink3) : AnyShapeStyle(Theme.warn))
            }
        }
    }

    private func memoryCard(_ s: MonitorSnapshot) -> some View {
        let m = s.memory
        return card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    gauge(m.usedFraction, label: L("内存"), color: Theme.memory)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(ByteFormat.string(m.used)) / \(ByteFormat.string(m.total))")
                        HStack(spacing: 3) {
                            Text("压力")
                            Text(m.pressure.title).foregroundStyle(m.pressure == .normal ? Theme.ink2 : m.pressure == .warning ? Theme.warn : Theme.danger)
                        }
                        Text("交换 \(ByteFormat.string(m.swapUsed))")
                    }
                    .font(.uiCaption2).foregroundStyle(Theme.ink3)
                }
                Sparkline(values: monitor.memoryHistory, maxValue: 1, color: Theme.memory).frame(height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    memRow(L("App 内存"), m.app)
                    memRow(L("联动内存"), m.wired)
                    memRow(L("被压缩"), m.compressed)
                    memRow(L("缓存文件"), m.cached)
                }
                .font(.uiCaption2)
            }
        }
    }

    // MARK: 网络

    private func networkCard(_ s: MonitorSnapshot) -> some View {
        let peak = max(monitor.downHistory.max() ?? 0, monitor.upHistory.max() ?? 0, 1)
        return card {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("网络", systemImage: "network").font(.uiCallout.weight(.semibold))
                    Spacer()
                    // 每次采样都变的读数不做逐位滚动（见 rollingNumber 的说明）
                    Label(SpeedFormat.full(s.network.upload), systemImage: "arrow.up").foregroundStyle(Theme.upload)
                    Label(SpeedFormat.full(s.network.download), systemImage: "arrow.down").foregroundStyle(Theme.download)
                }
                .font(.uiCaption.monospacedDigit())
                ZStack {
                    Sparkline(values: monitor.downHistory, maxValue: peak, color: Theme.download)
                    Sparkline(values: monitor.upHistory, maxValue: peak, color: Theme.upload)
                }
                .frame(height: 34)
                Text("开机以来  上传 \(ByteFormat.string(Int64(s.network.totalUp)))  下载 \(ByteFormat.string(Int64(s.network.totalDown)))")
                    .font(.uiCaption2).foregroundStyle(Theme.ink3)
            }
        }
    }

    // MARK: 进程

    private func processCard(_ s: MonitorSnapshot) -> some View {
        card {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("占用最高的进程").font(.uiCallout.weight(.semibold))
                    Spacer()
                    LeafTabs(options: [(0, "CPU"), (1, L("内存"))], selection: $processTab, itemWidth: 52)
                }
                let list = processTab == 0 ? s.topCPU : s.topMemory
                if list.isEmpty {
                    Text("正在统计…").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                ForEach(list.prefix(5)) { p in
                    HStack(spacing: 8) {
                        Group {
                            if let app = p.appPath {
                                Image(nsImage: IconCache.shared.icon(forPath: app)).resizable()
                            } else {
                                Image(systemName: "terminal").resizable().scaledToFit().padding(2).foregroundStyle(Theme.ink3)
                            }
                        }
                        .frame(width: 16, height: 16)
                        Text(p.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(processTab == 0 ? String(format: "%.1f%%", p.cpu) : ByteFormat.string(p.memory))
                            .monospacedDigit().foregroundStyle(Theme.ink3)
                    }
                    .font(.uiCaption)
                }
            }
        }
    }

    // MARK: 亮度

    private var brightnessCard: some View {
        let d = model.display
        return card {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("亮度", systemImage: "sun.max").font(.uiCallout.weight(.semibold))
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
    }

    // MARK: 控制（保持唤醒、音频输出）

    private var controlsCard: some View {
        let c = model.controls
        return card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Label("控制", systemImage: "switch.2").font(.uiCallout.weight(.semibold))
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

    // MARK: 底部

    // MARK: AI 余量

    /// 最紧张的几个额度窗口 + 今天的 token；点一下打开“AI 用量”
    private var aiCard: some View {
        let ai = model.aiUsage
        let rows = ai.accounts.flatMap { a in a.planWindows.map { (a, $0) } }.sorted { $0.1.usedPercent > $1.1.usedPercent }.prefix(3)
        // 整张卡片是个按钮（以前是 onTapGesture：键盘走不到、旁白也不知道它能点）
        return Button { openMain(.aiUsage) } label: { card {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("AI 余量", systemImage: "chart.bar.xaxis").font(.uiCallout.weight(.semibold))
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
        }
        .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("打开“AI 用量”")
        .accessibilityHint(Text("打开“AI 用量”"))
    }

    private func footer(_ s: MonitorSnapshot) -> some View {
        HStack(spacing: 10) {
            if let b = s.battery {
                Label("\(b.level)%" + (b.isCharging ? L(" 充电中") : b.onAC ? L(" 已接电源") : b.minutesRemaining.map { L(" 约 \($0 / 60) 小时 \($0 % 60) 分") } ?? ""),
                      systemImage: batterySymbol(b))
            }
            Text("已运行 \(uptimeText(s.uptime))")
            Spacer()
            Button("退出") { AppDelegate.quitCompletely() }.controlSize(.small)
                .help(L("彻底退出\(ThemeSkin.current.appName)（包括菜单栏监控）"))
        }
        .font(.uiCaption).foregroundStyle(Theme.ink3)
    }

    // MARK: 组件

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .studioCard(cornerRadius: 12)
    }

    private func gauge(_ v: Double, label: String, color: Color) -> some View {
        ZStack {
            ProgressRing(fraction: v, lineWidth: 5, color: color)
            VStack(spacing: 0) {
                Text(pct(v)).font(.geist(12, .bold)).monospacedDigit()
                Text(label).font(.geist(8)).foregroundStyle(Theme.ink3)
            }
        }
        .frame(width: 52, height: 52)
    }

    /// 每个核心的使用率，按分组排：慢的一组在前（青色），最快的一组在后（蓝色）
    private func coreBars(_ cores: [Double], info: CPUInfo) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(info.coreSlots(count: cores.count), id: \.index) { slot in
                ZStack {
                    RoundedRectangle(cornerRadius: 1).fill(Theme.rail)
                    // 每个核心的小条每次采样都在变：长短的过渡交给 Core Animation（见 TickLayers.swift）
                    TickBarFill(fraction: max(cores[slot.index], 1.0 / 18), color: Theme.cpuTier(slot.tier),
                                axis: .vertical, cornerRadius: 1, minLength: 1)
                }
                .frame(height: 18)
            }
        }
        .help(info.tiers.count == 2
              ? L("每个核心的使用率（青色：\(info.tiers[1].title)，蓝色：\(info.tiers[0].title)）")
              : L("每个核心的使用率"))
    }

    private func meterRow(_ title: String, _ v: Double, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(Theme.ink3).frame(width: 40, alignment: .leading)
            MeterBar(fraction: v, color: color, height: 4)
            Text(pct(v)).monospacedDigit().frame(width: 32, alignment: .trailing)
        }
    }

    private func tempRow(_ title: String, _ v: Double?) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.ink3)
            Spacer()
            Text(v.map { "\(Int($0.rounded()))°C" } ?? "—").monospacedDigit().foregroundStyle(v.map(tempColor) ?? Theme.ink3)
        }
    }

    private func tempColor(_ t: Double) -> Color {
        t >= 90 ? Theme.danger : t >= 75 ? Theme.warn : Theme.ink
    }

    private func memRow(_ title: String, _ v: Int64) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.ink3)
            Spacer()
            Text(ByteFormat.string(v)).monospacedDigit()
        }
    }

    private func pct(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    private func uptimeText(_ t: TimeInterval) -> String {
        let d = Int(t) / 86400, h = (Int(t) % 86400) / 3600, m = (Int(t) % 3600) / 60
        return d > 0 ? L("\(d) 天 \(h) 小时") : h > 0 ? L("\(h) 小时 \(m) 分") : L("\(m) 分钟")
    }

    private func batterySymbol(_ b: BatteryStat) -> String {
        if b.isCharging { return "battery.100percent.bolt" }
        switch b.level {
        case 76...: return "battery.100percent"
        case 51...: return "battery.75percent"
        case 26...: return "battery.50percent"
        case 11...: return "battery.25percent"
        default: return "battery.0percent"
        }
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

/// 转动的风扇图标。转动交给 Core Animation（见 LayerLoop）：系统的旋转符号动画（symbolEffect）每一帧都要主线程更新，
/// 风扇一直在转的机器上，面板和监控页开着就一直占 CPU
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
