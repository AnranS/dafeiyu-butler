import XCTest
@testable import PomeloCore

final class WallpaperTests: XCTestCase {
    private func tempDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dfy-wallpaper-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }

    // MARK: 4K、横竖屏

    func testOrientationNeeds4KAndScreenLikeRatio() {
        XCTAssertEqual(WallpaperOrientation.of(width: 3840, height: 2160), .landscape)
        XCTAssertEqual(WallpaperOrientation.of(width: 5000, height: 3000), .landscape)
        XCTAssertNil(WallpaperOrientation.of(width: 3839, height: 2160), "不到 4K")
        XCTAssertNil(WallpaperOrientation.of(width: 4000, height: 2000), "高不到 2160")
        XCTAssertEqual(WallpaperOrientation.of(width: 2160, height: 3840), .portrait)
        XCTAssertEqual(WallpaperOrientation.of(width: 3000, height: 4500), .portrait)
        XCTAssertNil(WallpaperOrientation.of(width: 2000, height: 4000), "竖图宽不到 2160")
        XCTAssertNil(WallpaperOrientation.of(width: 9000, height: 3000), "全景长条不要")
        XCTAssertNil(WallpaperOrientation.of(width: 4000, height: 4000), "正方形不要")
        XCTAssertNil(WallpaperOrientation.of(width: 0, height: 0))

        var item = WallpaperItem(id: "x:1", source: .commons, title: "", credit: "")
        XCTAssertEqual(item.orientation, .landscape, "不知道尺寸按横图算")
        item.width = 2160
        item.height = 3840
        XCTAssertEqual(item.orientation, .portrait)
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
           "copyrightlink":"https://www.bing.com/search?q=bird","title":"雪地里的小鸟","wp":true},
          {"startdate":"20261212","urlbase":"/th?id=OHR.Horse_ZH-CN2","copyright":"山间小马（© Jude/Getty Images）","copyrightlink":"javascript:void(0)","title":"Info","wp":true},
          {"startdate":"20261211","urlbase":"/th?id=OHR.NoWall_ZH-CN3","copyright":"x (© y)","title":"不能当壁纸","wp":false},
          {"startdate":"20261210","urlbase":"/broken","copyright":"x (© y)","title":"没有编号","wp":true}
        ]}
        """
        let items = WallpaperFeeds.parseBing(Data(json.utf8))
        XCTAssertEqual(items.count, 2, "wp=false 的、地址里没有编号的不要")
        XCTAssertEqual(items[0].id, "bing:Bird", "按图片名字认，不分区域、不按日期")
        XCTAssertEqual(items[0].title, "雪地里的小鸟")
        XCTAssertEqual(items[0].credit, "© Marie Read/Minden Pictures")
        XCTAssertEqual(items[0].fullURL?.absoluteString, "https://www.bing.com/th?id=OHR.Bird_ZH-CN1_UHD.jpg")
        XCTAssertEqual(items[0].thumbURL?.absoluteString, "https://www.bing.com/th?id=OHR.Bird_ZH-CN1_UHD.jpg&w=640&h=360&rs=1&c=4")
        XCTAssertEqual(items[0].pageURL?.host, "www.bing.com")
        XCTAssertEqual(items[0].orientation, .landscape)
        XCTAssertTrue(items[0].has(.animals))
        XCTAssertTrue(items[0].has(.snow))
        // title 是占位的 Info 时用 copyright 里的说明；全角括号也能拆出署名；非 http 的出处链接不要
        XCTAssertEqual(items[1].title, "山间小马")
        XCTAssertEqual(items[1].credit, "© Jude/Getty Images")
        XCTAssertNil(items[1].pageURL)
        XCTAssertNotNil(items[1].date)
        XCTAssertTrue(items[1].has(.mountains) && items[1].has(.animals) && items[1].has(.landscape))
        XCTAssertTrue(WallpaperFeeds.parseBing(Data("not json".utf8)).isEmpty)
    }

    func testParseBingArchive() {
        let md = """
        ## Bing Wallpaper
        2026-12-14 | [暴风雪中栖息在桤木上的白腰朱顶雀，纽约，美国 (© Marie Read/Minden Pictures)](https://cn.bing.com/th?id=OHR.CarduelisFlammea_ZH-CN6704504459_UHD.jpg&rf=LaDigue_UHD.jpg&pid=hp&w=3840&h=2160&rs=1&c=4) \r

        2023-02-04 | [永福樱花园，福建省龙岩市, 中国 (© SEN LI/Getty Images)](https://cn.bing.com/th?id=OHR.Lichun2023_ZH-CN7842399047_UHD.jpg)
        这一行不是图片
        2026-13-xx | [坏日期 (© x)](https://cn.bing.com/th?id=OHR.Bad_ZH-CN1_UHD.jpg)
        2026-12-01 | [没有地址 (© x)]
        """
        let entries = WallpaperFeeds.parseBingArchive(md)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0], WallpaperFeeds.BingArchiveEntry(
            day: "2026-12-14", imageID: "OHR.CarduelisFlammea_ZH-CN6704504459", name: "CarduelisFlammea", market: "ZH-CN",
            caption: "暴风雪中栖息在桤木上的白腰朱顶雀，纽约，美国", credit: "© Marie Read/Minden Pictures"))
        XCTAssertEqual(entries[1].name, "Lichun2023")
        XCTAssertEqual(entries[1].caption, "永福樱花园，福建省龙岩市, 中国")
    }

    func testBingArchiveItemsByLanguage() {
        let chinese = [WallpaperFeeds.BingArchiveEntry(day: "2026-12-13", imageID: "OHR.FourGait_ZH-CN9", name: "FourGait",
                                                       market: "ZH-CN", caption: "夕阳下的冰岛马", credit: "© Jude")]
        let root = [
            WallpaperFeeds.BingArchiveEntry(day: "2026-12-14", imageID: "OHR.OnlyEn_EN-US1", name: "OnlyEn", market: "EN-US",
                                            caption: "Lighthouse on a cliff", credit: "© A"),
            WallpaperFeeds.BingArchiveEntry(day: "2026-12-13", imageID: "OHR.FourGait_EN-US3", name: "FourGait", market: "EN-US",
                                            caption: "Icelandic horses at sunset", credit: "© Jude"),
            WallpaperFeeds.BingArchiveEntry(day: "2022-05-01", imageID: "OHR.OldLight_EN-US5", name: "OldLight", market: "EN-US",
                                            caption: "Old lighthouse in Maine", credit: "© B"),
            WallpaperFeeds.BingArchiveEntry(day: "2021-02-01", imageID: "OHR.Toledo_ZH-CN4", name: "Toledo", market: "ZH-CN",
                                            caption: "日落后的托莱多全景，西班牙", credit: "© F"),
        ]
        let zh = WallpaperFeeds.bingArchiveItems(chinese: chinese, root: root, english: false)
        XCTAssertEqual(zh.map(\.id), ["bing:FourGait", "bing:OldLight", "bing:Toledo"],
                       "中文界面：中文列表 + 中文条目 + 中文列表开始之前的英文条目；同一时期只有英文的不要")
        XCTAssertEqual(zh[1].title, "Old lighthouse in Maine")
        XCTAssertEqual(zh[0].title, "夕阳下的冰岛马")
        XCTAssertEqual(zh[0].fullURL?.absoluteString, "https://www.bing.com/th?id=OHR.FourGait_ZH-CN9_UHD.jpg")
        XCTAssertTrue(zh[0].has(.animals), "中文标题里的“马”")
        XCTAssertFalse(zh[0].has(.water), "“冰岛”不算水景")
        XCTAssertTrue(zh[0].has(.landscape), "同一张图的英文说明里有 sunset")
        XCTAssertTrue(zh[2].has(.landscape))

        let en = WallpaperFeeds.bingArchiveItems(chinese: [], root: root, english: true)
        XCTAssertEqual(en.map(\.id), ["bing:OnlyEn", "bing:FourGait", "bing:OldLight"], "英文界面只用美国区的条目，新的在前")
        XCTAssertEqual(en[1].title, "Icelandic horses at sunset")
        XCTAssertTrue(en[0].has(.architecture) && en[0].has(.mountains))

        let fallback = WallpaperFeeds.bingArchiveItems(chinese: [], root: root, english: false)
        XCTAssertEqual(fallback.map(\.id), en.map(\.id), "中文列表没拿到时退回英文条目")
    }

    func testTopicMatcher() {
        func t(_ s: String...) -> Set<WallpaperTopic> { Set(WallpaperTopicMatcher.topics(titles: s)) }
        XCTAssertFalse(t("罗马的圣天使桥，意大利").contains(.animals), "罗马里的马不算动物")
        XCTAssertTrue(t("罗马的圣天使桥，意大利").contains(.architecture))
        XCTAssertFalse(t("鹿特丹的立方体房屋").contains(.animals))
        XCTAssertFalse(t("上海外滩夜景").contains(.water), "上海里的海不算水景")
        XCTAssertTrue(t("上海外滩夜景").contains(.city))
        XCTAssertTrue(t("A seal pup resting").contains(.animals))
        XCTAssertFalse(t("A seal pup resting").contains(.water), "seal 不是 sea")
        XCTAssertEqual(t("Aurora over a frozen lake"), [.landscape, .water, .snow, .sky])
        XCTAssertTrue(t("Cherry blossoms in Kyoto").contains(.plants))
        XCTAssertTrue(t("Mount Rainier at dawn").contains(.mountains))
        XCTAssertTrue(t("富士山和樱花").isSuperset(of: [.mountains, .plants, .landscape]))
        XCTAssertTrue(t("Milky Way over the desert").isSuperset(of: [.sky, .landscape]))
        XCTAssertTrue(t("").isEmpty)
        // 容易误判的：鸟瞰不是鸟、威斯康星不是星空、海港里的海豹不是城市、Half Dome 是山不是建筑、中秋节不是秋叶
        XCTAssertFalse(t("鸟瞰克鲁斯港色彩斑斓的房屋，特内里费岛，西班牙").contains(.animals))
        XCTAssertFalse(t("铜瀑布州立公园的巴德河，威斯康星州，美国").contains(.sky))
        XCTAssertTrue(t("阿尔德兹村上空的星轨，格劳宾登州，瑞士").contains(.sky))
        XCTAssertEqual(t("Harbor seals resting on a rock"), [.animals])
        XCTAssertFalse(t("Milky Way rising above Half Dome in Yosemite").contains(.architecture))
        XCTAssertTrue(t("The dome of St. Peter's Basilica").contains(.architecture))
        XCTAssertFalse(t("Lanterns for the Mid-Autumn Festival").contains(.plants))
        XCTAssertTrue(t("Autumn colors in Vermont").contains(.plants))
        XCTAssertFalse(t("Mediterranean red sea stars").contains(.sky))
        XCTAssertTrue(t("Star trails over Ardez").contains(.sky))
    }

    // MARK: 维基共享资源

    func testCommonsSearchURL() throws {
        let url = try XCTUnwrap(WallpaperFeeds.commonsSearchURL(topic: .sky, band: WallpaperFeeds.commonsSizeBands(.portrait)[1],
                                                                limit: 30, offset: 60))
        let q = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(q["gsrsearch"], #"deepcat:"Featured pictures of astronomy" filew:3840,5999 fileh:>5999"#)
        XCTAssertEqual(q["gsrsort"], "random")
        XCTAssertEqual(q["gsrlimit"], "30")
        XCTAssertEqual(q["gsroffset"], "60")
        XCTAssertEqual(q["gsrnamespace"], "6")
        XCTAssertEqual(q["iiurlwidth"], "960")
        XCTAssertNil(WallpaperFeeds.commonsSearchURL(topic: .daily, band: "", limit: 1, offset: 0), "每日图片不是搜出来的")
        XCTAssertEqual(WallpaperFeeds.commonsSizeBands(.landscape), ["filew:>3839 fileh:>2159"])
        for topic in WallpaperTopic.commonsTopics where topic != .daily { XCTAssertNotNil(topic.commonsQuery) }
    }

    private let searchJSON = """
    {"query":{"pages":[
      {"title":"File:Big Galaxy.jpg","index":2,"imageinfo":[{"url":"https://upload.wikimedia.org/a/ab/Big_Galaxy.jpg",
        "descriptionurl":"https://commons.wikimedia.org/wiki/File:Big_Galaxy.jpg","width":11472,"height":6429,"mime":"image/jpeg",
        "thumburl":"https://upload.wikimedia.org/thumb/a/ab/Big_Galaxy.jpg/960px-Big_Galaxy.jpg?utm_source=commons.wikimedia.org&utm_campaign=imageinfo"}]},
      {"title":"File:Tall_church_interior.JPG","index":1,"imageinfo":[{"url":"https://upload.wikimedia.org/b/bc/Tall_church_interior.JPG",
        "width":3173,"height":4759,"mime":"image/jpeg","thumburl":"https://upload.wikimedia.org/thumb/b/bc/Tall_church_interior.JPG/960px-Tall_church_interior.JPG"}]},
      {"title":"File:Small.jpg","index":3,"imageinfo":[{"url":"https://u/Small.jpg","width":1920,"height":1080,"mime":"image/jpeg"}]},
      {"title":"File:Scan.tif","index":4,"imageinfo":[{"url":"https://u/Scan.tif","width":8000,"height":5000,"mime":"image/tiff"}]},
      {"title":"File:Pano.jpg","index":5,"imageinfo":[{"url":"https://u/Pano.jpg","width":20000,"height":4000,"mime":"image/jpeg"}]},
      {"title":"File:Exact.png","index":6,"imageinfo":[{"url":"https://u/Exact.png","width":3840,"height":2160,"mime":"image/png",
        "thumburl":"https://u/thumb/Exact.png/960px-Exact.png"}]}
    ]}}
    """

    func testParseCommonsImagesFiltersAndOrders() {
        let data = Data(searchJSON.utf8)
        let land = WallpaperFeeds.parseCommonsImages(data, orientation: .landscape, topic: .sky)
        XCTAssertEqual(land.map(\.id), ["commons:Big Galaxy.jpg", "commons:Exact.png"], "小图、TIFF、全景、竖图都不要；按搜索结果的顺序")
        let big = land[0]
        XCTAssertEqual(big.title, "Big Galaxy")
        XCTAssertEqual(big.thumbURL?.absoluteString, "https://upload.wikimedia.org/thumb/a/ab/Big_Galaxy.jpg/960px-Big_Galaxy.jpg", "统计参数去掉")
        XCTAssertEqual(big.fullURL?.absoluteString, "https://upload.wikimedia.org/thumb/a/ab/Big_Galaxy.jpg/3840px-Big_Galaxy.jpg", "原图太大时用 3840 宽的")
        XCTAssertEqual(big.width, 11472)
        XCTAssertTrue(big.has(.sky))
        XCTAssertEqual(land[1].fullURL?.absoluteString, "https://u/Exact.png", "原图不超过 3840 宽就用原图")
        XCTAssertEqual(WallpaperFeeds.commonsFile(of: big), "File:Big Galaxy.jpg")

        let portrait = WallpaperFeeds.parseCommonsImages(data, orientation: .portrait)
        XCTAssertEqual(portrait.map(\.id), ["commons:Tall_church_interior.JPG"])
        XCTAssertEqual(portrait[0].orientation, .portrait)
        XCTAssertEqual(portrait[0].title, "Tall church interior")
        XCTAssertEqual(WallpaperFeeds.parseCommonsImages(data, orientation: nil).count, 3)
        XCTAssertTrue(WallpaperFeeds.parseCommonsImages(Data("{}".utf8), orientation: nil).isEmpty)
    }

    func testCommonsPotdTitlesUseUTCDates() {
        let date = Date(timeIntervalSince1970: 1_797_206_400)   // 2026-12-14 00:00 UTC
        XCTAssertEqual(WallpaperFeeds.dayString(date), "2026-12-14")
        let url = WallpaperFeeds.commonsPotdURL(dates: [date, date.addingTimeInterval(-86400)])
        let titles = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "titles" }!.value!
        XCTAssertEqual(titles, "Template:Potd/2026-12-14|Template:Potd/2026-12-13")
    }

    func testParseCommonsPotd() {
        let potd = """
        {"query":{"pages":[
          {"title":"Template:Potd/2026-12-13","images":[{"title":"File:Big Galaxy.jpg"}]},
          {"title":"Template:Potd/2026-12-12","images":[{"title":"File:Tall_church_interior.JPG"}]},
          {"title":"Template:Potd/2026-12-11"}
        ]}}
        """
        let days = WallpaperFeeds.parseCommonsPotd(Data(potd.utf8))
        XCTAssertEqual(days, ["2026-12-13": "File:Big Galaxy.jpg", "2026-12-12": "File:Tall_church_interior.JPG"])
        let byFile = Dictionary(days.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        let items = WallpaperFeeds.parseCommonsImages(Data(searchJSON.utf8), orientation: nil, days: byFile)
        XCTAssertEqual(items.map(\.id), ["commons:Big Galaxy.jpg", "commons:Tall_church_interior.JPG"], "只要这些天的，新的在前")
        XCTAssertEqual(items[0].date, Date(timeIntervalSince1970: 1_797_206_400 - 86400))
        XCTAssertNil(items[0].topics)
    }

    func testParseCommonsMeta() {
        let json = """
        {"query":{"pages":[
          {"title":"File:Big Galaxy.jpg","imageinfo":[{"extmetadata":{"Artist":{"value":"<a href=\\"//x\\">NASA</a>/Lori&nbsp;Losey"},
            "LicenseShortName":{"value":"Public domain"},"ImageDescription":{"value":"\\u200b<b>草帽星系</b>  M104"}}}]},
          {"title":"File:Exact.png","imageinfo":[{"extmetadata":{"Artist":{"value":"Someone"},"ObjectName":{"value":"Exact"}}}]},
          {"title":"File:Nothing.jpg","imageinfo":[{"extmetadata":{}}]},
          {"title":"File:Missing.jpg"}
        ]}}
        """
        let meta = WallpaperFeeds.parseCommonsMeta(Data(json.utf8))
        XCTAssertEqual(meta["File:Big Galaxy.jpg"], WallpaperFeeds.CommonsMeta(title: "草帽星系 M104", credit: "NASA/Lori Losey", license: "Public domain"))
        XCTAssertEqual(meta["File:Exact.png"], WallpaperFeeds.CommonsMeta(title: "Exact", credit: "Someone", license: nil))
        XCTAssertEqual(meta["File:Nothing.jpg"], WallpaperFeeds.CommonsMeta(title: nil, credit: "", license: nil))
        XCTAssertNil(meta["File:Missing.jpg"])
    }

    func testResizedCommonsThumb() {
        XCTAssertEqual(WallpaperFeeds.resizedCommonsThumb("https://u.org/thumb/a/ab/N.jpg/640px-N.jpg", width: 960), "https://u.org/thumb/a/ab/N.jpg/960px-N.jpg")
        XCTAssertEqual(WallpaperFeeds.resizedCommonsThumb("https://u.org/thumb/a/ab/N.jpg/640px-N.jpg?utm_source=x", width: 3840), "https://u.org/thumb/a/ab/N.jpg/3840px-N.jpg")
        XCTAssertEqual(WallpaperFeeds.resizedCommonsThumb("https://u.org/a/ab/N.jpg", width: 960), "https://u.org/a/ab/N.jpg")
    }

    // MARK: 二次元（Danbooru）

    func testDanbooruURLAlwaysAllAges() throws {
        func tags(_ url: URL?) throws -> [String: String] {
            let items = try XCTUnwrap(URLComponents(url: try XCTUnwrap(url), resolvingAgainstBaseURL: false)?.queryItems)
            return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        }
        for topic in WallpaperTopic.animeTopics {
            for o in WallpaperOrientation.allCases {
                let q = try tags(WallpaperFeeds.danbooruURL(topic: topic, orientation: o, page: 1, limit: 100))
                XCTAssertTrue(q["tags"]!.hasSuffix(" rating:g " + WallpaperFeeds.danbooruSize(o)), "\(topic) 必须只要全年龄")
            }
        }
        let popular = try tags(WallpaperFeeds.danbooruURL(topic: .popular, orientation: .landscape, page: 3, limit: 100))
        XCTAssertEqual(popular["tags"], "age:<2months order:score rating:g width:>=3840 height:>=2160")
        XCTAssertEqual(popular["page"], "3")
        XCTAssertEqual(popular["limit"], "100")
        // 搜标签：不再加分类条件，竖屏的尺寸条件反过来
        let search = try tags(WallpaperFeeds.danbooruURL(topic: .landscape, tag: "  Hatsune_Miku extra", orientation: .portrait, page: 1, limit: 50))
        XCTAssertEqual(search["tags"], "hatsune_miku rating:g width:>=2160 height:>=3840")
        XCTAssertNil(WallpaperFeeds.danbooruURL(topic: .all, tag: "rating:e", orientation: .landscape, page: 1, limit: 50), "不能用搜索框改掉全年龄")
        XCTAssertNil(WallpaperFeeds.danbooruURL(topic: .mountains, orientation: .landscape, page: 1, limit: 50))
    }

    func testDanbooruSearchTag() {
        XCTAssertEqual(WallpaperFeeds.danbooruSearchTag("  -Hatsune_Miku  extra"), "hatsune_miku")
        XCTAssertEqual(WallpaperFeeds.danbooruSearchTag("~(furina_(genshin_impact))"), "furina_(genshin_impact)")
        XCTAssertEqual(WallpaperFeeds.danbooruSearchTag("re:zero_kara_hajimeru_isekai_seikatsu"), "re:zero_kara_hajimeru_isekai_seikatsu")
        XCTAssertNil(WallpaperFeeds.danbooruSearchTag("rating:e"))
        XCTAssertNil(WallpaperFeeds.danbooruSearchTag("ORDER:score"))
        XCTAssertNil(WallpaperFeeds.danbooruSearchTag("   "))

        let url = WallpaperFeeds.danbooruAutocompleteURL(" 初音 未来 ")
        let q = URLComponents(url: url!, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(q.first { $0.name == "search[query]" }?.value, "初音_未来")
        XCTAssertEqual(q.first { $0.name == "search[type]" }?.value, "tag_query")
        XCTAssertNil(WallpaperFeeds.danbooruAutocompleteURL("  "))

        let ac = #"[{"type":"tag","label":"rating:explicit","value":"rating:explicit"},{"type":"tag-other-name","value":"hatsune_miku","antecedent":"初音未来","post_count":151180}]"#
        XCTAssertEqual(WallpaperFeeds.parseDanbooruAutocomplete(Data(ac.utf8)), "hatsune_miku", "条件类的补全跳过")
        XCTAssertNil(WallpaperFeeds.parseDanbooruAutocomplete(Data("[]".utf8)))
        XCTAssertNil(WallpaperFeeds.parseDanbooruAutocomplete(Data("{}".utf8)))
    }

    private let danbooruJSON = """
    [
     {"id":101,"rating":"g","image_width":3840,"image_height":2160,"file_ext":"jpg",
      "file_url":"https://cdn.donmai.us/original/aa/bb/aabb.jpg","large_file_url":"https://cdn.donmai.us/sample/aa/bb/sample-aabb.jpg",
      "preview_file_url":"https://cdn.donmai.us/180x180/aa/bb/aabb.jpg","tag_string_general":"scenery sky cloud no_humans",
      "tag_string_artist":"some_artist_(artist)","tag_string_copyright":"original","tag_string_character":"",
      "created_at":"2026-11-19T08:44:10.759-05:00","is_deleted":false,"is_banned":false,
      "media_asset":{"variants":[{"type":"180x180","url":"https://cdn.donmai.us/180x180/aa/bb/aabb.jpg"},
        {"type":"720x720","url":"https://cdn.donmai.us/720x720/aa/bb/aabb.webp"},{"type":"original","url":"https://cdn.donmai.us/original/aa/bb/aabb.jpg"}]}},
     {"id":102,"rating":"s","image_width":3840,"image_height":2160,"file_ext":"jpg","file_url":"https://cdn.donmai.us/original/102.jpg"},
     {"id":103,"rating":"g","image_width":3840,"image_height":2160,"file_ext":"mp4","file_url":"https://cdn.donmai.us/original/103.mp4"},
     {"id":104,"rating":"g","image_width":3840,"image_height":2160,"file_ext":"webp","file_url":"https://cdn.donmai.us/original/104.webp"},
     {"id":105,"rating":"g","image_width":1920,"image_height":1080,"file_ext":"jpg","file_url":"https://cdn.donmai.us/original/105.jpg"},
     {"id":106,"rating":"g","image_width":2400,"image_height":4000,"file_ext":"png","file_url":"https://cdn.donmai.us/original/106.png",
      "large_file_url":"https://cdn.donmai.us/sample/106.jpg","tag_string_artist":"a b","tag_string_copyright":"hololive",
      "tag_string_character":"amane_kanata amane_kanata_(1st_costume) kiryu_coco hoshimachi_suisei"},
     {"id":107,"rating":"g","image_width":3840,"image_height":2160,"file_ext":"jpg","file_url":"https://cdn.donmai.us/original/107.jpg",
      "tag_string_general":"1girl cleavage solo"},
     {"id":108,"rating":"g","image_width":3840,"image_height":2160,"file_ext":"jpg"},
     {"id":109,"rating":"g","image_width":3840,"image_height":2160,"file_ext":"jpg","file_url":"https://cdn.donmai.us/original/109.jpg","is_deleted":true},
     {"id":110,"rating":"g","image_width":3840,"image_height":2160,"file_ext":"jpg","file_url":"https://cdn.donmai.us/original/110.jpg",
      "tag_string_general":"1girl greyscale monochrome solo"},
     {"id":"oops"}
    ]
    """

    func testParseDanbooruFiltersAndPicksVariants() throws {
        let data = Data(danbooruJSON.utf8)
        let land = WallpaperFeeds.parseDanbooru(data, orientation: .landscape, topic: .landscape)
        XCTAssertEqual(land.posts, 11, "格式不对的那条也算在这一页里")
        XCTAssertEqual(land.items.map(\.id), ["danbooru:101"], "非全年龄、视频、WebP、不到 4K、屏蔽标签、黑白、没有原图地址、已删除的都不要")
        let a = land.items[0]
        XCTAssertEqual(a.source, .danbooru)
        XCTAssertEqual(a.title, "原创插画")
        XCTAssertEqual(a.credit, "some artist")
        XCTAssertEqual(a.thumbURL?.absoluteString, "https://cdn.donmai.us/720x720/aa/bb/aabb.webp", "缩略图用 720 那一档")
        XCTAssertEqual(a.fullURL?.absoluteString, "https://cdn.donmai.us/original/aa/bb/aabb.jpg")
        XCTAssertEqual(a.pageURL?.absoluteString, "https://danbooru.donmai.us/posts/101")
        XCTAssertEqual(WallpaperFeeds.dayString(try XCTUnwrap(a.date)), "2026-11-19")
        XCTAssertEqual(a.width, 3840)
        XCTAssertTrue(a.has(.landscape))

        let portrait = WallpaperFeeds.parseDanbooru(data, orientation: .portrait, topic: .all).items
        XCTAssertEqual(portrait.map(\.id), ["danbooru:106"])
        XCTAssertEqual(portrait[0].orientation, .portrait)
        XCTAssertEqual(portrait[0].title, "amane kanata, kiryu coco +1 · hololive", "同一个角色的不同造型只算一个")
        XCTAssertEqual(portrait[0].credit, "a, b")
        XCTAssertEqual(portrait[0].thumbURL?.absoluteString, "https://cdn.donmai.us/sample/106.jpg", "没有 720 那一档就用 sample")
        XCTAssertNil(portrait[0].topics)

        XCTAssertEqual(WallpaperFeeds.parseDanbooru(data, orientation: nil).items.count, 2)
        let error = #"{"success":false,"error":"PostQuery::TagLimitError","message":"You cannot search for more than 2 tags at a time."}"#
        XCTAssertEqual(WallpaperFeeds.parseDanbooru(Data(error.utf8), orientation: nil).posts, 0)
    }

    func testDanbooruKeepsOneImagePerFamily() {
        func post(_ id: Int, parent: Int? = nil, pixiv: Int? = nil, source: String = "") -> String {
            """
            {"id":\(id),"rating":"g","image_width":3840,"image_height":2160,"file_ext":"jpg","file_url":"https://cdn.donmai.us/original/\(id).jpg",\
            "parent_id":\(parent.map(String.init) ?? "null"),"pixiv_id":\(pixiv.map(String.init) ?? "null"),"source":"\(source)"}
            """
        }
        let json = "[" + [
            post(1), post(2, parent: 1),                    // 子帖跟着父帖
            post(3, parent: 9), post(4, parent: 9),         // 同一个父帖下的两个子帖
            post(5, pixiv: 777), post(6, pixiv: 777),       // 同一个 pixiv 作品
            post(7, source: "https://twitter.com/Artist/status/123/photo/1"),
            post(8, source: "https://x.com/artist/status/123/photo/2?s=20"),   // 同一条推文里的另一张
            post(10, source: "https://x.com/artist/status/456"),
        ].joined(separator: ",") + "]"
        let ids = WallpaperFeeds.parseDanbooru(Data(json.utf8), orientation: .landscape).items.map(\.id)
        XCTAssertEqual(ids, ["danbooru:1", "danbooru:3", "danbooru:5", "danbooru:7", "danbooru:10"])
    }

    func testDanbooruTitles() {
        XCTAssertEqual(WallpaperFeeds.danbooruTitle(characters: "", copyrights: "genshin_impact honkai:_star_rail", id: 5),
                       "genshin impact, honkai: star rail")
        XCTAssertEqual(WallpaperFeeds.danbooruTitle(characters: "furina_(genshin_impact)", copyrights: "genshin_impact", id: 5),
                       "furina · genshin impact")
        XCTAssertEqual(WallpaperFeeds.danbooruTitle(characters: "", copyrights: "", id: 5), "Danbooru #5")
        XCTAssertEqual(item("danbooru:12582620").fileStem, "danbooru-12582620")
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

    func testLibrarySkipsItemsItCannotRead() throws {
        // 以前版本的图源（已经去掉了）、缺字段的条目跳过，其余照常读出来；旧条目没有尺寸、分类也能读
        let json = """
        {"favorites":[
          {"id":"picsum:7","source":"picsum","title":"old","credit":""},
          {"id":"bing:Old","source":"bing","title":"旧的","credit":"© x"},
          {"id":"broken"}
        ],"history":[{"id":"commons:A.jpg","source":"commons","title":"A","credit":"","width":2160,"height":3840}]}
        """
        let path = try tempDir() + "/library.json"
        try Data(json.utf8).write(to: URL(fileURLWithPath: path))
        let lib = WallpaperLibrary.load(from: path)
        XCTAssertEqual(lib.favorites.map(\.id), ["bing:Old"])
        XCTAssertNil(lib.favorites[0].width)
        XCTAssertEqual(lib.history.first?.orientation, .portrait)
    }

    func testFileStems() {
        XCTAssertEqual(item("commons:2026-12-13").fileStem, "commons-2026-12-13", "只有冒号要换就原样用")
        XCTAssertEqual(item("bing:FourGait").fileStem, "bing-FourGait")
        XCTAssertEqual(item("theme:deepSea-2-portrait").fileStem, "theme-deepSea-2-portrait")
        // 名字里有中文、空格的：带上哈希，两张不同的图不会撞名
        let a = item("commons:飞机 (1).jpg").fileStem, b = item("commons:汽车 (1).jpg").fileStem
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(a.hasPrefix("commons-"))
        XCTAssertEqual(a, item("commons:飞机 (1).jpg").fileStem, "同一个 id 每次都一样")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        XCTAssertTrue(a.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) })
        let long = item("commons:" + String(repeating: "x", count: 100)).fileStem
        XCTAssertEqual(long.count, 48 + 1 + 8)
    }

    func testFileNamesAndPrune() throws {
        let dir = try tempDir()
        let fm = FileManager.default
        let a = item("commons:2026-12-13"), fav = item("commons:fav")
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
        fm.createFile(atPath: dir + "/commons-fav-1.jpg", contents: Data([1]))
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
        XCTAssertTrue(fm.fileExists(atPath: dir + "/commons-fav-1.jpg"))
        XCTAssertTrue(fm.fileExists(atPath: dir + "/library.json"))
        XCTAssertTrue(fm.fileExists(atPath: made.last!))
        XCTAssertFalse(removed.contains(inUse))
        let left = try fm.contentsOfDirectory(atPath: dir).filter { $0 != "library.json" && !$0.hasPrefix("commons-fav") && $0 != (inUse as NSString).lastPathComponent }
        XCTAssertEqual(left.count, WallpaperLibrary.fileLimit)
    }

    // MARK: 放大预览

    func testPreviewCacheFiles() throws {
        let dir = try tempDir()
        let fm = FileManager.default
        let a = item("danbooru:1"), b = item("danbooru:12")
        XCTAssertEqual(WallpaperPreviewCache.fileName(for: a, ext: "png"), "danbooru-1.png")
        XCTAssertNil(WallpaperPreviewCache.existingFile(for: a, in: dir))
        fm.createFile(atPath: dir + "/danbooru-12.jpg", contents: Data([1]))
        XCTAssertNil(WallpaperPreviewCache.existingFile(for: a, in: dir), "danbooru-1 不能认成 danbooru-12")
        XCTAssertEqual(WallpaperPreviewCache.existingFile(for: b, in: dir), dir + "/danbooru-12.jpg")
        fm.createFile(atPath: dir + "/danbooru-1.png", contents: Data([1]))
        XCTAssertEqual(WallpaperPreviewCache.existingFile(for: a, in: dir), dir + "/danbooru-1.png")
    }

    func testPreviewCachePruneKeepsNewest() throws {
        let dir = try tempDir()
        let fm = FileManager.default
        let limit = WallpaperPreviewCache.limit
        let base = Date().addingTimeInterval(-10_000)
        var made: [String] = []
        for i in 0..<(limit + 4) {
            let p = dir + "/bing-\(i).jpg"
            fm.createFile(atPath: p, contents: Data([1]))
            try fm.setAttributes([.modificationDate: base.addingTimeInterval(Double(i))], ofItemAtPath: p)
            made.append(p)
        }
        // 子文件夹和隐藏文件不碰；刚下好的（keeping）就算最旧也留着
        try fm.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
        fm.createFile(atPath: dir + "/sub/x.jpg", contents: Data([1]))
        fm.createFile(atPath: dir + "/.DS_Store", contents: Data([1]))
        let keep = made[0]
        let removed = WallpaperPreviewCache.prune(in: dir, keeping: [keep])
        XCTAssertTrue(fm.fileExists(atPath: keep))
        XCTAssertTrue(fm.fileExists(atPath: dir + "/sub/x.jpg"))
        XCTAssertTrue(fm.fileExists(atPath: dir + "/.DS_Store"))
        XCTAssertTrue(fm.fileExists(atPath: made.last!), "最新的留着")
        XCTAssertFalse(fm.fileExists(atPath: made[1]), "最旧的删掉")
        XCTAssertEqual(removed.count, 4)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir).filter { $0.hasSuffix(".jpg") }.count, limit)
        XCTAssertEqual(WallpaperPreviewCache.prune(in: dir, keeping: [keep]), [], "没超过上限不删")
    }

    func testPreviewZoomMath() {
        XCTAssertEqual(WallpaperZoom.cappedSize(width: 3840, height: 2160, maxPixel: 4096), CGSize(width: 3840, height: 2160), "只缩不放")
        XCTAssertEqual(WallpaperZoom.cappedSize(width: 6000, height: 9000, maxPixel: 4096), CGSize(width: 2731, height: 4096))
        XCTAssertEqual(WallpaperZoom.cappedSize(width: 0, height: 10, maxPixel: 4096), .zero)
        XCTAssertEqual(WallpaperZoom.fitScale(content: CGSize(width: 1920, height: 1080), container: CGSize(width: 960, height: 900)), 0.5)
        XCTAssertEqual(WallpaperZoom.fitScale(content: CGSize(width: 1080, height: 1920), container: CGSize(width: 960, height: 960)), 0.5)
        XCTAssertEqual(WallpaperZoom.fitScale(content: .zero, container: CGSize(width: 10, height: 10)), 1)
        XCTAssertEqual(WallpaperZoom.zoomInScale(fit: 0.36, maxScale: 4), 1, "放大到原图像素")
        XCTAssertEqual(WallpaperZoom.zoomInScale(fit: 0.6, maxScale: 4), 1.2, accuracy: 1e-9, "比适合窗口至少大一倍")
        XCTAssertEqual(WallpaperZoom.zoomInScale(fit: 3, maxScale: 4), 4, "不超过上限")
    }

    func testPreviewNeighbors() {
        let list = ["a", "b", "c"].map { item("x:\($0)") }
        XCTAssertEqual(list.neighbor(of: "x:b", step: 1)?.id, "x:c")
        XCTAssertEqual(list.neighbor(of: "x:b", step: -1)?.id, "x:a")
        XCTAssertNil(list.neighbor(of: "x:c", step: 1), "最后一张往后")
        XCTAssertNil(list.neighbor(of: "x:a", step: -1), "第一张往前")
        XCTAssertNil(list.neighbor(of: "x:zz", step: 1), "不在列表里")
    }

    // MARK: 多块显示器：主屏 / 副屏、横图设到横屏、竖图设到竖屏

    /// 和开发机一样的排布：横着的 4K 主屏，右边一块转了 90° 的竖屏
    private let mainLandscape = WallpaperDisplay(key: "1", name: "HP", isMain: true, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    private let rightPortrait = WallpaperDisplay(key: "2", name: "LS27", isMain: false, frame: CGRect(x: 1920, y: -420, width: 1080, height: 1920))
    private let leftLandscape = WallpaperDisplay(key: "3", name: "Dell", isMain: false, frame: CGRect(x: -2560, y: 0, width: 2560, height: 1440))

    func testDisplayOrientationAndOrder() {
        XCTAssertEqual(mainLandscape.orientation, .landscape)
        XCTAssertEqual(rightPortrait.orientation, .portrait)
        // 主屏在前，副屏从左到右
        let ordered = WallpaperDisplays.ordered([rightPortrait, leftLandscape, mainLandscape])
        XCTAssertEqual(ordered.map(\.key), ["1", "3", "2"])
        // 只有一块副屏时不编号，两块以上按从左到右编号
        XCTAssertNil(WallpaperDisplays.secondaryIndex(of: "2", in: [mainLandscape, rightPortrait]))
        XCTAssertNil(WallpaperDisplays.secondaryIndex(of: "1", in: [mainLandscape, rightPortrait, leftLandscape]))
        XCTAssertEqual(WallpaperDisplays.secondaryIndex(of: "3", in: [mainLandscape, rightPortrait, leftLandscape]), 1)
        XCTAssertEqual(WallpaperDisplays.secondaryIndex(of: "2", in: [mainLandscape, rightPortrait, leftLandscape]), 2)
    }

    func testTargetsFollowOrientationOnAllDisplays() {
        let ds = [mainLandscape, rightPortrait]
        let all = WallpaperDisplays.all
        // 所有显示器：横图只去横屏、竖图只去竖屏
        XCTAssertEqual(WallpaperDisplays.targets(for: .landscape, selection: all, in: ds).map(\.key), ["1"])
        XCTAssertEqual(WallpaperDisplays.targets(for: .portrait, selection: all, in: ds).map(\.key), ["2"])
        // 两块都是横屏、却挑了竖图：照以前全设
        XCTAssertEqual(WallpaperDisplays.targets(for: .portrait, selection: all, in: [mainLandscape, leftLandscape]).map(\.key), ["1", "3"])
        // 选了某一块：不管横竖就那一块
        XCTAssertEqual(WallpaperDisplays.targets(for: .landscape, selection: "2", in: ds).map(\.key), ["2"])
        // 选的那块拔掉了：按所有显示器算
        XCTAssertEqual(WallpaperDisplays.targets(for: .landscape, selection: "9", in: ds).map(\.key), ["1"])
        // 只有一块屏幕
        XCTAssertEqual(WallpaperDisplays.targets(for: .portrait, selection: all, in: [mainLandscape]).map(\.key), ["1"])
        XCTAssertTrue(WallpaperDisplays.targets(for: .landscape, selection: all, in: []).isEmpty)
    }

    func testGroupsPickOnePerOrientation() {
        let ds = [rightPortrait, leftLandscape, mainLandscape]
        // 有横有竖：两组，主屏那组在前，组里按主屏、从左到右
        let groups = WallpaperDisplays.groups(selection: WallpaperDisplays.all, in: ds)
        XCTAssertEqual(groups.map(\.orientation), [.landscape, .portrait])
        XCTAssertEqual(groups.map { $0.displays.map(\.key) }, [["1", "3"], ["2"]])
        // 选了某一块：一组
        let one = WallpaperDisplays.groups(selection: "2", in: ds)
        XCTAssertEqual(one.map(\.orientation), [.portrait])
        XCTAssertEqual(one.first?.displays.map(\.key), ["2"])
        // 都是横屏：一组
        XCTAssertEqual(WallpaperDisplays.groups(selection: WallpaperDisplays.all, in: [mainLandscape, leftLandscape]).count, 1)
        XCTAssertTrue(WallpaperDisplays.groups(selection: WallpaperDisplays.all, in: []).isEmpty)
    }

    func testLayoutKeepsArrangement() {
        let ds = [mainLandscape, rightPortrait]
        let rects = WallpaperDisplays.layout(ds, in: CGSize(width: 300, height: 200))
        XCTAssertEqual(rects.count, 2)
        // 全部放得下，竖屏在主屏右边、比主屏高，比例不变
        for r in rects {
            XCTAssertGreaterThanOrEqual(r.minX, -0.001)
            XCTAssertGreaterThanOrEqual(r.minY, -0.001)
            XCTAssertLessThanOrEqual(r.maxX, 300.001)
            XCTAssertLessThanOrEqual(r.maxY, 200.001)
        }
        XCTAssertEqual(rects[1].minX, rects[0].maxX, accuracy: 0.001)
        XCTAssertGreaterThan(rects[1].height, rects[1].width)
        XCTAssertEqual(rects[0].width / rects[0].height, 1920.0 / 1080.0, accuracy: 0.001)
        // 主屏顶边比竖屏顶边低（全局坐标 y 往上，画的时候 y 往下）
        XCTAssertGreaterThan(rects[0].minY, rects[1].minY)
        XCTAssertTrue(WallpaperDisplays.layout([], in: CGSize(width: 300, height: 200)).isEmpty)
    }
}
