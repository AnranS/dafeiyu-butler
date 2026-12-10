import AppKit
import PomeloCore
import SwiftUI

@main
struct PomeloApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var model = AppModel()

    init() {
        PomeloFonts.register()
        // 作为登录项启动时，只在菜单栏运行
        _model.wrappedValue.startHidden = AppDelegate.launchedAsLoginItem
    }

    var body: some Scene {
        WindowGroup("Pomelo", id: "main") {
            RootView()
                .id(model.prefs.accent)   // 换主题色后整棵视图重新取色
                .environment(model)
                .frame(minWidth: 1080, minHeight: 680)
                .background(WindowAccessor { window in
                    model.registerMainWindow(window)
                })
                .task { await model.bootstrap() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("清理") {
                ForEach(AppSection.allCases.filter { $0 != .settings }) { s in
                    Button(s.title) { model.section = s }
                        .keyboardShortcut(s.shortcut, modifiers: .command)
                }
            }
        }

        // 菜单栏监控（类似柠檬的状态栏）
        MenuBarExtra(isInserted: Binding(get: { model.prefs.showMenuBarMonitor },
                                         set: { model.setMenuBarMonitor(enabled: $0) })) {
            MonitorPopover()
                .id(model.prefs.accent)
                .environment(model)
                .background(GlassBackdrop(dim: 0.5))
                .momentsAppearance(model.prefs.appearanceMode.colorScheme)
        } label: {
            MenuBarIcon(monitor: model.monitor)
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        let d = UserDefaults.standard
        if AppDelegate.launchedAsLoginItem {
            // 开机自启：不弹窗口、不抢焦点；菜单栏开着就连程序坞图标也不显示
            NSApp.setActivationPolicy(d.bool(forKey: "showMenuBarMonitor") ? .accessory : .regular)
        } else {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        LoginItem.applyDefaultOnce()
    }

    /// 开启“常驻后台”或菜单栏监控时，关掉窗口也不退出
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        let d = UserDefaults.standard
        return !(d.bool(forKey: "keepRunningInBackground") || d.bool(forKey: "showMenuBarMonitor"))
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
