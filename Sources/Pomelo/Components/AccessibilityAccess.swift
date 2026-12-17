import AppKit
import ApplicationServices
import SwiftUI
import PomeloCore

/// “辅助功能”权限：快捷键优先、鼠标增强、键盘亮度键、剪贴板直接粘贴都要它
@MainActor
enum AccessibilityAccess {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 去开通：让系统把大肥鱼管家加进“辅助功能”列表（系统会弹一次提示），再直接打开那一页，打开开关就行
    static func request() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 列表里已经打开了却不生效（记着的是旧版本的签名）：把大肥鱼管家自己那一条记录清掉，再走一遍“去开通”。
    /// 只动大肥鱼管家自己的那一条，不碰别的应用
    static func resetAndRequest() {
        let id = Bundle.main.bundleIdentifier ?? "app.pomelo.cleaner"
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", "Accessibility", id]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
            DispatchQueue.main.async { MainActor.assumeIsolated { request() } }
        }
    }

    /// 权限变了：让用到它的地方都重新看一眼
    static func didChange() {
        HotKeyCenter.shared.syncTap()
    }
}

/// 一行“辅助功能”权限：开通了打勾；没开通就有“去开通”按钮，点了直接跳到系统设置那一页。
/// 看得见的时候每秒查一次，在系统设置里打开开关后这里自己变成“已开通”，不用点“重新检测”
struct AccessibilityPermissionRow: View {
    /// 这里要它干什么（显示在第二行）
    let purpose: String
    var compact = false
    @State private var trusted = AXIsProcessTrusted()
    @State private var asked = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: trusted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .foregroundStyle(trusted ? Theme.ok : Theme.warn)
                .font(compact ? .uiBody : .uiTitle2)
            VStack(alignment: .leading, spacing: 2) {
                Text(trusted ? L("已开通辅助功能权限") : L("还没有辅助功能权限"))
                    .font(compact ? .uiCaption.weight(.semibold) : .uiBody)
                Text(trusted ? purpose : (asked
                    ? L("在打开的“辅助功能”列表里找到大肥鱼管家，打开它右边的开关。已经开着还不生效的话，点“重置后重新开通”。")
                    : purpose))
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !trusted {
                Button(L("去开通")) {
                    asked = true
                    AccessibilityAccess.request()
                }
                .buttonStyle(StudioButtonStyle(kind: .primary))
                if asked {
                    Button(L("重置后重新开通")) { AccessibilityAccess.resetAndRequest() }
                        .help(L("清掉系统里大肥鱼管家那一条旧的权限记录（比如换过版本、签名变了），再重新加进列表；不影响别的应用"))
                }
            }
        }
        .task {
            // 看得见的时候每秒查一次（很便宜）；开通了就停
            while !Task.isCancelled {
                let now = AXIsProcessTrusted()
                if now != trusted {
                    trusted = now
                    AccessibilityAccess.didChange()
                }
                if now { break }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
