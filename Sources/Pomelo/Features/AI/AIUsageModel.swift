import AppKit
import Observation
import PomeloCore
import SwiftUI
import WidgetKit

/// “AI 用量”：订阅余量（读本机记录，参考 Persona 的算法）+ token 消耗（增量账本）。
/// 额度在后台每 5 分钟读一次；token 账本只在有人看的时候更新（页面开着时每分钟，菜单栏面板 / 启动器打开时补一次，
/// 桌面上放着显示 token 的小组件时每 5 分钟），见 backgroundTick。
/// Antigravity 的额度要跑一次 `agy usage`（agy 自己去查），有人看时最多 5 分钟一次，平时 30 分钟一次，见 agyDue。
@MainActor
@Observable
final class AIUsageModel {
    private(set) var accounts: [AIQuotaAccount] = []
    private(set) var tokens: AITokenSummary?
    private(set) var scanning = false
    /// 第一次读全部会话记录时的进度 0…1
    private(set) var progress: Double?
    /// 第一次读记录时先显示的只是最近 36 小时的（更早的还在读）
    private(set) var partial = false
    private(set) var claudeStatusLine: ClaudeSetup = .unknown
    var range: TokenRange = .today
    var notice: String?

    enum TokenRange: String, CaseIterable, Identifiable {
        case today, week, month
        var id: String { rawValue }
        var title: String {
            switch self {
            case .today: return L("今天")
            case .week: return L("近 7 天")
            case .month: return L("近 30 天")
            }
        }
    }

    /// Claude Code 的状态栏有没有接到 dafeiyu statusline（只读 ~/.claude/settings.json 的 statusLine 一项）
    enum ClaudeSetup: Equatable {
        case unknown
        /// 没装 Claude Code
        case notInstalled
        case notConnected(hasOtherCommand: Bool)
        case connected
    }

    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored let ledger = AITokenLedger()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pageVisible = false
    @ObservationIgnored private var lastRefresh = Date.distantPast
    /// token 账本上一次读完的时间
    @ObservationIgnored private var ledgerAt = Date.distantPast
    /// 正在进行的这一次读不读账本；只读额度的那种进行到一半时又有人要看 token，记在 ledgerQueued 里，读完接着读账本
    @ObservationIgnored private var scanningLedger = false
    @ObservationIgnored private var ledgerQueued = false
    /// 上一次跑 agy usage 的时间（成没成功都算，失败了也不马上重试）
    @ObservationIgnored private var agyCheckedAt = Date.distantPast
    @ObservationIgnored private var agyRunning = false

    /// 桌面上会显示 token 数的小组件
    private nonisolated static let tokenWidgetKinds: Set<String> = ["DafeiyuAIQuota", "DafeiyuTokens"]

    init(app: AppModel) { self.app = app }

    /// App 启动时：先显示上次的账本和额度，30 秒后在后台更新一次，之后每 5 分钟（见 backgroundTick）
    func start() {
        let ledger = self.ledger
        Task.detached(priority: .utility) {
            let cached = ledger.cachedSummary()
            let accounts = AIQuota.collect()
            await MainActor.run {
                if self.tokens == nil { self.tokens = cached }
                self.setAccounts(accounts)
                self.app.widgets.update()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.backgroundTick() }
        schedule(every: 300)
    }

    func appear() {
        pageVisible = true
        checkClaudeSetup()
        if Date().timeIntervalSince(lastRefresh) > 20 { refresh() }
        schedule(every: 60)
    }

    func disappear() {
        pageVisible = false
        schedule(every: 300)
        if !scanning { ledger.trimMemory() }
    }

    private func schedule(every seconds: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.backgroundTick() }
        }
    }

    /// 定时的那一次。额度每次都读（几个小文件；菜单栏上的额度、快用完的提醒要用）。
    /// token 账本只在有人看的时候读：AI 用量页开着、菜单栏面板开着、桌面上放着显示 token 的小组件。
    /// 没人看就不读——读一遍要把这段时间新增的会话记录都过一遍，App 常驻后台时一天几百遍全是白读，
    /// 读进来的账本还一直占着内存。到有人看的那一刻（appear / glance）再补
    private func backgroundTick() {
        if pageVisible || app.monitor.popoverOnScreen {
            refresh()
            return
        }
        WidgetCenter.shared.getCurrentConfigurations { [weak self] result in
            let wanted = (try? result.get())?.contains { Self.tokenWidgetKinds.contains($0.kind) } ?? false
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.refresh(ledger: wanted) }
            }
        }
    }

    /// 有人要看 token 数了（菜单栏面板打开、启动器里显示 AI 用量那一条）：账本超过一分钟没更新就更新一次
    func glance() {
        if Date().timeIntervalSince(ledgerAt) > 60 { refresh() }
    }

    /// - Parameter wantsLedger: 读不读 token 账本。false = 只读额度（没人在看 token 数时的后台刷新）
    func refresh(force: Bool = false, ledger wantsLedger: Bool = true) {
        if agyDue(force: force) { refreshAgy() }
        guard !scanning else {
            // 只读额度的那一次还没完，这一次要账本：等它完了接着读
            if wantsLedger && !scanningLedger { ledgerQueued = true }
            return
        }
        scanning = true
        scanningLedger = wantsLedger
        lastRefresh = Date()
        let ledger = self.ledger
        Task.detached(priority: force ? .userInitiated : .utility) {
            let accounts = AIQuota.collect()
            await MainActor.run { self.setAccounts(accounts) }
            guard wantsLedger else {
                await MainActor.run {
                    self.scanning = false
                    self.app.widgets.update()
                    if self.ledgerQueued {
                        self.ledgerQueued = false
                        self.refresh()
                    }
                }
                return
            }
            let summary = ledger.refresh(progress: { p in
                Task { @MainActor in self.progress = p < 1 ? p : nil }
            }, partial: { early in
                Task { @MainActor in
                    // 没有旧账本时才先显示（有旧账本时旧的 7 天 / 30 天数字比这份更完整）
                    if self.tokens == nil {
                        self.tokens = early
                        self.partial = true
                    }
                }
            })
            await MainActor.run {
                self.tokens = summary
                self.partial = false
                self.progress = nil
                self.scanning = false
                self.scanningLedger = false
                self.ledgerQueued = false
                self.ledgerAt = Date()
                self.app.widgets.update()
                // AI 用量页没开着：账本和去重表不留在内存里（页面开着时一分钟读一次，留着省得每次重新解码）
                if !self.pageVisible { ledger.trimMemory() }
            }
        }
    }

    /// 该不该跑 agy usage 了：AI 用量页或菜单栏面板开着时 5 分钟一次，没人看时 30 分钟一次（菜单栏的余量、快用完的提醒要用）；
    /// 点“刷新”时只要离上次超过 20 秒就跑
    private func agyDue(force: Bool) -> Bool {
        guard !agyRunning else { return false }
        let gap = Date().timeIntervalSince(agyCheckedAt)
        if force { return gap > 20 }
        return gap > (pageVisible || app.monitor.popoverOnScreen ? 300 : 1800)
    }

    /// 跑一次 `agy usage --json`（装了 agy、用过 Antigravity 时才跑；最多等 20 秒），成功了重新读一遍额度
    private func refreshAgy() {
        agyRunning = true
        agyCheckedAt = Date()
        Task.detached(priority: .utility) {
            let env = await self.app.loginEnvironment()
            var fresh: [AIQuotaAccount]?
            if Paths.isDirectory(Paths.join(env.home, ".gemini/antigravity-cli")), let agy = env.which("agy"),
               AIQuota.refreshAgyUsage(executable: agy, environment: env.processEnvironment) != nil {
                fresh = AIQuota.collect()
            }
            await MainActor.run { [fresh] in
                self.agyRunning = false
                if let fresh {
                    self.setAccounts(fresh)
                    self.app.widgets.update()
                }
            }
        }
    }

    private func setAccounts(_ list: [AIQuotaAccount]) {
        accounts = list
        app.monitor.renderMenuBar()
        app.notifier.checkQuota(list)
    }

    /// 菜单栏的“AI 余量”：所有账号里剩得最少的那个窗口
    var menuBarRemaining: Double? {
        accounts.filter { !$0.windows.isEmpty }.map { 100 - $0.fullest }.min()
    }

    // MARK: 当前范围

    var split: AITokenSummary.Split? {
        guard let t = tokens else { return nil }
        switch range {
        case .today: return t.today
        case .week: return t.week
        case .month: return t.month
        }
    }

    var models: [AITokenSummary.ModelRow] {
        guard let t = tokens else { return [] }
        switch range {
        case .today: return t.modelsToday
        case .week: return t.modelsWeek
        case .month: return t.modelsMonth
        }
    }

    var projects: [AITokenSummary.ProjectRow] {
        guard let t = tokens else { return [] }
        switch range {
        case .today: return t.projectsToday
        case .week: return t.projectsWeek
        case .month: return t.projectsMonth
        }
    }

    /// 当前范围按 API 标准价折算的费用
    var estimate: AIPricing.Estimate { AIPricing.estimate(models) }

    var points: [AITokenSummary.Point] {
        guard let t = tokens else { return [] }
        switch range {
        case .today: return t.hourly
        case .week: return Array(t.daily.suffix(7))
        case .month: return t.daily
        }
    }

    // MARK: Claude Code 状态栏

    /// 状态栏命令：没有原来的命令时直接用 dafeiyu statusline，有的话接在后面
    var statusLineCommand: String { "\(Brand.cliPath) statusline" }

    var statusLineSnippet: String {
        """
        "statusLine": {
          "type": "command",
          "command": "\(statusLineCommand)"
        }
        """
    }

    func checkClaudeSetup() {
        let path = Paths.join(Paths.home, ".claude/settings.json")
        let fm = FileManager.default
        guard fm.fileExists(atPath: Paths.join(Paths.home, ".claude")) else {
            claudeStatusLine = .notInstalled
            return
        }
        // 只看 statusLine.command，不读、不显示其他设置（里面可能有密钥）
        let obj = fm.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let command = ((obj?["statusLine"] as? [String: Any])?["command"] as? String) ?? ""
        if command.contains("dafeiyu") && command.contains("statusline") {
            claudeStatusLine = .connected
        } else {
            claudeStatusLine = .notConnected(hasOtherCommand: !command.isEmpty)
        }
    }

    func copy(_ text: String, notice message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notice = message
    }
}
