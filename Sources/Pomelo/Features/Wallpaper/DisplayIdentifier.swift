import AppKit
import SwiftUI

/// 壁纸页的“识别”：在每块屏幕正中显示一张牌子（主屏 / 副屏、型号、横竖、分辨率），像系统设置里的“识别显示器”。
/// 牌子不接鼠标、不抢焦点，几秒后淡掉；再点一次“识别”先收掉上一轮的
@MainActor
enum DisplayIdentifier {
    struct Badge {
        let screen: NSScreen
        /// 主屏 / 副屏 / 副屏 2
        let title: String
        /// HP 727pk · 横屏 · 3840×2160
        let detail: String
        /// “设到”选的就是这一块：描一圈主题色
        let selected: Bool
    }

    private static var windows: [NSWindow] = []
    private static var hideTask: Task<Void, Never>?

    static func show(_ badges: [Badge]) {
        hide(animated: false)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for b in badges {
            let host = NSHostingView(rootView: BadgeView(title: b.title, detail: b.detail, selected: b.selected))
            let size = host.fittingSize
            let f = b.screen.visibleFrame
            let rect = NSRect(x: (f.midX - size.width / 2).rounded(), y: (f.midY - size.height / 2).rounded(),
                              width: size.width, height: size.height)
            let w = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.level = .statusBar
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
            w.backgroundColor = .clear
            w.isOpaque = false
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.contentView = host
            w.setFrame(rect, display: false)
            w.alphaValue = reduceMotion ? 1 : 0
            w.orderFrontRegardless()
            windows.append(w)
        }
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                for w in windows { w.animator().alphaValue = 1 }
            }
        }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            hide(animated: true)
        }
    }

    /// 收掉牌子：close 而不只是 orderOut，窗口和里面的 SwiftUI 视图一起释放
    static func hide(animated: Bool) {
        hideTask?.cancel()
        hideTask = nil
        let closing = windows
        windows = []
        guard !closing.isEmpty else { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            closing.forEach { $0.close() }
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            for w in closing { w.animator().alphaValue = 0 }
        }, completionHandler: {
            MainActor.assumeIsolated { closing.forEach { $0.close() } }
        })
    }

    /// 牌子本身（调试渲染也用它截图）
    struct BadgeView: View {
        let title: String
        let detail: String
        let selected: Bool

        var body: some View {
            VStack(spacing: 8) {
                Text(title).font(.geist(64, .bold))
                Text(detail).font(.geist(18, .medium)).opacity(0.85)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 48)
            .padding(.vertical, 30)
            .background(RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Color.black.opacity(0.62)))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(Theme.accent, lineWidth: 4)
                }
            }
            .fixedSize()
        }
    }
}
