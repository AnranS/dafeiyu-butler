import AppKit
import Observation
import PomeloCore
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable, Hashable {
    case junk, spaceLens, largeFiles, duplicates, similarPhotos, uninstaller, projects, monitor, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .junk: return "智能清理"
        case .spaceLens: return "空间透镜"
        case .largeFiles: return "大文件"
        case .duplicates: return "重复文件"
        case .similarPhotos: return "相似照片"
        case .uninstaller: return "应用卸载"
        case .projects: return "项目清理"
        case .monitor: return "系统监控"
        case .settings: return "设置"
        }
    }

    var subtitle: String {
        switch self {
        case .junk: return "缓存、日志、浏览器、聊天软件、开发工具"
        case .spaceLens: return "看清是什么占满了磁盘"
        case .largeFiles: return "找出体积大、久未使用的文件"
        case .duplicates: return "内容完全相同的文件"
        case .similarPhotos: return "连拍、重复保存的相似图片"
        case .uninstaller: return "彻底卸载应用及其残留"
        case .projects: return "node_modules、target、build 等"
        case .monitor: return "CPU、内存、网络、磁盘读写与进程"
        case .settings: return "权限、清理方式、忽略列表"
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
        case .settings: return "gearshape"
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
        case .settings: return ","
        }
    }
}

/// 全局状态：磁盘信息、权限、应用索引、各模块的视图模型。
@MainActor
@Observable
final class AppModel {
    var section: AppSection = .junk
    var disk = DiskInfo.current()
    var hasFullDiskAccess = Permissions.hasFullDiskAccess()
    private(set) var catalog: AppCatalog?

    let prefs: Preferences
    let history = HistoryStore()
    let monitor: MonitorModel

    /// 主窗口（用于从菜单栏面板把它带到前台）
    @ObservationIgnored weak var mainWindow: NSWindow?
    /// 主窗口是否显示（关闭后常驻后台时为 false；监控页据此暂停进程采样）
    var mainWindowVisible = true
    @ObservationIgnored private lazy var closeInterceptor = WindowCloseInterceptor(model: self)
    @ObservationIgnored private var keyMonitor: Any?
    /// 作为登录项启动：只出现在菜单栏，不弹主窗口
    @ObservationIgnored var startHidden = false

    init() {
        let prefs = Preferences()
        self.prefs = prefs
        self.monitor = MonitorModel(prefs: prefs)
        if prefs.showMenuBarMonitor { monitor.start() }
    }

    @ObservationIgnored lazy var junk = JunkViewModel(app: self)
    @ObservationIgnored lazy var spaceLens = SpaceLensViewModel(app: self)
    @ObservationIgnored lazy var largeFiles = LargeFilesViewModel(app: self)
    @ObservationIgnored lazy var duplicates = DuplicatesViewModel(app: self)
    @ObservationIgnored lazy var similar = SimilarViewModel(app: self)
    @ObservationIgnored lazy var uninstaller = UninstallerViewModel(app: self)
    @ObservationIgnored lazy var projects = ProjectsViewModel(app: self)

    @ObservationIgnored private var timer: Timer?

    var ownBundleID: String { Bundle.main.bundleIdentifier ?? "app.pomelo.cleaner" }

    func bootstrap() async {
        refreshDisk()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDisk() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.refreshDisk()
                self?.hasFullDiskAccess = Permissions.hasFullDiskAccess()
            }
        }
        handleLaunchArguments()
        _ = await loadCatalog()
    }

    /// 调试用启动参数（只会触发只读的扫描，不会删除任何东西）：
    ///   open Pomelo.app --args -PomeloSection junk -PomeloAutoScan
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
                for s in [AppSection.junk, .settings, .largeFiles] {
                    section = s
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    save(RootView().environment(self).frame(width: 1240, height: 780), "root-\(s.rawValue).png")
                }
                exit(0)
            }
            return
        }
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
        case .monitor, .settings: break
        }
    }

    /// “可清除空间”计算较慢且会唤醒系统的 cache_delete 服务，2 分钟才重新算一次
    @ObservationIgnored private var purgeableCheckedAt = Date.distantPast

    func refreshDisk(force: Bool = false) {
        let refresh = force || Date().timeIntervalSince(purgeableCheckedAt) > 120
        let info = DiskInfo.current(includePurgeable: refresh, previousPurgeable: disk.purgeable)
        if refresh { purgeableCheckedAt = Date() }
        if info != disk { disk = info }
    }

    /// 已安装应用索引（首次使用时加载，之后复用）。
    func loadCatalog(force: Bool = false) async -> AppCatalog {
        if let catalog, !force { return catalog }
        let c = await Task.detached(priority: .userInitiated) { AppCatalog.load() }.value
        catalog = c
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
        w.orderOut(nil)
        mainWindowVisible = false
        if prefs.showMenuBarMonitor {
            DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        }
    }

    /// 从程序坞退出或按 ⌘Q 时调用：开着菜单栏监控且允许常驻后台，就隐藏主窗口和程序坞图标、
    /// 菜单栏继续运行，并返回 true（取消这次退出）；否则返回 false，正常退出
    func quitToMenuBar() -> Bool {
        guard prefs.showMenuBarMonitor, prefs.keepRunningInBackground else { return false }
        if let w = mainWindow {
            for sheet in w.sheets { w.endSheet(sheet) }
            w.orderOut(nil)
        }
        mainWindowVisible = false
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        return true
    }

    /// 把隐藏 / 最小化的主窗口带回前台；没有可用窗口时返回 false
    @discardableResult
    func revealMainWindow() -> Bool {
        guard let w = mainWindow else { return false }
        NSApp.setActivationPolicy(.regular)
        mainWindowVisible = true
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// 打开（或带到前台）主窗口；窗口已被真正关闭时才新建一个
    func showMainWindow(open: () -> Void) {
        if revealMainWindow() { return }
        NSApp.setActivationPolicy(.regular)
        open()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 主窗口真的被关闭（例如“文件 › 关闭”）后：常驻后台或菜单栏开着就继续运行
    func mainWindowWillClose(_ window: NSWindow) {
        guard window === mainWindow else { return }
        mainWindowVisible = false
        mainWindow = nil
        guard prefs.showMenuBarMonitor else { return }
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }

    func setMenuBarMonitor(enabled: Bool) {
        prefs.showMenuBarMonitor = enabled
        if enabled { monitor.start() } else { monitor.stop() }
    }
}

/// 用户偏好（保存在 UserDefaults）。
@MainActor
@Observable
final class Preferences {
    private let d = UserDefaults.standard

    var trashUserData: Bool { didSet { d.set(trashUserData, forKey: "trashUserData") } }
    var quitAppsBeforeCleaning: Bool { didSet { d.set(quitAppsBeforeCleaning, forKey: "quitAppsBeforeCleaning") } }
    var ignoredPaths: [String] { didSet { d.set(ignoredPaths, forKey: "ignoredPaths") } }
    var largeFileMinMB: Int { didSet { d.set(largeFileMinMB, forKey: "largeFileMinMB") } }
    var duplicateRoots: [String] { didSet { d.set(duplicateRoots, forKey: "duplicateRoots") } }
    var similarRoots: [String] { didSet { d.set(similarRoots, forKey: "similarRoots") } }
    var projectRoots: [String] { didSet { d.set(projectRoots, forKey: "projectRoots") } }
    var showMenuBarMonitor: Bool { didSet { d.set(showMenuBarMonitor, forKey: "showMenuBarMonitor") } }
    var menuBarItems: [String] { didSet { d.set(menuBarItems, forKey: "menuBarItems") } }
    var monitorInterval: Double { didSet { d.set(monitorInterval, forKey: "monitorInterval") } }
    /// 点关闭按钮后常驻后台（不退出）
    var keepRunningInBackground: Bool { didSet { d.set(keepRunningInBackground, forKey: "keepRunningInBackground") } }
    /// 外观：system / dark / light
    var appearance: String { didSet { d.set(appearance, forKey: "appearance") } }
    /// 主题色
    var accent: String {
        didSet {
            d.set(accent, forKey: "accent")
            ThemeAccent.current = ThemeAccent(rawValue: accent) ?? .indigo
        }
    }

    var appearanceMode: AppearanceMode {
        get { AppearanceMode(rawValue: appearance) ?? .dark }
        set { appearance = newValue.rawValue }
    }

    var themeAccent: ThemeAccent {
        get { ThemeAccent(rawValue: accent) ?? .indigo }
        set { accent = newValue.rawValue }
    }

    init() {
        d.register(defaults: [
            "trashUserData": true,
            "quitAppsBeforeCleaning": true,
            "largeFileMinMB": 100,
            "showMenuBarMonitor": true,
            "menuBarItems": ["network", "memory"],
            "monitorInterval": 2.0,
            "appearance": "dark",
            "keepRunningInBackground": true,
            "accent": "indigo",
        ])
        let savedAccent = d.string(forKey: "accent") ?? "indigo"
        appearance = d.string(forKey: "appearance") ?? "dark"
        keepRunningInBackground = d.bool(forKey: "keepRunningInBackground")
        accent = savedAccent
        ThemeAccent.current = ThemeAccent(rawValue: savedAccent) ?? .indigo
        showMenuBarMonitor = d.bool(forKey: "showMenuBarMonitor")
        menuBarItems = d.stringArray(forKey: "menuBarItems") ?? ["network", "memory"]
        monitorInterval = d.double(forKey: "monitorInterval")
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

/// 清理记录：~/Library/Application Support/Pomelo/history.json
@MainActor
@Observable
final class HistoryStore {
    private(set) var entries: [HistoryEntry] = []
    private let url: URL

    init() {
        let dir = URL(fileURLWithPath: Paths.lib("Application Support/Pomelo"))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("history.json")
        if let data = try? Data(contentsOf: url),
           let list = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            entries = list
        }
    }

    var totalFreed: Int64 { entries.reduce(0) { $0 + $1.freedBytes } }

    func add(_ e: HistoryEntry) {
        guard e.freedBytes > 0 || e.trashedBytes > 0 else { return }
        entries.insert(e, at: 0)
        if entries.count > 500 { entries.removeLast(entries.count - 500) }
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: url, options: .atomic) }
    }

    func clear() {
        entries = []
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
