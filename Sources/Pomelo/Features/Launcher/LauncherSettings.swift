import AppKit
import ApplicationServices
import SwiftUI
import PomeloCore

/// 设置页里的“启动器”和“剪贴板历史”两节
struct LauncherSettingsSections: View {
    @Environment(AppModel.self) private var model
    @State private var confirmClear = false
    @State private var accessibilityGranted = AXIsProcessTrusted()

    var body: some View {
        let prefs = model.prefs
        let launcher = model.launcher
        Section {
            Toggle(isOn: Binding(get: { prefs.launcherEnabled }, set: {
                prefs.launcherEnabled = $0
                launcher.applySettings()
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用启动器")
                    Text("在任何地方按快捷键唤出搜索框：打开应用（支持拼音和首字母）、搜索文件、执行大肥鱼管家的功能和系统命令、查看剪贴板历史。需要大肥鱼管家在后台运行。")
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
            if prefs.launcherEnabled {
                LabeledContent("快捷键") {
                    HStack(spacing: 10) {
                        HotKeyRecorder(combo: Binding(get: { prefs.launcherHotKey }, set: {
                            prefs.launcherHotKey = $0
                            launcher.applySettings()
                        }), allowsClear: false)
                        Button("打开启动器") { launcher.show() }
                    }
                }
                if let error = launcher.hotKeyError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.uiCaption).foregroundStyle(Theme.warn)
                }
                Toggle(isOn: Binding(get: { prefs.launcherSearchFiles }, set: { prefs.launcherSearchFiles = $0 })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("同时搜索文件")
                        Text("使用 Spotlight 索引搜索主目录中的文件名，不会额外建立索引。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                Text("↑↓ 选择 · ↩ 打开 · ⌘↩ 第二个操作 · ⌘K 全部操作 · Esc 返回 / 关闭")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        } header: {
            Text("启动器")
        }

        if prefs.launcherEnabled {
            Section {
                Toggle(isOn: Binding(get: { prefs.clipboardEnabled }, set: {
                    prefs.clipboardEnabled = $0
                    launcher.applySettings()
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("记录剪贴板历史")
                        Text("复制的文字、图片和文件只保存在本机。密码管理器标记为敏感的内容、从钥匙串和密码管理器里复制的内容不会被记录。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                if prefs.clipboardEnabled {
                    LabeledContent("保留") {
                        LeafTabs(options: [(1, L("1 天")), (7, L("7 天")), (30, L("30 天")), (90, L("90 天"))],
                                 selection: Binding(get: { prefs.clipboardRetentionDays }, set: {
                                     prefs.clipboardRetentionDays = $0
                                     launcher.applySettings()
                                 }), itemWidth: 52)
                    }
                    LabeledContent("快捷键（可选）") {
                        HotKeyRecorder(combo: Binding(get: { prefs.clipboardHotKey }, set: {
                            prefs.clipboardHotKey = $0
                            launcher.applySettings()
                        }))
                    }
                    if let error = launcher.clipboardHotKeyError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.uiCaption).foregroundStyle(Theme.warn)
                    }
                    HStack {
                        Image(systemName: accessibilityGranted ? "checkmark.circle.fill" : "hand.raised.fill")
                            .foregroundStyle(accessibilityGranted ? Theme.ok : Theme.warn)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(accessibilityGranted ? "可以直接粘贴" : "选中记录后只会复制")
                            Text("在“系统设置 › 隐私与安全性 › 辅助功能”中允许大肥鱼管家后，按 ↩ 会直接粘贴到当前应用。")
                                .font(.uiCaption).foregroundStyle(Theme.ink3)
                        }
                        Spacer()
                        if !accessibilityGranted {
                            Button("打开系统设置") {
                                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                                _ = AXIsProcessTrustedWithOptions(options)
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                        }
                        Button("重新检测") { accessibilityGranted = AXIsProcessTrusted() }
                    }
                    HStack {
                        Text("共 \(launcher.clipboard.entries.count) 条记录")
                        Spacer()
                        Button("清空剪贴板历史", role: .destructive) { confirmClear = true }
                            .disabled(launcher.clipboard.entries.isEmpty)
                    }
                }
            } header: {
                Text("剪贴板历史")
            }
            .confirmationDialog("清空剪贴板历史？", isPresented: $confirmClear) {
                Button("清空 \(launcher.clipboard.entries.count) 条记录", role: .destructive) { launcher.clipboard.clear() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("记录会从本机删除，无法恢复。")
            }
            .onAppear { accessibilityGranted = AXIsProcessTrusted() }
        }
    }
}
