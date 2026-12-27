import Foundation
@testable import DafeiyuFanKit

/// 内存里的假 SMC：按芯片家族模拟风扇键的行为，记下每一次写入。测试从不碰真的 SMC。
///
/// - appleSilicon(locked: false)：像 M1 / M5，直接写模式 1 就能切手动
/// - appleSilicon(locked: true)：像 M3 / M4，模式读出来是 3，写模式会被固件拒绝（0x82），
///   写 Ftst=1 之后再重试 unlockAfterAttempts 次才成功；Ftst 写回 0 后没在手动的风扇回到 3（thermalmonitord 接回去）
/// - intel：目标是 fpe2，F{n}Md 加 FS! 强制位掩码
final class FakeSMCBus: SMCBus {
    struct Entry {
        var type: String
        var bytes: [UInt8]
    }

    private let lock = NSLock()
    private var keys: [String: Entry] = [:]
    private(set) var writes: [(key: String, bytes: [UInt8])] = []

    var failReads: [String: SMCError] = [:]
    /// 写这个键时抛这个错（值不变）
    var failWrites: [String: SMCError] = [:]
    /// 写这个键时抛错，但值照样写进去（macos-smc-fan 记下的 F%dTg 回 0x87 的现象）
    var failButApply: [String: SMCError] = [:]
    /// 写这个键时说成功，但值不变（SMC 没收下）
    var ignoreWrites: Set<String> = []
    /// 存目标转速时怎么改（模拟会量化的芯片）
    var storeTarget: ((Double) -> Double)?

    var locked = false
    var unlockAfterAttempts = 3
    private var attemptsSinceForceTest = 0

    func entry(_ name: String) -> Entry? { lock.lock(); defer { lock.unlock() }; return keys[name] }
    func set(_ name: String, _ entry: Entry) { lock.lock(); keys[name] = entry; lock.unlock() }
    func remove(_ name: String) { lock.lock(); keys[name] = nil; lock.unlock() }
    func clearWrites() { lock.lock(); writes.removeAll(); lock.unlock() }
    var writtenKeys: [String] { lock.lock(); defer { lock.unlock() }; return writes.map(\.key) }

    func setFloat(_ name: String, _ v: Double) {
        let bits = Float(v).bitPattern
        set(name, Entry(type: "flt ", bytes: [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24 & 0xFF)]))
    }

    func setFPE2(_ name: String, _ v: Double) {
        let raw = UInt16(v * 4)
        set(name, Entry(type: "fpe2", bytes: [UInt8(raw >> 8), UInt8(raw & 0xFF)]))
    }

    func setUInt8(_ name: String, _ v: UInt8) { set(name, Entry(type: "ui8 ", bytes: [v])) }
    func setUInt16(_ name: String, _ v: UInt16) { set(name, Entry(type: "ui16", bytes: [UInt8(v >> 8), UInt8(v & 0xFF)])) }

    func number(_ name: String) -> Double? { entry(name).flatMap { SMCCodec.decode(SMCValue(type: $0.type, bytes: $0.bytes)) } }

    // MARK: SMCBus

    func read(_ key: SMCKey) throws -> SMCValue {
        if let error = failReads[key.name] { throw error }
        guard let e = entry(key.name) else { throw SMCError.keyNotFound(key.name) }
        return SMCValue(type: e.type, bytes: e.bytes)
    }

    func write(_ key: SMCKey, _ bytes: [UInt8]) throws {
        lock.lock()
        defer { lock.unlock() }
        let name = key.name
        writes.append((name, bytes))
        guard var e = keys[name] else { throw SMCError.keyNotFound(name) }
        guard bytes.count == e.bytes.count else { throw SMCError.sizeMismatch(name) }
        if let err = failWrites[name] { throw err }
        if ignoreWrites.contains(name) { return }
        let isMode = name.hasPrefix("F") && (name.hasSuffix("md") || name.hasSuffix("Md"))
        if isMode && locked {
            let ftst = keys["Ftst"]?.bytes.first ?? 0
            if ftst != 1 { throw SMCError.firmware(0x82) }
            attemptsSinceForceTest += 1
            if attemptsSinceForceTest < unlockAfterAttempts { throw SMCError.firmware(0x82) }
        }
        var stored = bytes
        if name.hasSuffix("Tg"), let storeTarget, let v = SMCCodec.decode(SMCValue(type: e.type, bytes: bytes)),
           let encoded = try? Self.encodeAny(storeTarget(v), type: e.type) {
            stored = encoded
        }
        e.bytes = stored
        keys[name] = e
        if name == "Ftst" {
            attemptsSinceForceTest = 0
            // Ftst 写回 0：thermalmonitord 接回去，没在手动的风扇读出来是 3
            if bytes.first == 0 && locked {
                for k in keys.keys where k.hasPrefix("F") && (k.hasSuffix("md") || k.hasSuffix("Md")) && keys[k]?.bytes.first != 1 {
                    keys[k]?.bytes = [3]
                }
            }
        }
        if let err = failButApply[name] { throw err }
    }

    func keyCount() throws -> Int { lock.lock(); defer { lock.unlock() }; return keys.count }

    func key(at index: Int) throws -> SMCKey {
        lock.lock()
        defer { lock.unlock() }
        let sorted = keys.keys.sorted()
        guard sorted.indices.contains(index), let k = SMCKey(sorted[index]) else { throw SMCError.firmware(0x84) }
        return k
    }

    private static func encodeAny(_ v: Double, type: String) throws -> [UInt8] {
        if type == "flt " {
            let bits = Float(v).bitPattern
            return [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24 & 0xFF)]
        }
        let raw = UInt16(max(0, v) * 4)
        return [UInt8(raw >> 8), UInt8(raw & 0xFF)]
    }

    // MARK: 机型

    /// Apple 芯片：fans 是每台的 (最低, 最高)
    static func appleSilicon(locked: Bool, lowercaseMode: Bool, forceTest: Bool,
                             fans: [(Double, Double)] = [(1200, 5800), (1300, 6100)]) -> FakeSMCBus {
        let bus = FakeSMCBus()
        bus.locked = locked
        bus.setUInt8("FNum", UInt8(fans.count))
        for (i, f) in fans.enumerated() {
            bus.setFloat("F\(i)Mn", f.0)
            bus.setFloat("F\(i)Mx", f.1)
            bus.setFloat("F\(i)Ac", 0)
            bus.setFloat("F\(i)Tg", 0)
            bus.setUInt8("F\(i)" + (lowercaseMode ? "md" : "Md"), locked ? 3 : 0)
        }
        if forceTest { bus.setUInt8("Ftst", 0) }
        bus.setFloat("Tp01", 62)
        bus.setFloat("Te05", 48)
        bus.setFloat("Tg05", 55)
        bus.setFloat("TB0T", 33)   // 电池：不算进最热
        bus.setUInt32("#KEY", 0)
        return bus
    }

    static func intel(fans: [(Double, Double)] = [(1200, 6000)]) -> FakeSMCBus {
        let bus = FakeSMCBus()
        bus.setUInt8("FNum", UInt8(fans.count))
        for (i, f) in fans.enumerated() {
            bus.setFPE2("F\(i)Mn", f.0)
            bus.setFPE2("F\(i)Mx", f.1)
            bus.setFPE2("F\(i)Ac", 1800)
            bus.setFPE2("F\(i)Tg", 1800)
            bus.setUInt8("F\(i)Md", 0)
        }
        bus.setUInt16("FS! ", 0)
        bus.set("TC0P", Entry(type: "sp78", bytes: [0x40, 0x00]))   // 64 °C
        bus.set("TG0P", Entry(type: "sp78", bytes: [0x38, 0x80]))   // 56.5 °C
        return bus
    }

    func setUInt32(_ name: String, _ v: UInt32) { set(name, Entry(type: "ui32", bytes: SMCCodec.encodeUnsigned(v, size: 4))) }

    func modeValue(_ fan: Int) -> UInt8? { (entry("F\(fan)md") ?? entry("F\(fan)Md"))?.bytes.first }
}

/// 假时钟：sleep 只是把时间往前拨
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: TimeInterval = 1000

    var now: TimeInterval { lock.lock(); defer { lock.unlock() }; return t }
    func advance(_ s: TimeInterval) { lock.lock(); t += s; lock.unlock() }
}

final class MemoryJournal: FanOwnershipJournal {
    var isMarked = false
    func mark() { isMarked = true }
    func clear() { isMarked = false }
}
