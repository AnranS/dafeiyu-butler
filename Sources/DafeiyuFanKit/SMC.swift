import Foundation

// SMC 的键、值、编码和读写接口。
//
// 数据格式参考 macos-smc-fan（MIT，Copyright (c) 2026 Alexander Goodkind，https://github.com/agoodkind/macos-smc-fan）
// 和 Stats（MIT，Copyright (c) 2019 Serhiy Mytrovtsiy，https://github.com/exelban/stats）整理的事实：
// - 整数（ui8 / ui16 / ui32）和定点数（fpe2、sp78）是大端；
// - flt（Apple 芯片的转速）是本机字节序，Intel 和 Apple 芯片上都是小端；
// - fpe2（Intel 的转速）是 14.2 定点：原始值除以 4。
// 代码为独立实现，许可证全文见 CREDITS.md。

/// 四个字符的 SMC 键，比如 F0Tg（0 号风扇的目标转速）
public struct SMCKey: Hashable, Sendable, CustomStringConvertible {
    public let code: UInt32

    public init(code: UInt32) { self.code = code }

    /// 不是正好 4 个 ASCII 字符时返回 nil
    public init?(_ name: String) {
        let bytes = Array(name.utf8)
        guard bytes.count == 4, bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else { return nil }
        code = bytes.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    public var name: String {
        String(decoding: [24, 16, 8, 0].map { UInt8((code >> UInt32($0)) & 0xFF) }, as: UTF8.self)
    }

    public var description: String { name }

    /// 第 index 台风扇的键：F{index}{suffix}。风扇编号是一位数（SMC 最多 10 台）
    public static func fan(_ index: Int, _ suffix: String) -> SMCKey {
        SMCKey("F\(index)\(suffix)") ?? SMCKey(code: 0)
    }

    public static let fanCount = SMCKey("FNum")!
    /// Apple 芯片（M1–M4）的诊断开关：写 1 后 thermalmonitord 让出风扇模式（M5 上没有这个键）
    public static let forceTest = SMCKey("Ftst")!
    /// Intel 的强制位掩码：第 n 位是 1 表示第 n 台风扇由软件控制
    public static let legacyForceMask = SMCKey("FS! ")!
    public static let keyCount = SMCKey("#KEY")!
}

/// 读出来的一个值：类型（四个字符，比如 "flt "）和原始字节（长度就是这个键的大小）
public struct SMCValue: Equatable, Sendable {
    public var type: String
    public var bytes: [UInt8]

    public init(type: String, bytes: [UInt8]) {
        self.type = type
        self.bytes = bytes
    }

    /// 按类型解成数字；不认识的类型、长度不对时为 nil
    public var number: Double? { SMCCodec.decode(self) }
}

public enum SMCError: Error, Equatable, Sendable {
    /// 打不开 AppleSMC
    case unavailable
    /// 写需要 root（kIOReturnNotPrivileged）
    case notPrivileged
    /// IOKit 调用失败（kern_return_t）
    case ioKit(Int32)
    /// SMC 固件拒绝（result 字节：0x82 命令被拒、0x84 键不存在、0x86 只读……）
    case firmware(UInt8)
    /// 这个键在这台机器上不存在
    case keyNotFound(String)
    /// 要写的字节数和键的大小对不上
    case sizeMismatch(String)
    /// 不知道怎么编码成这个键的类型
    case unsupportedType(String, String)

    public static let badCommand: UInt8 = 0x82
    public static let notFoundCode: UInt8 = 0x84
}

/// 读写 SMC 的最底层。真机是 IOKitSMCBus（IOKit 的 AppleSMC），测试里是内存里的假 SMC
public protocol SMCBus: AnyObject {
    /// 读一个键（类型、大小、值）。键不存在时抛 keyNotFound
    func read(_ key: SMCKey) throws -> SMCValue
    /// 写一个键：字节数必须正好是这个键的大小
    func write(_ key: SMCKey, _ bytes: [UInt8]) throws
    /// 一共有多少个键（#KEY）
    func keyCount() throws -> Int
    /// 第 index 个键的名字（枚举传感器用，只读）
    func key(at index: Int) throws -> SMCKey
}

public extension SMCBus {
    /// 读出来解成数字；读不到、解不出来时为 nil
    func number(_ key: SMCKey) -> Double? { (try? read(key))?.number }
    /// 这个键存不存在（大小大于 0 才算）
    func exists(_ key: SMCKey) -> Bool { ((try? read(key))?.bytes.count ?? 0) > 0 }
}

/// 只读包装：所有写入直接拒绝（命令行 dafeiyu fans 用它，保证只看不改）
public final class ReadOnlySMCBus: SMCBus {
    private let base: SMCBus

    public init(_ base: SMCBus) { self.base = base }

    public func read(_ key: SMCKey) throws -> SMCValue { try base.read(key) }
    public func write(_ key: SMCKey, _ bytes: [UInt8]) throws { throw SMCError.notPrivileged }
    public func keyCount() throws -> Int { try base.keyCount() }
    public func key(at index: Int) throws -> SMCKey { try base.key(at: index) }
}

/// 各种类型的编码、解码
public enum SMCCodec {
    public static func decode(_ v: SMCValue) -> Double? {
        let b = v.bytes
        switch v.type {
        case "flt ":
            guard b.count >= 4 else { return nil }
            let bits = UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
            return Double(Float(bitPattern: bits))
        case "fpe2":
            guard b.count >= 2 else { return nil }
            return Double(UInt16(b[0]) << 8 | UInt16(b[1])) / 4
        case "sp78":
            guard b.count >= 2 else { return nil }
            return Double(Int16(bitPattern: UInt16(b[0]) << 8 | UInt16(b[1]))) / 256
        case "ui8 ", "flag":
            return b.first.map(Double.init)
        case "ui16":
            guard b.count >= 2 else { return nil }
            return Double(UInt16(b[0]) << 8 | UInt16(b[1]))
        case "ui32":
            guard b.count >= 4 else { return nil }
            return Double(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
        default:
            return nil
        }
    }

    /// 转速编码：只接受整数转速（有的芯片存目标时会量化，写小数读回对不上）。
    /// flt 写成小端 IEEE 754；fpe2 写成大端 14.2 定点（最大 16383 转）
    public static func encodeRPM(_ rpm: Int, as type: String, size: Int, key: String = "") throws -> [UInt8] {
        guard rpm >= 0 else { throw SMCError.unsupportedType(key, type) }
        switch (type, size) {
        case ("flt ", 4):
            let bits = Float(rpm).bitPattern
            return [UInt8(bits & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits >> 16 & 0xFF), UInt8(bits >> 24 & 0xFF)]
        case ("fpe2", 2):
            guard rpm <= 16383 else { throw SMCError.unsupportedType(key, type) }
            let raw = UInt16(rpm) << 2
            return [UInt8(raw >> 8), UInt8(raw & 0xFF)]
        default:
            throw SMCError.unsupportedType(key, type)
        }
    }

    /// 无符号整数编码（模式、Ftst、强制位掩码），按键的大小写成大端
    public static func encodeUnsigned(_ value: UInt32, size: Int) -> [UInt8] {
        (0..<size).map { i in UInt8(truncatingIfNeeded: value >> UInt32(8 * (size - 1 - i))) }
    }
}
