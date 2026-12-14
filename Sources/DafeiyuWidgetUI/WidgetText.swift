import Foundation

// 小组件的文字：和 App 用同一份翻译（en.lproj/Localizable.strings，中文原文作 key，scripts/l10n.py 统一检查），
// 但语言跟随 App 的设置（快照里的 lang），而不是系统语言——小组件扩展是单独的进程，拿不到 App 的单独语言设置。

/// `WL("剩 \(n)%", lang)`：插值在 key 里写成 %@，和 App 的 L() 规则一样
public struct WKey: ExpressibleByStringInterpolation, Sendable {
    public let key: String
    public let args: [String]

    public init(stringLiteral value: String) {
        key = value
        args = []
    }

    public init(stringInterpolation: Interpolation) {
        key = stringInterpolation.key
        args = stringInterpolation.args
    }

    public struct Interpolation: StringInterpolationProtocol {
        var key = ""
        var args: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { key += literal.replacingOccurrences(of: "%", with: "%%") }
        public mutating func appendInterpolation<T>(_ value: T) {
            key += "%@"
            args.append("\(value)")
        }
    }
}

/// 按小组件语言翻译
public func WL(_ k: WKey, _ lang: WidgetLanguage) -> String {
    let format = lang == .en ? (WidgetLanguage.english[k.key] ?? k.key) : k.key
    if k.args.isEmpty { return format }
    return String(format: format, arguments: k.args.map { $0 as NSString })
}

public enum WidgetLanguage: String, Sendable {
    case zhHans = "zh-Hans"
    case en

    /// 快照里写的语言；没有快照时跟随系统（扩展的 Bundle 里有 zh-Hans 和 en 两种）
    public init(snapshot: String?) {
        if let s = snapshot {
            self = s.hasPrefix("en") ? .en : .zhHans
        } else {
            self = (Bundle.main.preferredLocalizations.first ?? "zh-Hans").hasPrefix("en") ? .en : .zhHans
        }
    }

    public var locale: Locale { Locale(identifier: self == .en ? "en_US" : "zh_CN") }

    /// 英文翻译表
    static let english: [String: String] = {
        var paths: [String] = []
        if let p = Bundle.main.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: "en") { paths.append(p) }
        #if DEBUG
        // swift run 时没有 App 包，回退到仓库里的翻译（仅调试构建）
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        paths.append(repo.appendingPathComponent("Resources/Localization/en.lproj/Localizable.strings").path)
        #endif
        for p in paths {
            if let d = NSDictionary(contentsOfFile: p) as? [String: String] { return d }
        }
        return [:]
    }()
}

/// 数字格式（小组件用，和 App 的 TokenFormat / ByteFormat 一致）
public enum WidgetFormat {
    /// 14:05
    public static func clock(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    /// 1.2B / 34.6M / 151K（中英文一样）
    public static func tokens(_ n: Int64, _ lang: WidgetLanguage) -> String {
        let v = Double(n)
        switch abs(v) {
        case 1e12...: return trim(v / 1e12) + "T"
        case 1e9...: return trim(v / 1e9) + "B"
        case 1e6...: return trim(v / 1e6) + "M"
        case 1e3...: return trim(v / 1e3) + "K"
        default: return "\(n)"
        }
    }

    /// 字节：和 App 的 ByteFormat 一样（1000 进制、三位有效数字，与访达一致）：205 GB / 12.6 GB / 1.25 TB
    public static func bytes(_ n: Int64) -> String {
        let b = Double(max(0, n))
        if b < 1000 { return "\(Int(b)) B" }
        let units = ["KB", "MB", "GB", "TB", "PB"]
        var value = b / 1000
        var i = 0
        while value >= 1000 && i < units.count - 1 {
            value /= 1000
            i += 1
        }
        let text = value >= 100 ? String(format: "%.0f", value) : value >= 10 ? String(format: "%.1f", value) : String(format: "%.2f", value)
        return "\(text) \(units[i])"
    }

    static func trim(_ v: Double) -> String {
        let a = abs(v)
        var s = a >= 100 ? String(format: "%.0f", v) : a >= 10 ? String(format: "%.1f", v) : String(format: "%.2f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }

    /// 5 小时 / 7 天
    public static func window(_ minutes: Int, _ lang: WidgetLanguage) -> String {
        if minutes > 0 && minutes % 1440 == 0 { return WL("\(minutes / 1440) 天", lang) }
        if minutes > 0 && minutes % 60 == 0 { return WL("\(minutes / 60) 小时", lang) }
        return WL("\(minutes) 分钟", lang)
    }

    /// 服务名
    public static func provider(_ p: String) -> String {
        switch p.lowercased() {
        case "codex": return "Codex"
        case "claude": return "Claude"
        case "agy", "antigravity": return "Antigravity"
        default: return p.prefix(1).uppercased() + p.dropFirst()
        }
    }
}
