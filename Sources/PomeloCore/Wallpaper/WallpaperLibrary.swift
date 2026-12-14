import Foundation

/// 壁纸从哪来
public enum WallpaperSource: String, Codable, CaseIterable, Sendable {
    /// 必应每日一图（最近两周来自必应，更早的来自 GitHub 上每天记下来的历史列表）
    case bing
    /// 维基共享资源的精选图片（Featured pictures）和每日图片（自由许可，每张图的作者和许可证不同）
    case commons
    /// 二次元插画：Danbooru 上全年龄（rating:g）的图，版权归各画师
    case danbooru
    /// 本机按形象主题画的（不联网）
    case theme
}

/// 横屏还是竖屏
public enum WallpaperOrientation: String, Codable, CaseIterable, Sendable {
    case landscape, portrait

    /// 至少 4K：横图宽 ≥ 3840、高 ≥ 2160，竖图宽 ≥ 2160、高 ≥ 3840；
    /// 比例也要像屏幕（横图 1.2–2.4，竖图反过来），不要全景长条和接近正方形的图
    public static func of(width: Int, height: Int) -> WallpaperOrientation? {
        guard width > 0, height > 0 else { return nil }
        let ratio = Double(width) / Double(height)
        if width >= 3840, height >= 2160, (1.2...2.4).contains(ratio) { return .landscape }
        if width >= 2160, height >= 3840, (1 / 2.4...1 / 1.2).contains(ratio) { return .portrait }
        return nil
    }
}

/// 一张壁纸：缩略图用来在网格里展示，原图在设为壁纸时才下载
public struct WallpaperItem: Codable, Identifiable, Hashable, Sendable {
    /// 带来源前缀，例如 bing:FourGait、commons:Name.jpg、theme:deepSea-0
    public var id: String
    public var source: WallpaperSource
    public var title: String
    /// 作者 / 版权说明
    public var credit: String
    public var thumbURL: URL?
    /// 原图（主题壁纸为空，本机画）
    public var fullURL: URL?
    /// 出处页面（署名链接）
    public var pageURL: URL?
    /// 许可证名称（维基共享资源每张图不同）
    public var license: String?
    public var date: Date?
    /// 原图尺寸（像素）；判断横竖屏用
    public var width: Int?
    public var height: Int?
    /// 分类（WallpaperTopic 的 rawValue）：必应按标题里的词归类，维基按精选图片的分类
    public var topics: [String]?

    public init(id: String, source: WallpaperSource, title: String, credit: String, thumbURL: URL? = nil,
                fullURL: URL? = nil, pageURL: URL? = nil, license: String? = nil, date: Date? = nil,
                width: Int? = nil, height: Int? = nil, topics: [String]? = nil) {
        self.id = id
        self.source = source
        self.title = title
        self.credit = credit
        self.thumbURL = thumbURL
        self.fullURL = fullURL
        self.pageURL = pageURL
        self.license = license
        self.date = date
        self.width = width
        self.height = height
        self.topics = topics
    }

    /// 竖图（高比宽大）；不知道尺寸的按横图算
    public var orientation: WallpaperOrientation {
        (height ?? 0) > (width ?? 0) ? .portrait : .landscape
    }

    public func has(_ topic: WallpaperTopic) -> Bool { topic == .all || topics?.contains(topic.rawValue) == true }

    /// 存成文件时用的名字：只留 ASCII 字母数字和 - _。
    /// id 里只有冒号要换（比如 bing:FourGait）就原样用；有别的字符要换掉、或者太长时，后面接上 id 的哈希，
    /// 免得两张不同的图（比如名字全是中文的）落到同一个文件名上
    public var fileStem: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = String(id.unicodeScalars.map { allowed.contains($0) && $0.isASCII ? Character($0) : "-" })
        let onlyColons = id.unicodeScalars.allSatisfy { ($0.isASCII && allowed.contains($0)) || $0 == ":" }
        if onlyColons, cleaned.count <= 60 { return cleaned }
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3 }
        return String(cleaned.prefix(48)) + "-" + String(format: "%08x", UInt32(truncatingIfNeeded: h))
    }
}

/// 收藏、设过的壁纸记录，以及下载下来的壁纸文件。
/// 文件放在 ~/Library/Application Support/Dafeiyu/Wallpapers/（不放缓存目录：正在用的壁纸文件被清理掉，重启后桌面会变回默认）。
public struct WallpaperLibrary: Codable, Sendable {
    public var favorites: [WallpaperItem] = []
    /// 最近设过的壁纸，新的在前
    public var history: [WallpaperItem] = []

    public static let historyLimit = 60
    /// 不在收藏里的壁纸文件最多留几张（正在用的那张永远留着）
    public static let fileLimit = 24

    public init() {}

    /// 读不出来的单张（比如以前版本的图源已经去掉了）跳过，不连累整个收藏
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        favorites = ((try? c.decode([Lossy].self, forKey: .favorites)) ?? []).compactMap(\.item)
        history = ((try? c.decode([Lossy].self, forKey: .history)) ?? []).compactMap(\.item)
    }

    private enum CodingKeys: String, CodingKey { case favorites, history }

    private struct Lossy: Decodable {
        let item: WallpaperItem?
        init(from decoder: Decoder) { item = try? WallpaperItem(from: decoder) }
    }

    public func isFavorite(_ item: WallpaperItem) -> Bool { favorites.contains { $0.id == item.id } }

    public mutating func toggleFavorite(_ item: WallpaperItem) {
        if let i = favorites.firstIndex(where: { $0.id == item.id }) {
            favorites.remove(at: i)
        } else {
            favorites.insert(item, at: 0)
        }
    }

    public mutating func recordApplied(_ item: WallpaperItem) {
        history.removeAll { $0.id == item.id }
        history.insert(item, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
    }

    // MARK: 文件

    public static var directory: String { Brand.support("Wallpapers") }
    public static var libraryPath: String { Brand.support("Wallpapers/library.json") }

    public static func load(from path: String = libraryPath) -> WallpaperLibrary {
        guard let data = FileManager.default.contents(atPath: path),
              let lib = try? JSONDecoder().decode(WallpaperLibrary.self, from: data) else { return WallpaperLibrary() }
        return lib
    }

    public func save(to path: String = WallpaperLibrary.libraryPath) {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(self) { try? data.write(to: url, options: .atomic) }
    }

    /// 设为壁纸用的文件名：每次都带时间戳。系统看到同一个路径不会刷新桌面，所以不能覆盖原来的文件
    public static func fileName(for item: WallpaperItem, ext: String = "jpg", now: Date = Date()) -> String {
        "\(item.fileStem)-\(Int(now.timeIntervalSince1970)).\(ext)"
    }

    /// 某张壁纸已经下载过的文件（取最新的一份）
    public static func existingFile(for item: WallpaperItem, in dir: String = directory) -> String? {
        let prefix = item.fileStem + "-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { $0.hasPrefix(prefix) && !$0.hasSuffix(".json") }
            .compactMap { name -> (String, Int)? in
                let stamp = name.dropFirst(prefix.count).split(separator: ".").first.flatMap { Int($0) }
                return stamp.map { (name, $0) }
            }
            .max { $0.1 < $1.1 }
            .map { Paths.join(dir, $0.0) }
    }

    /// 清掉多余的壁纸文件：正在用的和收藏的不删，其余按时间只留最新的 fileLimit 张。返回删掉的路径
    @discardableResult
    public func prune(in dir: String = directory, keeping inUse: Set<String>) -> [String] {
        let fm = FileManager.default
        let favStems = Set(favorites.map { $0.fileStem + "-" })
        let names = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasSuffix(".json") && !$0.hasPrefix(".") }
        let candidates = names
            .map { Paths.join(dir, $0) }
            .filter { path in
                !inUse.contains(path) && !favStems.contains { Paths.name(path).hasPrefix($0) }
            }
            .sorted { modified($0) > modified($1) }
        guard candidates.count > Self.fileLimit else { return [] }
        let doomed = Array(candidates.dropFirst(Self.fileLimit))
        for path in doomed { try? fm.removeItem(atPath: path) }
        return doomed
    }

    private func modified(_ path: String) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date) ?? .distantPast
    }
}
