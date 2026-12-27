import AppKit
import Observation
import PomeloCore
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case junk, spaceLens, largeFiles, duplicates, similarPhotos, uninstaller, startup, projects, monitor, systemInfo, tasks, notes, controls, mouse, display, speedTest, wallpaper, environment, repos, terminals, extensions, services, aiUsage, settings

    var id: String { rawValue }

    /// 中文原文（清理记录里保存它，显示时再翻译）
    var titleKey: String {
        switch self {
        case .junk: return LKey("智能清理")
        case .spaceLens: return LKey("空间透镜")
        case .largeFiles: return LKey("大文件")
        case .duplicates: return LKey("重复文件")
        case .similarPhotos: return LKey("相似照片")
        case .uninstaller: return LKey("应用卸载")
        case .startup: return LKey("开机自启项")
        case .projects: return LKey("项目清理")
        case .monitor: return LKey("系统监控")
        case .systemInfo: return LKey("本机信息")
        case .tasks: return LKey("任务")
        case .notes: return LKey("笔记")
        case .controls: return LKey("控制中心")
        case .mouse: return LKey("鼠标增强")
        case .display: return LKey("显示器")
        case .speedTest: return LKey("测速")
        case .wallpaper: return LKey("壁纸")
        case .environment: return LKey("开发环境")
        case .repos: return LKey("项目")
        case .terminals: return LKey("终端")
        case .extensions: return LKey("扩展与包")
        case .services: return LKey("服务与端口")
        case .aiUsage: return LKey("AI 用量")
        case .settings: return LKey("设置")
        }
    }

    var title: String { L10n.lookup(titleKey) }

    var subtitle: String {
        switch self {
        case .junk: return L("缓存、日志、浏览器、聊天软件、开发工具")
        case .spaceLens: return L("看清是什么占满了磁盘")
        case .largeFiles: return L("找出体积大、久未使用的文件")
        case .duplicates: return L("内容完全相同的文件")
        case .similarPhotos: return L("连拍、重复保存的相似图片")
        case .uninstaller: return L("彻底卸载应用及其残留")
        case .startup: return L("登录时打开的应用、开机就运行的后台项目，可以停用和恢复")
        case .projects: return L("node_modules、target、build 等")
        case .monitor: return L("CPU、内存、网络、磁盘读写与进程")
        case .systemInfo: return L("这台电脑的硬件、系统、显示器、存储、网络、安全状态和外设")
        case .tasks: return L("任务看板：截止、提醒、清单和进展，AI 工具也能通过 MCP 列任务、记进展")
        case .notes: return L("页面、块编辑器、数据库，存在本机的 Markdown 文件里")
        case .controls: return L("保持唤醒、音频设备和音量、常用系统开关、最耗电的应用")
        case .mouse: return L("平滑滚动、侧键前进后退、按住拖动切换桌面")
        case .display: return L("外接显示器的硬件亮度、对比度，键盘亮度键")
        case .speedTest: return L("磁盘读写速度、网速和网络响应能力")
        case .wallpaper: return L("4K 二次元插画、必应历年的每日一图、维基精选摄影和主题壁纸，按分类和横竖屏挑，一键设为桌面、定时自动换")
        case .environment: return L("各语言的版本、PATH 体检，安装和切换默认版本")
        case .repos: return L("本机的 git 仓库：分支、改动、技术栈，一键用编辑器 / 终端 / Claude Code 打开")
        case .terminals: return L("每个项目、worktree 的终端放在一起：实时画面、智能体在不在等你，点开就能打字（实验，用 tmux）")
        case .extensions: return L("编辑器扩展、Homebrew、全局包、AI 工具的 MCP 服务器")
        case .services: return L("正在监听的端口、容器、Homebrew 服务、后台任务")
        case .aiUsage: return L("订阅额度还剩多少、什么时候重置，Claude Code、Codex、Antigravity 用了多少 token，智能体会话在不在等你")
        case .settings: return L("外观、权限、清理方式、启动器、风扇、开发工具")
        }
    }

    var symbol: String {
        switch self {
        case .junk: return "sparkles"
        case .spaceLens: return "circle.hexagongrid"
        case .largeFiles: return "doc.badge.arrow.up"
        case .duplicates: return "doc.on.doc"
        case .similarPhotos: return "photo.stack"
        case .uninstaller: return "xmark.app"
        case .projects: return "hammer"
        case .monitor: return "gauge.with.dots.needle.67percent"
        case .systemInfo: return "info.circle"
        case .controls: return "switch.2"
        case .notes: return "note.text"
        case .startup: return "power"
        case .tasks: return "checklist"
        case .mouse: return "computermouse"
        case .display: return "sun.max"
        case .speedTest: return "speedometer"
        case .wallpaper: return "photo.on.rectangle.angled"
        case .environment: return "terminal"
        case .repos: return "folder.badge.gearshape"
        case .terminals: return "rectangle.split.2x2"
        case .extensions: return "puzzlepiece.extension"
        case .services: return "network"
        case .aiUsage: return "chart.bar.xaxis"
        case .settings: return "gearshape"
        }
    }

    /// ⌘1…⌘0 给原来的模块，开发工具用 ⌥⌘1…
    var shortcutModifiers: EventModifiers {
        switch self {
        case .environment, .repos, .terminals, .extensions, .services, .aiUsage, .speedTest, .wallpaper, .tasks, .systemInfo, .controls, .startup, .notes: return [.command, .option]
        default: return .command
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .junk: return "1"
        case .spaceLens: return "2"
        case .largeFiles: return "3"
        case .duplicates: return "4"
        case .similarPhotos: return "5"
        case .uninstaller: return "6"
        case .projects: return "7"
        case .monitor: return "8"
        case .mouse: return "9"
        case .display: return "0"
        case .environment: return "1"
        case .repos: return "2"
        case .extensions: return "3"
        case .services: return "4"
        case .aiUsage: return "5"
        case .speedTest: return "6"
        case .wallpaper: return "7"
        case .tasks: return "8"
        case .systemInfo: return "9"
        case .controls: return "0"
        case .startup: return "-"
        case .notes: return "="
        case .terminals: return "t"
        case .settings: return ","
        }
    }
}

/// 全局状态：磁盘信息、权限、应用索引、各模块的视图模型。
@MainActor
@Observable
final class AppModel {
    var section: AppSection = .junk
    /// 设置页当前的分页
    var settingsTab: SettingsTab = .general
    var disk = DiskInfo.current()
    /// 启动盘以外的卷：外置硬盘、U 盘、SD 卡、网络共享（不含挂载的磁盘映像）
    private(set) var volumes: [VolumeInfo] = []
    @ObservationIgnored private var volumesLoading = false
    @ObservationIgnored private var volumesStale = false
    var hasFullDiskAccess = Permissions.hasFullDiskAccess()
    private(set) var catalog: AppCatalog?

    let prefs: Preferences
    let history = HistoryStore()
    let monitor: MonitorModel

    /// 主窗口（用于从菜单栏面板把它带到前台）
    @ObservationIgnored weak var mainWindow: NSWindow?
    /// 主窗口是否显示（关闭后常驻后台时为 false；监控页据此暂停进程采样）
    var mainWindowVisible = true
    /// 主窗口现在是否真的在屏幕上：隐藏、收进程序坞、被别的窗口完全挡住、在别的桌面时都是 false。
    /// 持续动画和监控页的刷新据此停下来（和 mainWindowVisible 不同：那个只管“用户有没有把窗口关到后台”）
    private(set) var mainWindowOnScreen = true
    func mainWindowOnScreenChanged(_ onScreen: Bool) {
        if mainWindowOnScreen != onScreen { mainWindowOnScreen = onScreen }
    }
    /// 主窗口的界面还在不在：隐藏 1 分钟后拆掉，释放内存和显存
    var mainContentAlive = true
    @ObservationIgnored private var teardownWork: DispatchWorkItem?
    @ObservationIgnored private lazy var closeInterceptor = WindowCloseInterceptor(model: self)
    @ObservationIgnored private var keyMonitor: Any?
    /// 作为登录项启动：只出现在菜单栏，不弹主窗口
    @ObservationIgnored var startHidden = false

    /// 侧边栏的调色盘弹出框开没开。状态放在这里、弹出框挂在 RootView 外面（PomeloApp 里的 ThemePaletteHost）：
    /// 选一次形象主题 / 主题色整棵界面都会重建，弹出框要是跟着界面一起重建就会关掉，一次只能选一个
    var themePaletteOpen = false {
        didSet { if oldValue && !themePaletteOpen { themePaletteClosedAt = Date() } }
    }
    /// 弹出框上一次关掉的时间（点调色盘按钮关掉它时，这一下点击不能又把它打开）
    @ObservationIgnored private(set) var themePaletteClosedAt = Date.distantPast

    /// ⌘F：每按一次加一，当前页的搜索框看到它变了就把键盘焦点拿过去（见 PageShortcuts.swift）
    private(set) var searchFocusTick = 0

    init() {
        let prefs = Preferences()
        self.prefs = prefs
        self.monitor = MonitorModel(prefs: prefs)
        // 菜单栏监控关着、但开了系统负载提醒时也要在后台采样
        if prefs.showMenuBarMonitor || prefs.anyLoadAlert { monitor.start() }
        // 真的要退出（不是收到菜单栏）时，AppDelegate 来问一声有没有做到一半的事
        AppDelegate.workInFlight = { [weak self] in
            MainActor.assumeIsolated { self?.workInFlight() ?? [] }
        }
    }

    @ObservationIgnored lazy var junk = JunkViewModel(app: self)
    @ObservationIgnored lazy var spaceLens = SpaceLensViewModel(app: self)
    @ObservationIgnored lazy var largeFiles = LargeFilesViewModel(app: self)
    @ObservationIgnored lazy var duplicates = DuplicatesViewModel(app: self)
    @ObservationIgnored lazy var similar = SimilarViewModel(app: self)
    @ObservationIgnored lazy var uninstaller = UninstallerViewModel(app: self)
    @ObservationIgnored lazy var projects = ProjectsViewModel(app: self)
    /// 类 Raycast 的启动器（全局快捷键唤出）
    @ObservationIgnored lazy var launcher = LauncherController(app: self)
    /// 鼠标增强（平滑滚动、按键自定义）
    @ObservationIgnored lazy var mouse = MouseController(app: self)
    /// 显示器亮度
    @ObservationIgnored lazy var display = DisplayController()
    /// 开发工具：命令执行与确认
    @ObservationIgnored let tasks = DevTaskCenter()
    /// 开发环境
    @ObservationIgnored lazy var devEnv = EnvironmentModel(app: self)
    /// 项目（git 仓库）
    @ObservationIgnored lazy var repos = ReposModel(app: self)
    /// 终端（实验）：大肥鱼管家自己的 tmux 服务器上的终端
    @ObservationIgnored lazy var terminals = TerminalsModel(app: self)
    @ObservationIgnored lazy var mcpIntegration = MCPIntegrationModel(app: self)
    /// 扩展与包
    @ObservationIgnored lazy var extensions = ExtensionsModel(app: self)
    /// 服务与端口
    @ObservationIgnored lazy var services = ServicesModel(app: self)
    /// AI 用量：订阅余量、token 消耗（后台每 5 分钟更新，给菜单栏面板和桌面小组件）
    @ObservationIgnored lazy var aiUsage = AIUsageModel(app: self)
    /// 桌面小组件的数据快照
    @ObservationIgnored lazy var widgets = WidgetBridge(app: self)
    /// 系统通知：AI 额度、磁盘空间不足
    @ObservationIgnored lazy var notifier = Notifier(app: self)
    /// 系统负载提醒、过热降频提醒（每次采样后检查）
    @ObservationIgnored lazy var monitorAlerts = MonitorAlerts(app: self)
    /// 智能体状态提醒：Claude Code、Codex 的会话在等你 / 做完了（钩子写的事件文件）
    @ObservationIgnored lazy var agentSessions = AgentSessionsModel(app: self)
    /// 检查更新（GitHub 上最新发布的版本）
    @ObservationIgnored lazy var updates = UpdateChecker(app: self)
    /// 测速：磁盘读写、网速
    @ObservationIgnored lazy var speedTest = SpeedTestModel(app: self)
    @ObservationIgnored lazy var wallpaper = WallpaperModel(app: self)
    /// 任务看板（和命令行、MCP 共用一个文件；盯着文件夹，别处改了马上跟着变、重新排提醒）
    @ObservationIgnored lazy var taskBoard = TaskBoardModel(app: self)
    /// 本机信息：这台电脑和系统的各种详细信息
    @ObservationIgnored lazy var systemInfo = SystemInfoModel(app: self)
    @ObservationIgnored lazy var controls = ControlsModel(app: self)
    @ObservationIgnored lazy var startup = StartupModel(app: self)
    @ObservationIgnored lazy var notes = NotesModel(app: self)
    /// 风扇控制：模式、曲线、手动转速，和特权服务的连接（自动模式下什么都不跑）
    @ObservationIgnored lazy var fanControl = FanControlModel(app: self)
    /// 定时自动清理（默认关闭）
    @ObservationIgnored lazy var autoCleaner = AutoCleaner(app: self)

    @ObservationIgnored private var timer: Timer?

    var ownBundleID: String { Bundle.main.bundleIdentifier ?? Brand.bundleID }

    func bootstrap() async {
        refreshDisk()
        #if DEBUG
        // 调试：把页面渲染成图片后退出（不启动启动器、剪贴板、鼠标增强，不影响正在运行的大肥鱼管家）
        //   .build/debug/Pomelo -PomeloBackgroundTest -PomeloRenderPages <输出目录>
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-PomeloRenderPages"), i + 1 < args.count {
            // 调试自检：⌘F / ⌘R、回车勾选、调色盘弹出框这些截图看不出来的交互（PageShortcuts.swift 末尾）
            //   scripts/render_preview.sh <目录> zh -PomeloShellSelfTest
            if args.contains("-PomeloShellSelfTest") {
                runShellSelfTest(outDir: args[i + 1])
                return
            }
            let pages = args[(i + 2)...].prefix { !$0.hasPrefix("-") }
            // 示例数据的页面不列本机的外接盘
            volumes = pages.contains { $0.contains("sample") } ? [] : Volumes.mounted().filter { $0.kind != .startup }
            renderPagesForDebug(outDir: args[i + 1], pages: Array(pages))
            return
        }
        #endif
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshDisk()
                // 外置盘的剩余空间只在有界面显示它的时候跟着刷新；插拔另有通知
                if (self.mainWindowVisible && self.mainWindowOnScreen) || self.monitor.popoverOnScreen { self.refreshVolumes() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDisk()
                self?.refreshVolumes()
                self?.hasFullDiskAccess = Permissions.hasFullDiskAccess()
            }
        }
        // 插上、拔掉、改名外置盘时马上更新列表
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshVolumes() }
            }
        }
        refreshVolumes()
        launcher.start()
        display.start()
        mouse.start()
        notifier.start()
        fanControl.start()
        monitor.aiRemaining = { [weak self] in self?.aiUsage.menuBarRemaining }
        monitor.onSample = { [weak self] s in self?.monitorAlerts.check(s) }
        monitorAlerts.start()
        aiUsage.start()
        agentSessions.start()
        widgets.start()
        updates.start()
        autoCleaner.start()
        wallpaper.start()
        taskBoard.start()
        handleLaunchArguments()
        // 登录环境要跑一次登录 shell（慢的机器上好几秒）：提前在后台解析好，
        // 之后启动器、开发页面在主线程上拿到的就是缓存，不会卡界面
        Task.detached(priority: .utility) { _ = LoginEnvironment.current() }
        _ = await loadCatalog()
    }

    /// 调试用启动参数（只会触发只读的扫描，不会删除任何东西）：
    ///   open Dafeiyu.app --args -PomeloSection junk -PomeloAutoScan
    private func handleLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        // 调试：把菜单栏标签和监控面板离屏渲染成图片后退出（不需要点亮屏幕）
        if let i = args.firstIndex(of: "-PomeloRenderMonitor"), i + 1 < args.count {
            let dir = args[i + 1]
            monitor.beginDetail()
            Task { @MainActor in
                for _ in 0..<8 {
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    monitor.tick()
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
                @MainActor func save(_ view: some View, _ name: String) {
                    let r = ImageRenderer(content: view)
                    r.scale = 2
                    if let img = r.nsImage, let tiff = img.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: Paths.join(dir, name)))
                    }
                }
                let items = MenuBarItem.allCases
                save(MenuBarLabelContent(snapshot: monitor.snapshot, items: items).padding(4).background(Color.white), "menubar-light.png")
                save(MonitorPopover().environment(self).background(Theme.page).momentsAppearance(), "popover-dark.png")
                save(MonitorPage(previewMode: true).environment(self).background(Theme.page).momentsAppearance(), "page-dark.png")
                save(ControlsGallery().momentsAppearance(), "hero.png")
                for s in [AppSection.junk, .settings, .largeFiles, .mouse] {
                    section = s
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    save(RootView().environment(self).frame(width: 1240, height: 780), "root-\(s.rawValue).png")
                }
                exit(0)
            }
            return
        }
        #if DEBUG
        // 调试：量常驻后台时空转的 CPU（见 IdleProbe.swift、scripts/idle_probe.sh）
        if args.contains("-PomeloIdleProbe") {
            runIdleProbe(showWindow: args.contains("-PomeloIdleProbeWindow"))
            return
        }
        // 调试：启动器自检（搜索、按键、屏幕外截图；不执行任何操作）
        if let i = args.firstIndex(of: "-PomeloLauncherSelfTest"), i + 1 < args.count {
            launcher.runSelfTest(outDir: args[i + 1])
            return
        }
        #endif
        // 调试：模拟点击红色关闭按钮 → 检查 App 仍在运行、窗口已隐藏 → 模拟点程序坞图标重新打开
        if args.contains("-PomeloTestClose") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let w = mainWindow else { print("TEST no window"); exit(1) }
                w.standardWindowButton(.closeButton)?.performClick(nil)
                try? await Task.sleep(nanoseconds: 800_000_000)
                print("TEST after close: windowVisible=\(w.isVisible) appRunning=true policy=\(NSApp.activationPolicy().rawValue) modelVisible=\(mainWindowVisible)")
                let reopened = AppDelegate.reopenHandler?() ?? false
                try? await Task.sleep(nanoseconds: 800_000_000)
                print("TEST after reopen: handled=\(reopened) windowVisible=\(w.isVisible) sameWindow=\(mainWindow === w) policy=\(NSApp.activationPolicy().rawValue)")
                fflush(stdout)
                exit(0)
            }
        }
        // 调试：模拟 ⌘Q → 检查只隐藏到菜单栏 → 再走“彻底退出”
        if args.contains("-PomeloTestQuit") {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                NSApp.terminate(nil)
                try? await Task.sleep(nanoseconds: 800_000_000)
                print("TEST after ⌘Q: alive=true windowVisible=\(mainWindow?.isVisible ?? false) policy=\(NSApp.activationPolicy().rawValue)")
                fflush(stdout)
                AppDelegate.quitCompletely()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                print("TEST quitCompletely did not exit")
                fflush(stdout)
            }
        }
        if let i = args.firstIndex(of: "-PomeloSection"), i + 1 < args.count,
           let s = AppSection(rawValue: args[i + 1]) {
            section = s
        }
        guard args.contains("-PomeloAutoScan") else { return }
        switch section {
        case .junk: junk.startScan()
        case .spaceLens: spaceLens.scan(path: Paths.home)
        case .largeFiles: largeFiles.scan()
        case .duplicates: duplicates.scan()
        case .similarPhotos: similar.scan()
        case .uninstaller: uninstaller.loadApps()
        case .projects: projects.scan()
        case .monitor, .mouse, .display, .settings, .speedTest, .wallpaper, .tasks, .systemInfo, .controls, .startup, .notes: break
        case .environment: devEnv.scan()
        case .repos: repos.scan()
        case .terminals: terminals.refresh()
        case .extensions: extensions.reloadAll()
        case .services: services.refresh()
        case .aiUsage: aiUsage.refresh(force: true)
        }
    }

    /// “可清除空间”计算较慢且会唤醒系统的 cache_delete 服务，2 分钟才重新算一次
    @ObservationIgnored private var purgeableCheckedAt = Date.distantPast

    func refreshDisk(force: Bool = false) {
        let refresh = force || Date().timeIntervalSince(purgeableCheckedAt) > 120
        let info = DiskInfo.current(includePurgeable: refresh, previousPurgeable: disk.purgeable)
        if refresh { purgeableCheckedAt = Date() }
        if info != disk { disk = info }
        notifier.checkDisk(info)
    }

    /// 重新读一遍卷列表。放在后台读：坏掉的盘、连不上的网络共享都可能很慢，界面不等它
    func refreshVolumes() {
        if volumesLoading {
            volumesStale = true   // 正在读的这一遍可能是插拔之前的，读完再来一遍
            return
        }
        volumesLoading = true
        Task.detached(priority: .utility) {
            let list = Volumes.mounted().filter { $0.kind != .startup }
            await MainActor.run {
                self.volumesLoading = false
                if list != self.volumes { self.volumes = list }
                if self.volumesStale {
                    self.volumesStale = false
                    self.refreshVolumes()
                }
            }
        }
    }

    /// 登录环境。还没解析过时要跑一次登录 shell（可能好几秒），所以不在主线程上跑
    nonisolated func loginEnvironment() async -> LoginEnvironment {
        if let env = await MainActor.run(body: { self.devEnv.env }) { return env }
        return LoginEnvironment.current()
    }

    /// 已安装应用索引。App 常驻后台可以好几天不退出，期间新装、删掉的应用都要认得
    /// （扫描把新装应用的数据当成“已卸载应用的残留”就麻烦了），所以超过 maxAge 秒就重新读一遍；force 时一定重读
    @ObservationIgnored private var catalogLoadedAt = Date.distantPast
    func loadCatalog(force: Bool = false, maxAge: TimeInterval = 30) async -> AppCatalog {
        if let catalog, !force, Date().timeIntervalSince(catalogLoadedAt) < maxAge { return catalog }
        let c = await Task.detached(priority: .userInitiated) { AppCatalog.load() }.value
        catalog = c
        catalogLoadedAt = Date()
        return c
    }

    /// 记录一次清理，刷新磁盘空间。
    func recordCleanup(module: String, report: RemovalReport, items: Int) {
        history.add(HistoryEntry(date: Date(), module: module, freedBytes: report.freedBytes,
                                 trashedBytes: report.trashedBytes, itemCount: items))
        refreshDisk(force: true)
    }

    // MARK: 主窗口与菜单栏

    /// 记录主窗口；作为登录项启动时直接收起到后台
    func registerMainWindow(_ window: NSWindow) {
        guard window !== mainWindow else { return }
        mainWindow = window
        mainWindowVisible = true
        // 点程序坞图标 / 再次打开 App 时复用这个窗口
        AppDelegate.reopenHandler = { [weak self] in
            MainActor.assumeIsolated { self?.revealMainWindow() ?? false }
        }
        // dafeiyu:// 链接（改名前的 pomelo:// 也认）：窗口就绪前收到的先排队。带着“是谁发来的”
        AppDelegate.urlHandler = { [weak self] url, sender in
            MainActor.assumeIsolated { self?.handleURL(url, sender: sender) }
        }
        let pending = AppDelegate.pendingURLs
        AppDelegate.pendingURLs.removeAll()
        for (url, sender) in pending { handleURL(url, sender: sender) }
        // 程序坞“退出” / ⌘Q：开着菜单栏监控时只关掉主界面
        AppDelegate.quitToMenuBarHandler = { [weak self] in
            MainActor.assumeIsolated { self?.quitToMenuBar() ?? false }
        }
        // 液态玻璃：窗口不画自己的底色，让毛玻璃背景透出桌面
        window.isOpaque = false
        window.backgroundColor = .clear
        // 点红色关闭按钮：只隐藏窗口，App 常驻后台（再次打开时状态都还在）
        if let close = window.standardWindowButton(.closeButton) {
            close.target = closeInterceptor
            close.action = #selector(WindowCloseInterceptor.closeClicked(_:))
        }
        // ⌘W 同样只隐藏
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let isCmdW = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
                    && event.charactersIgnoringModifiers?.lowercased() == "w"
                guard isCmdW else { return event }
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let w = self.mainWindow, NSApp.keyWindow === w else { return false }
                    self.hideMainWindow()
                    return true
                }
                return handled ? nil : event
            }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                if let w = note.object as? NSWindow { self?.mainWindowWillClose(w) }
            }
        }
        if startHidden && (prefs.showMenuBarMonitor || prefs.keepRunningInBackground) {
            startHidden = false
            hideMainWindow()
        }
    }

    /// 关闭主窗口。开启“常驻后台”时只隐藏窗口：
    /// 菜单栏监控开着就同时隐藏程序坞图标（只留菜单栏），否则保留程序坞图标方便再打开
    func hideMainWindow() {
        guard let w = mainWindow else { return }
        guard prefs.keepRunningInBackground else { w.close(); return }
        themePaletteOpen = false
        w.orderOut(nil)
        mainWindowVisible = false
        scheduleContentTeardown()
        if prefs.showMenuBarMonitor {
            DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        }
    }

    /// 窗口隐藏 1 分钟后还没再打开，就拆掉界面（再打开时重建）
    private func scheduleContentTeardown() {
        teardownWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.mainWindowVisible, self.mainContentAlive else { return }
                self.themePaletteOpen = false
                self.mainContentAlive = false
                self.releaseMemoryAfterTeardown()
            }
        }
        teardownWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    /// 处理 dafeiyu:// 链接（改名前的 pomelo:// 同样处理）（快捷指令、Alfred、脚本等外部工具使用）。
    /// 不会通过链接触发任何清理或删除。大部分只是打开页面、开始只读扫描、选中应用，谁发来都照做；
    /// 有三个会改东西：调亮度（brightness）、跑一次测速（speedtest?run=）、换一张壁纸（wallpaper?next=）。
    /// 这三个从别的程序发来时要用户点头（见下面的 handleURL(_:sender:)）——网页、聊天消息里的一条链接
    /// 不该能悄悄把屏幕调黑、跑流量、换壁纸。这个不带 sender 的入口是给 App 自己用的，直接照做。
    /// 要加新的链接动作：只读、无害的写在 route(_:runActions:) 里；会改东西的加进 LinkAction，别绕过确认：
    ///   dafeiyu://junk?scan=1          打开智能清理并开始扫描
    ///   dafeiyu://largeFiles?scan=1    pomelo://projects?scan=1    pomelo://spaceLens?scan=1
    ///   dafeiyu://uninstaller?app=<bundle id>
    ///   dafeiyu://monitor              pomelo://settings           pomelo://mouse
    ///   dafeiyu://settings?tab=dev     设置的某个分页（general / cleaning / launcher / dev / about）
    ///   dafeiyu://launcher             pomelo://clipboard       打开启动器 / 剪贴板历史
    func handleURL(_ url: URL) {
        route(url, runActions: true)
    }

    /// 别的程序发来的链接（Apple Event），sender 是发来的程序。
    /// 只是打开页面的照常处理；会改东西的三个动作，除非是我们自己发的、或者用户对这个来源选过“始终允许”，否则先问
    func handleURL(_ url: URL, sender: LinkSender) {
        guard let action = LinkGuard.action(for: url),
              LinkGuard.decision(for: sender, allowed: Set(prefs.linkAllowedSenders.keys)) == .ask else {
            route(url, runActions: true)
            return
        }
        // 页面先照常打开（这一步无害），会改东西的那一步等用户点头
        route(url, runActions: false)
        // 已经有一个确认框开着，或者半分钟内刚拒绝过这个来源：不再弹，免得被连着发来的链接刷屏
        if linkPromptShowing { return }
        if let denied = linkDeniedAt[sender.key], Date().timeIntervalSince(denied) < 30 { return }
        linkPromptShowing = true
        // 等这次 Apple Event 处理完再弹：弹框期间主线程在等用户，不能让发链接的程序跟着等回执。
        // 用定时器而不是 DispatchQueue.main.async：在主队列的任务里跑模态框的话，
        // 框开着的这段时间主队列上别的任务（界面刷新、后台任务的回调）都得等它关掉
        let timer = Timer(timeInterval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.askLinkConsent(action, from: sender) }
        }
        RunLoop.main.add(timer, forMode: .default)
    }

    /// 问用户同不同意这次链接动作：不允许（默认，回车 / Esc）/ 允许这一次 / 始终允许这个来源
    private func askLinkConsent(_ action: LinkAction, from sender: LinkSender) {
        defer { linkPromptShowing = false }
        let prompt = LinkGuard.prompt(for: action, from: sender)
        let choice = AppDelegate.runAlert(title: prompt.title, message: prompt.message,
                                          buttons: [L("不允许"), L("允许"), prompt.always],
                                          scheme: prefs.appearanceMode.colorScheme)
        switch choice {
        case 1:
            perform(action)
        case 2:
            prefs.linkAllowedSenders[sender.key] = prompt.rememberedName
            perform(action)
        default:
            linkDeniedAt[sender.key] = Date()
        }
    }

    @ObservationIgnored private var linkPromptShowing = false
    @ObservationIgnored private var linkDeniedAt: [String: Date] = [:]

    /// 链接的页面别名（dafeiyu://<别名>）
    private static let linkAliases: [String: AppSection] = {
        var map: [String: AppSection] = [
            "clean": .junk, "junk": .junk, "spacelens": .spaceLens, "space-lens": .spaceLens, "lens": .spaceLens,
            "largefiles": .largeFiles, "large-files": .largeFiles, "large": .largeFiles,
            "duplicates": .duplicates, "similarphotos": .similarPhotos, "similar": .similarPhotos,
            "uninstaller": .uninstaller, "uninstall": .uninstaller, "apps": .uninstaller,
            "projects": .projects, "monitor": .monitor, "settings": .settings, "mouse": .mouse,
            "display": .display, "displays": .display,
            "env": .environment, "environment": .environment, "doctor": .environment,
            "repos": .repos, "projects-list": .repos, "git": .repos,
            "terminals": .terminals, "terminal": .terminals, "tmux": .terminals,
            "extensions": .extensions, "packages": .extensions, "mcp": .extensions,
            "services": .services, "ports": .services,
            "ai": .aiUsage, "ai-usage": .aiUsage, "usage": .aiUsage, "tokens": .aiUsage, "quota": .aiUsage,
            "agents": .aiUsage, "agent": .aiUsage, "sessions": .aiUsage,
            "tasks": .tasks, "task": .tasks, "todo": .tasks, "board": .tasks,
            "systeminfo": .systemInfo, "system-info": .systemInfo, "sysinfo": .systemInfo, "info": .systemInfo,
            "about": .systemInfo, "hardware": .systemInfo,
            "notes": .notes, "note": .notes, "notion": .notes, "docs": .notes,
            "startup": .startup, "login-items": .startup, "loginitems": .startup, "autostart": .startup,
            "controls": .controls, "control": .controls, "audio": .controls, "sound": .controls, "awake": .controls,
        ]
        // 测速、壁纸这两页的写法和 LinkGuard 认动作用的是同一份，免得两边对不上
        for name in LinkGuard.speedTestHosts { map[name] = .speedTest }
        for name in LinkGuard.wallpaperHosts { map[name] = .wallpaper }
        return map
    }()

    /// 打开链接指的页面；runActions 为 false 时不做会改东西的那一步（等用户确认后再由 perform 做）
    private func route(_ url: URL, runActions: Bool) {
        guard let scheme = url.scheme?.lowercased(), scheme == Brand.urlScheme || scheme == Brand.legacyURLScheme else { return }
        let key = LinkGuard.host(of: url)
        let action = runActions ? LinkGuard.action(for: url) : nil
        if key == "launcher" || key == "clipboard" {
            launcher.show(key == "clipboard" ? .clipboard : .root)
            return
        }
        if key == LinkGuard.brightnessHost {
            // 调亮度不用打开窗口
            if let action { perform(action) }
            return
        }
        let query = Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .map { ($0.name, $0.value ?? "") } ?? [], uniquingKeysWith: { a, _ in a })
        if let target = Self.linkAliases[key] { section = target }
        revealMainWindow()
        NSApp.activate(ignoringOtherApps: true)

        if section == .settings, let tab = query["tab"].flatMap(SettingsTab.init(name:)) { settingsTab = tab }
        if section == .uninstaller, let bid = query["app"], !bid.isEmpty {
            uninstaller.select(bundleID: bid)
        }
        // dafeiyu://tasks?id=<任务 id> 打开这个任务（提醒通知点进来）；?filter=today 只看今天到期的
        if section == .tasks {
            if let id = query["id"], !id.isEmpty { taskBoard.open(id: id) }
            if query["filter"]?.lowercased() == "today" { taskBoard.filter = .today }
        }
        // dafeiyu://notes?id=<页面 id>（笔记里“复制链接”复制的就是这个）
        if section == .notes, let id = query["id"], NoteID.isValid(id) { notes.open(id) }
        // dafeiyu://terminals?pane=%257（智能体的通知点进来）：打开那个终端
        if section == .terminals, let pane = query["pane"], Tmux.isPaneID(pane) { terminals.reveal(pane: pane) }
        // dafeiyu://speedtest?run=disk|net|all、dafeiyu://wallpaper?next=1
        if let action { perform(action) }
        defer {
            if ProcessInfo.processInfo.arguments.contains("-PomeloDebugURL") {
                print("URL \(url.absoluteString) → section=\(section.rawValue) junk=\(junk.phase) uninstallerPending=\(uninstaller.tab.rawValue) windowVisible=\(mainWindow?.isVisible ?? false) windows=\(NSApp.windows.filter { $0.isVisible && $0.frame.height > 500 }.count)")
                fflush(stdout)
            }
        }
        guard ["1", "true", "yes"].contains(query["scan"]?.lowercased() ?? "") else { return }
        startScan(section)
    }

    /// 做链接里会改东西的那个动作（参数在 LinkGuard.action 里已经校验过）
    private func perform(_ action: LinkAction) {
        switch action {
        case .brightnessSet(let percent, let target):
            let ids = displayIDs(matching: target)
            // 没指定、或者名字对不上：鼠标所在的显示器
            let list = ids.isEmpty ? (DisplayBrightnessService.displayUnderCursor().map { [$0] } ?? display.items.map(\.id)) : ids
            for id in list { display.setBrightness(percent, for: id) }
        case .brightnessStep(let delta, let target):
            let ids = displayIDs(matching: target)
            if ids.isEmpty {
                display.step(delta, target: target == "all" ? .all : nil)
            } else {
                for id in ids { display.setBrightness((display.items.first { $0.id == id }?.brightness ?? 50) + delta, for: id) }
            }
        case .speedTest(let kind):
            speedTest.appear()
            speedTest.run(kind.rawValue)
        case .wallpaperNext:
            // 换一张（来源同“自动换”的设置）
            wallpaper.next()
        }
    }

    /// 链接里 display= 指的显示器：nil = 没指定（按设置：鼠标所在的），"all" = 全部，其他 = 名字里含这几个字的
    private func displayIDs(matching target: String?) -> [CGDirectDisplayID] {
        switch target {
        case nil: return []
        case "all": return display.items.map(\.id)
        case let name?: return display.items.filter { $0.device.name.lowercased().contains(name) }.map(\.id)
        }
    }

    /// 开始某个模块的扫描（只读；正在扫描或删除时不打断）
    func startScan(_ s: AppSection) {
        switch s {
        case .junk where junk.phase == .idle || junk.phase == .results || junk.phase == .done:
            junk.startScan()
        case .largeFiles where largeFiles.phase != .scanning && largeFiles.phase != .deleting:
            largeFiles.scan()
        case .projects where projects.phase != .scanning && projects.phase != .deleting:
            projects.scan()
        case .spaceLens where spaceLens.phase != .scanning:
            spaceLens.scan(path: Paths.home)
        default: break
        }
    }

    // MARK: 页面快捷键（⌘F、⌘R；菜单项见 PageShortcuts.swift）

    /// ⌘R 现在能不能用：这一页有“重新扫描 / 刷新”，而且没在忙（正在扫描、删除、清理时不打断）
    func canRefresh(_ s: AppSection) -> Bool {
        switch s {
        case .junk: return junk.phase == .idle || junk.phase == .results || junk.phase == .done
        case .spaceLens: return spaceLens.phase != .scanning && spaceLens.deleting == nil
        case .largeFiles: return (largeFiles.phase == .idle || largeFiles.phase == .ready) && !largeFiles.roots.isEmpty
        case .duplicates: return (duplicates.phase == .idle || duplicates.phase == .ready) && !duplicates.roots.isEmpty
        case .similarPhotos: return (similar.phase == .idle || similar.phase == .ready) && !similar.roots.isEmpty
        case .projects: return (projects.phase == .idle || projects.phase == .ready) && !projects.roots.isEmpty
        case .uninstaller:
            if uninstaller.working { return false }
            return uninstaller.tab == .orphans ? !uninstaller.loadingOrphans : !uninstaller.reloading
        case .environment: return devEnv.phase != .scanning
        case .repos: return !repos.scanning
        case .terminals: return terminals.availability == .ready
        case .display, .wallpaper, .extensions, .services, .aiUsage, .tasks: return true
        case .systemInfo: return !systemInfo.loading
        case .startup: return !startup.loading
        case .notes: return notes.loaded
        case .monitor, .mouse, .speedTest, .settings, .controls: return false   // 实时的 / 没有可刷新的
        }
    }

    /// ⌘R：当前页重新扫描 / 刷新，和页面上自己的“重新扫描”“重新读取”按钮是同一个动作
    func refreshPage() {
        // 主窗口上开着结果页、确认框时不动（那一页还在等用户回答）
        guard mainWindowVisible, mainWindow?.attachedSheet == nil, canRefresh(section) else { return }
        switch section {
        case .junk: junk.startScan()
        case .spaceLens: spaceLens.scan()   // 重新分析上次的位置（没分析过就是主目录）
        case .largeFiles: largeFiles.scan()
        case .duplicates: duplicates.scan()
        case .similarPhotos: similar.scan()
        case .projects: projects.scan()
        case .uninstaller:
            if uninstaller.tab == .orphans { uninstaller.loadOrphans() } else { uninstaller.loadApps(force: true) }
        case .display: display.refresh()
        case .wallpaper:
            wallpaper.refreshCurrent()
            wallpaper.retry()   // 列表上次没拉下来的话再拉一次
        case .environment: devEnv.scan()
        case .repos: repos.scan()
        case .terminals: terminals.refresh()
        case .extensions: extensions.reloadAll()
        case .services: services.refresh()
        case .aiUsage: aiUsage.refresh(force: true)
        case .tasks: taskBoard.reload()
        case .systemInfo: systemInfo.refresh()
        case .startup: startup.reload()
        case .notes: notes.reload(full: true)
        case .monitor, .mouse, .speedTest, .settings, .controls: break
        }
    }

    /// ⌘F：把键盘焦点放进当前页的搜索框（这一页没有搜索框、主窗口没开着时什么都不做）
    func focusPageSearch() {
        guard section.hasSearchField, mainWindowVisible, let w = mainWindow, w.attachedSheet == nil else { return }
        if !w.isKeyWindow { w.makeKeyAndOrderFront(nil) }
        searchFocusTick += 1
    }

    // MARK: 退出前

    /// 现在正在做、退出就会被打断的事（退出 / 重新打开前的确认框列出来）。只读各模块已有的状态
    func workInFlight() -> [String] {
        var out: [String] = []
        if junk.phase == .cleaning { out.append(L("\(AppSection.junk.title)：正在清理")) }
        if autoCleaner.running { out.append(L("定时自动清理：正在清理")) }
        for (busy, s) in [(largeFiles.phase == .deleting, AppSection.largeFiles), (duplicates.phase == .deleting, .duplicates),
                          (similar.phase == .deleting, .similarPhotos), (projects.phase == .deleting, .projects),
                          (spaceLens.deleting != nil, .spaceLens)] where busy {
            out.append(L("\(s.title)：正在删除"))
        }
        if uninstaller.working { out.append(L("\(AppSection.uninstaller.title)：正在卸载或清除残留")) }
        // 开发任务（安装、升级、卸载命令）：正在执行的那个，和后面排着队的
        if let task = tasks.running { out.append(L("开发任务：\(task.title)")) }
        for task in tasks.queued { out.append(L("开发任务（排队中）：\(task.title)")) }
        // 磁盘测速中途退出会在被测的盘上留下一个临时文件（下次在那块盘上测速时才清掉）
        if speedTest.diskRunning { out.append(L("\(AppSection.speedTest.title)：正在测磁盘速度")) }
        if !notes.flush() { out.append(L("笔记有未保存的改动，退出会丢失这些改动")) }
        return out
    }

    /// 从后台（菜单栏、启动器）打开主窗口；窗口已被真正关闭时让系统重新打开一个
    func openMainWindow() {
        if revealMainWindow() { return }
        SkinAppIcon.showInDock()
        NSApp.activate(ignoringOtherApps: true)
        NSWorkspace.shared.open(Bundle.main.bundleURL)
    }

    /// 从程序坞退出或按 ⌘Q 时调用：开着菜单栏监控且允许常驻后台，就隐藏主窗口和程序坞图标、
    /// 菜单栏继续运行，并返回 true（取消这次退出）；否则返回 false，正常退出
    func quitToMenuBar() -> Bool {
        guard prefs.showMenuBarMonitor, prefs.keepRunningInBackground else { return false }
        themePaletteOpen = false
        if let w = mainWindow {
            for sheet in w.sheets { w.endSheet(sheet) }
            w.orderOut(nil)
        }
        mainWindowVisible = false
        scheduleContentTeardown()
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        return true
    }

    /// 把隐藏 / 最小化的主窗口带回前台；没有可用窗口时返回 false
    @discardableResult
    func revealMainWindow() -> Bool {
        guard let w = mainWindow else { return false }
        SkinAppIcon.showInDock()
        teardownWork?.cancel()
        if !mainContentAlive { mainContentAlive = true }
        mainWindowVisible = true
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// 打开（或带到前台）主窗口；窗口已被真正关闭时才新建一个
    func showMainWindow(open: () -> Void) {
        if revealMainWindow() { return }
        SkinAppIcon.showInDock()
        open()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 主窗口真的被关闭（例如“文件 › 关闭”）后：常驻后台或菜单栏开着就继续运行
    func mainWindowWillClose(_ window: NSWindow) {
        guard window === mainWindow else { return }
        themePaletteOpen = false
        mainWindowVisible = false
        mainWindow = nil
        guard prefs.showMenuBarMonitor else { return }
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }

    func setMenuBarMonitor(enabled: Bool) {
        prefs.showMenuBarMonitor = enabled
        if enabled { monitor.start() } else { monitor.refreshRunning() }
    }
}

/// 用户偏好（保存在 UserDefaults）。
@MainActor
@Observable
final class Preferences {
    private let d = UserDefaults.standard

    var trashUserData: Bool { didSet { d.set(trashUserData, forKey: "trashUserData") } }
    /// AI 额度提醒（80%、用完、用得太快、重置）
    var notifyAIQuota: Bool { didSet { d.set(notifyAIQuota, forKey: "notifyAIQuota") } }
    /// 磁盘空间不足提醒
    var notifyLowDisk: Bool { didSet { d.set(notifyLowDisk, forKey: "notifyLowDisk") } }
    /// 智能体（Claude Code、Codex）在等你批准 / 回答、做完了一轮的提醒（要先在设置 › 开发里打开它们的钩子）
    var notifyAgentWaiting: Bool { didSet { d.set(notifyAgentWaiting, forKey: "notifyAgentWaiting") } }
    var notifyAgentDone: Bool { didSet { d.set(notifyAgentDone, forKey: "notifyAgentDone") } }
    /// 任务提醒（任务上设的提醒时间、带具体时间的截止）
    var notifyTasks: Bool { didSet { d.set(notifyTasks, forKey: "notifyTasks") } }
    /// 每日任务摘要（默认关闭）和几点发（0 点起的分钟数，默认 9:00）
    var taskDigestEnabled: Bool { didSet { d.set(taskDigestEnabled, forKey: "taskDigestEnabled") } }
    var taskDigestMinutes: Int { didSet { d.set(taskDigestMinutes, forKey: "taskDigestMinutes") } }
    /// 自动检查更新
    var autoCheckUpdates: Bool { didSet { d.set(autoCheckUpdates, forKey: "autoCheckUpdates") } }
    /// 定时自动清理（默认关闭）：daily / weekly
    var autoCleanEnabled: Bool { didSet { d.set(autoCleanEnabled, forKey: "autoCleanEnabled") } }
    var autoCleanInterval: String { didSet { d.set(autoCleanInterval, forKey: "autoCleanInterval") } }
    /// 上次自动清理的时间、释放的空间、清理的条目数
    var autoCleanLastDate: Date? { didSet { d.set(autoCleanLastDate, forKey: "autoCleanLastDate") } }
    var autoCleanLastFreed: Int64 { didSet { d.set(autoCleanLastFreed, forKey: "autoCleanLastFreed") } }
    var autoCleanLastItems: Int { didSet { d.set(autoCleanLastItems, forKey: "autoCleanLastItems") } }

    var autoCleanIntervalValue: AutoClean.Interval {
        get { AutoClean.Interval(rawValue: autoCleanInterval) ?? .weekly }
        set { autoCleanInterval = newValue.rawValue }
    }
    var quitAppsBeforeCleaning: Bool { didSet { d.set(quitAppsBeforeCleaning, forKey: "quitAppsBeforeCleaning") } }
    var ignoredPaths: [String] { didSet { d.set(ignoredPaths, forKey: "ignoredPaths") } }
    var largeFileMinMB: Int { didSet { d.set(largeFileMinMB, forKey: "largeFileMinMB") } }
    var duplicateRoots: [String] { didSet { d.set(duplicateRoots, forKey: "duplicateRoots") } }
    var similarRoots: [String] { didSet { d.set(similarRoots, forKey: "similarRoots") } }
    var projectRoots: [String] { didSet { d.set(projectRoots, forKey: "projectRoots") } }
    /// 新建的 worktree 放在哪（“项目”页、任务交给 AI、MCP 的 create_worktree 共用；默认 ~/worktrees）
    var worktreeRoot: String { didSet { d.set(worktreeRoot, forKey: "worktreeRoot") } }
    var showMenuBarMonitor: Bool { didSet { d.set(showMenuBarMonitor, forKey: "showMenuBarMonitor") } }
    /// 收起左边的侧边栏（⌃⌘S，或者侧边栏顶上的按钮）
    var sidebarHidden: Bool { didSet { d.set(sidebarHidden, forKey: "sidebarHidden") } }
    /// 终端页：字体（system = 系统等宽字体 SF Mono，别的是字体家族名）、字号、行高（字体本身行高的倍数）
    var terminalFont: String { didSet { d.set(terminalFont, forKey: "terminalFont") } }
    var terminalFontSize: Double { didSet { d.set(terminalFontSize, forKey: "terminalFontSize") } }
    var terminalLineHeight: Double { didSet { d.set(terminalLineHeight, forKey: "terminalLineHeight") } }
    /// 终端页：⌥ + 字母当 Meta 键送（默认关：⌥ 打出来什么字就送什么字，和“终端”App 一样）
    var terminalOptionAsMeta: Bool { didSet { d.set(terminalOptionAsMeta, forKey: "terminalOptionAsMeta") } }
    /// 终端页：收起左边的终端列表（⌘B）
    var terminalsListHidden: Bool { didSet { d.set(terminalsListHidden, forKey: "terminalsListHidden") } }
    var menuBarItems: [String] { didSet { d.set(menuBarItems, forKey: "menuBarItems") } }
    /// 网络测速连哪里：nearby（就近节点，默认）/ apple（苹果分配的节点）
    var speedTestServer: String { didSet { d.set(speedTestServer, forKey: "speedTestServer") } }
    /// 背景：stars（星空和星座，默认）/ skin（跟着形象主题：深海或奶节氛围）
    var backgroundStyle: String { didSet { d.set(backgroundStyle, forKey: "backgroundStyle") } }
    /// 星座：rotate（隔几分钟换下一个，默认）/ season（跟着日期）/ 某个星座的 id
    var constellationMode: String { didSet { d.set(constellationMode, forKey: "constellationMode") } }
    /// 壁纸：自动换的频率（off / hourly / daily）和来源（anime / bing / commons / theme / favorites，默认 anime；以前存的 picsum 按 anime 算）
    var wallpaperAuto: String { didSet { d.set(wallpaperAuto, forKey: "wallpaperAuto") } }
    var wallpaperAutoSource: String { didSet { d.set(wallpaperAutoSource, forKey: "wallpaperAutoSource") } }
    /// 换形象主题 / 深浅外观时，跟着换上对应的主题壁纸
    var wallpaperFollowSkin: Bool { didSet { d.set(wallpaperFollowSkin, forKey: "wallpaperFollowSkin") } }
    /// 刘海屏顶部画一条黑边，把刘海藏进菜单栏
    var wallpaperHideNotch: Bool { didSet { d.set(wallpaperHideNotch, forKey: "wallpaperHideNotch") } }
    /// 菜单栏收起：只显示头像，不显示数字（点开面板里的按钮切换）
    var menuBarCollapsed: Bool { didSet { d.set(menuBarCollapsed, forKey: "menuBarCollapsed") } }
    /// 菜单栏数字左边显示形象主题的小头像（大肥鱼线条画 / 奶蛙）
    var menuBarMascot: Bool { didSet { d.set(menuBarMascot, forKey: "menuBarMascot") } }
    /// 菜单栏的样式：text 两行小字，rings 百分比类的指标画成圆环
    var menuBarStyle: String { didSet { d.set(menuBarStyle, forKey: "menuBarStyle") } }
    /// 菜单栏用彩色：圆环按指标上色、数值高了变黄变红、上下行箭头分开上色
    var menuBarColored: Bool { didSet { d.set(menuBarColored, forKey: "menuBarColored") } }
    var monitorInterval: Double { didSet { d.set(monitorInterval, forKey: "monitorInterval") } }
    /// 温度单位：c（摄氏度，默认）/ f（华氏度）。读数、历史、提醒上限都按摄氏度存，只在显示时换算
    var temperatureUnit: String { didSet { d.set(temperatureUnit, forKey: "temperatureUnit") } }
    var tempUnit: TemperatureUnit {
        get { TemperatureUnit(stored: temperatureUnit) }
        set { temperatureUnit = newValue.rawValue }
    }
    var menuBarTemperatureMode: MenuBarTemperatureMode {
        didSet { d.set(menuBarTemperatureMode.rawValue, forKey: "menuBarTemperatureMode") }
    }
    /// 菜单栏“风扇转速”在有几个风扇时显示哪个：max（最快，默认）/ avg（平均）/ min（最慢）
    var menuBarFanMode: String { didSet { d.set(menuBarFanMode, forKey: "menuBarFanMode") } }
    /// 温度曲线看最近多久（秒）：600 / 1800 / 3600
    var thermalRange: Double { didSet { d.set(thermalRange, forKey: "thermalRange") } }
    /// 过热降频提醒：散热状态到了“偏高，可能降频”时提醒一次
    var notifyThermal: Bool { didSet { d.set(notifyThermal, forKey: "notifyThermal") } }
    /// 系统负载提醒（默认都关）：CPU 占用、CPU 温度、内存、启动盘用了多少，连续 30 秒到了上限才提醒。
    /// 温度的上限按摄氏度存
    var alertCPU: Bool { didSet { d.set(alertCPU, forKey: "alertCPU") } }
    var alertCPULimit: Double { didSet { d.set(alertCPULimit, forKey: "alertCPULimit") } }
    var alertTemperature: Bool { didSet { d.set(alertTemperature, forKey: "alertTemperature") } }
    var alertTemperatureLimit: Double { didSet { d.set(alertTemperatureLimit, forKey: "alertTemperatureLimit") } }
    var alertMemory: Bool { didSet { d.set(alertMemory, forKey: "alertMemory") } }
    var alertMemoryLimit: Double { didSet { d.set(alertMemoryLimit, forKey: "alertMemoryLimit") } }
    var alertDisk: Bool { didSet { d.set(alertDisk, forKey: "alertDisk") } }
    var alertDiskLimit: Double { didSet { d.set(alertDiskLimit, forKey: "alertDiskLimit") } }
    /// 系统负载提醒带提示音
    var alertSound: Bool { didSet { d.set(alertSound, forKey: "alertSound") } }
    /// 一直高着的时候每 5 分钟再提醒一次
    var alertRepeat: Bool { didSet { d.set(alertRepeat, forKey: "alertRepeat") } }

    func alertEnabled(_ kind: LoadAlertKind) -> Bool {
        switch kind {
        case .cpu: return alertCPU
        case .temperature: return alertTemperature
        case .memory: return alertMemory
        case .disk: return alertDisk
        }
    }

    func setAlertEnabled(_ kind: LoadAlertKind, _ on: Bool) {
        switch kind {
        case .cpu: alertCPU = on
        case .temperature: alertTemperature = on
        case .memory: alertMemory = on
        case .disk: alertDisk = on
        }
    }

    /// 上限（温度是摄氏度，其余是百分比）
    func alertLimit(_ kind: LoadAlertKind) -> Double {
        switch kind {
        case .cpu: return alertCPULimit
        case .temperature: return alertTemperatureLimit
        case .memory: return alertMemoryLimit
        case .disk: return alertDiskLimit
        }
    }

    func setAlertLimit(_ kind: LoadAlertKind, _ value: Double) {
        let v = min(kind.range.upperBound, max(kind.range.lowerBound, value))
        switch kind {
        case .cpu: alertCPULimit = v
        case .temperature: alertTemperatureLimit = v
        case .memory: alertMemoryLimit = v
        case .disk: alertDiskLimit = v
        }
    }

    /// 有没有打开任何一项系统负载提醒（菜单栏监控关着时，也要在后台慢慢采样）
    var anyLoadAlert: Bool { alertCPU || alertTemperature || alertMemory || alertDisk }
    /// 点关闭按钮后常驻后台（不退出）
    var keepRunningInBackground: Bool { didSet { d.set(keepRunningInBackground, forKey: "keepRunningInBackground") } }
    /// 外观：system / dark / light
    var appearance: String { didSet { d.set(appearance, forKey: "appearance") } }
    /// 启动器（全局快捷键唤出的搜索框）
    var launcherEnabled: Bool { didSet { d.set(launcherEnabled, forKey: "launcherEnabled") } }
    var launcherHotKey: KeyCombo? { didSet { KeyCombo.save(launcherHotKey, "launcherHotKey") } }
    /// 快捷键优先：和其他应用用了同一个快捷键时，先给大肥鱼管家（需要辅助功能权限）
    var hotKeyPriority: Bool { didSet { d.set(hotKeyPriority, forKey: "hotKeyPriority") } }
    var launcherSearchFiles: Bool { didSet { d.set(launcherSearchFiles, forKey: "launcherSearchFiles") } }
    /// 打开启动器时切换到的英文输入源：off / abc / 某个输入源的 id（LauncherInputSource）
    var launcherInputSource: String { didSet { d.set(launcherInputSource, forKey: "launcherInputSource") } }
    /// 关掉后这么多秒内再打开，保留上次的搜索（0 = 不保留）
    var launcherKeepQuerySeconds: Int { didSet { d.set(launcherKeepQuerySeconds, forKey: "launcherKeepQuerySeconds") } }
    /// 剪贴板历史
    var clipboardEnabled: Bool { didSet { d.set(clipboardEnabled, forKey: "clipboardEnabled") } }
    var clipboardRetentionDays: Int { didSet { d.set(clipboardRetentionDays, forKey: "clipboardRetentionDays") } }
    var clipboardHotKey: KeyCombo? { didSet { KeyCombo.save(clipboardHotKey, "clipboardHotKey") } }
    /// dafeiyu:// 链接里会改东西的动作（调亮度、测速、换壁纸）：用户选过“始终允许”的来源。
    /// 钥匙是应用的 bundle id / 命令行工具的路径 / LinkGuard.goneKey，值是给用户看的名字
    var linkAllowedSenders: [String: String] { didSet { d.set(linkAllowedSenders, forKey: "linkAllowedSenders") } }
    /// 主题色
    var accent: String {
        didSet {
            d.set(accent, forKey: "accent")
            ThemeAccent.current = ThemeAccent(stored: accent)
        }
    }

    var appearanceMode: AppearanceMode {
        get { AppearanceMode(rawValue: appearance) ?? .dark }
        set { appearance = newValue.rawValue }
    }

    var themeAccent: ThemeAccent {
        get { ThemeAccent(stored: accent) }
        set { accent = newValue.rawValue }
    }

    /// 形象主题：dafeiyu / naiwa。每个主题记住自己上次用的主题色，切回来时还原
    var skin: String {
        didSet {
            guard skin != oldValue else { return }
            d.set(skin, forKey: "skin")
            d.set(accent, forKey: "accent." + oldValue)
            let s = themeSkin
            ThemeSkin.current = s
            SkinAppIcon.apply(s)
            let remembered = ThemeAccent(rawValue: d.string(forKey: "accent." + s.rawValue) ?? "")
            accent = (remembered.flatMap { s.accents.contains($0) ? $0 : nil } ?? s.defaultAccent).rawValue
        }
    }

    var themeSkin: ThemeSkin {
        get { ThemeSkin(rawValue: skin) ?? .dafeiyu }
        set { skin = newValue.rawValue }
    }

    /// 换形象主题或主题色后，用它当视图的 id，让整棵视图重新取色
    var themeID: String { skin + "." + accent }

    /// 终端字号、行高能调的范围
    static let terminalFontSizes: ClosedRange<Double> = 9...28
    static let terminalLineHeights: ClosedRange<Double> = 0.9...1.6

    /// 终端字号调大 / 调小一号（⌘= / ⌘-），⌘0 回到默认
    func adjustTerminalFont(_ step: Int) {
        terminalFontSize = step == 0 ? 13 : min(Self.terminalFontSizes.upperBound, max(Self.terminalFontSizes.lowerBound, terminalFontSize + Double(step)))
    }

    init() {
        d.register(defaults: [
            "trashUserData": true,
            "quitAppsBeforeCleaning": true,
            "largeFileMinMB": 100,
            "showMenuBarMonitor": true,
            "sidebarHidden": false,
            "terminalFont": "system",
            "terminalFontSize": 13.0,
            "terminalLineHeight": 1.1,
            "terminalOptionAsMeta": false,
            "terminalsListHidden": false,
            "menuBarItems": ["network", "memory"],
            "menuBarMascot": true,
            "menuBarStyle": "text",
            "hotKeyPriority": true,
            "menuBarColored": true,
            "menuBarCollapsed": false,
            "speedTestServer": "nearby",
            "backgroundStyle": "stars",
            "constellationMode": "rotate",
            "wallpaperAuto": "off",
            "wallpaperAutoSource": "anime",
            "wallpaperFollowSkin": false,
            "wallpaperHideNotch": false,
            "monitorInterval": 2.0,
            "temperatureUnit": "c",
            "menuBarTemperatureMode": MenuBarTemperatureMode.average.rawValue,
            "menuBarFanMode": "max",
            "thermalRange": 600.0,
            "notifyThermal": true,
            "alertCPU": false,
            "alertCPULimit": LoadAlertKind.cpu.defaultLimit,
            "alertTemperature": false,
            "alertTemperatureLimit": LoadAlertKind.temperature.defaultLimit,
            "alertMemory": false,
            "alertMemoryLimit": LoadAlertKind.memory.defaultLimit,
            "alertDisk": false,
            "alertDiskLimit": LoadAlertKind.disk.defaultLimit,
            "alertSound": true,
            "alertRepeat": false,
            "appearance": "dark",
            "keepRunningInBackground": true,
            "accent": "whale",
            "skin": "dafeiyu",
            "launcherEnabled": true,
            "launcherSearchFiles": true,
            "launcherInputSource": "abc",
            "launcherKeepQuerySeconds": 0,
            "clipboardEnabled": true,
            "clipboardRetentionDays": 7,
            "notifyAIQuota": true,
            "notifyLowDisk": true,
            "notifyAgentWaiting": true,
            "notifyAgentDone": true,
            "notifyTasks": true,
            "taskDigestEnabled": false,
            "taskDigestMinutes": 540,
            "autoCheckUpdates": true,
            "autoCleanEnabled": false,
            "autoCleanInterval": "weekly",
        ])
        var savedAccent = d.string(forKey: "accent") ?? "whale"
        // 奶蛙配色改成奶节黑 + 奶条黄后，上一版默认的“蛙绿”（frog）还留在偏好里，打开会是一片绿；
        // 只在第一次升级时把奶蛙的主题色换成新的默认（奶条黄），之后用户自己选的照常记住
        if d.integer(forKey: "naiwaPaletteVersion") < 2 {
            d.set(2, forKey: "naiwaPaletteVersion")
            let naiwaDefault = ThemeSkin.naiwa.defaultAccent.rawValue
            if d.string(forKey: "accent.naiwa") != nil { d.set(naiwaDefault, forKey: "accent.naiwa") }
            if d.string(forKey: "skin") == ThemeSkin.naiwa.rawValue { savedAccent = naiwaDefault }
        }
        appearance = d.string(forKey: "appearance") ?? "dark"
        keepRunningInBackground = d.bool(forKey: "keepRunningInBackground")
        launcherEnabled = d.bool(forKey: "launcherEnabled")
        launcherHotKey = KeyCombo.load("launcherHotKey", default: .optionSpace)
        hotKeyPriority = d.bool(forKey: "hotKeyPriority")
        launcherSearchFiles = d.bool(forKey: "launcherSearchFiles")
        launcherInputSource = d.string(forKey: "launcherInputSource") ?? "abc"
        launcherKeepQuerySeconds = d.integer(forKey: "launcherKeepQuerySeconds")
        clipboardEnabled = d.bool(forKey: "clipboardEnabled")
        clipboardRetentionDays = d.integer(forKey: "clipboardRetentionDays")
        clipboardHotKey = KeyCombo.load("clipboardHotKey", default: nil)
        linkAllowedSenders = (d.dictionary(forKey: "linkAllowedSenders") as? [String: String]) ?? [:]
        // 形象主题先定下来；存的主题色不属于这个主题时（比如手动改过偏好）换成它的默认色
        let savedSkin = ThemeSkin(rawValue: d.string(forKey: "skin") ?? "") ?? .dafeiyu
        skin = savedSkin.rawValue
        ThemeSkin.current = savedSkin
        let validAccent = savedSkin.accents.contains(ThemeAccent(stored: savedAccent)) ? savedAccent : savedSkin.defaultAccent.rawValue
        accent = validAccent
        ThemeAccent.current = ThemeAccent(stored: validAccent)
        showMenuBarMonitor = d.bool(forKey: "showMenuBarMonitor")
        sidebarHidden = d.bool(forKey: "sidebarHidden")
        terminalFont = d.string(forKey: "terminalFont").flatMap { $0.isEmpty ? nil : $0 } ?? "system"
        terminalFontSize = min(Self.terminalFontSizes.upperBound, max(Self.terminalFontSizes.lowerBound, d.double(forKey: "terminalFontSize")))
        terminalLineHeight = min(Self.terminalLineHeights.upperBound, max(Self.terminalLineHeights.lowerBound, d.double(forKey: "terminalLineHeight")))
        terminalOptionAsMeta = d.bool(forKey: "terminalOptionAsMeta")
        terminalsListHidden = d.bool(forKey: "terminalsListHidden")
        // 2.1 开发版里的“磁盘已用百分比”改成“剩余百分比”
        menuBarItems = (d.stringArray(forKey: "menuBarItems") ?? ["network", "memory"]).map { $0 == "diskUsed" ? "diskPercent" : $0 }
        menuBarMascot = d.bool(forKey: "menuBarMascot")
        menuBarStyle = d.string(forKey: "menuBarStyle") == "rings" ? "rings" : "text"
        menuBarColored = d.bool(forKey: "menuBarColored")
        menuBarCollapsed = d.bool(forKey: "menuBarCollapsed")
        speedTestServer = d.string(forKey: "speedTestServer") ?? "nearby"
        backgroundStyle = d.string(forKey: "backgroundStyle") ?? "stars"
        constellationMode = d.string(forKey: "constellationMode") ?? "rotate"
        wallpaperAuto = d.string(forKey: "wallpaperAuto") ?? "off"
        wallpaperAutoSource = d.string(forKey: "wallpaperAutoSource") ?? "anime"
        wallpaperFollowSkin = d.bool(forKey: "wallpaperFollowSkin")
        wallpaperHideNotch = d.bool(forKey: "wallpaperHideNotch")
        notifyAIQuota = d.bool(forKey: "notifyAIQuota")
        notifyLowDisk = d.bool(forKey: "notifyLowDisk")
        notifyAgentWaiting = d.bool(forKey: "notifyAgentWaiting")
        notifyAgentDone = d.bool(forKey: "notifyAgentDone")
        notifyTasks = d.bool(forKey: "notifyTasks")
        taskDigestEnabled = d.bool(forKey: "taskDigestEnabled")
        taskDigestMinutes = d.integer(forKey: "taskDigestMinutes")
        autoCheckUpdates = d.bool(forKey: "autoCheckUpdates")
        autoCleanEnabled = d.bool(forKey: "autoCleanEnabled")
        autoCleanInterval = d.string(forKey: "autoCleanInterval") ?? "weekly"
        autoCleanLastDate = d.object(forKey: "autoCleanLastDate") as? Date
        autoCleanLastFreed = Int64(d.integer(forKey: "autoCleanLastFreed"))
        autoCleanLastItems = d.integer(forKey: "autoCleanLastItems")
        monitorInterval = d.double(forKey: "monitorInterval")
        temperatureUnit = TemperatureUnit(stored: d.string(forKey: "temperatureUnit")).rawValue
        menuBarTemperatureMode = MenuBarTemperatureMode(stored: d.string(forKey: "menuBarTemperatureMode"))
        menuBarFanMode = ["max", "avg", "min"].contains(d.string(forKey: "menuBarFanMode") ?? "") ? d.string(forKey: "menuBarFanMode")! : "max"
        thermalRange = [600.0, 1800, 3600].contains(d.double(forKey: "thermalRange")) ? d.double(forKey: "thermalRange") : 600
        notifyThermal = d.bool(forKey: "notifyThermal")
        alertCPU = d.bool(forKey: "alertCPU")
        alertCPULimit = d.double(forKey: "alertCPULimit")
        alertTemperature = d.bool(forKey: "alertTemperature")
        alertTemperatureLimit = d.double(forKey: "alertTemperatureLimit")
        alertMemory = d.bool(forKey: "alertMemory")
        alertMemoryLimit = d.double(forKey: "alertMemoryLimit")
        alertDisk = d.bool(forKey: "alertDisk")
        alertDiskLimit = d.double(forKey: "alertDiskLimit")
        alertSound = d.bool(forKey: "alertSound")
        alertRepeat = d.bool(forKey: "alertRepeat")
        trashUserData = d.bool(forKey: "trashUserData")
        quitAppsBeforeCleaning = d.bool(forKey: "quitAppsBeforeCleaning")
        ignoredPaths = d.stringArray(forKey: "ignoredPaths") ?? []
        largeFileMinMB = d.integer(forKey: "largeFileMinMB")
        let h = Paths.home
        duplicateRoots = d.stringArray(forKey: "duplicateRoots")
            ?? ["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"].map { Paths.join(h, $0) }
        similarRoots = d.stringArray(forKey: "similarRoots")
            ?? ["Pictures", "Desktop", "Downloads", "Documents"].map { Paths.join(h, $0) }
        projectRoots = d.stringArray(forKey: "projectRoots") ?? [h]
        worktreeRoot = d.string(forKey: "worktreeRoot").flatMap { $0.isEmpty ? nil : $0 } ?? Worktrees.defaultRoot
    }
}

struct HistoryEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var module: String
    var freedBytes: Int64
    var trashedBytes: Int64
    var itemCount: Int
}

/// 清理记录：~/Library/Application Support/Dafeiyu/history.json
@MainActor
@Observable
final class HistoryStore {
    private(set) var entries: [HistoryEntry] = []
    /// 累计释放的空间。单独记一份：记录只留最近 500 条，按条目加起来的话，记录一多“累计”反而会变小
    private(set) var totalFreed: Int64 = 0
    private let url: URL
    private static let totalKey = "historyTotalFreed"

    init() {
        let dir = URL(fileURLWithPath: Brand.supportDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("history.json")
        // 解不开的文件会被改名留底（见 JSONFile），不会被下一次保存直接盖掉
        entries = JSONFile.load([HistoryEntry].self, from: url.path) ?? []
        let listed = entries.reduce(Int64(0)) { $0 + $1.freedBytes }
        let saved = (UserDefaults.standard.object(forKey: Self.totalKey) as? NSNumber)?.int64Value ?? 0
        totalFreed = max(saved, listed)
    }

    func add(_ e: HistoryEntry) {
        guard e.freedBytes > 0 || e.trashedBytes > 0 else { return }
        entries.insert(e, at: 0)
        if entries.count > 500 { entries.removeLast(entries.count - 500) }
        totalFreed += e.freedBytes
        UserDefaults.standard.set(NSNumber(value: totalFreed), forKey: Self.totalKey)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: url, options: .atomic) }
    }

    func clear() {
        entries = []
        totalFreed = 0
        UserDefaults.standard.removeObject(forKey: Self.totalKey)
        try? FileManager.default.removeItem(at: url)
    }
}

/// 在主线程执行（用于后台任务回调进度）。
func onMain(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated(body) }
}

/// 接管主窗口红色关闭按钮的点击（NSButton 的 target 需要是 NSObject）
final class WindowCloseInterceptor: NSObject {
    weak var model: AppModel?
    init(model: AppModel) { self.model = model }

    @objc func closeClicked(_ sender: Any?) {
        MainActor.assumeIsolated { model?.hideMainWindow() }
    }
}
