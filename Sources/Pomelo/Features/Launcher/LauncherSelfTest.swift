#if DEBUG
import AppKit
import Carbon.HIToolbox
import PomeloCore
import SwiftUI

/// 调试：`Dafeiyu --args -PomeloLauncherSelfTest <输出目录>`
/// 只检查搜索、按键和界面，不执行任何操作、不抢键盘焦点（面板放在屏幕外、不设为 key window），结束后退出。
extension LauncherController {
    func runSelfTest(outDir: String) {
        Task { @MainActor in
            func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                 context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                 keyCode: UInt16(code))!
            }
            func log(_ s: String) { print("TEST " + s); fflush(stdout) }

            appIndex.refreshIfNeeded()
            for _ in 0..<80 where appIndex.apps.isEmpty { await wait(0.1) }
            log("apps indexed: \(appIndex.apps.count)")
            log("hotkey \(app.prefs.launcherHotKey?.display ?? "-") error: \(hotKeyError ?? "none")")
            HotKeyCenter.shared.unregister(id: 1)   // 测试实例不要占着快捷键

            for q in ["wx", "weixin", "微信", "saf", "vsc", "xtsz", "设置", "lock", "suoping", "qingli", "kongjian", "清空", "dark", "退出", "eject", "rednote", "小红书", "xhs", "activity", "huodong"] {
                mode = .root
                query = q
                let top = (sections.first?.items.prefix(3).map { "\($0.title)[\($0.accessory ?? "")]" } ?? []).joined(separator: " | ")
                log("query “\(q)” → \(top)")
            }

            // 键盘
            mode = .root
            query = ""
            let first = selectedID
            _ = handleKey(key(kVK_DownArrow))
            let second = selectedID
            _ = handleKey(key(kVK_UpArrow))
            log("↓ moves: \(first != second)  ↑ back: \(selectedID == first)")
            _ = handleKey(key(kVK_ANSI_N, .control))
            log("⌃N moves: \(selectedID == second)")
            query = "wx"
            _ = handleKey(key(kVK_Escape))
            log("esc clears query: \(query.isEmpty)")
            _ = handleKey(key(kVK_ANSI_K, .command))
            log("⌘K opens actions: \(showingActions) (\(selectedItem?.actions.count ?? 0) actions)")
            _ = handleKey(key(kVK_Escape))
            log("esc closes actions: \(!showingActions)")
            query = "清空废纸篓"
            if selectedItem?.id == "sys:empty-trash" {
                _ = handleKey(key(kVK_Return))
                log("empty trash asks first: \(confirming != nil) — \(confirming?.confirm.message ?? "")")
                _ = handleKey(key(kVK_Escape))
                log("esc cancels confirm: \(confirming == nil)")
            } else {
                log("empty trash not top result: \(selectedItem?.title ?? "nil")")
            }
            query = ""
            _ = handleKey(key(kVK_ANSI_K, .command))
            _ = handleKey(key(kVK_Escape))

            // 子页面
            handleKeyPush(.runningApps)
            log("running apps listed: \(flatItems.count)")
            _ = handleKey(key(kVK_Escape))
            log("esc returns to root: \(mode == .root)")

            // 文件搜索
            mode = .files
            query = "readme"
            for _ in 0..<60 where fileSearch.isSearching || fileSearch.results.isEmpty { await wait(0.1) }
            log("file search “readme”: \(fileSearch.results.count) results")
            mode = .root
            query = "readme"
            refresh()
            await wait(0.3)
            for _ in 0..<40 where fileSearch.isSearching { await wait(0.1) }
            await wait(0.3)
            log("root sections for “readme”: \(sections.map { "\($0.title)(\($0.items.count))" }.joined(separator: ", "))")

            // 截图（屏幕外渲染）
            let panel = makeTestPanel()
            await wait(0.3)
            log("panel frame \(Int(panel.frame.width))×\(Int(panel.frame.height)), content \(Int(panel.contentView?.bounds.height ?? 0))")
            @MainActor func shot(_ name: String) async {
                await wait(0.5)
                guard let view = panel.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { log("shot \(name) failed"); return }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: Paths.join(outDir, name + ".png")))
                    log("shot \(name).png")
                }
            }
            mode = .root
            query = ""
            refresh()
            selectFirst()
            await shot("launcher-root")
            query = "kongjian"
            await shot("launcher-search")
            query = ""
            move(2)
            showingActions = true
            actionIndex = 0
            await shot("launcher-actions")
            showingActions = false
            query = "清空废纸篓"
            if let a = selectedItem?.actions.first, let c = a.confirm {
                confirming = PendingConfirm(action: a, confirm: c, itemID: selectedID)
                await shot("launcher-confirm")
                confirming = nil
            }
            // 输入法组字：拼音还没上屏时占位文字必须藏起来，上屏后才开始搜索
            query = ""
            await wait(0.3)
            let editor = panel.searchEditor
            log("search field uses launcher editor: \(panel.firstResponder === editor)")
            editor.setMarkedText("ni hao", selectedRange: NSRange(location: 6, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            await wait(0.2)
            log("IME composing hides placeholder: \(isComposing) (query still empty: \(query.isEmpty))")
            await shot("launcher-ime")
            editor.insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0))
            await wait(0.2)
            log("IME commit → composing: \(isComposing), query: “\(query)”")
            query = ""
            clipboard.debugSetEntries(Self.sampleClips())
            mode = .clipboard
            query = ""
            refresh()
            selectFirst()
            await shot("launcher-clipboard")
            LauncherStorage.removeDebugDirectory()
            exit(0)
        }
    }

    private func handleKeyPush(_ m: LauncherMode) {
        mode = m
        query = ""
        refresh()
        selectFirst()
    }

    private func makeTestPanel() -> LauncherPanel {
        let p = buildPanel()
        p.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        p.orderFrontRegardless()
        return p
    }

    static func sampleClips() -> [ClipboardHistory.Entry] {
        let now = Date()
        return [
            .init(kind: .text, text: "git commit -m \"launcher: add clipboard history\"", date: now.addingTimeInterval(-40),
                  sourceBundleID: "com.apple.Terminal", sourceName: "终端"),
            .init(kind: .text, text: "func greet(_ name: String) -> String {\n    \"你好，\\(name)\"\n}", date: now.addingTimeInterval(-600),
                  sourceBundleID: "com.apple.dt.Xcode", sourceName: "Xcode"),
            .init(kind: .files, files: ["/Applications/Safari.app"], date: now.addingTimeInterval(-3600 * 3),
                  sourceBundleID: "com.apple.finder", sourceName: "访达"),
            .init(kind: .text, text: "https://anrans.github.io/dafeiyu-butler/", date: now.addingTimeInterval(-86_400 - 100),
                  sourceBundleID: "com.apple.Safari", sourceName: "Safari"),
        ]
    }
}

extension ClipboardHistory {
    /// 只在内存里替换（不写盘），给自检截图用
    func debugSetEntries(_ list: [Entry]) { setEntriesForTesting(list) }
}

// MARK: - 调试渲染里的启动器页面

extension LauncherController {
    /// scripts/render_preview.sh <目录> zh launcher-bench：量主线程上的耗时，只打印数字，不打印任何条目内容；
    /// launcher-pages：几张启动器截图（只搜系统应用和内置命令）
    func debugPage(_ page: String, outDir: String, log: (String) -> Void) async {
        switch page {
        case "launcher-bench":
            let saved = app.prefs.launcherSearchFiles
            await runBenchmark(log: log)
            app.prefs.launcherSearchFiles = saved
        case "launcher-pages":
            await renderDebugPages(outDir: outDir, log: log)
        default: log("unknown page \(page)")
        }
    }

    private func runBenchmark(log: (String) -> Void) async {
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func ms(_ body: () -> Void) -> Double {
            let t = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000
        }
        func stats(_ xs: [Double]) -> String {
            let s = xs.sorted()
            let mean = s.reduce(0, +) / Double(max(1, s.count))
            return String(format: "n=%d mean %.2f ms, median %.2f ms, p90 %.2f ms, max %.2f ms", s.count, mean,
                          s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.9))], s.last ?? 0)
        }
        appIndex.refreshIfNeeded()
        for _ in 0..<100 where appIndex.apps.isEmpty { await wait(0.1) }
        await wait(1)
        log("apps indexed: \(appIndex.apps.count)")

        // 1. 根页面每敲一个键（不搜文件，只看同步部分）
        app.prefs.launcherSearchFiles = false
        mode = .root
        query = "warm"
        query = ""
        let words = ["safari", "jisuanqi", "xitongshezhi", "wx", "lock", "terminal", "清空废纸篓"]
        var root: [Double] = []
        for _ in 0..<3 {
            for w in words {
                for i in 1...w.count {
                    let q = String(w.prefix(i))
                    root.append(ms { query = q })
                }
                query = ""
            }
        }
        log("root keystroke (file search off): \(stats(root))")

        // 2. 一个字符的查询（打开文件搜索时）
        app.prefs.launcherSearchFiles = true
        var one: [Double] = []
        for _ in 0..<3 {
            for c in "abcdefghijklmnopqrstuvwxyz" {
                query = ""
                one.append(ms { query = String(c) })
            }
        }
        query = ""
        fileSearch.cancel()
        app.prefs.launcherSearchFiles = false
        log("1-char keystroke (file search on): \(stats(one))")

        // 3. 剪贴板：300 条，其中 5 条各 100 KB
        let now = Date()
        var entries = Self.sampleClips()
        let big = String(repeating: "lorem ipsum dolor sit amet, 测试文字 ", count: 100_000 / 32)
        for i in 0..<5 { entries.append(.init(kind: .text, text: big + "\(i)", date: now.addingTimeInterval(-Double(i + 1) * 300))) }
        for i in 0..<291 { entries.append(.init(kind: .text, text: "short clipboard entry \(i) with some words", date: now.addingTimeInterval(-Double(i + 10) * 600))) }
        clipboard.debugSetEntries(entries)
        mode = .clipboard
        query = ""
        var clip: [Double] = []
        for _ in 0..<3 {
            for w in ["abc", "lorem", "xyz"] {
                for i in 1...w.count {
                    let q = String(w.prefix(i))
                    clip.append(ms { query = q })
                }
                query = ""
            }
        }
        log("clipboard keystroke (\(entries.count) entries, 5×100 KB): \(stats(clip))")
        let encode = ms { _ = try? JSONEncoder().encode(entries) }
        log(String(format: "encode clipboard history (%d entries): %.1f ms", entries.count, encode))
        mode = .root
        query = ""

        // 4. 第一次画 30 个应用图标（主线程只画占位，图标在后台画好后换上）
        let paths = Array(appIndex.apps.map(\.path).filter { $0.hasSuffix(".app") }.prefix(30))
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            ForEach(paths, id: \.self) { LauncherIconView(icon: .file($0), size: 22) }
        })
        let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 22, height: 22 * CGFloat(paths.count)),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        func draw() -> Double {
            ms {
                host.layoutSubtreeIfNeeded()
                if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds, to: rep) }
            }
        }
        log(String(format: "first draw of %d app icons (main thread): %.1f ms", paths.count, draw()))
        let started = DispatchTime.now().uptimeNanoseconds
        let px = Int(22 * (window.backingScaleFactor))
        let loads = paths.map { p in Task { await IconCache.shared.loadRowIcon(p, points: 22, pixels: px) } }
        for t in loads { _ = await t.value }
        log(String(format: "row icons ready in background: %.1f ms wall", Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000))
        log(String(format: "redraw with cached icons (main thread): %.1f ms", draw()))
        window.orderOut(nil)

        // 5. 打开启动器时读脚本文件夹（现在在后台读）
        var show: [Double] = []
        for _ in 0..<5 { show.append(ms { reloadDevItems() }) }
        log("reload scripts on show (main thread): \(stats(show))")

        // 6. 复制一张图片：主线程只读剪贴板数据；读尺寸、转 PNG、写文件、缩略图都在后台
        if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2880, pixelsHigh: 1800, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
           let data = rep.bitmapData {
            for i in 0..<(rep.bytesPerRow * 1800) { data[i] = UInt8(truncatingIfNeeded: (i &* 2654435761) >> 13) }
            let dir = URL(fileURLWithPath: Paths.join(LauncherStorage.directory, "bench-images"))
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let tiff = rep.tiffRepresentation, let png = rep.representation(using: .png, properties: [:]) {
                let t = ms { _ = ClipboardHistory.storeImage(tiff, isPNG: false, in: dir) }
                let p = ms { _ = ClipboardHistory.storeImage(png, isPNG: true, in: dir) }
                log(String(format: "image copy 2880×1800, background work: TIFF→PNG + thumbnail %.1f ms, PNG + thumbnail %.1f ms", t, p))
            }
            try? FileManager.default.removeItem(at: dir)
        }
    }
}

// MARK: - 调试渲染：启动器截图（只搜系统应用和内置命令，不显示本机的文件、项目、脚本和剪贴板）

extension LauncherController {
    func renderDebugPages(outDir: String, log: (String) -> Void) async {
        func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func key(_ code: Int, _ flags: NSEvent.ModifierFlags = [], _ chars: String = "") -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                             context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false,
                             keyCode: UInt16(code))!
        }
        hidesPersonalItems = true
        invalidateItems()
        appIndex.refreshIfNeeded()
        for _ in 0..<100 where appIndex.apps.isEmpty { await wait(0.1) }
        let panel = makeTestPanel()
        await wait(0.3)
        func shot(_ name: String) async {
            await wait(0.8)
            guard let view = panel.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { log("shot \(name) failed"); return }
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: Paths.join(outDir, name + ".png")))
                log("saved \(name).png")
            }
        }
        func search(_ q: String) {
            mode = .root
            showingActions = false
            query = q
            refresh()
            selectFirst()
        }
        // 记住几次使用（数据在调试用的临时目录里）：计算器、声音设置、锁屏
        for (q, n) in [("jisuanqi", 3), ("shengyin", 2), ("suoping", 1)] {
            search(q)
            if let id = flatItems.first?.id { for _ in 0..<n { usage.record(id, query: q) } }
            log("top for \(q): \(flatItems.first?.id ?? "-")")
        }
        search("")
        await shot("launcher-recent")
        search("jisuanqi")
        await shot("launcher-app")
        search("jsq")
        log("remembered prefix query keeps calculator on top: \(flatItems.first?.id == "app:com.apple.calculator")")
        search("shengyin")
        await shot("launcher-sound")
        search("静音")
        await shot("launcher-mute")
        search("bd 天气")
        await shot("launcher-quicklink")
        search("example.com")
        await shot("launcher-url")
        search("hello world")
        await shot("launcher-fallback")
        // ⌘K 后直接打字筛选
        search("jisuanqi")
        _ = handleKey(key(kVK_ANSI_K, .command))
        for c in "fu" { _ = handleKey(key(c == "f" ? kVK_ANSI_F : kVK_ANSI_U, [], String(c))) }
        log("⌘K filter “fu”: \(visibleActions.map(\.title))")
        await shot("launcher-actions-filter")
        _ = handleKey(key(kVK_Escape))
        log("esc clears filter first: \(showingActions && actionQuery.isEmpty)")
        _ = handleKey(key(kVK_Escape))
        log("esc again closes panel: \(!showingActions)")
        // 剪贴板：示例记录 + 一张生成的图片（看预览图是不是在后台生成）
        var clips = Self.sampleClips()
        let imagesDir = clipboard.directory.appendingPathComponent("images")
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        if let space = CGColorSpace(name: CGColorSpace.sRGB),
           let ctx = CGContext(data: nil, width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            let colors = [CGColor(srgbRed: 0.35, green: 0.36, blue: 0.95, alpha: 1), CGColor(srgbRed: 0.18, green: 0.83, blue: 0.75, alpha: 1)]
            if let g = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1]) {
                ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 1600, y: 1000), options: [])
            }
            if let img = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]),
               let stored = ClipboardHistory.storeImage(png, isPNG: true, in: imagesDir) {
                clips.insert(.init(kind: .image, image: stored.name, imageWidth: stored.width, imageHeight: stored.height,
                                   date: Date().addingTimeInterval(-5), sourceBundleID: "com.apple.Preview", sourceName: "预览"), at: 0)
            }
        }
        clipboard.debugSetEntries(clips)
        mode = .clipboard
        query = ""
        refresh()
        selectFirst()
        await shot("launcher-clipboard-image")
        move(1)
        await shot("launcher-clipboard-text")
        panel.orderOut(nil)
        hidesPersonalItems = false
    }
}
#endif
