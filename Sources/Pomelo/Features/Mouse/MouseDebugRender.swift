#if DEBUG
import AppKit
import PomeloCore
import SwiftUI

extension AppModel {
    /// 调试：在屏幕外的窗口里渲染鼠标增强页（深色 / 浅色、几种状态），保存成 PNG 后退出
    func renderPagesForDebug(outDir: String) {
        Task { @MainActor in
            func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            func log(_ s: String) { print("RENDER " + s); fflush(stdout) }
            let window = NSWindow(contentRect: NSRect(x: -8000, y: -8000, width: 1240, height: 900),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            @MainActor func shot(_ name: String, dark: Bool, scrollTo fraction: CGFloat = 0) async {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                prefs.appearance = dark ? "dark" : "light"
                let host = NSHostingView(rootView: RootView().environment(self).frame(width: 1240, height: 900))
                window.contentView = host
                window.orderFrontRegardless()
                await wait(0.8)
                if fraction > 0, let scroll = host.findScrollViews().max(by: { $0.documentView?.frame.height ?? 0 < $1.documentView?.frame.height ?? 0 }),
                   let doc = scroll.documentView {
                    let y = (doc.frame.height - scroll.contentView.bounds.height) * fraction
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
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
            section = .mouse
            log("mouse: enabled=\(mouse.settings.enabled) remaps=\(mouse.settings.remaps.count) imported=\(mouse.importReport?.imported.count ?? -1) mmfInstalled=\(mouse.mmfInstalled)")
            mouse.update()
            log("status: \(mouse.statusText) mmfRunning=\(mouse.mmfRunning) trusted=\(mouse.trusted)")
            await shot("mouse-dark-top", dark: true)
            await shot("mouse-dark-middle", dark: true, scrollTo: 0.5)
            await shot("mouse-dark-bottom", dark: true, scrollTo: 1)
            await shot("mouse-light-top", dark: false)
            mouse.debugPreview(enabled: true)
            await shot("mouse-dark-enabled", dark: true)
            exit(0)
        }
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
