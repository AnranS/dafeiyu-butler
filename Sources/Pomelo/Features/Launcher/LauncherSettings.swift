import AppKit
import ApplicationServices
import SwiftUI
import PomeloCore

/// 设置页里的“启动器”和“剪贴板历史”两节
struct LauncherSettingsSections: View {
    @Environment(AppModel.self) private var model
    @State private var confirmClear = false
    @State private var accessibilityGranted = AXIsProcessTrusted()
    @State private var inputSources: [LauncherInputSource.Source] = []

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
                HotKeyPriorityRow()
                Toggle(isOn: Binding(get: { prefs.launcherSearchFiles }, set: { prefs.launcherSearchFiles = $0 })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("同时搜索文件")
                        Text("使用 Spotlight 索引搜索主目录中的文件名，不会额外建立索引。输入至少 3 个字符或 2 个汉字时才搜索。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                Picker(selection: Binding(get: { prefs.launcherInputSource }, set: { prefs.launcherInputSource = $0 })) {
                    Text("不切换").tag(LauncherInputSource.off)
                    Text("ABC").tag(LauncherInputSource.abc)
                    ForEach(inputSources.filter { $0.id != LauncherInputSource.abcID }) { Text($0.name).tag($0.id) }
                    if ![LauncherInputSource.off, LauncherInputSource.abc].contains(prefs.launcherInputSource),
                       !inputSources.contains(where: { $0.id == prefs.launcherInputSource }) {
                        Text("已停用的输入源").tag(prefs.launcherInputSource)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("打开时切换到")
                        Text("打开启动器时切到英文输入，直接打拼音首字母和英文名；关掉后切回原来的输入法。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                LabeledContent {
                    LeafTabs(options: [(0, L("不保留")), (15, L("15 秒")), (30, L("30 秒")), (60, L("1 分钟")), (90, L("90 秒"))],
                             selection: Binding(get: { prefs.launcherKeepQuerySeconds }, set: { prefs.launcherKeepQuerySeconds = $0 }),
                             itemWidth: 58)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("保留上次的搜索")
                        Text("关掉后这段时间内再打开，还是上次的搜索和选中的条目。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                Text("↑↓ 选择 · ↩ 打开 · ⌘↩ 第二个操作 · ⌘K 全部操作（可直接打字筛选） · Esc 返回 / 关闭")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        } header: {
            Text("启动器")
        }
        .onAppear { inputSources = LauncherInputSource.asciiSources() }

        if prefs.launcherEnabled {
            QuicklinkSettingsSection(store: launcher.quicklinks)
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

/// 设置 › 启动器 › 快捷链接：名字、关键词、网址模板（{argument} 换成输入的内容）、是否出现在搜索结果最后
private struct QuicklinkSettingsSection: View {
    @Bindable var store: QuicklinkStore
    @State private var confirmReset = false

    var body: some View {
        Section {
            ForEach(store.items) { link in
                row(link)
            }
            HStack {
                Button {
                    store.items.append(Quicklink(name: "", url: "https://", keyword: "", fallback: false))
                } label: {
                    Label("添加快捷链接", systemImage: "plus")
                }
                Spacer()
                Button("恢复默认") { confirmReset = true }
            }
        } header: {
            Text("快捷链接")
        } footer: {
            FooterNote(L("网址里的 {argument} 会换成输入的内容。输入“关键词 内容”（例如“bd 天气”）直接搜索；勾选“兜底”的会出现在搜索结果最后。打字时不会联网，选中后才打开浏览器。"))
        }
        .confirmationDialog("恢复默认的快捷链接？", isPresented: $confirmReset) {
            Button("恢复默认", role: .destructive) { store.resetToPresets() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("自己添加和修改的快捷链接会被替换成预设的百度、必应、GitHub、B 站、知乎和翻译。")
        }
    }

    private func row(_ link: Quicklink) -> some View {
        let valid = link.homeURL != nil
        return HStack(spacing: 8) {
            // 预设的名字存的是中文原文，英文界面显示译名
            TextField("", text: binding(link.id, get: { $0.name.isEmpty ? "" : L10n.lookup($0.name) }, set: { $0.name = $1 }),
                      prompt: Text("名字"))
                .labelsHidden()
                .frame(width: 84)
            TextField("", text: binding(link.id, get: { $0.keyword }, set: { $0.keyword = $1.trimmingCharacters(in: .whitespaces) }),
                      prompt: Text("关键词"))
                .labelsHidden()
                .frame(width: 64)
            TextField("", text: binding(link.id, get: { $0.url }, set: { $0.url = $1 }), prompt: Text("网址"))
                .labelsHidden()
                .font(.geistMono(11.5))
                .foregroundStyle(valid ? Theme.ink : Theme.danger)
            Toggle("兜底", isOn: Binding(get: { store.items.first { $0.id == link.id }?.fallback ?? false },
                                        set: { on in update(link.id) { $0.fallback = on } }))
                .toggleStyle(.checkbox)
                .disabled(!link.takesArgument)
                .help(L("在搜索结果最后显示“用\(QuicklinkStore.spaced(QuicklinkStore.displayName(link)))搜索 …”"))
            Button {
                store.items.removeAll { $0.id == link.id }
            } label: {
                Image(systemName: "trash").foregroundStyle(Theme.ink3)
            }
            .buttonStyle(.plain)
            .help("删除")
        }
        .textFieldStyle(.roundedBorder)
    }

    private func update(_ id: UUID, _ change: (inout Quicklink) -> Void) {
        guard let i = store.items.firstIndex(where: { $0.id == id }) else { return }
        var item = store.items[i]
        change(&item)
        if item != store.items[i] { store.items[i] = item }
    }

    private func binding(_ id: UUID, get: @escaping (Quicklink) -> String, set: @escaping (inout Quicklink, String) -> Void) -> Binding<String> {
        Binding(get: { store.items.first { $0.id == id }.map(get) ?? "" },
                set: { value in update(id) { set(&$0, value) } })
    }
}

/// 快捷键优先：和其他应用撞了快捷键时先给大肥鱼管家
private struct HotKeyPriorityRow: View {
    @Environment(AppModel.self) private var model
    @State private var active = HotKeyCenter.shared.tapActive
    @State private var trusted = AXIsProcessTrusted()

    var body: some View {
        let prefs = model.prefs
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { prefs.hotKeyPriority }, set: {
                prefs.hotKeyPriority = $0
                model.launcher.applySettings()
                refresh()
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("快捷键优先")
                    Text("和其他应用（比如豆包、输入法、Raycast）用了同一个快捷键时，先给大肥鱼管家：按键刚进系统就被认出来，别的应用收不到这一下。需要“辅助功能”权限；关掉就是谁先注册谁拿到。")
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
            if prefs.hotKeyPriority {
                if !trusted {
                    AccessibilityPermissionRow(purpose: L("开通以后马上生效，不用重启大肥鱼管家。"), compact: true)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: active ? "checkmark.circle.fill" : "hand.raised.fill")
                            .foregroundStyle(active ? Theme.ok : Theme.warn)
                        Text(active ? L("已生效") : L("没开起来，点“重新检测”再试一次"))
                            .font(.uiCaption).foregroundStyle(Theme.ink2)
                        Spacer()
                        if !active {
                            Button("重新检测") {
                                HotKeyCenter.shared.syncTap()
                                model.launcher.applySettings()
                                refresh()
                            }
                        }
                    }
                }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: HotKeyCenter.didChange)) { _ in refresh() }
    }

    private func refresh() {
        trusted = AXIsProcessTrusted()
        active = HotKeyCenter.shared.tapActive
    }
}
