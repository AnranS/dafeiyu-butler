import XCTest
@testable import PomeloCore

final class WallpaperTests: XCTestCase {
    private func tempDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dfy-wallpaper-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }

    // MARK: 必应

    func testBingURLUsesGlobalHostOutsideChina() {
        XCTAssertEqual(WallpaperFeeds.bingURL(idx: 0, count: 8, market: "zh-CN").host, "www.bing.com")
        let en = WallpaperFeeds.bingURL(idx: 7, count: 8, market: "en-US")
        XCTAssertEqual(en.host, "global.bing.com")
        XCTAssertTrue(en.query!.contains("setmkt=en-US"))
        XCTAssertTrue(en.query!.contains("idx=7"))
    }

    func testParseBing() {
        let json = """
        {"images":[
          {"startdate":"20261213","urlbase":"/th?id=OHR.Bird_ZH-CN1","copyright":"观鸟爱好者 (© Marie Read/Minden Pictures)",
           "copyrightlink":"https://www.bing.com/search?q=bird","title":"观鸟爱好者，集合！","wp":true},
          {"startdate":"20261212","urlbase":"/th?id=OHR.Horse_ZH-CN2","copyright":"小马（© Jude/Getty Images）","copyrightlink":"javascript:void(0)","title":"Info","wp":true},
          {"startdate":"20261211","urlbase":"/th?id=OHR.NoWall_ZH-CN3","copyright":"x (© y)","title":"不能当壁纸","wp":false}
        ]}
        """
        let items = WallpaperFeeds.parseBing(Data(json.utf8))
        XCTAssertEqual(items.count, 2, "wp=false 的不要")
        XCTAssertEqual(items[0].id, "bing:20261213")
        XCTAssertEqual(items[0].title, "观鸟爱好者，集合！")
        XCTAssertEqual(items[0].credit, "© Marie Read/Minden Pictures")
        XCTAssertEqual(items[0].fullURL?.absoluteString, "https://www.bing.com/th?id=OHR.Bird_ZH-CN1_UHD.jpg")
        XCTAssertEqual(items[0].thumbURL?.absoluteString, "https://www.bing.com/th?id=OHR.Bird_ZH-CN1_800x480.jpg")
        XCTAssertEqual(items[0].pageURL?.host, "www.bing.com")
        // title 是占位的 Info 时用 copyright 里的说明；全角括号也能拆出署名；非 http 的出处链接不要
        XCTAssertEqual(items[1].title, "小马")
        XCTAssertEqual(items[1].credit, "© Jude/Getty Images")
        XCTAssertNil(items[1].pageURL)
        XCTAssertNotNil(items[1].date)
        XCTAssertTrue(WallpaperFeeds.parseBing(Data("not json".utf8)).isEmpty)
    }

    // MARK: Lorem Picsum

    func testParsePicsumKeepsLargeLandscapeOnly() {
        let json = """
        [{"id":"10","author":"Paul Jarvis","width":2500,"height":1667,"url":"https://unsplash.com/photos/a","download_url":"x"},
         {"id":"11","author":"Big","width":5000,"height":3333,"url":"https://unsplash.com/photos/b","download_url":"x"},
         {"id":"12","author":"Tall","width":3000,"height":4000,"url":"https://unsplash.com/photos/c","download_url":"x"},
         {"id":"13","author":"Pano","width":6000,"height":2000,"url":"https://unsplash.com/photos/d","download_url":"x"}]
        """
        let items = WallpaperFeeds.parsePicsum(Data(json.utf8))
        XCTAssertEqual(items.map(\.id), ["picsum:11"])
        XCTAssertEqual(items[0].credit, "Big")
        XCTAssertEqual(items[0].fullURL?.absoluteString, "https://picsum.photos/id/11/5000/3333")
        XCTAssertEqual(items[0].thumbURL?.absoluteString, "https://picsum.photos/id/11/640/400")
        XCTAssertEqual(items[0].pageURL?.absoluteString, "https://unsplash.com/photos/b")
        XCTAssertEqual(WallpaperFeeds.picsumListURL(page: 0).query, "page=1&limit=60")
    }

    // MARK: 维基共享资源

    func testCommonsPotdTitlesUseUTCDates() {
        let date = Date(timeIntervalSince1970: 1_797_206_400)   // 2026-12-14 00:00 UTC
        XCTAssertEqual(WallpaperFeeds.dayString(date), "2026-12-14")
        let url = WallpaperFeeds.commonsPotdURL(dates: [date, date.addingTimeInterval(-86400)])
        let titles = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "titles" }!.value!
        XCTAssertEqual(titles, "Template:Potd/2026-12-14|Template:Potd/2026-12-13")
    }

    func testParseCommons() {
        let potd = """
        {"query":{"pages":[
          {"title":"Template:Potd/2026-12-13","images":[{"title":"File:Wide.jpg"}]},
          {"title":"Template:Potd/2026-12-12","images":[{"title":"File:Tall.jpg"}]},
          {"title":"Template:Potd/2026-12-11"}
        ]}}
        """
        let days = WallpaperFeeds.parseCommonsPotd(Data(potd.utf8))
        XCTAssertEqual(days, ["2026-12-13": "File:Wide.jpg", "2026-12-12": "File:Tall.jpg"])

        let info = """
        {"query":{"pages":[
          {"title":"File:Wide.jpg","imageinfo":[{"url":"https://upload.wikimedia.org/a/ab/Wide.jpg","descriptionurl":"https://commons.wikimedia.org/wiki/File:Wide.jpg",
            "width":7360,"height":4912,"thumburl":"https://upload.wikimedia.org/thumb/a/ab/Wide.jpg/960px-Wide.jpg",
            "extmetadata":{"Artist":{"value":"<a href=\\"//x\\">NASA</a>/Lori&nbsp;Losey"},"LicenseShortName":{"value":"Public domain"},
                           "ImageDescription":{"value":"\\u200b<b>飞机</b>  在大西洋上空"}}}]},
          {"title":"File:Tall.jpg","imageinfo":[{"url":"https://upload.wikimedia.org/b/bc/Tall.jpg","width":2000,"height":3000}]}
        ]}}
        """
        let items = WallpaperFeeds.parseCommonsInfo(Data(info.utf8), days: Dictionary(days.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a }))
        XCTAssertEqual(items.count, 1, "竖图不要")
        let item = items[0]
        XCTAssertEqual(item.id, "commons:2026-12-13")
        XCTAssertEqual(item.title, "飞机 在大西洋上空")
        XCTAssertEqual(item.credit, "NASA/Lori Losey")
        XCTAssertEqual(item.license, "Public domain")
        XCTAssertEqual(item.thumbURL?.absoluteString, "https://upload.wikimedia.org/thumb/a/ab/Wide.jpg/960px-Wide.jpg")
        XCTAssertEqual(item.fullURL?.absoluteString, "https://upload.wikimedia.org/thumb/a/ab/Wide.jpg/3840px-Wide.jpg", "原图太大时用 3840 宽的")
        XCTAssertEqual(item.pageURL?.host, "commons.wikimedia.org")
    }

    func testResizedCommonsThumb() {
        XCTAssertEqual(WallpaperFeeds.resizedCommonsThumb("https://u.org/thumb/a/ab/N.jpg/640px-N.jpg", width: 960), "https://u.org/thumb/a/ab/N.jpg/960px-N.jpg")
        XCTAssertEqual(WallpaperFeeds.resizedCommonsThumb("https://u.org/a/ab/N.jpg", width: 960), "https://u.org/a/ab/N.jpg")
    }

    // MARK: 收藏、记录、文件

    private func item(_ id: String) -> WallpaperItem { WallpaperItem(id: id, source: .bing, title: id, credit: "") }

    func testFavoritesAndHistory() throws {
        var lib = WallpaperLibrary()
        lib.toggleFavorite(item("bing:1"))
        lib.toggleFavorite(item("bing:2"))
        XCTAssertEqual(lib.favorites.map(\.id), ["bing:2", "bing:1"])
        lib.toggleFavorite(item("bing:1"))
        XCTAssertFalse(lib.isFavorite(item("bing:1")))

        for i in 0..<(WallpaperLibrary.historyLimit + 5) { lib.recordApplied(item("bing:\(i)")) }
        lib.recordApplied(item("bing:3"))
        XCTAssertEqual(lib.history.count, WallpaperLibrary.historyLimit)
        XCTAssertEqual(lib.history.first?.id, "bing:3", "再设一次排到最前，不重复")
        XCTAssertEqual(lib.history.filter { $0.id == "bing:3" }.count, 1)

        let path = try tempDir() + "/library.json"
        lib.save(to: path)
        XCTAssertEqual(WallpaperLibrary.load(from: path).favorites.map(\.id), ["bing:2"])
    }

    func testFileNamesAndPrune() throws {
        let dir = try tempDir()
        let fm = FileManager.default
        let a = item("commons:2026-12-13"), fav = item("picsum:7")
        XCTAssertEqual(a.fileStem, "commons-2026-12-13")
        XCTAssertEqual(item("commons:File:飞机 (1).jpg").fileStem, "commons-File-----1--jpg")
        let name = WallpaperLibrary.fileName(for: a, now: Date(timeIntervalSince1970: 100))
        XCTAssertEqual(name, "commons-2026-12-13-100.jpg")

        // 同一张下过两次，取最新的；刘海版（-notch…）不算
        for n in ["commons-2026-12-13-100.jpg", "commons-2026-12-13-200.jpg", "commons-2026-12-13-notch3024x1964-300.jpg"] {
            fm.createFile(atPath: dir + "/" + n, contents: Data([1]))
        }
        XCTAssertEqual(WallpaperLibrary.existingFile(for: a, in: dir), dir + "/commons-2026-12-13-200.jpg")
        XCTAssertNil(WallpaperLibrary.existingFile(for: item("bing:9"), in: dir))

        // 超过上限时：收藏的、正在用的不删，library.json 不删，其余只留最新的 fileLimit 张
        var lib = WallpaperLibrary()
        lib.toggleFavorite(fav)
        fm.createFile(atPath: dir + "/picsum-7-1.jpg", contents: Data([1]))
        fm.createFile(atPath: dir + "/library.json", contents: Data([1]))
        let base = Date().addingTimeInterval(-10_000)
        var made: [String] = []
        for i in 0..<(WallpaperLibrary.fileLimit + 6) {
            let p = dir + "/bing-\(i)-\(i).jpg"
            fm.createFile(atPath: p, contents: Data([1]))
            try fm.setAttributes([.modificationDate: base.addingTimeInterval(Double(i))], ofItemAtPath: p)
            made.append(p)
        }
        let inUse = made[0]   // 最旧的一张正在用
        let removed = lib.prune(in: dir, keeping: [inUse])
        XCTAssertTrue(fm.fileExists(atPath: inUse))
        XCTAssertTrue(fm.fileExists(atPath: dir + "/picsum-7-1.jpg"))
        XCTAssertTrue(fm.fileExists(atPath: dir + "/library.json"))
        XCTAssertTrue(fm.fileExists(atPath: made.last!))
        XCTAssertFalse(removed.contains(inUse))
        let left = try fm.contentsOfDirectory(atPath: dir).filter { $0 != "library.json" && !$0.hasPrefix("picsum-7") && $0 != (inUse as NSString).lastPathComponent }
        XCTAssertEqual(left.count, WallpaperLibrary.fileLimit)
    }
}
