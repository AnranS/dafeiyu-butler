import AppKit
import DafeiyuFanKit
import Observation
import PomeloCore
import SwiftUI

/// 风扇控制能不能用；不能用时说明为什么
enum FanControlAvailability: Equatable {
    case ready
    /// 被动散热的 Mac（MacBook Air 等）
    case noFans
    /// App 包里没有服务（开发时直接跑可执行文件）
    case missingFromBundle
    /// 临时签名的构建
    case adHocBuild
    case needsInstall
    case needsApproval
    case connecting
    case failed(String)
}

extension FanMode {
    var title: String {
        switch self {
        case .auto: return L("自动")
        // 和声音的“静音”（Mute）同字不同义，英文单独写
        case .quiet: return L10n.isEnglish ? "Quiet" : "静音"  // l10n:keep
        case .balanced: return L("均衡")
        case .performance: return L("强力散热")
        case .custom: return L("自定义")
        case .manual: return L("手动")
        }
    }

    /// 地方小的时候（菜单栏面板）
    var shortTitle: String { self == .performance ? L("强力") : title }

    var detail: String {
        switch self {
        case .auto: return L("macOS 自己管风扇，大肥鱼管家不碰。")
        case .quiet: return L("60°C 以前贴着最低转速，适合写代码、看文档。")
        case .balanced: return L("温度上来后比系统早一点、多一点转起来。")
        case .performance: return L("一开始就转得比较快，72°C 拉满，适合长时间编译、渲染。")
        case .custom: return L("用你自己画的曲线：最热的 CPU / GPU 温度 → 风扇转速。")
        case .manual: return L("每台风扇一个固定转速，不跟着温度变；到设定的时间自动交还给 macOS。")
        }
    }
}

/// 风扇控制：用户选的模式、曲线、手动转速（存在偏好里），和服务的连接、每 2 秒一次的控制回路。
///
/// 只有非自动模式才跑定时器；自动模式下什么都不跑。菜单栏面板、监控页、设置页都绑同一个模型：
/// mode / availableModes / setMode(_:) / caption / availability。
@MainActor
@Observable
final class FanControlModel {
    unowned let app: AppModel
    @ObservationIgnored private let d = UserDefaults.standard

    private enum Key {
        static let mode = "fanMode", curve = "fanCustomCurve", manual = "fanManualPercents"
        static let linked = "fanManualLinked", delay = "fanHandBackMinutes"
        /// 给命令行 dafeiyu fans 看的：服务登记状态、现在真正在跑的模式
        static let service = "fanServiceState", active = "fanActiveMode", updated = "fanStateUpdatedAt"
    }

    // MARK: 用户的选择

    /// 现在的模式。服务不能用时一直是自动（偏好里存的上次的选择不动，下次服务能用时再接着用）
    private(set) var mode: FanMode = .auto
    /// 自定义曲线（没画过时是均衡预设的一份拷贝）
    private(set) var customCurve: FanCurve
    /// 手动模式每台风扇的百分比（0 = 最低转速，100 = 最高转速）
    private(set) var manualPercents: [Int: Double]
    var manualLinked: Bool { didSet { d.set(manualLinked, forKey: Key.linked) } }
    var handBackDelay: FanHandBackDelay {
        didSet {
            d.set(handBackDelay.rawValue, forKey: Key.delay)
            loop?.handBackDelay = handBackDelay
            remaining = loop?.remaining(now: Self.uptime)
        }
    }

    // MARK: 运行状态

    private(set) var serviceState: FanServiceState = .notInstalled
    private(set) var connecting = false
    /// 服务确认现在是我们在控制
    private(set) var controlling = false
    private var handBackUnconfirmed = false
    /// 风扇读数（服务回的；服务没连上时是本机只读读到的）
    private(set) var fans: [FanReading] = []
    /// 最热的 CPU / GPU 温度
    private(set) var hottest: Double?
    /// 过热保护正在拉满
    private(set) var overriding = false
    /// 服务确认的目标转速
    private(set) var targets: [FanTarget] = []
    private(set) var errorMessage: String?
    /// 正在安装 / 卸载
    private(set) var busy = false
    /// 手动模式还有多久交还
    private(set) var remaining: TimeInterval?
    /// 调试截图用的示例数据（不连服务、不跑定时器）
    private(set) var sampleMode = false

    @ObservationIgnored private var loop: FanControlLoop?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var tickInFlight = false
    @ObservationIgnored private lazy var client = FanHelperClient(requirement: FanServiceManager.helperRequirement)
    /// 连接被拒时重新登记服务：每次启动最多一次
    @ObservationIgnored private var recoveryTried = false
    @ObservationIgnored private var connected = false
    @ObservationIgnored private var lastSent: [FanTarget] = []
    @ObservationIgnored private var asleep = false
    @ObservationIgnored private var failures = 0
    /// 服务自己交还后（超时、重启）自动重新接管的时间：10 分钟内最多 3 次
    @ObservationIgnored private var retakes: [TimeInterval] = []
    @ObservationIgnored private let sensors = SensorBox()
    @ObservationIgnored private var started = false

    static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(app: AppModel) {
        self.app = app
        customCurve = FanCurve.decode(d.data(forKey: Key.curve)) ?? FanPresets.balanced
        let stored = (d.dictionary(forKey: Key.manual) as? [String: Double]) ?? [:]
        manualPercents = Dictionary(uniqueKeysWithValues: stored.compactMap { k, v in Int(k).map { ($0, v) } })
        manualLinked = d.object(forKey: Key.linked) as? Bool ?? true
        handBackDelay = FanHandBackDelay(rawValue: d.object(forKey: Key.delay) as? Int ?? 30) ?? .half
    }

    // MARK: 给界面用的

    /// 菜单栏面板、监控页列出的模式：自动 / 静音 / 均衡 / 强力散热 / 手动。
    /// “自定义”只在正用着时列出来（曲线在 设置 › 风扇 里画、选；面板里一排放六个太挤）
    var availableModes: [FanMode] {
        FanMode.allCases.filter { $0 != .custom || mode == .custom }
    }

    var hasFans: Bool { !fans.isEmpty }

    /// 菜单栏面板、监控页要不要放风扇控制：有风扇，而且这个构建能装服务
    /// （临时签名或没打包服务的构建只在 设置 › 风扇 里说明原因，不在面板里放一排灰掉的按钮）
    var showsControls: Bool {
        hasFans && (sampleMode || (serviceState != .adHocBuild && serviceState != .missingFromBundle))
    }

    var availability: FanControlAvailability {
        if sampleMode, serviceState == .enabled { return .ready }
        switch serviceState {
        case .missingFromBundle: return .missingFromBundle
        case .adHocBuild: return .adHocBuild
        case .notInstalled: return .needsInstall
        case .requiresApproval: return .needsApproval
        case .enabled: break
        }
        if started && fans.isEmpty && sensors.checked { return .noFans }
        if connecting { return .connecting }
        if let errorMessage, !connected { return .failed(errorMessage) }
        return .ready
    }

    /// 可以选非自动的模式
    var isAvailable: Bool {
        if busy { return false }
        switch availability {
        case .ready, .connecting: return true
        default: return false
        }
    }

    /// 不能用时的一句话说明
    var availabilityMessage: String? {
        switch availability {
        case .ready: return nil
        case .noFans: return L("这台 Mac 没有风扇（被动散热）")
        case .missingFromBundle: return L("这个构建里没有风扇控制服务（直接运行的开发版）")
        case .adHocBuild: return L("临时签名的构建无法安装风扇控制服务，请使用带开发者签名的完整版")
        case .needsInstall: return L("要先在 设置 › 风扇 里安装风扇控制服务")
        case .needsApproval: return L("需要在 系统设置 › 登录项 中允许")
        case .connecting: return L("正在连接风扇控制服务…")
        case .failed(let message): return message
        }
    }

    /// 一句话说现在的模式在做什么
    var caption: String {
        if let message = availabilityMessage { return message }
        if let errorMessage { return errorMessage }
        if !controlling, mode != .auto || handBackUnconfirmed { return L("正在确认风扇控制状态…") }
        if overriding, let t = hottest {
            return L("最热 \(Int(t.rounded()))°C，临时拉满散热；降到 85°C 以下 30 秒后恢复")
        }
        let rpm = targets.map { $0.rpm.formatted() }.joined(separator: " / ")
        switch mode {
        case .auto:
            return L("macOS 在控制风扇")
        case .quiet, .balanced, .performance, .custom:
            guard let t = hottest, !rpm.isEmpty else { return L("正在接管：\(mode.title)曲线") }
            return L("\(mode.title)曲线已接管：最热 \(Int(t.rounded()))°C，目标 \(rpm) RPM")
        case .manual:
            if let left = remaining { return L("手动 \(rpm.isEmpty ? "" : rpm + " RPM")，\(Self.duration(left))后交还给 macOS") }
            return L("手动 \(rpm.isEmpty ? "" : rpm + " RPM")，不自动交还")
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded(.up))
        return minutes >= 60 ? L("\(minutes / 60) 小时 \(minutes % 60) 分钟") : L("\(max(1, minutes)) 分钟")
    }

    func curve(for mode: FanMode) -> FanCurve { mode.presetCurve ?? customCurve }

    /// 手动模式某台风扇现在的百分比（没设过的跟第一台一样，都没设过是 50%）
    func manualPercent(_ fan: Int) -> Double {
        manualPercents[fan] ?? manualPercents.sorted { $0.key < $1.key }.first?.value ?? 50
    }

    // MARK: 启动

    func start() {
        guard !started else { return }
        started = true
        // 退出时让服务交还（连接一断服务也会交还，这里是为了更快、并且记下原因是“App 退出”）
        AppDelegate.willTerminateHandler = { [weak self] in
            MainActor.assumeIsolated { self?.handBackForQuit() }
        }
        refreshService()
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemWillSleep() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshService() }
        }
        // 本机只读读一次风扇（有没有风扇、范围），不用等服务
        Task {
            let s = await sensors.read()
            if fans.isEmpty {
                fans = (s?.fans ?? []).map { FanReading(index: $0.index, actual: $0.rpm, min: $0.minRPM, max: $0.maxRPM) }
            }
            // 上次选的不是自动：服务能用就接着用
            let stored = FanMode(rawValue: d.string(forKey: Key.mode) ?? "") ?? .auto
            if stored != .auto, serviceState == .enabled, !fans.isEmpty {
                mode = stored
                activate()
            }
            publishForCLI()
        }
    }

    func refreshService() {
        guard !sampleMode else { return }
        let s = FanServiceManager.state()
        if s != serviceState {
            serviceState = s
            if s != .enabled { connected = false }
            publishForCLI()
        }
        // 服务被停用 / 卸载了：服务那边已经交还，这边也停下
        if s != .enabled, loop != nil {
            stopLoop()
            mode = .auto
        }
    }

    // MARK: 用户操作

    func setMode(_ newMode: FanMode) {
        if sampleMode {
            mode = newMode
            return
        }
        errorMessage = nil
        if newMode == .auto {
            mode = .auto
            d.set(FanMode.auto.rawValue, forKey: Key.mode)
            deactivate(reason: .requested)
            return
        }
        refreshService()
        guard isAvailable else {
            errorMessage = availabilityMessage
            return
        }
        mode = newMode
        d.set(newMode.rawValue, forKey: Key.mode)
        retakes = []
        activate()
    }

    /// 拖手动滑杆：commit 为 false 时只改界面上的数，松手（commit）才写进服务
    func setManualPercent(_ percent: Double, fan: Int, commit: Bool) {
        manualPercents = FanMath.settingManual(percent, fan: fan, in: manualPercents, linked: manualLinked, fans: fans.map(\.index))
        guard commit else { return }
        d.set(Dictionary(uniqueKeysWithValues: manualPercents.map { ("\($0.key)", $0.value) }), forKey: Key.manual)
        loop?.manualPercents = manualPercents
        if mode == .manual { tick() }
    }

    func setCustomCurve(_ curve: FanCurve) {
        customCurve = curve
        d.set(curve.encoded(), forKey: Key.curve)
        if mode == .custom { loop?.curve = curve }
    }

    /// 把某个预设复制成自定义曲线（在它的基础上改）
    func copyToCustom(_ source: FanMode) {
        setCustomCurve(curve(for: source))
        if mode.isCurve, mode != .custom { setMode(.custom) }
    }

    // MARK: 服务的安装 / 卸载

    func install() {
        busy = true
        defer { busy = false }
        errorMessage = nil
        do {
            try FanServiceManager.register()
        } catch {
            errorMessage = L("安装失败：\(error.localizedDescription)")
        }
        recoveryTried = false
        refreshService()
    }

    func reinstall() {
        busy = true
        errorMessage = nil
        let wasMode = mode
        let release = deactivate(reason: .requested)
        Task {
            if let release, !(await release.value) {
                busy = false
                mode = .auto
                d.set(mode.rawValue, forKey: Key.mode)
                return
            }
            try? await FanServiceManager.unregister()
            do {
                try FanServiceManager.register()
            } catch {
                errorMessage = L("重新安装失败：\(error.localizedDescription)")
            }
            client.invalidate()
            recoveryTried = false
            connected = false
            busy = false
            refreshService()
            if wasMode != .auto, serviceState == .enabled { setMode(wasMode) }
        }
    }

    func uninstall() {
        busy = true
        errorMessage = nil
        mode = .auto
        d.set(FanMode.auto.rawValue, forKey: Key.mode)
        let release = deactivate(reason: .requested)
        Task {
            // 注销会阻止 launchd 拉起服务重试，必须先确认交还。
            if let release, !(await release.value) {
                busy = false
                return
            }
            do {
                try await FanServiceManager.unregister()
            } catch {
                errorMessage = L("卸载失败：\(error.localizedDescription)")
            }
            client.invalidate()
            connected = false
            busy = false
            refreshService()
        }
    }

    func openApproval() { FanServiceManager.openApproval() }

    // MARK: 控制回路

    private func activate() {
        var l = FanControlLoop(mode: mode, curve: curve(for: mode), manualPercents: manualPercents, handBackDelay: handBackDelay)
        l.start(now: Self.uptime)
        loop = l
        lastSent = []
        failures = 0
        remaining = l.remaining(now: Self.uptime)
        if timer == nil {
            let t = Timer(timeInterval: FanSafety.controlInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            t.tolerance = 0.2
            // .common：菜单栏面板开着、拖滑杆时也照常跑
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        tick()
        publishForCLI()
    }

    private func stopLoop() {
        timer?.invalidate()
        timer = nil
        loop = nil
        overriding = false
        remaining = nil
        targets = []
        lastSent = []
    }

    /// 停下控制回路并让服务交还（只有我们在控制或正要接管时才发，别的工具在控制时不去动它）
    @discardableResult
    private func deactivate(reason: FanHandBackReason) -> Task<Bool, Never>? {
        let needsRelease = loop != nil || controlling || handBackUnconfirmed ||
            FileManager.default.fileExists(atPath: FanService.ownershipMarker)
        stopLoop()
        controlling = false
        publishForCLI()
        guard needsRelease, serviceState == .enabled else { return nil }
        handBackUnconfirmed = true
        return Task {
            let result = await client.restoreAuto(reason)
            guard loop == nil, serviceState == .enabled else { return false }
            let pending = Self.message(for: FanControlError(.handBackFailed))
            switch result {
            case .success(let status) where !status.handBackPending && !status.controlling && status.error == nil:
                handBackUnconfirmed = false
                if errorMessage == pending { errorMessage = nil }
                return true
            case .success:
                errorMessage = pending
            case .failure(let failure):
                errorMessage = Self.message(for: failure)
            }
            return false
        }
    }

    /// App 自己判断要交还（定时到了、读不到温度、出错）：回到自动，记下来，发通知
    private func finish(_ reason: FanHandBackReason, message: String? = nil) {
        deactivate(reason: reason)
        mode = .auto
        d.set(FanMode.auto.rawValue, forKey: Key.mode)
        switch reason {
        case .timer:
            notify(L("正在将风扇交还给 macOS"), L("手动转速到了设定的时间。要一直用手动，在 设置 › 风扇 里把“交还给 macOS”设成“不自动交还”。"))
        case .missingTemperature:
            notify(L("正在将风扇交还给 macOS"), L("连续 30 秒读不到 CPU / GPU 温度，没法安全地按曲线调转速。"))
        case .overheat:
            notify(L("温度过高，风扇已交还给 macOS"), L("风扇控制服务读到 CPU / GPU 连续几秒在 100°C 以上，交给 macOS 全力散热。"))
        default:
            if let message {
                errorMessage = message
                notify(L("风扇控制停止了"), message)
            }
        }
    }

    func tick() {
        guard loop != nil, !tickInFlight, !asleep, !sampleMode else { return }
        tickInFlight = true
        Task {
            defer { tickInFlight = false }
            if !connected {
                guard await connect() else { return }
            }
            guard loop != nil else { return }
            let s = await sensors.read()
            let local = [s?.cpuMax ?? s?.cpu, s?.gpu].compactMap { $0 }.filter(FanSafety.plausible).max()
            hottest = local ?? hottest
            guard var l = loop else { return }
            let now = Self.uptime
            let decision = l.step(now: now, hottest: local, fans: fans.map(\.limits))
            loop = l
            remaining = l.remaining(now: now)
            switch decision {
            case .wait:
                if controlling { handle(await client.heartbeat()) }
            case .handBack(let reason):
                finish(reason, message: reason == .error ? L("风扇的最低 / 最高转速读不到，不接管") : nil)
            case .apply(let wanted, let over):
                if over != overriding { overriding = over }
                if l.justOverheated {
                    notify(L("温度过高，风扇已拉满"), L("最热的 CPU / GPU 到了 \(Int((local ?? 95).rounded()))°C，先把风扇拉到最高；降到 85°C 以下 30 秒后回到原来的设置。"))
                }
                let changed = wanted != lastSent || !controlling
                handle(changed ? await client.setTargets(wanted) : await client.heartbeat())
            }
        }
    }

    /// 第一次连服务：问一下状态（协议版本、风扇范围）。被拒时重新登记一次服务
    private func connect() async -> Bool {
        connecting = true
        defer { connecting = false }
        var result = await client.status()
        if case .failure(.rejected) = result, await recover() { result = await client.status() }
        if case .success(let s) = result, s.protocolVersion != FanService.protocolVersion, await recover() {
            result = await client.status()
        }
        switch result {
        case .success(let s) where s.protocolVersion == FanService.protocolVersion:
            connected = true
            errorMessage = nil
            absorb(s)
            guard !s.fans.isEmpty else {
                stopAfterFailure(Self.message(for: s.error ?? FanControlError(.noFans)))
                return false
            }
            return true
        case .success:
            stopAfterFailure(L("风扇控制服务的版本和 App 对不上，到 设置 › 风扇 点“重新安装”"))
            return false
        case .failure(let f):
            stopAfterFailure(Self.message(for: f))
            return false
        }
    }

    /// 连接被拒（升级后旧服务还活着、签名对不上）：服务还登记着、没被你停用时，重新登记一次
    private func recover() async -> Bool {
        guard !recoveryTried, FanServiceManager.state() == .enabled else { return false }
        recoveryTried = true
        client.invalidate()
        try? await FanServiceManager.unregister()
        do { try FanServiceManager.register() } catch { return false }
        refreshService()
        return serviceState == .enabled
    }

    /// 连不上：停下回到自动（偏好里的选择不动，下次启动服务能用时再接着用）
    private func stopAfterFailure(_ message: String) {
        stopLoop()
        controlling = false
        mode = .auto
        errorMessage = message
        publishForCLI()
    }

    private func absorb(_ s: FanHelperStatus) {
        if !s.fans.isEmpty, s.fans != fans { fans = s.fans }
        if hottest == nil { hottest = s.hottest }
    }

    private func handle(_ result: Result<FanHelperStatus, FanHelperClient.Failure>) {
        guard loop != nil else { return }
        switch result {
        case .failure(let f):
            controlling = false
            connected = false
            failures += 1
            // 断了、超时：服务那边会自己交还；连续 3 次连不上就不再试
            if f == .rejected || failures >= 3 { stopAfterFailure(Self.message(for: f)) }
        case .success(let s):
            failures = 0
            absorb(s)
            if s.handBackPending {
                finish(.error, message: Self.message(for: FanControlError(.handBackFailed)))
                return
            }
            if let e = s.error {
                if e.code == .sleeping { return }
                controlling = false
                finish(.error, message: Self.message(for: e))
                return
            }
            if s.ownedByCaller {
                handBackUnconfirmed = false
                if !controlling { controlling = true; publishForCLI() }
                lastSent = s.targets
                if s.targets != targets { targets = s.targets }
                return
            }
            // 服务说现在不是我们在控制：它自己交还过了
            let wasControlling = controlling
            controlling = false
            lastSent = []
            guard wasControlling else { return }
            if s.lastHandBack?.reason == .overheat {
                finish(.overheat)
                return
            }
            // 心跳超时、服务重启：用户的模式还开着，下一次重新接管（10 分钟内最多 3 次）
            let now = Self.uptime
            retakes = retakes.filter { now - $0 < 600 } + [now]
            if retakes.count > 3 { finish(.error, message: L("风扇控制服务反复交还给 macOS，已停止接管")) }
        }
    }

    // MARK: 睡眠、退出

    private func systemWillSleep() {
        asleep = true
        // 服务那边睡前会自己交还；这边停下计时，醒来再接着
        timer?.invalidate()
        timer = nil
        controlling = false
        lastSent = []
    }

    private func systemDidWake() {
        asleep = false
        guard loop != nil else { return }
        // 等几秒，让传感器先有新读数；用户的模式还开着才重新接管
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, var l = self.loop, !self.asleep else { return }
                l.resume(now: Self.uptime)
                self.loop = l
                self.activateTimerOnly()
                self.tick()
            }
        }
    }

    private func activateTimerOnly() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: FanSafety.controlInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// App 要退出：同步让服务交还（最多等 1.5 秒；等不到连接一断服务也会交还）。偏好里的模式不动，下次启动接着用
    func handBackForQuit() {
        guard loop != nil || controlling, !sampleMode else { return }
        timer?.invalidate()
        timer = nil
        client.restoreAutoBlocking(.appQuit, timeout: 1.5)
        controlling = false
    }

    // MARK: 其他

    private func notify(_ title: String, _ body: String) {
        app.notifier.post(id: "fan-\(UUID().uuidString)", title: title, body: body, url: "dafeiyu://settings?tab=fans")
    }

    /// 命令行 dafeiyu fans 读这几项（它连不了服务，也查不了 SMAppService）
    private func publishForCLI() {
        guard !sampleMode else { return }
        d.set(serviceState.rawValue, forKey: Key.service)
        d.set(controlling || loop != nil ? mode.rawValue : FanMode.auto.rawValue, forKey: Key.active)
        d.set(Date(), forKey: Key.updated)
    }

    static func message(for f: FanHelperClient.Failure) -> String {
        switch f {
        case .rejected: return L("风扇控制服务拒绝了连接（可能是更新后旧服务还在运行，或签名对不上），到 设置 › 风扇 点“重新安装”")
        case .interrupted: return L("风扇控制服务断开了，尚未确认 macOS 是否已接管")
        case .timeout: return L("风扇控制服务没有响应，尚未确认 macOS 是否已接管")
        case .invalidReply: return L("风扇控制服务的回复看不懂，到 设置 › 风扇 点“重新安装”")
        }
    }

    static func message(for e: FanControlError) -> String {
        let fan = e.fan.map { L("风扇 \($0 + 1)") } ?? L("风扇")
        switch e.code {
        case .smcUnavailable: return L("打不开 SMC，读不了风扇")
        case .notPrivileged: return L("风扇控制服务没有写 SMC 的权限")
        case .noFans: return L("这台 Mac 没有风扇（被动散热）")
        case .invalidRange: return L("\(fan)的最低 / 最高转速读不到或不合理，为了安全不接管")
        case .modeRejected: return L("这台 Mac 不让切换\(fan)到手动（固件拒绝），已交还给 macOS")
        case .unlockTimeout: return L("等了 10 秒系统还是没让出\(fan)的控制，已交还给 macOS")
        case .modeNotConfirmed:
            let message = L("未能确认\(fan)处于手动模式，已交还给 macOS")
            return e.detail.map { message + " (\($0))" } ?? message
        case .targetNotConfirmed: return L("\(fan)没有收下目标转速，已交还给 macOS")
        case .writeFailed: return L("写 SMC 失败（\(e.detail ?? "")），已交还给 macOS")
        case .unsupportedType: return L("\(fan)的数据格式不认识，不接管")
        case .sleeping: return L("系统正在睡眠")
        case .badRequest: return L("风扇控制服务不认这个请求（版本不一致？），到 设置 › 风扇 点“重新安装”")
        case .handBackFailed: return L("尚未确认 macOS 已接管风扇，服务会每秒重试")
        case .aborted: return L("已取消")
        }
    }

    #if DEBUG
    /// 调试截图：两台风扇、均衡曲线，像服务已经装好在控制的样子（不连服务、不跑定时器、不写偏好）
    func loadSample(mode sample: FanMode = .balanced, service: FanServiceState = .enabled) {
        sampleMode = true
        started = true
        serviceState = service
        connected = true
        controlling = sample != .auto
        fans = [FanReading(index: 0, actual: 2386, target: 2400, min: 1200, max: 5800, manual: true),
                FanReading(index: 1, actual: 2514, target: 2520, min: 1300, max: 6100, manual: true)]
        hottest = 68
        manualPercents = [0: 26, 1: 26]
        targets = sample == .auto ? [] : fans.compactMap { f in
            FanMath.clampTarget(FanMath.rpm(percent: 26, limits: f.limits), limits: f.limits).map { FanTarget(fan: f.index, rpm: $0) }
        }
        remaining = sample == .manual ? 23 * 60 : nil
        customCurve = FanCurve([FanCurvePoint(40, 0), FanCurvePoint(58, 15), FanCurvePoint(70, 40), FanCurvePoint(80, 75), FanCurvePoint(88, 100)])
        mode = service == .enabled ? sample : .auto
    }
    #endif
}

/// 本机只读的传感器读数（在自己的串行队列上读，不占主线程；SMCReader 第一次要枚举所有键，约 0.2 秒）
private final class SensorBox: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.pomelo.cleaner.fan.sensors", qos: .utility)
    private var reader: SMCReader?
    private let lock = NSLock()
    private var didCheck = false

    var checked: Bool { lock.lock(); defer { lock.unlock() }; return didCheck }

    func read() async -> SensorStat? {
        await withCheckedContinuation { continuation in
            queue.async {
                if self.reader == nil { self.reader = SMCReader() }
                let r = self.reader.flatMap { $0.isAvailable ? $0.read() : nil }
                self.lock.lock()
                self.didCheck = true
                self.lock.unlock()
                continuation.resume(returning: r)
            }
        }
    }
}
