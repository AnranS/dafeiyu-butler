import Foundation
import PomeloCore

/// 系统负载提醒（CPU 占用、CPU 温度、内存、启动盘）和过热降频提醒。
/// 每次采样喂一遍（菜单栏监控关着、但开了任何一项负载提醒时，后台也照常采样），到了条件交给 Notifier 发通知。
/// 什么时候算“到了”见 SustainedAlert：连续 30 秒不低于上限才提醒；回落到上限 - 2 以下并保持 30 秒才会再提醒；
/// 开了“每 5 分钟再提醒”时，一直高着就每 5 分钟提醒一次。
/// 过热降频不靠采样：听系统的散热状态变化通知（菜单栏监控关着也能提醒，不花 CPU），一到“偏高，可能降频”就提醒，
/// 回落后保持 5 分钟以上、再热起来才会再提醒
@MainActor
final class MonitorAlerts {
    unowned let app: AppModel
    private var states: [LoadAlertKind: SustainedAlert] = [:]
    /// 上次用的上限和“重复提醒”：改了就从头计时
    private var configs: [LoadAlertKind: (limit: Double, repeats: Bool)] = [:]
    private var thermal = SustainedAlert(hold: 0, margin: 0.5, rearmAfter: 300)
    private var lastThermal: ProcessInfo.ThermalState?
    private var thermalObserver: NSObjectProtocol?

    init(app: AppModel) {
        self.app = app
    }

    /// 开始听散热状态的变化（启动时调一次）
    func start() {
        guard thermalObserver == nil else { return }
        thermalObserver = NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil,
                                                                 queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermalChanged(ProcessInfo.processInfo.thermalState) }
        }
        thermalChanged(ProcessInfo.processInfo.thermalState)
    }

    /// thermalState：0 正常、1 略高、2 偏高（可能降频）、3 过热
    func thermalChanged(_ state: ProcessInfo.ThermalState, now: Double = ProcessInfo.processInfo.systemUptime) {
        defer { lastThermal = state }
        guard app.prefs.notifyThermal else {
            thermal.reset()
            return
        }
        // 只在状态变化时才喂：先按“上一个状态一直持续到现在”补喂一次，回落够 5 分钟的话这时重新布防
        if let last = lastThermal { _ = thermal.update(Double(last.rawValue), limit: 2, now: now) }
        if thermal.update(Double(state.rawValue), limit: 2, now: now) {
            app.notifier.post(id: "thermal-throttle", title: L("Mac 发热降频了"),
                              body: L("散热状态：\(MonitorSnapshot.thermalTitle(state))。点这里看看是谁在占 CPU。"), url: "dafeiyu://monitor")
        }
    }

    func check(_ s: MonitorSnapshot, now: Double = ProcessInfo.processInfo.systemUptime) {
        let prefs = app.prefs
        for kind in LoadAlertKind.allCases {
            guard prefs.alertEnabled(kind) else {
                states[kind] = nil
                configs[kind] = nil
                continue
            }
            let limit = prefs.alertLimit(kind), repeats = prefs.alertRepeat
            var state = states[kind] ?? SustainedAlert()
            if let c = configs[kind], c.limit == limit, c.repeats == repeats {
                // 设置没变，接着计时
            } else {
                state = SustainedAlert(hold: 30, repeatInterval: repeats ? 300 : nil, margin: kind.margin, rearmAfter: 30)
                configs[kind] = (limit, repeats)
            }
            let value = reading(kind, s)
            if state.update(value, limit: limit, now: now), let value { post(kind, value: value, limit: limit) }
            states[kind] = state
        }
    }

    /// 这一项现在的读数（温度是摄氏度，其余是百分比）；读不到是 nil
    private func reading(_ kind: LoadAlertKind, _ s: MonitorSnapshot) -> Double? {
        switch kind {
        case .cpu: return s.cpu.perCore.isEmpty ? nil : s.cpu.total * 100
        case .temperature: return s.sensors.cpu
        case .memory: return s.memory.total > 0 ? s.memory.usedFraction * 100 : nil
        case .disk: return s.disk.total > 0 ? s.disk.usedFraction * 100 : nil
        }
    }

    private func post(_ kind: LoadAlertKind, value: Double, limit: Double) {
        let unit = app.prefs.tempUnit
        let sound = app.prefs.alertSound
        let pct = { (v: Double) in "\(Int(v.rounded()))%" }
        switch kind {
        case .cpu:
            app.notifier.post(id: "load-cpu", title: L("CPU 占用 \(pct(value))"),
                              body: L("已经连续 30 秒以上不低于 \(pct(limit))。点这里看看是谁在占。"), url: "dafeiyu://monitor", sound: sound)
        case .temperature:
            app.notifier.post(id: "load-temperature", title: L("CPU 温度 \(unit.format(value))"),
                              body: L("已经连续 30 秒以上不低于 \(unit.format(limit))。点这里看看温度曲线和占用排行。"),
                              url: "dafeiyu://monitor", sound: sound)
        case .memory:
            app.notifier.post(id: "load-memory", title: L("内存用了 \(pct(value))"),
                              body: L("已经连续 30 秒以上不低于 \(pct(limit))。点这里看看是谁在占。"), url: "dafeiyu://monitor", sound: sound)
        case .disk:
            app.notifier.post(id: "load-disk", title: L("启动盘用了 \(pct(value))"),
                              body: L("已经连续 30 秒以上不低于 \(pct(limit))。点这里用智能清理释放空间。"), url: "dafeiyu://junk?scan=1",
                              sound: sound)
        }
    }
}
