#if DEBUG
import AppKit
import PomeloCore
import SwiftUI
import DafeiyuWidgetUI

extension AppModel {
    /// 调试：在屏幕外的窗口里渲染页面，保存成 PNG 后退出（只读，不改任何设置）
    ///   .build/debug/DafeiyuApp -PomeloBackgroundTest -PomeloRenderPages <目录> [页面…]
    /// 页面名同 AppSection（mouse、display…），另有 popover（菜单栏面板）、mouse-enabled（开着鼠标增强的样子）、
    /// settings-<分页>（settings-dev 等）
    func renderPagesForDebug(outDir: String, pages: [String]) {
        Task { @MainActor in
            func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            func log(_ s: String) { print("RENDER " + s); fflush(stdout) }
            let window = NSWindow(contentRect: NSRect(x: -8000, y: -8000, width: 1240, height: 900),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            @MainActor func shot(_ name: String, view: some View, size: NSSize, dark: Bool = true, scrollTo fraction: CGFloat = 0) async {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                prefs.appearance = dark ? "dark" : "light"
                window.setContentSize(size)
                let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
                window.contentView = host
                window.orderFrontRegardless()
                await wait(1.2)
                if fraction > 0, let scroll = host.findScrollViews().max(by: { $0.documentView?.frame.height ?? 0 < $1.documentView?.frame.height ?? 0 }),
                   let doc = scroll.documentView {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: (doc.frame.height - scroll.contentView.bounds.height) * fraction))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    await wait(0.4)
                }
                guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { log("\(name) failed"); return }
                host.cacheDisplay(in: host.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: Paths.join(outDir, name + ".png")))
                    log("saved \(name).png")
                }
            }
            display.start()
            for _ in 0..<40 where !display.loadedOnce { await wait(0.1) }
            if pages.contains("environment") || pages.contains("extensions") || pages.contains("services") || pages.contains("repos") {
                devEnv.scan(refreshEnv: true)
                for _ in 0..<150 where devEnv.phase != .ready { await wait(0.1) }
                log("environment: \(devEnv.toolchains.filter(\.isInstalled).count) toolchains, \(devEnv.findings.count) findings")
            }
            if pages.contains("extensions") {
                extensions.reloadAll()
                for _ in 0..<200 where !extensions.loading.isEmpty || extensions.mcp == nil { await wait(0.1) }
            }
            if pages.contains("repos") {
                repos.scan()
                await wait(0.2)
                for _ in 0..<300 where repos.scanning { await wait(0.1) }
                for r in repos.repos.prefix(12) { repos.requestStatus(r.path) }
                await wait(2.5)
                log("repos: \(repos.repos.count)")
            }
            if pages.contains("services") {
                services.refresh()
                for _ in 0..<100 where !services.loaded { await wait(0.1) }
            }
            if pages.contains("aiUsage") || pages.contains("widgets") {
                aiUsage.checkClaudeSetup()
                aiUsage.refresh(force: true)
                await wait(0.2)
                for _ in 0..<600 where aiUsage.scanning { await wait(0.1) }
                log("ai: \(aiUsage.accounts.count) accounts, today \(aiUsage.tokens?.today.total.total ?? -1) tokens")
            }
            if pages.contains("speedTest") { speedTest.loadSample() }
            log("displays: \(display.items.map { "\($0.device.name) \($0.device.method.rawValue) \($0.brightness.map { Int($0) } ?? -1)%" })")
            mouse.update()
            for page in pages.isEmpty ? ["mouse"] : pages {
                switch page {
                case "popover":
                    monitor.beginDetail()
                    for _ in 0..<3 { monitor.tick(); await wait(0.8) }
                    // 和菜单栏里一样加上 momentsAppearance（默认文字颜色、配色方案），深浅各一张
                    for dark in [true, false] {
                        await shot(dark ? "popover" : "popover-light",
                                   view: MonitorPopover().environment(self).background(Theme.page)
                                       .momentsAppearance(dark ? .dark : .light),
                                   size: NSSize(width: 380, height: 1080), dark: dark)
                    }
                case "site":
                    // 官网 / README 截图：1240×930 窗口（侧栏能完整显示）的智能清理和系统监控，深浅各一张；
                    // 圆角、红绿灯和缩小到 1800 宽由 scripts/site_screenshots.swift 处理
                    monitor.beginDetail()
                    for _ in 0..<6 { monitor.tick(); await wait(0.8) }
                    // 调试包没有完全磁盘访问权限，宣传图里不显示那条提示
                    hasFullDiskAccess = true
                    for (s, name) in [(AppSection.junk, "clean"), (.monitor, "monitor")] {
                        section = s
                        for dark in [true, false] {
                            // 真实窗口顶部有 28 pt 的隐藏标题栏（红绿灯所在），内容在它下面
                            await shot("\(name)-\(dark ? "dark" : "light")",
                                       view: RootView().environment(self)
                                           .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 28) },
                                       size: NSSize(width: 1240, height: 930), dark: dark)
                        }
                    }
                case "widgets", "widgets-sample":
                    // 桌面小组件：widgets 用本机数据，widgets-sample 用示例数据（文档截图，不含个人数据）
                    monitor.beginDetail()
                    for _ in 0..<3 { monitor.tick(); await wait(0.6) }
                    let lang = L10n.isEnglish ? "en" : "zh-Hans"
                    let snap = page == "widgets" ? widgets.make() : WidgetSamples.sample(lang: lang)
                    let live = page == "widgets" ? WidgetSystemProbe.read() : nil
                    for dark in [true, false] {
                        await shot("\(page)-\(dark ? "dark" : "light")",
                                   view: WidgetBoard(snapshot: snap, live: live).environment(\.colorScheme, dark ? .dark : .light),
                                   size: NSSize(width: 640, height: 830), dark: dark)
                    }
                case "menubar":
                    // 菜单栏小字：上面是 SwiftUI 版，下面是 AppKit 画的（实际用的），放大 2 倍对比
                    monitor.beginDetail()
                    for _ in 0..<3 { monitor.tick(); await wait(0.6) }
                    let items = MenuBarItem.allCases
                    let cols = MenuBarColumn.make(snapshot: monitor.snapshot, items: items, aiRemaining: 37)
                    let appkit = MenuBarLabelImage.make(cols)
                    let board = VStack(alignment: .leading, spacing: 8) {
                        MenuBarLabelContent(snapshot: monitor.snapshot, items: items, aiRemaining: 37)
                        Image(nsImage: appkit)
                    }
                    .padding(8)
                    .background(Color.white)
                    .scaleEffect(3, anchor: .topLeading)
                    .frame(width: (appkit.size.width + 16) * 3, height: (22 * 2 + 24) * 3, alignment: .topLeading)
                    await shot("menubar", view: board, size: NSSize(width: (appkit.size.width + 16) * 3, height: (22 * 2 + 24) * 3), dark: false)
                case "memory-teardown":
                    // 量一下主窗口拆掉界面能省多少：和正式窗口一样的 ZStack，翻几个页面后量一次，拆掉后再量
                    window.setContentSize(NSSize(width: 1240, height: 780))
                    window.contentView = NSHostingView(rootView: TeardownProbe().environment(self).frame(width: 1240, height: 780))
                    window.orderFrontRegardless()
                    @MainActor func report(_ label: String) {
                        let p = Process()
                        p.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
                        p.arguments = ["-p", "\(getpid())"]
                        let pipe = Pipe()
                        p.standardOutput = pipe
                        try? p.run()
                        p.waitUntilExit()
                        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                        let graphics = out.split(separator: "\n").filter { $0.contains("(graphics)") || $0.contains("CoreAnimation") }
                            .map { $0.split(separator: " ", omittingEmptySubsequences: true).prefix(2).joined(separator: " ") }
                        log("\(label): footprint \(Self.footprintMB()) MB, graphics/CA dirty \(graphics)")
                    }
                    for s in [AppSection.junk, .monitor, .speedTest, .settings, .repos, .junk] {
                        section = s
                        await wait(1.5)
                    }
                    await wait(5)
                    report("alive")
                    window.orderOut(nil)
                    await wait(5)
                    report("hidden")
                    mainContentAlive = false
                    await wait(5)
                    report("torn down")
                    mainContentAlive = true
                    window.orderFrontRegardless()
                    await wait(5)
                    report("rebuilt")
                case "mouse-enabled":
                    section = .mouse
                    mouse.debugPreview(enabled: true)
                    await shot("mouse-enabled", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    mouse.debugPreview(enabled: false)
                case let p where p.hasPrefix("settings-"):
                    guard let tab = SettingsTab(name: String(p.dropFirst("settings-".count))) else { log("unknown page \(page)"); continue }
                    section = .settings
                    settingsTab = tab
                    await shot(page, view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot(page + "-bottom", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), scrollTo: 1)
                default:
                    guard let s = AppSection(rawValue: page) else { log("unknown page \(page)"); continue }
                    section = s
                    await shot(page, view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot(page + "-middle", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), scrollTo: 0.45)
                    await shot(page + "-bottom", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), scrollTo: 1)
                    await shot(page + "-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                }
            }
            exit(0)
        }
    }
}

extension AppModel {
    /// 本进程占用的内存（和活动监视器的“内存”一致）
    nonisolated static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }
}

/// 和正式主窗口一样：mainContentAlive 为 false 时拆掉界面
private struct TeardownProbe: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        ZStack {
            if model.mainContentAlive { RootView() } else { Color.clear }
        }
    }
}

/// 小组件预览板：三个小组件的小号和中号，放在像桌面的背景上
struct WidgetBoard: View {
    let snapshot: WidgetSnapshot
    let live: WidgetSnapshot.SystemInfo?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 20) {
                WidgetFrame(.small) { AIQuotaWidgetView(snapshot: snapshot, size: .small) }
                WidgetFrame(.medium) { AIQuotaWidgetView(snapshot: snapshot, size: .medium) }
            }
            HStack(spacing: 20) {
                WidgetFrame(.small) { TokensWidgetView(snapshot: snapshot, size: .small) }
                WidgetFrame(.medium) { TokensWidgetView(snapshot: snapshot, size: .medium) }
            }
            HStack(spacing: 20) {
                WidgetFrame(.small) { SystemWidgetView(snapshot: snapshot, live: live, size: .small) }
                WidgetFrame(.medium) { SystemWidgetView(snapshot: snapshot, live: live, size: .medium) }
            }
            HStack(spacing: 20) {
                WidgetFrame(.small) { DevWidgetView(snapshot: snapshot, size: .small) }
                WidgetFrame(.medium) { DevWidgetView(snapshot: snapshot, size: .medium) }
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: scheme == .dark ? [Color(hex: 0x1B2546), Color(hex: 0x0B0E17)] : [Color(hex: 0xBFD4F2), Color(hex: 0xF3E6D3)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

extension NSView {
    func findScrollViews() -> [NSScrollView] {
        var result: [NSScrollView] = []
        if let s = self as? NSScrollView { result.append(s) }
        for v in subviews { result += v.findScrollViews() }
        return result
    }
}

extension MouseController {
    /// 只改内存里的开关（不保存、不请求权限、不启动引擎），用来截图
    func debugPreview(enabled: Bool) {
        settingsForDebug { $0.enabled = enabled }
    }
}
#endif
