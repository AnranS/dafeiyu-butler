import Foundation
import XCTest
@testable import DafeiyuFanKit

/// 风扇控制：SMC 编码、各芯片的切手动 / 交还顺序、整数目标和读回容差、服务的看门狗和各种交还路径、
/// XPC 整条链路、曲线和滞后、过热保护、定时交还。全部跑在内存里的假 SMC 上，从不碰真的 SMC。
final class FanControlTests: XCTestCase {
    // MARK: 编码

    func testCodecDecodesAndEncodesEachType() throws {
        let flt = try SMCCodec.encodeRPM(3200, as: "flt ", size: 4)
        XCTAssertEqual(flt, [0x00, 0x00, 0x48, 0x45])   // 3200.0f 小端
        XCTAssertEqual(SMCCodec.decode(SMCValue(type: "flt ", bytes: flt)), 3200)
        let fpe2 = try SMCCodec.encodeRPM(1500, as: "fpe2", size: 2)
        XCTAssertEqual(fpe2, [0x17, 0x70])               // 1500 × 4 = 0x1770 大端
        XCTAssertEqual(SMCCodec.decode(SMCValue(type: "fpe2", bytes: fpe2)), 1500)
        XCTAssertEqual(SMCCodec.decode(SMCValue(type: "sp78", bytes: [0x40, 0x80])), 64.5)
        XCTAssertEqual(SMCCodec.decode(SMCValue(type: "sp78", bytes: [0xFF, 0x00])), -1)
        XCTAssertEqual(SMCCodec.decode(SMCValue(type: "ui8 ", bytes: [3])), 3)
        XCTAssertEqual(SMCCodec.decode(SMCValue(type: "ui16", bytes: [0x01, 0x02])), 258)
        XCTAssertEqual(SMCCodec.decode(SMCValue(type: "ui32", bytes: [0, 0, 0x05, 0xDC])), 1500)
        XCTAssertNil(SMCCodec.decode(SMCValue(type: "flt ", bytes: [1, 2])))
        XCTAssertNil(SMCCodec.decode(SMCValue(type: "ch8*", bytes: [1])))
        XCTAssertEqual(SMCCodec.encodeUnsigned(1, size: 1), [1])
        XCTAssertEqual(SMCCodec.encodeUnsigned(0x0102, size: 2), [1, 2])
        XCTAssertThrowsError(try SMCCodec.encodeRPM(20_000, as: "fpe2", size: 2))   // fpe2 最大 16383
        XCTAssertThrowsError(try SMCCodec.encodeRPM(-1, as: "flt ", size: 4))
        XCTAssertThrowsError(try SMCCodec.encodeRPM(1000, as: "sp78", size: 2))
    }

    func testKeyNames() {
        XCTAssertEqual(SMCKey("F0Tg")?.name, "F0Tg")
        XCTAssertEqual(SMCKey.fan(1, "md").name, "F1md")
        XCTAssertEqual(SMCKey.legacyForceMask.name, "FS! ")
        XCTAssertNil(SMCKey("F0T"))
        XCTAssertNil(SMCKey("F0Tgg"))
        XCTAssertNil(SMCKey("F0风扇"))
    }

    // MARK: 驱动

    private func driver(_ bus: FakeSMCBus, _ family: FanTopology.Family = .appleSilicon, clock: FakeClock = FakeClock()) -> SMCFanDriver {
        SMCFanDriver(bus: bus, family: family, sleep: { clock.advance($0) }, now: { clock.now })
    }

    func testProbeFindsModeKeyCasingForceTestAndRanges() throws {
        let m5 = try driver(.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)).topology()
        XCTAssertEqual(m5.modeKey, .lower)
        XCTAssertFalse(m5.hasForceTest)
        XCTAssertEqual(m5.fans.map(\.min), [1200, 1300])
        XCTAssertEqual(m5.fans.map(\.targetType), ["flt ", "flt "])
        let m4 = try driver(.appleSilicon(locked: true, lowercaseMode: false, forceTest: true)).topology()
        XCTAssertEqual(m4.modeKey, .upper)
        XCTAssertTrue(m4.hasForceTest)
        let intel = try driver(.intel(), .intel).topology()
        XCTAssertEqual(intel.modeKey, .upper)
        XCTAssertTrue(intel.hasForceMask)
        XCTAssertEqual(intel.fans.first?.targetType, "fpe2")
        let noFans = FakeSMCBus()
        noFans.setUInt8("FNum", 0)
        XCTAssertThrowsError(try driver(noFans).topology()) { XCTAssertEqual(($0 as? FanControlError)?.code, .noFans) }
    }

    func testDirectManualModeWithoutUnlock() throws {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        let clock = FakeClock()
        let start = clock.now
        let written = try driver(bus, clock: clock).applyManual([FanTarget(fan: 0, rpm: 2400), FanTarget(fan: 1, rpm: 3000)], shouldAbort: { false })
        XCTAssertEqual(written, [FanTarget(fan: 0, rpm: 2400), FanTarget(fan: 1, rpm: 3000)])
        XCTAssertEqual(bus.modeValue(0), 1)
        XCTAssertEqual(bus.modeValue(1), 1)
        XCTAssertEqual(bus.number("F0Tg"), 2400)
        XCTAssertEqual(bus.writtenKeys, ["F0md", "F0Tg", "F1md", "F1Tg"])   // 没有碰 Ftst
        XCTAssertEqual(clock.now, start)                                      // 不用等
    }

    func testForceTestUnlockSequence() throws {
        let bus = FakeSMCBus.appleSilicon(locked: true, lowercaseMode: false, forceTest: true, fans: [(1200, 5800)])
        bus.unlockAfterAttempts = 4
        let clock = FakeClock()
        let start = clock.now
        _ = try driver(bus, clock: clock).applyManual([FanTarget(fan: 0, rpm: 2000)], shouldAbort: { false })
        // 先直接写（被拒），再 Ftst=1，然后重试切手动，最后写目标
        XCTAssertEqual(bus.writtenKeys, ["F0Md", "Ftst", "F0Md", "F0Md", "F0Md", "F0Md", "F0Tg"])
        XCTAssertEqual(bus.number("Ftst"), 1)
        XCTAssertEqual(bus.modeValue(0), 1)
        XCTAssertEqual(bus.number("F0Tg"), 2000)
        // 写 Ftst 后等 0.5 秒，之后每次重试间隔 0.1 秒
        XCTAssertEqual(clock.now - start, FanSafety.unlockSettle + 3 * FanSafety.unlockRetryInterval, accuracy: 0.001)
    }

    func testUnlockTimeoutHandsBack() {
        let bus = FakeSMCBus.appleSilicon(locked: true, lowercaseMode: false, forceTest: true, fans: [(1200, 5800)])
        bus.unlockAfterAttempts = .max
        let clock = FakeClock()
        let start = clock.now
        XCTAssertThrowsError(try driver(bus, clock: clock).applyManual([FanTarget(fan: 0, rpm: 2000)], shouldAbort: { false })) {
            XCTAssertEqual(($0 as? FanControlError)?.code, .unlockTimeout)
        }
        XCTAssertEqual(clock.now - start, FanSafety.unlockSettle + FanSafety.unlockTimeout, accuracy: 0.2)
        XCTAssertEqual(bus.number("Ftst"), 0)      // 交还了：Ftst 写回 0
        XCTAssertEqual(bus.modeValue(0), 3)        // thermalmonitord 接回去
        XCTAssertFalse(bus.writtenKeys.contains("F0Tg"))
    }

    func testNoForceTestAndRejectedModeFailsWithoutWritingTarget() {
        let bus = FakeSMCBus.appleSilicon(locked: true, lowercaseMode: true, forceTest: false, fans: [(1200, 5800)])
        XCTAssertThrowsError(try driver(bus).applyManual([FanTarget(fan: 0, rpm: 2000)], shouldAbort: { false })) {
            XCTAssertEqual(($0 as? FanControlError)?.code, .modeRejected)
        }
        XCTAssertFalse(bus.writtenKeys.contains("F0Tg"))
    }

    func testAbortStopsAnUnlockInProgress() {
        let bus = FakeSMCBus.appleSilicon(locked: true, lowercaseMode: false, forceTest: true, fans: [(1200, 5800)])
        bus.unlockAfterAttempts = .max
        let clock = FakeClock()
        let start = clock.now
        XCTAssertThrowsError(try driver(bus, clock: clock).applyManual([FanTarget(fan: 0, rpm: 2000)], shouldAbort: { clock.now - start > 1 })) {
            XCTAssertEqual(($0 as? FanControlError)?.code, .aborted)
        }
        XCTAssertLessThan(clock.now - start, 2)    // 没等满 10 秒
        XCTAssertEqual(bus.number("Ftst"), 0)
    }

    func testTargetsAreIntegersInsideTheRange() throws {
        let limits = FanLimits(index: 0, min: 1199.5, max: 5800.7)
        XCTAssertEqual(FanMath.clampTarget(100, limits: limits), 1200)          // 不低于最低转速（向上取整）
        XCTAssertEqual(FanMath.clampTarget(99_999, limits: limits), 5800)       // 不高于最高转速（向下取整）
        XCTAssertEqual(FanMath.clampTarget(2400.6, limits: limits), 2401)
        XCTAssertEqual(FanMath.clampTarget(.nan, limits: limits), 5800)         // 算坏了按最高转速
        XCTAssertNil(FanMath.clampTarget(2000, limits: FanLimits(index: 0, min: 0, max: 5800)))    // 不知道安全的下限：不接管
        XCTAssertNil(FanMath.clampTarget(2000, limits: FanLimits(index: 0, min: 3000, max: 2000)))
        XCTAssertEqual(FanMath.rpm(percent: -20, limits: limits), 1199.5)
        XCTAssertEqual(FanMath.rpm(percent: 0, limits: limits), 1199.5)
        XCTAssertEqual(FanMath.rpm(percent: 100, limits: limits), 5800.7)
        XCTAssertEqual(FanMath.percent(rpm: 500, limits: limits), 0)

        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false, fans: [(1200, 5800)])
        let written = try driver(bus).applyManual([FanTarget(fan: 0, rpm: 300)], shouldAbort: { false })
        XCTAssertEqual(written, [FanTarget(fan: 0, rpm: 1200)])
        XCTAssertEqual(bus.number("F0Tg"), 1200)
    }

    func testBadRangeOnAnyFanWritesNothing() {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false, fans: [(1200, 5800), (0, 6000)])
        XCTAssertThrowsError(try driver(bus).applyManual([FanTarget(fan: 0, rpm: 2000), FanTarget(fan: 1, rpm: 2000)], shouldAbort: { false })) {
            XCTAssertEqual(($0 as? FanControlError)?.code, .invalidRange)
            XCTAssertEqual(($0 as? FanControlError)?.fan, 1)
        }
        XCTAssertTrue(bus.writtenKeys.isEmpty)
        XCTAssertThrowsError(try driver(bus).applyManual([FanTarget(fan: 7, rpm: 2000)], shouldAbort: { false }))
        XCTAssertThrowsError(try driver(bus).applyManual([], shouldAbort: { false }))
    }

    func testQuantizingChipIsConfirmedWithinTheSharedTolerance() throws {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false, fans: [(1200, 5800)])
        bus.storeTarget = { $0 - 0.75 }   // 存的时候差一点（M5 Pro 上见过量化）
        XCTAssertNoThrow(try driver(bus).applyManual([FanTarget(fan: 0, rpm: 2500)], shouldAbort: { false }))
        XCTAssertTrue(FanMath.confirms(2499.25, target: 2500))
        XCTAssertFalse(FanMath.confirms(2498, target: 2500))

        let off = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false, fans: [(1200, 5800)])
        off.storeTarget = { $0 - 8 }      // 差太多：不算收下，交还
        XCTAssertThrowsError(try driver(off).applyManual([FanTarget(fan: 0, rpm: 2500)], shouldAbort: { false })) {
            XCTAssertEqual(($0 as? FanControlError)?.code, .targetNotConfirmed)
        }
        XCTAssertEqual(off.modeValue(0), 0)
    }

    func testIgnoredTargetHandsBack() {
        let bus = FakeSMCBus.appleSilicon(locked: true, lowercaseMode: false, forceTest: true, fans: [(1200, 5800)])
        bus.unlockAfterAttempts = 1
        bus.ignoreWrites = ["F0Tg"]
        XCTAssertThrowsError(try driver(bus).applyManual([FanTarget(fan: 0, rpm: 2500)], shouldAbort: { false })) {
            XCTAssertEqual(($0 as? FanControlError)?.code, .targetNotConfirmed)
        }
        XCTAssertEqual(bus.number("Ftst"), 0)
        XCTAssertNotEqual(bus.modeValue(0), 1)
    }

    func testTargetWriteThatReports0x87ButAppliesIsAccepted() throws {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false, fans: [(1200, 5800)])
        bus.failButApply = ["F0Tg": .firmware(0x87)]
        XCTAssertEqual(try driver(bus).applyManual([FanTarget(fan: 0, rpm: 2222)], shouldAbort: { false }), [FanTarget(fan: 0, rpm: 2222)])
        let refused = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false, fans: [(1200, 5800)])
        refused.failWrites = ["F0Tg": .firmware(0x86)]
        XCTAssertThrowsError(try driver(refused).applyManual([FanTarget(fan: 0, rpm: 2222)], shouldAbort: { false })) {
            XCTAssertEqual(($0 as? FanControlError)?.code, .writeFailed)
        }
        XCTAssertEqual(refused.modeValue(0), 0)
    }

    func testRestoreOrderOnAppleSilicon() throws {
        let bus = FakeSMCBus.appleSilicon(locked: true, lowercaseMode: false, forceTest: true)
        bus.unlockAfterAttempts = 1
        let d = driver(bus)
        _ = try d.applyManual([FanTarget(fan: 0, rpm: 2000), FanTarget(fan: 1, rpm: 2000)], shouldAbort: { false })
        bus.clearWrites()
        try d.restoreAuto()
        // 每台写模式 0、目标 0，全部交还后最后才写 Ftst=0
        XCTAssertEqual(bus.writtenKeys, ["F0Md", "F0Tg", "F1Md", "F1Tg", "Ftst"])
        XCTAssertEqual(bus.modeValue(0), 3)
        XCTAssertEqual(bus.modeValue(1), 3)
        // 已经是系统在管：什么都不写
        bus.clearWrites()
        try d.restoreAuto()
        XCTAssertTrue(bus.writtenKeys.isEmpty)
    }

    func testIntelManualAndRestore() throws {
        let bus = FakeSMCBus.intel(fans: [(1200, 6000), (1300, 6200)])
        let d = driver(bus, .intel)
        _ = try d.applyManual([FanTarget(fan: 0, rpm: 3000), FanTarget(fan: 1, rpm: 3100)], shouldAbort: { false })
        XCTAssertEqual(bus.number("FS! "), 3)
        XCTAssertEqual(bus.number("F0Md"), 1)
        XCTAssertEqual(bus.entry("F0Tg")?.bytes, [0x2E, 0xE0])   // 3000 × 4 = 0x2EE0
        XCTAssertEqual(try d.readFans().map(\.manual), [true, true])
        try d.restoreAuto()
        XCTAssertEqual(bus.number("FS! "), 0)
        XCTAssertEqual(bus.number("F1Md"), 0)
        XCTAssertEqual(try d.readFans().map(\.manual), [false, false])
        XCTAssertEqual(d.hottestTemperature(), 64)
    }

    func testHottestTemperatureUsesOnlyCPUAndGPUSensors() {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        bus.setFloat("TB1T", 99)       // 电池
        bus.setFloat("Tp0X", 300)      // 坏读数
        XCTAssertEqual(driver(bus).hottestTemperature(), 62)
        bus.setFloat("Tg05", 88)
        XCTAssertEqual(driver(bus).hottestTemperature(), 88)
    }

    // MARK: 服务的看门狗和交还

    private func session(_ bus: FakeSMCBus, clock: FakeClock, journal: MemoryJournal = MemoryJournal()) -> FanControlSession {
        FanControlSession(hardware: driver(bus, clock: clock), journal: journal, now: { clock.now })
    }

    private let both = [FanTarget(fan: 0, rpm: 2400), FanTarget(fan: 1, rpm: 2500)]

    func testHeartbeatKeepsControlAndSilenceHandsBack() {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        let clock = FakeClock()
        let journal = MemoryJournal()
        let s = session(bus, clock: clock, journal: journal)
        let app = UUID()
        XCTAssertNil(s.apply(both, client: app).error)
        XCTAssertTrue(journal.isMarked)
        for _ in 0..<15 {   // 30 秒，每 2 秒一次心跳
            clock.advance(2)
            XCTAssertTrue(s.heartbeat(client: app).ownedByCaller)
            s.tick()
        }
        XCTAssertEqual(s.owner, app)
        // 别人的心跳不算
        clock.advance(6)
        _ = s.heartbeat(client: UUID())
        s.tick()
        XCTAssertEqual(s.owner, app)
        clock.advance(4.5)
        s.tick()
        XCTAssertNil(s.owner)
        XCTAssertEqual(s.lastHandBack?.reason, .heartbeatTimeout)
        XCTAssertEqual(bus.modeValue(0), 0)
        XCTAssertFalse(journal.isMarked)
    }

    func testOnlyTheOwnersDisconnectHandsBack() {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        let s = session(bus, clock: FakeClock())
        let app = UUID(), other = UUID()
        _ = s.apply(both, client: app)
        s.clientDisconnected(other)
        XCTAssertEqual(s.owner, app)
        XCTAssertEqual(bus.modeValue(0), 1)
        s.clientDisconnected(app)
        XCTAssertNil(s.owner)
        XCTAssertEqual(s.lastHandBack?.reason, .clientGone)
        XCTAssertEqual(bus.modeValue(0), 0)
    }

    func testSleepHandsBackAndRefusesUntilWake() {
        let bus = FakeSMCBus.appleSilicon(locked: true, lowercaseMode: false, forceTest: true)
        bus.unlockAfterAttempts = 1
        let s = session(bus, clock: FakeClock())
        let app = UUID()
        _ = s.apply(both, client: app)
        s.systemWillSleep()
        XCTAssertEqual(s.lastHandBack?.reason, .sleep)
        XCTAssertEqual(bus.number("Ftst"), 0)
        XCTAssertEqual(s.apply(both, client: app).error?.code, .sleeping)
        XCTAssertEqual(bus.modeValue(0), 3)
        s.systemDidWake()
        XCTAssertNil(s.apply(both, client: app).error)
        XCTAssertEqual(bus.modeValue(0), 1)
    }

    func testTerminationHandsBack() {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        let s = session(bus, clock: FakeClock())
        _ = s.apply(both, client: UUID())
        s.shutdown()
        XCTAssertEqual(s.lastHandBack?.reason, .terminated)
        XCTAssertEqual(bus.modeValue(1), 0)
    }

    func testHelperOverheatBackstopNeedsConsecutiveSamples() {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        let clock = FakeClock()
        let s = session(bus, clock: clock)
        let app = UUID()
        _ = s.apply(both, client: app)
        for t in [101.0, 99, 101, 101] {
            bus.setFloat("Tp01", t)
            clock.advance(1)
            _ = s.heartbeat(client: app)
            s.tick()
        }
        XCTAssertEqual(s.owner, app)   // 中间断了一次，没有连续 3 次
        clock.advance(1)
        _ = s.heartbeat(client: app)
        s.tick()
        XCTAssertNil(s.owner)
        XCTAssertEqual(s.lastHandBack?.reason, .overheat)
        XCTAssertEqual(bus.modeValue(0), 0)
    }

    func testLeftoverMarkerIsHandedBackOnLaunch() throws {
        let bus = FakeSMCBus.appleSilicon(locked: true, lowercaseMode: false, forceTest: true)
        bus.unlockAfterAttempts = 1
        _ = try driver(bus).applyManual(both, shouldAbort: { false })   // 上一个服务进程留下的
        let journal = MemoryJournal()
        journal.mark()
        let s = session(bus, clock: FakeClock(), journal: journal)
        s.recoverOnLaunch()
        XCTAssertEqual(s.lastHandBack?.reason, .recovered)
        XCTAssertEqual(bus.number("Ftst"), 0)
        XCTAssertFalse(journal.isMarked)
        // 没有记号：别的工具设的手动不碰
        let other = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        _ = try driver(other).applyManual(both, shouldAbort: { false })
        session(other, clock: FakeClock()).recoverOnLaunch()
        XCTAssertEqual(other.modeValue(0), 1)
    }

    func testFailedHandBackIsRetriedEveryTickUntilConfirmed() {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        let clock = FakeClock()
        let journal = MemoryJournal()
        let s = session(bus, clock: clock, journal: journal)
        let app = UUID()
        _ = s.apply(both, client: app)
        bus.failWrites = ["F0md": .firmware(0x82)]
        _ = s.release(client: app, reason: .requested)
        XCTAssertTrue(s.handBackPending)
        XCTAssertTrue(journal.isMarked)
        let at = s.lastHandBack?.at
        clock.advance(1)
        s.tick()
        XCTAssertTrue(s.handBackPending)
        bus.failWrites = [:]
        clock.advance(1)
        s.tick()
        XCTAssertFalse(s.handBackPending)
        XCTAssertFalse(journal.isMarked)
        XCTAssertEqual(bus.modeValue(0), 0)
        XCTAssertEqual(s.lastHandBack?.at, at)   // 重试不算新的一次交还
        XCTAssertEqual(s.lastHandBack?.reason, .requested)
    }

    func testApplyErrorIsReportedAndHandsBack() {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        bus.ignoreWrites = ["F1Tg"]
        let s = session(bus, clock: FakeClock())
        let status = s.apply(both, client: UUID())
        XCTAssertEqual(status.error?.code, .targetNotConfirmed)
        XCTAssertEqual(status.error?.fan, 1)
        XCTAssertFalse(status.controlling)
        XCTAssertEqual(s.lastHandBack?.reason, .error)
        XCTAssertEqual(bus.modeValue(0), 0)
    }

    // MARK: XPC 整条链路（进程内匿名连接，假 SMC）

    private final class AcceptAll: NSObject, NSXPCListenerDelegate {
        let server: FanHelperServer
        init(_ server: FanHelperServer) { self.server = server }
        func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
            server.accept(c)
            return true
        }
    }

    private func call(_ proxy: FanHelperXPC, _ body: (FanHelperXPC, @escaping (Data) -> Void) -> Void) -> FanHelperStatus? {
        let done = expectation(description: "reply")
        var result: FanHelperStatus?
        body(proxy) { data in
            result = FanHelperStatus.decode(data)
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        return result
    }

    func testXPCDropHandsBackAndBadRequestsAreRefused() throws {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        let s = FanControlSession(hardware: SMCFanDriver(bus: bus, family: .appleSilicon), journal: MemoryJournal(),
                                  now: { ProcessInfo.processInfo.systemUptime })
        let server = FanHelperServer(session: s)
        let delegate = AcceptAll(server)
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        defer { listener.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: FanHelperXPC.self)
        connection.resume()
        let proxy = try XCTUnwrap(connection.remoteObjectProxyWithErrorHandler { XCTFail("\($0)") } as? FanHelperXPC)

        let wrongVersion = FanTargetsRequest(targets: both, protocolVersion: 999).encoded()
        XCTAssertEqual(call(proxy) { $0.setTargets(wrongVersion, reply: $1) }?.error?.code, .badRequest)
        XCTAssertEqual(server.queue.sync { bus.modeValue(0) }, 0)

        let ok = call(proxy) { $0.setTargets(FanTargetsRequest(targets: both).encoded(), reply: $1) }
        XCTAssertEqual(ok?.ownedByCaller, true)
        XCTAssertEqual(ok?.targets, both)
        XCTAssertEqual(ok?.fans.map(\.manual), [true, true])
        XCTAssertEqual(server.queue.sync { bus.modeValue(0) }, 1)
        XCTAssertEqual(call(proxy) { $0.heartbeat(reply: $1) }?.ownedByCaller, true)

        // App 退出 / 崩溃：连接断开，服务自己交还
        connection.invalidate()
        let deadline = Date().addingTimeInterval(5)
        while server.queue.sync(execute: { bus.modeValue(0) }) != 0 && Date() < deadline { usleep(20_000) }
        XCTAssertEqual(server.queue.sync { bus.modeValue(0) }, 0)
        XCTAssertEqual(server.queue.sync { s.lastHandBack?.reason }, .clientGone)
    }

    func testXPCRestoreAutoTakesAReason() throws {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        let s = FanControlSession(hardware: SMCFanDriver(bus: bus, family: .appleSilicon), journal: MemoryJournal(),
                                  now: { ProcessInfo.processInfo.systemUptime })
        let server = FanHelperServer(session: s)
        let delegate = AcceptAll(server)
        let listener = NSXPCListener.anonymous()
        listener.delegate = delegate
        listener.resume()
        defer { listener.invalidate() }
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: FanHelperXPC.self)
        connection.resume()
        defer { connection.invalidate() }
        let proxy = try XCTUnwrap(connection.remoteObjectProxy as? FanHelperXPC)
        _ = call(proxy) { $0.setTargets(FanTargetsRequest(targets: both).encoded(), reply: $1) }
        let back = call(proxy) { $0.restoreAuto(FanHandBackReason.timer.rawValue, reply: $1) }
        XCTAssertEqual(back?.controlling, false)
        XCTAssertEqual(back?.lastHandBack?.reason, .timer)
        XCTAssertEqual(server.queue.sync { bus.modeValue(1) }, 0)
    }

    // MARK: 曲线

    func testCurveInterpolatesAndClampsAtTheEnds() {
        let c = FanCurve([FanCurvePoint(40, 0), FanCurvePoint(60, 40), FanCurvePoint(80, 100)])
        XCTAssertEqual(c.percent(at: 20), 0)
        XCTAssertEqual(c.percent(at: 50), 20)
        XCTAssertEqual(c.percent(at: 70), 70)
        XCTAssertEqual(c.percent(at: 99), 100)
        for preset in [FanPresets.quiet, FanPresets.balanced, FanPresets.performance] {
            XCTAssertEqual(preset.percent(at: FanSafety.overrideCelsius), 100)   // 预设到 95 °C 以前都已经拉满
            XCTAssertEqual(FanCurve(preset.points), preset)                       // 预设本身就是整理好的
        }
    }

    func testCurveSanitizingAndEditing() throws {
        let messy = FanCurve([FanCurvePoint(90, 130), FanCurvePoint(10, -5), FanCurvePoint(60.4, 50.6), FanCurvePoint(61, 55)])
        XCTAssertEqual(messy.points, [FanCurvePoint(30, 0), FanCurvePoint(61, 55), FanCurvePoint(90, 100)])
        XCTAssertEqual(FanCurve([FanCurvePoint(50, 50)]), FanPresets.balanced)    // 不到 2 个点：用均衡
        let c = FanPresets.balanced
        let moved = c.moving(1, to: FanCurvePoint(100, 120))     // 不能越过右边的点
        XCTAssertEqual(moved.points[1], FanCurvePoint(c.points[2].celsius - FanCurve.minGap, 100))
        XCTAssertNil(c.adding(FanCurvePoint(c.points[1].celsius + 1, 50)))   // 离已有的点太近
        let added = try XCTUnwrap(c.adding(FanCurvePoint(62, 33)))
        XCTAssertEqual(added.curve.points[added.index], FanCurvePoint(62, 33))
        XCTAssertEqual(added.curve.points.map(\.celsius), added.curve.points.map(\.celsius).sorted())
        XCTAssertEqual(FanCurve([FanCurvePoint(40, 0), FanCurvePoint(80, 100)]).removing(0).points.count, 2)   // 至少留 2 个
        XCTAssertEqual(FanCurve.decode(added.curve.encoded()), added.curve)
        XCTAssertNil(FanCurve.decode(Data("oops".utf8)))
    }

    func testFollowerRisesFastFallsSlowAndHoldsInsideHysteresis() {
        let curve = FanCurve([FanCurvePoint(40, 0), FanCurvePoint(80, 80), FanCurvePoint(90, 100)])
        var f = CurveFollower()
        XCTAssertEqual(f.next(60, curve: curve), 40)          // 第一次直接到位
        // 在拐点附近来回跳 ±1 °C：不抖
        var seen = Set<Double>()
        for t in [61.0, 59, 61, 59, 61, 59] { seen.insert(f.next(t, curve: curve)) }
        XCTAssertLessThanOrEqual(seen.count, 2)
        XCTAssertTrue(seen.allSatisfy { abs($0 - 40) <= 2 })
        // 突然升温：每步最多 +25%
        let p0 = f.percent ?? 0
        XCTAssertEqual(f.next(90, curve: curve), p0 + CurveFollower.maxRise, accuracy: 0.001)
        for _ in 0..<4 { _ = f.next(90, curve: curve) }
        XCTAssertEqual(f.percent, 100)
        // 降温：每步最多 -5%
        let before = f.percent ?? 0
        let after = f.next(40, curve: curve)
        XCTAssertGreaterThanOrEqual(after, before - CurveFollower.maxFall - 0.001)
        XCTAssertLessThan(after, before)
    }

    func testDeadbandStillReachesTheLimits() {
        let curve = FanCurve([FanCurvePoint(40, 0), FanCurvePoint(90, 100)])
        var f = CurveFollower()
        _ = f.next(89.6, curve: curve)                       // 99.2%
        XCTAssertEqual(f.next(90, curve: curve), 100)        // 差 0.8%，但到了上限照样到位
        var g = CurveFollower()
        _ = g.next(60, curve: curve)                          // 40%
        XCTAssertEqual(g.next(60.5, curve: curve), 40)        // 1% 的小变化不写
    }

    // MARK: 控制回路

    private let fans = [FanLimits(index: 0, min: 1200, max: 5800), FanLimits(index: 1, min: 1300, max: 6100)]

    func testOverheatForcesMaxInEveryModeAndReleasesWithHysteresis() {
        var loop = FanControlLoop(mode: .quiet, curve: FanPresets.quiet)
        loop.start(now: 0)
        guard case .apply(let quiet, false) = loop.step(now: 0, hottest: 60, fans: fans) else { return XCTFail() }
        XCTAssertLessThan(quiet[0].rpm, 2000)
        guard case .apply(let hot, true) = loop.step(now: 2, hottest: 96, fans: fans) else { return XCTFail() }
        XCTAssertEqual(hot, [FanTarget(fan: 0, rpm: 5800), FanTarget(fan: 1, rpm: 6100)])
        XCTAssertTrue(loop.justOverheated)
        guard case .apply(_, true) = loop.step(now: 4, hottest: 97, fans: fans) else { return XCTFail() }
        XCTAssertFalse(loop.justOverheated)                   // 只在刚触发时通知一次
        guard case .apply(_, true) = loop.step(now: 10, hottest: 80, fans: fans) else { return XCTFail() }   // 不到 30 秒
        guard case .apply(_, true) = loop.step(now: 40, hottest: 88, fans: fans) else { return XCTFail() }   // 还没降到 85
        guard case .apply(_, false) = loop.step(now: 42, hottest: 80, fans: fans) else { return XCTFail() }

        var manual = FanControlLoop(mode: .manual, curve: FanPresets.balanced, manualPercents: [0: 0, 1: 0], handBackDelay: .never)
        guard case .apply(let low, false) = manual.step(now: 0, hottest: 70, fans: fans) else { return XCTFail() }
        XCTAssertEqual(low, [FanTarget(fan: 0, rpm: 1200), FanTarget(fan: 1, rpm: 1300)])   // 0% 就是最低转速，不会停转
        guard case .apply(let maxed, true) = manual.step(now: 2, hottest: 95, fans: fans) else { return XCTFail() }
        XCTAssertEqual(maxed.map(\.rpm), [5800, 6100])
    }

    func testManualTimerHandsBackOnlyWhenSet() {
        var loop = FanControlLoop(mode: .manual, curve: FanPresets.balanced, manualPercents: [0: 50, 1: 50], handBackDelay: .quarter)
        loop.start(now: 100)
        XCTAssertEqual(loop.remaining(now: 100), 900)
        guard case .apply = loop.step(now: 999, hottest: 60, fans: fans) else { return XCTFail() }
        XCTAssertEqual(loop.step(now: 1000, hottest: 60, fans: fans), .handBack(.timer))
        var never = FanControlLoop(mode: .manual, curve: FanPresets.balanced, manualPercents: [0: 50], handBackDelay: .never)
        never.start(now: 0)
        XCTAssertNil(never.remaining(now: 0))
        guard case .apply(let t, false) = never.step(now: 86_400, hottest: 60, fans: fans) else { return XCTFail() }
        XCTAssertEqual(t.count, 2)                             // 没设的风扇跟第一台一样
        var curve = FanControlLoop(mode: .balanced, curve: FanPresets.balanced, handBackDelay: .quarter)
        curve.start(now: 0)
        XCTAssertNil(curve.remaining(now: 0))                  // 曲线不定时交还
        guard case .apply = curve.step(now: 5000, hottest: 60, fans: fans) else { return XCTFail() }
    }

    func testMissingTemperatureHoldsBrieflyThenHandsBack() {
        var loop = FanControlLoop(mode: .balanced, curve: FanPresets.balanced)
        loop.start(now: 0)
        XCTAssertEqual(loop.step(now: 0, hottest: nil, fans: fans), .wait)   // 还没有读数：先不写
        guard case .apply(let first, false) = loop.step(now: 2, hottest: 70, fans: fans) else { return XCTFail() }
        guard case .apply(let held, false) = loop.step(now: 4, hottest: nil, fans: fans) else { return XCTFail() }
        XCTAssertEqual(first, held)                                          // 短暂读不到：保持
        guard case .apply = loop.step(now: 31, hottest: .nan, fans: fans) else { return XCTFail() }
        XCTAssertEqual(loop.step(now: 32.5, hottest: nil, fans: fans), .handBack(.missingTemperature))
        var auto = FanControlLoop(mode: .auto, curve: FanPresets.balanced)
        XCTAssertEqual(auto.step(now: 0, hottest: 60, fans: fans), .handBack(.requested))
        var noFans = FanControlLoop(mode: .balanced, curve: FanPresets.balanced)
        XCTAssertEqual(noFans.step(now: 0, hottest: 60, fans: [FanLimits(index: 0, min: 0, max: 0)]), .handBack(.error))
    }

    func testLinkedManualSliders() {
        let linked = FanMath.settingManual(42.4, fan: 1, in: [0: 10, 1: 20], linked: true, fans: [0, 1])
        XCTAssertEqual(linked, [0: 42, 1: 42])
        let single = FanMath.settingManual(130, fan: 1, in: [0: 10, 1: 20], linked: false, fans: [0, 1])
        XCTAssertEqual(single, [0: 10, 1: 100])
    }

    // MARK: 命令行只读

    func testReadOnlyBusReadsButNeverWrites() throws {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: false, forceTest: true)
        let driver = SMCFanDriver(bus: ReadOnlySMCBus(bus), sleep: { _ in }, now: { 0 })
        XCTAssertEqual(try driver.readFans().map(\.max), [5800, 6100])
        XCTAssertEqual(driver.hottestTemperature(), 62)
        // dafeiyu fans 用的就是这个包装：就算有人调用写的方法也到不了 SMC
        XCTAssertThrowsError(try driver.applyManual([FanTarget(fan: 0, rpm: 2000)], shouldAbort: { false }))
        XCTAssertNoThrow(try driver.restoreAuto())   // 没有被接管的风扇：什么都不用写
        XCTAssertTrue(bus.writtenKeys.isEmpty)
    }

    // MARK: 签名要求、协议数据

    func testCodeRequirementStrings() {
        XCTAssertEqual(FanCodeRequirement.client(teamID: "AB12CD34EF"),
                       "anchor apple generic and identifier \"app.pomelo.cleaner\" and certificate leaf[subject.OU] = \"AB12CD34EF\"")
        XCTAssertEqual(FanCodeRequirement.helper(teamID: "AB12CD34EF"),
                       "anchor apple generic and identifier \"app.pomelo.cleaner.fanhelper\" and certificate leaf[subject.OU] = \"AB12CD34EF\"")
        XCTAssertNil(FanCodeRequirement.client(teamID: "AB12\" or true"))   // 拼不进去
        XCTAssertNil(FanCodeRequirement.client(teamID: "short"))
        XCTAssertNil(FanCodeRequirement.requirement(identifier: "x\" or anchor", teamID: "AB12CD34EF"))
        XCTAssertTrue(CodeSigningInfo(identifier: "x", teamID: nil).isAdHoc)
    }

    func testStatusAndRequestSurviveJSON() {
        let status = FanHelperStatus(fans: [FanReading(index: 0, actual: 2300, target: 2400, min: 1200, max: 5800, manual: true)],
                                     controlling: true, ownedByCaller: true, targets: [FanTarget(fan: 0, rpm: 2400)],
                                     lastHandBack: FanHandBack(reason: .sleep, at: 12), hottest: 71.5,
                                     error: FanControlError(.unlockTimeout, fan: 0), now: 99)
        XCTAssertEqual(FanHelperStatus.decode(status.encoded()), status)
        XCTAssertNil(FanHelperStatus.decode(Data("{}".utf8)))
        let request = FanTargetsRequest(targets: both)
        XCTAssertEqual(FanTargetsRequest.decode(request.encoded()), request)
        XCTAssertEqual(FanControlError(SMCError.firmware(0x82), fan: 1, key: "F1md").detail, "F1md 0x82")
        XCTAssertEqual(FanControlError(SMCError.unavailable).code, .smcUnavailable)
    }
}
