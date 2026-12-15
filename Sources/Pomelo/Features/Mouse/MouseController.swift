import AppKit
import ApplicationServices
import Observation
import PomeloCore

/// 鼠标增强：保存设置、检查“辅助功能”权限、启动 / 停止事件引擎、处理和 Mac Mouse Fix 的冲突。
@MainActor
@Observable
final class MouseController {
    private(set) var settings: MouseSettings
    /// 已获得“辅助功能”权限
    private(set) var trusted = AXIsProcessTrusted()
    /// 引擎正在接管鼠标
    private(set) var running = false
    /// Mac Mouse Fix 的后台程序正在运行（两者同时接管鼠标会冲突，这时大肥鱼管家先暂停）
    private(set) var mmfRunning = false
    private(set) var mmfInstalled = false
    /// 最近一次从 Mac Mouse Fix 导入的结果
    var importReport: MacMouseFixImport.Result?
    /// 给用户看的一句提示（停用 Mac Mouse Fix 的结果等）
    var notice: String?
    /// 设置页正在识别按键
    var capturingButton = false
    /// 正在停用 Mac Mouse Fix（launchctl 在后台跑，这期间按钮不能再点）
    private(set) var pausingMMF = false

    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private let sink = SystemEventSink()
    @ObservationIgnored private let performer: SystemActionPerformer
    @ObservationIgnored private let engine: MouseEngine
    @ObservationIgnored private var trustTimer: Timer?
    @ObservationIgnored private var started = false

    private static let defaultsKey = "mouseSettings"

    init(app: AppModel) {
        self.app = app
        performer = SystemActionPerformer(sink: sink)
        engine = MouseEngine(sink: sink, performer: performer)
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(MouseSettings.self, from: data) {
            settings = saved
        } else {
            settings = MouseSettings()
            // 第一次用：有 Mac Mouse Fix 的设置就直接导入（不会自动打开，用户确认后再开）
            if let r = MacMouseFixImport.load(base: settings) {
                settings = r.settings
                importReport = r
                save()
            }
        }
    }

    // MARK: 启动

    func start() {
        guard !started else { return }
        started = true
        let engine = engine
        performer.frontmostBundleID = { engine.frontmostBundleID }
        performer.pomeloAction = { [weak self] kind in
            MainActor.assumeIsolated { self?.runPomeloAction(kind) }
        }
        let display = app.display
        performer.brightnessHook = { up in display.handleExternalBrightness(up: up, fine: false, isDown: true) }
        engine.frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            engine.frontmostBundleID = id
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                guard id == MacMouseFixImport.helperBundleID else { return }
                MainActor.assumeIsolated { self?.update() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { engine.screensChanged() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    /// 按开关、权限、是否和 Mac Mouse Fix 冲突，启动或停止引擎
    func update() {
        trusted = AXIsProcessTrusted()
        mmfRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: MacMouseFixImport.helperBundleID).isEmpty
        mmfInstalled = mmfRunning || MacMouseFixImport.hasConfig
            || NSWorkspace.shared.urlForApplication(withBundleIdentifier: MacMouseFixImport.appBundleID) != nil
        engine.apply(settings)
        let shouldRun = settings.enabled && trusted && !mmfRunning
        if shouldRun && !engine.isRunning {
            running = engine.start()
        } else if !shouldRun && engine.isRunning {
            engine.stop()
            running = false
        } else {
            running = engine.isRunning
        }
        // 开着但还没授权：每隔一会儿查一次，授权后自动生效
        if settings.enabled && !trusted {
            if trustTimer == nil {
                trustTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if AXIsProcessTrusted() != self.trusted { self.update() }
                    }
                }
            }
        } else {
            trustTimer?.invalidate()
            trustTimer = nil
        }
    }

    // MARK: 修改设置

    func setEnabled(_ on: Bool) {
        settings.enabled = on
        save()
        if on && !AXIsProcessTrusted() { requestAccessibility() }
        update()
    }

    func toggleEnabled() { setEnabled(!settings.enabled) }

    func change(_ body: (inout MouseSettings) -> Void) {
        var s = settings
        body(&s)
        guard s != settings else { return }
        settings = s
        save()
        engine.apply(settings)
    }

    /// 除了总开关以外，有没有改过设置。恢复默认、导入会把这些整个换掉，改过的要先问一句
    var isCustomized: Bool {
        // 按键规则的 id 是随机生成的（默认那几条每次启动都不一样），只比内容
        func comparable(_ s: MouseSettings) -> MouseSettings {
            var s = s
            let fixed = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
            s.remaps = s.remaps.map { var r = $0; r.id = fixed; return r }
            return s
        }
        var defaults = MouseSettings()
        defaults.enabled = settings.enabled
        return comparable(settings) != comparable(defaults)
    }

    func resetToDefaults() {
        change {
            let enabled = $0.enabled
            $0 = MouseSettings()
            $0.enabled = enabled
        }
        importReport = nil
        notice = L("已恢复默认设置")
    }

    @discardableResult
    func importFromMacMouseFix() -> Bool {
        guard let r = MacMouseFixImport.load(base: settings) else {
            notice = L("没有找到 Mac Mouse Fix 的设置文件")
            return false
        }
        change { $0 = r.settings }
        importReport = r
        notice = nil
        return true
    }

    #if DEBUG
    /// 调试截图用：只改内存里的设置
    func settingsForDebug(_ body: (inout MouseSettings) -> Void) { body(&settings) }
    #endif

    private func save() {
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }

    // MARK: 权限

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Mac Mouse Fix

    /// 停掉 Mac Mouse Fix 的后台程序（本次登录有效；它是 launchd 常驻任务，直接退出会被立刻拉起）
    func pauseMacMouseFix() {
        guard !pausingMMF else { return }
        pausingMMF = true
        let target = "gui/\(getuid())/\(MacMouseFixImport.helperBundleID)"
        Task { [weak self] in
            // launchctl 卡住时最多要等 10 秒：不能在主线程上等，否则整个界面（连同正在接管的鼠标滚动）一起卡住
            let r = await Task.detached(priority: .userInitiated) {
                Shell.run("/bin/launchctl", ["bootout", target], timeout: 10)
            }.value
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: MacMouseFixImport.helperBundleID) {
                app.terminate()
            }
            // 等它真的退出再看结果
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard let self else { return }
            self.pausingMMF = false
            self.update()
            if self.mmfRunning {
                self.notice = L("没能停用 Mac Mouse Fix（\(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))）。请打开 Mac Mouse Fix，在“通用”里关闭“启用 Mac Mouse Fix”。")
            } else {
                self.notice = L("已停用 Mac Mouse Fix（到下次登录前有效）。要彻底不用它，在 Mac Mouse Fix 里关闭“启用 Mac Mouse Fix”，或在“应用卸载”里卸载它。")
            }
        }
    }

    func openMacMouseFix() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MacMouseFixImport.appBundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    // MARK: 识别按键

    /// 设置页里按一下鼠标按键来识别编号：识别期间暂停接管按键，否则按键会被引擎吞掉
    func setButtonsPaused(_ paused: Bool) {
        engine.buttonsPaused = paused
        capturingButton = paused
    }

    // MARK: 大肥鱼管家自己的动作

    private func runPomeloAction(_ kind: MouseAction.Kind) {
        switch kind {
        case .launcher: app.launcher.toggle(.root)
        case .clipboard: app.launcher.toggle(.clipboard)
        default: break
        }
    }

    // MARK: 状态文字

    var statusText: String {
        if !settings.enabled { return L("已关闭") }
        if !trusted { return L("等待授权") }
        if mmfRunning { return L("已暂停") }
        return running ? L("正在工作") : L("未启动")
    }
}
