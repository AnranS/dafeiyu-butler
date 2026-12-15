import AppKit
import SwiftUI

// 窗口“现在是不是真的在屏幕上”。
// SwiftUI 的 onDisappear 只在视图被拿掉时触发：窗口被隐藏（orderOut）、收进程序坞、被别的窗口完全挡住、
// 切到别的桌面时都不会触发，动画和定时刷新会在看不见的地方照常跑。常驻后台的 App 不能这样，所以单独盯着窗口：
//   · WindowVisibilityReader   放在窗口内容的 background 里，状态变了就回调
//   · \.windowOnScreen         环境值，持续动画（头像、呼吸球、背景氛围）据此停下来

/// 盯着所在窗口是否在屏幕上：没隐藏、没最小化，而且至少有一部分没被挡住
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: (Bool) -> Void
    /// 调试（空转探针）：不看遮挡状态，窗口只要没隐藏就算在屏幕上。显示器休眠、锁屏时也能量“看得见时”的开销
    nonisolated(unsafe) static var ignoresOcclusion = false

    func makeNSView(context: Context) -> ProbeView {
        let v = ProbeView()
        v.onChange = onChange
        return v
    }

    func updateNSView(_ v: ProbeView, context: Context) {
        v.onChange = onChange
    }

    static func dismantleNSView(_ v: ProbeView, coordinator: ()) {
        v.detach()
    }

    final class ProbeView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []
        private var visibleObservation: NSKeyValueObservation?
        private var last: Bool?

        /// 纯探针，不接收点击
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else {
                report(false)
                return
            }
            let center = NotificationCenter.default
            let names: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
            ]
            for name in names {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.evaluate() }
                })
            }
            // 隐藏 / 显示（orderOut / orderFront）：遮挡状态的通知会晚一拍，直接盯着 isVisible 更快
            visibleObservation = window.observe(\.isVisible) { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.evaluate() } }
            }
            evaluate()
        }

        func detach() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            visibleObservation = nil
        }

        private func evaluate() {
            guard let window else {
                report(false)
                return
            }
            report(window.isVisible && !window.isMiniaturized
                   && (WindowVisibilityReader.ignoresOcclusion || window.occlusionState.contains(.visible)))
        }

        private func report(_ onScreen: Bool) {
            guard onScreen != last else { return }
            last = onScreen
            onChange?(onScreen)
        }
    }
}

private struct WindowOnScreenKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// 所在窗口现在是否在屏幕上（默认 true：离屏渲染、预览里按“看得见”处理）
    var windowOnScreen: Bool {
        get { self[WindowOnScreenKey.self] }
        set { self[WindowOnScreenKey.self] = newValue }
    }
}

extension View {
    /// 这块界面“真的看得见”时回调 true，看不见了回调 false：切到别的页面、窗口关到后台、被完全挡住、最小化都算看不见。
    /// 页面自己的定时刷新（监控采样、端口轮询…）挂在这上面，看不见的时候就停
    func whileOnScreen(_ action: @escaping (Bool) -> Void) -> some View {
        modifier(WhileOnScreen(action: action))
    }
}

private struct WhileOnScreen: ViewModifier {
    let action: (Bool) -> Void
    @Environment(\.windowOnScreen) private var windowOnScreen
    /// 上一次报出去的状态，保证 true / false 成对
    @State private var active = false

    func body(content: Content) -> some View {
        content
            .onAppear { set(windowOnScreen) }
            .onDisappear { set(false) }
            .onChange(of: windowOnScreen) { _, visible in set(visible) }
    }

    private func set(_ visible: Bool) {
        guard visible != active else { return }
        active = visible
        action(visible)
    }
}
