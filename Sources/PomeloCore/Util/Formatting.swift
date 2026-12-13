import Foundation

public enum ByteFormat {
    /// 与访达一致，按 1000 进制显示。
    public static func string(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b < 1000 { return "\(Int(b)) B" }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var value = b / 1000
        var idx = 0
        while value >= 1000 && idx < units.count - 1 {
            value /= 1000
            idx += 1
        }
        let text: String
        if value >= 100 {
            text = String(format: "%.0f", value)
        } else if value >= 10 {
            text = String(format: "%.1f", value)
        } else {
            text = String(format: "%.2f", value)
        }
        return "\(text) \(units[idx])"
    }
}

public enum DateText {
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let fullFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    public static func day(_ date: Date?) -> String {
        guard let date else { return "—" }
        return dayFormatter.string(from: date)
    }

    public static func full(_ date: Date?) -> String {
        guard let date else { return "—" }
        return fullFormatter.string(from: date)
    }

    /// “3 天前”“2 个月前”。
    public static func relative(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return L("未知") }
        let s = now.timeIntervalSince(date)
        if s < 60 { return L("刚刚") }
        if s < 3600 { return L("\(Int(s / 60)) 分钟前") }
        if s < 86400 { return L("\(Int(s / 3600)) 小时前") }
        let days = Int(s / 86400)
        if days < 30 { return L("\(days) 天前") }
        if days < 365 { return L("\(days / 30) 个月前") }
        return L("\(days / 365) 年前")
    }
}
