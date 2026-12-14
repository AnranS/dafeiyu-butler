import AppKit
import PomeloCore

/// 定时自动清理（默认关闭）。打开后每小时检查一次是否到时间；
/// 到时间就在后台扫描一次，只清 AutoClean.eligible 挑出来的安全条目，清完记进清理记录并发通知。
/// 省电模式下、智能清理页正在扫描或清理时先不跑。只有正式的 App 会跑（调试渲染、测试包不跑）。
@MainActor
@Observable
final class AutoCleaner {
    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var cancel = CancelToken()
    /// 正在清理
    private(set) var running = false

    init(app: AppModel) { self.app = app }

    private var isRealApp: Bool { Bundle.main.bundleIdentifier == Brand.bundleID }

    func start() {
        guard isRealApp, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.runIfDue() }
        }
        // 打开 App 10 分钟后先看一次（不跟启动时的其他工作抢）
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { [weak self] in self?.runIfDue() }
    }

    /// 设置里打开开关后调用：10 分钟后第一次清理（不是立刻）
    func settingsChanged() {
        if !app.prefs.autoCleanEnabled { cancel.cancel() }
        guard isRealApp else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 600) { [weak self] in self?.runIfDue() }
    }

    func runIfDue() {
        let prefs = app.prefs
        guard prefs.autoCleanEnabled, !running else { return }
        guard AutoClean.isDue(last: prefs.autoCleanLastDate, interval: prefs.autoCleanIntervalValue) else { return }
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        guard app.junk.phase != .scanning, app.junk.phase != .cleaning else { return }
        run()
    }

    /// 立刻清理一次（设置里的“现在清理一次”也走这里）
    func run() {
        guard !running else { return }
        running = true
        let token = CancelToken()
        cancel = token
        let ignored = app.prefs.ignoredPaths
        let fda = Permissions.hasFullDiskAccess()
        let own = app.ownBundleID
        Task {
            let catalog = await app.loadCatalog()
            let (report, count) = await Task.detached(priority: .utility) { () -> (RemovalReport, Int) in
                let ctx = JunkContext(catalog: catalog, ignoredPaths: ignored, hasFullDiskAccess: fda, ownBundleID: own)
                let items = JunkScanner(context: ctx).scan(progress: { _ in }, cancel: token)
                guard !token.isCancelled else { return (RemovalReport(), 0) }
                // 清理前再看一次哪些应用开着
                let pick = AutoClean.eligible(items, running: RunningApps.runningBundleIDs(), own: own)
                guard !pick.isEmpty else { return (RemovalReport(), 0) }
                let r = JunkCleaner().clean(items: pick, trashUserData: true, allowAdmin: false, progress: { _ in }, cancel: token)
                return (r, pick.count)
            }.value
            running = false
            let prefs = app.prefs
            prefs.autoCleanLastDate = Date()
            prefs.autoCleanLastFreed = report.freedBytes
            prefs.autoCleanLastItems = count
            guard count > 0 else { return }
            app.recordCleanup(module: LKey("自动清理"), report: report, items: count)
            // 太少就不打扰
            if report.freedBytes >= 50 * 1_000_000 {
                app.notifier.post(id: "autoclean", title: L("自动清理完成"),
                                  body: L("释放了 \(ByteFormat.string(report.freedBytes))，清理了 \(count) 项缓存和日志"),
                                  url: "dafeiyu://settings?tab=cleaning")
            }
        }
    }
}
