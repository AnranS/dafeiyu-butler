import AppKit
import Observation
import PomeloCore
import SwiftUI

/// 菜单栏上可以显示的指标
enum MenuBarItem: String, CaseIterable, Identifiable {
    case network, cpu, gpu, memory, temperature, fan, power, disk, diskPercent, aiQuota, aiSpeed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .network: return L("网速")
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return L("内存")
        case .temperature: return L("温度")
        case .fan: return L("风扇转速")
        case .power: return L("整机功耗")
        case .disk: return L("磁盘可用空间")
        case .diskPercent: return L("磁盘剩余百分比")
        case .aiQuota: return L("AI 余量")
        case .aiSpeed: return L("AI 输出速度")
        }
    }

    /// 设置里勾选框的说明（鼠标停上去时显示）
    var detail: String? {
        switch self {
        case .aiSpeed: return L("本机 Claude Code、Codex、Antigravity 最近 2 分钟的输出速度（TPS，token/秒），按会话记录估算，只读本机文件")
        case .power: return L("整机功耗（瓦）。笔记本读电池管理芯片报的整机负载，台式机读 SMC 的传感器；有些机型不报这个数，读不到时这一列不显示")
        case .temperature: return L("菜单栏显示 CPU 传感器的平均温度或最高温度，优先用性能核。风扇曲线还会参考 GPU，读数可能不同。")
        case .fan: return L("风扇转速（RPM）。有几个风扇时可以选显示最快、平均还是最慢的那个；没有风扇的机型不显示这一列")
        default: return nil
        }
    }
}

/// 菜单栏监控：定时采样，生成菜单栏上的小图，给监控面板提供数据。
///
/// 常驻后台时每 2 秒采样一次，但只有菜单栏上那张小图需要跟着变。所以数据分两份：
///   · latest / store      每次采样都更新，不通知界面（画菜单栏、给桌面小组件用）
///   · snapshot / xxHistory 界面读的那份，只在有界面在看（菜单栏面板开着、监控页在屏幕上）时才更新
/// 没人看的时候界面那份不动，SwiftUI 就没有任何东西需要重算、重画。
@MainActor
@Observable
final class MonitorModel {
    var snapshot: MonitorSnapshot?
    var cpuHistory: [Double] = []
    var memoryHistory: [Double] = []
    var downHistory: [Double] = []
    var upHistory: [Double] = []
    var diskReadHistory: [Double] = []
    var diskWriteHistory: [Double] = []
    var gpuHistory: [Double] = []
    var cpuTempHistory: [Double] = []
    var gpuTempHistory: [Double] = []
    /// 最近一小时的温度和风扇（界面读的那份；和别的历史一样，只在有界面在看时才交出去）
    var thermalHistory = ThermalHistory()
    /// 菜单栏上显示的图（模板图，自动适配深浅色菜单栏）
    var menuBarImage: NSImage?
    /// 监控页进程表的排序、搜索和选中的行。放在这里而不是页面自己的 @State 里：
    /// 切到别的页、主窗口关了一分钟界面被拆掉，页面的 @State 就没了，回来又变成按 CPU 排、搜索框清空
    var tableSort = [KeyPathComparator(\ProcessStat.cpu, order: .reverse)]
    var tableSearch = ""
    var tableSelection: Int32?
    /// CPU 很烫或很忙（头像据此冒汗）。变了才赋值，头像不用跟着每次采样重画
    private(set) var isHot = false

    /// 最新一次采样（不通知界面）
    @ObservationIgnored private(set) var latest: MonitorSnapshot?
    /// 历史曲线一直攒着（不通知界面），有界面打开时一次交出去
    private struct Histories {
        var cpu: [Double] = [], memory: [Double] = [], down: [Double] = [], up: [Double] = []
        var diskRead: [Double] = [], diskWrite: [Double] = [], gpu: [Double] = []
        var cpuTemp: [Double] = [], gpuTemp: [Double] = []
    }
    @ObservationIgnored private var store = Histories()
    /// 温度和风扇的历史一直攒着（后台 15 秒一个点），有界面打开时交出去；大约每分钟存一次文件
    @ObservationIgnored private var thermalStore = ThermalHistory()
    @ObservationIgnored private var lastSensorsTime: Double = -1
    @ObservationIgnored private var thermalDirty = false
    @ObservationIgnored private var thermalSavedAt: Double = 0
    @ObservationIgnored private var thermalLoaded = false
    @ObservationIgnored private var terminateObserver: Any?
    /// 调试截图：用示例数据，不采样
    @ObservationIgnored private var sampleMode = false
    /// 每次采样后调一下（系统负载提醒、过热降频提醒）
    @ObservationIgnored var onSample: ((MonitorSnapshot) -> Void)?

    /// 有详情界面（菜单栏面板 / 监控页）打开时才采样进程列表、才更新界面读的那份数据；平时只采样几项计数器，开销很小
    private(set) var detailViewers = 0
    var showsDetail: Bool { detailViewers > 0 }

    func beginDetail() {
        detailViewers += 1
        publish()   // 后台攒着的最新数据先交出去，界面一出来就是新的
        if timer == nil { start() } else { tick() }
        // 进程的 CPU 占用要两次采样相减才有：刚打开时补采一次，不用等满一个周期
        if detailViewers == 1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.showsDetail, self.timer != nil else { return }
                    self.tick()
                }
            }
        }
    }

    func endDetail() {
        detailViewers = max(0, detailViewers - 1)
        // 菜单栏没开、没开负载提醒、也没有界面在看时，停止采样
        if detailViewers == 0 && !needsBackgroundSampling { stop() }
    }

    /// 没有界面在看的时候还要不要采样：菜单栏上显示着监控，或者开了系统负载提醒（要知道是不是一直高着）
    var needsBackgroundSampling: Bool { prefs.showMenuBarMonitor || prefs.anyLoadAlert }

    /// 菜单栏监控、负载提醒的开关变了以后：该采样就开始，不该采样就停
    func refreshRunning() {
        if !prefs.showMenuBarMonitor { updateTokenSpeed(running: false) }
        if needsBackgroundSampling || showsDetail {
            if timer == nil { start() }
        } else {
            stop()
        }
    }

    // MARK: 菜单栏面板的内容

    /// 菜单栏面板里的内容要不要挂着：只在面板开着（或正要打开）时挂。
    /// MenuBarExtra 的窗口打开过一次就一直留着，关闭只是隐藏，SwiftUI 不会触发 onDisappear——
    /// 内容不卸掉的话，它会在看不见的窗口里一直重排重画（实测占掉半个核）
    private(set) var popoverMounted = false
    /// 面板的窗口现在是否在屏幕上（背景动画据此停下来）
    private(set) var popoverOnScreen = false
    @ObservationIgnored private var popoverPending: DispatchWorkItem?

    /// 左键点了菜单栏图标：面板马上要打开，先把内容挂上，这样面板出现的第一帧就是完整的
    private func popoverWillOpen() {
        guard !popoverMounted else { return }
        popoverMounted = true
        // 没打开成就再卸掉
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.popoverPending = nil
                if !self.popoverOnScreen { self.popoverMounted = false }
            }
        }
        popoverPending?.cancel()
        popoverPending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// 面板的窗口显示 / 隐藏了（MonitorPopoverHost 盯着窗口报上来）
    func popoverWindowChanged(onScreen: Bool) {
        if popoverOnScreen != onScreen { popoverOnScreen = onScreen }
        if onScreen {
            popoverPending?.cancel()
            popoverPending = nil
            if !popoverMounted { popoverMounted = true }
        } else if popoverPending == nil, popoverMounted {
            popoverMounted = false
        }
    }

    /// 收起 / 展开菜单栏上的数字（收起后只留头像）：右键点菜单栏图标、面板标题栏的按钮、设置里都能切换
    func toggleCollapsed() {
        prefs.menuBarCollapsed.toggle()
        renderMenuBar()
    }

    /// 右键（或按住 Control 点）菜单栏上的图标：收起 / 展开数字，不打开面板
    @ObservationIgnored private var foldMonitor: Any?
    @ObservationIgnored private var swallowLeftUp = false
    private func installFoldGesture() {
        guard foldMonitor == nil else { return }
        foldMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .rightMouseUp, .leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self, let window = event.window,
                  String(describing: type(of: window)).contains("StatusBarWindow") else { return event }
            let type = event.type, control = event.modifierFlags.contains(.control)
            let swallow = MainActor.assumeIsolated { self.foldGesture(type, control: control) }
            return swallow ? nil : event
        }
    }

    /// 返回 true 表示这次点击被收起 / 展开用掉了（不再交给菜单栏按钮打开面板）
    private func foldGesture(_ type: NSEvent.EventType, control: Bool) -> Bool {
        switch type {
        case .rightMouseDown:
            toggleCollapsed()
            return true
        case .rightMouseUp:
            return true
        case .leftMouseDown where control:
            toggleCollapsed()
            swallowLeftUp = true
            return true
        case .leftMouseUp where swallowLeftUp:
            swallowLeftUp = false
            return true
        case .leftMouseDown:
            popoverWillOpen()
            return false
        default:
            return false
        }
    }

    /// 菜单栏“AI 输出速度”：只在显示这一项时盯着会话记录
    @ObservationIgnored private var tokenSpeed: AITokenSpeed?
    private func updateTokenSpeed(running: Bool) {
        if running, tokenSpeed == nil {
            let meter = AITokenSpeed()
            meter.start()
            tokenSpeed = meter
        } else if !running, let meter = tokenSpeed {
            meter.stop()
            tokenSpeed = nil
        }
    }

    @ObservationIgnored private let prefs: Preferences
    /// 保持唤醒开着时菜单栏上多出来的那一列（控制中心给）
    @ObservationIgnored var awakeColumn: (() -> (top: String, bottom: String)?)?
    /// 有智能体会话在等你时多出来的那一列（AgentSessionsModel 给）
    @ObservationIgnored var agentsColumn: (() -> MenuBarColumn?)?
    /// 菜单栏“AI 余量”的数据（AppModel 启动时接上）
    @ObservationIgnored var aiRemaining: () -> Double? = { nil }
    @ObservationIgnored private let sampler = SystemSampler()
    @ObservationIgnored private let queue = DispatchQueue(label: "app.pomelo.monitor", qos: .utility)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var sampling = false
    /// 保留的历史点数（2 秒一个点约 5 分钟）
    static let historyLength = 150

    init(prefs: Preferences) {
        self.prefs = prefs
    }

    func start() {
        guard !sampleMode else { return }
        installFoldGesture()
        loadThermalHistory()
        timer?.invalidate()
        let t = Timer(timeInterval: max(1, prefs.monitorInterval), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        updateTokenSpeed(running: false)
    }

    func tick() {
        guard !sampling, !sampleMode else { return }
        sampling = true
        let withProcesses = showsDetail
        // 温度、风扇读一遍要几十次 SMC 调用：有界面在看、或者菜单栏上显示温度 / 风扇 / 功耗时 4 秒一次，否则 15 秒一次
        // （后台只用它来判断“是不是很烫”、温度提醒和攒历史曲线：一小时的曲线 15 秒一个点够了）
        let shown = visibleMenuBarItems
        let showsTemperature = [MenuBarItem.temperature, .power, .fan].contains { shown.contains($0.rawValue) }
        let sensorInterval = withProcesses || showsTemperature ? 3.9 : 15
        // 电源（适配器、电池的功率）只在面板 / 监控页开着、或菜单栏显示整机功耗时读
        let withPower = withProcesses || shown.contains(MenuBarItem.power.rawValue)
        let sampler = self.sampler
        queue.async {
            let s = sampler.sample(includeProcesses: withProcesses, sensorInterval: sensorInterval, includePower: withPower)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.apply(s) }
            }
        }
    }

    private func apply(_ s: MonitorSnapshot) {
        sampling = false
        // 换成示例数据之前已经发出去的那次采样：结果不要了（不然会把示例数据盖成本机的）
        guard !sampleMode else { return }
        latest = s
        func push(_ arr: inout [Double], _ v: Double) {
            arr.append(v)
            if arr.count > MonitorModel.historyLength { arr.removeFirst(arr.count - MonitorModel.historyLength) }
        }
        push(&store.cpu, s.cpu.total)
        push(&store.memory, s.memory.usedFraction)
        push(&store.down, s.network.download)
        push(&store.up, s.network.upload)
        push(&store.diskRead, s.diskIO.read)
        push(&store.diskWrite, s.diskIO.write)
        push(&store.gpu, s.gpu?.utilization ?? 0)
        if let t = s.sensors.cpu { push(&store.cpuTemp, t) }
        if let t = s.sensors.gpu { push(&store.gpuTemp, t) }
        recordThermal(s)
        let hot = (s.sensors.cpu ?? 0) >= 90 || s.cpu.total >= 0.9
        if hot != isHot { isHot = hot }
        if showsDetail { publish() }
        renderMenuBar()
        onSample?(s)
    }

    // MARK: 温度历史

    /// 温度和风扇是新读的（不是沿用上一次的）才记一个点
    private func recordThermal(_ s: MonitorSnapshot) {
        guard s.sensorsTime != lastSensorsTime else { return }
        lastSensorsTime = s.sensorsTime
        let sensors = s.sensors
        guard sensors.cpu != nil || sensors.gpu != nil || !sensors.fans.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        thermalStore.append(ThermalPoint(t: now, sensors: sensors))
        thermalStore.trim(now: now)
        thermalDirty = true
        if now - thermalSavedAt >= 60 { saveThermalHistory() }
    }

    /// 只有正式的 App 读写历史文件（调试渲染、空转探针用的测试包不碰真实的数据目录）
    private var persistsThermal: Bool { Bundle.main.bundleIdentifier == Brand.bundleID }

    /// 第一次开始采样时把上次存的历史读回来（后台读，读完接在前面）。退出时再存一次
    private func loadThermalHistory() {
        guard !thermalLoaded else { return }
        thermalLoaded = true
        thermalSavedAt = Date().timeIntervalSince1970
        guard persistsThermal else { return }
        terminateObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveThermalHistory(sync: true) }
        }
        let path = ThermalHistory.defaultPath
        queue.async {
            let saved = ThermalHistory.load(path: path, now: Date().timeIntervalSince1970)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !saved.isEmpty else { return }
                    self.thermalStore.prepend(saved)
                    if self.showsDetail { self.thermalHistory = self.thermalStore }
                }
            }
        }
    }

    /// 有新的点时存一次文件（写文件放在采样的队列上，不占主线程；退出时同步写完）
    func saveThermalHistory(sync: Bool = false) {
        guard persistsThermal, thermalDirty else { return }
        thermalDirty = false
        let now = Date().timeIntervalSince1970
        thermalSavedAt = now
        let snapshot = thermalStore, path = ThermalHistory.defaultPath
        if sync {
            snapshot.save(path: path, now: now)
        } else {
            queue.async { snapshot.save(path: path, now: now) }
        }
    }

    #if DEBUG
    /// 调试截图：换成示例数据（一台不存在的电脑），停止采样
    func loadSample(thermal: ProcessInfo.ThermalState = .nominal) {
        sampleMode = true
        timer?.invalidate()
        timer = nil
        let s = MonitorSample.snapshot(thermal: thermal)
        latest = s
        let n = MonitorModel.historyLength
        func wave(_ base: Double, _ amp: Double, _ period: Double, _ phase: Double = 0) -> [Double] {
            (0..<n).map { i in max(0, base + amp * sin(Double(i) / period + phase) + amp * 0.4 * sin(Double(i) / (period / 3.7))) }
        }
        store.cpu = wave(0.24, 0.08, 9)
        store.memory = wave(0.59, 0.01, 30)
        store.down = wave(900_000, 700_000, 5, 1)
        store.up = wave(90_000, 60_000, 4, 2)
        store.diskRead = wave(1_800_000, 1_400_000, 6, 0.5)
        store.diskWrite = wave(700_000, 500_000, 7, 1.5)
        store.gpu = wave(0.18, 0.07, 11)
        store.cpuTemp = wave(52, 2, 13)
        store.gpuTemp = wave(47, 1.5, 17)
        thermalStore = MonitorSample.thermalHistory(now: Date().timeIntervalSince1970)
        publish()
        renderMenuBar()
    }
    #endif

    /// 把最新数据交给界面读的那份（只在有界面在看时调用）
    private func publish() {
        guard let latest else { return }
        snapshot = latest
        cpuHistory = store.cpu
        memoryHistory = store.memory
        downHistory = store.down
        upHistory = store.up
        diskReadHistory = store.diskRead
        diskWriteHistory = store.diskWrite
        gpuHistory = store.gpu
        cpuTempHistory = store.cpuTemp
        gpuTempHistory = store.gpuTemp
        if thermalHistory != thermalStore { thermalHistory = thermalStore }
    }

    /// 上次画的内容：没变就不重画
    private struct RenderKey: Equatable {
        var columns: [MenuBarColumn]
        var avatar: ThemeSkin?
        var dark: Bool
        var rings = false
        var colored = false
    }
    @ObservationIgnored private var lastKey: RenderKey?
    /// 盯着菜单栏按钮所在窗口的深浅（菜单栏跟着系统外观、macOS 26 起还跟着壁纸变深变浅）
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?
    @ObservationIgnored private weak var observedBar: NSWindow?

    // 负载提醒仍可驱动采样，后台 AI 更新也可触发重绘。隐藏的列不需要额外采样或监听。
    private var visibleMenuBarItems: [String] {
        prefs.showMenuBarMonitor && !prefs.menuBarCollapsed ? prefs.menuBarItems : []
    }

    /// 用 AppKit 在 CPU 上画菜单栏的图（左边形象头像，右边几列小字）。
    /// 不用 SwiftUI 的 ImageRenderer：在 App 里它走 GPU（RenderBox），每 2 秒画一次会一直占着 270 MB 左右的显存池
    func renderMenuBar() {
        guard prefs.showMenuBarMonitor else {
            updateTokenSpeed(running: false)
            return
        }
        let items = visibleMenuBarItems.compactMap(MenuBarItem.init(rawValue:))
        // 收起时只留头像，不显示数字
        updateTokenSpeed(running: items.contains(.aiSpeed))
        var columns = MenuBarColumn.make(snapshot: latest, items: items,
                                         aiRemaining: items.contains(.aiQuota) ? aiRemaining() : nil,
                                         aiSpeed: tokenSpeed?.speed(), unit: prefs.tempUnit,
                                         fanMode: prefs.menuBarFanMode, temperatureMode: prefs.menuBarTemperatureMode)
        // 保持唤醒开着的时候在最前面加一列（收起时也留着）：免得开了忘了关
        if let awake = awakeColumn?() { columns.insert(MenuBarColumn(top: awake.top, bottom: awake.bottom), at: 0) }
        // 有智能体在等你：放在最前面，收起时也留着（就是要让人看见）
        if let agents = agentsColumn?() { columns.insert(agents, at: 0) }
        // 头像：设置里关掉了、但一项数字都没选（或收起了）时也留着，不然菜单栏上什么都没有、点不到
        let avatar: ThemeSkin? = prefs.menuBarMascot || columns.isEmpty ? prefs.themeSkin : nil
        // 彩色头像要自己判断菜单栏深浅（模板图由系统着色，不用判断）
        let rings = prefs.menuBarStyle == "rings", colored = prefs.menuBarColored
        // 文字只显示取整后的读数。小数变动不应重建整张图，告警颜色变化仍会触发重绘。
        if !rings {
            for index in columns.indices { columns[index].fraction = nil }
        }
        let needsInk = colored || (avatar.map { !SkinMenuBarAvatar.image($0).isTemplate } ?? false)
        let key = RenderKey(columns: columns, avatar: avatar, dark: needsInk ? menuBarIsDark() : false, rings: rings, colored: colored)
        guard key != lastKey || menuBarImage == nil else { return }
        lastKey = key
        menuBarImage = MenuBarLabelImage.make(columns, avatar: avatar.map { SkinMenuBarAvatar.image($0) }, dark: key.dark,
                                              rings: rings, colored: colored)
    }

    /// 菜单栏现在是深色还是浅色：看本 App 状态栏按钮所在窗口的外观（变了就重画）；找不到就看系统外观
    private func menuBarIsDark() -> Bool {
        let bar = NSApp.windows.first {
            String(describing: type(of: $0)).contains("StatusBarWindow") && $0.isVisible && $0.screen != nil && $0.frame.minY >= 0
        }
        if let bar {
            if observedBar !== bar {
                observedBar = bar
                appearanceObservation = bar.observe(\.effectiveAppearance) { [weak self] _, _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.renderMenuBar() } }
                }
            }
            return bar.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        return UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }
}

/// 菜单栏上的一列：上下两行小字
struct MenuBarColumn: Equatable {
    /// 数值高了（或者剩得少了）的提醒程度：彩色时数字 / 圆环变黄、变红
    enum Alert: Equatable { case normal, warn, danger }

    var top: String
    var bottom: String
    /// 网速那一列：两行都是数字、右对齐、固定宽度
    var isNetwork = false
    /// 百分比类的指标（CPU、GPU、内存、磁盘剩余、AI 余量）：0…1，圆环样式下画成一个圆环
    var fraction: Double? = nil
    /// 是哪个指标（圆环按它上色）
    var metric: MenuBarItem? = nil
    var alert: Alert = .normal

    static func alert(_ value: Double?, warn: Double, danger: Double) -> Alert {
        guard let value else { return .normal }
        return value >= danger ? .danger : value >= warn ? .warn : .normal
    }

    /// 剩得越少越要紧的那种（磁盘剩余、AI 余量）
    static func lowAlert(_ value: Double?, warn: Double, danger: Double) -> Alert {
        guard let value else { return .normal }
        return value < danger ? .danger : value < warn ? .warn : .normal
    }

    static func make(snapshot: MonitorSnapshot?, items: [MenuBarItem], aiRemaining: Double?, aiSpeed: Double? = nil,
                     unit: TemperatureUnit = .celsius, fanMode: String = "max",
                     temperatureMode: MenuBarTemperatureMode = .average) -> [MenuBarColumn] {
        func percent(_ v: Double?) -> String {
            guard let v else { return "--" }
            return "\(Int((v * 100).rounded()))%"
        }
        func compactBytes(_ b: Int64) -> String {
            let gb = Double(b) / 1e9
            return gb >= 100 ? String(format: "%.0fG", gb) : String(format: "%.1fG", gb)
        }
        let freeFraction: Double? = snapshot.flatMap { $0.disk.total > 0 ? Double($0.disk.free) / Double($0.disk.total) : nil }
        return items.compactMap { item -> MenuBarColumn? in
            switch item {
            case .power:
                // 读不到整机功耗的机器上不占位置。笔记本用电池管理芯片报的整机负载，和面板里电源那一块一样
                guard let w = snapshot?.power?.system ?? snapshot?.sensors.systemPower else { return nil }
                return MenuBarColumn(top: L("功耗"), bottom: w < 100 ? String(format: "%.1fW", w) : String(format: "%.0fW", w))
            case .fan:
                // 没有风扇的机器上不占位置。几个风扇时按设置取最快 / 平均 / 最慢的那个；图标不转（转起来菜单栏要一直重画）
                guard let fans = snapshot?.sensors.fans, !fans.isEmpty else { return nil }
                let rpms = fans.map(\.rpm)
                let rpm = fanMode == "min" ? rpms.min()! : fanMode == "avg" ? rpms.reduce(0, +) / Double(rpms.count) : rpms.max()!
                let level = fans.map(\.level).max() ?? 0
                return MenuBarColumn(top: L("风扇"), bottom: "\(Int(rpm.rounded()))", metric: .fan,
                                     alert: level >= 0.85 ? .danger : level >= 0.6 ? .warn : .normal)
            case .network:
                return MenuBarColumn(top: "↑ " + SpeedFormat.compact(snapshot?.network.upload ?? 0),
                                     bottom: "↓ " + SpeedFormat.compact(snapshot?.network.download ?? 0), isNetwork: true)
            case .cpu:
                let v = snapshot?.cpu.total
                return MenuBarColumn(top: "CPU", bottom: percent(v), fraction: v, metric: .cpu, alert: alert(v, warn: 0.75, danger: 0.9))
            case .gpu:
                let v = snapshot?.gpu?.utilization
                return MenuBarColumn(top: "GPU", bottom: percent(v), fraction: v, metric: .gpu, alert: alert(v, warn: 0.8, danger: 0.95))
            case .temperature:
                let t = snapshot.flatMap { temperatureMode.value(in: $0.sensors) }
                return MenuBarColumn(top: L("温度"), bottom: t.map { unit.short($0) } ?? "--", metric: .temperature,
                                     alert: alert(t, warn: 75, danger: 90))
            case .memory:
                let v = snapshot?.memory.usedFraction
                return MenuBarColumn(top: L("内存"), bottom: percent(v), fraction: v, metric: .memory, alert: alert(v, warn: 0.85, danger: 0.93))
            case .disk:
                return MenuBarColumn(top: L("磁盘"), bottom: snapshot.map { compactBytes($0.disk.free) } ?? "--", metric: .disk,
                                     alert: lowAlert(freeFraction, warn: 0.1, danger: 0.05))
            case .diskPercent:
                // 显示的是剩余百分比，圆环画的也是剩余
                return MenuBarColumn(top: L("磁盘"), bottom: percent(freeFraction), fraction: freeFraction, metric: .diskPercent,
                                     alert: lowAlert(freeFraction, warn: 0.1, danger: 0.05))
            case .aiQuota:
                return MenuBarColumn(top: "AI", bottom: aiRemaining.map { "\(Int($0.rounded()))%" } ?? "--",
                                     fraction: aiRemaining.map { max(0, min(1, $0 / 100)) }, metric: .aiQuota,
                                     alert: lowAlert(aiRemaining, warn: 25, danger: 10))
            case .aiSpeed:
                // 最近 2 分钟没有回复时是 0
                let v = aiSpeed ?? 0
                return MenuBarColumn(top: "TPS", bottom: v >= 999.5 ? String(format: "%.1fK", v / 1000) : "\(Int(v.rounded()))")
            }
        }
    }
}

/// 把几列小字画成菜单栏用的图（高 22pt，列间距 7pt；网速列宽 54pt、右对齐，其他列至少 28pt、居中）。
/// 没有头像（或头像是模板图）时整张是模板图，系统按菜单栏深浅着色；头像是彩色的时整张图不能当模板图，
/// 字的颜色按菜单栏深浅自己选（dark：深色菜单栏用白字）。菜单栏标签只认一张图，所以头像和字画在同一张里
enum MenuBarLabelImage {
    static let height: CGFloat = 22
    static let spacing: CGFloat = 7
    static let avatarGap: CGFloat = 5

    /// 圆环的直径、线宽。环下面还要放一行小标签（CPU、内存……），所以环比菜单栏的高度小一圈
    static let ringSize: CGFloat = 14.5
    static let ringLine: CGFloat = 2

    /// 菜单栏上用的颜色（深浅两种菜单栏上都看得清）。借鉴 Status Trio：指标各有各的颜色，上行 / 下行箭头分开上色
    static func color(_ metric: MenuBarItem?) -> NSColor {
        switch metric {
        case .cpu: return NSColor(srgbRed: 0.23, green: 0.62, blue: 1.0, alpha: 1)
        case .gpu: return NSColor(srgbRed: 0.69, green: 0.49, blue: 1.0, alpha: 1)
        case .memory: return NSColor(srgbRed: 0.20, green: 0.78, blue: 0.45, alpha: 1)
        case .disk, .diskPercent: return NSColor(srgbRed: 0.13, green: 0.76, blue: 0.86, alpha: 1)
        case .aiQuota, .aiSpeed: return NSColor(srgbRed: 0.96, green: 0.65, blue: 0.14, alpha: 1)
        default: return NSColor(srgbRed: 0.23, green: 0.62, blue: 1.0, alpha: 1)
        }
    }

    static let warnColor = NSColor(srgbRed: 0.98, green: 0.62, blue: 0.04, alpha: 1)
    static let dangerColor = NSColor(srgbRed: 1.0, green: 0.27, blue: 0.23, alpha: 1)
    static let uploadColor = NSColor(srgbRed: 1.0, green: 0.42, blue: 0.33, alpha: 1)
    static let downloadColor = NSColor(srgbRed: 0.20, green: 0.78, blue: 0.45, alpha: 1)

    static func alertColor(_ alert: MenuBarColumn.Alert) -> NSColor? {
        switch alert {
        case .normal: return nil
        case .warn: return warnColor
        case .danger: return dangerColor
        }
    }

    /// - rings: 百分比类的指标画成圆环（数字在环里），其余的还是两行小字
    /// - colored: 圆环按指标上色、数值高了变黄变红、上下行箭头分开上色。彩色的图不能当模板图，字的颜色按 dark 自己选
    static func make(_ columns: [MenuBarColumn], avatar: NSImage? = nil, dark: Bool = false, rings: Bool = false,
                     colored: Bool = false) -> NSImage {
        let template = (avatar?.isTemplate ?? true) && !colored
        let ink: NSColor = template ? .black : (dark ? .white : NSColor.black.withAlphaComponent(0.85))
        let value = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        let label = labelFont()
        // 网速那一列的宽度固定（数字变了不左右跳），按最宽的写法“↓ 999K/s”量出来，不多留空
        let networkWidth = ceil(NSAttributedString(string: "↓ 999K/s", attributes: [.font: value]).size().width) + 1
        struct Laid {
            var top = NSAttributedString()
            var bottom = NSAttributedString()
            var width: CGFloat = 0
            var alignRight = false
            /// 圆环：比例、颜色、环里的字、环下面的小标签
            var ring: (fraction: Double, color: NSColor, text: NSAttributedString, label: NSAttributedString)?
        }
        let laid = columns.map { c -> Laid in
            let alert = colored ? alertColor(c.alert) : nil
            if rings, let fraction = c.fraction {
                // 环里只放数字，不带百分号；三位数（100）用小一号的字
                let digits = c.bottom.replacingOccurrences(of: "%", with: "")
                let font = NSFont.monospacedDigitSystemFont(ofSize: digits.count >= 3 ? 5 : 6.5, weight: .bold)
                let text = NSAttributedString(string: digits, attributes: [.font: font, .foregroundColor: ink])
                let tint = colored ? (alert ?? color(c.metric)) : ink
                // 环下面写是哪个指标：只靠颜色分不清谁是谁
                let name = NSAttributedString(string: c.top, attributes: [.font: ringLabelFont(), .foregroundColor: ink.withAlphaComponent(0.8)])
                return Laid(width: max(ringSize, ceil(name.size().width)), ring: (max(0, min(1, fraction)), tint, text, name))
            }
            let top = NSMutableAttributedString(string: c.top, attributes: [.font: c.isNetwork ? value : label, .foregroundColor: ink])
            let bottom = NSMutableAttributedString(string: c.bottom, attributes: [.font: value, .foregroundColor: alert ?? ink])
            if colored, c.isNetwork {
                // 只给箭头上色，数字还是原来的颜色
                if c.top.hasPrefix("↑") { top.addAttribute(.foregroundColor, value: uploadColor, range: NSRange(location: 0, length: 1)) }
                if c.bottom.hasPrefix("↓") { bottom.addAttribute(.foregroundColor, value: downloadColor, range: NSRange(location: 0, length: 1)) }
            }
            let width = c.isNetwork ? networkWidth : max(28, ceil(max(top.size().width, bottom.size().width)))
            return Laid(top: top, bottom: bottom, width: width, alignRight: c.isNetwork)
        }
        let lead: CGFloat = avatar.map { $0.size.width + (laid.isEmpty ? 0 : avatarGap) } ?? 0
        let total = lead + laid.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, laid.count - 1))
        let image = NSImage(size: NSSize(width: max(1, total), height: height), flipped: true) { _ in
            if let avatar {
                let s = avatar.size
                avatar.draw(in: NSRect(x: 0, y: ((height - s.height) / 2).rounded(), width: s.width, height: s.height),
                            from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            var x: CGFloat = lead
            for l in laid {
                if let ring = l.ring {
                    // 环在上、标签在下，各自在这一列里居中
                    let labelSize = ring.label.size()
                    let rect = NSRect(x: x + (l.width - ringSize) / 2, y: 0.5, width: ringSize, height: ringSize)
                        .insetBy(dx: ringLine / 2, dy: ringLine / 2)
                    ring.label.draw(at: NSPoint(x: x + ((l.width - labelSize.width) / 2).rounded(), y: height - labelSize.height + 1))
                    let center = NSPoint(x: rect.midX, y: rect.midY)
                    let track = NSBezierPath(ovalIn: rect)
                    track.lineWidth = ringLine
                    ink.withAlphaComponent(template ? 0.28 : 0.22).setStroke()
                    track.stroke()
                    if ring.fraction > 0.005 {
                        // 从正上方开始顺时针（画布是翻转的：角度增大就是顺时针）
                        let arc = NSBezierPath()
                        arc.appendArc(withCenter: center, radius: rect.width / 2, startAngle: -90,
                                      endAngle: -90 + CGFloat(ring.fraction) * 360, clockwise: false)
                        arc.lineWidth = ringLine
                        arc.lineCapStyle = .round
                        ring.color.setStroke()
                        arc.stroke()
                    }
                    let size = ring.text.size()
                    ring.text.draw(at: NSPoint(x: (center.x - size.width / 2), y: (center.y - size.height / 2)))
                } else {
                    let s1 = l.top.size(), s2 = l.bottom.size()
                    // 两行叠在一起往里收 1pt，整体垂直居中
                    var y = ((height - (s1.height + s2.height - 1)) / 2).rounded()
                    for (text, size) in [(l.top, s1), (l.bottom, s2)] {
                        let dx = l.alignRight ? l.width - size.width : ((l.width - size.width) / 2).rounded()
                        text.draw(at: NSPoint(x: x + dx, y: y))
                        y += size.height - 1
                    }
                }
                x += l.width + spacing
            }
            return true
        }
        image.isTemplate = template
        return image
    }

    /// 圆环下面的小标签：比两行小字的标签再小一号
    private static func ringLabelFont() -> NSFont { NSFont.systemFont(ofSize: 6.5, weight: .semibold) }

    /// 上面一行的小标签：Geist 8pt（没注册上就用系统字体）
    private static func labelFont() -> NSFont {
        if PomeloFonts.available {
            let d = NSFontDescriptor(fontAttributes: [.family: "Geist", .traits: [NSFontDescriptor.TraitKey.weight: NSFont.Weight.medium]])
            if let f = NSFont(descriptor: d, size: 8), f.familyName == "Geist" { return f }
        }
        return NSFont.systemFont(ofSize: 8, weight: .medium)
    }
}

/// 菜单栏上的内容：两行小字，和 Lemon 的状态栏样式类似。渲染成模板图使用。
struct MenuBarLabelContent: View {
    let snapshot: MonitorSnapshot?
    let items: [MenuBarItem]
    /// AI 订阅剩得最少的那个窗口（%）
    var aiRemaining: Double? = nil

    var body: some View {
        HStack(spacing: 7) {
            ForEach(Array(MenuBarColumn.make(snapshot: snapshot, items: items, aiRemaining: aiRemaining).enumerated()), id: \.offset) { _, c in
                if c.isNetwork {
                    VStack(alignment: .trailing, spacing: -1) {
                        Text(verbatim: c.top)
                        Text(verbatim: c.bottom)
                    }
                    .frame(width: 54, alignment: .trailing)
                } else {
                    VStack(spacing: -1) {
                        Text(verbatim: c.top).font(.geist(8, .medium))
                        Text(verbatim: c.bottom)
                    }
                    .frame(minWidth: 28)
                }
            }
        }
        .font(.system(size: 9, weight: .semibold).monospacedDigit())
        .foregroundStyle(.black)
        .frame(height: 22)
        .fixedSize()
    }
}
