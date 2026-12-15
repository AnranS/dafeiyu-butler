import Foundation
import IOKit

// GPU、温度、风扇与 CPU 型号。
// - GPU：IORegistry 中 IOAccelerator 的 PerformanceStatistics（公开的注册表属性，无需权限）
// - 温度 / 风扇：AppleSMC（只读，不写任何键）

public struct GPUStat: Sendable {
    public var name: String
    public var cores: Int?
    /// 0...1
    public var utilization: Double
    public var renderer: Double
    public var tiler: Double
    /// 正在使用的显存（Apple 芯片为统一内存中分给 GPU 的部分）
    public var memoryInUse: Int64
    public var memoryAllocated: Int64
}

public struct FanStat: Sendable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public var rpm: Double
    public var minRPM: Double
    public var maxRPM: Double
    /// 0...1：在最低到最高转速之间的位置
    public var level: Double { maxRPM > minRPM ? max(0, min(1, (rpm - minRPM) / (maxRPM - minRPM))) : 0 }
}

public struct SensorStat: Sendable {
    /// 性能核（或所有 CPU 传感器）平均温度
    public var cpu: Double?
    public var cpuMax: Double?
    /// 能效核平均温度
    public var efficiencyCores: Double?
    public var gpu: Double?
    public var battery: Double?
    public var fans: [FanStat] = []
}

public struct CPUInfo: Sendable {
    public var model: String
    public var performanceCores: Int
    public var efficiencyCores: Int
    public var logicalCores: Int

    public static let current: CPUInfo = {
        func str(_ name: String) -> String {
            var size = 0
            guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
            var buf = [CChar](repeating: 0, count: size)
            sysctlbyname(name, &buf, &size, nil, 0)
            return String(cString: buf)
        }
        func int(_ name: String) -> Int {
            var v: Int32 = 0
            var size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &v, &size, nil, 0) == 0 ? Int(v) : 0
        }
        let logical = ProcessInfo.processInfo.activeProcessorCount
        var p = int("hw.perflevel0.physicalcpu"), e = int("hw.perflevel1.physicalcpu")
        if p == 0 && e == 0 { p = logical }   // Intel：没有性能核 / 能效核之分
        return CPUInfo(model: str("machdep.cpu.brand_string"), performanceCores: p, efficiencyCores: e, logicalCores: logical)
    }()

    public var summary: String {
        efficiencyCores > 0 ? L("\(performanceCores) 性能核 + \(efficiencyCores) 能效核") : L("\(logicalCores) 核")
    }
}

public enum GPUReader {
    public static func read() -> GPUStat? {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var best: GPUStat?
        while case let service = IOIteratorNext(iter), service != 0 {
            defer { IOObjectRelease(service) }
            guard let perf = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            func num(_ k: String) -> Double { (perf[k] as? NSNumber)?.doubleValue ?? 0 }
            let model = IORegistryEntryCreateCFProperty(service, "model" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            let name: String
            if let s = model as? String { name = s }
            else if let d = model as? Data { name = String(decoding: d.filter { $0 != 0 }, as: UTF8.self) }
            else { name = "GPU" }
            let cores = (IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber)?.intValue
            // Apple 芯片：Device Utilization %；Intel / AMD：GPU Activity(%)
            let util = perf["Device Utilization %"] != nil ? num("Device Utilization %") : num("GPU Activity(%)")
            let stat = GPUStat(name: name, cores: cores, utilization: util / 100,
                               renderer: num("Renderer Utilization %") / 100, tiler: num("Tiler Utilization %") / 100,
                               memoryInUse: Int64(num("In use system memory") > 0 ? num("In use system memory") : num("vramUsedBytes")),
                               memoryAllocated: Int64(num("Alloc system memory")))
            // 有多块 GPU 时取最忙的一块
            if best == nil || stat.utilization > best!.utilization { best = stat }
        }
        return best
    }
}

/// AppleSMC 只读访问。
public final class SMCReader: @unchecked Sendable {
    private struct Vers { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
    private struct PLimit { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, mem: UInt32 = 0 }
    /// 末尾的 pad 让布局与 C 结构体一致（Swift 嵌套结构体不带尾部填充）
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0; var attributes: UInt8 = 0; var pad: (UInt8, UInt8, UInt8) = (0, 0, 0) }
    private struct Param {
        var key: UInt32 = 0
        var vers = Vers()
        var pLimit = PLimit()
        var keyInfo = KeyInfo()
        var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
            (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private struct Key { let code: UInt32; let info: KeyInfo }

    private var connection: io_connect_t = 0
    private var groups: [String: [Key]] = [:]
    private var fanKeys: [(actual: Key, min: Key?, max: Key?)] = []
    private var fanLimits: [Int: (Double, Double)] = [:]
    private var prepared = false

    public init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return }
        defer { IOObjectRelease(service) }
        if IOServiceOpen(service, mach_task_self_, 0, &connection) != KERN_SUCCESS { connection = 0 }
        precondition(MemoryLayout<Param>.stride == 80, "SMC 参数结构体布局错误")  // l10n:keep
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    public var isAvailable: Bool { connection != 0 }

    private static func fourCC(_ s: String) -> UInt32 { s.utf8.reduce(0) { ($0 << 8) | UInt32($1) } }
    private static func string(_ v: UInt32) -> String {
        String(bytes: [24, 16, 8, 0].map { UInt8((v >> $0) & 0xFF) }, encoding: .ascii) ?? ""
    }

    private func call(_ input: inout Param) -> Param? {
        guard connection != 0 else { return nil }
        var out = Param()
        var outSize = MemoryLayout<Param>.stride
        let kr = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<Param>.stride, &out, &outSize)
        return kr == KERN_SUCCESS && out.result == 0 ? out : nil
    }

    private func info(_ code: UInt32) -> KeyInfo? {
        var p = Param()
        p.key = code
        p.data8 = 9   // SMC_CMD_READ_KEYINFO
        return call(&p)?.keyInfo
    }

    private func read(_ key: Key) -> Double? {
        var p = Param()
        p.key = key.code
        p.keyInfo.dataSize = key.info.dataSize
        p.data8 = 5   // SMC_CMD_READ_BYTES
        guard let o = call(&p) else { return nil }
        let bytes = withUnsafeBytes(of: o.bytes) { Array($0.prefix(Int(key.info.dataSize))) }
        switch SMCReader.string(key.info.dataType) {
        case "flt ":
            guard bytes.count >= 4 else { return nil }
            return Double(bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) })
        case "fpe2":
            guard bytes.count >= 2 else { return nil }
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1])) / 4
        case "sp78":
            guard bytes.count >= 2 else { return nil }
            return Double(Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))) / 256
        case "ui8 ":
            return bytes.first.map(Double.init)
        default:
            return nil
        }
    }

    private func key(_ name: String) -> Key? {
        let code = SMCReader.fourCC(name)
        return info(code).map { Key(code: code, info: $0) }
    }

    /// 枚举一次所有键，挑出温度传感器（较慢，约 0.2 秒；只做一次）
    private func prepare() {
        prepared = true
        guard connection != 0, let countKey = key("#KEY") else { return }
        var p = Param()
        p.key = countKey.code
        p.keyInfo.dataSize = countKey.info.dataSize
        p.data8 = 5
        guard let o = call(&p) else { return }
        let b = withUnsafeBytes(of: o.bytes) { Array($0.prefix(4)) }
        let count = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
        var found: [String: [Key]] = [:]
        for i in 0..<min(count, 10_000) {
            var q = Param()
            q.data8 = 8   // SMC_CMD_READ_INDEX
            q.data32 = i
            guard let r = call(&q) else { continue }
            let name = SMCReader.string(r.key)
            guard name.hasPrefix("T"), name.count == 4 else { continue }
            let group: String
            switch String(name.prefix(2)) {
            case "Tp": group = "p"
            case "Te": group = "e"
            case "Tg": group = "g"
            case "TB": group = "b"
            case "TC": group = "p"   // Intel CPU
            case "TG": group = "g"   // Intel GPU
            default: continue
            }
            guard let inf = info(r.key) else { continue }
            let k = Key(code: r.key, info: inf)
            // 只保留当前读数合理的传感器
            if let v = read(k), v > 5, v < 130 { found[group, default: []].append(k) }
        }
        // 每组最多取 16 个，控制每次采样的开销
        groups = found.mapValues { Array($0.prefix(16)) }
        if let n = key("FNum").flatMap(read) {
            for i in 0..<Int(n) {
                if let a = key("F\(i)Ac") { fanKeys.append((a, key("F\(i)Mn"), key("F\(i)Mx"))) }
            }
        }
    }

    public func read() -> SensorStat {
        if !prepared { prepare() }
        var s = SensorStat()
        func avg(_ g: String) -> (Double, Double)? {
            let vals = (groups[g] ?? []).compactMap(read).filter { $0 > 5 && $0 < 130 }
            guard !vals.isEmpty else { return nil }
            return (vals.reduce(0, +) / Double(vals.count), vals.max()!)
        }
        if let p = avg("p") { s.cpu = p.0; s.cpuMax = p.1 }
        if let e = avg("e") {
            s.efficiencyCores = e.0
            if s.cpu == nil { s.cpu = e.0; s.cpuMax = e.1 }
        }
        s.gpu = avg("g")?.0
        s.battery = avg("b")?.0
        for (i, f) in fanKeys.enumerated() {
            if let rpm = read(f.actual) {
                // 最低 / 最高转速是风扇的固定参数，读到过一次就不再读
                let limits: (Double, Double)
                if let known = fanLimits[i] {
                    limits = known
                } else {
                    limits = (f.min.flatMap(read) ?? 0, f.max.flatMap(read) ?? 0)
                    if limits.1 > 0 { fanLimits[i] = limits }
                }
                s.fans.append(FanStat(index: i, rpm: rpm, minRPM: limits.0, maxRPM: limits.1))
            }
        }
        return s
    }
}
