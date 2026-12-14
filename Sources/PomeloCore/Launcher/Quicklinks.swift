import Foundation

/// 启动器的快捷链接：名字 + 网址模板，模板里的 {argument} 换成输入的内容（百分号编码）。
/// 带 {argument} 的会出现在搜索结果最后（“用百度搜索 …”），也可以用关键词直接调用（“bd 关键词”）；
/// 不带的是普通书签，按名字搜到后打开。
public struct Quicklink: Codable, Identifiable, Hashable, Sendable {
    public static let placeholder = "{argument}"

    public var id: UUID
    /// 名字。预设的名字存中文原文，显示时 L10n.lookup
    public var name: String
    /// 网址模板
    public var url: String
    /// 关键词（别名），可以为空
    public var keyword: String
    /// 在搜索结果最后显示“用 名字 搜索 …”
    public var fallback: Bool

    public init(id: UUID = UUID(), name: String, url: String, keyword: String = "", fallback: Bool = true) {
        self.id = id
        self.name = name
        self.url = url
        self.keyword = keyword
        self.fallback = fallback
    }

    public var takesArgument: Bool { url.contains(Self.placeholder) }

    /// 换上参数后的网址（模板无效时为 nil）
    public func url(for argument: String) -> URL? {
        WebQuery.expand(url, argument: argument)
    }

    /// 没有参数时打开的网址：书签本身，或带参数的模板所在网站的首页
    public var homeURL: URL? {
        guard takesArgument else { return WebQuery.expand(url, argument: "") }
        guard let probe = WebQuery.expand(url, argument: "x"), let comps = URLComponents(url: probe, resolvingAgainstBaseURL: false),
              let scheme = comps.scheme, let host = comps.host else { return nil }
        return URL(string: "\(scheme)://\(host)\(comps.port.map { ":\($0)" } ?? "")/")
    }

    /// 预设：百度、必应、GitHub、B 站、知乎、翻译（有道，国内能直接打开）
    public static var presets: [Quicklink] {
        [
            Quicklink(name: LKey("百度"), url: "https://www.baidu.com/s?wd={argument}", keyword: "bd"),
            Quicklink(name: LKey("必应"), url: "https://cn.bing.com/search?q={argument}", keyword: "bing"),
            Quicklink(name: "GitHub", url: "https://github.com/search?q={argument}&type=repositories", keyword: "gh"),
            Quicklink(name: LKey("B 站"), url: "https://search.bilibili.com/all?keyword={argument}", keyword: "bili"),
            Quicklink(name: LKey("知乎"), url: "https://www.zhihu.com/search?type=content&q={argument}", keyword: "zhihu"),
            Quicklink(name: LKey("翻译"), url: "https://www.youdao.com/result?word={argument}&lang=en", keyword: "fy"),
        ]
    }
}

public enum WebQuery {
    /// 百分号编码：只保留 RFC 3986 的非保留字符（字母、数字、- . _ ~），空格是 %20，& + # / ? = 都会编码
    public static func percentEncode(_ s: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// 把模板里的 {argument} 换成编码后的参数；结果必须是 http / https 网址（或其他带 scheme 的链接）
    public static func expand(_ template: String, argument: String) -> URL? {
        let t = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let s = t.replacingOccurrences(of: Quicklink.placeholder, with: percentEncode(argument.trimmingCharacters(in: .whitespaces)))
        guard let url = URL(string: s), let scheme = url.scheme, !scheme.isEmpty else { return nil }
        if scheme == "http" || scheme == "https" { return url.host?.isEmpty == false ? url : nil }
        return url
    }

    /// “bd 关键词”→（bd，关键词）：第一个词和后面的内容（中间至少一个空格）
    public static func splitKeyword(_ query: String) -> (keyword: String, rest: String)? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard let space = q.firstIndex(where: { $0.isWhitespace }) else { return nil }
        let rest = q[space...].trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return nil }
        return (String(q[..<space]), rest)
    }

    /// 常见的顶级域名（裸域名只认这些，免得把 readme.md、main.swift 当成网址）
    static let topLevelDomains: Set<String> = [
        "com", "net", "org", "cn", "io", "dev", "ai", "co", "me", "tv", "cc", "info", "xyz", "top", "edu", "gov",
        "uk", "jp", "de", "fr", "us", "hk", "tw", "sg", "kr", "ru", "ca", "au", "in", "eu", "nl", "it", "es", "ch",
        "se", "no", "fi", "pl", "br", "so", "im", "gg", "site", "online", "tech", "store", "blog", "wiki", "link",
        "fm", "cloud", "page", "art", "vip", "shop", "news", "biz", "one", "pro", "work", "live", "life", "fun", "run",
        "tools", "codes", "games", "studio", "space", "website", "net.cn", "com.cn", "org.cn", "gov.cn", "edu.cn",
    ]

    /// 输入像网址或域名时返回要打开的网址：https://…、github.com/x、baidu.com、localhost:3000、192.168.1.1:8080/x。
    /// 带空格、像邮箱、像文件名（readme.md）的不算
    public static func url(from query: String) -> URL? {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !q.contains(where: { $0.isWhitespace }) else { return nil }
        let lower = q.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard let url = URL(string: q), let host = url.host, !host.isEmpty else { return nil }
            return url
        }
        guard !q.contains("@"), !q.hasPrefix("."), !q.hasPrefix("/") else { return nil }
        // 主机部分：到第一个 / ? # 为止，再去掉端口
        let hostPart = q.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        var host = String(hostPart)
        if let colon = host.lastIndex(of: ":") {
            let port = host[host.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy(\.isNumber), let n = Int(port), n > 0, n < 65_536 else { return nil }
            host = String(host[..<colon])
        }
        let h = host.lowercased()
        let scheme: String
        if h == "localhost" {
            scheme = "http"
        } else if isIPv4(h) {
            scheme = "http"
        } else {
            let labels = h.split(separator: ".", omittingEmptySubsequences: false)
            guard labels.count >= 2, labels.allSatisfy({ isDomainLabel($0) }) else { return nil }
            let tld = String(labels[labels.count - 1])
            let two = labels.count >= 3 ? String(labels[labels.count - 2]) + "." + tld : ""
            guard topLevelDomains.contains(tld) || topLevelDomains.contains(two) else { return nil }
            scheme = "https"
        }
        return URL(string: "\(scheme)://\(q)")
    }

    static func isDomainLabel(_ s: Substring) -> Bool {
        guard !s.isEmpty, s.count <= 63, s.first != "-", s.last != "-" else { return false }
        return s.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }
    }

    static func isIPv4(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { p in
            !p.isEmpty && p.count <= 3 && p.allSatisfy(\.isNumber) && (Int(p) ?? 256) <= 255
        }
    }
}
