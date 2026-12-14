import Foundation

/// 三个不用 API Key 的图源：地址拼法和返回结果的解析（网络请求在 App 里做，这里只管格式，方便测试）。
/// 请求里只带通用的 User-Agent（Dafeiyu/版本），不带任何个人信息。
public enum WallpaperFeeds {
    // MARK: 必应每日一图

    /// 必应最近几天的每日一图：idx 是从今天往前数第几天（最多 7），n 是张数（最多 8），两次请求合起来能拿到约 15 天。
    /// 中文区域用 www.bing.com；其他区域走 global.bing.com 并带 setmkt，不然会按网络所在地返回中文版
    public static func bingURL(idx: Int = 0, count: Int = 8, market: String) -> URL {
        let host = market == "zh-CN" ? "www.bing.com" : "global.bing.com"
        var c = URLComponents(string: "https://\(host)/HPImageArchive.aspx")!
        var q = [URLQueryItem(name: "format", value: "js"), URLQueryItem(name: "idx", value: String(idx)),
                 URLQueryItem(name: "n", value: String(count)), URLQueryItem(name: "mkt", value: market)]
        if market != "zh-CN" { q.append(URLQueryItem(name: "setmkt", value: market)) }
        c.queryItems = q
        return c.url!
    }

    /// 界面语言对应的必应区域（标题和版权说明的语言跟着它）
    public static func bingMarket(english: Bool) -> String { english ? "en-US" : "zh-CN" }

    public static func parseBing(_ data: Data) -> [WallpaperItem] {
        struct Response: Decodable {
            struct Image: Decodable {
                let startdate: String
                let urlbase: String
                let copyright: String
                let copyrightlink: String?
                let title: String?
                /// 允许用作壁纸（必应的说明：这些图只能用作壁纸）
                let wp: Bool?
            }
            let images: [Image]
        }
        guard let r = try? JSONDecoder().decode(Response.self, from: data) else { return [] }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "UTC")
        df.dateFormat = "yyyyMMdd"
        return r.images.compactMap { img in
            guard !img.urlbase.isEmpty, img.wp != false else { return nil }
            let base = img.urlbase.hasPrefix("http") ? img.urlbase : "https://www.bing.com" + img.urlbase
            // copyright 形如“标题 (© 作者/图片社)”：括号里是署名，前面是说明
            let (caption, credit) = splitBingCopyright(img.copyright)
            let title = (img.title?.isEmpty == false && img.title != "Info") ? img.title! : caption
            return WallpaperItem(
                id: "bing:" + img.startdate, source: .bing, title: title,
                credit: credit.isEmpty ? img.copyright : credit,
                thumbURL: URL(string: base + "_800x480.jpg"),
                fullURL: URL(string: base + "_UHD.jpg"),
                pageURL: img.copyrightlink.flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil },
                license: nil,
                date: df.date(from: img.startdate))
        }
    }

    /// “标题 (© 作者/图片社)” → (“标题”, “© 作者/图片社”)；中文区域的括号可能是全角
    static func splitBingCopyright(_ s: String) -> (String, String) {
        for (open, close) in [("(", ")"), ("（", "）")] { // l10n:keep
            if let o = s.range(of: open, options: .backwards), s.hasSuffix(close) {
                let caption = s[..<o.lowerBound].trimmingCharacters(in: .whitespaces)
                let credit = s[o.upperBound..<s.index(s.endIndex, offsetBy: -close.count)].trimmingCharacters(in: .whitespaces)
                return (caption, credit)
            }
        }
        return (s, "")
    }

    // MARK: Unsplash 摄影（Lorem Picsum）

    /// Lorem Picsum 的图片列表（都是 Unsplash 上的作品，Unsplash 许可）
    public static func picsumListURL(page: Int, limit: Int = 60) -> URL {
        URL(string: "https://picsum.photos/v2/list?page=\(max(1, page))&limit=\(limit)")!
    }

    /// 只要横图、原图宽 ≥ 3000 的（壁纸要够清楚）
    public static func parsePicsum(_ data: Data) -> [WallpaperItem] {
        struct Photo: Decodable {
            let id: String
            let author: String
            let width: Int
            let height: Int
            let url: String
            let download_url: String
        }
        guard let photos = try? JSONDecoder().decode([Photo].self, from: data) else { return [] }
        return photos.compactMap { p in
            guard p.width >= 3000, p.width > p.height, Double(p.width) / Double(p.height) <= 2.4 else { return nil }
            return WallpaperItem(
                id: "picsum:" + p.id, source: .picsum, title: "Unsplash #\(p.id)", credit: p.author,
                thumbURL: URL(string: "https://picsum.photos/id/\(p.id)/640/400"),
                fullURL: URL(string: "https://picsum.photos/id/\(p.id)/\(p.width)/\(p.height)"),
                pageURL: URL(string: p.url),
                license: "Unsplash License", date: nil)
        }
    }

    // MARK: 维基共享资源每日图片

    /// 第一步：这些日子的“每日图片”各是哪个文件（Template:Potd/2026-12-14 页面里用到的那张图），一次最多 50 天
    public static func commonsPotdURL(dates: [Date]) -> URL {
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        c.queryItems = [URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "format", value: "json"),
                        URLQueryItem(name: "formatversion", value: "2"), URLQueryItem(name: "prop", value: "images"),
                        URLQueryItem(name: "imlimit", value: "max"),
                        URLQueryItem(name: "titles", value: dates.prefix(50).map { "Template:Potd/" + dayString($0) }.joined(separator: "|"))]
        return c.url!
    }

    /// 日期（yyyy-MM-dd）→ 文件名（File:…）
    public static func parseCommonsPotd(_ data: Data) -> [String: String] {
        struct Response: Decodable {
            struct Query: Decodable {
                struct Page: Decodable {
                    struct Image: Decodable { let title: String }
                    let title: String
                    let images: [Image]?
                }
                let pages: [Page]
            }
            let query: Query?
        }
        guard let pages = (try? JSONDecoder().decode(Response.self, from: data))?.query?.pages else { return [:] }
        var out: [String: String] = [:]
        for page in pages {
            guard page.title.hasPrefix("Template:Potd/"), let file = page.images?.first?.title else { continue }
            out[String(page.title.dropFirst("Template:Potd/".count))] = file
        }
        return out
    }

    /// 第二步：这些文件的尺寸、960 宽的缩略图地址、作者、许可证、说明（说明按界面语言取）
    public static func commonsInfoURL(files: [String], language: String) -> URL {
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        c.queryItems = [URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "format", value: "json"),
                        URLQueryItem(name: "formatversion", value: "2"), URLQueryItem(name: "prop", value: "imageinfo"),
                        URLQueryItem(name: "iiprop", value: "url|size|extmetadata"),
                        URLQueryItem(name: "iiurlwidth", value: "960"),
                        URLQueryItem(name: "iiextmetadatafilter", value: "Artist|LicenseShortName|ImageDescription|ObjectName"),
                        URLQueryItem(name: "iiextmetadatalanguage", value: language),
                        URLQueryItem(name: "titles", value: files.prefix(50).joined(separator: "|"))]
        return c.url!
    }

    /// days：文件名 → 日期（yyyy-MM-dd）。只要普通比例的横图（宽高比 1.3–2.4，不要全景）、原图宽 ≥ 1920、JPEG / PNG 的。
    /// 维基只按几种固定宽度出缩略图（960、1920、3840……，别的宽度会报错），所以网格用 960 宽、设壁纸用 3840 宽（原图更小就用原图）
    public static func parseCommonsInfo(_ data: Data, days: [String: String]) -> [WallpaperItem] {
        struct Response: Decodable {
            struct Query: Decodable {
                struct Page: Decodable {
                    struct Info: Decodable {
                        struct Meta: Decodable { let value: String? }
                        let url: String
                        let descriptionurl: String?
                        let width: Int
                        let height: Int
                        let thumburl: String?
                        let extmetadata: [String: Meta]?
                    }
                    let title: String
                    let imageinfo: [Info]?
                }
                let pages: [Page]
            }
            let query: Query?
        }
        guard let pages = (try? JSONDecoder().decode(Response.self, from: data))?.query?.pages else { return [] }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "UTC")
        df.dateFormat = "yyyy-MM-dd"
        return pages.compactMap { page in
            guard let info = page.imageinfo?.first, let day = days[page.title], info.width >= 1920, info.height > 0 else { return nil }
            let ratio = Double(info.width) / Double(info.height)
            let ext = (page.title as NSString).pathExtension.lowercased()
            guard (1.3...2.4).contains(ratio), ["jpg", "jpeg", "png"].contains(ext) else { return nil }
            let meta = info.extmetadata ?? [:]
            func text(_ key: String) -> String { stripHTML(meta[key]?.value ?? "") }
            let description = text("ImageDescription")
            let name = text("ObjectName")
            let title = description.isEmpty ? (name.isEmpty ? (page.title as NSString).deletingPathExtension : name) : description
            let thumb = info.thumburl ?? info.url
            let full = info.width > 3840 && info.thumburl != nil ? resizedCommonsThumb(thumb, width: 3840) : info.url
            let license = text("LicenseShortName")
            return WallpaperItem(
                id: "commons:" + day, source: .commons, title: String(title.prefix(120)),
                credit: text("Artist"),
                thumbURL: URL(string: thumb), fullURL: URL(string: full),
                pageURL: info.descriptionurl.flatMap(URL.init(string:)),
                license: license.isEmpty ? nil : license, date: df.date(from: day))
        }
        .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// UTC 的 yyyy-MM-dd（维基的每日图片按 UTC 日期换）
    public static func dayString(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "UTC")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    /// 去掉 HTML 标签、解开常见的转义、合并空白
    static func stripHTML(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (k, v) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " ", "\u{200B}": ""] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// …/thumb/a/ab/Name.jpg/640px-Name.jpg → …/960px-Name.jpg（不是缩略图地址就原样返回）
    static func resizedCommonsThumb(_ url: String, width: Int) -> String {
        guard url.contains("/thumb/"), let slash = url.range(of: "/", options: .backwards),
              let px = url[slash.upperBound...].range(of: "px-") else { return url }
        return String(url[..<slash.upperBound]) + "\(width)" + String(url[px.lowerBound...])
    }
}
