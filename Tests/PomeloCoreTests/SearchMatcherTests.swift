import XCTest
@testable import PomeloCore

final class SearchMatcherTests: XCTestCase {
    func testPinyinAndInitials() {
        let keys = SearchMatcher.keys(for: ["微信", "WeChat"])
        XCTAssertTrue(keys.contains("wei xin"))
        XCTAssertTrue(keys.contains("weixin"))
        XCTAssertTrue(keys.contains("wx"))
        for q in ["微信", "微", "wx", "weixin", "wei xin", "wech", "WeChat"] {
            XCTAssertNotNil(SearchMatcher.score(q, keys: keys), "“\(q)” 应该能找到微信")
        }
        XCTAssertNil(SearchMatcher.score("qq", keys: keys))
    }

    func testMixedChineseAndLatin() {
        let keys = SearchMatcher.keys(for: ["QQ音乐"])
        XCTAssertNotNil(SearchMatcher.score("qqyl", keys: keys))
        XCTAssertNotNil(SearchMatcher.score("qyl", keys: keys))
        XCTAssertNotNil(SearchMatcher.score("qqyinle", keys: keys))
        XCTAssertNotNil(SearchMatcher.score("音乐", keys: keys))
    }

    func testWordInitialsAndCamelCase() {
        XCTAssertNotNil(SearchMatcher.score("vsc", keys: SearchMatcher.keys(for: ["Visual Studio Code"])))
        XCTAssertNotNil(SearchMatcher.score("code", keys: SearchMatcher.keys(for: ["Visual Studio Code"])))
        XCTAssertNotNil(SearchMatcher.score("am", keys: SearchMatcher.keys(for: ["ActivityMonitor"])))
    }

    func testRankingPrefersPrefixOverSubsequence() {
        let safari = SearchMatcher.keys(for: ["Safari"])
        let sf = SearchMatcher.keys(for: ["Screen Sharing Folder"])
        let a = SearchMatcher.score("saf", keys: safari)!
        let b = SearchMatcher.score("saf", keys: sf) ?? 0
        XCTAssertGreaterThan(a, b)
        XCTAssertEqual(SearchMatcher.score("safari", keys: safari), 1000)
    }

    func testCaseAndDiacriticsInsensitive() {
        let keys = SearchMatcher.keys(for: ["Café Notes"])
        XCTAssertNotNil(SearchMatcher.score("CAFE", keys: keys))
        XCTAssertNotNil(SearchMatcher.score("cn", keys: keys))
    }

    func testEmptyQueryMatchesEverything() {
        XCTAssertEqual(SearchMatcher.score("  ", keys: ["anything"]), 0)
    }
}
