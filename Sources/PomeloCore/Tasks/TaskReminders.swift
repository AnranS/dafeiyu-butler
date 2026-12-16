import Foundation

/// 任务提醒排成哪几条系统通知（App 交给 UNUserNotificationCenter 定时发，不用自己的定时器轮询）。
/// 每次看板变了就重新排一遍，和系统里已经排着的对一对：多的撤掉、少的补上。
/// 通知的 id 里带着时间和内容的指纹：改了提醒时间、改了标题，id 就变了，旧的那条会被撤掉
public enum TaskReminders {
    /// 我们排的通知 id 都以它开头（别的通知不碰）
    public static let prefix = "task."
    /// 系统对每个 App 排着的通知有上限（64 条），留些余量
    public static let maxReminders = 40
    /// 每日摘要提前排几天（App 一直开着、看板也没动的话，每天换日的时候再补）
    public static let digestDays = 7

    public enum Kind: String, Sendable { case reminder, digest }

    public struct Planned: Equatable, Sendable {
        public var id: String
        public var kind: Kind
        public var taskID: String?
        public var fireDate: Date
        public var title: String
        public var body: String
    }

    /// - Parameters:
    ///   - reminders: 任务提醒开没开
    ///   - digestMinutes: 每日摘要几点发（0 点起的分钟数）；nil = 不发
    public static func plan(_ board: TaskBoard, now: Date, calendar: Calendar, reminders: Bool = true,
                            digestMinutes: Int? = nil) -> [Planned] {
        var out: [Planned] = []
        if reminders {
            var list: [Planned] = []
            for t in board.tasks where t.status != .done {
                // 写了提醒就按提醒；没写提醒、截止带着具体时间的，到点提醒一次
                guard let at = t.remindAt ?? (t.due?.time != nil ? t.due?.start(calendar) : nil), at > now else { continue }
                let body = reminderBody(t, now: at, calendar: calendar)
                list.append(Planned(id: "\(prefix)\(t.id).\(Int(at.timeIntervalSince1970)).\(fingerprint(t.title + "|" + body))",
                                    kind: .reminder, taskID: t.id, fireDate: at, title: t.title, body: body))
            }
            out += list.sorted { $0.fireDate < $1.fireDate }.prefix(maxReminders)
        }
        if let minutes = digestMinutes {
            out += digests(board, now: now, calendar: calendar, minutes: minutes)
        }
        return out
    }

    /// 提醒的正文：“截止：今天 15:00 · 进行中 · 清单 2/5”
    static func reminderBody(_ t: TaskItem, now: Date, calendar: Calendar) -> String {
        var parts: [String] = []
        if let due = t.due { parts.append(L("截止：\(TaskDates.dueText(due, now: now, calendar: calendar))")) }
        parts.append(t.status.title)
        if let c = t.checklistText { parts.append(L("清单 \(c)")) }
        if let note = t.lastNote?.text.split(separator: "\n").first.map(String.init), !note.isEmpty {
            parts.append(String(note.prefix(60)))
        }
        return parts.joined(separator: " · ")
    }

    /// 接下来几天的每日摘要：那一天到期几项、逾期几项（按现在的看板算）；那天没有要提的就不发
    static func digests(_ board: TaskBoard, now: Date, calendar: Calendar, minutes: Int) -> [Planned] {
        let open = board.tasks.filter { $0.status != .done }
        var out: [Planned] = []
        let today = calendar.startOfDay(for: now)
        for offset in 0...digestDays {
            guard out.count < digestDays,
                  let day = calendar.date(byAdding: .day, value: offset, to: today),
                  let fire = calendar.date(bySettingHour: minutes / 60 % 24, minute: minutes % 60, second: 0, of: day),
                  fire > now else { continue }
            let dueThatDay = open.filter { $0.isDueOn(day, calendar: calendar) && !$0.isOverdue(now: fire, calendar: calendar) }
            let overdue = open.filter { $0.isOverdue(now: fire, calendar: calendar) }
            guard !dueThatDay.isEmpty || !overdue.isEmpty else { continue }
            var line: [String] = []
            if !dueThatDay.isEmpty { line.append(L("今天到期 \(dueThatDay.count) 项")) }
            if !overdue.isEmpty { line.append(L("已逾期 \(overdue.count) 项")) }
            let names = (overdue + dueThatDay).prefix(3).map(\.title).joined(separator: L("、"))
            let body = line.joined(separator: L("，")) + L("：\(names)")
            let stamp = TaskDates.due(day, time: false, calendar: calendar).date.replacingOccurrences(of: "-", with: "")
            out.append(Planned(id: "\(prefix)digest.\(stamp).\(fingerprint(body + "|\(minutes)"))", kind: .digest, taskID: nil,
                               fireDate: fire, title: L("今日任务"), body: body))
        }
        return out
    }

    /// 稳定的短指纹（FNV-1a；Swift 自带的 hashValue 每次启动都不一样，不能用）
    static func fingerprint(_ s: String) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x100_0000_01b3
        }
        return String(h & 0xffff_ffff, radix: 36)
    }
}
