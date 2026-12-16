import Foundation

/// 截止 / 提醒时间的写法（命令行、MCP 都用）：
///   2026-12-20                    那一天（全天）
///   2026-12-20T15:00、2026-12-20 15:00、…T15:00:00   本地时间
///   2026-12-20T07:00:00Z、…+08:00 带时区：换算成本地时间
///   today / tomorrow / 今天 / 明天 / 后天，可以跟一个时间：明天 15:00
///   15:00                         今天 15:00
///   +30m、+2h、+3d、in 2 hours、2 小时后、3 天后   从现在算起
public enum TaskDates {
    /// 解析成截止（本地日期 + 可选时间）
    public static func parseDue(_ text: String, now: Date, calendar: Calendar) -> TaskDue? {
        guard let r = parse(text, now: now, calendar: calendar) else { return nil }
        return r.due
    }

    /// 解析成提醒的时刻：只写了日期的算那天早上 9 点
    public static func parseMoment(_ text: String, now: Date, calendar: Calendar) -> Date? {
        guard let r = parse(text, now: now, calendar: calendar) else { return nil }
        if let exact = r.exact { return exact }
        guard let day = r.due.dayStart(calendar) else { return nil }
        if r.due.time != nil { return r.due.start(calendar) }
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)
    }

    struct Parsed {
        var due: TaskDue
        /// 精确到秒的时刻（相对时间、带时区的写法）
        var exact: Date?
    }

    static func parse(_ raw: String, now: Date, calendar: Calendar) -> Parsed? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        if let d = relative(text, now: now, calendar: calendar) { return d }
        if let d = keyword(text, now: now, calendar: calendar) { return d }
        if let d = iso(text, calendar: calendar) { return d }
        return nil
    }

    // MARK: 从现在算起

    static func relative(_ text: String, now: Date, calendar: Calendar) -> Parsed? {
        var number: Int?
        var unit = ""
        let english = try? NSRegularExpression(pattern: #"^(?:in\s+)?\+?\s*(\d{1,4})\s*(m|min|mins|minutes?|h|hrs?|hours?|d|days?|w|wks?|weeks?)$"#)
        let chinese = try? NSRegularExpression(pattern: #"^(\d{1,4})\s*(分钟|个小时|小时|天|个星期|星期|周)后$"#)  // l10n:keep 输入写法
        let range = NSRange(text.startIndex..., in: text)
        for re in [english, chinese].compactMap({ $0 }) {
            guard let m = re.firstMatch(in: text, range: range), let n = Range(m.range(at: 1), in: text),
                  let u = Range(m.range(at: 2), in: text) else { continue }
            number = Int(text[n])
            unit = String(text[u])
            break
        }
        guard let n = number else { return nil }
        let seconds: Double
        var dateOnly = false
        switch unit {
        case "m", "min", "mins", "minute", "minutes", "分钟": seconds = 60  // l10n:keep 输入写法
        case "h", "hr", "hrs", "hour", "hours", "小时", "个小时": seconds = 3600  // l10n:keep 输入写法
        case "d", "day", "days", "天": seconds = 86_400; dateOnly = true  // l10n:keep 输入写法
        default: seconds = 7 * 86_400; dateOnly = true
        }
        if dateOnly {
            // 按天算的截止是“那一天”（全天）；提醒就是现在往后推这么多天
            guard let day = calendar.date(byAdding: .day, value: n * Int(seconds / 86_400), to: now) else { return nil }
            return Parsed(due: due(day, time: false, calendar: calendar), exact: day)
        }
        let at = now.addingTimeInterval(Double(n) * seconds)
        return Parsed(due: due(at, time: true, calendar: calendar), exact: at)
    }

    // MARK: 今天、明天、后天

    static func keyword(_ text: String, now: Date, calendar: Calendar) -> Parsed? {
        let words: [(String, Int)] = [
            ("day after tomorrow", 2), ("today", 0), ("tonight", 0), ("tomorrow", 1),
            ("今天", 0), ("今日", 0), ("今晚", 0), ("明天", 1), ("明日", 1), ("后天", 2),  // l10n:keep 输入写法
        ]
        var offset: Int?
        var rest = text
        for (w, n) in words where text.hasPrefix(w) {
            offset = n
            rest = String(text.dropFirst(w.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        // 只写了时间：今天
        if offset == nil, clock(text) != nil {
            offset = 0
            rest = text
        }
        guard let offset, let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { return nil }
        if rest.hasPrefix("at ") { rest = String(rest.dropFirst(3)) }
        if rest.isEmpty {
            if text.hasPrefix("tonight") || text.hasPrefix("今晚") {  // l10n:keep 输入写法
                guard let at = calendar.date(bySettingHour: 20, minute: 0, second: 0, of: day) else { return nil }
                return Parsed(due: due(at, time: true, calendar: calendar))
            }
            return Parsed(due: due(day, time: false, calendar: calendar))
        }
        guard let (h, m) = clock(rest), let at = calendar.date(bySettingHour: h, minute: m, second: 0, of: day) else { return nil }
        return Parsed(due: due(at, time: true, calendar: calendar))
    }

    /// “15:00”“9:30”“15”点（只认 24 小时制的 H:mm / HH:mm，以及 3pm）
    static func clock(_ s: String) -> (Int, Int)? {
        var t = s.trimmingCharacters(in: .whitespaces)
        var pm = false, am = false
        if t.hasSuffix("pm") { pm = true; t = String(t.dropLast(2)).trimmingCharacters(in: .whitespaces) }
        else if t.hasSuffix("am") { am = true; t = String(t.dropLast(2)).trimmingCharacters(in: .whitespaces) }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let h0 = Int(parts[0]), parts[0].count <= 2 else { return nil }
        var h = h0
        let m = parts.count == 2 ? Int(parts[1]) : 0
        guard let m, parts.count == 1 || parts[1].count == 2, (0...59).contains(m) else { return nil }
        // “15”这样只有一个数字的，必须带 am / pm（不然和“+15m”之类的分不清）
        if parts.count == 1 && !pm && !am { return nil }
        if pm || am {
            guard (1...12).contains(h) else { return nil }
            h = h % 12 + (pm ? 12 : 0)
        }
        guard (0...23).contains(h) else { return nil }
        return (h, m)
    }

    // MARK: ISO 8601

    static func iso(_ text: String, calendar: Calendar) -> Parsed? {
        let s = text.uppercased().replacingOccurrences(of: " ", with: "T")
        // 只有日期
        if s.count == 10, let d = TaskDue(date: s) { return Parsed(due: d) }
        guard s.count >= 16 else { return nil }
        let datePart = String(s.prefix(10))
        guard TaskDue(date: datePart) != nil, s[s.index(s.startIndex, offsetBy: 10)] == "T" else { return nil }
        var rest = String(s.dropFirst(11))
        // 带时区：Z、+08:00、+0800、-05:00
        var zone: TimeZone?
        if rest.hasSuffix("Z") {
            zone = TimeZone(identifier: "UTC")
            rest.removeLast()
        } else if let r = rest.range(of: #"[+-]\d{2}:?\d{2}$"#, options: .regularExpression) {
            let z = rest[r].replacingOccurrences(of: ":", with: "")
            let sign = z.hasPrefix("-") ? -1 : 1
            let hh = Int(z.dropFirst().prefix(2)) ?? 0, mm = Int(z.suffix(2)) ?? 0
            zone = TimeZone(secondsFromGMT: sign * (hh * 3600 + mm * 60))
            rest = String(rest[..<r.lowerBound])
        }
        // HH:mm 或 HH:mm:ss(.sss)
        let comps = rest.split(separator: ":", omittingEmptySubsequences: false)
        guard comps.count == 2 || comps.count == 3, comps[0].count == 2, comps[1].count == 2,
              let h = Int(comps[0]), let m = Int(comps[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
        var sec = 0.0
        if comps.count == 3 {
            guard let v = Double(comps[2]), v >= 0, v < 61 else { return nil }
            sec = v
        }
        guard let (y, mo, d) = TaskDue.dayParts(datePart) else { return nil }
        var cal = calendar
        if let zone { cal.timeZone = zone }
        guard let at = cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: m, second: Int(sec))) else { return nil }
        let exact = at.addingTimeInterval(sec - Double(Int(sec)))
        return Parsed(due: due(exact, time: true, calendar: calendar), exact: zone == nil ? nil : exact)
    }

    // MARK: 输出

    /// 某个时刻落在本地日历的哪一天、几点几分
    public static func due(_ date: Date, time: Bool, calendar: Calendar) -> TaskDue {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let clock = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
        return TaskDue(date: day, time: time ? clock : nil)!
    }

    /// 带本地时区的 ISO 8601：2026-12-16T15:00:00+08:00（给 MCP、命令行的 JSON）
    public static func isoString(_ date: Date, calendar: Calendar) -> String {
        let f = ISO8601DateFormatter()
        f.timeZone = calendar.timeZone
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    /// 给人看的截止：“今天 15:00”“明天”“12月20日 周日”“已逾期 2 天”
    public static func dueText(_ due: TaskDue, now: Date, calendar: Calendar) -> String {
        guard let start = due.dayStart(calendar) else { return due.text }
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: today, to: start).day ?? 0
        var dayText: String
        switch days {
        case 0: dayText = L("今天")
        case 1: dayText = L("明天")
        case 2: dayText = L("后天")
        case -1: dayText = L("昨天")
        default:
            let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: now)
            dayText = formatter(sameYear ? "MMMdEEE" : "yMMMd", calendar: calendar).string(from: start)
        }
        if let time = due.time { dayText += " " + time }
        return dayText
    }

    /// DateFormatter 建一个不便宜：按模板和时区留着（看板上每张卡片都要用）
    private static let formatters = Locked([String: DateFormatter]())

    static func formatter(_ template: String, calendar: Calendar) -> DateFormatter {
        let english = L10n.isEnglish
        let key = "\(template)|\(calendar.timeZone.identifier)|\(english)"
        return formatters.withLock { cache in
            if let f = cache[key] { return f }
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = english ? Locale(identifier: "en_US") : Locale(identifier: "zh_CN")
            f.setLocalizedDateFormatFromTemplate(template)
            cache[key] = f
            return f
        }
    }

    /// 本地时间的 “yyyy-MM-dd HH:mm”
    public static func short(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d-%02d-%02d %02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
    }
}
