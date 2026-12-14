import AppKit
import ImageIO
import Observation
import PomeloCore

/// “壁纸”页：必应每日一图、Unsplash 摄影（Lorem Picsum）、维基共享资源每日图片、本机画的主题壁纸；
/// 一键设为桌面（所有显示器或指定显示器），收藏，定时自动换，换形象主题时跟着换主题壁纸。
/// 只在打开这一页或开了自动换时才联网；请求只带通用 User-Agent，不带个人信息。
@MainActor
@Observable
final class WallpaperModel {
    @ObservationIgnored unowned let app: AppModel

    enum Tab: String, CaseIterable, Identifiable {
        case bing, picsum, commons, theme, favorites, history
        var id: String { rawValue }

        var title: String {
            switch self {
            case .bing: return L("必应每日")
            case .picsum: return L("摄影")
            case .commons: return L("维基每日")
            case .theme: return L("主题壁纸")
            case .favorites: return L("收藏")
            case .history: return L("最近")
            }
        }

        var source: WallpaperSource? {
            switch self {
            case .bing: return .bing
            case .picsum: return .picsum
            case .commons: return .commons
            case .theme: return .theme
            case .favorites, .history: return nil
            }
        }
    }

    /// 自动换的频率
    enum AutoInterval: String, CaseIterable {
        case off, hourly, daily
        var seconds: TimeInterval? {
            switch self {
            case .off: return nil
            case .hourly: return 3600
            case .daily: return 86400
            }
        }
        var title: String {
            switch self {
            case .off: return L("不自动换")
            case .hourly: return L("每小时")
            case .daily: return L("每天")
            }
        }
    }

    /// 自动换从哪里挑
    enum AutoSource: String, CaseIterable {
        case bing, picsum, commons, theme, favorites
        var title: String {
            switch self {
            case .bing: return L("必应每日")
            case .picsum: return L("摄影")
            case .commons: return L("维基每日")
            case .theme: return L("主题壁纸")
            case .favorites: return L("收藏")
            }
        }
    }

    var tab: Tab = .bing
    private(set) var feeds: [WallpaperSource: [WallpaperItem]] = [:]
    private(set) var loading: Set<WallpaperSource> = []
    private(set) var feedErrors: [WallpaperSource: String] = [:]
    private(set) var library = WallpaperLibrary()
    /// 正在下载 / 设置的那张
    private(set) var applyingID: String?
    var message: String?
    /// 现在桌面上的壁纸（主显示器）：文件、缩略图，以及是不是我们设的哪一张
    private(set) var currentFile: URL?
    private(set) var currentPreview: NSImage?
    private(set) var currentItem: WallpaperItem?
    /// 设到哪块屏幕：all 或 NSScreen 的编号
    var screenID = "all"

    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var picsumPage = 0
    @ObservationIgnored private var picsumDone = false
    @ObservationIgnored private var commonsDays = 0
    @ObservationIgnored private var themeVariants: [ThemeWallpaper: Int] = [:]
    @ObservationIgnored private var autoTimer: Timer?
    @ObservationIgnored private var spaceObserver: NSObjectProtocol?
    /// 调试截图用：不读本机现在的壁纸（可能是私人照片），换成一张主题壁纸占位
    @ObservationIgnored var hideDesktop = false

    init(app: AppModel) { self.app = app }

    // MARK: - 打开页面

    func appear() {
        if !loaded {
            loaded = true
            library = WallpaperLibrary.load()
            feeds[.theme] = themeItems()
        }
        refreshCurrent()
        load(tab)
    }

    func select(_ t: Tab) {
        tab = t
        load(t)
    }

    /// 某个标签页要显示的壁纸
    func items(for t: Tab) -> [WallpaperItem] {
        switch t {
        case .favorites: return library.favorites
        case .history: return library.history
        default: return t.source.flatMap { feeds[$0] } ?? []
        }
    }

    func canLoadMore(_ t: Tab) -> Bool {
        switch t {
        case .picsum: return !picsumDone
        case .commons: return commonsDays < 360
        default: return false
        }
    }

    /// 拉某个图源的列表（已经有了就不重复拉；more = 再往后加载一页）
    func load(_ t: Tab, more: Bool = false) {
        guard let source = t.source, source != .theme, !loading.contains(source) else { return }
        if !more, feeds[source]?.isEmpty == false { return }
        loading.insert(source)
        feedErrors[source] = nil
        Task {
            defer { loading.remove(source) }
            do {
                let fetched = try await fetch(source)
                let existing = more ? (feeds[source] ?? []) : []
                let ids = Set(existing.map(\.id))
                feeds[source] = existing + fetched.filter { !ids.contains($0.id) }
                if feeds[source]?.isEmpty != false { feedErrors[source] = L("没有拿到图片，稍后再试") }
            } catch {
                feedErrors[source] = L("加载失败：\(error.localizedDescription)")
            }
        }
    }

    private func fetch(_ source: WallpaperSource) async throws -> [WallpaperItem] {
        switch source {
        case .bing:
            let market = WallpaperFeeds.bingMarket(english: L10n.isEnglish)
            async let recent = Self.data(WallpaperFeeds.bingURL(idx: 0, count: 8, market: market))
            async let older = Self.data(WallpaperFeeds.bingURL(idx: 7, count: 8, market: market))
            var seen = Set<String>()
            let all = WallpaperFeeds.parseBing(try await recent) + WallpaperFeeds.parseBing((try? await older) ?? Data())
            return all.filter { seen.insert($0.id).inserted }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        case .picsum:
            // 一页 60 张，滤掉竖图、小图后大概剩一半；空页说明到头了
            var out: [WallpaperItem] = []
            while out.count < 12, !picsumDone {
                picsumPage += 1
                let data = try await Self.data(WallpaperFeeds.picsumListURL(page: picsumPage))
                if (try? JSONSerialization.jsonObject(with: data) as? [Any])?.isEmpty != false { picsumDone = true }
                out += WallpaperFeeds.parsePicsum(data)
            }
            return out
        case .commons:
            // 每次往前取 30 天：先问每天的图是哪个文件，再一次取这些文件的信息（两个小请求）
            let start = commonsDays
            commonsDays += 30
            let now = Date()
            let dates = (start..<commonsDays).map { now.addingTimeInterval(-Double($0) * 86400) }
            let potd = WallpaperFeeds.parseCommonsPotd(try await Self.data(WallpaperFeeds.commonsPotdURL(dates: dates)))
            guard !potd.isEmpty else { return [] }
            let days = Dictionary(potd.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
            let info = try await Self.data(WallpaperFeeds.commonsInfoURL(files: Array(days.keys), language: L10n.isEnglish ? "en" : "zh"))
            return WallpaperFeeds.parseCommonsInfo(info, days: days)
        case .theme:
            return themeItems()
        }
    }

    // MARK: - 主题壁纸

    private func themeItem(_ kind: ThemeWallpaper, variant: Int = 0) -> WallpaperItem {
        WallpaperItem(id: "theme:\(kind.rawValue)-\(variant)", source: .theme, title: kind.title,
                      credit: kind.skin.appName, license: nil)
    }

    private func themeItems() -> [WallpaperItem] {
        ThemeWallpaper.allCases.map { themeItem($0, variant: themeVariants[$0] ?? 0) }
    }

    static func themeKind(of item: WallpaperItem) -> (ThemeWallpaper, Int)? {
        guard item.source == .theme else { return nil }
        let raw = item.id.dropFirst("theme:".count)
        let parts = raw.split(separator: "-")
        guard let kind = parts.first.flatMap({ ThemeWallpaper(rawValue: String($0)) }) else { return nil }
        return (kind, parts.count > 1 ? Int(parts[1]) ?? 0 : 0)
    }

    /// 主题壁纸换一组气泡的位置
    func reshuffleTheme(_ item: WallpaperItem) {
        guard let (kind, v) = Self.themeKind(of: item) else { return }
        themeVariants[kind] = v + 1
        feeds[.theme] = themeItems()
    }

    // MARK: - 设为壁纸

    var screens: [NSScreen] { NSScreen.screens }

    private var targetScreens: [NSScreen] {
        if screenID != "all", let s = screens.first(where: { Self.screenKey($0) == screenID }) { return [s] }
        return screens
    }

    static func screenKey(_ s: NSScreen) -> String {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { "\($0)" } ?? s.localizedName
    }

    func apply(_ item: WallpaperItem) {
        guard applyingID == nil else { return }
        applyingID = item.id
        message = nil
        Task {
            defer { applyingID = nil }
            do {
                let file = try await localFile(for: item)
                try setDesktop(file, on: targetScreens)
                library.recordApplied(item)
                library.save()
                library.prune(keeping: inUseFiles())
                refreshCurrent()
            } catch {
                message = L("没能设为壁纸：\(error.localizedDescription)")
            }
        }
    }

    /// 原图下载到 Wallpapers 目录（已经下过就直接用）；主题壁纸按最大那块屏幕的分辨率现画
    private func localFile(for item: WallpaperItem) async throws -> URL {
        let dir = WallpaperLibrary.directory
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let existing = WallpaperLibrary.existingFile(for: item, in: dir) { return URL(fileURLWithPath: existing) }
        let dest = URL(fileURLWithPath: Paths.join(dir, WallpaperLibrary.fileName(for: item)))
        if let (kind, variant) = Self.themeKind(of: item) {
            let px = screens.map { CGSize(width: $0.frame.width * $0.backingScaleFactor, height: $0.frame.height * $0.backingScaleFactor) }
                .max { $0.width * $0.height < $1.width * $1.height } ?? CGSize(width: 2880, height: 1800)
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let cg = kind.render(pixelSize: px, variant: variant) else { return nil }
                return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.92])
            }.value
            guard let data else { throw WallpaperError.render }
            try data.write(to: dest, options: .atomic)
            return dest
        }
        guard let url = item.fullURL else { throw WallpaperError.noImage }
        var candidates = [url]
        // 必应个别日子没有 UHD 原图，退回 1920×1080
        if item.source == .bing, url.absoluteString.hasSuffix("_UHD.jpg"),
           let fallback = URL(string: url.absoluteString.replacingOccurrences(of: "_UHD.jpg", with: "_1920x1080.jpg")) {
            candidates.append(fallback)
        }
        for candidate in candidates {
            let (tmp, response) = try await Self.session.download(from: candidate)
            let http = response as? HTTPURLResponse
            guard http?.statusCode == 200, (http?.mimeType ?? "").hasPrefix("image/"),
                  CGImageSourceCreateWithURL(tmp as CFURL, nil).flatMap({ CGImageSourceGetCount($0) > 0 ? $0 : nil }) != nil else {
                try? FileManager.default.removeItem(at: tmp)
                continue
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        }
        throw WallpaperError.download
    }

    private func setDesktop(_ file: URL, on targets: [NSScreen]) throws {
        var last = UserDefaults.standard.dictionary(forKey: "wallpaperLastFiles") as? [String: String] ?? [:]
        for screen in targets {
            // 刘海屏：开着“隐藏刘海”就换成顶部带黑边的那份
            let url = app.prefs.wallpaperHideNotch && screen.safeAreaInsets.top > 0 ? (notchVariant(of: file, for: screen) ?? file) : file
            var options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
            options[.imageScaling] = NSImageScaling.scaleProportionallyUpOrDown.rawValue
            options[.allowClipping] = true
            try NSWorkspace.shared.setDesktopImageURL(url, for: screen, options: options)
            last[Self.screenKey(screen)] = url.path
        }
        UserDefaults.standard.set(last, forKey: "wallpaperLastFiles")
    }

    /// 刘海屏用的一份：按屏幕分辨率铺满，顶部菜单栏那一条涂黑，刘海就“消失”在黑边里
    private func notchVariant(of file: URL, for screen: NSScreen) -> URL? {
        let scale = screen.backingScaleFactor
        let w = Int(screen.frame.width * scale), h = Int(screen.frame.height * scale)
        let bar = Int((screen.safeAreaInsets.top * scale).rounded(.up))
        let stem = (file.lastPathComponent as NSString).deletingPathExtension
        let base = stem.split(separator: "-").dropLast().joined(separator: "-")   // 去掉时间戳
        let dest = URL(fileURLWithPath: Paths.join(WallpaperLibrary.directory, "\(base)-notch\(w)x\(h)-\(Int(Date().timeIntervalSince1970)).jpg"))
        guard w > 0, h > 0, bar > 0,
              let src = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        // 等比铺满（多出来的裁掉），和系统“填充屏幕”一样
        let s = max(CGFloat(w) / CGFloat(image.width), CGFloat(h) / CGFloat(image.height))
        let dw = CGFloat(image.width) * s, dh = CGFloat(image.height) * s
        ctx.draw(image, in: CGRect(x: (CGFloat(w) - dw) / 2, y: (CGFloat(h) - dh) / 2, width: dw, height: dh))
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: h - bar, width: w, height: bar))
        guard let out = ctx.makeImage(),
              let data = NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.92]),
              (try? data.write(to: dest, options: .atomic)) != nil else { return nil }
        return dest
    }

    /// 系统只给当前这个桌面（空间）换壁纸。切到别的桌面时，那里如果还是我们以前设的壁纸，就同步成最新的；
    /// 你在某个桌面单独设的别的壁纸（不在我们的文件夹里）不会动
    private func syncSpace() {
        let last = UserDefaults.standard.dictionary(forKey: "wallpaperLastFiles") as? [String: String] ?? [:]
        let dir = WallpaperLibrary.directory + "/"
        for screen in screens {
            guard let want = last[Self.screenKey(screen)], FileManager.default.fileExists(atPath: want),
                  let cur = NSWorkspace.shared.desktopImageURL(for: screen)?.path,
                  cur != want, cur.hasPrefix(dir) else { continue }
            let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
            try? NSWorkspace.shared.setDesktopImageURL(URL(fileURLWithPath: want), for: screen, options: options)
        }
        refreshCurrent()
    }

    /// 各块屏幕现在用着的壁纸文件（清理旧文件时不能删）
    private func inUseFiles() -> Set<String> {
        Set(screens.compactMap { NSWorkspace.shared.desktopImageURL(for: $0)?.path })
    }

    /// 读主显示器现在的壁纸，看是不是我们设的哪一张
    func refreshCurrent() {
        if hideDesktop {
            let item = themeItem(.deepSea)
            currentItem = item
            Task { currentPreview = await Self.thumbnail(for: item) }
            return
        }
        guard let screen = NSScreen.main ?? screens.first,
              let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return }
        let changed = url != currentFile
        currentFile = url
        if !loaded { library = WallpaperLibrary.load() }
        let name = url.lastPathComponent
        currentItem = (library.history + library.favorites + feeds.values.flatMap { $0 })
            .first { name.hasPrefix($0.fileStem + "-") }
        if changed || currentPreview == nil {
            Task {
                currentPreview = await Self.downsampled(url, maxPixel: 1200)
            }
        }
    }

    // MARK: - 收藏、保存

    func isFavorite(_ item: WallpaperItem) -> Bool { library.isFavorite(item) }

    func toggleFavorite(_ item: WallpaperItem) {
        library.toggleFavorite(item)
        library.save()
    }

    /// 把现在这张壁纸拷到“图片”里的 Dafeiyu 文件夹（不会覆盖已有文件）
    func saveCurrentToPictures() {
        guard let src = currentFile else { return }
        let dir = Paths.join(Paths.home, "Pictures/Dafeiyu")
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            var dest = Paths.join(dir, src.lastPathComponent)
            var n = 2
            while FileManager.default.fileExists(atPath: dest) {
                dest = Paths.join(dir, "\((src.lastPathComponent as NSString).deletingPathExtension) \(n).\(src.pathExtension)")
                n += 1
            }
            try FileManager.default.copyItem(atPath: src.path, toPath: dest)
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dest)])
        } catch {
            message = L("保存失败：\(error.localizedDescription)")
        }
    }

    func revealCurrent() {
        guard let f = currentFile else { return }
        NSWorkspace.shared.activateFileViewerSelecting([f])
    }

    // MARK: - 换一张、自动换

    /// 从自动换的来源里挑一张不是现在这张的，设上
    func next(from source: AutoSource? = nil) {
        let src = source ?? AutoSource(rawValue: app.prefs.wallpaperAutoSource) ?? .bing
        Task {
            if !loaded { appear() }
            let pool: [WallpaperItem]
            switch src {
            case .favorites: pool = library.favorites
            case .theme:
                let kind = ThemeWallpaper.matching(skin: app.prefs.themeSkin, dark: effectiveDark)
                themeVariants[kind, default: 0] += 1
                feeds[.theme] = themeItems()
                pool = [themeItem(kind, variant: themeVariants[kind] ?? 0)]
            case .bing, .picsum, .commons:
                let ws = WallpaperSource(rawValue: src.rawValue)!
                if feeds[ws]?.isEmpty != false { feeds[ws] = (try? await fetch(ws)) ?? [] }
                pool = feeds[ws] ?? []
            }
            guard !pool.isEmpty else {
                message = src == .favorites ? L("收藏里还没有壁纸") : L("没有拿到图片，稍后再试")
                return
            }
            let pick: WallpaperItem
            switch src {
            case .favorites:
                // 收藏按顺序轮着换
                let i = pool.firstIndex { $0.id == currentItem?.id }.map { ($0 + 1) % pool.count } ?? 0
                pick = pool[i]
            case .bing where AutoInterval(rawValue: app.prefs.wallpaperAuto) == .daily:
                // 每天换必应：就用今天的那张
                pick = pool[0]
            default:
                let recent = Set(library.history.prefix(8).map(\.id))
                pick = pool.filter { !recent.contains($0.id) }.randomElement() ?? pool.randomElement()!
            }
            if pick.id == currentItem?.id, src != .theme { return }
            apply(pick)
        }
    }

    /// App 启动时调用：监听切换桌面（同步壁纸），开始自动换的定时检查
    func start() {
        if spaceObserver == nil {
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncSpace() }
            }
        }
        startAuto()
    }

    /// 开始定时检查（10 分钟看一次是否到点）；改了频率后也调一次
    func startAuto() {
        autoTimer?.invalidate()
        autoTimer = nil
        guard AutoInterval(rawValue: app.prefs.wallpaperAuto)?.seconds != nil else { return }
        let t = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoIfDue() }
        }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        autoTimer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.autoIfDue() }
    }

    private func autoIfDue() {
        guard let interval = AutoInterval(rawValue: app.prefs.wallpaperAuto)?.seconds else { return }
        let d = UserDefaults.standard
        let last = d.double(forKey: "wallpaperLastAuto")
        guard Date().timeIntervalSince1970 - last >= interval - 60 else { return }
        // 省电模式下不下载大图（主题壁纸本机画，照常换）
        let source = AutoSource(rawValue: app.prefs.wallpaperAutoSource) ?? .bing
        if ProcessInfo.processInfo.isLowPowerModeEnabled, source != .theme, source != .favorites { return }
        d.set(Date().timeIntervalSince1970, forKey: "wallpaperLastAuto")
        next(from: source)
    }

    /// 换形象主题或深浅外观后：开着“跟着形象主题换”就换上对应的主题壁纸
    func themeChanged() {
        guard app.prefs.wallpaperFollowSkin else { return }
        let kind = ThemeWallpaper.matching(skin: app.prefs.themeSkin, dark: effectiveDark)
        apply(themeItem(kind, variant: themeVariants[kind] ?? 0))
    }

    /// 当前实际是深色还是浅色（跟随系统时看系统）
    var effectiveDark: Bool {
        switch app.prefs.appearanceMode.colorScheme {
        case .some(.dark): return true
        case .some(.light): return false
        default: return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    // MARK: - 网络、缩略图

    static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        // 只带通用的客户端名，不带个人信息
        cfg.httpAdditionalHeaders = ["User-Agent": "Dafeiyu/\(version) (macOS; wallpaper)"]
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 180
        // 缩略图和列表缓存在 ~/Library/Caches/Dafeiyu/Wallpapers（缓存，可以随时清）
        cfg.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 200 << 20,
                                directory: URL(fileURLWithPath: Brand.cache("Wallpapers")))
        return URLSession(configuration: cfg)
    }()

    nonisolated static func data(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WallpaperError.http }
        return data
    }

    @ObservationIgnored private static let thumbs = NSCache<NSString, NSImage>()

    /// 网格里的缩略图：网络图走缓存；主题壁纸按 640×400 现画
    static func thumbnail(for item: WallpaperItem) async -> NSImage? {
        if let hit = thumbs.object(forKey: item.id as NSString) { return hit }
        var image: NSImage?
        if let (kind, variant) = themeKind(of: item) {
            image = await Task.detached(priority: .userInitiated) {
                kind.render(pixelSize: CGSize(width: 960, height: 600), variant: variant).map { NSImage(cgImage: $0, size: NSSize(width: 480, height: 300)) }
            }.value
        } else if let url = item.thumbURL, let data = try? await data(url) {
            image = NSImage(data: data)
        }
        if let image { thumbs.setObject(image, forKey: item.id as NSString) }
        return image
    }

    /// 大图缩小了再显示（5K 原图直接放进界面会占很多内存）
    nonisolated static func downsampled(_ url: URL, maxPixel: Int) async -> NSImage? {
        await Task.detached(priority: .utility) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                  ] as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }.value
    }
}

enum WallpaperError: LocalizedError {
    case http, download, noImage, render
    var errorDescription: String? {
        switch self {
        case .http: return L("服务器没有正常返回")
        case .download: return L("原图下载失败")
        case .noImage: return L("这张没有原图地址")
        case .render: return L("主题壁纸生成失败")
        }
    }
}
