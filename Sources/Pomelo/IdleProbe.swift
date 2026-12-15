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
}
#endif
