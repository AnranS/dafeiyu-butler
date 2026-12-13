import CryptoKit
import Foundation

/// 启动器里的开发小工具：输入特定格式时直接给出结果，回车复制。纯计算，方便测试。
public struct DevToolResult: Sendable, Identifiable, Hashable {
    public struct Alternative: Sendable, Hashable {
        public var title: String
        public var value: String
    }

    public var id: String
    /// 主要结果（回车复制它）
    public var value: String
    /// 说明：“时间戳 → 本地时间”
    public var subtitle: String
    public var symbol: String
    /// 颜色工具的色值（显示色块）
    public var colorHex: String?
    /// 其他格式（⌘K 里逐个复制）
    public var alternatives: [Alternative] = []
}

public enum DevTools {
    public static func results(for rawQuery: String, clipboard: String? = nil, now: Date = Date(), timeZone: TimeZone = .current) -> [DevToolResult] {
        let query = rawQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        let lower = query.lowercased()
        var out: [DevToolResult] = []

        // 时间戳 ↔ 日期
        if ["now", "ts", "timestamp", "时间戳", "unix"].contains(lower) {  // l10n:keep 输入关键词
            let s = Int(now.timeIntervalSince1970)
            out.append(DevToolResult(id: "tool:now", value: String(s), subtitle: L("当前时间戳（秒）· \(format(now, timeZone))"), symbol: "clock",
                                     alternatives: [.init(title: L("毫秒"), value: String(Int(now.timeIntervalSince1970 * 1000))),
                                                    .init(title: "ISO 8601", value: iso(now))]))
        } else if let date = timestamp(query) {
            out.append(DevToolResult(id: "tool:ts", value: format(date, timeZone), subtitle: L("时间戳 → 本地时间（\(timeZone.identifier)）"),
                                     symbol: "clock",
                                     alternatives: [.init(title: "UTC", value: format(date, TimeZone(identifier: "UTC")!)),
                                                    .init(title: "ISO 8601", value: iso(date))]))
        } else if let date = parseDate(query, timeZone) {
            out.append(DevToolResult(id: "tool:date", value: String(Int(date.timeIntervalSince1970)), subtitle: L("日期 → 时间戳（秒）"),
                                     symbol: "clock", alternatives: [.init(title: L("毫秒"), value: String(Int(date.timeIntervalSince1970 * 1000)))]))
        }

        // UUID
        if lower == "uuid" || lower == "guid" {
            let u = UUID().uuidString
            out.append(DevToolResult(id: "tool:uuid", value: u.lowercased(), subtitle: L("新的 UUID（每次打开都不同）"), symbol: "number",
                                     alternatives: [.init(title: L("大写"), value: u)]))
        }

        // 带前缀的编码 / 哈希：b64 文本、b64d …、url …、urld …、md5 …、sha1 …、sha256 …
        if let (cmd, arg) = split(query) {
            switch cmd {
            case "b64", "base64":
                out.append(DevToolResult(id: "tool:b64", value: Data(arg.utf8).base64EncodedString(), subtitle: L("Base64 编码"), symbol: "lock.doc"))
            case "b64d", "base64d", "unb64":
                if let d = Data(base64Encoded: padded(arg)), let s = String(data: d, encoding: .utf8) {
                    out.append(DevToolResult(id: "tool:b64d", value: s, subtitle: L("Base64 解码"), symbol: "lock.open"))
                }
            case "url", "urlencode":
                out.append(DevToolResult(id: "tool:url", value: arg.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? arg,
                                         subtitle: L("URL 编码"), symbol: "link"))
            case "urld", "urldecode":
                out.append(DevToolResult(id: "tool:urld", value: arg.removingPercentEncoding ?? arg, subtitle: L("URL 解码"), symbol: "link"))
            case "md5":
                out.append(DevToolResult(id: "tool:md5", value: hex(Insecure.MD5.hash(data: Data(arg.utf8))), subtitle: "MD5", symbol: "number.square"))
            case "sha1":
                out.append(DevToolResult(id: "tool:sha1", value: hex(Insecure.SHA1.hash(data: Data(arg.utf8))), subtitle: "SHA-1", symbol: "number.square"))
            case "sha256":
                out.append(DevToolResult(id: "tool:sha256", value: hex(SHA256.hash(data: Data(arg.utf8))), subtitle: "SHA-256", symbol: "number.square"))
            case "hex":
                if let n = Int(arg) { out.append(DevToolResult(id: "tool:hex", value: "0x" + String(n, radix: 16, uppercase: true), subtitle: L("十进制 → 十六进制"), symbol: "number")) }
            default:
                break
            }
        }
        // 自动识别：含 %XX 的就提供解码
        if !query.contains(" "), query.range(of: #"%[0-9A-Fa-f]{2}"#, options: .regularExpression) != nil,
           let decoded = query.removingPercentEncoding, decoded != query {
            out.append(DevToolResult(id: "tool:urld-auto", value: decoded, subtitle: L("URL 解码"), symbol: "link"))
        }

        // 进制：0x1F、0b1010、0o17
        if let n = radixNumber(lower) {
            out.append(DevToolResult(id: "tool:radix", value: String(n), subtitle: L("→ 十进制"), symbol: "number",
                                     alternatives: [.init(title: L("十六进制"), value: "0x" + String(n, radix: 16, uppercase: true)),
                                                    .init(title: L("二进制"), value: "0b" + String(n, radix: 2))]))
        }

        // 颜色：#RGB、#RRGGBB、#RRGGBBAA、rgb(…)
        if let c = color(query) { out.append(c) }

        // JSON：直接粘贴进来，或输入 json 处理剪贴板里的
        let jsonSource = lower == "json" ? clipboard : (query.hasPrefix("{") || query.hasPrefix("[") ? query : nil)
        if let src = jsonSource, let pretty = prettyJSON(src) {
            out.append(DevToolResult(id: "tool:json", value: pretty.pretty, subtitle: lower == "json" ? L("格式化剪贴板里的 JSON") : L("格式化 JSON"),
                                     symbol: "curlybraces", alternatives: [.init(title: L("压缩成一行"), value: pretty.compact)]))
        }
        return out
    }

    // MARK: 时间

    /// 10 位秒、13 位毫秒的时间戳
    static func timestamp(_ q: String) -> Date? {
        guard q.allSatisfy(\.isNumber), q.count == 10 || q.count == 13, let n = Double(q) else { return nil }
        return Date(timeIntervalSince1970: q.count == 13 ? n / 1000 : n)
    }

    static func parseDate(_ q: String, _ tz: TimeZone) -> Date? {
        guard q.first?.isNumber == true, q.count >= 10, q.count <= 30 else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: q) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: q) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd"] {
            f.dateFormat = fmt
            if let d = f.date(from: q) { return d }
        }
        return nil
    }

    static func format(_ d: Date, _ tz: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: d)
    }

    static func iso(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }

    // MARK: 工具

    /// “命令 参数”
    static func split(_ q: String) -> (String, String)? {
        guard let space = q.firstIndex(of: " ") else { return nil }
        let arg = q[q.index(after: space)...].trimmingCharacters(in: .whitespaces)
        guard !arg.isEmpty else { return nil }
        return (q[..<space].lowercased(), arg)
    }

    static func padded(_ b64: String) -> String {
        let s = b64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return s + String(repeating: "=", count: (4 - s.count % 4) % 4)
    }

    static func hex<D: Digest>(_ d: D) -> String { d.map { String(format: "%02x", $0) }.joined() }

    static func radixNumber(_ q: String) -> Int? {
        if q.hasPrefix("0x"), q.count > 2, let n = Int(q.dropFirst(2), radix: 16) { return n }
        if q.hasPrefix("0b"), q.count > 2, let n = Int(q.dropFirst(2), radix: 2) { return n }
        if q.hasPrefix("0o"), q.count > 2, let n = Int(q.dropFirst(2), radix: 8) { return n }
        return nil
    }

    static func color(_ q: String) -> DevToolResult? {
        var r = 0.0, g = 0.0, b = 0.0, a = 1.0
        let s = q.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") {
            let h = String(s.dropFirst())
            guard [3, 6, 8].contains(h.count), let v = UInt64(h, radix: 16) else { return nil }
            switch h.count {
            case 3:
                r = Double((v >> 8) & 0xF) * 17 / 255; g = Double((v >> 4) & 0xF) * 17 / 255; b = Double(v & 0xF) * 17 / 255
            case 6:
                r = Double((v >> 16) & 0xFF) / 255; g = Double((v >> 8) & 0xFF) / 255; b = Double(v & 0xFF) / 255
            default:
                r = Double((v >> 24) & 0xFF) / 255; g = Double((v >> 16) & 0xFF) / 255; b = Double((v >> 8) & 0xFF) / 255; a = Double(v & 0xFF) / 255
            }
        } else if s.lowercased().hasPrefix("rgb") {
            let nums = s.split(whereSeparator: { !$0.isNumber && $0 != "." }).compactMap { Double($0) }
            guard nums.count >= 3, nums.prefix(3).allSatisfy({ $0 <= 255 }) else { return nil }
            r = nums[0] / 255; g = nums[1] / 255; b = nums[2] / 255
            if nums.count >= 4 { a = min(1, nums[3]) }
        } else {
            return nil
        }
        let R = Int((r * 255).rounded()), G = Int((g * 255).rounded()), B = Int((b * 255).rounded())
        let hexValue = String(format: "#%02X%02X%02X", R, G, B)
        // HSL
        let maxC = max(r, g, b), minC = min(r, g, b), l = (maxC + minC) / 2
        var hue = 0.0, sat = 0.0
        if maxC != minC {
            let d = maxC - minC
            sat = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC)
            if maxC == r { hue = (g - b) / d + (g < b ? 6 : 0) } else if maxC == g { hue = (b - r) / d + 2 } else { hue = (r - g) / d + 4 }
            hue *= 60
        }
        func f(_ x: Double) -> String { String(format: "%.3f", x) }
        let rgbText = a < 1 ? "rgba(\(R), \(G), \(B), \(String(format: "%.2f", a)))" : "rgb(\(R), \(G), \(B))"
        return DevToolResult(
            id: "tool:color", value: hexValue, subtitle: L("颜色 · \(rgbText)"), symbol: "circle.fill", colorHex: hexValue,
            alternatives: [
                .init(title: "rgb", value: rgbText),
                .init(title: "hsl", value: "hsl(\(Int(hue.rounded())), \(Int((sat * 100).rounded()))%, \(Int((l * 100).rounded()))%)"),
                .init(title: "SwiftUI", value: "Color(red: \(f(r)), green: \(f(g)), blue: \(f(b))\(a < 1 ? ", opacity: \(f(a))" : ""))"),
                .init(title: "NSColor", value: "NSColor(srgbRed: \(f(r)), green: \(f(g)), blue: \(f(b)), alpha: \(f(a)))"),
            ])
    }

    static func prettyJSON(_ text: String) -> (pretty: String, compact: String)? {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]),
              obj is [Any] || obj is [String: Any],
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let compact = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return (String(decoding: pretty, as: UTF8.self), String(decoding: compact, as: UTF8.self))
    }
}

extension CharacterSet {
    /// URL 查询参数值里可以不编码的字符
    static let urlQueryValueAllowed: CharacterSet = {
        var s = CharacterSet.alphanumerics
        s.insert(charactersIn: "-._~")
        return s
    }()
}
