import Foundation
import XCTest
@testable import PomeloCore

final class L10nTests: XCTestCase {
    func testPlainLiteralKeepsTextAsKey() {
        let k: L10nKey = "已释放 100%"
        XCTAssertEqual(k.key, "已释放 100%")
        XCTAssertTrue(k.args.isEmpty)
    }

    func testInterpolationsBecomeObjectPlaceholdersAndPercentIsEscaped() {
        let name = "Xcode", n = 42
        let k: L10nKey = "\(name) 占用 \(n)%"
        XCTAssertEqual(k.key, "%@ 占用 %@%%")
        XCTAssertEqual(k.args, ["Xcode", "42"])
    }

    func testSourceTextIsUsedWithoutTranslation() {
        // 单元测试里没有英文翻译表：返回中文原文，插值照常填进去，原文里的 % 不受影响
        XCTAssertFalse(L10n.isEnglish)
        let n = 3
        XCTAssertEqual(L("共 \(n) 个，完成 100%"), "共 3 个，完成 100%")
        XCTAssertEqual(L("100%"), "100%")
        XCTAssertEqual(LKey("清空废纸篓"), "清空废纸篓")
    }

    func testTranslationCanReorderPlaceholders() {
        let a = "微信", b = "2 GB"
        let k: L10nKey = "\(a) 占用 \(b)"
        let table = ["%@ 占用 %@": "%2$@ used by %1$@"]
        XCTAssertEqual(k.resolved { table[$0] ?? $0 }, "2 GB used by 微信")
    }

    func testStoredKeyNamesAreTranslatedOnlyForDisplay() {
        XCTAssertEqual(KeyNames.localized("⌘空格"), "⌘空格")
        XCTAssertEqual(KeyNames.localized("⌥键 105"), "⌥键 105")
    }

    /// en.lproj 里的每条译文：占位符的类型、个数和 %% 都要和原文一致，否则 String(format:) 会出错
    func testEnglishTranslationsKeepPlaceholders() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Localization/en.lproj/Localizable.strings")
        let dict = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], "读不了 \(url.path)")
        XCTAssertGreaterThan(dict.count, 1000)
        let spec = try NSRegularExpression(pattern: #"%(?:(\d+)\$)?([-+ #0]*\d*(?:\.\d+)?(?:ll|l|h)?[@dDuUxXoOfeEgGcCsSpaA])|%%"#)
        func parse(_ s: String) -> (types: [String], percents: Int) {
            var numbered: [(Int, String)] = [], plain: [String] = [], percents = 0
            for m in spec.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                let all = (s as NSString).substring(with: m.range)
                if all == "%%" { percents += 1; continue }
                let type = (s as NSString).substring(with: m.range(at: 2))
                if m.range(at: 1).location != NSNotFound {
                    numbered.append((Int((s as NSString).substring(with: m.range(at: 1)))!, type))
                } else {
                    plain.append(type)
                }
            }
            return (plain + numbered.sorted { $0.0 < $1.0 }.map(\.1), percents)
        }
        for (key, value) in dict {
            let k = parse(key), v = parse(value)
            XCTAssertEqual(k.types, v.types, "占位符不一致：\(key) → \(value)")
            XCTAssertEqual(k.percents, v.percents, "%% 个数不一致：\(key) → \(value)")
            XCTAssertNil(value.range(of: #"[\x{4e00}-\x{9fff}]"#, options: .regularExpression), "译文里还有中文：\(key) → \(value)")
        }
    }
}
