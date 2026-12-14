import AppKit
import Observation
import PomeloCore
import SwiftUI

/// “AI 用量”：订阅余量（读本机记录，参考 Persona 的算法）+ token 消耗（增量账本）。
/// App 启动后在后台每 5 分钟更新一次（菜单栏面板、桌面小组件用），页面打开时每分钟更新。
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

    init(app: AppModel) { self.app = app }

    /// App 启动时：先显示上次的账本和额度，30 秒后在后台读新记录，之后每 5 分钟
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.refresh() }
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
    }

    private func schedule(every seconds: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh(force: Bool = false) {
        guard !scanning else { return }
        scanning = true
        lastRefresh = Date()
        let ledger = self.ledger
        Task.detached(priority: force ? .userInitiated : .utility) {
            let accounts = AIQuota.collect()
            await MainActor.run { self.setAccounts(accounts) }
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
                self.app.widgets.update()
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
