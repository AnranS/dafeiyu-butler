#if DEBUG
import AppKit
import PomeloCore
import SwiftUI

extension AppModel {
    /// 调试：量“常驻后台时空转”的 CPU（scripts/idle_probe.sh 调用，在独立的测试包里跑，不碰正式 App 的设置）。
    /// 像用户一样走一遍：后台待着 → 点开菜单栏面板 → 关上 → 再待着；加 -PomeloIdleProbeWindow 还会把主窗口摆出来量两页。
    /// 每一段打印这段时间里本进程占了多少 CPU（占一个核的百分比）。
    func runIdleProbe(showWindow: Bool) {
        // 显示器休眠 / 锁屏时所有窗口都算“不在屏幕上”，界面不会渲染；加 -PomeloIdleProbeForceVisible 照样按看得见来量
        // （这时没有屏幕刷新来限速，量出来的是上限）
        let forceVisible = CommandLine.arguments.contains("-PomeloIdleProbeForceVisible")
        WindowVisibilityReader.ignoresOcclusion = forceVisible
        if let i = CommandLine.arguments.firstIndex(of: "-PomeloIdleProbeTickLayers"), i + 1 < CommandLine.arguments.count {
            let dir = CommandLine.arguments[i + 1]
            // 再把真的监控面板（图层版的条和圆环在里面）摆在屏幕外，采几次样以后让图层树渲染一张：看它们在布局里的位置对不对
            WindowVisibilityReader.ignoresOcclusion = true
            let panel = NSWindow(contentRect: NSRect(x: -8000, y: -6000, width: 380, height: 640), styleMask: .borderless,
                                 backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.backgroundColor = NSColor(white: 0.08, alpha: 1)
            let host = NSHostingView(rootView: Self.probePanelContent(self))
            panel.contentView = host
            panel.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.5) {
                host.layoutSubtreeIfNeeded()
                let size = host.bounds.size, scale: CGFloat = 2
                if let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                                       bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
                    ctx.scaleBy(x: scale, y: scale)
                    // 视图是翻转的：把位图也翻过来，出来的图才是正的
                    ctx.translateBy(x: 0, y: size.height)
                    ctx.scaleBy(x: 1, y: -1)
                    host.layer?.render(in: ctx)
                    if let img = ctx.makeImage(),
                       let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                        try? png.write(to: URL(fileURLWithPath: Paths.join(dir, "tick-popover.png")))
                        print("PROBE saved tick-popover.png")
                    }
                }
                Self.renderTickLayerSheet(to: dir)
            }
            return
        }
        Self.startFootprintWatch()
        Task { @MainActor in
            if forceVisible { print("PROBE (occlusion ignored: windows count as on screen while ordered in)") }
            func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            func cpuSeconds() -> Double {
                var ru = rusage()
                getrusage(RUSAGE_SELF, &ru)
                return Double(ru.ru_utime.tv_sec) + Double(ru.ru_utime.tv_usec) / 1e6
                    + Double(ru.ru_stime.tv_sec) + Double(ru.ru_stime.tv_usec) / 1e6
            }
            @MainActor func measure(_ label: String, seconds: Double) async {
                print("PROBE-BEGIN \(label)")
                fflush(stdout)
                let c0 = cpuSeconds(), t0 = Date()
                await wait(seconds)
                let pct = (cpuSeconds() - c0) / Date().timeIntervalSince(t0) * 100
                print(String(format: "PROBE %@: cpu %.2f%%  footprint %d MB  detailViewers %d", label, pct,
                             Self.footprintMB(), monitor.detailViewers))
                fflush(stdout)
            }
            // 只走“换页”这一段（-PomeloIdleProbePageSwitch）：查换页那一下内存冲高是谁干的。
            // 每次换页前半秒打印一行 PROBE-BEGIN，脚本的 --sample 从那一刻开始抓调用栈
            if CommandLine.arguments.contains("-PomeloIdleProbePageSwitch"), let w = mainWindow {
                await wait(4)
                mainContentAlive = true
                mainWindowVisible = true
                section = .junk
                w.orderFrontRegardless()
                await wait(3)
                for (i, s) in [AppSection.monitor, .junk, .settings, .monitor, .largeFiles].enumerated() {
                    print("PROBE-BEGIN switch \(i) to \(s.rawValue)  footprint \(Self.footprintMB()) MB")
                    fflush(stdout)
                    await wait(0.6)
                    section = s
                    await wait(0.3)
                    Self.dumpGPULayers(w, tag: "during \(i)")
                    await wait(2.7)
                    Self.dumpGPULayers(w, tag: "after \(i)")
                }
                print("PROBE done  footprint \(Self.footprintMB()) MB")
                LauncherStorage.removeDebugDirectory()
                exit(0)
            }
            // 启动时的活先干完；主窗口（登录项方式启动时本来就藏着）不等 1 分钟，直接拆掉界面
            await wait(6)
            mainContentAlive = false
            await wait(2)
            await measure("background, panel never opened", seconds: 12)

            // 菜单栏面板：模拟点击打不开真的面板（后台 App 的面板一出来就会收回去），
            // 所以把同样的内容放进一个自己的面板里，和 MenuBarExtra 一样“打开 = 显示窗口，关闭 = 只是隐藏窗口”
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 640),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.level = .popUpMenu
            panel.contentView = NSHostingView(rootView: Self.probePanelContent(self))
            if let screen = NSScreen.main {
                let f = screen.visibleFrame
                panel.setFrameTopLeftPoint(NSPoint(x: f.maxX - 400, y: f.maxY - 6))
            }
            panel.orderFrontRegardless()
            await wait(2.5)
            await measure("panel open", seconds: 8)
            panel.orderOut(nil)
            await wait(2)
            await measure("background, panel opened then closed", seconds: 12)

            if showWindow, let w = mainWindow {
                // 把主窗口摆出来（不激活、不抢键盘焦点），量停在两页上的开销
                mainContentAlive = true
                mainWindowVisible = true
                for (s, label) in [(AppSection.junk, "main window: smart clean (idle)"), (.monitor, "main window: monitor page")] {
                    section = s
                    w.orderFrontRegardless()
                    await wait(2.5)
                    await measure(label, seconds: 8)
                }
                // 用一块不透明的窗口把主窗口整个盖住（相当于被别的 App 挡住）：看不见的时候不该再画
                WindowVisibilityReader.ignoresOcclusion = false
                mainWindowOnScreenChanged(w.occlusionState.contains(.visible))
                let cover = NSWindow(contentRect: w.frame.insetBy(dx: -4, dy: -4), styleMask: .borderless, backing: .buffered, defer: false)
                cover.isReleasedWhenClosed = false
                cover.backgroundColor = .windowBackgroundColor
                cover.isOpaque = true
                cover.hasShadow = false
                cover.level = .floating
                cover.ignoresMouseEvents = true
                cover.orderFrontRegardless()
                await wait(2.5)
                print("PROBE main window occlusion: \(w.occlusionState.contains(.visible) ? "visible" : "covered")")
                await measure("main window: monitor page, fully covered", seconds: 8)
                section = .junk
                await wait(2.5)
                await measure("main window: smart clean, fully covered", seconds: 8)
                cover.orderOut(nil)
                w.orderOut(nil)
                mainWindowVisible = false
                mainContentAlive = false
                await wait(2)
                await measure("background, after main window", seconds: 8)
            }
            // 探针期间启动器、剪贴板记录用的是临时目录（见 LauncherStorage），走之前删掉
            LauncherStorage.removeDebugDirectory()
            exit(0)
        }
    }

    /// 和 PomeloApp 里 MenuBarExtra 放的内容一样
    private static func probePanelContent(_ model: AppModel) -> some View {
        MonitorPopoverHost()
            .environment(model)
            .momentsAppearance(model.prefs.appearanceMode.colorScheme)
    }

    /// 窗口图层树里各类图层的个数，以及由 RenderBox（走 GPU）画的图层在哪、多大
    private static func dumpGPULayers(_ w: NSWindow, tag: String) {
        guard let root = w.contentView?.superview?.layer ?? w.contentView?.layer else { return }
        var counts: [String: Int] = [:]
        var gpu: [String] = []
        func walk(_ l: CALayer, _ depth: Int) {
            let name = String(describing: type(of: l))
            counts[name, default: 0] += 1
            if name.contains("RB") || name.contains("Metal") {
                let f = l.convert(l.bounds, to: root)
                gpu.append("\(name) \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)) scale \(l.contentsScale)")
            }
            for sub in l.sublayers ?? [] { walk(sub, depth + 1) }
        }
        walk(root, 0)
        let summary = counts.sorted { $0.value > $1.value }.prefix(10).map { "\($0.key)×\($0.value)" }.joined(separator: " ")
        print("PROBE-RB \(tag): footprint \(footprintMB()) MB  layers: \(summary)")
        for g in gpu.prefix(40) { print("PROBE-RB   \(g)") }
        fflush(stdout)
    }

    /// 把“图层版”的条形和圆环（TickLayers.swift）按几个进度摆一张图，让图层树自己渲染成 PNG：
    /// 平时的页面截图走的是 SwiftUI 画的静态版本，图层版长什么样要单独看一眼（方向、渐变、圆头、光点的位置）
    private static func renderTickLayerSheet(to dir: String) {
        let size = NSSize(width: 560, height: 330)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -8000, y: -8000), size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        final class Sheet: NSView { override var isFlipped: Bool { true } }
        let sheet = Sheet(frame: NSRect(origin: .zero, size: size))
        sheet.wantsLayer = true
        sheet.appearance = NSAppearance(named: .darkAqua)
        window.contentView = sheet
        let rail = NSColor.white.withAlphaComponent(0.12)
        func railView(_ frame: NSRect, radius: CGFloat) {
            let v = NSView(frame: frame)
            v.wantsLayer = true
            v.layer?.backgroundColor = rail.cgColor
            v.layer?.cornerRadius = radius
            sheet.addSubview(v)
        }
        let fractions: [CGFloat] = [0, 0.02, 0.3, 0.75, 1]
        // 横条：160×6，胶囊，最短露出一个圆点
        for (i, f) in fractions.enumerated() {
            let frame = NSRect(x: 20, y: 20 + CGFloat(i) * 16, width: 160, height: 6)
            railView(frame, radius: 3)
            let bar = BarLayerView(frame: frame)
            bar.configure(color: .systemTeal, axis: .horizontal, cornerRadius: nil, minLength: 6)
            bar.setFraction(f, animated: false)
            sheet.addSubview(bar)
        }
        // 竖条：每核心的小条，6×24，圆角 1
        for i in 0..<10 {
            let frame = NSRect(x: 220 + CGFloat(i) * 9, y: 20, width: 6, height: 24)
            railView(frame, radius: 1)
            let bar = BarLayerView(frame: frame)
            bar.configure(color: i < 4 ? .systemMint : .systemBlue, axis: .vertical, cornerRadius: 1, minLength: 1)
            bar.setFraction(CGFloat(i) / 9, animated: false)
            sheet.addSubview(bar)
        }
        // 圆环：52（线宽 5）和 116（线宽 10）
        for (i, f) in ([0.01, 0.25, 0.5, 0.9, 1] as [CGFloat]).enumerated() {
            let small = RingLayerView(frame: NSRect(x: 24 + CGFloat(i) * 70, y: 120, width: 52, height: 52))
            small.configure(color: .systemOrange, lineWidth: 5)
            small.setFraction(f, animated: false)
            sheet.addSubview(small)
        }
        for (i, f) in ([0.12, 0.66, 0.97] as [CGFloat]).enumerated() {
            let big = RingLayerView(frame: NSRect(x: 30 + CGFloat(i) * 150, y: 196, width: 116, height: 116))
            big.configure(color: .systemPink, lineWidth: 10)
            big.setFraction(f, animated: false)
            sheet.addSubview(big)
        }
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            sheet.layoutSubtreeIfNeeded()
            let scale: CGFloat = 2
            if let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.setFillColor(CGColor(gray: 0.08, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: 0, y: size.height)
                ctx.scaleBy(x: 1, y: -1)
                sheet.layer?.render(in: ctx)
                if let img = ctx.makeImage(),
                   let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    try? png.write(to: URL(fileURLWithPath: Paths.join(dir, "tick-layers.png")))
                    print("PROBE saved tick-layers.png")
                }
            }
            LauncherStorage.removeDebugDirectory()
            exit(0)
        }
    }

    private nonisolated(unsafe) static var footprintTimer: DispatchSourceTimer?

    /// 内存占用的时间线：每 20 ms 看一眼，和上次打印的值差了 20 MB 以上就打印一行（PROBE-MEM）。
    /// 用来找“内存峰值比稳定值高好几倍”是在哪一步冲上去的、持续多久；脚本的 --mem-snap 会在越线的那一刻抓内存分布
    private static func startFootprintWatch() {
        let t0 = Date()
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "probe.footprint", qos: .userInitiated))
        var last = footprintMB()
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler {
            let now = footprintMB()
            guard abs(now - last) >= 20 else { return }
            last = now
            print(String(format: "PROBE-MEM t=%.2fs footprint %d MB", Date().timeIntervalSince(t0), now))
            fflush(stdout)
        }
        timer.resume()
        footprintTimer = timer
    }
}
#endif
