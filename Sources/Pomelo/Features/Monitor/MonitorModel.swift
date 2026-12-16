import AppKit
import Observation
import PomeloCore
import SwiftUI

/// 菜单栏上可以显示的指标
enum MenuBarItem: String, CaseIterable, Identifiable {
    case network, cpu, gpu, memory, temperature, disk, diskPercent, aiQuota, aiSpeed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .network: return L("网速")
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return L("内存")
        case .temperature: return L("温度")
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
        // 菜单栏没开、也没有界面在看时，停止采样
        if detailViewers == 0 && !prefs.showMenuBarMonitor { stop() }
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
        installFoldGesture()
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
        guard !sampling else { return }
        sampling = true
        let withProcesses = showsDetail
        // 温度、风扇读一遍要几十次 SMC 调用：有界面在看、或者菜单栏上显示温度时 4 秒一次，否则 15 秒一次
        // （后台只用它来判断“是不是很烫”和画历史曲线）
        let showsTemperature = !prefs.menuBarCollapsed && prefs.menuBarItems.contains(MenuBarItem.temperature.rawValue)
        let sensorInterval = withProcesses || showsTemperature ? 3.9 : 15
        let sampler = self.sampler
        queue.async {
            let s = sampler.sample(includeProcesses: withProcesses, sensorInterval: sensorInterval)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.apply(s) }
            }
        }
    }

    private func apply(_ s: MonitorSnapshot) {
        sampling = false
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
        let hot = (s.sensors.cpu ?? 0) >= 90 || s.cpu.total >= 0.9
        if hot != isHot { isHot = hot }
        if showsDetail { publish() }
        renderMenuBar()
    }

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
    }

    /// 上次画的内容：没变就不重画
    private struct RenderKey: Equatable {
        var columns: [MenuBarColumn]
        var avatar: ThemeSkin?
        var dark: Bool
    }
    @ObservationIgnored private var lastKey: RenderKey?
    /// 盯着菜单栏按钮所在窗口的深浅（菜单栏跟着系统外观、macOS 26 起还跟着壁纸变深变浅）
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?
    @ObservationIgnored private weak var observedBar: NSWindow?

    /// 用 AppKit 在 CPU 上画菜单栏的图（左边形象头像，右边几列小字）。
    /// 不用 SwiftUI 的 ImageRenderer：在 App 里它走 GPU（RenderBox），每 2 秒画一次会一直占着 270 MB 左右的显存池
    func renderMenuBar() {
        let items = prefs.menuBarItems.compactMap(MenuBarItem.init(rawValue:))
        // 收起时只留头像，不显示数字
        let collapsed = items.isEmpty || prefs.menuBarCollapsed
        updateTokenSpeed(running: !collapsed && items.contains(.aiSpeed))
        let columns = collapsed ? [] : MenuBarColumn.make(snapshot: latest, items: items, aiRemaining: aiRemaining(),
                                                          aiSpeed: tokenSpeed?.speed())
        // 头像：设置里关掉了、但一项数字都没选（或收起了）时也留着，不然菜单栏上什么都没有、点不到
        let avatar: ThemeSkin? = prefs.menuBarMascot || columns.isEmpty ? prefs.themeSkin : nil
        // 彩色头像要自己判断菜单栏深浅（模板图由系统着色，不用判断）
        let needsInk = avatar.map { !SkinMenuBarAvatar.image($0).isTemplate } ?? false
        let key = RenderKey(columns: columns, avatar: avatar, dark: needsInk ? menuBarIsDark() : false)
        guard key != lastKey || menuBarImage == nil else { return }
        lastKey = key
        menuBarImage = MenuBarLabelImage.make(columns, avatar: avatar.map { SkinMenuBarAvatar.image($0) }, dark: key.dark)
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
    var top: String
    var bottom: String
    /// 网速那一列：两行都是数字、右对齐、固定宽度
    var isNetwork = false

    static func make(snapshot: MonitorSnapshot?, items: [MenuBarItem], aiRemaining: Double?, aiSpeed: Double? = nil) -> [MenuBarColumn] {
        func percent(_ v: Double?) -> String {
            guard let v else { return "--" }
            return "\(Int((v * 100).rounded()))%"
        }
        func compactBytes(_ b: Int64) -> String {
            let gb = Double(b) / 1e9
            return gb >= 100 ? String(format: "%.0fG", gb) : String(format: "%.1fG", gb)
        }
        return items.map { item in
            switch item {
            case .network:
                return MenuBarColumn(top: "↑ " + SpeedFormat.compact(snapshot?.network.upload ?? 0),
                                     bottom: "↓ " + SpeedFormat.compact(snapshot?.network.download ?? 0), isNetwork: true)
            case .cpu:
                return MenuBarColumn(top: "CPU", bottom: percent(snapshot?.cpu.total))
            case .gpu:
                return MenuBarColumn(top: "GPU", bottom: percent(snapshot?.gpu?.utilization))
            case .temperature:
                return MenuBarColumn(top: L("温度"), bottom: snapshot?.sensors.cpu.map { "\(Int($0.rounded()))°" } ?? "--")
            case .memory:
                return MenuBarColumn(top: L("内存"), bottom: percent(snapshot?.memory.usedFraction))
            case .disk:
                return MenuBarColumn(top: L("磁盘"), bottom: snapshot.map { compactBytes($0.disk.free) } ?? "--")
            case .diskPercent:
                return MenuBarColumn(top: L("磁盘"), bottom: percent(snapshot.flatMap {
                    $0.disk.total > 0 ? Double($0.disk.free) / Double($0.disk.total) : nil
                }))
            case .aiQuota:
                return MenuBarColumn(top: "AI", bottom: aiRemaining.map { "\(Int($0.rounded()))%" } ?? "--")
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

    static func make(_ columns: [MenuBarColumn], avatar: NSImage? = nil, dark: Bool = false) -> NSImage {
        let template = avatar?.isTemplate ?? true
        let ink: NSColor = template ? .black : (dark ? .white : NSColor.black.withAlphaComponent(0.85))
        let value = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        let label = labelFont()
        struct Laid {
            let top: NSAttributedString
            let bottom: NSAttributedString
            let width: CGFloat
            let alignRight: Bool
        }
        let laid = columns.map { c -> Laid in
            let top = NSAttributedString(string: c.top, attributes: [.font: c.isNetwork ? value : label, .foregroundColor: ink])
            let bottom = NSAttributedString(string: c.bottom, attributes: [.font: value, .foregroundColor: ink])
            let width = c.isNetwork ? 54 : max(28, ceil(max(top.size().width, bottom.size().width)))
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
                let s1 = l.top.size(), s2 = l.bottom.size()
                // 两行叠在一起往里收 1pt，整体垂直居中
                var y = ((height - (s1.height + s2.height - 1)) / 2).rounded()
                for (text, size) in [(l.top, s1), (l.bottom, s2)] {
                    let dx = l.alignRight ? l.width - size.width : ((l.width - size.width) / 2).rounded()
                    text.draw(at: NSPoint(x: x + dx, y: y))
                    y += size.height - 1
                }
                x += l.width + spacing
            }
            return true
        }
        image.isTemplate = template
        return image
    }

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
