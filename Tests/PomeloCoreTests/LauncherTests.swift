import XCTest
@testable import PomeloCore

/// 启动器的纯逻辑：排序规则链、使用分（frecency）、快捷链接、网址识别、应用名字、键码、文件搜索长度、退出所有应用
final class LauncherRankingTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day: TimeInterval = 86_400

    private func candidate(_ id: String, _ title: String, query: String, keys: [String]? = nil,
                           isApp: Bool = false, aliases: [String] = []) -> LauncherRanking.Candidate? {
        let q = SearchMatcher.Query(query)
        guard let m = SearchMatcher.match(q, keys: keys ?? SearchMatcher.keys(for: [title])) else { return nil }
        return LauncherRanking.Candidate(id: id, title: title, isApp: isApp, aliases: aliases, match: m)
    }

    private func order(_ items: [LauncherRanking.Candidate?], _ query: String, _ memory: LauncherMemory = LauncherMemory(),
                       at date: Date? = nil) -> [String] {
        LauncherRanking.sorted(items.compactMap { $0 }, query: SearchMatcher.Query(query), memory: memory, now: date ?? t0).map(\.id)
    }

    // MARK: 使用分

    func testFrecencyHalvesEveryTenDaysAndAddsHundredPerUse() {
        var m = LauncherMemory()
        m.record("app:a", query: "", at: t0)
        XCTAssertEqual(m.score("app:a", at: t0), 100, accuracy: 0.001)
        XCTAssertEqual(m.score("app:a", at: t0.addingTimeInterval(10 * day)), 50, accuracy: 0.001)
        XCTAssertEqual(m.score("app:a", at: t0.addingTimeInterval(20 * day)), 25, accuracy: 0.001)
        // 10 天后再用一次：50 + 100
        m.record("app:a", query: "", at: t0.addingTimeInterval(10 * day))
        XCTAssertEqual(m.score("app:a", at: t0.addingTimeInterval(10 * day)), 150, accuracy: 0.001)
        XCTAssertEqual(m.score("app:never", at: t0), 0)
        XCTAssertFalse(m.hasUsed("app:never"))
        XCTAssertTrue(m.hasUsed("app:a"))
    }

    func testAnchorOrderMatchesScoreWithoutKnowingTheTime() {
        var m = LauncherMemory()
        // 很久以前用了 5 次 vs 昨天用了 1 次
        for _ in 0..<5 { m.record("old", query: "", at: t0) }
        m.record("new", query: "", at: t0.addingTimeInterval(40 * day))
        let now = t0.addingTimeInterval(41 * day)
        XCTAssertGreaterThan(m.score("new", at: now), m.score("old", at: now))
        XCTAssertGreaterThan(m.anchor("new"), m.anchor("old"))
        XCTAssertEqual(m.mostUsed(limit: 1), ["new"])
        XCTAssertEqual(m.anchor("missing"), -.infinity)
    }

    func testRememberedQueriesExpireAfterSeventeenDaysAndKeepLastThree() {
        var m = LauncherMemory()
        m.record("app:term", query: "Termi", at: t0)
        var r = m.remembered("app:term", query: SearchMatcher.Query("termi"), at: t0.addingTimeInterval(16 * day))
        XCTAssertTrue(r.exact)
        r = m.remembered("app:term", query: SearchMatcher.Query("te"), at: t0.addingTimeInterval(16 * day))
        XCTAssertTrue(r.prefix)
        XCTAssertFalse(r.exact)
        r = m.remembered("app:term", query: SearchMatcher.Query("termi"), at: t0.addingTimeInterval(18 * day))
        XCTAssertFalse(r.exact)
        XCTAssertFalse(r.prefix)

        for (i, q) in ["a", "b", "c", "d"].enumerated() { m.record("app:x", query: q, at: t0.addingTimeInterval(Double(i))) }
        let now = t0.addingTimeInterval(10)
        XCTAssertFalse(m.remembered("app:x", query: SearchMatcher.Query("a"), at: now).exact, "只记最近 3 次")
        XCTAssertTrue(m.remembered("app:x", query: SearchMatcher.Query("d"), at: now).exact)
        // 空查询不记
        m.record("app:y", query: "  ", at: t0)
        XCTAssertFalse(m.remembered("app:y", query: SearchMatcher.Query(""), at: t0).exact)
    }

    func testMigratesOldUsageCounts() {
        let m = LauncherMemory.migrated(from: ["app:a": (count: 3, last: t0), "app:b": (count: 0, last: t0)])
        XCTAssertEqual(m.score("app:a", at: t0), 300, accuracy: 0.01)
        XCTAssertEqual(m.score("app:a", at: t0.addingTimeInterval(10 * day)), 150, accuracy: 0.01)
        XCTAssertFalse(m.hasUsed("app:b"))
    }

    func testMemoryRoundTripsThroughJSON() throws {
        var m = LauncherMemory()
        m.record("app:a", query: "abc", at: t0)
        let decoded = try JSONDecoder().decode(LauncherMemory.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(decoded, m)
    }

    // MARK: 规则链

    func testAliasBeatsExactTitle() {
        let link = candidate("ql:baidu", "百度", query: "bd", keys: SearchMatcher.keys(for: ["百度", "bd"]), aliases: ["bd"])
        let app = candidate("app:bd", "BD", query: "bd", isApp: true)
        XCTAssertEqual(order([app, link], "bd"), ["ql:baidu", "app:bd"])
    }

    func testExactTitleBeatsRememberedQuery() {
        var m = LauncherMemory()
        for _ in 0..<5 { m.record("app:notion", query: "notes", at: t0) }
        let notes = candidate("app:notes", "Notes", query: "notes", isApp: true)
        let notion = candidate("app:notion", "Notion Notes Helper", query: "notes", isApp: true)
        XCTAssertEqual(order([notion, notes], "notes", m), ["app:notes", "app:notion"])
    }

    func testRememberedExactQueryBeatsMatchQualityAndFrecency() {
        var m = LauncherMemory()
        // TextEdit 用得多，但上次输入“te”选的是 Terminal
        for _ in 0..<10 { m.record("app:textedit", query: "", at: t0) }
        m.record("app:terminal", query: "te", at: t0)
        let textEdit = candidate("app:textedit", "TextEdit", query: "te", isApp: true)
        let terminal = candidate("app:terminal", "Terminal", query: "te", isApp: true)
        XCTAssertEqual(order([textEdit, terminal], "te", m), ["app:terminal", "app:textedit"])
    }

    func testRememberedPrefixQuery() {
        var m = LauncherMemory()
        for _ in 0..<10 { m.record("app:textedit", query: "", at: t0) }
        // 上次输入“termi”找到 Terminal，现在才输入到“te”
        m.record("app:terminal", query: "termi", at: t0)
        let textEdit = candidate("app:textedit", "TextEdit", query: "te", isApp: true)
        let terminal = candidate("app:terminal", "Terminal", query: "te", isApp: true)
        XCTAssertEqual(order([textEdit, terminal], "te", m), ["app:terminal", "app:textedit"])
        // 17 天后不再算
        XCTAssertEqual(order([textEdit, terminal], "te", m, at: t0.addingTimeInterval(18 * day)), ["app:textedit", "app:terminal"])
    }

    func testMatchQualityBeforeFrecency() {
        var m = LauncherMemory()
        for _ in 0..<20 { m.record("app:vscode", query: "", at: t0) }
        // “code”：开头一致（Code Helper）比单词开头（Visual Studio Code）好，哪怕后者用得多
        let helper = candidate("app:helper", "Code Helper", query: "code", isApp: true)
        let vscode = candidate("app:vscode", "Visual Studio Code", query: "code", isApp: true)
        XCTAssertEqual(order([vscode, helper], "code", m), ["app:helper", "app:vscode"])
    }

    func testFrecencyWithinSameQualityBeatsShorterName() {
        var m = LauncherMemory()
        m.record("app:safari", query: "", at: t0)
        // 都是开头一致；Safari 用过，排在名字更短的 Sam 前面
        let sam = candidate("app:sam", "Sam", query: "sa", isApp: true)
        let safari = candidate("app:safari", "Safari", query: "sa", isApp: true)
        XCTAssertEqual(order([sam, safari], "sa", m), ["app:safari", "app:sam"])
        // 都没用过：得分高（名字短）的在前
        XCTAssertEqual(order([safari, sam], "sa"), ["app:sam", "app:safari"])
    }

    func testAppsFirstThenTitleOnTies() {
        let cmd = candidate("sys:lock", "Lock", query: "lo")
        let app = candidate("app:lock", "Lock", query: "lo", isApp: true)
        XCTAssertEqual(order([cmd, app], "lo"), ["app:lock", "sys:lock"])
        let b = candidate("sys:b", "Lob", query: "lo")
        let a = candidate("sys:a", "Loa", query: "lo")
        XCTAssertEqual(order([b, a], "lo"), ["sys:a", "sys:b"])
    }

    func testEmptyQueryOrdersByFrecency() {
        var m = LauncherMemory()
        m.record("b", query: "", at: t0)
        m.record("b", query: "", at: t0)
        m.record("a", query: "", at: t0)
        let items = ["a", "b", "c"].map { LauncherRanking.Candidate(id: $0, title: $0, match: SearchMatcher.Match(score: 0, quality: 0)) }
        XCTAssertEqual(LauncherRanking.sorted(items, query: SearchMatcher.Query(""), memory: m, now: t0).map(\.id), ["b", "a", "c"])
    }

    // MARK: 匹配程度

    func testMatchQuality() {
        let keys = SearchMatcher.keys(for: ["微信", "WeChat"])
        func quality(_ q: String) -> Int? { SearchMatcher.match(SearchMatcher.Query(q), keys: keys)?.quality }
        XCTAssertEqual(quality("微信"), 5)
        XCTAssertEqual(quality("wechat"), 5)
        XCTAssertEqual(quality("wei"), 4)
        XCTAssertEqual(quality("xin"), 3)
        XCTAssertEqual(quality("chat"), 2)
        XCTAssertEqual(quality("wct"), 1)
        XCTAssertNil(quality("qq"))
        XCTAssertEqual(quality(""), 0)
        // score 和以前一样
        XCTAssertEqual(SearchMatcher.score("微信", keys: keys), 1000)
    }
}

final class QuicklinkTests: XCTestCase {
    func testArgumentIsPercentEncoded() {
        let link = Quicklink(name: "Test", url: "https://example.com/s?q={argument}&x=1")
        XCTAssertTrue(link.takesArgument)
        XCTAssertEqual(link.url(for: "a b&c=d#e/f?g+h")?.absoluteString,
                       "https://example.com/s?q=a%20b%26c%3Dd%23e%2Ff%3Fg%2Bh&x=1")
        XCTAssertEqual(link.url(for: "天气")?.absoluteString, "https://example.com/s?q=%E5%A4%A9%E6%B0%94&x=1")
        XCTAssertEqual(link.url(for: "  trimmed  ")?.absoluteString, "https://example.com/s?q=trimmed&x=1")
        XCTAssertEqual(WebQuery.percentEncode("A-z_0.9~"), "A-z_0.9~")
    }

    func testHomeURLAndBookmarks() {
        let search = Quicklink(name: "GitHub", url: "https://github.com/search?q={argument}&type=repositories")
        XCTAssertEqual(search.homeURL?.absoluteString, "https://github.com/")
        let local = Quicklink(name: "Local", url: "http://localhost:8080/find?q={argument}")
        XCTAssertEqual(local.homeURL?.absoluteString, "http://localhost:8080/")
        let bookmark = Quicklink(name: "Docs", url: "https://example.com/docs")
        XCTAssertFalse(bookmark.takesArgument)
        XCTAssertEqual(bookmark.homeURL?.absoluteString, "https://example.com/docs")
        XCTAssertNil(Quicklink(name: "Bad", url: "not a url {argument}").homeURL)
        XCTAssertNil(Quicklink(name: "Empty", url: "  ").homeURL)
        XCTAssertNil(WebQuery.expand("https:///nohost?q={argument}", argument: "x"))
    }

    func testPresets() {
        let presets = Quicklink.presets
        XCTAssertEqual(presets.count, 6)
        XCTAssertTrue(presets.allSatisfy { $0.takesArgument && $0.fallback && !$0.keyword.isEmpty })
        XCTAssertEqual(Set(presets.map(\.keyword)).count, presets.count, "关键词不能重复")
        for p in presets {
            XCTAssertEqual(p.url(for: "hello world")?.scheme, "https", p.name)
            XCTAssertTrue(p.url(for: "hello world")?.absoluteString.contains("hello%20world") == true, p.name)
        }
    }

    func testSplitKeyword() {
        XCTAssertEqual(WebQuery.splitKeyword("bd 天气 北京")?.keyword, "bd")
        XCTAssertEqual(WebQuery.splitKeyword("bd 天气 北京")?.rest, "天气 北京")
        XCTAssertEqual(WebQuery.splitKeyword("  gh   swift  ")?.rest, "swift")
        XCTAssertNil(WebQuery.splitKeyword("bd"))
        XCTAssertNil(WebQuery.splitKeyword("bd   "))
    }

    func testURLDetection() {
        func url(_ s: String) -> String? { WebQuery.url(from: s)?.absoluteString }
        XCTAssertEqual(url("https://example.com/a?b=c"), "https://example.com/a?b=c")
        XCTAssertEqual(url("github.com"), "https://github.com")
        XCTAssertEqual(url("github.com/apple/swift"), "https://github.com/apple/swift")
        XCTAssertEqual(url("www.example.com.cn"), "https://www.example.com.cn")
        XCTAssertEqual(url("localhost:3000"), "http://localhost:3000")
        XCTAssertEqual(url("localhost:3000/api"), "http://localhost:3000/api")
        XCTAssertEqual(url("192.168.1.1:8080/x"), "http://192.168.1.1:8080/x")
        XCTAssertEqual(url("  example.io  "), "https://example.io")
        // 不是网址
        for s in ["readme.md", "main.swift", "hello world", "a@b.com", "user@example.com", ".hidden", "/usr/bin", "1.2.3",
                  "999.1.1.1", "example", "example.notatld", "example.com:99999", "example.com:abc", "http://", "微信", "", "-a.com"] {
            XCTAssertNil(WebQuery.url(from: s), s)
        }
    }
}

final class AppNamesTests: XCTestCase {
    func testLanguageCodes() {
        XCTAssertEqual(AppNames.languageCode("zh_CN"), "zh")
        XCTAssertEqual(AppNames.languageCode("zh-Hant-TW"), "zh")
        XCTAssertEqual(AppNames.languageCode("en_GB"), "en")
        XCTAssertEqual(AppNames.wantedLanguages(preferred: ["fr-FR", "zh-Hans-CN"]), ["en", "zh", "fr"])
    }

    func testLoctableNamesSkipMetadataAndUnwantedLanguages() {
        let table: [String: Any] = [
            "LocProvenance": ["zh_CN": "1", "en": "1"],
            "zh_CN": ["CFBundleDisplayName": "计算器", "CFBundleName": "计算器"],
            "en": ["CFBundleDisplayName": "Calculator"],
            "fr": ["CFBundleDisplayName": "Calculette"],
            "ja": ["CFBundleDisplayName": "計算機"],
        ]
        let names = AppNames.loctableNames(table, languages: ["en", "zh"])
        XCTAssertEqual(AppNames.unique(names), ["Calculator", "计算器"])
        XCTAssertTrue(AppNames.loctableNames(table, languages: ["fr"]).contains("Calculette"))
    }

    func testAlternateNamesLiteralAndLocalized() {
        let info: [String: Any] = ["CFBundleAlternateNames": ["System Preferences", "ALTERNATE_NAME_1"]]
        let alt = AppNames.alternateNames(info)
        XCTAssertEqual(alt.names, ["System Preferences"])
        XCTAssertEqual(alt.keys, ["ALTERNATE_NAME_1"])
        let table: [String: Any] = [
            "zh_CN": ["CFBundleDisplayName": "系统设置", "ALTERNATE_NAME_1": "系统偏好设置"],
            "en": ["CFBundleDisplayName": "System Settings", "ALTERNATE_NAME_1": "System Preferences"],
        ]
        let names = AppNames.unique(AppNames.loctableNames(table, languages: ["en", "zh"], alternateKeys: alt.keys))
        XCTAssertEqual(Set(names), ["System Settings", "System Preferences", "系统设置", "系统偏好设置"])
        // loctable 里直接写的本地化旧名字（字符串或数组）
        XCTAssertEqual(AppNames.names(inStrings: ["CFBundleAlternateNames": "日历"]), ["日历"])
        XCTAssertEqual(AppNames.names(inStrings: ["CFBundleAlternateNames": ["iCal", ""]]), ["iCal"])
        XCTAssertEqual(AppNames.alternateNames(["CFBundleAlternateNames": "iCal"]).names, ["iCal"])
    }

    func testLooksLikeIdentifier() {
        for s in ["PowerPreferences", "DateAndTime Extension", "CoverageSettingPane_macOS", "HeadphoneSettingsExtension", "LoginItems"] {
            XCTAssertTrue(AppNames.looksLikeIdentifier(s), s)
        }
        for s in ["Sound", "Wi‑Fi", "VPN", "iCloud", "Touch ID & Password", "Bluetooth", "声音", "Apple ID"] {
            XCTAssertFalse(AppNames.looksLikeIdentifier(s), s)
        }
    }

    func testSettingsPane() {
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.apple.Sound-Settings.extension",
            "CFBundleName": "SoundSettings",
            "EXAppExtensionAttributes": [
                "EXExtensionPointIdentifier": AppNames.settingsExtensionPoint,
                "SettingsExtensionAttributes": ["allowsXAppleSystemPreferencesURLScheme": true],
            ],
        ]
        let loctable: [String: Any] = ["zh_CN": ["CFBundleDisplayName": "声音"], "en": ["CFBundleDisplayName": "Sound"]]
        let pane = AppNames.settingsPane(info: info, loctable: loctable, languages: ["en", "zh"])
        XCTAssertEqual(pane?.bundleID, "com.apple.Sound-Settings.extension")
        XCTAssertEqual(pane?.names, ["Sound", "声音"])
        XCTAssertEqual(AppNames.settingsURL(bundleID: "com.apple.Sound-Settings.extension")?.absoluteString,
                       "x-apple.systempreferences:com.apple.Sound-Settings.extension")

        // 没有像样的名字：用补充的名字；补充的也没有就不要
        XCTAssertNil(AppNames.settingsPane(info: info, loctable: nil, languages: ["en"]))
        XCTAssertEqual(AppNames.settingsPane(info: info, loctable: nil, languages: ["en"], extraNames: ["Battery"])?.names, ["Battery"])

        // 不允许用链接打开的、不是设置面板的扩展
        var closed = info
        closed["EXAppExtensionAttributes"] = ["EXExtensionPointIdentifier": AppNames.settingsExtensionPoint]
        XCTAssertNil(AppNames.settingsPane(info: closed, loctable: loctable, languages: ["en"]))
        var other = info
        other["EXAppExtensionAttributes"] = ["EXExtensionPointIdentifier": "com.apple.widgetkit-extension"]
        XCTAssertNil(AppNames.settingsPane(info: other, loctable: loctable, languages: ["en"]))
    }
}

final class LauncherRulesTests: XCTestCase {
    func testKeyCodeFallbackAndLayouts() {
        // 查不到布局：QWERTY 的 V
        XCTAssertEqual(KeyCodeLookup.keyCode(for: "v") { _, _ in nil }, KeyCodeLookup.ansiV)
        // Dvorak：V 在 QWERTY 的“.”键（47）
        let dvorak: (UInt16, Bool) -> String? = { code, _ in code == 47 ? "v" : (code == 9 ? "k" : "x") }
        XCTAssertEqual(KeyCodeLookup.keyCode(for: "v", translate: dvorak), 47)
        // “Dvorak – QWERTY ⌘”：按着 ⌘ 时是 QWERTY，优先用它
        let dvorakQwertyCmd: (UInt16, Bool) -> String? = { code, command in
            if command { return code == 9 ? "v" : "x" }
            return code == 47 ? "v" : "x"
        }
        XCTAssertEqual(KeyCodeLookup.keyCode(for: "v", translate: dvorakQwertyCmd), 9)
        // 大写也算
        XCTAssertEqual(KeyCodeLookup.keyCode(for: "v") { code, _ in code == 30 ? "V" : nil }, 30)
        XCTAssertEqual(KeyCodeLookup.keyCode(for: "v", fallback: 99) { _, _ in nil }, 99)
    }

    func testFileSearchMinimumLength() {
        XCTAssertFalse(FileSearchRule.shouldSearch(""))
        XCTAssertFalse(FileSearchRule.shouldSearch("a"))
        XCTAssertFalse(FileSearchRule.shouldSearch("ab"))
        XCTAssertFalse(FileSearchRule.shouldSearch("  ab  "))
        XCTAssertTrue(FileSearchRule.shouldSearch("abc"))
        XCTAssertFalse(FileSearchRule.shouldSearch("微"))
        XCTAssertTrue(FileSearchRule.shouldSearch("微信"))
        XCTAssertTrue(FileSearchRule.shouldSearch("a微"))
        XCTAssertTrue(FileSearchRule.shouldSearch("あい"))
        XCTAssertTrue(FileSearchRule.shouldSearch("한국"))
        XCTAssertEqual(FileSearchRule.minimumLength(for: "abc"), 3)
        XCTAssertEqual(FileSearchRule.minimumLength(for: "报告"), 2)
    }

    func testQuitAllNeverQuitsOwnAppFinderOrProtectedSoftware() {
        let own = "com.example.ownapp"
        XCTAssertTrue(QuitPolicy.canQuit(bundleID: "com.apple.Safari", name: "Safari", ownBundleID: own))
        XCTAssertTrue(QuitPolicy.canQuit(bundleID: "com.apple.TextEdit", name: nil, ownBundleID: own))
        XCTAssertFalse(QuitPolicy.canQuit(bundleID: own, name: "Own", ownBundleID: own))
        XCTAssertFalse(QuitPolicy.canQuit(bundleID: Brand.bundleID, name: nil, ownBundleID: own))
        XCTAssertFalse(QuitPolicy.canQuit(bundleID: "com.apple.finder", name: "Finder", ownBundleID: own))
        XCTAssertFalse(QuitPolicy.canQuit(bundleID: "com.apple.Finder", name: "访达", ownBundleID: own))
        XCTAssertFalse(QuitPolicy.canQuit(bundleID: nil, name: nil, ownBundleID: own))
        // 安全软件、VPN、输入法（按 bundle id 或名字）
        XCTAssertFalse(QuitPolicy.canQuit(bundleID: "com.microsoft.wdav", name: "Microsoft Defender", ownBundleID: own))
        XCTAssertFalse(QuitPolicy.canQuit(bundleID: "com.tencent.inputmethod.wetype", name: "WeType", ownBundleID: own))
        XCTAssertFalse(QuitPolicy.canQuit(bundleID: "com.example.vpn", name: "FeiLian", ownBundleID: own))
        XCTAssertFalse(QuitPolicy.canQuit(bundleID: "com.example.vpn2", name: "CorpLink", ownBundleID: own))
    }
}
