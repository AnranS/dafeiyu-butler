import AppKit
import DafeiyuWidgetUI
import PomeloCore
import WidgetKit

/// 桌面小组件的数据：把 AI 余量、token、磁盘 / 内存、可清理写进快照（WidgetSnapshotStore），再通知小组件刷新。
/// 刷新有系统配额（后台时一天几十次），所以内容变了才写，最多每 20 分钟通知一次；App 在前台时 1 分钟。
@MainActor
final class WidgetBridge {
    unowned let app: AppModel
    private var timer: Timer?
    private var last: WidgetSnapshot?
    private var lastReload = Date.distantPast

    init(app: AppModel) { self.app = app }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    func update() {
        let snapshot = make()
        // 只比较内容（更新时间不算）
        var compare = snapshot
        compare.updatedAt = last?.updatedAt ?? snapshot.updatedAt
        guard compare != last else { return }
        guard WidgetSnapshotStore.write(snapshot) else { return }
        last = snapshot
        let now = Date()
        let minGap: TimeInterval = NSApp.isActive ? 60 : 20 * 60
        if now.timeIntervalSince(lastReload) >= minGap {
            lastReload = now
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    func make() -> WidgetSnapshot {
        let disk = app.disk
        let s = app.monitor.snapshot
        let system = WidgetSnapshot.SystemInfo(
            volumeName: disk.volumeName, diskFree: disk.free, diskTotal: disk.total,
            memoryUsed: s?.memory.used ?? 0, memoryTotal: s?.memory.total ?? Int64(ProcessInfo.processInfo.physicalMemory),
            // CPU 只在菜单栏监控开着时有，取整到 5% 免得每次都不一样
            cpu: s.map { ($0.cpu.total * 20).rounded() / 20 },
            cleanable: app.junk.phase == .results && app.junk.totalSize > 0 ? app.junk.totalSize : nil,
            cleanedTotal: app.history.totalFreed > 0 ? app.history.totalFreed : nil)
        let ai = app.aiUsage
        let accounts = ai.accounts.map { a in
            WidgetSnapshot.Account(id: a.id, provider: a.provider, name: a.name, plan: a.plan,
                                   windows: a.windows.map { .init(minutes: $0.minutes, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt, model: $0.model) },
                                   sampledAt: a.sampledAt)
        }
        let t = ai.tokens
        let aiInfo = WidgetSnapshot.AIInfo(
            accounts: accounts, tokensToday: t?.today.total.total, tokensTodayClaude: t?.today.claude.total,
            tokensTodayCodex: t?.today.codex.total, tokensWeek: t?.week.total.total, last7Days: t.map { $0.daily.suffix(7).map(\.total) },
            tokensAt: t?.generatedAt)
        // 内存取整到 1%，免得每次都算“变了”
        var sys = system
        if sys.memoryTotal > 0 {
            let step = sys.memoryTotal / 100
            if step > 0 { sys.memoryUsed = sys.memoryUsed / step * step }
        }
        return WidgetSnapshot(lang: L10n.isEnglish ? "en" : "zh-Hans", updatedAt: Date(), system: sys, ai: aiInfo)
    }
}
