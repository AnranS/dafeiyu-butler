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
    /// “开发”小组件的数据（后台算好放在这里）
    private var dev: WidgetSnapshot.DevInfo?
    private var devBusy = false
    private var devAt = Date.distantPast

    init(app: AppModel) { self.app = app }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    func update() {
        refreshDevIfNeeded()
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
        let s = app.monitor.latest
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
            tokensTodayCodex: t?.today.codex.total,
            // 没找到过 Antigravity 的记录就不给这一项，小组件里不多出一行 0
            tokensTodayAntigravity: t.flatMap { $0.tools.contains(.antigravity) ? $0.today.antigravity.total : nil },
            tokensWeek: t?.week.total.total, last7Days: t.map { $0.daily.suffix(7).map(\.total) },
            tokensAt: t?.generatedAt)
        // 内存取整到 1%，免得每次都算“变了”
        var sys = system
        if sys.memoryTotal > 0 {
            let step = sys.memoryTotal / 100
            if step > 0 { sys.memoryUsed = sys.memoryUsed / step * step }
        }
        return WidgetSnapshot(lang: L10n.isEnglish ? "en" : "zh-Hans", updatedAt: Date(), system: sys, ai: aiInfo, dev: dev)
    }

    /// 只有桌面上放了“开发”小组件时才算（要跑 lsof 和 git status），最多 10 分钟一次
    private func refreshDevIfNeeded() {
        guard !devBusy, Date().timeIntervalSince(devAt) > 590 else { return }
        devBusy = true
        WidgetCenter.shared.getCurrentConfigurations { [weak self] result in
            let installed = (try? result.get())?.contains { $0.kind == "DafeiyuDev" } ?? false
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard installed else {
                        self.devBusy = false
                        self.devAt = Date()
                        if self.dev != nil { self.dev = nil }
                        return
                    }
                    self.computeDev()
                }
            }
        }
    }

    private func computeDev() {
        // 项目列表用“项目”页的缓存（没扫过就是空的），按最近活动取前 40 个查状态
        let repos = app.repos.repos.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
        let env = app.devEnv.env
        Task { @MainActor [weak self] in
            let info = await Task.detached(priority: .utility) { Self.gatherDev(repos: repos, env: env) }.value
            guard let self else { return }
            self.dev = info
            self.devBusy = false
            self.devAt = Date()
            self.update()
        }
    }

    nonisolated private static func gatherDev(repos: [RepoInfo], env: LoginEnvironment?) -> WidgetSnapshot.DevInfo {
        var seen = Set<Int>()
        let ports = Ports.listening(enrich: true).sorted { $0.port < $1.port }.compactMap { p -> WidgetSnapshot.DevInfo.Port? in
            guard seen.insert(p.port).inserted else { return nil }
            let project = p.cwd.flatMap { $0 == "/" || $0 == NSHomeDirectory() ? nil : ($0 as NSString).lastPathComponent }
            return .init(port: p.port, process: p.process, project: project)
        }
        let top = Array(repos.prefix(40))
        let statuses = top.isEmpty ? [:] : Repos.statuses(top.map(\.path), env: env ?? LoginEnvironment.current())
        let dirty = top.compactMap { r -> WidgetSnapshot.DevInfo.Repo? in
            guard let st = statuses[r.path], !st.isClean else { return nil }
            return .init(name: r.name, changed: st.changed + st.untracked, ahead: st.ahead)
        }
        return WidgetSnapshot.DevInfo(ports: Array(ports.prefix(8)), portCount: ports.count,
                                      dirtyRepos: Array(dirty.prefix(8)), dirtyCount: dirty.count,
                                      repoCount: repos.count, updatedAt: Date())
    }
}
