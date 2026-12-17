import AppKit
import XCTest
@testable import PomeloCore

final class DisplayTests: XCTestCase {
    func testDDCPackets() {
        // 读取亮度：长度 0x82、操作码 0x01、VCP 0x10、校验 = 0x6E ^ 前面所有字节
        XCTAssertEqual(DDCPacket.get(0x10), [0x82, 0x01, 0x10, 0x6E ^ 0x82 ^ 0x01 ^ 0x10])
        // 设置亮度 50：长度 0x84、操作码 0x03、VCP、高位、低位、校验（种子 0x6E ^ 0x51）
        let set = DDCPacket.set(0x10, 50)
        XCTAssertEqual(Array(set.prefix(5)), [0x84, 0x03, 0x10, 0x00, 0x32])
        XCTAssertEqual(set[5], 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 0x32)
        XCTAssertEqual(Array(DDCPacket.set(0x12, 300).prefix(5)), [0x84, 0x03, 0x12, 0x01, 0x2C])
    }

    private func reply(code: UInt8, current: Int, max: Int, result: UInt8 = 0) -> [UInt8] {
        var r: [UInt8] = [0x6E, 0x88, 0x02, result, code, 0x00, UInt8(max >> 8), UInt8(max & 0xFF), UInt8(current >> 8), UInt8(current & 0xFF), 0]
        r[10] = r[0..<10].reduce(0x50, ^)
        return r
    }

    func testDDCReplyParsing() {
        let ok = DDCPacket.parse(reply(code: 0x10, current: 25, max: 100), code: 0x10)
        XCTAssertEqual(ok?.current, 25)
        XCTAssertEqual(ok?.max, 100)
        var bad = reply(code: 0x10, current: 25, max: 100)
        bad[10] ^= 0xFF
        XCTAssertNil(DDCPacket.parse(bad, code: 0x10))                                        // 校验不对
        XCTAssertNil(DDCPacket.parse(reply(code: 0x10, current: 1, max: 100, result: 1), code: 0x10))   // 不支持
        XCTAssertNil(DDCPacket.parse(reply(code: 0x12, current: 80, max: 100), code: 0x10))   // 不是这一项
        XCTAssertNil(DDCPacket.parse(reply(code: 0x10, current: 0, max: 0), code: 0x10))      // 最大值 0
        XCTAssertNil(DDCPacket.parse([0x6E, 0x88], code: 0x10))
        XCTAssertEqual(DDCPacket.parse(reply(code: 0x10, current: 120, max: 100), code: 0x10)?.current, 100)
    }

    func testDisplayMatching() {
        // 两台同一厂商、不同型号的显示器（厂商号、型号、名字都是编的；序列号都是很多显示器用的占位值 0x01010101），
        // 按 IORegistry 路径精确匹配
        let displays = [
            DisplayMatchCandidate(id: 7, location: "IOService:/…/dispext4@B0000000/IOMobileFramebufferShim", vendor: 4660, model: 30001, serial: 16843009, name: "Test 27Q"),
            DisplayMatchCandidate(id: 8, location: "IOService:/…/dispext0@B0000000/IOMobileFramebufferShim", vendor: 4660, model: 30002, serial: 16843009, name: "Test 24V"),
        ]
        let services = [
            DisplayMatchService(location: "IOService:/…/dispext0@B0000000/IOMobileFramebufferShim", vendor: 4660, model: 30002, serial: 16843009, name: "Test 24V"),
            DisplayMatchService(location: "IOService:/…/dispext4@B0000000/IOMobileFramebufferShim", vendor: 4660, model: 30001, serial: 16843009, name: "Test 27Q"),
        ]
        XCTAssertEqual(DisplayMatching.match(displays: displays, services: services), [7: 1, 8: 0])

        // 没有路径时按型号 + 序列号
        var noLocation = displays
        noLocation[0].location = nil
        noLocation[1].location = nil
        XCTAssertEqual(DisplayMatching.match(displays: noLocation, services: services), [7: 1, 8: 0])

        // 两台完全相同的显示器、又没有路径：无法区分，不匹配（宁可软件调暗，也不能调错屏）
        let twins = [
            DisplayMatchCandidate(id: 1, location: nil, vendor: 1, model: 2, serial: 3, name: "Same"),
            DisplayMatchCandidate(id: 2, location: nil, vendor: 1, model: 2, serial: 3, name: "Same"),
        ]
        let twinServices = [
            DisplayMatchService(location: "a", vendor: 1, model: 2, serial: 3, name: "Same"),
            DisplayMatchService(location: "b", vendor: 1, model: 2, serial: 3, name: "Same"),
        ]
        XCTAssertTrue(DisplayMatching.match(displays: twins, services: twinServices).isEmpty)
        // 有路径就能区分
        var twinsWithLocation = twins
        twinsWithLocation[0].location = "b"
        twinsWithLocation[1].location = "a"
        XCTAssertEqual(DisplayMatching.match(displays: twinsWithLocation, services: twinServices), [1: 1, 2: 0])
    }

    func testMediaKeyParsing() {
        let up = SyntheticEvents.mediaKey(MediaKeyTap.Key.brightnessUp)
        XCTAssertEqual(up.count, 2)
        let down = MediaKeyTap.parse(up[0]), release = MediaKeyTap.parse(up[1])
        XCTAssertEqual(down?.key, MediaKeyTap.Key.brightnessUp)
        XCTAssertEqual(down?.isDown, true)
        XCTAssertEqual(release?.isDown, false)
        XCTAssertEqual(MediaKeyTap.parse(SyntheticEvents.mediaKey(MediaKeyTap.Key.brightnessDown)[0])?.key, MediaKeyTap.Key.brightnessDown)
        // 普通按键不是媒体键
        XCTAssertNil(MediaKeyTap.parse(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!))
    }
}
