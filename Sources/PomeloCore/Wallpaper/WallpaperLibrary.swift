import Foundation

/// 壁纸从哪来
public enum WallpaperSource: String, Codable, CaseIterable, Sendable {
    /// 必应每日一图（每天一张，最近 8 天）
    case bing
    /// 维基共享资源每日图片（自由许可，每张图的作者和许可证不同）
    case commons
    /// Unsplash 摄影作品（经 Lorem Picsum 提供，Unsplash 许可）
    case picsum
    /// 本机按形象主题画的（不联网）
    case theme
}

/// 一张壁纸：缩略图用来在网格里展示，原图在设为壁纸时才下载
public struct WallpaperItem: Codable, Identifiable, Hashable, Sendable {
    /// 带来源前缀，例如 bing:20261214、picsum:1015、commons:2026-12-14、theme:deepSea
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

    public init(id: String, source: WallpaperSource, title: String, credit: String, thumbURL: URL? = nil,
                fullURL: URL? = nil, pageURL: URL? = nil, license: String? = nil, date: Date? = nil) {
        self.id = id
        self.source = source
        self.title = title
        self.credit = credit
        self.thumbURL = thumbURL
        self.fullURL = fullURL
        self.pageURL = pageURL
        self.license = license
        self.date = date
    }

    /// 存成文件时用的名字（只留字母数字和 - _，最长 60 个字符）
    public var fileStem: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = id.unicodeScalars.map { allowed.contains($0) && $0.isASCII ? Character($0) : "-" }
        return String(String(cleaned).prefix(60))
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
