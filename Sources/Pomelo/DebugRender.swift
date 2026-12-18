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
            // 本机信息：systemInfo 读本机的（等慢的那部分读完再截）；systemInfo-sample 用一台不存在的电脑
            if pages.contains("systemInfo") {
                systemInfo.refresh()
                await wait(0.3)
                for _ in 0..<200 where systemInfo.loading || systemInfo.report == nil { await wait(0.1) }
                log("systemInfo: \(systemInfo.report?.sections.count ?? -1) sections, complete \(systemInfo.report?.complete ?? false)")
            }
            // 任务看板：示例任务（不读、不写本机的任务文件）
            if pages.contains(where: { $0.hasPrefix("tasks") && $0 != "tasks-live" }) { taskBoard.loadSample(empty: pages == ["tasks-empty"]) }
            // 风扇控制：示例数据（两台风扇、均衡曲线，像服务已经装好的样子；不连服务、不写 SMC）
            if pages.contains(where: { ["popover", "monitor", "settings-fans", "fans-manual"].contains($0) }) { fanControl.loadSample() }
            log("displays: \(display.items.map { "\($0.device.name) \($0.device.method.rawValue) \($0.brightness.map { Int($0) } ?? -1)%" })")
            mouse.update()
            for page in pages.isEmpty ? ["mouse"] : pages {
                switch page {
                case "popover":
                    monitor.beginDetail()
                    for _ in 0..<3 { monitor.tick(); await wait(0.8) }
                    // 和菜单栏里一样加上 momentsAppearance（默认文字颜色、配色方案），深浅各一张
                    for dark in [true, false] {
                        let view = MonitorPopover().environment(self).background(Theme.page)
                            .momentsAppearance(dark ? .dark : .light)
                        // 和菜单栏窗口一样按面板的理想高度渲染（面板自己限高，中间的卡片可以滚动）；再滚到底部拍一张
                        let size = NSSize(width: MonitorPopover.width, height: NSHostingView(rootView: view).fittingSize.height)
                        log("popover height \(Int(size.height))")
                        await shot(dark ? "popover" : "popover-light", view: view, size: size, dark: dark)
                        await shot(dark ? "popover-bottom" : "popover-light-bottom", view: view, size: size, dark: dark, scrollTo: 1)
                    }
                case "popover-sample", "popover-sample-hot":
                    // 菜单栏面板 + 示例数据（编出来的应用、风扇、一小时的温度曲线、电源；不列本机的进程、外接盘和显示器，音频设备也是编的）。
                    // -hot：散热状态“偏高，可能降频”（降频小圆点泛波纹）
                    display.hideForSample()
                    monitor.loadSample(thermal: page.hasSuffix("-hot") ? .serious : .nominal)
                    fanControl.loadSample(mode: page.hasSuffix("-hot") ? .performance : .balanced)
                    controls.loadSample()
                    controls.stopAwake()
                    for dark in [true, false] {
                        let view = MonitorPopover().environment(self).background(Theme.page)
                            .momentsAppearance(dark ? .dark : .light)
                        let size = NSSize(width: MonitorPopover.width, height: NSHostingView(rootView: view).fittingSize.height)
                        log("\(page) height \(Int(size.height))")
                        let name = page + (dark ? "" : "-light")
                        await shot(name, view: view, size: size, dark: dark)
                        await shot(name + "-middle", view: view, size: size, dark: dark, scrollTo: 0.5)
                        await shot(name + "-bottom", view: view, size: size, dark: dark, scrollTo: 1)
                    }
                case "monitor-sample":
                    // 系统监控页 + 示例数据
                    monitor.loadSample()
                    fanControl.loadSample()
                    section = .monitor
                    await shot("monitor-sample", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("monitor-sample-middle", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), scrollTo: 0.45)
                    await shot("monitor-sample-bottom", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), scrollTo: 0.8)
                    await shot("monitor-sample-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false, scrollTo: 0.45)
                    await shot("monitor-sample-tall", view: RootView().environment(self), size: NSSize(width: 1240, height: 2900))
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
                            // 真实窗口顶部有 28 pt 的隐藏标题栏（红绿灯所在），内容在它下面。
                            // 系统监控那页右下角都是图表，星座的名字会压在字上：那张只要星空
                            await shot("\(name)-\(dark ? "dark" : "light")",
                                       view: RootView().environment(self).environment(\.hidesConstellation, s == .monitor)
                                           .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 28) },
                                       size: NSSize(width: 1240, height: 930), dark: dark)
                        }
                    }
                case "site-accents":
                    // 官网“界面”一节点色块换图用：大肥鱼的六个主题色，每个都截智能清理和系统监控、深浅各一张；
                    // 文件名 clean-<主题色>-dark.png 这样，后期用 SITE_JPEG_WIDTH=1200 swift scripts/site_screenshots.swift 转成 JPEG
                    monitor.beginDetail()
                    for _ in 0..<6 { monitor.tick(); await wait(0.8) }
                    hasFullDiskAccess = true
                    prefs.themeSkin = .dafeiyu
                    for accent in ThemeSkin.dafeiyu.accents {
                        prefs.themeAccent = accent
                        for (s, name) in [(AppSection.junk, "clean"), (.monitor, "monitor")] {
                            section = s
                            for dark in [true, false] {
                                await shot("\(name)-\(accent.rawValue)-\(dark ? "dark" : "light")",
                                           view: RootView().environment(self).environment(\.hidesConstellation, s == .monitor)
                                               .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 28) },
                                           size: NSSize(width: 1240, height: 930), dark: dark)
                            }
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
                case "menubar-live":
                    // 菜单栏上真正显示出来的样子：只截本 App 自己的状态栏按钮窗口（不碰菜单栏上别的东西），大肥鱼、奶蛙各一张
                    for skin in ["dafeiyu", "naiwa"] {
                        prefs.skin = skin
                        monitor.renderMenuBar()
                        await wait(1.5)
                        let bars = NSApp.windows.filter { String(describing: type(of: $0)).contains("StatusBarWindow") && $0.isVisible }
                        log("status windows: \(bars.count) \(bars.map { NSStringFromRect($0.frame) })")
                        for (i, w) in bars.enumerated() {
                            guard let v = w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                            v.cacheDisplay(in: v.bounds, to: rep)
                            let url = URL(fileURLWithPath: outDir).appendingPathComponent("menubar-live-\(skin)-\(i).png")
                            try? rep.representation(using: .png, properties: [:])?.write(to: url)
                            log("saved \(url.lastPathComponent)")
                        }
                    }
                case "wallpaper":
                    // 壁纸页：真的去拉二次元 / 必应 / 维基的列表（公开图片），但不读本机现在的壁纸。
                    // 每一组：页面、分类、横竖屏、截图名
                    wallpaper.hideDesktop = true
                    section = .wallpaper
                    let shots: [(WallpaperModel.Tab, WallpaperTopic, WallpaperOrientation, String)] = [
                        (.anime, .sky, .landscape, "wallpaper-anime"),
                        (.anime, .landscape, .portrait, "wallpaper-anime-portrait"),
                        (.bing, .all, .landscape, "wallpaper-bing"),
                        (.bing, .animals, .landscape, "wallpaper-bing-animals"),
                        (.commons, .sky, .landscape, "wallpaper-commons-sky"),
                        (.commons, .architecture, .portrait, "wallpaper-commons-portrait"),
                        (.theme, .all, .portrait, "wallpaper-theme-portrait"),
                    ]
                    for (tab, topic, orientation, name) in shots {
                        wallpaper.select(tab)
                        wallpaper.selectTopic(topic)
                        wallpaper.setOrientation(orientation)
                        wallpaper.appear()
                        for _ in 0..<60 where wallpaper.visibleItems.isEmpty && wallpaper.currentError == nil || wallpaper.isLoadingCurrent {
                            await wait(0.5)
                        }
                        // 缩略图还在下载，等一会儿再截
                        await wait(4)
                        await shot(name, view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    }
                    // 二次元搜中文名：先查成标签再搜
                    wallpaper.select(.anime)
                    wallpaper.setOrientation(.landscape)
                    wallpaper.animeQuery = "初音未来" // l10n:keep 调试截图用的搜索词
                    wallpaper.searchAnime()
                    await wait(1)
                    for _ in 0..<60 where wallpaper.visibleItems.isEmpty && wallpaper.currentError == nil || wallpaper.isLoadingCurrent {
                        await wait(0.5)
                    }
                    await wait(4)
                    await shot("wallpaper-anime-search", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    // 浅色：打开页面时默认的样子（二次元、热门、横屏）
                    wallpaper.select(.anime)
                    wallpaper.selectTopic(.popular)
                    wallpaper.setOrientation(.landscape)
                    for _ in 0..<60 where wallpaper.visibleItems.isEmpty && wallpaper.currentError == nil || wallpaper.isLoadingCurrent {
                        await wait(0.5)
                    }
                    await wait(4)
                    await shot("wallpaper-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                case "wallpaper-displays":
                    // 多块显示器：“现在的壁纸”画成屏幕排布、“设到”下拉写主屏 / 副屏、有横有竖时的提示，
                    // 以及“识别”时每块屏幕上的牌子。用主题壁纸（不联网），不读本机现在的壁纸；只有一块屏幕时排布不会出现
                    wallpaper.hideDesktop = true
                    section = .wallpaper
                    wallpaper.select(.theme)
                    wallpaper.selectScreen(WallpaperDisplays.all)
                    wallpaper.appear()
                    await wait(2)
                    log("displays: \(wallpaper.displays.map { "\($0.name) \($0.isMain ? "main" : "secondary") \($0.orientation)" })")
                    await shot("wallpaper-displays", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("wallpaper-displays-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                    // 竖屏那块铺着横图（升级前设的）：方框还得是竖的
                    wallpaper.debugSameDesktop = true
                    wallpaper.refreshCurrent()
                    await wait(2)
                    await shot("wallpaper-displays-mismatch", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    wallpaper.debugSameDesktop = false
                    wallpaper.refreshCurrent()
                    await wait(1)
                    if let second = wallpaper.displays.first(where: { !$0.isMain }) {
                        wallpaper.selectScreen(second.key)
                        await wait(2)
                        await shot("wallpaper-displays-secondary", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                        wallpaper.selectScreen(WallpaperDisplays.all)
                    }
                    for (i, d) in wallpaper.displays.enumerated() {
                        await shot("wallpaper-identify-\(i)",
                                   view: DisplayIdentifier.BadgeView(title: wallpaper.roleTitle(d), detail: "\(d.name) · \(d.orientation == .portrait ? L("竖屏") : L("横屏"))",
                                                                     selected: i == 1).padding(30),
                                   size: NSSize(width: 560, height: 280))
                    }
                case "wallpaper-preview":
                    // 放大预览：二次元横屏第一张（等原图下完；再翻到下一张截加载中、双击放大截一张），
                    // 竖屏第一张，主题壁纸用浅色外观。只拉公开图片，不读本机现在的壁纸
                    wallpaper.hideDesktop = true
                    section = .wallpaper
                    let previews: [(WallpaperModel.Tab, WallpaperTopic, WallpaperOrientation, String, Bool)] = [
                        (.anime, .popular, .landscape, "wallpaper-preview", true),
                        (.anime, .popular, .portrait, "wallpaper-preview-portrait", true),
                        (.theme, .all, .landscape, "wallpaper-preview-theme-light", false),
                    ]
                    // 预览盖在 RootView 上，而换掉 RootView 时壁纸页消失、预览会跟着关掉（切页面时本来就该关）：
                    // 所以先放好 RootView，再在它上面打开预览、原地截图
                    @MainActor func snap(_ name: String) {
                        guard let host = window.contentView, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                        host.cacheDisplay(in: host.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?
                            .write(to: URL(fileURLWithPath: Paths.join(outDir, name + ".png")))
                        log("saved \(name).png")
                    }
                    for (tab, topic, orientation, name, dark) in previews {
                        wallpaper.closePreview()
                        wallpaper.select(tab)
                        wallpaper.selectTopic(topic)
                        wallpaper.setOrientation(orientation)
                        wallpaper.appear()
                        for _ in 0..<60 where wallpaper.visibleItems.isEmpty && wallpaper.currentError == nil || wallpaper.isLoadingCurrent {
                            await wait(0.5)
                        }
                        guard let first = wallpaper.visibleItems.first else { log("\(name): no items"); continue }
                        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        prefs.appearance = dark ? "dark" : "light"
                        window.setContentSize(NSSize(width: 1240, height: 900))
                        window.contentView = NSHostingView(rootView: RootView().environment(self).frame(width: 1240, height: 900))
                        window.orderFrontRegardless()
                        await wait(1.2)
                        wallpaper.openPreview(first)
                        for _ in 0..<120 where wallpaper.previewImage == nil && wallpaper.previewError == nil { await wait(0.5) }
                        log("\(name): " + (wallpaper.previewImage.map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? wallpaper.previewError ?? "no image"))
                        await wait(0.8)
                        snap(name)
                        guard name == "wallpaper-preview" else { continue }
                        // 放大（和点放大镜一样），再翻到下一张截“加载中”
                        if let zoom = window.contentView?.findScrollViews().compactMap({ $0 as? ZoomImageScrollView }).first {
                            zoom.toggleZoom()
                            await wait(0.8)
                            snap("wallpaper-preview-zoomed")
                            zoom.toggleZoom()
                        }
                        wallpaper.stepPreview(1)
                        await wait(1.0)
                        snap("wallpaper-preview-loading")
                        // 键盘：→ 翻到下一张、Esc 关闭。按键放进事件队列，和真的按键一样先经过本地按键监听
                        @MainActor func press(_ code: UInt16, _ chars: String) async {
                            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                           context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                                           isARepeat: false, keyCode: code) else { return }
                            NSApp.postEvent(e, atStart: false)
                            await wait(0.4)
                        }
                        let before = wallpaper.previewPosition?.index ?? 0
                        await press(124, "\u{F703}")   // →
                        let after = wallpaper.previewPosition?.index ?? 0
                        await press(53, "\u{1B}")      // Esc
                        log("keys: right \(before)->\(after), esc closed \(wallpaper.preview == nil)")
                    }
                    wallpaper.closePreview()
                case "wallpaper-themes":
                    // 四张主题壁纸（1440×900 出图，缩到一半拼在一起）
                    let images = ThemeWallpaper.allCases.compactMap { $0.render(pixelSize: CGSize(width: 1440, height: 900)) }
                    let board = Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                        GridRow { ForEach(0..<2, id: \.self) { i in Image(decorative: images[i], scale: 2) } }
                        GridRow { ForEach(2..<4, id: \.self) { i in Image(decorative: images[i], scale: 2) } }
                    }
                    .padding(8).background(Color.gray)
                    await shot("wallpaper-themes", view: board, size: NSSize(width: 1464, height: 924), dark: true)
                case "app-icon":
                    // 奶蛙的程序坞图标（512 / 128 / 64 / 32）和两种菜单栏小图标，放在深浅两种底上
                    let board = HStack(spacing: 0) {
                        ForEach([false, true], id: \.self) { dark in
                            HStack(alignment: .bottom, spacing: 18) {
                                Image(nsImage: SkinAppIcon.naiwa).resizable().frame(width: 256, height: 256)
                                Image(nsImage: SkinAppIcon.naiwa).resizable().frame(width: 64, height: 64)
                                Image(nsImage: SkinAppIcon.naiwa).resizable().frame(width: 32, height: 32)
                                Image(nsImage: SkinAppIcon.naiwa).resizable().frame(width: 16, height: 16)
                                ForEach(ThemeSkin.allCases) { skin in
                                    Image(nsImage: MenuBarLabelImage.make([MenuBarColumn(top: "↑ 12K", bottom: "↓ 3.4M", isNetwork: true)],
                                                                          avatar: SkinMenuBarAvatar.image(skin), dark: dark))
                                        // 模板图（大肥鱼线条画）跟菜单栏一样按底色着色
                                        .foregroundStyle(dark ? Color.white : Color.black)
                                }
                            }
                            .padding(24)
                            .background(dark ? Color(white: 0.12) : Color(white: 0.93))
                        }
                    }
                    await shot("app-icon", view: board, size: NSSize(width: 1240, height: 304), dark: false)
                case "menubar":
                    // 菜单栏小字：上面是 SwiftUI 版，下面是 AppKit 画的（实际用的），放大 2 倍对比
                    monitor.beginDetail()
                    for _ in 0..<3 { monitor.tick(); await wait(0.6) }
                    let items = MenuBarItem.allCases
                    let cols = MenuBarColumn.make(snapshot: monitor.snapshot, items: items, aiRemaining: 37, aiSpeed: 108)
                    let appkit = MenuBarLabelImage.make(cols, avatar: SkinMenuBarAvatar.image(ThemeSkin.current), dark: false)
                    let board = VStack(alignment: .leading, spacing: 8) {
                        MenuBarLabelContent(snapshot: monitor.snapshot, items: items, aiRemaining: 37)
                        Image(nsImage: appkit)
                    }
                    .padding(8)
                    .background(Color.white)
                    .scaleEffect(3, anchor: .topLeading)
                    .frame(width: (appkit.size.width + 16) * 3, height: (22 * 2 + 24) * 3, alignment: .topLeading)
                    await shot("menubar", view: board, size: NSSize(width: (appkit.size.width + 16) * 3, height: (22 * 2 + 24) * 3), dark: false)
                case "menubar-styles":
                    // 菜单栏的几种样式（示例数字）：两行小字 / 圆环 × 单色 / 彩色，浅色和深色菜单栏各一排，放大 3 倍
                    let sample: [MenuBarColumn] = [
                        MenuBarColumn(top: "↑ 12K/s", bottom: "↓ 3.4M/s", isNetwork: true),
                        MenuBarColumn(top: "CPU", bottom: "37%", fraction: 0.37, metric: .cpu),
                        MenuBarColumn(top: "GPU", bottom: "82%", fraction: 0.82, metric: .gpu, alert: .warn),
                        MenuBarColumn(top: L("内存"), bottom: "95%", fraction: 0.95, metric: .memory, alert: .danger),
                        MenuBarColumn(top: L("温度"), bottom: "78°", metric: .temperature, alert: .warn),
                        MenuBarColumn(top: L("磁盘"), bottom: "64%", fraction: 0.64, metric: .diskPercent),
                        MenuBarColumn(top: "AI", bottom: "100%", fraction: 1, metric: .aiQuota),
                    ]
                    let avatar = SkinMenuBarAvatar.image(ThemeSkin.current)
                    let variants: [(Bool, Bool)] = [(false, false), (false, true), (true, false), (true, true)]
                    let widest = variants.map { MenuBarLabelImage.make(sample, avatar: avatar, rings: $0.0, colored: $0.1).size.width }.max() ?? 300
                    let styles = VStack(alignment: .leading, spacing: 0) {
                        ForEach([false, true], id: \.self) { dark in
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(Array(variants.enumerated()), id: \.offset) { _, v in
                                    Image(nsImage: MenuBarLabelImage.make(sample, avatar: avatar, dark: dark, rings: v.0, colored: v.1))
                                }
                            }
                            .padding(10)
                            .frame(width: widest + 20, alignment: .leading)
                            .background(dark ? Color(white: 0.13) : Color(white: 0.92))
                        }
                    }
                    .scaleEffect(3, anchor: .topLeading)
                    .frame(width: (widest + 20) * 3, height: (22 * 4 + 6 * 3 + 20) * 2 * 3, alignment: .topLeading)
                    await shot("menubar-styles", view: styles, size: NSSize(width: (widest + 20) * 3, height: (22 * 4 + 6 * 3 + 20) * 2 * 3), dark: false)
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
                case "loops":
                    // 循环动作（LayerLoop）的方向、位置对不对：把动作定在开头 / 结尾，让图层树自己渲染
                    // （动作是图层变换，cacheDisplay 画不出来）。每张图：左边一列是不动的参照，右边是定格的样子
                    for (name, t) in [("start", 0.0), ("mid", 1.3), ("end", 2.6)] {
                        let scene = HStack(alignment: .top, spacing: 30) {
                            VStack(spacing: 26) {
                                SkinAvatar(skin: ThemeSkin.current, size: 80)
                                SkinAvatar(skin: ThemeSkin.current, size: 80)
                                SkinAvatar(skin: ThemeSkin.current, size: 80)
                            }
                            VStack(spacing: 26) {
                                MascotView(size: 80, mood: .idle)
                                MascotView(size: 80, mood: .eating)
                                MascotView(size: 80, mood: .hot)
                            }
                            .environment(\.loopFreeze, t)
                            VStack(spacing: 26) {
                                // 干饭 / 汗珠的动作短，另外定在它们自己的结尾
                                MascotView(size: 80, mood: .eating).environment(\.loopFreeze, 0.26)
                                MascotView(size: 80, mood: .hot).environment(\.loopFreeze, 0.9)
                                BreathOrb(size: 70).environment(\.loopFreeze, t)
                            }
                            VStack(spacing: 10) {
                                BreathOrb(size: 130).environment(\.loopFreeze, t * 4 / 2.6)
                                HeroScanButton(title: "扫描") {}.environment(\.loopFreeze, t * 4 / 2.6)
                            }
                        }
                        .padding(30)
                        .background(Theme.page)
                        .environment(self)
                        .momentsAppearance(.dark)
                        window.appearance = NSAppearance(named: .darkAqua)
                        window.setContentSize(NSSize(width: 760, height: 470))
                        let host = NSHostingView(rootView: scene.frame(width: 760, height: 470))
                        window.contentView = host
                        window.orderFrontRegardless()
                        await wait(1.5)
                        guard let ctx = CGContext(data: nil, width: 1520, height: 940, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                              let layer = host.layer else { continue }
                        ctx.scaleBy(x: 2, y: 2)
                        // 定格的值在“呈现树”里（模型树里图层没有变换）
                        (layer.presentation() ?? layer).render(in: ctx)
                        if let img = ctx.makeImage(),
                           let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                            try? png.write(to: URL(fileURLWithPath: Paths.join(outDir, "loops-\(name).png")))
                            log("saved loops-\(name).png")
                        }
                    }
                case "deepsea":
                    // 深海背景是 Core Animation 图层，cacheDisplay 画不出来：直接让图层树自己渲染（静止的那一帧）
                    for dark in [true, false] {
                        let v = DeepSeaView(frame: NSRect(x: 0, y: 0, width: 380, height: 640))
                        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
                        var glows: [CGColor] = [], ray = CGColor(gray: 1, alpha: 1), page = CGColor(gray: 0, alpha: 1)
                        appearance.performAsCurrentDrawingAppearance {
                            glows = [Theme.accent, Theme.mist, Theme.seaweed].map { NSColor($0).cgColor }
                            ray = NSColor.white.cgColor
                            page = NSColor(Theme.page).cgColor
                        }
                        v.configure(.init(glows: glows, ray: ray, dark: dark, animated: false))
                        v.layout()
                        let scale: CGFloat = 2
                        guard let ctx = CGContext(data: nil, width: 760, height: 1280, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                        ctx.setFillColor(page)
                        ctx.fill(CGRect(x: 0, y: 0, width: 760, height: 1280))
                        ctx.scaleBy(x: scale, y: scale)
                        v.layer?.render(in: ctx)
                        if let img = ctx.makeImage(),
                           let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                            try? png.write(to: URL(fileURLWithPath: Paths.join(outDir, dark ? "deepsea.png" : "deepsea-light.png")))
                            log("saved \(dark ? "deepsea" : "deepsea-light").png")
                        }
                    }
                    // 开销：同一个屏幕外窗口，先放静止的背景和头像，再换成会动的，各跑 5 秒，比较本进程用掉的 CPU 时间
                    func cpuSeconds() -> Double {
                        var u = rusage()
                        getrusage(RUSAGE_SELF, &u)
                        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
                    }
                    for animated in [false, true, false, true] {
                        let scene = ZStack(alignment: .topLeading) {
                            VisualEffectBackground()
                            Theme.page.opacity(0.5)
                            AmbientLayer(dark: true, animated: animated)   // 跟着当前形象主题（先用 skin-naiwa 切到奶蛙就测荷塘）
                            Group {
                                if animated {
                                    MascotView(size: 26, mood: .idle)
                                } else {
                                    SkinAvatar(skin: ThemeSkin.current, size: 26)
                                }
                            }
                            .padding(14)
                        }
                        window.setContentSize(NSSize(width: 380, height: 640))
                        window.contentView = NSHostingView(rootView: scene.frame(width: 380, height: 640))
                        window.orderFrontRegardless()
                        await wait(1)
                        let t0 = cpuSeconds()
                        await wait(5)
                        let used = cpuSeconds() - t0
                        log("cpu \(animated ? "animated" : "static"): \(String(format: "%.1f", used / 5 * 100))% of one core")
                    }
                case "skin-naiwa", "skin-dafeiyu":
                    // 切换形象主题，影响后面的页面（测试包的偏好，渲染完就删）
                    prefs.skin = String(page.dropFirst("skin-".count))
                    log("skin \(prefs.skin), accent \(prefs.accent)")
                case _ where page.hasPrefix("accent-"):
                    // 切换主题色（比如 accent-frog），影响后面的页面
                    prefs.accent = String(page.dropFirst("accent-".count))
                    log("skin \(prefs.skin), accent \(prefs.accent)")
                case "naiwa-faces":
                    // 奶蛙头像的三种样子 + 形象主题 / 主题色选择器，深浅各一张
                    let saved = prefs.skin
                    prefs.skin = "naiwa"
                    for dark in [true, false] {
                        let view = VStack(alignment: .leading, spacing: 18) {
                            HStack(spacing: 18) {
                                NaiwaArt(size: 120, pose: .calm)
                                NaiwaArt(size: 120, pose: .laugh)
                                NaiwaArt(size: 120, pose: .angry)
                            }
                            HStack(spacing: 14) {
                                NaiwaArt(size: 26, pose: .calm)
                                NaiwaArt(size: 26, pose: .laugh)
                                NaiwaArt(size: 26, pose: .angry)
                                SkinAvatar(skin: .dafeiyu, size: 26)
                                Text(verbatim: ThemeSkin.current.appName).font(.uiTitle3).foregroundStyle(Theme.ink)
                            }
                            SkinPicker(selection: .constant(.naiwa))
                            AccentSwatches(skin: .naiwa, selection: .constant(.naiYellow))
                            HStack(spacing: 10) {
                                Text(verbatim: "Aa 文字").foregroundStyle(Theme.ink)
                                Text(verbatim: "次要").foregroundStyle(Theme.ink2)
                                Text(verbatim: "说明").foregroundStyle(Theme.ink3)
                                Button("智能清理") {}.buttonStyle(StudioButtonStyle(kind: .primary))
                                Button("取消") {}.buttonStyle(StudioButtonStyle(kind: .secondary))
                            }
                        }
                        .padding(24)
                        .background(Theme.page)
                        .momentsAppearance(dark ? .dark : .light)
                        await shot(dark ? "naiwa-faces" : "naiwa-faces-light", view: view, size: NSSize(width: 520, height: 400), dark: dark)
                    }
                    prefs.skin = saved
                case "naijie":
                    // 奶节氛围背景：开着动画放 2.5 秒，再把图层树当前那一帧（presentation）画出来，能看到奶泡和暗处的眼睛
                    let saved = prefs.skin
                    prefs.skin = "naiwa"
                    for dark in [true, false] {
                        let v = NaijieView(frame: NSRect(x: 0, y: 0, width: 380, height: 640))
                        let glows = resolvedColors(ThemeSkin.naiwa.glows, dark: dark)
                        let foam = resolvedColors([Theme.dyn(NaiwaPalette.belly, NaiwaPalette.orange)], dark: dark)[0]
                        let page = resolvedColors([Theme.page], dark: dark)[0]
                        window.setContentSize(NSSize(width: 380, height: 640))
                        window.contentView = v
                        window.orderFrontRegardless()
                        v.configure(.init(glows: glows, foam: foam, dark: dark, animated: true))
                        v.layout()
                        await wait(2.5)
                        guard let ctx = CGContext(data: nil, width: 760, height: 1280, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
                        ctx.setFillColor(page)
                        ctx.fill(CGRect(x: 0, y: 0, width: 760, height: 1280))
                        ctx.scaleBy(x: 2, y: 2)
                        (v.layer?.presentation() ?? v.layer)?.render(in: ctx)
                        if let img = ctx.makeImage(),
                           let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                            try? png.write(to: URL(fileURLWithPath: Paths.join(outDir, dark ? "naijie.png" : "naijie-light.png")))
                            log("saved \(dark ? "naijie" : "naijie-light").png")
                        }
                    }
                    prefs.skin = saved
                case _ where page.hasPrefix("launcher"):
                    // 启动器：launcher-bench 量主线程耗时；其余截图页只搜系统应用和内置命令（见 LauncherSelfTest.swift）
                    await launcher.debugPage(page, outDir: outDir, log: log)
                case "tasks-editor":
                    // 编辑框（sheet 在屏幕外的窗口里出不来：直接渲染框本身），深浅各一张；再加一张新建的
                    guard let t = taskBoard.board.tasks.first(where: { $0.checklist.count > 1 && !$0.log.isEmpty }) else { continue }
                    for dark in [true, false] {
                        let view = TaskEditorSheet(state: TaskEditorState(original: t, draft: t))
                            .environment(self)
                            .background(GlassBackdrop(dim: 0.55, glows: false))
                            .momentsAppearance(dark ? .dark : .light)
                        await shot(dark ? "tasks-editor" : "tasks-editor-light", view: view, size: NSSize(width: 600, height: 760), dark: dark)
                    }
                    var fresh = TaskItem(id: "n3w7k", title: "", now: Date(), source: .app)
                    fresh.status = .todo
                    await shot("tasks-editor-new", view: TaskEditorSheet(state: TaskEditorState(original: nil, draft: fresh))
                        .environment(self).background(GlassBackdrop(dim: 0.55, glows: false)).momentsAppearance(.dark),
                               size: NSSize(width: 600, height: 620))
                case "tasks-handoff":
                    // “交给 AI…”的框（编的仓库和工具路径，不跑 git、不开终端）；深色带“还没接入 MCP”的提示，浅色不带
                    guard let t = taskBoard.board.task("k3f9a") else { continue }
                    var task = t
                    task.agent = nil
                    task.title = "Fix the login timeout redirect"
                    task.project = "demo-app"
                    let code = Paths.join(Paths.home, "code")
                    let sampleRepos = ["demo-app", "notes-api", "design-tokens"].map { name -> RepoInfo in
                        var r = RepoInfo(name: name, path: Paths.join(code, name))
                        r.branch = "main"
                        return r
                    }
                    for dark in [true, false] {
                        let h = AgentHandoffModel(task: task, repos: sampleRepos, worktreeRoot: Paths.join(Paths.home, "worktrees"))
                        h.loaded(agents: [.claude: "/usr/local/bin/claude", .codex: "/usr/local/bin/codex"], mcpReady: dark ? [] : [.claude, .codex])
                        h.loaded(defaultBase: "origin/main", for: Paths.join(code, "demo-app"))
                        h.loaded(tmux: dark)   // 深色：装了 tmux，多一行“在哪运行”
                        let view = AgentHandoffSheet(handoff: h).environment(self)
                            .background(GlassBackdrop(dim: 0.55, glows: false))
                            .momentsAppearance(dark ? .dark : .light)
                        await shot(dark ? "tasks-handoff" : "tasks-handoff-light", view: view, size: NSSize(width: 600, height: 700), dark: dark)
                    }
                case "terminals-sample":
                    // 终端页：编的终端和画面（不跑 tmux，不显示任何真的终端内容）
                    terminals.loadSample()
                    section = .terminals
                    await shot("terminals-sample", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("terminals-sample-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                    await shot("terminals-sample-narrow", view: RootView().environment(self), size: NSSize(width: 1080, height: 680))
                    if let ws = terminals.projects.first?.workspaces.last {
                        terminals.filter = .workspace(ws.path)
                        await shot("terminals-sample-workspace", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                        terminals.filter = .all
                    }
                    terminals.focused = "%2"
                    await shot("terminals-sample-focus", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("terminals-sample-focus-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                    terminals.focused = "%3"
                    await shot("terminals-sample-focus-narrow", view: RootView().environment(self), size: NSSize(width: 1080, height: 680))
                    // 收起终端列表、再收起侧边栏：大画面占满；换个字号；带历史的那个有滚动条
                    terminals.focused = "%2"
                    prefs.terminalsListHidden = true
                    await shot("terminals-sample-listhidden", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    prefs.sidebarHidden = true
                    await shot("terminals-sample-fullwidth", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    terminals.focused = "%1"
                    prefs.terminalFontSize = 17
                    await shot("terminals-sample-font17", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    // 选字：双击点在词最后一个字的右半边、双击后往回拖、三击后往上拖、双击一行字后面的空白
                    @MainActor func canvasIn(_ v: NSView?) -> TerminalCanvas? {
                        guard let v else { return nil }
                        if let c = v as? TerminalCanvas { return c }
                        for sub in v.subviews { if let c = canvasIn(sub) { return c } }
                        return nil
                    }
                    if let canvas = canvasIn(window.contentView) {
                        let h = canvas.debugHistoryRows
                        let word = canvas.debugClick(row: h + 6, col: 10, clicks: 2, rightHalf: true) ?? "nil"
                        let back = canvas.debugClick(row: h + 6, col: 14, clicks: 2, dragTo: (h + 6, 9)) ?? "nil"
                        let lines = canvas.debugClick(row: h + 6, col: 3, clicks: 3, dragTo: (h + 5, 3)) ?? "nil"
                        let blank = canvas.debugClick(row: h + 7, col: 40, clicks: 2) ?? "nil"
                        log("terminals-sample: select word=[\(word)] back=[\(back)] lines=[\(lines.replacingOccurrences(of: "\n", with: " | "))] blank=[\(blank)]")
                        canvas.clearSelection(nil)
                    } else {
                        log("terminals-sample: no canvas")
                    }
                    prefs.terminalFontSize = 13
                    prefs.sidebarHidden = false
                    prefs.terminalsListHidden = false
                    // 设置 › 开发 里的“终端页”那一块（只截这一块，不读别的配置）
                    for dark in [true, false] {
                        let view = Form { TerminalPageSettings() }.formStyle(.grouped).toggleStyle(InkToggleStyle(fill: true)).scrollDisabled(true)
                            .environment(self).background(Theme.page).momentsAppearance(dark ? .dark : .light)
                        await shot(dark ? "terminals-sample-settings" : "terminals-sample-settings-light", view: view,
                                   size: NSSize(width: 760, height: 560), dark: dark)
                    }
                    terminals.focused = nil
                    terminals.debugMissing()
                    await shot("terminals-missing", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("terminals-missing-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                case "terminals-live":
                    // 端到端：真的 tmux，但在一次性的 socket 上（socket、配置、主目录都在 /tmp 下面的临时目录里，跑完关掉、删掉），
                    // 不碰正式的 dafeiyu 服务器和你自己的 tmux。窗格里只跑编的命令（printf），不显示任何真的终端内容。
                    // 只在 DFY_TERMINALS_LIVE=1 时跑
                    guard ProcessInfo.processInfo.environment["DFY_TERMINALS_LIVE"] == "1" else { log("terminals-live: set DFY_TERMINALS_LIVE=1"); continue }
                    guard let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"].first(where: FileManager.default.isExecutableFile) else {
                        log("terminals-live: no tmux"); continue
                    }
                    let tag = UUID().uuidString.prefix(8)
                    let dir = "/private/tmp/dfy-render-\(tag)"
                    try? FileManager.default.createDirectory(atPath: Paths.join(dir, "home/demo-app"), withIntermediateDirectories: true)
                    try? FileManager.default.createDirectory(atPath: Paths.join(dir, "home/scratch"), withIntermediateDirectories: true)
                    let conf = (try? Tmux.writeConfig(to: Paths.join(dir, "tmux.conf"))) ?? ""
                    let env = ["PATH": "/usr/bin:/bin", "HOME": Paths.join(dir, "home"), "SHELL": "/bin/sh", "TMUX_TMPDIR": dir,
                               "LANG": "en_US.UTF-8", "ENV": "", "HISTFILE": "/dev/null", "PS1": "$ "]
                    let server = TmuxServer(tmux: tmux, socketName: "dfy-render-\(tag)", configFile: conf, environment: env)
                    defer {
                        server.killServer()
                        try? FileManager.default.removeItem(atPath: dir)
                    }
                    func cpuSeconds() -> Double {
                        var u = Darwin.rusage()
                        getrusage(RUSAGE_SELF, &u)
                        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
                    }
                    do {
                        // 不是登录 shell：不读 /etc/profile（那里的提示符会带上主机名和用户名），提示符就是 PS1 的“$ ”
                        let a = try server.newSession(name: "dfy-demo-app", directory: Paths.join(dir, "home/demo-app"), width: 100, height: 28, command: ["/bin/sh"])
                        try server.setSessionOption("dfy-demo-app", "@dfy_dir", Paths.join(dir, "home/demo-app"))
                        let b = try server.newWindow(session: "dfy-demo-app", directory: Paths.join(dir, "home/demo-app"),
                                                     command: ["/bin/sh", "-c", "printf '\\033[1;32m✓\\033[0m build ok\\n\\033[33mwarning\\033[0m: 2 unused imports\\n'; exec /bin/sh"])
                        let c = try server.newSession(name: "dfy-scratch", directory: Paths.join(dir, "home/scratch"), width: 100, height: 28, command: ["/bin/sh"])
                        try server.setSessionOption("dfy-scratch", "@dfy_dir", Paths.join(dir, "home/scratch"))
                        try server.sendLine("printf '\\033[38;2;122;162;247mtruecolor\\033[0m \\033[7minverse\\033[0m \\033[38;5;208m256\\033[0m\\n'", to: a)
                        try server.sendLine("echo scratch pane", to: c)
                        _ = b
                        terminals.debugOffscreenWindow = true
                        terminals.debugUse(server, socketPath: server.socketPath())
                        section = .terminals
                        await wait(1)
                        log("terminals-live: panes=\(terminals.panes.count) groups=\(terminals.projects.map(\.name))")
                        // 先放好页面再等画面（每次截图都会重建页面）
                        window.appearance = NSAppearance(named: .darkAqua)
                        prefs.appearance = "dark"
                        window.setContentSize(NSSize(width: 1240, height: 900))
                        window.contentView = NSHostingView(rootView: RootView().environment(self).frame(width: 1240, height: 900))
                        window.orderFrontRegardless()
                        await wait(1.5)
                        log("terminals-live: control clients=\(terminals.debugClientCount) screens=\(terminals.panes.filter { terminals.box($0.paneID).screen != nil }.count)/\(terminals.panes.count)")
                        // 延迟：送一行字到“看到它出现在画面上”
                        var latencies: [Int] = []
                        for i in 0..<5 {
                            let marker = "marker-\(i)-\(tag)"
                            let t0 = Date()
                            try server.sendLine("echo \(marker)", to: c)
                            for _ in 0..<200 where !(terminals.box(c).screen?.text.contains(marker + "\n") ?? false) && !(terminals.box(c).screen?.lines.contains { $0.text.hasPrefix(marker) } ?? false) {
                                await wait(0.005)
                            }
                            latencies.append(Int(Date().timeIntervalSince(t0) * 1000))
                        }
                        log("terminals-live: send→screen latency ms \(latencies)")
                        // 空闲时的 CPU（整个调试 App，页面开着、终端没有输出）
                        let cpu0 = cpuSeconds(), w0 = Date()
                        await wait(5)
                        log(String(format: "terminals-live: idle CPU with page visible %.2f%%", (cpuSeconds() - cpu0) / Date().timeIntervalSince(w0) * 100))
                        if let host = window.contentView, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                            host.cacheDisplay(in: host.bounds, to: rep)
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: Paths.join(outDir, "terminals-live.png")))
                            log("saved terminals-live.png")
                        }
                        // 点开一个：大画面的大小跟着页面走（tmux 的窗口改成放得下的列数、行数）
                        terminals.focused = a
                        await wait(1.2)
                        @MainActor func findCanvas(_ v: NSView?) -> TerminalCanvas? {
                            guard let v else { return nil }
                            if let c = v as? TerminalCanvas { return c }
                            for sub in v.subviews { if let c = findCanvas(sub) { return c } }
                            return nil
                        }
                        let canvas = findCanvas(window.contentView)
                        let sized = terminals.box(a).screen
                        log("terminals-live: canvas=\(canvas != nil) firstResponder=\(window.firstResponder === canvas) pane size \(sized?.width ?? 0)x\(sized?.height ?? 0) (was 100x28)")
                        // 打字：字走输入法那条路（insertText），回车直接送
                        canvas?.insertText("echo typed-from-app 中文", replacementRange: NSRange(location: NSNotFound, length: 0))
                        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                    isARepeat: false, keyCode: 36) {
                            canvas?.keyDown(with: e)
                        }
                        await wait(0.8)
                        log("terminals-live: typed line visible=\(terminals.box(a).screen?.lines.contains { $0.text.hasPrefix("typed-from-app 中文") } == true)")
                        var focusedLatencies: [Int] = []
                        for i in 0..<5 {
                            let marker = "focus-\(i)-\(tag)"
                            let t0 = Date()
                            try server.sendLine("echo \(marker)", to: a)
                            for _ in 0..<200 where !(terminals.box(a).screen?.lines.contains { $0.text.hasPrefix(marker) } ?? false) { await wait(0.005) }
                            focusedLatencies.append(Int(Date().timeIntervalSince(t0) * 1000))
                        }
                        log("terminals-live: focused pane send→screen latency ms \(focusedLatencies)")
                        // 打字的延迟：按键 → 控制模式送进去 → 回显出现在画面上
                        var typingLatencies: [Int] = []
                        for ch in "abcde" {
                            let t0 = Date()
                            canvas?.insertText(String(ch), replacementRange: NSRange(location: NSNotFound, length: 0))
                            for _ in 0..<200 where !(terminals.box(a).screen?.lines.contains { $0.text.contains("$ " + "abcde".prefix(while: { $0 != ch }) + String(ch)) } ?? false) {
                                await wait(0.002)
                            }
                            typingLatencies.append(Int(Date().timeIntervalSince(t0) * 1000))
                        }
                        canvas?.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: window.windowNumber,
                                                               context: nil, characters: "\u{15}", charactersIgnoringModifiers: "u", isARepeat: false, keyCode: 32)!)
                        log("terminals-live: keystroke→echo latency ms \(typingLatencies)")
                        // 粘贴两行：两条命令都执行
                        terminals.paste("echo pasted-1\necho pasted-2\n", to: a)
                        await wait(0.8)
                        let pasted = terminals.box(a).screen?.lines.map(\.text) ?? []
                        log("terminals-live: paste ran both=\(pasted.contains { $0.hasPrefix("pasted-1") } && pasted.contains { $0.hasPrefix("pasted-2") })")
                        @MainActor func save(_ name: String) {
                            guard let host = window.contentView, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                            host.cacheDisplay(in: host.bounds, to: rep)
                            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: Paths.join(outDir, name + ".png")))
                            log("saved \(name).png")
                        }
                        save("terminals-live-focus")
                        // 历史：往上翻时按块去读
                        for i in 0..<300 { try server.sendLine("echo row-\(i)", to: a) }
                        await wait(1.2)
                        let h = terminals.box(a).screen?.historySize ?? 0
                        let firstRow: String = await withCheckedContinuation { cont in
                            terminals.fetchHistory(pane: a, start: -h, end: -h + 4) { chunk in
                                cont.resume(returning: "rows from \(chunk?.firstRow ?? -1): \(chunk?.lines.map(\.text).joined(separator: " | ") ?? "nil")")
                            }
                        }
                        log("terminals-live: history size=\(h) \(firstRow)")
                        if let canvas, let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 2400, wheel2: 0, wheel3: 0),
                           let e = NSEvent(cgEvent: cg) {
                            canvas.scrollWheel(with: e)
                        }
                        await wait(0.8)
                        save("terminals-live-scrolled")
                        // 在 iTerm 里接上：只看生成的命令，不真的开窗口
                        var opened: String?
                        terminals.commandFileOpener = { opened = $0 }
                        if let p = terminals.focusedPane { terminals.attachInTerminal(p) }
                        log("terminals-live: attach script \(opened.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?.split(separator: "\n").last ?? "-")")
                        if let opened { try? FileManager.default.removeItem(atPath: opened) }
                        terminals.commandFileOpener = nil
                        // 换到别的页：客户端全部断开，CPU 回到空闲
                        section = .settings
                        window.contentView = NSHostingView(rootView: RootView().environment(self).frame(width: 1240, height: 900))
                        await wait(1.5)
                        log("terminals-live: after leaving page control clients=\(terminals.debugClientCount)")
                        let cpu1 = cpuSeconds(), w1 = Date()
                        await wait(5)
                        log(String(format: "terminals-live: idle CPU on another page %.2f%%", (cpuSeconds() - cpu1) / Date().timeIntervalSince(w1) * 100))
                        section = .terminals
                        window.contentView = NSHostingView(rootView: RootView().environment(self).frame(width: 1240, height: 900))
                        await wait(1)
                        terminals.focused = nil
                        await wait(0.5)
                        // 关掉一个
                        if let p = terminals.panes.first(where: { $0.paneID == b }) { terminals.close(p) }
                        await wait(1)
                        log("terminals-live: after close panes=\(terminals.panes.count)")
                        window.contentView = nil
                    } catch {
                        log("terminals-live failed: \(error)")
                    }
                case "repos-sample":
                    // 项目页的 worktree：示例仓库，demo-app 展开着（编的数据，不跑 git）
                    repos.loadSample()
                    section = .repos
                    await shot("repos-sample", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("repos-sample-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                    await shot("repos-sample-narrow", view: RootView().environment(self), size: NSSize(width: 1080, height: 680))
                case "repos-cleanup":
                    // “清理 worktree…”的预览和结果（直接渲染框本身）
                    repos.loadSample()
                    let demo = Paths.join(Paths.home, "code/demo-app")
                    let plan = Worktrees.cleanupPlan([ReposModel.sampleWorktrees(repo: demo, now: Date())])
                    for dark in [true, false] {
                        let c = WorktreeCleanupModel(repos: [demo], scopeName: nil)
                        c.ready(plan, failedRepos: [])
                        let view = WorktreeCleanupSheet(cleanup: c).environment(self)
                            .background(GlassBackdrop(dim: 0.55, glows: false))
                            .momentsAppearance(dark ? .dark : .light)
                        await shot(dark ? "repos-cleanup" : "repos-cleanup-light", view: view, size: NSSize(width: 660, height: 560), dark: dark)
                    }
                    let done = WorktreeCleanupModel(repos: [demo], scopeName: nil)
                    done.ready(plan, failedRepos: [])
                    done.begin(total: 2)
                    for w in plan.remove {
                        var r = WorktreeRemoval(path: w.path, repo: w.repo, branch: w.branch)
                        r.branchDeleted = true
                        r.freedBytes = w.reclaimableBytes ?? 0
                        done.removed.append(r)
                    }
                    done.finish()
                    await shot("repos-cleanup-done", view: WorktreeCleanupSheet(cleanup: done).environment(self)
                        .background(GlassBackdrop(dim: 0.55, glows: false)).momentsAppearance(.dark),
                               size: NSSize(width: 660, height: 560))
                case "tasks-live":
                    // 端到端：别的进程（MCP、命令行）改了任务文件，看板跟着变；App 里改的写进文件。
                    // 只在 DAFEIYU_TASKS_FILE 指向临时目录时跑，不碰本机真的任务
                    guard let p = ProcessInfo.processInfo.environment["DAFEIYU_TASKS_FILE"],
                          p.hasPrefix("/tmp/") || p.hasPrefix(NSTemporaryDirectory()) else {
                        log("tasks-live: set DAFEIYU_TASKS_FILE to a file under /tmp first")
                        continue
                    }
                    taskBoard.start()
                    await wait(0.5)
                    let other = TaskStore(path: p)
                    _ = try? other.mutate { $0.insert(TaskItem(id: "live1", title: "Written by another process", now: Date(), source: .mcp), now: Date()) }
                    for _ in 0..<40 where taskBoard.board.task("live1") == nil { await wait(0.1) }
                    log("tasks-live: folder watcher " + (taskBoard.board.task("live1") != nil ? "ok" : "FAILED"))
                    taskBoard.setStatus("live1", .doing)
                    for _ in 0..<40 where other.load().board.task("live1")?.status != .doing { await wait(0.1) }
                    log("tasks-live: app write " + (other.load().board.task("live1")?.status == .doing ? "ok" : "FAILED"))
                    _ = try? other.mutate { b in try b.logProgress(try b.resolve("live1"), note: "Logged from MCP", now: Date(), source: .mcp) }
                    for _ in 0..<40 where taskBoard.board.task("live1")?.lastNote == nil { await wait(0.1) }
                    log("tasks-live: progress note " + (taskBoard.board.task("live1")?.lastNote != nil ? "ok" : "FAILED"))
                    section = .tasks
                    await shot("tasks-live", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                case "tasks-empty":
                    section = .tasks
                    await shot("tasks-empty", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("tasks-empty-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                case "tasks-narrow":
                    // 主窗口最小的宽度（1080）
                    section = .tasks
                    await shot("tasks-narrow", view: RootView().environment(self), size: NSSize(width: 1080, height: 680))
                case "mouse-enabled":
                    section = .mouse
                    mouse.debugPreview(enabled: true)
                    await shot("mouse-enabled", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    mouse.debugPreview(enabled: false)
                case "systemInfo-sample":
                    systemInfo.loadSample()
                    section = .systemInfo
                    await shot("systemInfo-sample", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("systemInfo-sample-middle", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), scrollTo: 0.5)
                    await shot("systemInfo-sample-bottom", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), scrollTo: 1)
                    await shot("systemInfo-sample-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                    await shot("systemInfo-sample-narrow", view: RootView().environment(self), size: NSSize(width: 1000, height: 700))
                case "notes-sample":
                    notes.loadSample()
                    section = .notes
                    await shot("notes-sample", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("notes-sample-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                    notes.selection = "books"
                    await wait(0.3)
                    await shot("notes-sample-table", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    notes.activeView["books"] = "v2"
                    await wait(0.3)
                    await shot("notes-sample-board", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    notes.selection = "r1"
                    await wait(0.3)
                    await shot("notes-sample-row", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                case "notes-db-sample":
                    // 数据库的各种视图（示例数据，只在内存里）：表格（底部的计算）、分组的表格、看板、列表、画廊、日历、
                    // 公式编辑框、作者（关联 + 汇总）、行页面。画廊的封面是在临时文件夹里现画的几张图，截完删掉
                    notes.loadSample()
                    section = .notes
                    let dir = NSTemporaryDirectory() + "dfy-render-covers-" + UUID().uuidString
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    let covers: [(String, NSColor, NSColor)] = [("r1", .systemTeal, .systemIndigo), ("r4", .systemOrange, .systemPurple),
                                                                ("r6", .systemIndigo, .black), ("r9", .systemPink, .systemYellow)]
                    for (row, from, to) in covers {
                        let path = Paths.join(dir, row + ".png")
                        guard Self.debugCover(from, to, path: path) else { continue }
                        notes.sampleAddImage(row, path: path)
                        NoteThumbnails.shared.preload(path)
                    }
                    let size = NSSize(width: 1600, height: 900)
                    notes.selection = "books"
                    for (view, name) in [("v1", "table"), ("v3", "grouped"), ("v2", "board"), ("v4", "list"), ("v5", "gallery"), ("v6", "calendar")] {
                        notes.activeView["books"] = view
                        await wait(0.3)
                        await shot("notes-db-" + name, view: RootView().environment(self), size: size)
                    }
                    await shot("notes-db-calendar-light", view: RootView().environment(self), size: size, dark: false)
                    await shot("notes-db-calendar-narrow", view: RootView().environment(self), size: NSSize(width: 1080, height: 700))
                    notes.activeView["books"] = "v5"
                    await wait(0.3)
                    await shot("notes-db-gallery-light", view: RootView().environment(self), size: size, dark: false)
                    notes.activeView["books"] = "v1"
                    await wait(0.3)
                    await shot("notes-db-table-narrow", view: RootView().environment(self), size: NSSize(width: 1080, height: 700))
                    // 弹出框截不到（是另一个窗口）：公式编辑框单独画
                    if let fx = notes.schema(of: "books").first(where: { $0.type == .formula }) {
                        let editor = FormulaEditor(dbID: "books", prop: fx).environment(self)
                            .frame(maxHeight: .infinity, alignment: .top).background(Theme.page)
                        await shot("notes-db-formula", view: editor, size: NSSize(width: 440, height: 500))
                    }
                    notes.selection = "authors"
                    await wait(0.3)
                    await shot("notes-db-authors", view: RootView().environment(self), size: size)
                    notes.selection = "r1"
                    await wait(0.3)
                    await shot("notes-db-row", view: RootView().environment(self), size: size)
                    try? FileManager.default.removeItem(atPath: dir)
                case "notes-editor-sample":
                    // 编辑器后加的：目录、块的颜色、高亮、折叠标题、表格、提到页面、附件、页面最下面的反向链接、整块选中、选页面的框
                    notes.loadSample()
                    section = .notes
                    notes.selection = "editor"
                    let size = NSSize(width: 1240, height: 900)
                    await shot("notes-editor-sample", view: RootView().environment(self), size: size)
                    await shot("notes-editor-sample-light", view: RootView().environment(self), size: size, dark: false)
                    await shot("notes-editor-sample-bottom", view: RootView().environment(self), size: size, scrollTo: 1)
                    // 整块选中第 2～4 块（直接设，不抢焦点）
                    if let blocks = notes.editing?.blocks, blocks.count > 4 {
                        notes.selectionAnchor = blocks[2].id
                        notes.selectionHead = blocks[4].id
                        notes.refreshSelection()
                    }
                    await shot("notes-editor-sample-selected", view: RootView().environment(self), size: size)
                    notes.clearBlockSelection()
                    // 选页面的框：在一块空正文里打了 [[zh
                    if let last = notes.editing?.blocks.last?.id {
                        let id = notes.insertBlock(after: last, text: "[[zh", undoable: false)
                        notes.focusRequest = nil
                        notes.mention = NotesModel.MentionState(block: id, anchor: 0, trigger: 2, query: "zh", caret: CGPoint(x: 0, y: 24))
                    }
                    await shot("notes-editor-mention", view: RootView().environment(self), size: size, scrollTo: 1)
                    notes.mention = nil
                    // 被提到的页面：最下面的反向链接
                    notes.selection = "meeting"
                    await shot("notes-editor-backlinks", view: RootView().environment(self), size: size)
                case "notes-bench":
                    notes.loadSample()
                    section = .notes
                    await NotesSelfTest.bench(notes, app: self, window: window, log: log)
                case "notes-selftest":
                    // 编辑器的块操作按顺序走一遍，逐条核对（示例数据模式：只在内存里改，不读写磁盘）
                    notes.loadSample()
                    section = .notes
                    NotesSelfTest.run(notes)
                case "notes-pages-sample":
                    // 封面、最近、空页面的模板推荐、套用模板、全宽、没选页面时（示例数据：只在内存里）
                    notes.loadSample()
                    section = .notes
                    notes.setCover("home", "gradient:1")
                    await wait(0.3)
                    await shot("notes-pages-cover", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("notes-pages-cover-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                    notes.newPage()
                    await wait(0.3)
                    await shot("notes-pages-blank", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    if let meeting = NoteTemplates.builtIn().first {
                        notes.newPage(from: meeting)
                        await wait(0.3)
                        await shot("notes-pages-template", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    }
                    if let board = NoteTemplates.builtIn().first(where: { $0.kind == .database }) {
                        notes.newPage(from: board)
                        await wait(0.3)
                        await shot("notes-pages-template-db", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    }
                    notes.updateMeta("travel") { $0.fullWidth = true; $0.cover = "color:green" }
                    notes.selection = "travel"
                    await wait(0.3)
                    await shot("notes-pages-fullwidth", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    notes.selection = nil
                    await wait(0.3)
                    await shot("notes-pages-empty", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                case "console-sample":
                    tasks.loadSample()
                    let console = TaskConsoleView().environment(self).background(Theme.page)
                    await shot("console-sample", view: console, size: NSSize(width: 640, height: 760))
                    await shot("console-sample-light", view: console, size: NSSize(width: 640, height: 760), dark: false)
                case "scanning-sample":
                    // 扫描中的样子（标题旁边的已用时间）
                    let view = ScanningView(title: L("正在扫描…"), detail: "~/Library/Caches", fraction: 0.42, bigNumber: "3.2 GB", onCancel: {})
                        .background(Theme.page)
                    await shot("scanning-sample", view: view, size: NSSize(width: 900, height: 600))
                    await wait(2.2)
                    await shot("scanning-sample-later", view: view, size: NSSize(width: 900, height: 600))
                case "largeFiles-sample":
                    // 临时文件夹里放几个编出来的大文件，扫出来以后马上删掉（列表里只是名字和大小）
                    let dir = NSTemporaryDirectory() + "dfy-render-largefiles-" + UUID().uuidString
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    for (name, mb) in [("家庭录像 2025.mov", 9), ("Xcode_27.xip", 7), ("设计稿 最终版.psd", 5), ("播客原始音轨.wav", 4),
                                       ("安装包备份.dmg", 3), ("旧项目.zip", 2)] {  // l10n:keep 示例文件名
                        FileManager.default.createFile(atPath: Paths.join(dir, name), contents: Data(repeating: 7, count: mb * 1_000_000))
                    }
                    let rows = await Task.detached { LargeFileFinder.find(roots: [dir], minSize: 1_000_000, cancel: CancelToken()) }.value
                    try? FileManager.default.removeItem(atPath: dir)
                    largeFiles.files = rows
                    largeFiles.checked = Set(rows.prefix(2).map(\.id))
                    largeFiles.phase = .ready
                    section = .largeFiles
                    await shot("largeFiles-sample", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("largeFiles-sample-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                case "startup-sample":
                    startup.loadSample()
                    section = .startup
                    await shot("startup-sample", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("startup-sample-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                    await shot("startup-sample-narrow", view: RootView().environment(self), size: NSSize(width: 1000, height: 700))
                case "monitor-tall":
                    // 整页一次画完（不滚动），看得到最下面的进程表
                    section = .monitor
                    monitor.beginDetail()
                    for _ in 0..<3 { monitor.tick(); await wait(0.7) }
                    await shot("monitor-tall", view: RootView().environment(self), size: NSSize(width: 1240, height: 2400))
                    await shot("monitor-tall-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 2400), dark: false)
                    monitor.endDetail()
                case "controls-sample":
                    controls.loadSample()
                    section = .controls
                    await shot("controls-sample", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    await shot("controls-sample-bottom", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), scrollTo: 1)
                    await shot("controls-sample-light", view: RootView().environment(self), size: NSSize(width: 1240, height: 900), dark: false)
                    await shot("controls-sample-narrow", view: RootView().environment(self), size: NSSize(width: 1000, height: 700))
                    controls.stopAwake()
                case "agents-sample":
                    // 智能体状态提醒和编程智能体：全是示例数据（不读事件文件、不碰 Claude Code / Codex 的配置、不跑任何命令）
                    agentSessions.loadSample()
                    devEnv.loadCodingAgentsSample()
                    for dark in [true, false] {
                        let suffix = dark ? "" : "-light"
                        @MainActor func panel(_ v: some View, width: CGFloat) -> some View {
                            v.padding(24).frame(width: width, alignment: .topLeading).background(Theme.page).environment(self)
                                .momentsAppearance(dark ? .dark : .light)
                        }
                        await shot("agents-section" + suffix, view: panel(AgentSessionsSection(), width: 980), size: NSSize(width: 980, height: 470), dark: dark)
                        await shot("agents-setup" + suffix, view: panel(AgentHooksSetupCard(), width: 980), size: NSSize(width: 980, height: 230), dark: dark)
                        await shot("agents-card" + suffix, view: panel(AgentSessionsCard {}, width: 380), size: NSSize(width: 380, height: 300), dark: dark)
                        await shot("agents-clis" + suffix, view: panel(CodingAgentsCard(), width: 980), size: NSSize(width: 980, height: 420), dark: dark)
                        await shot("agents-hooks-form" + suffix, view: Form { AgentHooksSection() }.formStyle(.grouped).environment(self)
                                    .momentsAppearance(dark ? .dark : .light).background(Theme.page), size: NSSize(width: 820, height: 420), dark: dark)
                    }
                    // 菜单栏：有两个会话在等你时最前面多一列（单色 / 彩色，浅色和深色菜单栏）
                    let columns = [agentSessions.menuBarColumn ?? MenuBarColumn(top: "?", bottom: "?"),
                                   MenuBarColumn(top: "↑ 12K/s", bottom: "↓ 3.4M/s", isNetwork: true),
                                   MenuBarColumn(top: L("内存"), bottom: "61%", fraction: 0.61, metric: .memory)]
                    let avatar = SkinMenuBarAvatar.image(ThemeSkin.current)
                    let bars = VStack(alignment: .leading, spacing: 0) {
                        ForEach([false, true], id: \.self) { dark in
                            VStack(alignment: .leading, spacing: 6) {
                                Image(nsImage: MenuBarLabelImage.make(columns, avatar: avatar, dark: dark))
                                    .foregroundStyle(dark ? Color.white : Color.black)
                                Image(nsImage: MenuBarLabelImage.make(columns, avatar: avatar, dark: dark, colored: true))
                            }
                            .padding(10).frame(width: 260, alignment: .leading)
                            .background(dark ? Color(white: 0.13) : Color(white: 0.92))
                        }
                    }
                    .scaleEffect(3, anchor: .topLeading)
                    .frame(width: 780, height: (22 * 2 + 6 + 20) * 2 * 3, alignment: .topLeading)
                    await shot("agents-menubar", view: bars, size: NSSize(width: 780, height: (22 * 2 + 6 + 20) * 2 * 3), dark: false)
                case "agents-live":
                    // 端到端检查：别的进程（这里直接用 AgentEventSpool）往事件文件里写 → App 盯着文件、更新会话表、菜单栏计数，
                    // 换文件（超过上限改名）也不丢。只在 DAFEIYU_AGENTS_DIR 指向 /tmp 下的文件夹时跑
                    let dir = AgentEventSpool.defaultDirectory
                    guard dir.hasPrefix("/tmp/") || dir.hasPrefix("/private/tmp/") else { log("agents-live: set DAFEIYU_AGENTS_DIR=/tmp/…"); continue }
                    var spool = AgentEventSpool(directory: dir)
                    spool.maxBytes = 2000
                    spool.append(AgentEvent(time: Date().timeIntervalSince1970 - 30, agent: .claude, session: "old", event: "PermissionRequest", cwd: "/tmp/x"))
                    agentSessions.start()
                    await wait(1)
                    log("agents-live backlog: \(agentSessions.sessions.map { "\($0.sessionID)=\($0.status.rawValue)" }) waiting=\(agentSessions.waitingCount)")
                    let now = Date().timeIntervalSince1970
                    spool.append(AgentEvent(time: now, agent: .codex, session: "live", event: "UserPromptSubmit", cwd: "/tmp/y"))
                    await wait(0.6)
                    log("agents-live after prompt: \(agentSessions.sessions.map { "\($0.sessionID)=\($0.status.rawValue)" })")
                    spool.append(AgentEvent(time: now + 1, agent: .codex, session: "live", event: "PermissionRequest", cwd: "/tmp/y"))
                    await wait(0.6)
                    log("agents-live after permission: waiting=\(agentSessions.waitingCount) column=\(agentSessions.menuBarColumn?.bottom ?? "-")")
                    for i in 0..<40 {
                        spool.append(AgentEvent(time: now + 2 + Double(i) * 0.01, agent: .claude, session: "burst\(i % 3)", event: i % 2 == 0 ? "PostToolUse" : "Stop", cwd: "/tmp/z"))
                    }
                    spool.append(AgentEvent(time: now + 3, agent: .codex, session: "live", event: "Stop", cwd: "/tmp/y", reply: "ok"))
                    await wait(1)
                    log("agents-live after rotation: \(agentSessions.sessions.map { "\($0.sessionID)=\($0.status.rawValue)" }) waiting=\(agentSessions.waitingCount) rotated=\(Paths.exists(spool.rotatedFile))")
                case "fans-manual":
                    // 风扇控制的手动模式：设置页（滚到中间）和菜单栏面板各一张
                    fanControl.loadSample(mode: .manual)
                    section = .settings
                    settingsTab = .fans
                    await shot(page, view: RootView().environment(self), size: NSSize(width: 1240, height: 900), scrollTo: 0.55)
                    monitor.beginDetail()
                    for _ in 0..<2 { monitor.tick(); await wait(0.8) }
                    let view = MonitorPopover().environment(self).background(Theme.page).momentsAppearance(.dark)
                    await shot(page + "-popover", view: view, size: NSSize(width: 380, height: NSHostingView(rootView: view).fittingSize.height), scrollTo: 0.6)
                case "fans-states":
                    // 风扇控制服务不能用时：临时签名的设置页、等待允许的设置页和菜单栏面板
                    section = .settings
                    settingsTab = .fans
                    for state in [FanServiceState.adHocBuild, .requiresApproval] {
                        fanControl.loadSample(service: state)
                        await shot("\(page)-\(state.rawValue)", view: RootView().environment(self), size: NSSize(width: 1240, height: 900))
                    }
                    monitor.beginDetail()
                    for _ in 0..<2 { monitor.tick(); await wait(0.8) }
                    let view = MonitorPopover().environment(self).background(Theme.page).momentsAppearance(.light)
                    await shot(page + "-popover", view: view, size: NSSize(width: 380, height: NSHostingView(rootView: view).fittingSize.height), dark: false, scrollTo: 0.6)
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
            LauncherStorage.removeDebugDirectory()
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

    /// 截图用的封面：渐变加几个半透明的圆（比画廊缩略图大，顺带看缩小解图对不对）
    static func debugCover(_ from: NSColor, _ to: NSColor, path: String) -> Bool {
        let w = 1600, h = 1000
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return false }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSGradient(starting: from, ending: to)?.draw(in: NSRect(x: 0, y: 0, width: w, height: h), angle: -35)
        for i in 0..<4 {
            let d = CGFloat(520 - i * 90)
            NSColor.white.withAlphaComponent(0.10 + CGFloat(i) * 0.04).setFill()
            NSBezierPath(ovalIn: NSRect(x: CGFloat(180 + i * 330), y: CGFloat(i % 2 == 0 ? 140 : 420), width: d, height: d)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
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
