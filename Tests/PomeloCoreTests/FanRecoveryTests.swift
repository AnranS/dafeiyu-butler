import Foundation
import XCTest
@testable import DafeiyuFanKit

/// 只使用内存里的 SMC 和单调假时钟，不注册服务，也不操作真机。
final class FanRecoveryTests: XCTestCase {
    private let target = [FanTarget(fan: 0, rpm: 2950)]
    private let clock = FakeClock()

    private func mac() -> FakeSMCBus {
        .appleSilicon(locked: false, lowercaseMode: true, forceTest: false, fans: [(1000, 4900)])
    }

    private func driver(_ bus: FakeSMCBus, _ family: FanTopology.Family = .appleSilicon,
                        onSleep: (() -> Void)? = nil) -> SMCFanDriver {
        SMCFanDriver(bus: bus, family: family, sleep: { [clock] in
            clock.advance($0)
            onSleep?()
        }, now: { [clock] in clock.now })
    }

    func testDirectManualAcceptsDelayedModeWithoutRepeatingWrites() throws {
        let bus = mac()
        bus.ignoreWrites = ["F0md"]
        var reads = 0
        let hardware = driver(bus) {
            reads += 1
            if reads == 2 { bus.setUInt8("F0md", 1) }
        }
        XCTAssertEqual(try hardware.applyManual(target, shouldAbort: { false }), target)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(bus.writtenKeys, ["F0md", "F0Tg"])
        XCTAssertEqual(bus.number("F0Tg"), 2950)
    }

    func testDirectManualRequiresConfirmationEvenWhenWriteSucceeds() {
        let bus = mac()
        bus.ignoreWrites = ["F0md"]
        let start = clock.now
        XCTAssertThrowsError(try driver(bus).applyManual(target, shouldAbort: { false })) {
            let error = $0 as? FanControlError
            XCTAssertEqual(error?.code, .modeNotConfirmed)
            XCTAssertTrue(error?.detail?.contains("F0md") == true)
        }
        XCTAssertEqual(clock.now - start, FanSafety.readbackTimeout, accuracy: 0.11)
        XCTAssertEqual(bus.writtenKeys, ["F0md"])
    }

    func testAbortDuringModeReadbackDoesNotWriteTarget() {
        let bus = mac()
        bus.ignoreWrites = ["F0md"]
        var cancelled = false
        let hardware = driver(bus) { cancelled = true }
        XCTAssertThrowsError(try hardware.applyManual(target, shouldAbort: { cancelled })) {
            XCTAssertEqual(($0 as? FanControlError)?.code, .aborted)
        }
        XCTAssertFalse(bus.writtenKeys.contains("F0Tg"))
    }

    func testDelayedModeAfterCancellationIsRestoredBeforeClearingMarker() {
        let bus = mac()
        bus.ignoreWrites = ["F0md"]
        let journal = MemoryJournal()
        var session: FanControlSession!
        var sleeps = 0
        let hardware = driver(bus) {
            sleeps += 1
            if sleeps == 1 { session.requestAbort() }
            if sleeps == 2 {
                XCTAssertTrue(journal.isMarked)
                bus.ignoreWrites = []
                bus.setUInt8("F0md", 1)
            }
        }
        session = FanControlSession(hardware: hardware, journal: journal, now: { self.clock.now })
        defer { session = nil }
        let result = session.apply(target, client: UUID())
        XCTAssertEqual(result.error?.code, .aborted)
        XCTAssertEqual(sleeps, 2)
        XCTAssertEqual(bus.modeValue(0), 0)
        XCTAssertFalse(bus.number("F0Tg") == 2950)
        XCTAssertFalse(journal.isMarked)
    }

    func testFaultyOptionalKeyDoesNotPreventReleasingReadableModesOnLaunch() throws {
        for family in [FanTopology.Family.appleSilicon, .intel] {
            let bus = family == .intel ? FakeSMCBus.intel() : mac()
            let key = family == .intel ? "FS! " : "Ftst"
            bus.setUInt8(family == .intel ? "F0Md" : "F0md", 1)
            bus.failReads[key] = .firmware(0x82)
            let hardware = driver(bus, family)
            XCTAssertThrowsError(try hardware.applyManual(target, shouldAbort: { false }))
            XCTAssertTrue(bus.writtenKeys.isEmpty)
            let journal = MemoryJournal()
            journal.mark()
            let session = FanControlSession(hardware: hardware, journal: journal, now: { self.clock.now })
            session.recoverOnLaunch()
            XCTAssertEqual(bus.modeValue(0), 0)
            XCTAssertTrue(session.handBackPending)
            XCTAssertTrue(journal.isMarked)
            bus.failReads.removeAll()
            session.tick()
            XCTAssertFalse(session.handBackPending)
            XCTAssertFalse(journal.isMarked)
        }
    }

    func testFaultyFirstModeDoesNotBlockReleasingSecondFanOnLaunch() {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        bus.failReads["F0md"] = .firmware(0x82)
        bus.setUInt8("F1md", 1)
        let hardware = driver(bus)
        XCTAssertThrowsError(try hardware.restoreAuto())
        XCTAssertEqual(bus.modeValue(1), 0)
        bus.failReads.removeAll()
        XCTAssertNoThrow(try hardware.restoreAuto())
    }

    func testMissingKeyOnLaunchBlocksNewControlUntilRecovery() throws {
        let bus = mac()
        bus.remove("F0md")
        bus.setFloat("F0Tg", 2950)
        let journal = MemoryJournal()
        journal.mark()
        let hardware = driver(bus)
        let session = FanControlSession(hardware: hardware, journal: journal, now: { self.clock.now })
        session.recoverOnLaunch()
        XCTAssertTrue(session.handBackPending)
        XCTAssertTrue(journal.isMarked)
        XCTAssertNil(try hardware.readFans()[0].manual)
        XCTAssertEqual(session.apply(target, client: UUID()).error?.code, .handBackFailed)
        XCTAssertTrue(bus.writtenKeys.isEmpty)
        bus.setUInt8("F0md", 1)
        session.tick()
        XCTAssertEqual(bus.modeValue(0), 0)
        XCTAssertFalse(session.handBackPending)
        XCTAssertFalse(journal.isMarked)
        XCTAssertEqual(session.lastHandBack?.reason, .recovered)
    }

    func testUnreadableOrUnknownModeIsNotAutomatic() throws {
        let bus = mac()
        let hardware = driver(bus)
        _ = try hardware.applyManual(target, shouldAbort: { false })
        bus.remove("F0md")
        XCTAssertNil(try hardware.readFans()[0].manual)
        XCTAssertThrowsError(try hardware.restoreAuto())
        XCTAssertEqual(bus.number("F0Tg"), 2950)
        bus.setUInt8("F0md", 2)
        bus.ignoreWrites = ["F0md"]
        XCTAssertNil(try hardware.readFans()[0].manual)
        XCTAssertThrowsError(try hardware.restoreAuto())
        XCTAssertEqual(bus.number("F0Tg"), 2950)
        bus.setUInt8("F0md", 3)
        XCTAssertEqual(try hardware.readFans()[0].manual, false)
        XCTAssertNoThrow(try hardware.restoreAuto())
    }

    func testFailedModeResetPreservesTargetAndStillReleasesOtherFan() throws {
        let bus = FakeSMCBus.appleSilicon(locked: false, lowercaseMode: true, forceTest: false)
        let hardware = driver(bus)
        _ = try hardware.applyManual(target + [FanTarget(fan: 1, rpm: 2800)], shouldAbort: { false })
        bus.failWrites["F0md"] = .firmware(0x82)
        XCTAssertThrowsError(try hardware.restoreAuto())
        XCTAssertEqual(bus.number("F0Tg"), 2950)
        XCTAssertEqual(bus.modeValue(1), 0)
    }

    func testIntelRequiresAllAvailableModeIndicatorsToConfirmAutomatic() throws {
        let bus = FakeSMCBus.intel()
        let hardware = driver(bus, .intel)
        XCTAssertEqual(try hardware.readFans()[0].manual, false)
        bus.remove("F0Md")
        XCTAssertNil(try hardware.readFans()[0].manual)
        XCTAssertThrowsError(try hardware.restoreAuto())
        bus.setUInt8("F0Md", 0)
        bus.remove("FS! ")
        XCTAssertNil(try hardware.readFans()[0].manual)
        XCTAssertThrowsError(try hardware.restoreAuto())
        bus.setUInt16("FS! ", 0x8001)
        try hardware.restoreAuto()
        XCTAssertEqual(bus.number("FS! "), 0x8000)
    }

    func testForceTestReleaseMustBeConfirmed() throws {
        let bus = FakeSMCBus.appleSilicon(locked: true, lowercaseMode: false, forceTest: true)
        let hardware = driver(bus)
        _ = try hardware.applyManual(target, shouldAbort: { false })
        bus.ignoreWrites = ["Ftst"]
        XCTAssertThrowsError(try hardware.restoreAuto()) {
            XCTAssertEqual(($0 as? FanControlError)?.code, .handBackFailed)
        }
        bus.ignoreWrites = []
        try hardware.restoreAuto()
        XCTAssertEqual(bus.number("Ftst"), 0)
    }

    func testEmptyTemperatureProbeRetriesAndKeepsTemporarilyInvalidSensors() {
        let bus = FakeSMCBus()
        let hardware = driver(bus)
        XCTAssertNil(hardware.hottestTemperature())
        bus.setFloat("Tp00", 0)
        bus.setFloat("Tg00", 52)
        clock.advance(5)
        XCTAssertEqual(hardware.hottestTemperature(), 52)
        bus.setFloat("Tp00", 100)
        XCTAssertEqual(hardware.hottestTemperature(), 100)
    }

    func testLargeGPUSensorSetDoesNotHideHotCPU() {
        let bus = mac()
        for i in 0..<90 { bus.setFloat(String(format: "Tg%02d", i), 50) }
        bus.setFloat("Tp01", 105)
        XCTAssertEqual(driver(bus).hottestTemperature(), 105)
    }

    func testHeartbeatChecksControlEvenAtMinimumRPM() throws {
        for lostMode in [false, true] {
            let bus = mac()
            let journal = MemoryJournal()
            let session = FanControlSession(hardware: driver(bus), journal: journal, now: { self.clock.now })
            let client = UUID()
            let minimum = [FanTarget(fan: 0, rpm: 1000)]
            XCTAssertEqual(session.apply(minimum, client: client).targets, minimum)
            bus.clearWrites()
            XCTAssertTrue(session.heartbeat(client: client).ownedByCaller)
            XCTAssertTrue(bus.writtenKeys.isEmpty)
            if lostMode { bus.setUInt8("F0md", 0) } else { bus.setFloat("F0Tg", 2000) }
            let result = session.heartbeat(client: client)
            XCTAssertEqual(result.error?.code, lostMode ? .modeNotConfirmed : .targetNotConfirmed)
            XCTAssertFalse(result.controlling)
            XCTAssertTrue(result.targets.isEmpty)
            XCTAssertFalse(journal.isMarked)
            XCTAssertEqual(bus.modeValue(0), 0)
        }
    }

    func testMarkerRequiredBeforeWritesAndShutdownRejectsFurtherRequests() {
        let bus = mac()
        let journal = FaultyJournal()
        let session = FanControlSession(hardware: driver(bus), journal: journal, now: { self.clock.now })
        let client = UUID()
        XCTAssertEqual(session.apply(target, client: client).error?.code, .writeFailed)
        XCTAssertTrue(bus.writtenKeys.isEmpty)
        journal.failMark = false
        XCTAssertNil(session.apply(target, client: client).error)
        journal.failClear = true
        session.shutdown()
        XCTAssertTrue(session.handBackPending)
        XCTAssertEqual(session.apply(target, client: client).error?.code, .aborted)
        journal.failClear = false
        session.tick()
        XCTAssertFalse(session.handBackPending)
        XCTAssertFalse(journal.isMarked)
        XCTAssertEqual(bus.modeValue(0), 0)
    }

    private final class FaultyJournal: FanOwnershipJournal {
        var isMarked = false
        var failMark = true
        var failClear = false
        func mark() { if !failMark { isMarked = true } }
        func clear() { if !failClear { isMarked = false } }
    }
}
