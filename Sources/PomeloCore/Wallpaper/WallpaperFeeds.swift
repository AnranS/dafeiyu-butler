import Foundation

/// 不用 API Key 的图源：地址拼法和返回结果的解析（网络请求在 App 里做，这里只管格式，方便测试）。
/// 只要至少 4K 的图（见 WallpaperOrientation.of）。请求里只带通用的 User-Agent（Dafeiyu/版本），不带任何个人信息。
public enum WallpaperFeeds {
    // MARK: - 必应每日一图（最近两周）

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
        return r.images.compactMap { img in
            // urlbase 形如 /th?id=OHR.FourGait_ZH-CN9285391293
            guard img.wp != false, let idRange = img.urlbase.range(of: "id=") else { return nil }
            let imageID = String(img.urlbase[idRange.upperBound...])
            guard let name = bingName(imageID) else { return nil }
            // copyright 形如“标题 (© 作者/图片社)”：括号里是署名，前面是说明
            let (caption, credit) = splitBingCopyright(img.copyright)
            let title = (img.title?.isEmpty == false && img.title != "Info") ? img.title! : caption
            return bingItem(imageID: imageID, name: name, date: date(img.startdate, format: "yyyyMMdd"), title: title,
                            credit: credit.isEmpty ? img.copyright : credit,
                            page: img.copyrightlink.flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil },
                            topicTexts: [title, caption])
        }
    }

    // MARK: - 必应历史（更早的每日一图）

    /// 更早的必应每日一图：GitHub 上 niumoo/bing-wallpaper 每天记下来的列表（Markdown，每行“日期 | [说明 (© 署名)](图片地址)”）。
    /// 中文列表从 2023 年 2 月开始；根目录的列表从 2021 年 2 月开始，几乎都是英文（美国区）的。图片本身还是从必应下载
    public static let bingArchiveChinese = "zh-cn/bing-wallpaper.md"
    public static let bingArchiveRoot = "bing-wallpaper.md"

    /// mirror 0 走 jsDelivr（国内也快），1 走 GitHub 原始文件
    public static func bingArchiveURL(path: String, mirror: Int) -> URL {
        mirror == 0 ? URL(string: "https://cdn.jsdelivr.net/gh/niumoo/bing-wallpaper@main/\(path)")!
                    : URL(string: "https://raw.githubusercontent.com/niumoo/bing-wallpaper/main/\(path)")!
    }

    /// 历史列表里的一行
    public struct BingArchiveEntry: Equatable, Sendable {
        /// yyyy-MM-dd
        public var day: String
        /// 图片编号，比如 OHR.FourGait_ZH-CN9285391293
        public var imageID: String
        /// 不分区域的名字，比如 FourGait（同一张图在各区域的名字一样）
        public var name: String
        /// 区域，比如 ZH-CN、EN-US
        public var market: String
        public var caption: String
        public var credit: String
    }

    public static func parseBingArchive(_ text: String) -> [BingArchiveEntry] {
        var out: [BingArchiveEntry] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.count > 16, line.hasPrefix("20") else { continue }
            let day = String(line.prefix(10))
            guard day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
                  let open = line.range(of: "| ["), let close = line.range(of: "](", options: .backwards),
                  open.upperBound <= close.lowerBound,
                  let end = line[close.upperBound...].firstIndex(of: ")") else { continue }
            let text = String(line[open.upperBound..<close.lowerBound])
            let url = String(line[close.upperBound..<end])
            guard let id = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "id" })?.value else { continue }
            // id=OHR.Name_ZH-CN123_UHD.jpg → OHR.Name_ZH-CN123
            let imageID = id.components(separatedBy: "_UHD").first ?? id
            guard let name = bingName(imageID) else { continue }
            let (caption, credit) = splitBingCopyright(text)
            out.append(BingArchiveEntry(day: day, imageID: imageID, name: name, market: bingMarketCode(imageID),
                                        caption: caption, credit: credit))
        }
        return out
    }

    /// 把历史列表变成壁纸：中文界面用中文列表和根目录列表里的中文条目，中文列表开始之前的那些年只有英文条目，也加上（标题是英文的）；
    /// 分类时也看同一张图的英文说明。英文界面只用根目录列表里的英文（美国区）条目。同名的只留一张，新的在前
    public static func bingArchiveItems(chinese: [BingArchiveEntry], root: [BingArchiveEntry], english: Bool) -> [WallpaperItem] {
        let us = root.filter { $0.market == "EN-US" }
        let englishCaptions = Dictionary(us.map { ($0.name, $0.caption) }, uniquingKeysWith: { a, _ in a })
        let entries: [BingArchiveEntry]
        // 中文列表没拿到时退回英文条目，总比没有强
        if english || chinese.isEmpty {
            entries = us
        } else {
            let start = chinese.map(\.day).min() ?? ""
            entries = chinese + root.filter { $0.market == "ZH-CN" } + us.filter { $0.day < start }
        }
        var seen = Set<String>()
        return entries
            .filter { seen.insert($0.name).inserted }
            .map { e in
                bingItem(imageID: e.imageID, name: e.name, date: date(e.day, format: "yyyy-MM-dd"), title: e.caption,
                         credit: e.credit, page: nil, topicTexts: [e.caption, englishCaptions[e.name] ?? ""])
            }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// 原图用 UHD（3840×2160，较早的图常常更大）；缩略图让必应按 640×360 缩好
    static func bingItem(imageID: String, name: String, date: Date?, title: String, credit: String, page: URL?,
                         topicTexts: [String]) -> WallpaperItem {
        let base = "https://www.bing.com/th?id=" + imageID
        return WallpaperItem(
            id: "bing:" + name, source: .bing, title: title, credit: credit,
            thumbURL: URL(string: base + "_UHD.jpg&w=640&h=360&rs=1&c=4"),
            fullURL: URL(string: base + "_UHD.jpg"),
            pageURL: page, license: nil, date: date, width: 3840, height: 2160,
            topics: WallpaperTopicMatcher.topics(titles: topicTexts).map(\.rawValue))
    }

    /// OHR.FourGait_ZH-CN9285391293 → FourGait
    static func bingName(_ imageID: String) -> String? {
        let s = imageID.hasPrefix("OHR.") ? String(imageID.dropFirst(4)) : imageID
        guard let name = s.split(separator: "_").first, !name.isEmpty else { return nil }
        return String(name)
    }

    /// OHR.FourGait_ZH-CN9285391293 → ZH-CN
    static func bingMarketCode(_ imageID: String) -> String {
        guard let part = imageID.split(separator: "_").dropFirst().first else { return "" }
        return String(part.prefix { !$0.isNumber })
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

    // MARK: - 维基共享资源：精选图片（按分类搜）

    /// 尺寸条件（维基的搜索按宽高筛，比例在本地再筛一遍）。
    /// 竖图分两段（宽 2160–3839 且高 ≥ 3840、宽 3840–5999 且高 ≥ 6000），这样搜出来的都是高比宽大的
    public static func commonsSizeBands(_ o: WallpaperOrientation) -> [String] {
        switch o {
        case .landscape: return ["filew:>3839 fileh:>2159"]
        case .portrait: return ["filew:2160,3839 fileh:>3839", "filew:3840,5999 fileh:>5999"]
        }
    }

    /// 某个分类的精选图片，随机顺序（每次换一批）；只要图片的尺寸和 960 宽的缩略图，作者等信息另外取（那一步慢）
    public static func commonsSearchURL(topic: WallpaperTopic, band: String, limit: Int, offset: Int) -> URL? {
        guard let q = topic.commonsQuery else { return nil }
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        c.queryItems = [URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "format", value: "json"),
                        URLQueryItem(name: "formatversion", value: "2"), URLQueryItem(name: "generator", value: "search"),
                        URLQueryItem(name: "gsrnamespace", value: "6"), URLQueryItem(name: "gsrsearch", value: q + " " + band),
                        URLQueryItem(name: "gsrsort", value: "random"), URLQueryItem(name: "gsrlimit", value: String(limit)),
                        URLQueryItem(name: "gsroffset", value: String(offset)),
                        URLQueryItem(name: "prop", value: "imageinfo"), URLQueryItem(name: "iiprop", value: "url|size|mime"),
                        URLQueryItem(name: "iiurlwidth", value: "960")]
        return c.url!
    }

    /// 指定文件的尺寸和 960 宽的缩略图（每日图片的第二步），一次最多 50 个
    public static func commonsFilesURL(files: [String]) -> URL {
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        c.queryItems = [URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "format", value: "json"),
                        URLQueryItem(name: "formatversion", value: "2"), URLQueryItem(name: "prop", value: "imageinfo"),
                        URLQueryItem(name: "iiprop", value: "url|size|mime"), URLQueryItem(name: "iiurlwidth", value: "960"),
                        URLQueryItem(name: "titles", value: files.prefix(50).joined(separator: "|"))]
        return c.url!
    }

    /// 搜索结果或指定文件的结果 → 壁纸。只要 JPEG / PNG、至少 4K、朝向对的（orientation 为空就横竖都要）。
    /// days：文件名 → 日期（yyyy-MM-dd，每日图片用；给了就按日期排，新的在前，否则按搜索结果的顺序）。
    /// 维基只按几种固定宽度出缩略图（960、1920、3840……，别的宽度会报错），所以网格用 960 宽、设壁纸用 3840 宽（原图更小就用原图）
    public static func parseCommonsImages(_ data: Data, orientation: WallpaperOrientation?, days: [String: String] = [:],
                                          topic: WallpaperTopic? = nil) -> [WallpaperItem] {
        struct Response: Decodable {
            struct Query: Decodable {
                struct Page: Decodable {
                    struct Info: Decodable {
                        let url: String
                        let descriptionurl: String?
                        let width: Int
                        let height: Int
                        let thumburl: String?
                        let mime: String?
                    }
                    let title: String
                    let index: Int?
                    let imageinfo: [Info]?
                }
                let pages: [Page]
            }
            let query: Query?
        }
        guard let pages = (try? JSONDecoder().decode(Response.self, from: data))?.query?.pages else { return [] }
        let ordered = pages.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
        let items: [WallpaperItem] = ordered.compactMap { page in
            guard let info = page.imageinfo?.first, page.title.hasPrefix("File:") else { return nil }
            if !days.isEmpty, days[page.title] == nil { return nil }
            let ext = (page.title as NSString).pathExtension.lowercased()
            guard ["jpg", "jpeg", "png"].contains(ext), info.mime.map({ ["image/jpeg", "image/png"].contains($0) }) ?? true,
                  let o = WallpaperOrientation.of(width: info.width, height: info.height),
                  orientation == nil || o == orientation else { return nil }
            let thumb = stripQuery(info.thumburl ?? info.url)
            let full = info.width > 3840 && info.thumburl != nil ? resizedCommonsThumb(thumb, width: 3840) : stripQuery(info.url)
            let name = String(page.title.dropFirst("File:".count))
            return WallpaperItem(
                id: "commons:" + name, source: .commons, title: fileTitle(name), credit: "",
                thumbURL: URL(string: thumb), fullURL: URL(string: full),
                pageURL: info.descriptionurl.flatMap(URL.init(string:)),
                license: nil, date: days[page.title].flatMap { date($0, format: "yyyy-MM-dd") },
                width: info.width, height: info.height,
                topics: topic.flatMap { $0 == .all || $0 == .daily ? nil : [$0.rawValue] })
        }
        return days.isEmpty ? items : items.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// 维基文件名（File:…）；不是维基的图返回空
    public static func commonsFile(of item: WallpaperItem) -> String? {
        guard item.source == .commons, item.id.hasPrefix("commons:") else { return nil }
        return "File:" + item.id.dropFirst("commons:".count)
    }

    /// “M104 ngc4594 sombrero galaxy hi-res.jpg” → “M104 ngc4594 sombrero galaxy hi-res”
    static func fileTitle(_ name: String) -> String {
        (name as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }

    // MARK: - 维基：作者、许可证、说明（第二步，慢一些，取到了再补上）

    /// 这些文件的作者、许可证、说明（说明按界面语言取），一次最多 50 个
    public static func commonsMetaURL(files: [String], language: String) -> URL {
        var c = URLComponents(string: "https://commons.wikimedia.org/w/api.php")!
        c.queryItems = [URLQueryItem(name: "action", value: "query"), URLQueryItem(name: "format", value: "json"),
                        URLQueryItem(name: "formatversion", value: "2"), URLQueryItem(name: "prop", value: "imageinfo"),
                        URLQueryItem(name: "iiprop", value: "extmetadata"),
                        URLQueryItem(name: "iiextmetadatafilter", value: "Artist|LicenseShortName|ImageDescription|ObjectName"),
                        URLQueryItem(name: "iiextmetadatalanguage", value: language),
                        URLQueryItem(name: "titles", value: files.prefix(50).joined(separator: "|"))]
        return c.url!
    }

    public struct CommonsMeta: Equatable, Sendable {
        public var title: String?
        public var credit: String
        public var license: String?
    }

    /// 文件名（File:…）→ 作者、许可证、标题（有说明用说明，没有用作品名；都没有就留空，用文件名）
    public static func parseCommonsMeta(_ data: Data) -> [String: CommonsMeta] {
        struct Response: Decodable {
            struct Query: Decodable {
                struct Page: Decodable {
                    struct Info: Decodable {
                        struct Meta: Decodable { let value: String? }
                        let extmetadata: [String: Meta]?
                    }
                    let title: String
                    let imageinfo: [Info]?
                }
                let pages: [Page]
            }
            let query: Query?
        }
        guard let pages = (try? JSONDecoder().decode(Response.self, from: data))?.query?.pages else { return [:] }
        var out: [String: CommonsMeta] = [:]
        for page in pages {
            guard let meta = page.imageinfo?.first?.extmetadata else { continue }
            func text(_ key: String) -> String { stripHTML(meta[key]?.value ?? "") }
            let description = text("ImageDescription"), name = text("ObjectName"), license = text("LicenseShortName")
            let title = description.isEmpty ? (name.isEmpty ? nil : name) : description
            out[page.title] = CommonsMeta(title: title.map { String($0.prefix(120)) }, credit: text("Artist"),
                                          license: license.isEmpty ? nil : license)
        }
        return out
    }

    // MARK: - 维基共享资源每日图片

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

    // MARK: - 二次元：Danbooru（只要全年龄）

    /// 尺寸条件：横图宽 ≥ 3840、高 ≥ 2160，竖图反过来（比例在本地再筛一遍）
    public static func danbooruSize(_ o: WallpaperOrientation) -> String {
        o == .landscape ? "width:>=3840 height:>=2160" : "width:>=2160 height:>=3840"
    }

    /// 某个分类（或搜的某个标签）的一页图。永远带 rating:g（全年龄）；tag 不为空时按这个标签搜，不再加分类条件
    public static func danbooruURL(topic: WallpaperTopic, tag: String = "", orientation: WallpaperOrientation,
                                   page: Int, limit: Int) -> URL? {
        let base: String
        if tag.isEmpty {
            guard let q = topic.danbooruQuery else { return nil }
            base = q
        } else {
            guard let t = danbooruSearchTag(tag) else { return nil }
            base = t
        }
        var c = URLComponents(string: "https://danbooru.donmai.us/posts.json")!
        c.queryItems = [URLQueryItem(name: "tags", value: "\(base) rating:g \(danbooruSize(orientation))"),
                        URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "page", value: String(page))]
        return c.url
    }

    /// 搜索框里的词 → 一个标签：只取第一个词，去掉 -、~、括号这些搜索语法，rating:、order: 这类条件不认（返回空）
    public static func danbooruSearchTag(_ s: String) -> String? {
        guard var word = s.lowercased().split(whereSeparator: \.isWhitespace).first.map(String.init) else { return nil }
        while let f = word.first, "-~(".contains(f) { word.removeFirst() }
        // 结尾多出来的右括号去掉，标签自己的括号留着（furina_(genshin_impact)）
        while word.hasSuffix(")"), word.filter({ $0 == ")" }).count > word.filter({ $0 == "(" }).count { word.removeLast() }
        if let colon = word.firstIndex(of: ":"), danbooruMetatags.contains(String(word[..<colon])) { return nil }
        return word.isEmpty ? nil : word
    }

    static let danbooruMetatags: Set<String> = [
        "rating", "order", "status", "limit", "age", "date", "score", "favcount", "width", "height", "ratio", "mpixels",
        "filesize", "filetype", "id", "md5", "user", "approver", "fav", "ordfav", "pool", "ordpool", "favgroup", "search",
        "source", "parent", "child", "is", "has", "tagcount", "gentags", "arttags", "chartags", "copytags", "metatags",
        "pixiv", "pixiv_id", "upvote", "downvote", "commenter", "noter", "random", "duration", "exif", "ai",
    ]

    /// 把输入（可以是中文、日文名）查成标签：Danbooru 的自动补全认各种别名，比如“初音未来” → hatsune_miku
    public static func danbooruAutocompleteURL(_ query: String) -> URL? {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace).joined(separator: "_")
        guard !q.isEmpty else { return nil }
        var c = URLComponents(string: "https://danbooru.donmai.us/autocomplete.json")!
        c.queryItems = [URLQueryItem(name: "search[query]", value: q), URLQueryItem(name: "search[type]", value: "tag_query"),
                        URLQueryItem(name: "limit", value: "5")]
        return c.url
    }

    /// 自动补全的第一个能用的标签
    public static func parseDanbooruAutocomplete(_ data: Data) -> String? {
        struct Entry: Decodable { let value: String? }
        guard let list = try? JSONDecoder().decode([Entry].self, from: data) else { return nil }
        return list.lazy.compactMap { $0.value.flatMap(danbooruSearchTag) }.first
    }

    /// 不当壁纸的（漫画、设定图、文字为主、梗图、黑白和草稿）和不适合放在桌面上的（办公室里别人也看得到），就算是全年龄也不要
    static let danbooruBlockedTags: Set<String> = [
        "comic", "4koma", "multiple_views", "character_sheet", "reference_sheet", "text_focus", "speech_bubble",
        "meme", "monochrome", "greyscale", "sketch", "lineart",
        "swimsuit", "bikini", "underwear", "panties", "lingerie", "cleavage", "nude", "bathing", "blood", "guro", "corpse",
        "large_breasts", "huge_breasts", "gigantic_breasts", "covered_nipples", "see-through", "see-through_clothes",
        "underboob", "sideboob", "pantyshot", "upskirt", "ass", "ass_focus", "breast_focus", "cameltoe", "skindentation",
        "groin", "bondage", "bdsm",
    ]

    /// 一页帖子 → 壁纸：只要全年龄（rating 是 g）、没删没封、JPEG / PNG 原图、至少 4K、朝向对的（orientation 为空就横竖都要）。
    /// posts 是这一页一共有几个帖子（不够一页说明到头了）。缩略图用 720 的那一档，原图用 file_url
    public static func parseDanbooru(_ data: Data, orientation: WallpaperOrientation?,
                                     topic: WallpaperTopic? = nil) -> (items: [WallpaperItem], posts: Int) {
        struct Post: Decodable {
            struct Asset: Decodable {
                struct Variant: Decodable { let type: String; let url: String }
                let variants: [Variant]?
            }
            let id: Int
            let rating: String?
            let image_width: Int?
            let image_height: Int?
            let file_ext: String?
            let file_url: String?
            let large_file_url: String?
            let preview_file_url: String?
            let tag_string_general: String?
            let tag_string_artist: String?
            let tag_string_copyright: String?
            let tag_string_character: String?
            let created_at: String?
            let is_deleted: Bool?
            let is_banned: Bool?
            let parent_id: Int?
            let pixiv_id: Int?
            let source: String?
            let media_asset: Asset?
        }
        // 某一个帖子的格式不对只跳过它
        struct Lossy: Decodable {
            let post: Post?
            init(from decoder: Decoder) { post = try? Post(from: decoder) }
        }
        guard let list = try? JSONDecoder().decode([Lossy].self, from: data) else { return ([], 0) }
        // 同一组图（父帖和子帖、同一个 pixiv 作品或同一条推文里的几张）常常是同一张图的几个版本，只留第一张
        var families = Set<String>()
        let items: [WallpaperItem] = list.compactMap(\.post).compactMap { p in
            guard p.rating == "g", p.is_deleted != true, p.is_banned != true,
                  // 原图只要 JPEG / PNG（设成桌面最稳；WebP、动图、视频不要）
                  ["jpg", "jpeg", "png"].contains(p.file_ext?.lowercased() ?? ""),
                  let file = p.file_url, file.hasPrefix("https://"),
                  Set((p.tag_string_general ?? "").split(separator: " ").map(String.init)).isDisjoint(with: danbooruBlockedTags),
                  let o = WallpaperOrientation.of(width: p.image_width ?? 0, height: p.image_height ?? 0),
                  orientation == nil || o == orientation else { return nil }
            let keys = ["post:\(p.parent_id ?? p.id)", p.pixiv_id.map { "pixiv:\($0)" }, p.source.flatMap(danbooruSourceKey)].compactMap { $0 }
            guard families.isDisjoint(with: keys) else { return nil }
            families.formUnion(keys)
            let variants = p.media_asset?.variants ?? []
            let thumb = variants.first { $0.type == "720x720" }?.url ?? p.large_file_url ?? p.preview_file_url
            return WallpaperItem(
                id: "danbooru:\(p.id)", source: .danbooru,
                title: danbooruTitle(characters: p.tag_string_character ?? "", copyrights: p.tag_string_copyright ?? "", id: p.id),
                credit: danbooruNames(p.tag_string_artist ?? "").joined(separator: ", "),
                thumbURL: thumb.flatMap(URL.init(string:)), fullURL: URL(string: file),
                pageURL: URL(string: "https://danbooru.donmai.us/posts/\(p.id)"),
                license: nil, date: p.created_at.flatMap(isoDate),
                width: p.image_width, height: p.image_height,
                topics: topic.flatMap { [.all, .popular, .daily].contains($0) ? nil : [$0.rawValue] })
        }
        return (items, list.count)
    }

    /// 标题：画的角色（最多两个，多的写 +N）· 作品；没有角色就写作品；原创的写“原创插画”
    static func danbooruTitle(characters: String, copyrights: String, id: Int) -> String {
        let chars = danbooruNames(characters)
        let works = danbooruNames(copyrights).filter { $0 != "original" }
        if !chars.isEmpty {
            var s = chars.prefix(2).joined(separator: ", ")
            if chars.count > 2 { s += " +\(chars.count - 2)" }
            if let w = works.first { s += " · " + w }
            return s
        }
        if !works.isEmpty { return works.prefix(2).joined(separator: ", ") }
        return copyrights.split(separator: " ").contains("original") ? L("原创插画") : "Danbooru #\(id)"
    }

    /// 出处地址 → 认同一组图用的键：去掉参数和推文里第几张图（/photo/2），twitter.com 和 x.com 算一个；不是网址的不算
    static func danbooruSourceKey(_ source: String) -> String? {
        guard source.hasPrefix("http"), var s = source.lowercased().components(separatedBy: CharacterSet(charactersIn: "?#")).first else { return nil }
        s = s.replacingOccurrences(of: "://twitter.com/", with: "://x.com/").replacingOccurrences(of: "://www.", with: "://")
        if let r = s.range(of: #"/photo/\d+/?$"#, options: .regularExpression) { s.removeSubrange(r) }
        while s.hasSuffix("/") { s.removeLast() }
        return "source:" + s
    }

    /// 标签 → 好读的名字：去掉后面括号里的说明（amane_kanata_(1st_costume) → amane kanata），下划线换空格，去重
    static func danbooruNames(_ tags: String) -> [String] {
        var seen = Set<String>()
        return tags.split(separator: " ").compactMap { tag -> String? in
            var t = String(tag)
            if t.hasSuffix(")"), let open = t.range(of: "_(", options: .backwards) { t = String(t[..<open.lowerBound]) }
            t = t.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && seen.insert(t).inserted ? t : nil
        }
    }

    static func isoDate(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: - 小工具

    /// UTC 的 yyyy-MM-dd（维基的每日图片按 UTC 日期换）
    public static func dayString(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "UTC")
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    static func date(_ s: String, format: String) -> Date? {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "UTC")
        df.dateFormat = format
        return df.date(from: s)
    }

    /// 去掉 HTML 标签、解开常见的转义、合并空白
    static func stripHTML(_ s: String) -> String {
        var out = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (k, v) in ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " ", "\u{200B}": ""] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 去掉地址后面的统计参数（维基的缩略图地址会带 utm_*）
    static func stripQuery(_ url: String) -> String {
        url.components(separatedBy: "?").first ?? url
    }

    /// …/thumb/a/ab/Name.jpg/640px-Name.jpg → …/960px-Name.jpg（不是缩略图地址就原样返回）
    static func resizedCommonsThumb(_ url: String, width: Int) -> String {
        let url = stripQuery(url)
        guard url.contains("/thumb/"), let slash = url.range(of: "/", options: .backwards),
              let px = url[slash.upperBound...].range(of: "px-") else { return url }
        return String(url[..<slash.upperBound]) + "\(width)" + String(url[px.lowerBound...])
    }
}
