import Foundation
import Security
import XCTest
@testable import DafeiyuFanKit

/// 不启动系统守护进程，不登记服务，不打开真机的 AppleSMC。
final class FanHelperRecoveryTests: XCTestCase {
    func testSigningRequiresTheRightIdentityOnBothSides() throws {
        let team = "AB12CD34EF"
        let app = CodeSigningInfo(identifier: FanService.clientIdentifier, teamID: team)
        let service = CodeSigningInfo(identifier: FanService.helperIdentifier, teamID: team)
        let toService = try XCTUnwrap(FanCodeRequirement.helper(forClient: app))
        let toApp = try XCTUnwrap(FanCodeRequirement.client(forHelper: service))
        XCTAssertEqual(toService, FanCodeRequirement.helper(teamID: team))
        XCTAssertEqual(toApp, FanCodeRequirement.client(teamID: team))
        for requirement in [toApp, toService] {
            var compiled: SecRequirement?
            XCTAssertEqual(SecRequirementCreateWithString(requirement as CFString, [], &compiled), errSecSuccess)
            XCTAssertNotNil(compiled)
        }

        XCTAssertNil(FanCodeRequirement.helper(forClient: service))
        XCTAssertNil(FanCodeRequirement.client(forHelper: app))
        for wrongID in [nil, "", "app.pomelo.cleaner.cli"] as [String?] {
            let wrong = CodeSigningInfo(identifier: wrongID, teamID: team)
            XCTAssertNil(FanCodeRequirement.client(forHelper: wrong))
            XCTAssertNil(FanCodeRequirement.helper(forClient: wrong))
        }
        for invalidTeam in [nil, "", "ab12cd34ef", "AB12CD34Eé"] as [String?] {
            XCTAssertNil(FanCodeRequirement.helper(forClient: .init(identifier: app.identifier, teamID: invalidTeam)))
            XCTAssertNil(FanCodeRequirement.client(forHelper: .init(identifier: service.identifier, teamID: invalidTeam)))
        }
        XCTAssertFalse(FanCodeRequirement.validatesHelper(at: URL(fileURLWithPath: #filePath), forClient: app))
    }

    func testLaunchDaemonRestartsAfterFailureButCanExitNormally() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/FanHelper/\(FanService.plistName)"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        XCTAssertEqual(plist["Label"] as? String, FanService.label)
        XCTAssertEqual(plist["BundleProgram"] as? String, FanService.bundleProgram)
        XCTAssertEqual(plist["AssociatedBundleIdentifiers"] as? [String], [FanService.clientIdentifier])
        XCTAssertEqual((plist["MachServices"] as? [String: Bool])?[FanService.machServiceName], true)
        XCTAssertEqual((plist["KeepAlive"] as? [String: Bool])?["SuccessfulExit"], false)
    }

    func testLaunchWithoutMarkerDoesNotOpenSMC() {
        let bus = RecoveringSMCBus {
            XCTFail("没有遗留接管时不应打开 AppleSMC")
            throw SMCError.unavailable
        }
        let session = FanControlSession(hardware: SMCFanDriver(bus: bus), journal: MemoryJournal(), now: { 0 })
        session.recoverOnLaunch()
        session.tick()
        XCTAssertFalse(session.handBackPending)
    }

    func testRelaunchRetriesOpeningAndRestoringSMCWithoutAnAppConnection() {
        let clock = FakeClock()
        let journal = MemoryJournal()
        journal.isMarked = true
        let device = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false,
                                             fans: [(1200, 5800)])
        device.setUInt8("F0md", 1)
        device.setFloat("F0Tg", 1500)
        var opens = 0
        let bus = RecoveringSMCBus(now: { clock.now }) {
            opens += 1
            if opens == 1 { throw SMCError.unavailable }
            return device
        }
        let hardware = SMCFanDriver(bus: bus, family: .appleSilicon, sleep: clock.advance, now: { clock.now })
        let session = FanControlSession(hardware: hardware, journal: journal, now: { clock.now })
        let server = FanHelperServer(session: session)
        server.start(tickInterval: 60)
        defer { server.stop() }
        server.queue.sync {
            XCTAssertEqual(session.lastHandBack?.reason, .recovered)
            XCTAssertTrue(session.handBackPending)
            XCTAssertTrue(journal.isMarked)
            XCTAssertEqual(opens, 1)

            // 第二次能打开，但交还时连接失效。不能清掉记号，仍需下次重新连接。
            device.failWrites["F0md"] = .ioKit(-1)
            clock.advance(1)
            session.tick()
            XCTAssertEqual(opens, 2)
            XCTAssertTrue(session.handBackPending)
            XCTAssertTrue(journal.isMarked)
            XCTAssertEqual(device.modeValue(0), 1)

            device.failWrites = [:]
            clock.advance(1)
            session.tick()
            XCTAssertEqual(opens, 3)
            XCTAssertFalse(session.handBackPending)
            XCTAssertFalse(journal.isMarked)
            XCTAssertEqual(device.modeValue(0), 0)
            XCTAssertNil(session.owner)
        }
    }

    func testTransportErrorsInvalidateTheConnectionWithoutReplayingWrites() throws {
        let clock = FakeClock()
        let device = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        var opens = 0
        let bus = RecoveringSMCBus(now: { clock.now }) {
            opens += 1
            return device
        }
        XCTAssertThrowsError(try bus.read(.fan(0, "Md"))) // 不存在的模式键不需要重连
        XCTAssertEqual(try bus.read(.fanCount).number, 2)
        XCTAssertEqual(opens, 1)
        device.failButApply["F0md"] = .ioKit(-1)
        XCTAssertThrowsError(try bus.write(.fan(0, "md"), [1]))
        XCTAssertThrowsError(try bus.keyCount()) // 即刻重试限速
        XCTAssertEqual(opens, 1)
        clock.advance(1)
        XCTAssertEqual(try bus.read(.fan(0, "md")).number, 1)
        XCTAssertEqual(opens, 2)
        XCTAssertEqual(device.writtenKeys, ["F0md"])
    }
}
