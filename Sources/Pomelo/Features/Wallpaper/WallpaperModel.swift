import AppKit
import ImageIO
import Observation
import PomeloCore

/// “壁纸”页：必应每日一图（最近两周 + 更早的历史，约两千张 4K）、维基共享资源精选图片（按分类搜）和每日图片、
/// Danbooru 上全年龄的二次元插画、本机画的主题壁纸。只要至少 4K 的图，分横屏 / 竖屏；一键设为桌面（所有显示器或指定显示器），
/// 收藏，定时自动换，换形象主题时跟着换主题壁纸。只在打开这一页或开了自动换时才联网；请求只带通用 User-Agent，不带个人信息。
@MainActor
@Observable
final class WallpaperModel {
    @ObservationIgnored unowned let app: AppModel

    enum Tab: String, CaseIterable, Identifiable {
        case anime, bing, commons, theme, favorites, history
        var id: String { rawValue }

        var title: String {
            switch self {
            case .bing: return L("必应")
            case .commons: return L("维基精选")
            case .anime: return L("二次元")
            case .theme: return L("主题壁纸")
            case .favorites: return L("收藏")
            case .history: return L("最近")
            }
        }

        /// 这一页能选的分类（没有分类的页面为空）
        var topics: [WallpaperTopic] {
            switch self {
            case .bing: return WallpaperTopic.bingTopics
            case .commons: return WallpaperTopic.commonsTopics
            case .anime: return WallpaperTopic.animeTopics
            default: return []
            }
        }

        /// 在这一页点“换一张”时从哪里挑（“最近”页没有对应的来源）
        var autoSource: AutoSource? {
            switch self {
            case .anime: return .anime
            case .bing: return .bing
            case .commons: return .commons
            case .theme: return .theme
            case .favorites: return .favorites
            case .history: return nil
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

    /// 自动换从哪里挑（必应、维基、二次元按页面上选的分类挑）
    enum AutoSource: String, CaseIterable {
        case anime, bing, commons, theme, favorites
        var title: String {
            switch self {
            case .bing: return L("必应")
            case .commons: return L("维基精选")
            case .anime: return L("二次元")
            case .theme: return L("主题壁纸")
            case .favorites: return L("收藏")
            }
        }
    }

    /// 维基 / 二次元某个分类（或搜的某个标签）、某个朝向的一组图
    struct FeedKey: Hashable {
        var topic: WallpaperTopic
        var orientation: WallpaperOrientation
        var tag = ""
    }

    /// 默认先看二次元
    var tab: Tab = .anime
    /// 分类：二次元、必应和维基共用（某一页没有这个分类时按“全部”算）。默认“热门”：二次元先看最近最受欢迎的，必应和维基没有这个分类，就是“全部”
    private(set) var topic: WallpaperTopic = .popular
    private(set) var orientation: WallpaperOrientation = .landscape
    /// 必应页的搜索词（只在本地筛标题）
    var bingQuery = ""

    private(set) var bingItems: [WallpaperItem] = []
    private(set) var bingLoading = false
    private(set) var bingError: String?
    /// 必应一次显示多少张（“加载更多”往后加）
    private(set) var bingVisible = WallpaperModel.bingPage

    private(set) var commonsFeeds: [FeedKey: [WallpaperItem]] = [:]
    private(set) var commonsLoading: Set<FeedKey> = []
    private(set) var commonsErrors: [FeedKey: String] = [:]
    private(set) var commonsExhausted: Set<FeedKey> = []
    /// 维基每日图片（横竖都在里面，显示时按朝向筛）
    private(set) var potd: [WallpaperItem] = []
    private(set) var potdLoading = false
    private(set) var potdError: String?

    /// 二次元页搜索框里的字（可以是中文名，查成 Danbooru 的标签再搜）
    var animeQuery = ""
    /// 正在搜的标签（空 = 没在搜，按分类看）
    private(set) var animeTag = ""
    private(set) var animeResolving = false
    private(set) var animeFeeds: [FeedKey: [WallpaperItem]] = [:]
    private(set) var animeLoading: Set<FeedKey> = []
    private(set) var animeErrors: [FeedKey: String] = [:]
    private(set) var animeExhausted: Set<FeedKey> = []

    private(set) var library = WallpaperLibrary()
    /// 正在下载 / 设置的那张
    private(set) var applyingID: String?
    /// 正在下载、保存到“图片”的那张
    private(set) var savingID: String?
    /// 页面上那一句提示（钉在滚动区域上方，见 WallpaperView）。没设上、没存下来、没拿到图都是“失败”的样子
    var message: String?
    /// 提示只是普通说明（不是没成）时，记下是哪一句
    @ObservationIgnored private var plainMessage: String?
    var messageKind: NoticeKind { message != nil && message == plainMessage ? .info : .failure }
    /// 最近一次没设上 / 没存下来的是哪一张：除了页面上的提示，那张卡片上也标出来
    private(set) var failedItem: ItemFailure?

    struct ItemFailure {
        let id: String
        /// 卡片上的短标签：“没设上”“没存下来”
        let badge: String
        /// 提示里的整句（卡片标签的悬停说明、读屏念的也是它）
        let message: String
    }

    /// 这一张刚才是不是没设上 / 没存下来。页面上的提示还是那一句时才算：提示关了、换了，或者又试了一次，就不再标
    func failure(for item: WallpaperItem) -> ItemFailure? {
        guard let f = failedItem, f.id == item.id, f.message == message else { return nil }
        return f
    }

    private func fail(_ item: WallpaperItem, badge: String, message text: String) {
        failedItem = ItemFailure(id: item.id, badge: badge, message: text)
        message = text
    }

    #if DEBUG
    /// 调试截图用：假装这一张的原图没下载下来
    func debugFail(_ item: WallpaperItem) {
        fail(item, badge: L("没设上"), message: L("没能设为壁纸：\(WallpaperError.download.localizedDescription)"))
    }
    #endif
    /// 现在桌面上的壁纸（主显示器）：文件、缩略图，以及是不是我们设的哪一张
    private(set) var currentFile: URL?
    private(set) var currentPreview: NSImage?
    private(set) var currentItem: WallpaperItem?
    /// 设到哪块屏幕：all 或 NSScreen 的编号
    private(set) var screenID = "all"

    static let bingPage = 60
    /// 页面打开过（或者换过一张）没有：第一次时按要设的屏幕定横竖
    @ObservationIgnored private var loaded = false
    /// 收藏和记录的文件在、却读不出来（已经被改名留底）：这次运行里不清理旧壁纸文件
    @ObservationIgnored private var libraryUnreadable = false
    @ObservationIgnored private var commonsOffsets: [FeedKey: Int] = [:]
    @ObservationIgnored private var animePages: [FeedKey: Int] = [:]
    @ObservationIgnored private var potdDays = 0
    @ObservationIgnored private var themeVariants: [ThemeWallpaper: Int] = [:]
    @ObservationIgnored private var autoTimer: Timer?
    @ObservationIgnored private var spaceObserver: NSObjectProtocol?
    /// 调试截图用：不读本机现在的壁纸（可能是私人照片），换成一张主题壁纸占位
    @ObservationIgnored var hideDesktop = false

    init(app: AppModel) {
        self.app = app
        // 收藏和记录一创建就读进来，而且只读这一次。以前是打开页面、“换一张”时才读：
        // 没打开过页面就换了形象主题（开着“跟着形象主题换”），会拿空的收藏去记录、保存，
        // 磁盘上的收藏和记录被盖掉，收藏的图还会被当成没人要的旧文件清理掉
        let path = WallpaperLibrary.libraryPath
        let fm = FileManager.default
        let size = ((try? fm.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.intValue
        library = WallpaperLibrary.load()
        // 文件里明明有东西，读出来却是空的：整个解不开（读取时已经改名留底），或者里面每一张都不认识
        // （比如被更新的版本写成了新格式）。这时拿空的收藏去清理旧文件，会把收藏过的图一起删掉，
        // 再一保存连记录也没了：所以先把原文件留一份，这次运行里不清理旧文件，并在页面上说一声
        let lostContent = (size ?? 0) > 64 && library.favorites.isEmpty && library.history.isEmpty
        if lostContent || (size != nil && !fm.fileExists(atPath: path)) {
            if fm.fileExists(atPath: path) { JSONFile.quarantine(path) }
            libraryUnreadable = true
            message = L("收藏和记录的文件读不出来，已经另存了一份（Wallpapers 文件夹里的 library.json.corrupt-…），这次先从空的开始")
        }
    }

    // MARK: - 打开页面、切换

    func appear() {
        if !loaded {
            loaded = true
            orientation = defaultOrientation()
        }
        refreshCurrent()
        load()
    }

    func select(_ t: Tab) {
        tab = t
        load()
    }

    func selectTopic(_ t: WallpaperTopic) {
        topic = t
        bingVisible = Self.bingPage
        // 点了分类就不再按搜的标签看
        if !animeTag.isEmpty || !animeQuery.isEmpty {
            animeTag = ""
            animeQuery = ""
        }
        load()
    }

    func setOrientation(_ o: WallpaperOrientation) {
        orientation = o
        load()
    }

    /// 换了要设到哪块屏幕：横竖跟着那块屏幕走
    func selectScreen(_ id: String) {
        screenID = id
        setOrientation(defaultOrientation())
    }

    /// 当前页实际用的分类（这一页没有选中的分类时按“全部”算）
    func topic(for t: Tab) -> WallpaperTopic {
        t.topics.contains(topic) ? topic : .all
    }

    /// 当前页要显示的壁纸
    var visibleItems: [WallpaperItem] {
        switch tab {
        case .bing:
            return orientation == .portrait ? [] : Array(bingFiltered.prefix(bingVisible))
        case .commons:
            let t = topic(for: .commons)
            if t == .daily { return potd.filter { $0.orientation == orientation } }
            return commonsFeeds[FeedKey(topic: t, orientation: orientation)] ?? []
        case .anime:
            return animeFeeds[animeKey(orientation)] ?? []
        case .theme:
            return themeItems(orientation)
        case .favorites:
            return library.favorites.filter { $0.orientation == orientation }
        case .history:
            return library.history.filter { $0.orientation == orientation }
        }
    }

    /// 必应按分类、搜索词筛过的（全部，不分页）
    var bingFiltered: [WallpaperItem] {
        let t = topic(for: .bing)
        let q = bingQuery.trimmingCharacters(in: .whitespaces).lowercased()
        return bingItems.filter { item in
            item.has(t) && (q.isEmpty || item.title.lowercased().contains(q) || item.credit.lowercased().contains(q))
        }
    }

    /// 收藏 / 最近里另一个朝向的有几张（这个朝向是空的时候提示一下）
    var otherOrientationCount: Int {
        let list = tab == .favorites ? library.favorites : tab == .history ? library.history : []
        return list.filter { $0.orientation != orientation }.count
    }

    var isLoadingCurrent: Bool {
        switch tab {
        case .bing: return bingLoading
        case .commons:
            let t = topic(for: .commons)
            return t == .daily ? potdLoading : commonsLoading.contains(FeedKey(topic: t, orientation: orientation))
        case .anime: return animeResolving || animeLoading.contains(animeKey(orientation))
        default: return false
        }
    }

    var currentError: String? {
        switch tab {
        case .bing: return bingError
        case .commons:
            let t = topic(for: .commons)
            return t == .daily ? potdError : commonsErrors[FeedKey(topic: t, orientation: orientation)]
        case .anime: return animeErrors[animeKey(orientation)]
        default: return nil
        }
    }

    var canLoadMore: Bool {
        switch tab {
        case .bing: return orientation == .landscape && bingFiltered.count > bingVisible
        case .commons:
            let t = topic(for: .commons)
            return t == .daily ? potdDays < 720 : !commonsExhausted.contains(FeedKey(topic: t, orientation: orientation))
        case .anime: return !animeExhausted.contains(animeKey(orientation))
        default: return false
        }
    }

    /// 拉当前页的列表（已经有了就不重复拉；more = 再往后加载一批）
    func load(more: Bool = false) {
        switch tab {
        case .bing:
            if more { bingVisible += Self.bingPage } else { loadBing() }
        case .commons:
            let t = topic(for: .commons)
            if t == .daily { loadPotd(more: more) } else { loadCommons(FeedKey(topic: t, orientation: orientation), more: more) }
        case .anime:
            loadAnime(animeKey(orientation), more: more)
        default:
            break
        }
    }

    /// 出错后重试
    func retry() {
        switch tab {
        case .bing: bingError = nil
        case .commons:
            let t = topic(for: .commons)
            if t == .daily { potdError = nil } else { commonsErrors[FeedKey(topic: t, orientation: orientation)] = nil }
        case .anime: animeErrors[animeKey(orientation)] = nil
        default: break
        }
        load(more: tab == .commons || tab == .anime)
    }

    // MARK: - 必应

    private func loadBing() {
        guard !bingLoading, bingItems.isEmpty else { return }
        bingError = nil
        Task {
            await ensureBing()
            if bingItems.isEmpty { bingError = L("没有拿到图片，稍后再试") }
        }
    }

    /// 必应的列表还没有就拉一次；正在拉（比如页面刚打开）就等它拉完
    private func ensureBing() async {
        guard bingItems.isEmpty else { return }
        if bingLoading {
            for _ in 0..<160 where bingLoading { try? await Task.sleep(nanoseconds: 250_000_000) }
            return
        }
        bingLoading = true
        bingItems = await Self.fetchBing(english: L10n.isEnglish)
        bingLoading = false
    }

    /// 最近两周从必应拿（带出处链接），更早的从历史列表拿；同一张只留一份，新的在前
    nonisolated static func fetchBing(english: Bool) async -> [WallpaperItem] {
        let market = WallpaperFeeds.bingMarket(english: english)
        async let recent = try? data(WallpaperFeeds.bingURL(idx: 0, count: 8, market: market))
        async let older = try? data(WallpaperFeeds.bingURL(idx: 7, count: 8, market: market))
        async let root = archive(WallpaperFeeds.bingArchiveRoot)
        async let chinese = archive(english ? nil : WallpaperFeeds.bingArchiveChinese)
        let live = WallpaperFeeds.parseBing(await recent ?? Data()) + WallpaperFeeds.parseBing(await older ?? Data())
        let history = WallpaperFeeds.bingArchiveItems(chinese: WallpaperFeeds.parseBingArchive(await chinese ?? ""),
                                                      root: WallpaperFeeds.parseBingArchive(await root ?? ""), english: english)
        var seen = Set<String>()
        return (live + history).filter { seen.insert($0.id).inserted }
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// 历史列表：先走 jsDelivr，不行再走 GitHub
    nonisolated private static func archive(_ path: String?) async -> String? {
        guard let path else { return nil }
        for mirror in 0..<2 {
            if let d = try? await data(WallpaperFeeds.bingArchiveURL(path: path, mirror: mirror)),
               let s = String(data: d, encoding: .utf8), !s.isEmpty { return s }
        }
        return nil
    }

    // MARK: - 维基精选、每日图片

    private func loadCommons(_ key: FeedKey, more: Bool) {
        guard !commonsLoading.contains(key) else { return }
        if !more, commonsFeeds[key]?.isEmpty == false || commonsErrors[key] != nil { return }
        if more, commonsExhausted.contains(key) { return }
        commonsLoading.insert(key)
        commonsErrors[key] = nil
        Task {
            defer { commonsLoading.remove(key) }
            do {
                let added = try await fetchCommons(key)
                if added.isEmpty, commonsFeeds[key]?.isEmpty != false { commonsErrors[key] = L("这个分类暂时没有合适的图") }
            } catch {
                commonsErrors[key] = L("加载失败：\(error.localizedDescription)")
            }
        }
    }

    /// 再随机拿一批（竖图分两段尺寸一起搜），去掉已经有的；一张新的都没有就算到头了。返回新加的
    @discardableResult
    private func fetchCommons(_ key: FeedKey) async throws -> [WallpaperItem] {
        let offset = commonsOffsets[key] ?? 0
        let bands = WallpaperFeeds.commonsSizeBands(key.orientation)
        let limit = bands.count > 1 ? 30 : 50
        commonsOffsets[key] = offset + limit
        let urls = bands.compactMap { WallpaperFeeds.commonsSearchURL(topic: key.topic, band: $0, limit: limit, offset: offset) }
        var fresh: [WallpaperItem] = []
        for url in urls {
            fresh += WallpaperFeeds.parseCommonsImages(try await Self.commonsData(url), orientation: key.orientation, topic: key.topic)
        }
        let existing = commonsFeeds[key] ?? []
        var ids = Set(existing.map(\.id))
        let added = fresh.filter { ids.insert($0.id).inserted }
        commonsFeeds[key] = existing + added
        if added.isEmpty { commonsExhausted.insert(key) }
        fillMeta(added)
        return added
    }

    private func loadPotd(more: Bool) {
        guard !potdLoading else { return }
        if !more, !potd.isEmpty || potdError != nil { return }
        potdLoading = true
        potdError = nil
        Task {
            defer { potdLoading = false }
            do {
                try await fetchPotd()
                if potd.isEmpty { potdError = L("没有拿到图片，稍后再试") }
            } catch {
                potdError = L("加载失败：\(error.localizedDescription)")
            }
        }
    }

    /// 每次往前取 30 天：先问每天的图是哪个文件，再取这些文件的尺寸（两个小请求）。竖图少，最多连着往前翻 4 次
    private func fetchPotd() async throws {
        var found = 0
        for _ in 0..<(orientation == .portrait ? 4 : 1) where potdDays < 720 {
            let start = potdDays, end = potdDays + 30
            let now = Date()
            let dates = (start..<end).map { now.addingTimeInterval(-Double($0) * 86400) }
            let byDay = WallpaperFeeds.parseCommonsPotd(try await Self.commonsData(WallpaperFeeds.commonsPotdURL(dates: dates)))
            guard !byDay.isEmpty else { break }
            let days = Dictionary(byDay.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
            let items = WallpaperFeeds.parseCommonsImages(try await Self.commonsData(WallpaperFeeds.commonsFilesURL(files: Array(days.keys))),
                                                          orientation: nil, days: days)
            // 这 30 天成功拿到了才往前挪（失败了重试时还是这 30 天）
            potdDays = max(potdDays, end)
            var ids = Set(potd.map(\.id))
            let added = items.filter { ids.insert($0.id).inserted }
            potd += added
            fillMeta(added)
            found += added.filter { $0.orientation == orientation }.count
            if found >= 6 { break }
        }
    }

    /// 作者、许可证、说明另外取（比尺寸慢得多），取到了再补到网格、收藏和记录里
    private func fillMeta(_ items: [WallpaperItem]) {
        let files = items.compactMap(WallpaperFeeds.commonsFile(of:))
        guard !files.isEmpty else { return }
        let language = L10n.isEnglish ? "en" : "zh"
        Task {
            for start in stride(from: 0, to: files.count, by: 50) {
                let chunk = Array(files[start..<min(start + 50, files.count)])
                guard let data = try? await Self.commonsData(WallpaperFeeds.commonsMetaURL(files: chunk, language: language)) else { continue }
                applyMeta(WallpaperFeeds.parseCommonsMeta(data))
            }
        }
    }

    private func applyMeta(_ meta: [String: WallpaperFeeds.CommonsMeta]) {
        guard !meta.isEmpty else { return }
        func patched(_ item: WallpaperItem) -> WallpaperItem {
            guard let file = WallpaperFeeds.commonsFile(of: item), let m = meta[file] else { return item }
            var x = item
            if let t = m.title, !t.isEmpty { x.title = t }
            x.credit = m.credit
            x.license = m.license
            return x
        }
        for (key, list) in commonsFeeds { commonsFeeds[key] = list.map(patched) }
        potd = potd.map(patched)
        let before = (library.favorites, library.history)
        library.favorites = library.favorites.map(patched)
        library.history = library.history.map(patched)
        if before.0 != library.favorites || before.1 != library.history { library.save() }
        currentItem = currentItem.map(patched)
    }

    // MARK: - 二次元（Danbooru）

    /// 二次元页现在看的那一组：在搜标签就按标签，否则按分类
    private func animeKey(_ o: WallpaperOrientation) -> FeedKey {
        animeTag.isEmpty ? FeedKey(topic: topic(for: .anime), orientation: o) : FeedKey(topic: .all, orientation: o, tag: animeTag)
    }

    private func loadAnime(_ key: FeedKey, more: Bool) {
        guard !animeLoading.contains(key) else { return }
        if !more, animeFeeds[key]?.isEmpty == false || animeErrors[key] != nil { return }
        if more, animeExhausted.contains(key) { return }
        animeLoading.insert(key)
        animeErrors[key] = nil
        Task {
            defer { animeLoading.remove(key) }
            do {
                let added = try await fetchAnime(key)
                if added.isEmpty, animeFeeds[key]?.isEmpty != false {
                    animeErrors[key] = key.tag.isEmpty ? L("这个分类暂时没有合适的图") : L("这个标签下没有全年龄的 4K 图")
                }
            } catch {
                animeErrors[key] = L("加载失败：\(error.localizedDescription)")
            }
        }
    }

    /// 往后再拿一页（一页 100 个帖子，筛完常常剩一半）；这一页一张能用的都没有就接着翻，最多三页。返回新加的
    @discardableResult
    private func fetchAnime(_ key: FeedKey) async throws -> [WallpaperItem] {
        let limit = 100
        var added: [WallpaperItem] = []
        for _ in 0..<3 {
            let page = (animePages[key] ?? 0) + 1
            guard page <= 200, let url = WallpaperFeeds.danbooruURL(topic: key.topic, tag: key.tag, orientation: key.orientation,
                                                                    page: page, limit: limit) else {
                animeExhausted.insert(key)
                break
            }
            let result = WallpaperFeeds.parseDanbooru(try await Self.danbooruData(url), orientation: key.orientation, topic: key.topic)
            // 这一页成功拿到了才往后翻（失败了重试时还是这一页）
            animePages[key] = page
            let existing = animeFeeds[key] ?? []
            var ids = Set(existing.map(\.id))
            added = result.items.filter { ids.insert($0.id).inserted }
            animeFeeds[key] = existing + added
            if result.posts < limit { animeExhausted.insert(key) }
            if !added.isEmpty || animeExhausted.contains(key) { break }
        }
        return added
    }

    /// 搜索框回车：把输入查成标签（中文、日文名也行），按这个标签看“全部”；清空了就回到分类
    func searchAnime() {
        let q = animeQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            if !animeTag.isEmpty { animeTag = ""; load() }
            return
        }
        guard !animeResolving else { return }
        animeResolving = true
        Task {
            let resolved = await Self.resolveAnimeTag(q)
            animeResolving = false
            guard let resolved else {
                message = L("“\(q)”不是能搜的标签")
                return
            }
            message = nil
            topic = .all
            animeTag = resolved
            load()
        }
    }

    /// 先问 Danbooru 的自动补全（认中文、日文名和别名），问不到就按输入的词当标签
    nonisolated private static func resolveAnimeTag(_ q: String) async -> String? {
        if let url = WallpaperFeeds.danbooruAutocompleteURL(q), let data = try? await danbooruData(url),
           let tag = WallpaperFeeds.parseDanbooruAutocomplete(data) { return tag }
        return WallpaperFeeds.danbooruSearchTag(q.split(whereSeparator: \.isWhitespace).joined(separator: "_"))
    }

    // MARK: - 主题壁纸

    private func themeItem(_ kind: ThemeWallpaper, variant: Int = 0, orientation o: WallpaperOrientation = .landscape) -> WallpaperItem {
        let portrait = o == .portrait
        return WallpaperItem(id: "theme:\(kind.rawValue)-\(variant)" + (portrait ? "-portrait" : ""), source: .theme,
                             title: kind.title, credit: kind.skin.appName, license: nil,
                             width: portrait ? 2160 : 3840, height: portrait ? 3840 : 2160)
    }

    private func themeItems(_ o: WallpaperOrientation) -> [WallpaperItem] {
        ThemeWallpaper.allCases.map { themeItem($0, variant: themeVariants[$0] ?? 0, orientation: o) }
    }

    /// theme:deepSea-2-portrait → (深海, 2, 竖屏)
    static func themeKind(of item: WallpaperItem) -> (kind: ThemeWallpaper, variant: Int, orientation: WallpaperOrientation)? {
        guard item.source == .theme else { return nil }
        let parts = item.id.dropFirst("theme:".count).split(separator: "-")
        guard let kind = parts.first.flatMap({ ThemeWallpaper(rawValue: String($0)) }) else { return nil }
        return (kind, parts.count > 1 ? Int(parts[1]) ?? 0 : 0, parts.contains("portrait") ? .portrait : .landscape)
    }

    /// 主题壁纸换一组气泡的位置
    func reshuffleTheme(_ item: WallpaperItem) {
        guard let t = Self.themeKind(of: item) else { return }
        themeVariants[t.kind] = t.variant + 1
    }

    /// 主题壁纸画多大：按同朝向里最大那块屏幕，至少 4K（长边 3840、短边 2160）
    private func themePixelSize(_ o: WallpaperOrientation) -> CGSize {
        // 拆成几步写：链式 map / filter / max 加 CGFloat 运算，旧一点的编译器（CI 上的 Xcode 26）会类型检查超时
        let portrait = o == .portrait
        var best: CGSize?
        for screen in screens {
            let scale: CGFloat = screen.backingScaleFactor
            let px = CGSize(width: screen.frame.width * scale, height: screen.frame.height * scale)
            guard (px.height > px.width) == portrait else { continue }
            // 面积一样时留第一块（和 max(by:) 一样）
            if let b = best, b.width * b.height >= px.width * px.height { continue }
            best = px
        }
        let size: CGSize = best ?? (portrait ? CGSize(width: 2160, height: 3840) : CGSize(width: 3840, height: 2400))
        let longSide: CGFloat = max(size.width, size.height)
        let shortSide: CGFloat = min(size.width, size.height)
        let s: CGFloat = max(1, 3840 / longSide, 2160 / shortSide)
        return CGSize(width: (size.width * s).rounded(), height: (size.height * s).rounded())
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

    /// 要设的屏幕都是竖着放的就用竖屏，否则横屏
    private func defaultOrientation() -> WallpaperOrientation {
        let t = targetScreens
        return !t.isEmpty && t.allSatisfy({ $0.frame.height > $0.frame.width }) ? .portrait : .landscape
    }

    /// 选的是竖屏、要设的屏幕又都是横着的：提示一下竖屏壁纸适合什么
    var orientationHint: String? {
        guard orientation == .portrait, !targetScreens.contains(where: { $0.frame.height > $0.frame.width }) else { return nil }
        return L("竖屏壁纸适合竖着放的显示器或手机：设到横屏上会裁掉一大半，可以先存到“图片”里")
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
                if !libraryUnreadable { library.prune(keeping: inUseFiles()) }
                refreshCurrent()
            } catch {
                fail(item, badge: L("没设上"), message: L("没能设为壁纸：\(error.localizedDescription)"))
            }
        }
    }

    /// 原图下载到 Wallpapers 目录（已经下过就直接用）；主题壁纸按屏幕分辨率现画（至少 4K）
    private func localFile(for item: WallpaperItem) async throws -> URL {
        let dir = WallpaperLibrary.directory
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        if let existing = WallpaperLibrary.existingFile(for: item, in: dir) { return URL(fileURLWithPath: existing) }
        if let t = Self.themeKind(of: item) {
            let dest = URL(fileURLWithPath: Paths.join(dir, WallpaperLibrary.fileName(for: item)))
            let px = themePixelSize(t.orientation)
            let data = await Task.detached(priority: .userInitiated) { () -> Data? in
                guard let cg = t.kind.render(pixelSize: px, variant: t.variant) else { return nil }
                return NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.92])
            }.value
            guard let data else { throw WallpaperError.render }
            try data.write(to: dest, options: .atomic)
            return dest
        }
        guard let url = item.fullURL else { throw WallpaperError.noImage }
        let (tmp, response) = try await Self.session(for: url).download(from: url)
        let http = response as? HTTPURLResponse
        guard http?.statusCode == 200, (http?.mimeType ?? "").hasPrefix("image/"),
              let src = CGImageSourceCreateWithURL(tmp as CFURL, nil), CGImageSourceGetCount(src) > 0 else {
            try? FileManager.default.removeItem(at: tmp)
            throw http?.statusCode == 429 ? WallpaperError.busy : WallpaperError.download
        }
        let ext = http?.mimeType == "image/png" ? "png" : "jpg"
        let dest = URL(fileURLWithPath: Paths.join(dir, WallpaperLibrary.fileName(for: item, ext: ext)))
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
        return dest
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
        let name = url.lastPathComponent
        let known = library.history + library.favorites + bingItems + potd + commonsFeeds.values.flatMap { $0 }
            + animeFeeds.values.flatMap { $0 }
            + themeItems(.landscape) + themeItems(.portrait)
        currentItem = known.first { name.hasPrefix($0.fileStem + "-") }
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
        do {
            try copyToPictures(src)
        } catch {
            message = L("保存失败：\(error.localizedDescription)")
        }
    }

    /// 网格里的某一张：下载原图（下过就直接用）再拷到“图片”里，不设为壁纸（竖屏图存给手机用）
    func saveToPictures(_ item: WallpaperItem) {
        guard savingID == nil else { return }
        savingID = item.id
        message = nil
        Task {
            defer { savingID = nil }
            do {
                try copyToPictures(try await localFile(for: item))
            } catch {
                fail(item, badge: L("没存下来"), message: L("保存失败：\(error.localizedDescription)"))
            }
        }
    }

    private func copyToPictures(_ src: URL) throws {
        let dir = Paths.join(Paths.home, "Pictures/Dafeiyu")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var dest = Paths.join(dir, src.lastPathComponent)
        var n = 2
        while FileManager.default.fileExists(atPath: dest) {
            dest = Paths.join(dir, "\((src.lastPathComponent as NSString).deletingPathExtension) \(n).\(src.pathExtension)")
            n += 1
        }
        try FileManager.default.copyItem(atPath: src.path, toPath: dest)
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: dest)])
    }

    func revealCurrent() {
        guard let f = currentFile else { return }
        NSWorkspace.shared.activateFileViewerSelecting([f])
    }

    // MARK: - 换一张、自动换

    /// 页面右上角的“换一张”：从正在看的这一页里挑（必应页连搜索词一起算）。
    /// 以前不管在看哪一页，都按“自动换”的来源挑：正翻着必应，点一下却换上一张二次元
    func nextOnPage() {
        let source = tab.autoSource
        next(from: source, browsing: source != nil)
    }

    /// 上一张：最近设过的记录里排在现在这张后面的那张（“换一张”换到不喜欢的，一下就能换回去）
    var previousItem: WallpaperItem? {
        let history = library.history
        guard let current = currentItem, let i = history.firstIndex(where: { $0.id == current.id }) else { return history.first }
        return history.indices.contains(i + 1) ? history[i + 1] : nil
    }

    func previous() {
        guard let item = previousItem else { return }
        apply(item)
    }

    /// 挑一张不是现在这张的，设上。source 不传就用“自动换”的来源（启动器、链接）。
    /// 二次元、必应、维基按页面上选的分类挑，横竖按要设的屏幕。
    /// - Parameters:
    ///   - automatic: 定时自动换（到点了自己换，不是谁点的）
    ///   - browsing: 从页面上点的：必应按页面上筛出来的那些挑
    func next(from source: AutoSource? = nil, automatic: Bool = false, browsing: Bool = false) {
        let src = source ?? AutoSource(rawValue: app.prefs.wallpaperAutoSource) ?? .anime
        Task {
            // 页面没打开过（定时自动换、启动器、链接）：列表下面按需拉
            if !loaded {
                loaded = true
                orientation = defaultOrientation()
            }
            let o = defaultOrientation()
            var pool: [WallpaperItem]
            switch src {
            case .favorites:
                pool = library.favorites.filter { $0.orientation == o }
                if pool.isEmpty { pool = library.favorites }
            case .theme:
                let kind = ThemeWallpaper.matching(skin: app.prefs.themeSkin, dark: effectiveDark)
                themeVariants[kind, default: 0] += 1
                pool = [themeItem(kind, variant: themeVariants[kind] ?? 0, orientation: o)]
            case .bing:
                await ensureBing()
                let t = topic(for: .bing)
                pool = o == .portrait ? [] : (browsing ? bingFiltered : bingItems.filter { $0.has(t) })
            case .commons:
                let t = topic(for: .commons)
                if t == .daily {
                    if potd.isEmpty { try? await fetchPotd() }
                    pool = potd.filter { $0.orientation == o }
                } else {
                    let key = FeedKey(topic: t, orientation: o)
                    if commonsFeeds[key]?.isEmpty != false { _ = try? await fetchCommons(key) }
                    pool = commonsFeeds[key] ?? []
                }
            case .anime:
                let key = animeKey(o)
                if animeFeeds[key]?.isEmpty != false { _ = try? await fetchAnime(key) }
                pool = animeFeeds[key] ?? []
            }
            guard !pool.isEmpty else {
                message = src == .favorites ? L("收藏里还没有壁纸")
                    : (src == .bing && o == .portrait ? L("必应只有横屏的图，竖屏请换成二次元、维基精选或主题壁纸") : L("没有拿到图片，稍后再试"))
                return
            }
            let pick: WallpaperItem
            switch src {
            case .favorites:
                // 收藏按顺序轮着换
                let i = pool.firstIndex { $0.id == currentItem?.id }.map { ($0 + 1) % pool.count } ?? 0
                pick = pool[i]
            case .bing where automatic && AutoInterval(rawValue: app.prefs.wallpaperAuto) == .daily && topic(for: .bing) == .all:
                // 每天自动换必应：就用今天的那张（自己点“换一张”时照常随机挑，不然今天那张已经设上了，点了没反应）
                pick = pool[0]
            default:
                let recent = Set(library.history.prefix(8).map(\.id))
                pick = pool.filter { !recent.contains($0.id) }.randomElement() ?? pool.randomElement()!
            }
            if pick.id == currentItem?.id, src != .theme {
                // 能挑的只有现在这一张（比如收藏里只有一张）：自己点的要说一声，不能点了没反应
                if !automatic {
                    // 不是出错，只是说明一下：用普通提示的样子
                    let text = L("能换的只有现在这一张")
                    plainMessage = text
                    message = text
                }
                return
            }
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
        let source = AutoSource(rawValue: app.prefs.wallpaperAutoSource) ?? .anime
        if ProcessInfo.processInfo.isLowPowerModeEnabled, source != .theme, source != .favorites { return }
        d.set(Date().timeIntervalSince1970, forKey: "wallpaperLastAuto")
        next(from: source, automatic: true)
    }

    /// 换形象主题或深浅外观后：开着“跟着形象主题换”就换上对应的主题壁纸
    func themeChanged() {
        guard app.prefs.wallpaperFollowSkin else { return }
        let kind = ThemeWallpaper.matching(skin: app.prefs.themeSkin, dark: effectiveDark)
        apply(themeItem(kind, variant: themeVariants[kind] ?? 0, orientation: defaultOrientation()))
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

    /// 缩略图和列表缓存在 ~/Library/Caches/Dafeiyu/Wallpapers（缓存，可以随时清）；几个会话共用一份
    nonisolated private static let cache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 200 << 20,
                                                    directory: URL(fileURLWithPath: Brand.cache("Wallpapers")))

    /// connections：同一个网站最多同时几个连接（缩略图一多不会一下子把人家的服务器打满）
    nonisolated private static func makeSession(connections: Int) -> URLSession {
        let cfg = URLSessionConfiguration.default
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        // 只带通用的客户端名，不带个人信息
        cfg.httpAdditionalHeaders = ["User-Agent": "Dafeiyu/\(version) (macOS; wallpaper)"]
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 180
        cfg.httpMaximumConnectionsPerHost = connections
        cfg.urlCache = cache
        return URLSession(configuration: cfg)
    }

    nonisolated static let session = makeSession(connections: 4)
    /// Danbooru 是爱好者自己维护的站：同时最多 2 个连接（接口和图片都是）
    nonisolated static let danbooruSession = makeSession(connections: 2)

    nonisolated static func session(for url: URL) -> URLSession {
        url.host?.hasSuffix("donmai.us") == true ? danbooruSession : session
    }

    nonisolated static func data(_ url: URL) async throws -> Data {
        let (data, response) = try await session(for: url).data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 429 { throw WallpaperError.busy }
        guard status == 200 else { throw WallpaperError.http }
        return data
    }

    /// 维基的接口：请求之间至少隔一小会儿，免得被限流（太快会返回 429）
    nonisolated static func commonsData(_ url: URL) async throws -> Data {
        await commonsGate.wait()
        return try await data(url)
    }

    /// Danbooru 的接口：一个接一个，至少隔一秒
    nonisolated static func danbooruData(_ url: URL) async throws -> Data {
        await danbooruGate.wait()
        return try await data(url)
    }

    /// 缩略图的内存缓存，有上限。NSCache 不设上限时只在系统内存吃紧才清：
    /// 必应两千来张一路翻下去，解码后的位图能攒到几百 MB。翻回去时再从磁盘上的 URLCache 里读，很快
    @ObservationIgnored private static let thumbs: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 300
        c.totalCostLimit = 192 << 20
        return c
    }()

    /// 主窗口的界面拆掉之后调：缩略图只有壁纸页用，再打开时从磁盘上的缓存里读
    static func purgeThumbnails() { thumbs.removeAllObjects() }

    /// 一张缩略图解码后大约占多少内存（像素数 × 4 字节）
    nonisolated private static func memoryCost(_ image: NSImage) -> Int {
        let rep = image.representations.first
        let w = max(rep?.pixelsWide ?? 0, Int(image.size.width)), h = max(rep?.pixelsHigh ?? 0, Int(image.size.height))
        return max(1, w * h * 4)
    }

    /// 网格里的缩略图：网络图走缓存；主题壁纸按 960 像素现画（竖屏是竖着的）
    static func thumbnail(for item: WallpaperItem) async -> NSImage? {
        if let hit = thumbs.object(forKey: item.id as NSString) { return hit }
        var image: NSImage?
        if let t = themeKind(of: item) {
            let portrait = t.orientation == .portrait
            image = await Task.detached(priority: .userInitiated) {
                t.kind.render(pixelSize: portrait ? CGSize(width: 600, height: 960) : CGSize(width: 960, height: 600), variant: t.variant)
                    .map { NSImage(cgImage: $0, size: portrait ? NSSize(width: 300, height: 480) : NSSize(width: 480, height: 300)) }
            }.value
        } else if let url = item.thumbURL, let data = try? await data(url) {
            image = NSImage(data: data)
        }
        if let image { thumbs.setObject(image, forKey: item.id as NSString, cost: memoryCost(image)) }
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

/// 维基接口的请求间隔
private actor RequestGate {
    private var nextSlot = Date.distantPast
    private let spacing: TimeInterval

    init(spacing: TimeInterval) { self.spacing = spacing }

    func wait() async {
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(spacing)
        let delay = slot.timeIntervalSince(now)
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
    }
}

private let commonsGate = RequestGate(spacing: 0.4)
private let danbooruGate = RequestGate(spacing: 1.0)

enum WallpaperError: LocalizedError {
    case http, busy, download, noImage, render
    var errorDescription: String? {
        switch self {
        case .http: return L("服务器没有正常返回")
        case .busy: return L("请求太频繁，等一分钟再试")
        case .download: return L("原图下载失败")
        case .noImage: return L("这张没有原图地址")
        case .render: return L("主题壁纸生成失败")
        }
    }
}
