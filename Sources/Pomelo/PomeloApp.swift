import AppKit
import PomeloCore
import SwiftUI

@main
struct PomeloApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var model: AppModel

    init() {
        // 要在任何界面文字（以及 L10n.language）确定之前，所以 AppModel 放到这之后再建
        L10n.keepChineseForUpgradedUsers()
        PomeloFonts.register()
        let model = AppModel()
        // 作为登录项启动时，只在菜单栏运行
        model.startHidden = AppDelegate.launchedAsLoginItem || AppDelegate.isBackgroundTest
        _model = State(initialValue: model)
    }

    var body: some Scene {
        WindowGroup(Text(verbatim: model.prefs.themeSkin.appName), id: "main") {
            // 主窗口隐藏 1 分钟后拆掉界面释放内存和显存，再打开时重建（页面数据都在模型里）。
            // 用 ZStack 包一层：换内容时外层不变，下面的 .task 不会重跑
            ZStack {
                if model.mainContentAlive {
                    RootView()
                        .id(model.prefs.themeID)   // 换形象主题或主题色后整棵视图重新取色
                } else {
                    Color.clear
                }
            }
                // 调色盘弹出框挂在 RootView 的 .id 外面：选主题时界面重建，弹出框不跟着关（见 ThemePaletteHost）
                .overlayPreferenceValue(ThemePaletteAnchorKey.self) { ThemePaletteHost(anchor: $0) }
                .environment(\.windowOnScreen, model.mainWindowOnScreen)
                .environment(model)
                .frame(minWidth: 1080, minHeight: 680)
                .background(WindowAccessor { window in
                    model.registerMainWindow(window)
                })
                // 窗口被挡住 / 收进程序坞 / 在别的桌面时，停掉里面的动画和监控刷新
                .background(WindowVisibilityReader { model.mainWindowOnScreenChanged($0) })
                .task { await model.bootstrap() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // ⌘, 是 Mac 上打开设置的通用快捷键：这里的设置是主窗口里的一页
            CommandGroup(replacing: .appSettings) {
                Button("设置…") {
                    model.section = .settings
                    _ = model.revealMainWindow()
                    NSApp.activate(ignoringOtherApps: true)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            // ⌘F 把焦点放进当前页的搜索框，⌘R 当前页重新扫描 / 刷新
            CommandGroup(after: .pasteboard) {
                Divider()
                FindCommand(model: model)
            }
            // 后面不自己加分隔线：系统往“显示”菜单里加“进入全屏幕”那几项时会自己带一条，再加就成两条了
            CommandGroup(before: .toolbar) {
                RefreshCommand(model: model)
                Button(model.prefs.sidebarHidden ? L("显示侧边栏") : L("收起侧边栏")) {
                    withAnimation(Motion.ease) { model.prefs.sidebarHidden.toggle() }
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
            }
            CommandGroup(replacing: .appTermination) {
                if model.prefs.showMenuBarMonitor && model.prefs.keepRunningInBackground {
                    Button("退出主界面（菜单栏继续运行）") { NSApp.terminate(nil) }
                        .keyboardShortcut("q")
                    Button(L("彻底退出\(model.prefs.themeSkin.appName)")) { AppDelegate.quitCompletely() }
                        .keyboardShortcut("q", modifiers: [.command, .option])
                } else {
                    Button(L("退出\(model.prefs.themeSkin.appName)")) { AppDelegate.quitCompletely() }
                        .keyboardShortcut("q")
                }
            }
            CommandMenu("前往") {
                ForEach(AppSection.allCases.filter { $0 != .settings }) { s in
                    Button(s.title) { model.section = s }
                        .keyboardShortcut(s.shortcut, modifiers: s.shortcutModifiers)
                }
            }
        }

        // 菜单栏监控（类似柠檬的状态栏）
        MenuBarExtra(isInserted: Binding(get: { model.prefs.showMenuBarMonitor && AppDelegate.wantsMenuBarItem },
                                         // 调试截图时图标没放上去，系统会回写 false，别让它改掉设置
                                         set: { if AppDelegate.wantsMenuBarItem { model.setMenuBarMonitor(enabled: $0) } })) {
            // 面板关着时里面的内容是卸掉的（见 MonitorPopoverHost）
            MonitorPopoverHost()
                .environment(model)
                .id(model.prefs.themeID)   // 背景也要跟着换（深海 / 奶节氛围），所以 id 加在背景外面
                .momentsAppearance(model.prefs.appearanceMode.colorScheme)
        } label: {
            MenuBarIcon(monitor: model.monitor, prefs: model.prefs)
                // 换形象主题后菜单栏的小图标马上跟着换，不用等下一次采样
                .onChange(of: model.prefs.skin) {
                    model.monitor.renderMenuBar()
                    model.wallpaper.themeChanged()   // 开着“跟着形象主题换”时换上对应的主题壁纸
                }
                .onChange(of: model.prefs.appearance) { model.wallpaper.themeChanged() }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 是否作为登录项启动（此时不弹出主窗口）
    static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// 调试自检：像登录项一样在后台启动，不弹主窗口、不抢焦点
    static var isBackgroundTest: Bool { CommandLine.arguments.contains("-PomeloBackgroundTest") }
    /// 调试截图时临时起的预览版不在菜单栏放图标（不然菜单栏上会多出一个），只有截菜单栏的 menubar-live 页要
    static var wantsMenuBarItem: Bool {
        let args = CommandLine.arguments
        return !args.contains("-PomeloRenderPages") || args.contains("menubar-live")
    }

    /// dafeiyu:// 链接（改名前的 pomelo:// 也认）。自己注册 Apple Event 处理，避免 SwiftUI 为外部链接另开一个窗口；
    /// 同时记下是谁发来的（会改东西的链接要按来源决定问不问，见 LinkGuard）
    nonisolated(unsafe) static var urlHandler: ((URL, LinkSender) -> Void)?
    nonisolated(unsafe) static var pendingURLs: [(URL, LinkSender)] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc func handleGetURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: s) else { return }
        // 发送方现在就查：open 这类命令发完链接就退出，晚一步就认不出来了
        let sender = LinkGuard.sender(pid: event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value)
        if let handler = AppDelegate.urlHandler { handler(url, sender) } else { AppDelegate.pendingURLs.append((url, sender)) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let d = UserDefaults.standard
        if AppDelegate.launchedAsLoginItem || AppDelegate.isBackgroundTest {
            // 开机自启：不弹窗口、不抢焦点；菜单栏开着就连程序坞图标也不显示
            NSApp.setActivationPolicy(d.bool(forKey: "showMenuBarMonitor") ? .accessory : .regular)
        } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        // 程序坞图标跟着形象主题（奶蛙主题换成奶蛙图标）
        SkinAppIcon.apply()
        // 只有正式的 App 包才注册登录项（调试时直接运行可执行文件、截图 / 探针用的临时测试包都不注册）
        if Bundle.main.bundleIdentifier == Brand.bundleID {
            LoginItem.applyDefaultOnce()
            LoginItem.refreshLocationIfMoved()
        }
        // 关机 / 重启 / 注销时一定放行退出（不收到菜单栏，也不问“还有操作在进行”）
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
            AppDelegate.allowTermination = true
            AppDelegate.poweringOff = true
        }
    }

    /// 为 true 时不再把退出改成“收到菜单栏”（菜单栏面板 / 菜单里的“彻底退出”、关机注销）
    nonisolated(unsafe) static var allowTermination = false
    /// 系统正在关机 / 重启 / 注销
    nonisolated(unsafe) static var poweringOff = false
    /// 现在正在做、退出就会被打断的事（AppModel.workInFlight）
    nonisolated(unsafe) static var workInFlight: (() -> [String])?
    /// “还有操作在进行”已经问过、用户选了继续（重新打开时先问，真正退出时不再问第二遍）
    nonisolated(unsafe) static var busyQuitConfirmed = false
    /// 程序坞“退出”、⌘Q：返回 true 表示已转为只在菜单栏运行，取消这次退出
    nonisolated(unsafe) static var quitToMenuBarHandler: (() -> Bool)?

    /// 彻底退出（包括菜单栏监控）
    static func quitCompletely() {
        allowTermination = true
        NSApp.terminate(nil)
    }

    /// 彻底退出后重新打开（换界面语言后用）：等这个进程结束再 open，避免只是激活了还没退出的旧进程
    static func relaunch() {
        // 有清理、删除、安装做到一半时先问。要在起那个“等我退出再打开”的小进程之前问：
        // 起了之后用户又不退了的话，它会一直等着，哪天退出时把 App 又打开
        guard confirmQuitIfBusy() else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                       Bundle.main.bundlePath, String(getpid())]
        do { try p.run() } catch { return }
        busyQuitConfirmed = true
        quitCompletely()
    }

    /// 有清理 / 删除 / 卸载 / 开发任务正在进行时，退出前问一句。
    /// 返回 true 表示可以退出：没有在进行的事，或者用户选了“继续退出”
    static func confirmQuitIfBusy() -> Bool {
        let running = workInFlight?() ?? []
        guard !running.isEmpty else { return true }
        let list = running.map { "· " + $0 }.joined(separator: "\n")
        let choice = runAlert(title: L("还有操作正在进行，确定要退出吗？"),
                              message: list + "\n\n" + L("现在退出会把它们打断，可能只做了一部分。"),
                              buttons: [L("取消"), L("继续退出")], destructiveIndex: 1,
                              scheme: UserDefaults.standard.string(forKey: "appearance").flatMap(AppearanceMode.init(rawValue:))?.colorScheme)
        return choice == 1
    }

    /// 弹一个要用户回答的提示框，返回点了第几个按钮。App 级的模态框：主窗口关着、只剩菜单栏图标时也能问。
    /// 第一个按钮是默认按钮（回车）；按 Esc 等于点第 cancelIndex 个
    /// （系统只认英文的 Cancel 当取消按钮，中文的“取消”“不允许”要自己接 Esc）
    static func runAlert(title: String, message: String, buttons: [String], cancelIndex: Int = 0,
                         destructiveIndex: Int? = nil, scheme: ColorScheme? = nil) -> Int {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        for (i, text) in buttons.enumerated() {
            let button = alert.addButton(withTitle: text)
            if i == destructiveIndex { button.hasDestructiveAction = true }
        }
        // 提示框跟着 App 的深浅外观（不跟系统）
        if let scheme { alert.window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua) }
        let panel = alert.window
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53, event.window === panel, alert.buttons.indices.contains(cancelIndex) else { return event }
            alert.buttons[cancelIndex].performClick(nil)
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        return response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    /// 这次退出是否来自系统的关机 / 重启 / 注销（退出事件里带有 quit reason）
    static var isSystemQuit: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent,
              e.eventClass == AEEventClass(kCoreEventClass),
              e.eventID == AEEventID(kAEQuitApplication) else { return false }
        let key = AEKeyword(kAEQuitReason)
        return e.attributeDescriptor(forKeyword: key) != nil || e.paramDescriptor(forKeyword: key) != nil
    }

    /// 开着菜单栏监控且允许常驻后台时，从程序坞退出 / ⌘Q 只关掉主界面，菜单栏继续运行。
    /// 真的要退出时（彻底退出、没开菜单栏监控时的 ⌘Q），有清理 / 删除 / 安装做到一半就先问一句
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 关机 / 重启 / 注销：不拦、不问（问了会卡住系统的关机流程）
        if AppDelegate.poweringOff || AppDelegate.isSystemQuit { return .terminateNow }
        if !AppDelegate.allowTermination, let handler = AppDelegate.quitToMenuBarHandler, handler() { return .terminateCancel }
        if !AppDelegate.busyQuitConfirmed, !AppDelegate.confirmQuitIfBusy() {
            // 这次不退了：之后的 ⌘Q 照常只收到菜单栏
            AppDelegate.allowTermination = false
            return .terminateCancel
        }
        return .terminateNow
    }

    /// 开启“常驻后台”或菜单栏监控时，关掉窗口也不退出
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        let d = UserDefaults.standard
        return !(d.bool(forKey: "keepRunningInBackground") || d.bool(forKey: "showMenuBarMonitor"))
    }

    /// 真要退出前最后做的事（风扇控制：让服务把风扇交还给 macOS）
    nonisolated(unsafe) static var willTerminateHandler: (() -> Void)?

    func applicationWillTerminate(_ notification: Notification) {
        AppDelegate.willTerminateHandler?()
    }

    /// 点程序坞图标 / 再次打开 App：把隐藏的主窗口带回来
    nonisolated(unsafe) static var reopenHandler: (() -> Bool)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag, let handler = AppDelegate.reopenHandler, handler() { return false }
        return true   // 没有可复用的窗口时交给 SwiftUI 新建
    }
}

/// 拿到 SwiftUI 窗口对应的 NSWindow
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let w = view?.window { onWindow(w) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

extension Color {
    /// 强调色（与 Theme.accent 相同）
    static var pomelo: Color { Theme.accent }
}
