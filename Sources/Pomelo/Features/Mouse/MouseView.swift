import AppKit
import PomeloCore
import SwiftUI

/// 鼠标增强页：平滑滚动、修饰键、按键规则
struct MouseView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let mouse = model.mouse
        VStack(spacing: 0) {
            ModuleHeader(section: .mouse) {
                HStack(spacing: 10) {
                    Text(mouse.statusText).font(.uiCallout).foregroundStyle(statusColor(mouse))
                    InkSwitch(isOn: Binding(get: { mouse.settings.enabled }, set: { mouse.setEnabled($0) }), height: 24, label: L("鼠标增强"))
                        .help("打开 / 关闭鼠标增强")
                }
            }
            Form {
                MouseStatusSection()
                MouseScrollSection()
                MouseModifierSection()
                MouseButtonsSection()
                MouseAdvancedSection()
                MouseTrySection()
            }
            .formStyle(.grouped)
            .toggleStyle(InkToggleStyle(fill: true))
        }
        .onAppear { mouse.update() }
    }

    private func statusColor(_ m: MouseController) -> Color {
        guard m.settings.enabled else { return Theme.ink3 }
        return m.running ? Theme.ok : Theme.warn
    }
}

extension MouseController {
    /// 绑定到某一项设置
    func binding<T>(_ keyPath: WritableKeyPath<MouseSettings, T>) -> Binding<T> {
        Binding(get: { self.settings[keyPath: keyPath] }, set: { v in self.change { $0[keyPath: keyPath] = v } })
    }
}


/// 标题 + 一行说明
private struct Titled: View {
    let title: String
    let detail: String

    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.uiCaption).foregroundStyle(Theme.ink3)
        }
    }
}

// MARK: - 状态

private struct MouseStatusSection: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false
    @State private var confirmImport = false

    var body: some View {
        let m = model.mouse
        Section {
            if !m.settings.enabled {
                StatusRow(symbol: "computermouse", color: Theme.ink3, title: L("鼠标增强已关闭"),
                          detail: L("打开右上角的开关后，大肥鱼管家会接管普通鼠标的滚轮和中键、侧键：平滑滚动、按住修饰键横向滚动或缩放、侧键前进后退、按住拖动切换桌面。触控板和妙控鼠标不受影响。"))
            } else if !m.trusted {
                StatusRow(symbol: "hand.raised.fill", color: Theme.warn, title: L("需要“辅助功能”权限"),
                          detail: L("在“系统设置 › 隐私与安全性 › 辅助功能”中打开大肥鱼管家。如果列表里已经有大肥鱼管家并且开着，先关掉再打开一次（重新安装后系统需要重新确认）。授权后自动生效。")) {
                    Button("打开系统设置") { m.requestAccessibility() }
                    Button("重新检测") { m.update() }
                }
            } else if m.mmfRunning {
                StatusRow(symbol: "exclamationmark.triangle.fill", color: Theme.warn, title: L("Mac Mouse Fix 正在运行，大肥鱼管家先暂停"),
                          detail: L("两个工具同时接管鼠标会互相干扰。停用 Mac Mouse Fix 后，大肥鱼管家的鼠标增强会自动开始工作。")) {
                    Button(m.pausingMMF ? "正在停用…" : "停用 Mac Mouse Fix") { m.pauseMacMouseFix() }
                        .disabled(m.pausingMMF)
                    Button("打开 Mac Mouse Fix") { m.openMacMouseFix() }
                }
            } else if m.running {
                StatusRow(symbol: "checkmark.circle.fill", color: Theme.ok, title: L("正在工作"), detail: summary(m.settings))
            } else {
                StatusRow(symbol: "exclamationmark.triangle.fill", color: Theme.warn, title: L("没能接管鼠标"),
                          detail: L("请确认已在“系统设置 › 隐私与安全性 › 辅助功能”中允许大肥鱼管家，然后点“重新检测”。")) {
                    Button("重新检测") { m.update() }
                }
            }
            if let notice = m.notice {
                Label(notice, systemImage: "info.circle").font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            if let report = m.importReport {
                ImportReportView(report: report) { m.importReport = nil }
            }
            HStack(spacing: 8) {
                if m.mmfInstalled {
                    Button("从 Mac Mouse Fix 导入设置") {
                        // 导入会把滚动设置和按键规则整个换掉：自己改过的先问一句，还是默认设置的直接导入
                        if m.isCustomized { confirmImport = true } else { m.importFromMacMouseFix() }
                    }
                    .help("读取 Mac Mouse Fix 的滚动和按键设置（只读，不会修改它）")
                }
                Button("恢复默认设置") { confirmReset = true }
                    .disabled(!m.isCustomized)
                Spacer()
            }
            .confirmationDialog("恢复默认设置？", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("恢复默认设置", role: .destructive) { m.resetToDefaults() }
            } message: {
                Text("所有鼠标设置都会回到默认值，现在的 \(m.settings.remaps.count) 条按键规则会换成默认的那几条。鼠标增强的开关不变。")
            }
            .confirmationDialog("用 Mac Mouse Fix 的设置替换现在的设置？", isPresented: $confirmImport, titleVisibility: .visible) {
                Button("导入并替换") { m.importFromMacMouseFix() }
            } message: {
                Text("现在的滚动设置和 \(m.settings.remaps.count) 条按键规则会换成 Mac Mouse Fix 里的。")
            }
        }
    }

    private func summary(_ s: MouseSettings) -> String {
        var parts = [L("平滑滚动 \(s.scroll.smoothness.title)"), L("速度 \(s.scroll.speed.title)")]
        if s.scroll.trackpadSimulation && s.scroll.smoothness != .off { parts.append(L("模拟触控板")) }
        if s.scroll.reverse { parts.append(L("反转方向")) }
        parts.append(s.remaps.isEmpty ? L("没有按键规则") : L("\(s.remaps.count) 条按键规则"))
        return parts.joined(separator: " · ")
    }
}

private struct StatusRow<Actions: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let detail: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).font(.uiTitle2).foregroundStyle(color).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.geist(13, .semibold))
                Text(detail).font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            actions()
        }
        .padding(.vertical, 2)
    }
}

extension StatusRow where Actions == EmptyView {
    init(symbol: String, color: Color, title: String, detail: String) {
        self.init(symbol: symbol, color: color, title: title, detail: detail) { EmptyView() }
    }
}

private struct ImportReportView: View {
    let report: MacMouseFixImport.Result
    let dismiss: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("已导入 Mac Mouse Fix 的设置（\(report.imported.count) 项）", systemImage: "square.and.arrow.down")
                    .font(.uiCallout)
                Spacer()
                Button(expanded ? "收起" : "查看") { withAnimation(Motion.ease) { expanded.toggle() } }
                    .buttonStyle(StudioButtonStyle(kind: .quiet))
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(StudioButtonStyle(kind: .quiet)).help("不再显示")
            }
            if expanded {
                ForEach(report.imported, id: \.self) { line in
                    Label(line, systemImage: "checkmark").font(.uiCaption).foregroundStyle(Theme.ink2)
                }
                ForEach(report.skipped, id: \.self) { line in
                    Label("跳过：\(line)", systemImage: "minus.circle").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
            if !report.skipped.isEmpty && !expanded {
                Text("有 \(report.skipped.count) 项暂不支持，已跳过").font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        }
    }
}

// MARK: - 滚动

private struct MouseScrollSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.mouse
        Section {
            LabeledContent("平滑滚动") {
                LeafTabs(options: ScrollSettings.Smoothness.allCases.map { ($0, $0.title) },
                         selection: m.binding(\.scroll.smoothness), itemWidth: 52)
            }
            LabeledContent("滚动速度") {
                LeafTabs(options: ScrollSettings.Speed.allCases.map { ($0, $0.title) }, selection: m.binding(\.scroll.speed))
            }
            Toggle(isOn: m.binding(\.scroll.trackpadSimulation)) {
                Titled(L("模拟触控板"), L("带惯性和页面边缘回弹，浏览器、Xcode 等按触控板滚动处理；平滑滚动为“关”时不起作用"))
            }
            Toggle(isOn: m.binding(\.scroll.precise)) {
                Titled(L("精确滚动"), L("慢慢滚时每一格走得更少，方便对齐；快速滚动不受影响"))
            }
            Toggle(isOn: m.binding(\.scroll.reverse)) {
                Titled(L("反转滚动方向"), L("只影响鼠标滚轮，触控板保持系统设置"))
            }
        } header: {
            Text("滚动")
        } footer: {
            FooterNote(L("滚得越快一格走得越远；连续快速拨动几次会逐步加速，方便翻长文档。"))
        }
    }
}

// MARK: - 修饰键

private struct MouseModifierSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.mouse
        let s = m.settings.scroll
        Section {
            row(L("横向滚动"), "arrow.left.and.right", m.binding(\.scroll.horizontalKey))
            row(L("精确滚动"), "scope", m.binding(\.scroll.preciseKey))
            row(L("快速滚动"), "hare", m.binding(\.scroll.fastKey))
            row(L("缩放"), "plus.magnifyingglass", m.binding(\.scroll.zoomKey))
            let used = [s.horizontalKey, s.preciseKey, s.fastKey, s.zoomKey].compactMap { $0 }
            let dup = ModifierKey.allCases.filter { k in used.filter { $0 == k }.count > 1 }
            if !dup.isEmpty {
                Label("\(dup.map(\.symbol).joined(separator: " ")) 同时用在了多个效果上，按优先级只生效一个（缩放 > 横向 > 精确 > 快速）",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.uiCaption).foregroundStyle(Theme.warn)
            }
        } header: {
            Text("按住修饰键滚动")
        } footer: {
            FooterNote(L("缩放发送的是和触控板双指捏合一样的手势，在 Safari、预览、地图、Figma 等应用里可以平滑缩放。横向滚动和精确 / 快速滚动可以同时按。"))
        }
    }

    private func row(_ title: String, _ symbol: String, _ key: Binding<ModifierKey?>) -> some View {
        LabeledContent {
            LeafTabs(options: [(ModifierKey?.none, L("不用"))] + ModifierKey.allCases.map { (Optional($0), $0.symbol) },
                     selection: key, itemWidth: 40)
        } label: {
            Label(title, systemImage: symbol)
        }
    }
}

// MARK: - 按键

private struct MouseButtonsSection: View {
    @Environment(AppModel.self) private var model
    @State private var monitor: Any?
    @State private var timeout: DispatchWorkItem?

    var body: some View {
        let m = model.mouse
        Section {
            if m.settings.remaps.isEmpty {
                Text("没有按键规则：中键和侧键保持原样。").font(.uiCallout).foregroundStyle(Theme.ink3)
            }
            ForEach(Array(m.settings.remaps.enumerated()), id: \.element.id) { index, remap in
                RemapRow(remap: remap, duplicate: isDuplicate(index, in: m.settings.remaps))
            }
            HStack(spacing: 8) {
                Button {
                    m.capturingButton ? stopCapture() : startCapture()
                } label: {
                    Label(m.capturingButton ? "请在这个窗口里按一下鼠标的中键或侧键…" : "按一下鼠标按键来添加",
                          systemImage: m.capturingButton ? "dot.radiowaves.left.and.right" : "plus")
                }
                .help(m.capturingButton ? "点击取消" : "按下后会识别是哪个按键")
                Menu("选择按键添加") {
                    ForEach(MouseButtons.customizable, id: \.self) { b in
                        Button(MouseButtons.name(b)) { add(button: b) }
                    }
                }
                .fixedSize()
                Spacer()
            }
        } header: {
            Text("鼠标按键")
        } footer: {
            FooterNote(L("单击、双击、长按执行一个动作；按住拖动、按住滚动是持续的手势。没有设置的按键保持原样；只设置了单击时，按住拖动仍按原样传给应用（例如在设计软件里用中键平移画布）。设置了双击的按键，单击要稍等约 0.3 秒确认不是双击。"))
        }
        .onDisappear { stopCapture() }
    }

    /// 同一按键 + 触发方式 + 修饰键，只有第一条生效
    private func isDuplicate(_ index: Int, in list: [ButtonRemap]) -> Bool {
        let r = list[index]
        return list[..<index].contains { $0.button == r.button && $0.trigger == r.trigger && $0.modifierFlags == r.modifierFlags }
    }

    private func startCapture() {
        let m = model.mouse
        m.setButtonsPaused(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .keyDown]) { event in
            if event.type == .otherMouseDown {
                let button = event.buttonNumber + 1
                if button >= 3 { add(button: button) }
                stopCapture()
                return nil
            }
            if event.keyCode == 53 {   // Esc
                stopCapture()
                return nil
            }
            return event
        }
        let work = DispatchWorkItem { stopCapture() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }

    private func stopCapture() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timeout?.cancel()
        timeout = nil
        if model.mouse.capturingButton { model.mouse.setButtonsPaused(false) }
    }

    /// 给某个按键加一条规则：选一个还没用过的触发方式和合适的默认动作
    private func add(button: Int) {
        let existing = Set(model.mouse.settings.remaps.filter { $0.button == button && $0.modifiers.isEmpty }.map(\.trigger))
        let trigger = ButtonTrigger.allCases.first { !existing.contains($0) } ?? .click
        let action: MouseAction
        switch trigger.category {
        case .drag: action = MouseAction(.dragSpaces)
        case .scroll: action = MouseAction(.scrollZoom)
        case .instant:
            switch button {
            case 4: action = MouseAction(.back)
            case 5: action = MouseAction(.forward)
            default: action = MouseAction(.missionControl)
            }
        }
        model.mouse.change { $0.remaps.append(ButtonRemap(button: button, trigger: trigger, action: action)) }
    }
}

private struct RemapRow: View {
    @Environment(AppModel.self) private var model
    let remap: ButtonRemap
    let duplicate: Bool

    var body: some View {
        HStack(spacing: 8) {
            Picker("按键", selection: binding(\.button)) {
                ForEach(buttonChoices, id: \.self) { Text(MouseButtons.name($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .frame(width: 96, alignment: .leading)
            Picker("触发", selection: triggerBinding) {
                ForEach(ButtonTrigger.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .frame(width: 104, alignment: .leading)
            ModifierChips(selection: Binding(get: { Set(remap.modifiers) }, set: { mods in
                update { $0.modifiers = ModifierKey.allCases.filter(mods.contains) }
            }))
            Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3)
            Picker("动作", selection: actionBinding) {
                ForEach(actionGroups, id: \.0) { group in
                    Section(group.0) {
                        ForEach(group.1, id: \.self) { kind in
                            Label(title(of: kind), systemImage: MouseAction(kind).symbol).tag(kind)
                        }
                    }
                }
            }
            .labelsHidden()
            .fixedSize()
            if remap.action.kind == .shortcut {
                MouseShortcutRecorder(label: remap.action.keyLabel.map(KeyNames.localized)) { code, flags, label in
                    update { $0.action = .shortcut(keyCode: code, flags: flags, label: label) }
                }
            }
            Spacer(minLength: 0)
            if duplicate {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
                    .help("和上面的规则重复（同一按键、触发方式和修饰键），这一条不会生效")
            }
            Button {
                model.mouse.change { s in s.remaps.removeAll { $0.id == remap.id } }
            } label: {
                Image(systemName: "minus.circle.fill").foregroundStyle(Theme.ink3)
            }
            .buttonStyle(.plain)
            .help("删除这条规则")
        }
        .help(remap.action.detail ?? "")
    }

    private var buttonChoices: [Int] {
        MouseButtons.customizable.contains(remap.button) ? MouseButtons.customizable : MouseButtons.customizable + [remap.button]
    }

    private var actionGroups: [(String, [MouseAction.Kind])] {
        var groups = MouseAction.menu(for: remap.trigger.category)
        if remap.trigger.category == .instant {
            groups[groups.count - 1].1.append(.shortcut)
            if remap.action.kind == .symbolicHotKey { groups[groups.count - 1].1.append(.symbolicHotKey) }
        }
        return groups
    }

    private func title(of kind: MouseAction.Kind) -> String {
        switch kind {
        case .shortcut: return L("键盘快捷键…")
        case .symbolicHotKey: return remap.action.title
        default: return MouseAction(kind).title
        }
    }

    private func update(_ body: @escaping (inout ButtonRemap) -> Void) {
        let id = remap.id
        model.mouse.change { s in
            guard let i = s.remaps.firstIndex(where: { $0.id == id }) else { return }
            body(&s.remaps[i])
        }
    }

    private func binding<T>(_ keyPath: WritableKeyPath<ButtonRemap, T>) -> Binding<T> {
        Binding(get: { remap[keyPath: keyPath] }, set: { v in update { $0[keyPath: keyPath] = v } })
    }

    /// 换触发方式时，动作类别不同就换成新类别的默认动作
    private var triggerBinding: Binding<ButtonTrigger> {
        Binding(get: { remap.trigger }, set: { t in
            update { r in
                r.trigger = t
                guard r.action.category != t.category else { return }
                switch t.category {
                case .instant: r.action = MouseAction(.missionControl)
                case .drag: r.action = MouseAction(.dragSpaces)
                case .scroll: r.action = MouseAction(.scrollZoom)
                }
            }
        })
    }

    private var actionBinding: Binding<MouseAction.Kind> {
        Binding(get: { remap.action.kind }, set: { kind in
            guard kind != remap.action.kind else { return }
            update { r in
                if kind == .shortcut {
                    var a = MouseAction(.shortcut)
                    a.keyLabel = nil
                    r.action = a
                } else {
                    r.action = MouseAction(kind)
                }
            }
        })
    }
}

/// ⌃⌥⇧⌘ 四个小开关
private struct ModifierChips: View {
    @Binding var selection: Set<ModifierKey>

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ModifierKey.allCases) { key in
                let on = selection.contains(key)
                Button {
                    if on { selection.remove(key) } else { selection.insert(key) }
                } label: {
                    Text(key.symbol)
                        .font(.geist(12, on ? .semibold : .regular))
                        .snapsFontWeight(on: on)
                        .foregroundStyle(on ? Theme.onAccent : Theme.ink3)
                        .frame(width: 22, height: 22)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Theme.accent : Theme.rail))
                }
                .buttonStyle(.plain)
                .help("同时按住 \(key.name)")
            }
        }
    }
}

/// 录一个键盘快捷键（可以不带修饰键，例如回车、Esc）
private struct MouseShortcutRecorder: View {
    let label: String?
    let onRecord: (UInt16, CGEventFlags, String) -> Void
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording ? stop() : start()
        } label: {
            Text(recording ? L("按下快捷键…") : (label ?? L("点此录制")))
                .font(.geistMono(12))
                .foregroundStyle(recording || label == nil ? Theme.accent : Theme.ink)
                .frame(minWidth: 70)
        }
        .help(recording ? "再点一下取消" : "点击后按下要发送的快捷键")
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        HotKeyCenter.shared.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let flags = CGEventFlags(rawValue: UInt64(mods.rawValue))
            onRecord(event.keyCode, flags, KeyNames.label(keyCode: event.keyCode, flags: flags))
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { HotKeyCenter.shared.resume() }
        recording = false
    }
}

// MARK: - 高级

private struct MouseAdvancedSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.mouse
        Section {
            Toggle(isOn: m.binding(\.lockPointerDuringDrag)) {
                Titled(L("拖动时固定指针"), L("按住按键拖动（切换桌面、拖动滚动）时，指针停在原处"))
            }
            VStack(alignment: .leading, spacing: 8) {
                Titled(L("在这些应用里不接管滚轮"), L("游戏、远程桌面、虚拟机等自己处理滚轮的应用：不做平滑和变速，只保留“反转方向”。按键规则照常生效。"))
                ForEach(m.settings.smoothExcludedApps, id: \.self) { id in
                    HStack(spacing: 8) {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                            FileIcon(path: url.path, size: 18)
                            Text(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
                        } else {
                            Image(systemName: "app.dashed").frame(width: 18)
                            Text(id)
                        }
                        Text(id).font(.uiCaption).foregroundStyle(Theme.ink3)
                        Spacer()
                        Button {
                            m.change { $0.smoothExcludedApps.removeAll { $0 == id } }
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(Theme.ink3)
                        }
                        .buttonStyle(.plain)
                        .help("从列表中移除")
                    }
                    .font(.uiCallout)
                }
                Button {
                    for id in chooseApps() where !m.settings.smoothExcludedApps.contains(id) {
                        m.change { $0.smoothExcludedApps.append(id) }
                    }
                } label: {
                    Label("添加应用…", systemImage: "plus")
                }
                .buttonStyle(StudioButtonStyle(kind: .quiet))
            }
        } header: {
            Text("高级")
        }
    }

    private func chooseApps() -> [String] {
        let panel = NSOpenPanel()
        panel.title = L("选择不接管滚轮的应用")
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
    }
}

// MARK: - 试一试

private struct MouseTrySection: View {
    var body: some View {
        Section {
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(1...60, id: \.self) { i in
                        HStack(spacing: 14) {
                            Text(String(format: "%02d", i)).font(.geistMono(11)).foregroundStyle(Theme.ink3)
                            ForEach(0..<9, id: \.self) { j in
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Theme.categorical[(i + j) % Theme.categorical.count].opacity(0.55))
                                    .frame(width: 70, height: 14)
                            }
                        }
                    }
                }
                .padding(12)
            }
            .frame(height: 190)
            .background(Theme.overlay(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        } header: {
            Text("试一试")
        } footer: {
            FooterNote(L("在上面滚动试试效果：按住 ⇧ 横向滚动、按住 ⌥ 精确滚动、按住 ⌘ 缩放（这里不能缩放，可以到 Safari 或预览里试）。"))
        }
    }
}
