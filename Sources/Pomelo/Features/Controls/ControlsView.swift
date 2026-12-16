import PomeloCore
import SwiftUI

/// “控制中心”页：保持唤醒、常用系统开关、音频输出 / 输入、最耗电的应用
struct ControlsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.controls
        VStack(spacing: 0) {
            ModuleHeader(section: .controls) { EmptyView() }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    KeepAwakeCard()
                    QuickActionsCard()
                    if let message = m.message {
                        Label(message, systemImage: "exclamationmark.triangle.fill").font(.uiCaption).foregroundStyle(Theme.warn)
                    }
                    HStack(alignment: .top, spacing: 14) {
                        AudioCard(input: false)
                        AudioCard(input: true)
                    }
                    EnergyCard()
                    FooterNote(L("保持唤醒是向系统登记的一个声明（和 caffeinate 一样），退出大肥鱼管家就自动失效；合上笔记本的盖子照样会睡。音频设备和音量改的是系统自己的声音设置。耗电按系统记在每个进程账上的能量算，只算得到当前用户的进程。"))
                }
                .padding(24)
            }
        }
        .whileOnScreen { visible in
            m.watch("page", visible)
            if visible { model.monitor.beginDetail() } else { model.monitor.endDetail() }
        }
    }
}

// MARK: - 保持唤醒

private struct KeepAwakeCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.controls
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                SymbolTile(symbol: "cup.and.saucer.fill", size: 30, color: Theme.amber)
                Text("保持唤醒").font(.geist(15, .semibold))
                if let mode = m.awakeMode {
                    Pill(text: mode.title, color: Theme.ok)
                    if let end = m.awakeUntil {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(L("还剩 \(KeepAwake.remainingText(until: end, now: context.date))"))
                                .font(.geistMono(12)).foregroundStyle(Theme.ink2)
                        }
                    } else {
                        Text("一直开着，直到手动关掉").font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                Spacer(minLength: 0)
                if m.awakeMode != nil {
                    Button(L("关掉")) { m.stopAwake() }.buttonStyle(StudioButtonStyle(kind: .secondary))
                }
            }
            HStack(spacing: 12) {
                awakeTile(.display, symbol: "sun.max.fill", detail: L("屏幕不变暗、不关，电脑也不睡。看资料、演示、挂着进度条的时候用"))
                awakeTile(.system, symbol: "bolt.fill", detail: L("电脑不睡，屏幕照常可以关。下载、跑任务、远程连着的时候用"))
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text("时长").font(.uiCallout).foregroundStyle(Theme.ink3)
                Picker("", selection: Binding(get: { m.awakeMinutes }, set: { m.setAwakeMinutes($0) })) {
                    ForEach(KeepAwake.durations, id: \.self) { minutes in
                        Text(KeepAwake.durationTitle(minutes)).tag(minutes ?? 0)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
            }
        }
        .padding(18)
        .studioCard()
    }

    private func awakeTile(_ mode: KeepAwakeMode, symbol: String, detail: String) -> some View {
        let m = model.controls
        let on = m.awakeMode == mode
        return Button { m.toggleAwake(mode) } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(on ? Theme.amber : Theme.ink3).frame(width: 24)
                VStack(alignment: .leading, spacing: 4) {
                    Text(mode.title).font(.geist(14, .semibold)).foregroundStyle(Theme.ink)
                    Text(detail).font(.uiCaption).foregroundStyle(Theme.ink3)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 16))
                    .foregroundStyle(on ? Theme.ok : Theme.ink3)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? Theme.amber.opacity(0.12) : Theme.rail.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(on ? Theme.amber.opacity(0.45) : Theme.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - 系统开关

private struct QuickActionsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.controls
        _ = m.appearanceTick   // 切了深浅色以后重新读
        let dark = m.isDarkMode
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SymbolTile(symbol: "switch.2", size: 30, color: Theme.blue)
                Text("常用开关").font(.geist(15, .semibold))
                Spacer(minLength: 0)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
                tile(dark ? L("深色模式") : L("浅色模式"), dark ? "moon.fill" : "sun.max.fill", on: dark, color: Theme.purple,
                     help: L("切换系统的深浅色（第一次会请求“自动化”权限）")) { m.toggleDarkMode() }
                if let muted = m.audio.outputMuted {
                    tile(muted ? L("已静音") : L("静音"), muted ? "speaker.slash.fill" : "speaker.wave.2.fill", on: muted, color: Theme.pink,
                         help: L("输出设备静音 / 取消静音")) { m.toggleMute(input: false) }
                }
                if let muted = m.audio.inputMuted {
                    tile(muted ? L("麦克风已关") : L("麦克风"), muted ? "mic.slash.fill" : "mic.fill", on: muted, color: Theme.danger,
                         help: L("输入设备静音 / 取消静音")) { m.toggleMute(input: true) }
                }
                tile(L("锁定屏幕"), "lock.fill", on: false, color: Theme.accent, help: nil) { SystemCommands.lockScreen() }
                tile(L("关闭显示器"), "display", on: false, color: Theme.blue, help: L("屏幕关掉，电脑不睡")) { SystemCommands.displaySleep() }
            }
        }
        .padding(18)
        .studioCard()
    }

    private func tile(_ title: String, _ symbol: String, on: Bool, color: Color, help: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(on ? color : Theme.ink2).frame(width: 20)
                Text(title).font(.geist(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? color.opacity(0.14) : Theme.rail.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? color.opacity(0.4) : Theme.line, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help ?? title)
    }
}

// MARK: - 音频

private struct AudioCard: View {
    @Environment(AppModel.self) private var model
    let input: Bool

    var body: some View {
        let m = model.controls
        let devices = input ? m.audio.inputs : m.audio.outputs
        let volume = input ? m.audio.inputVolume : m.audio.outputVolume
        let muted = input ? m.audio.inputMuted : m.audio.outputMuted
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SymbolTile(symbol: input ? "mic.fill" : "speaker.wave.2.fill", size: 30, color: input ? Theme.cyan : Theme.pink)
                Text(input ? L("音频输入") : L("音频输出")).font(.geist(15, .semibold))
                Spacer(minLength: 0)
            }
            if devices.isEmpty {
                Text(input ? L("没有输入设备（这台电脑没有麦克风，也没接着带麦克风的设备）") : L("没有输出设备"))
                    .font(.uiCaption).foregroundStyle(Theme.ink3).padding(.vertical, 6)
            } else {
                VStack(spacing: 2) {
                    ForEach(devices) { device in
                        AudioDeviceRow(device: device, input: input)
                    }
                }
                HStack(spacing: 10) {
                    Button { m.toggleMute(input: input) } label: {
                        Image(systemName: muteSymbol(muted: muted, volume: volume)).font(.system(size: 13, weight: .medium))
                            .foregroundStyle(muted == true ? Theme.danger : Theme.ink2).frame(width: 22)
                    }
                    .buttonStyle(.plain).disabled(muted == nil)
                    .help(muted == true ? L("取消静音") : L("静音"))
                    if let volume {
                        Slider(value: Binding(get: { Double(volume) }, set: { m.setVolume(Float($0), input: input) }), in: 0...1)
                            .controlSize(.small).tint(input ? Theme.cyan : Theme.pink)
                        Text("\(Int((volume * 100).rounded()))%").font(.geistMono(11)).foregroundStyle(Theme.ink3)
                            .frame(width: 38, alignment: .trailing)
                    } else {
                        Text("这个设备不能在电脑上调音量").font(.uiCaption).foregroundStyle(Theme.ink3)
                        Spacer(minLength: 0)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .studioCard()
    }

    private func muteSymbol(muted: Bool?, volume: Float?) -> String {
        if input { return muted == true ? "mic.slash.fill" : "mic.fill" }
        if muted == true { return "speaker.slash.fill" }
        guard let volume else { return "speaker.wave.2.fill" }
        return volume < 0.01 ? "speaker.fill" : volume < 0.34 ? "speaker.wave.1.fill" : volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

private struct AudioDeviceRow: View {
    @Environment(AppModel.self) private var model
    let device: AudioDevice
    let input: Bool
    @State private var hover = false

    var body: some View {
        let selected = input ? device.isDefaultInput : device.isDefaultOutput
        Button { model.controls.select(device, input: input) } label: {
            HStack(spacing: 10) {
                Image(systemName: device.symbol(input: input)).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Theme.accent : Theme.ink3).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: device.name).font(.uiCallout).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
                    let channels = input ? device.inputChannels : device.outputChannels
                    Text(verbatim: [device.transport.title, L("\(channels) 声道")].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.uiCaption2).foregroundStyle(Theme.ink3)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent) }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? Theme.accent.opacity(0.12) : (hover ? Theme.rail.opacity(0.6) : .clear)))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 能耗

private struct EnergyCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let snapshot = model.monitor.snapshot
        let sample = model.controls.sampleEnergy
        let apps = sample?.apps ?? snapshot?.topEnergy ?? []
        let systemWatts = sample?.watts ?? snapshot?.sensors.systemPower
        let top = max(apps.first?.power ?? 0, 0.5)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SymbolTile(symbol: "bolt.fill", size: 30, color: Theme.battery)
                Text("最耗电的应用").font(.geist(15, .semibold))
                Spacer(minLength: 0)
                if let watts = systemWatts {
                    Text(L("整机 \(ControlsFormat.watts(watts))")).font(.geistMono(12)).foregroundStyle(Theme.ink2)
                        .help(L("整机功耗（SMC 的传感器读数）"))
                }
            }
            if apps.isEmpty {
                Text(snapshot?.processes.isEmpty != false ? L("正在采样…") : L("现在没有哪个应用在明显耗电"))
                    .font(.uiCaption).foregroundStyle(Theme.ink3).padding(.vertical, 6)
            } else {
                VStack(spacing: 7) {
                    ForEach(apps) { app in
                        HStack(spacing: 10) {
                            Text(verbatim: app.name).font(.uiCallout).lineLimit(1).truncationMode(.middle)
                                .frame(width: 190, alignment: .leading)
                            MeterBar(fraction: min(1, app.power / top), color: Theme.battery, height: 5)
                            Text(ControlsFormat.watts(app.power)).font(.geistMono(11)).foregroundStyle(Theme.ink2)
                                .frame(width: 58, alignment: .trailing)
                            Text("CPU \(Int(app.cpu.rounded()))%").font(.geistMono(11)).foregroundStyle(Theme.ink3)
                                .frame(width: 72, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .padding(18)
        .studioCard()
    }
}

enum ControlsFormat {
    /// “0.42 W”“12.5 W”“118 W”
    static func watts(_ w: Double) -> String {
        w < 1 ? String(format: "%.2f W", w) : w < 100 ? String(format: "%.1f W", w) : String(format: "%.0f W", w)
    }
}
