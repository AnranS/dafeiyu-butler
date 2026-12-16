import AppKit
import Observation
import PomeloCore

/// “控制中心”：保持唤醒、音频设备和音量、几个常用的系统开关。
///
/// 音频状态只在有界面在看（控制中心页、菜单栏面板）时每秒读一次；没人看就不读。
/// 保持唤醒是向系统登记的一个声明，跟着进程走：退出大肥鱼管家就自动失效。
@MainActor
@Observable
final class ControlsModel {
    @ObservationIgnored unowned let app: AppModel

    // MARK: 音频

    private(set) var audio = AudioState()
    /// 正在拖音量滑块：这期间不拿读回来的值盖掉滑块（设备报回来的值会慢半拍）
    @ObservationIgnored private var draggingUntil = Date.distantPast
    @ObservationIgnored private var watchers = Set<String>()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var readToken = 0
    /// 调试截图用示例数据（不读本机、不改系统）
    @ObservationIgnored private(set) var sample = false
    /// 示例数据里的“最耗电的应用”和整机功耗
    private(set) var sampleEnergy: (apps: [AppEnergy], watts: Double)?

    // MARK: 保持唤醒

    /// 现在开着的是哪一种；nil：没开
    private(set) var awakeMode: KeepAwakeMode?
    /// 到什么时候自动关；nil：一直开着
    private(set) var awakeUntil: Date?
    /// 上次选的时长（分钟，0：一直开着），下次默认用它
    var awakeMinutes: Int {
        didSet { UserDefaults.standard.set(awakeMinutes, forKey: Self.minutesKey) }
    }
    @ObservationIgnored private var assertion: KeepAwakeAssertion?
    @ObservationIgnored private var awakeTimer: Timer?

    private static let minutesKey = "keepAwakeMinutes"

    init(app: AppModel) {
        self.app = app
        let saved = UserDefaults.standard.integer(forKey: Self.minutesKey)
        awakeMinutes = KeepAwake.durations.contains(saved == 0 ? nil : saved) ? saved : 0
        app.monitor.awakeColumn = { [weak self] in self?.menuBarColumn }
    }

    // MARK: 音频

    /// 有界面开始 / 不再看音频状态了（who：哪个界面）
    func watch(_ who: String, _ on: Bool) {
        if on { watchers.insert(who) } else { watchers.remove(who) }
        guard !sample else { return }
        if watchers.isEmpty {
            timer?.invalidate()
            timer = nil
        } else {
            refreshAudio()
            if timer == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.refreshAudio() }
                }
                t.tolerance = 0.2
                RunLoop.main.add(t, forMode: .common)
                timer = t
            }
        }
    }

    func refreshAudio() {
        guard !sample else { return }
        readToken += 1
        let token = readToken
        Task.detached(priority: .userInitiated) {
            let state = AudioState.read()
            await MainActor.run {
                guard token == self.readToken else { return }
                var next = state
                // 正在拖滑块：音量先用界面上的
                if Date() < self.draggingUntil {
                    next.outputVolume = self.audio.outputVolume ?? state.outputVolume
                    next.inputVolume = self.audio.inputVolume ?? state.inputVolume
                }
                if next != self.audio { self.audio = next }
            }
        }
    }

    func select(_ device: AudioDevice, input: Bool) {
        guard !sample else { return }
        if AudioDevices.setDefault(device.id, input: input) {
            for i in audio.devices.indices {
                if input { audio.devices[i].isDefaultInput = audio.devices[i].id == device.id }
                else { audio.devices[i].isDefaultOutput = audio.devices[i].id == device.id }
            }
        }
        refreshAudio()
    }

    func setVolume(_ value: Float, input: Bool) {
        let v = max(0, min(1, value))
        if input { audio.inputVolume = v } else { audio.outputVolume = v }
        guard !sample, let device = input ? audio.defaultInput : audio.defaultOutput else { return }
        draggingUntil = Date().addingTimeInterval(0.6)
        AudioDevices.setVolume(v, device: device.id, input: input)
        // 把音量调上来的时候顺手取消静音，和键盘上的音量键一样
        if v > 0, (input ? audio.inputMuted : audio.outputMuted) == true, AudioDevices.setMuted(false, device: device.id, input: input) {
            if input { audio.inputMuted = false } else { audio.outputMuted = false }
        }
    }

    func toggleMute(input: Bool) {
        guard !sample, let device = input ? audio.defaultInput : audio.defaultOutput,
              let muted = input ? audio.inputMuted : audio.outputMuted else { return }
        if AudioDevices.setMuted(!muted, device: device.id, input: input) {
            if input { audio.inputMuted = !muted } else { audio.outputMuted = !muted }
        }
        refreshAudio()
    }

    // MARK: 保持唤醒

    /// 开（或者换一种、换个时长）。minutes 为 0：一直开着
    func startAwake(_ mode: KeepAwakeMode, minutes: Int? = nil) {
        let minutes = minutes ?? awakeMinutes
        stopAwake()
        if minutes != awakeMinutes { awakeMinutes = minutes }
        if !sample {
            guard let a = KeepAwakeAssertion(mode: mode) else { return }
            assertion = a
        }
        awakeMode = mode
        if minutes > 0 {
            let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
            awakeUntil = end
            if !sample {
                let t = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in
                    Task { @MainActor in self?.stopAwake() }
                }
                RunLoop.main.add(t, forMode: .common)
                awakeTimer = t
            }
        }
        app.monitor.renderMenuBar()
    }

    func stopAwake() {
        awakeTimer?.invalidate()
        awakeTimer = nil
        assertion?.release()
        assertion = nil
        let was = awakeMode != nil
        awakeMode = nil
        awakeUntil = nil
        if was { app.monitor.renderMenuBar() }
    }

    func toggleAwake(_ mode: KeepAwakeMode) {
        if awakeMode == mode { stopAwake() } else { startAwake(mode) }
    }

    /// 换时长：开着的话按新的时长重新计时
    func setAwakeMinutes(_ minutes: Int) {
        awakeMinutes = minutes
        if let mode = awakeMode { startAwake(mode, minutes: minutes) }
    }

    /// 菜单栏上那一列：开着的时候显示“常亮 / 不睡”和还剩多久
    var menuBarColumn: (top: String, bottom: String)? {
        guard let mode = awakeMode else { return nil }
        let top = mode == .display ? L("常亮") : L("不睡")
        guard let end = awakeUntil else { return (top, "∞") }
        let minutes = max(0, Int((end.timeIntervalSinceNow / 60).rounded(.up)))
        return (top, minutes >= 60 ? String(format: "%d:%02d", minutes / 60, minutes % 60) : "\(minutes)m")
    }

    // MARK: 系统开关

    var isDarkMode: Bool { SystemCommands.isDarkMode }

    /// 切换系统的深浅色（通过“系统事件”，第一次会请求“自动化”权限）
    func toggleDarkMode() {
        guard !sample else { return }
        SystemCommands.systemEvents("tell appearance preferences to set dark mode to not dark mode") { [weak self] ok, _ in
            guard let self else { return }
            self.message = ok ? nil : L("需要在“系统设置 › 隐私与安全性 › 自动化”里允许大肥鱼管家控制“系统事件”")
            self.appearanceTick += 1
        }
    }

    /// 系统外观变了（让界面重新读 isDarkMode）
    private(set) var appearanceTick = 0
    /// 上一个操作没成的原因（显示在页面上）
    var message: String?

    // MARK: 示例数据

    func loadSample() {
        sample = true
        timer?.invalidate()
        timer = nil
        audio = AudioState(devices: [
            AudioDevice(id: 1, uid: "builtin-speaker", name: L("Mac Studio 扬声器"), transport: .builtIn, outputChannels: 2),
            AudioDevice(id: 2, uid: "studio-display", name: L("Studio Display 扬声器"), transport: .usb, outputChannels: 8, isDefaultOutput: true),
            AudioDevice(id: 3, uid: "airpods", name: "AirPods Pro", transport: .bluetooth, outputChannels: 2, inputChannels: 1),
            AudioDevice(id: 4, uid: "hdmi", name: "DELL U2723QE", transport: .displayPort, outputChannels: 2),
            AudioDevice(id: 5, uid: "studio-display-mic", name: L("Studio Display 麦克风"), transport: .usb, inputChannels: 1, isDefaultInput: true),
        ], outputVolume: 0.42, inputVolume: 0.7, outputMuted: false, inputMuted: false)
        sampleEnergy = ([
            AppEnergy(name: "Xcode", appPath: nil, power: 6.4, cpu: 182),
            AppEnergy(name: "Safari", appPath: nil, power: 2.1, cpu: 41),
            AppEnergy(name: "Final Cut Pro", appPath: nil, power: 1.3, cpu: 26),
            AppEnergy(name: "Music", appPath: nil, power: 0.32, cpu: 4),
            AppEnergy(name: "Terminal", appPath: nil, power: 0.12, cpu: 2),
        ], 38.6)
        awakeMinutes = 60
        startAwake(.display, minutes: 60)
    }
}
