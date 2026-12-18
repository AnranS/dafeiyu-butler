import AppKit
import PomeloCore
import UserNotifications

/// 系统通知：AI 额度快用完 / 用完 / 用得太快 / 已重置，磁盘空间不足，任务提醒（排法见 TaskNotifications），
/// 智能体在等你 / 做完了（什么时候发见 AgentAlertRules）。点通知打开对应的页面。
/// 每个额度窗口在一个重置周期里每种提醒只发一次；磁盘空间不足一天最多一次。
/// 只有正式的 App 发通知（调试渲染、单元测试、独立 bundle id 的测试包都不发）。
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    unowned let app: AppModel
    private let defaults = UserDefaults.standard
    private var started = false

    init(app: AppModel) {
        self.app = app
        super.init()
    }

    private var enabled: Bool { started && Bundle.main.bundleIdentifier == Brand.bundleID }
    /// 能不能发 / 排通知（任务提醒用）
    var canNotify: Bool { enabled }

    func start() {
        started = true
        guard enabled else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // 任务提醒上的两个按钮：完成、1 小时后提醒
        center.setNotificationCategories(TaskNotifications.categories)
    }

    /// 发一条通知；第一次会向系统请求通知权限。url 是点通知后打开的 dafeiyu:// 链接；sound 为 false 时不响
    func post(id: String, title: String, body: String, url: String, extra: [String: String] = [:], sound: Bool = true) {
        guard enabled else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = sound ? .default : nil
        content.userInfo = extra.merging(["url": url]) { _, new in new }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            switch await center.notificationSettings().authorizationStatus {
            case .authorized, .provisional:
                try? await center.add(request)
            case .notDetermined:
                if (try? await center.requestAuthorization(options: [.alert, .sound])) == true {
                    try? await center.add(request)
                }
            default:
                break
            }
        }
    }

    // MARK: AI 额度

    private struct Mark: Codable {
        /// “Codex Pro · 7 天”
        var title: String
        /// 这个周期的重置时间
        var reset: Double
        /// 已经发过的提醒：80、100、pace
        var levels: [String]
    }

    private static let marksKey = "aiQuotaAlerts"

    private func loadMarks() -> [String: Mark] {
        guard let data = defaults.data(forKey: Self.marksKey),
              let marks = try? JSONDecoder().decode([String: Mark].self, from: data) else { return [:] }
        return marks
    }

    private func saveMarks(_ marks: [String: Mark]) {
        if let data = try? JSONEncoder().encode(marks) { defaults.set(data, forKey: Self.marksKey) }
    }

    func checkQuota(_ accounts: [AIQuotaAccount], now: Date = Date()) {
        guard enabled, app.prefs.notifyAIQuota else { return }
        var marks = loadMarks()
        // 最新样本里每个窗口的重置时间（Codex 同一个周期的重置时间会抖动十几分钟）
        var live: [String: Double] = [:]
        for a in accounts {
            for w in a.windows {
                if let r = w.resetsAt?.timeIntervalSince1970 { live[Self.key(a, w)] = max(live[Self.key(a, w)] ?? 0, r) }
            }
        }
        // 提醒过的窗口到了重置时间：告诉用户可以继续用了（先处理，免得被新周期的记录覆盖）
        for (key, m) in marks where now.timeIntervalSince1970 > m.reset + 60 {
            // 最新样本说这个周期还没结束（只是重置时间抖了一下）：不算重置
            if let r = live[key], r > now.timeIntervalSince1970, abs(r - m.reset) <= 3600 { continue }
            if m.levels.contains("80") || m.levels.contains("100") {
                post(id: "ai-reset-\(key)", title: L("\(m.title) 额度已重置"), body: L("可以继续用了"), url: "dafeiyu://ai")
            }
            marks[key] = nil
        }
        // 半天以前的样本不提醒（那之后可能已经重置或者没再用）
        for a in accounts where now.timeIntervalSince(a.sampledAt) < 12 * 3600 {
            for w in a.windows {
                guard let reset = w.resetsAt, reset > now else { continue }
                let key = Self.key(a, w)
                let title = ([a.name, AIQuota.shortLabel(w.minutes)] + (w.model.map { [$0] } ?? [])).joined(separator: " · ")
                var m = marks[key] ?? Mark(title: title, reset: reset.timeIntervalSince1970, levels: [])
                // 重置时间差一小时以上就是新的周期（Codex 同一个周期的重置时间会差十几分钟）
                if abs(m.reset - reset.timeIntervalSince1970) > 3600 { m.levels = [] }
                m.reset = reset.timeIntervalSince1970
                m.title = title
                let resetText = AIQuota.resetText(reset, now: now)
                if w.usedPercent >= 99.95 {
                    if !m.levels.contains("100") {
                        post(id: "ai-100-\(key)", title: L("\(title) 额度用完了"), body: resetText, url: "dafeiyu://ai")
                        m.levels = ["100", "80", "pace"]
                    }
                } else if w.usedPercent >= 80 {
                    if !m.levels.contains("80") {
                        post(id: "ai-80-\(key)", title: L("\(title) 已用 \(Int(w.usedPercent.rounded()))%"), body: resetText, url: "dafeiyu://ai")
                        m.levels.append(contentsOf: ["80", "pace"])
                    }
                } else if w.usedPercent >= 30, !m.levels.contains("pace"), let end = AIQuota.projectedExhaustion(w, now: now) {
                    post(id: "ai-pace-\(key)", title: L("\(title) 用得偏快"),
                         body: L("照现在的速度，约 \(AIQuota.durationText(end.timeIntervalSince(now)))后用完（重置之前）"), url: "dafeiyu://ai")
                    m.levels.append("pace")
                }
                marks[key] = m
            }
        }
        saveMarks(marks)
    }

    private static func key(_ a: AIQuotaAccount, _ w: AIQuotaWindow) -> String {
        "\(a.provider)|\(a.name)|\(w.minutes)|\(w.model ?? "")"
    }

    // MARK: 智能体

    /// 智能体在等你 / 做完了。点通知切到会话所在的 App（终端、编辑器）；在大肥鱼管家的终端里的打开那个终端（url）；
    /// 不知道在哪个 App 就打开“AI 用量”里的会话列表
    func postAgent(id: String, title: String, body: String, activate bundleID: String?, url: String = "dafeiyu://agents") {
        post(id: id, title: title, body: body, url: url, extra: bundleID.map { ["activate": $0] } ?? [:])
    }

    // MARK: 磁盘空间

    /// 可用空间低于 10%（或不到 20 GB）时提醒，一天最多一次
    func checkDisk(_ disk: DiskInfo, now: Date = Date()) {
        guard enabled, app.prefs.notifyLowDisk, disk.total > 0 else { return }
        let low = disk.free < 20_000_000_000 || Double(disk.free) < Double(disk.total) * 0.1
        let key = "lowDiskNotifiedAt"
        guard low, now.timeIntervalSince1970 - defaults.double(forKey: key) > 86_400 else { return }
        defaults.set(now.timeIntervalSince1970, forKey: key)
        let percent = Int((Double(disk.free) / Double(disk.total) * 100).rounded())
        post(id: "low-disk", title: L("磁盘空间不足"),
             body: L("\(disk.volumeName) 只剩 \(ByteFormat.string(disk.free))（\(percent)%），点这里用智能清理释放空间"),
             url: "dafeiyu://junk?scan=1")
    }

    // MARK: UNUserNotificationCenterDelegate

    /// App 在前台时也显示横幅
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        // 任务提醒上的按钮：不打开窗口，直接改
        if let taskID = info["taskID"] as? String {
            switch response.actionIdentifier {
            case TaskNotifications.doneAction:
                await MainActor.run { self.app.taskBoard.complete(taskID) }
                return
            case TaskNotifications.snoozeAction:
                await MainActor.run { self.app.taskBoard.snooze(taskID) }
                return
            default:
                break
            }
        }
        // 智能体的通知：会话所在的 App 还开着就切过去
        if let bundleID = info["activate"] as? String {
            let activated = await MainActor.run { () -> Bool in
                guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return false }
                return app.activate()
            }
            if activated { return }
        }
        guard let link = info["url"] as? String, let url = URL(string: link) else { return }
        await MainActor.run { _ = NSWorkspace.shared.open(url) }
    }
}
