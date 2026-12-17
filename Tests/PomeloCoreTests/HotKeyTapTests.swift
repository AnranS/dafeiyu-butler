import CoreGraphics
import XCTest
@testable import PomeloCore

/// 快捷键优先：哪些按键吞掉、哪些放行、什么时候触发
final class HotKeyTapTests: XCTestCase {
    let space: UInt16 = 49, v: UInt16 = 9, a: UInt16 = 0
    var combos: [HotKeyTap.Combo: UInt32] {
        [HotKeyTap.Combo(keyCode: space, modifiers: HotKeyTap.Modifier.option): 1,
         HotKeyTap.Combo(keyCode: v, modifiers: HotKeyTap.Modifier.command | HotKeyTap.Modifier.shift): 2]
    }

    func testModifiers() {
        XCTAssertEqual(HotKeyTap.modifiers([.maskAlternate]), HotKeyTap.Modifier.option)
        XCTAssertEqual(HotKeyTap.modifiers([.maskCommand, .maskShift]), HotKeyTap.Modifier.command | HotKeyTap.Modifier.shift)
        // 大写锁定、fn、数字小键盘这些不算
        XCTAssertEqual(HotKeyTap.modifiers([.maskAlternate, .maskAlphaShift, .maskSecondaryFn, .maskNumericPad]), HotKeyTap.Modifier.option)
        XCTAssertEqual(HotKeyTap.modifiers([]), 0)
    }

    func testPressReleaseAndRepeat() {
        // 按下：触发并吞掉
        var (d, swallowed) = HotKeyTap.decide(isDown: true, keyCode: space, flags: [.maskAlternate], isRepeat: false, combos: combos, swallowed: [])
        XCTAssertEqual(d, .fire(1))
        XCTAssertEqual(swallowed, [space])
        // 按住不放的连发：吞掉，不再触发
        (d, swallowed) = HotKeyTap.decide(isDown: true, keyCode: space, flags: [.maskAlternate], isRepeat: true, combos: combos, swallowed: swallowed)
        XCTAssertEqual(d, .swallow)
        // 松开：也吞掉（就算 ⌥ 先松开了）
        (d, swallowed) = HotKeyTap.decide(isDown: false, keyCode: space, flags: [], isRepeat: false, combos: combos, swallowed: swallowed)
        XCTAssertEqual(d, .swallow)
        XCTAssertTrue(swallowed.isEmpty)
        // 再松开一次（不是我们吞掉的）：放行
        (d, swallowed) = HotKeyTap.decide(isDown: false, keyCode: space, flags: [], isRepeat: false, combos: combos, swallowed: swallowed)
        XCTAssertEqual(d, .pass)
    }

    func testOtherKeysPassThrough() {
        // 不带修饰键的空格、多带了修饰键的、别的键：一律放行，打字不受影响
        let cases: [(UInt16, CGEventFlags)] = [
            (space, CGEventFlags()), (space, CGEventFlags([.maskAlternate, .maskShift])), (space, CGEventFlags.maskCommand),
            (a, CGEventFlags.maskAlternate), (v, CGEventFlags.maskCommand),
        ]
        for (code, flags) in cases {
            let (d, s) = HotKeyTap.decide(isDown: true, keyCode: code, flags: flags, isRepeat: false, combos: combos, swallowed: [])
            XCTAssertEqual(d, HotKeyTap.Decision.pass, "\(code) \(flags.rawValue)")
            XCTAssertTrue(s.isEmpty)
            XCTAssertEqual(HotKeyTap.decide(isDown: false, keyCode: code, flags: flags, isRepeat: false, combos: combos, swallowed: []).0,
                           HotKeyTap.Decision.pass)
        }
        XCTAssertEqual(HotKeyTap.decide(isDown: true, keyCode: v, flags: [.maskCommand, .maskShift, .maskAlphaShift], isRepeat: false,
                                        combos: combos, swallowed: []).0, .fire(2))
        // 什么都没登记（录制新快捷键的时候）：全部放行
        XCTAssertEqual(HotKeyTap.decide(isDown: true, keyCode: space, flags: [.maskAlternate], isRepeat: false, combos: [:], swallowed: []).0, .pass)
    }

    func testReleasedModifierThenSameKeyIsNotStuck() {
        // ⌥空格按下（吞掉）→ 松开 ⌥ → 空格还按着又连发：已经不是组合了，放行，并且不再记着它
        var (_, swallowed) = HotKeyTap.decide(isDown: true, keyCode: space, flags: [.maskAlternate], isRepeat: false, combos: combos, swallowed: [])
        let d: HotKeyTap.Decision
        (d, swallowed) = HotKeyTap.decide(isDown: true, keyCode: space, flags: [], isRepeat: true, combos: combos, swallowed: swallowed)
        XCTAssertEqual(d, .pass)
        XCTAssertTrue(swallowed.isEmpty)
    }
}
