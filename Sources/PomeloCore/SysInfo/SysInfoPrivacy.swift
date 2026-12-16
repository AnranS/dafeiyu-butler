import Foundation

// 设备、卷宗、网络接口的名字是系统（或者用户自己）起的，里面常带着人名：“某某的 AirPods Pro”“X's iPhone Camera”。
// 序列号这种整个打码；名字只把人名那一段换成圆点，剩下的照常显示（不然看不出哪个设备是哪个）。
// 两条规则：一是所有格（“某某的……”“X's ……”“…… de X”），二是用户自己的名字（全名、账户名、电脑名里的主人）出现在哪儿就换哪儿。

enum SysInfoPrivacy {
    static let dots = "••••"

    /// 主人在前面的写法：“某某的 AirPods”“某某's iPhone”“某某のiPad”“某某의 Mac”
    private static let prefixMarkers = ["’s", "'s", "的", "の", "의"]  // l10n:keep 各种语言里的所有格
    /// 主人在后面的写法：“AirPods Pro de Jean”“AirPods von Hans”
    private static let suffixMarkers = [" de ", " von ", " van ", " di "]

    /// 名字里“主人”那一段的位置；不是所有格的样子返回 nil
    private static func ownerRange(in name: String) -> Range<String.Index>? {
        for marker in prefixMarkers {
            guard let range = name.range(of: marker) else { continue }
            // “X's” 后面得是空格或者结尾，免得把普通的词拆开
            if marker.hasSuffix("s"), range.upperBound < name.endIndex, name[range.upperBound].isLetter { continue }
            let owner = name[..<range.lowerBound]
            if owner.contains(where: { !$0.isWhitespace }) { return name.startIndex..<range.lowerBound }
        }
        for marker in suffixMarkers {
            guard let range = name.range(of: marker, options: .caseInsensitive) else { continue }
            let owner = name[range.upperBound...]
            if owner.contains(where: { !$0.isWhitespace }) { return range.upperBound..<name.endIndex }
        }
        return nil
    }

    /// “某某的 AirPods Pro” → “••••的 AirPods Pro”。不是所有格的样子返回 nil（不用打码）
    static func ownerMasked(_ name: String) -> String? {
        guard let range = ownerRange(in: name) else { return nil }
        return name.replacingCharacters(in: range, with: dots)
    }

    /// 所有格里的主人：“某某的 Mac Studio” → “某某”
    static func owner(of name: String) -> String? {
        guard let range = ownerRange(in: name) else { return nil }
        let owner = name[range].trimmingCharacters(in: .whitespaces)
        return owner.isEmpty ? nil : owner
    }

    /// 太常见、不算人名的词（账户名叫 admin、电脑名叫 “Mac Studio” 的时候别把它们当人名）
    private static let commonWords: Set<String> = [
        "mac", "macbook", "imac", "macos", "studio", "mini", "pro", "air", "max", "ultra", "apple", "iphone", "ipad", "airpods",
        "admin", "administrator", "user", "root", "guest", "home", "work", "office", "test", "dev", "the", "and", "usb", "ssd", "hdd", "wifi",
    ]

    /// 用户的名字：全名和它的各段、账户名、电脑名里的主人。长的在前（先换长的，短的才不会把长的拆碎）
    static func tokens(fullName: String, userName: String, computerName: String?) -> [String] {
        func parts(_ text: String) -> [String] {
            text.split(whereSeparator: { $0.isWhitespace || "-_.,·".contains($0) }).map(String.init)
        }
        var raw = [fullName, userName] + parts(fullName)
        if let computerName, let owner = owner(of: computerName) { raw += [owner] + parts(owner) }
        var seen = Set<String>()
        var out: [String] = []
        for candidate in raw {
            let token = candidate.trimmingCharacters(in: .whitespaces)
            let key = token.lowercased()
            // 英文字母、数字写的至少 3 个字符，别的文字（中文名）至少 2 个：太短的会到处误伤
            let minimum = token.allSatisfy { $0.isASCII } ? 3 : 2
            guard token.count >= minimum, !commonWords.contains(key), seen.insert(key).inserted else { continue }
            out.append(token)
        }
        return out.sorted { $0.count > $1.count }
    }

    /// 文字里出现用户名字的地方换成圆点（不分大小写）
    static func replacingTokens(in text: String, tokens: [String]) -> String {
        var out = text
        for token in tokens {
            out = out.replacingOccurrences(of: token, with: dots, options: [.caseInsensitive])
        }
        return out
    }

    /// 整份报告过一遍：标题、名称、值里出现用户名字的地方换成圆点（建的时候已经按所有格处理过的，接着处理）。
    /// 整个打码的值（sensitive）不用管
    static func apply(to sections: inout [SysInfoSection], tokens: [String]) {
        guard !tokens.isEmpty else { return }
        func masked(_ full: String, _ current: String?) -> String? {
            let result = replacingTokens(in: current ?? full, tokens: tokens)
            return result == full ? nil : result
        }
        func apply(_ item: inout SysInfoItem) {
            item.maskedLabel = masked(item.label, item.maskedLabel)
            if !item.sensitive { item.maskedValue = masked(item.value, item.maskedValue) }
        }
        for s in sections.indices {
            for i in sections[s].items.indices { apply(&sections[s].items[i]) }
            for b in sections[s].blocks.indices {
                sections[s].blocks[b].maskedTitle = masked(sections[s].blocks[b].title, sections[s].blocks[b].maskedTitle)
                for i in sections[s].blocks[b].items.indices { apply(&sections[s].blocks[b].items[i]) }
            }
        }
    }
}
