import AppKit
import PomeloCore
import SwiftUI

/// 显示器页：每台显示器的亮度、对比度，以及亮度键和快捷键设置
struct DisplayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let d = model.display
        VStack(spacing: 0) {
            ModuleHeader(section: .display) {
                Button {
                    d.refresh()
                } label: {
                    Label(d.loading ? "检测中…" : "重新检测", systemImage: "arrow.clockwise")
                }
                .disabled(d.loading)
            }
            Form {
                if d.items.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            if d.loading || !d.loadedOnce { ProgressView().controlSize(.small) }
                            Text(d.loading || !d.loadedOnce ? "正在检测显示器…" : "没有检测到显示器")
                                .font(.uiCallout).foregroundStyle(Theme.ink3)
                        }
                    }
                }
                if d.items.count > 1 {
                    Section {
                        BrightnessRow(title: L("全部"), value: d.averageBrightness) { d.setAll($0) }
                    } header: {
                        Text("所有显示器")
                    } footer: {
                        FootNote(L("拖动后所有显示器设成同一个亮度。"))
                    }
                }
                ForEach(d.items) { item in
                    DisplayCard(item: item)
                }
                DisplayKeysSection()
                Section {
                    FootNote(L("外接显示器通过 DDC/CI 直接调节显示器的硬件亮度（和按显示器上的按钮一样），不会损失画质。读不到时：在显示器的菜单里打开“DDC/CI”；部分显示器在 HDR 模式下会锁定亮度；通过扩展坞、DisplayLink 或部分 HDMI 转接连接时可能不支持，这时改用软件调暗（只能调暗，退出大肥鱼管家后恢复）。内建屏和苹果显示器使用系统亮度。"))
                } header: {
                    Text("说明")
                }
            }
            .formStyle(.grouped)
            .toggleStyle(InkToggleStyle(fill: true))
        }
        .onAppear { d.refresh() }
    }
}

/// 分区下方的说明（靠左排）
private struct FootNote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.uiCaption).foregroundStyle(Theme.ink3)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 一台显示器
private struct DisplayCard: View {
    @Environment(AppModel.self) private var model
    let item: DisplayController.Item

    var body: some View {
        let d = model.display
        let dev = item.device
        Section {
            HStack(spacing: 12) {
                Image(systemName: dev.isBuiltin ? "laptopcomputer" : (dev.rotation == 90 || dev.rotation == 270 ? "rectangle.portrait" : "display"))
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(dev.name).font(.geist(14, .semibold))
                        if dev.isMain { Pill(text: L("主显示器"), color: Theme.accent) }
                        Pill(text: dev.method.title, color: dev.method == .software ? Theme.warn : Theme.ok)
                    }
                    Text(dev.resolutionText).font(.geistMono(11)).foregroundStyle(Theme.ink3)
                }
                Spacer()
            }
            .padding(.vertical, 2)
            BrightnessRow(title: L("亮度"), value: item.brightness) { d.setBrightness($0, for: dev.id) }
            if dev.supportsContrast {
                SliderRow(title: L("对比度"), symbolLow: "circle.lefthalf.filled", symbolHigh: "circle.lefthalf.striped.horizontal",
                          value: item.contrast) { d.setContrast($0, for: dev.id) }
            }
            if dev.method == .software {
                Label("这台显示器不支持硬件调节，使用软件调暗：只能调暗，退出大肥鱼管家后恢复。", systemImage: "info.circle")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        }
    }
}

/// 亮度滑块：−  ━━━●━━  +  56%
struct BrightnessRow: View {
    let title: String
    let value: Double?
    let set: (Double) -> Void

    var body: some View {
        SliderRow(title: title, symbolLow: "sun.min", symbolHigh: "sun.max.fill", value: value, set: set)
    }
}

struct SliderRow: View {
    let title: String
    let symbolLow: String
    let symbolHigh: String
    let value: Double?
    let set: (Double) -> Void

    var body: some View {
        // 表单里一行 = 标题 + 右侧内容；滑块给固定宽度，否则会缩成很短一截
        // 读不到当前值（显示器不支持、还在检测）时不能按 −/+：那样是从 0 开始加减，
        // 点一下 + 会把屏幕直接设成最暗的一档，点 − 则是全黑
        let unknown = value == nil
        LabeledContent {
            HStack(spacing: 10) {
                Button { if let value { set(value - DisplayController.step) } } label: { Image(systemName: symbolLow) }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("调低一档")
                    .disabled(unknown).opacity(unknown ? 0.4 : 1)
                Slider(value: Binding(get: { value ?? 0 }, set: { set($0) }), in: 0...100)
                    .tint(Theme.amber)
                    .disabled(unknown)
                    .frame(width: 380)
                Button { if let value { set(value + DisplayController.step) } } label: { Image(systemName: symbolHigh) }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3).help("调高一档")
                    .disabled(unknown).opacity(unknown ? 0.4 : 1)
                Text(value.map { "\(Int($0.rounded()))%" } ?? "—")
                    .font(.geistMono(12)).foregroundStyle(Theme.ink2)
                    .frame(width: 40, alignment: .trailing)
            }
        } label: {
            Text(title)
        }
    }
}

/// 亮度键、快捷键、提示浮层
private struct DisplayKeysSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var d = model.display
        Section {
            Toggle(isOn: $d.keysEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("用键盘亮度键调节外接显示器")
                    Text("按亮度键（F1 / F2）时调节外接显示器，按住 ⌥⇧ 微调；内建屏和苹果显示器仍由系统调节。需要“辅助功能”权限。")
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
            if d.keysEnabled && !d.trusted {
                HStack(spacing: 10) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.warn)
                    Text("需要在“系统设置 › 隐私与安全性 › 辅助功能”中允许大肥鱼管家").font(.uiCallout)
                    Spacer()
                    Button("打开系统设置") { d.requestAccessibility() }
                    Button("重新检测") { d.updateKeyTap() }
                }
            }
            LabeledContent("调节哪台显示器") {
                LeafTabs(options: DisplayController.KeyTarget.allCases.map { ($0, $0.title) }, selection: $d.keyTarget)
            }
            LabeledContent("调亮快捷键") {
                HotKeyRecorder(combo: $d.upHotKey)
            }
            if let e = d.upHotKeyError { Text(e).font(.uiCaption).foregroundStyle(Theme.warn) }
            LabeledContent("调暗快捷键") {
                HotKeyRecorder(combo: $d.downHotKey)
            }
            if let e = d.downHotKeyError { Text(e).font(.uiCaption).foregroundStyle(Theme.warn) }
            Toggle(isOn: $d.showHUD) {
                Text("调节时在屏幕右上角显示亮度")
            }
        } header: {
            Text("亮度键与快捷键")
        } footer: {
            FootNote(L("没有亮度键的键盘可以设置快捷键；鼠标按键也可以在“鼠标增强”里设成调高 / 调低亮度。"))
        }
    }
}
