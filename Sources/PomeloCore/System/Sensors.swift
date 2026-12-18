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
    /// 系统定的目标转速（SMC 的 FxTg，只读）；读不到是 nil
    public var targetRPM: Double? = nil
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
    /// 固态硬盘（NAND）温度：SMC 里 TH 开头的传感器
    public var ssd: Double?
    public var battery: Double?
    public var fans: [FanStat] = []
    /// 整机功耗（瓦）：SMC 的 PSTR 传感器。苹果没有公开这个传感器，读不到的机器上是 nil
    public var systemPower: Double?
}

public struct CPUInfo: Sendable {
    /// 一组核心（hw.perflevelN）
    public struct Tier: Sendable, Equatable {
        /// 系统给的名字：Super / Performance / Efficiency
        public var name: String
        public var count: Int

        public init(_ name: String, _ count: Int) {
            self.name = name
            self.count = count
        }

        /// “超级核”“性能核”“能效核”
        public var title: String { CPUInfo.tierTitle(name) }
        /// 核心编号前面的字母：S / P / E
        public var letter: String { name.first.map { String($0).uppercased() } ?? "" }
    }

    /// 画每个核心时的一格
    public struct CoreSlot: Sendable, Equatable {
        /// 在 CPUStat.perCore 里的下标（就是逻辑核心的编号）
        public var index: Int
        /// 在第几组（0 是最快的那一组）；不分组的是 0
        public var tier: Int
        /// 组内第几个（从 1 开始）；不分组的就是编号 + 1
        public var number: Int
        /// “S3”“P12”“E1”；不分组的只写编号
        public var label: String
    }

    public var model: String
    /// 核心分组，快的在前。Apple 芯片有两组：M5 Pro / Max / Ultra 是 Super + Performance，其余是 Performance + Efficiency；
    /// Intel 不分组（空）
    public var tiers: [Tier]
    /// 每个逻辑核心在第几组，顺序和 CPUStat.perCore 一样；不分组时为空
    public var coreTiers: [Int]
    public var logicalCores: Int

    public init(model: String, tiers: [Tier] = [], coreTiers: [Int] = [], logicalCores: Int) {
        self.model = model
        self.tiers = tiers.count > 1 ? tiers : []
        self.coreTiers = self.tiers.isEmpty ? [] : coreTiers
        self.logicalCores = logicalCores
    }

    public static let current: CPUInfo = {
        let logical = ProcessInfo.processInfo.activeProcessorCount
        var tiers: [Tier] = []
        for level in 0..<Int(min(8, Sysctl.int("hw.nperflevels") ?? 0)) {
            guard let count = Sysctl.int("hw.perflevel\(level).physicalcpu"), count > 0 else { continue }
            tiers.append(Tier(Sysctl.string("hw.perflevel\(level).name") ?? (level == 0 ? "Performance" : "Efficiency"), Int(count)))
        }
        if tiers.count < 2 { tiers = [] }   // Intel、虚拟机：不分组
        let total = max(logical, tiers.reduce(0) { $0 + $1.count })
        var map = coreTiers(clusterTypes: readClusterTypes(), tiers: tiers, logical: total)
        if map.isEmpty { map = legacyCoreTiers(tiers: tiers, logical: total) }
        return CPUInfo(model: Sysctl.string("machdep.cpu.brand_string") ?? "", tiers: tiers, coreTiers: map, logicalCores: logical)
    }()

    /// “超级核”“性能核”“能效核”；不认得的名字原样显示
    public static func tierTitle(_ name: String) -> String {
        switch name.lowercased() {
        case "super": return L("超级核")
        case "performance": return L("性能核")
        case "efficiency": return L("能效核")
        default: return name
        }
    }

    private func count(_ name: String) -> Int { tiers.first { $0.name.lowercased() == name }?.count ?? 0 }
    /// 超级核的个数（M5 Pro / Max / Ultra 才有）
    public var superCores: Int { count("super") }
    /// 性能核的个数；不分组的（Intel）算全部
    public var performanceCores: Int { tiers.isEmpty ? logicalCores : count("performance") }
    /// 能效核的个数
    public var efficiencyCores: Int { count("efficiency") }

    /// “10 超级核 + 20 性能核”“12 性能核 + 4 能效核”“8 核”
    public var summary: String {
        tiers.isEmpty ? L("\(logicalCores) 核") : tiers.map { "\($0.count) \($0.title)" }.joined(separator: " + ")
    }

    /// “10S + 20P”“12P + 4E”“8 核”：地方小的时候用
    public var shortSummary: String {
        tiers.isEmpty ? L("\(logicalCores) 核") : tiers.map { "\($0.count)\($0.letter)" }.joined(separator: " + ")
    }

    /// 第 index 个逻辑核心在第几组（不分组、或者超出范围的是 0）
    public func tier(ofCore index: Int) -> Int {
        coreTiers.indices.contains(index) ? coreTiers[index] : 0
    }

    /// 画每个核心的小条时的顺序和标签：慢的一组在前、快的在后（和以前“能效核在前、性能核在后”一样），组内按编号。
    /// M5 Pro / Max / Ultra 上两组核心的编号是交错的（0–9 性能核、10–14 超级核、15–24 性能核……），所以不能直接按编号画
    public func coreSlots(count: Int) -> [CoreSlot] {
        guard !tiers.isEmpty, coreTiers.count == count else {
            return (0..<count).map { CoreSlot(index: $0, tier: 0, number: $0 + 1, label: "\($0 + 1)") }
        }
        var slots: [CoreSlot] = []
        for tier in tiers.indices.reversed() {
            var n = 0
            for index in 0..<count where coreTiers[index] == tier {
                n += 1
                slots.append(CoreSlot(index: index, tier: tier, number: n, label: "\(tiers[tier].letter)\(n)"))
            }
        }
        return slots
    }

    /// 把每个核心的集群类型（设备树里的 cluster-type：P / M / E）对到分组上。
    /// 字母按 P > M > E 排，和 hw.perflevelN“快的在前”的顺序一致：以前的芯片是 P（性能核）+ E（能效核），
    /// M5 Pro / Max / Ultra 是 P（超级核）+ M（性能核）。
    /// 对不上（种类数不一样、有核心没写、每组的个数不一致）就返回空
    static func coreTiers(clusterTypes: [Int: String], tiers: [Tier], logical: Int) -> [Int] {
        guard tiers.count > 1, logical > 0, clusterTypes.count == logical else { return [] }
        let order = ["P", "M", "E"]
        let present = order.filter { clusterTypes.values.contains($0) }
        guard present.count == tiers.count else { return [] }
        var out: [Int] = []
        for cpu in 0..<logical {
            guard let kind = clusterTypes[cpu], let tier = present.firstIndex(of: kind) else { return [] }
            out.append(tier)
        }
        for (index, tier) in tiers.enumerated() where out.filter({ $0 == index }).count != tier.count { return [] }
        return out
    }

    /// 读不到设备树时的老办法：“性能核 + 能效核”的芯片（M1–M4）上编号靠前的是能效核。
    /// 别的分法不知道编号怎么排（M5 Pro / Max / Ultra 是交错的），不猜，返回空
    static func legacyCoreTiers(tiers: [Tier], logical: Int) -> [Int] {
        guard tiers.map({ $0.name.lowercased() }) == ["performance", "efficiency"],
              tiers[0].count + tiers[1].count == logical else { return [] }
        return (0..<logical).map { $0 < tiers[1].count ? 1 : 0 }
    }

    /// 设备树 /cpus 下每个核心的逻辑编号和集群类型
    static func readClusterTypes() -> [Int: String] {
        let root = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard root != 0 else { return [:] }
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(root, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var out: [Int: String] = [:]
        while true {
            let child = IOIteratorNext(iterator)
            if child == 0 { break }
            defer { IOObjectRelease(child) }
            // 逻辑编号在注册表里是个数字（老系统上是 4 个字节）；节点的名字（cpu6@100）不是编号，不能用
            let raw = IOReg.property(child, "logical-cpu-id")
            let number: Int?
            if let n = raw as? NSNumber {
                number = n.intValue
            } else if let d = raw as? Data, d.count >= 4 {
                number = d.prefix(4).enumerated().reduce(0) { $0 | (Int($1.element) << (8 * $1.offset)) }
            } else {
                number = nil
            }
            guard let number, let kind = IOReg.string(IOReg.property(child, "cluster-type")) else { continue }
            out[number] = kind.uppercased()
        }
        return out
    }
}

/// 温度那一栏的一行
public struct TemperatureRow: Sendable, Equatable {
    public var title: String
    public var value: Double?
    public var max: Double?

    public init(_ title: String, _ value: Double?, max: Double? = nil) {
        self.title = title
        self.value = value
        self.max = max
    }
}

public extension SensorStat {
    /// 温度那几行。传感器只按“性能核 / 能效核”分了两组，所以只有这种芯片才分两行说；
    /// 其余的（Intel，没有能效核的 M5 Pro / Max / Ultra）CPU 就一行。没装电池的机器没有电池那一行
    func rows(cpu info: CPUInfo, hasBattery: Bool) -> [TemperatureRow] {
        var rows: [TemperatureRow] = []
        if info.efficiencyCores > 0 {
            rows.append(TemperatureRow(L("性能核"), cpu, max: cpuMax))
            rows.append(TemperatureRow(L("能效核"), efficiencyCores))
        } else {
            rows.append(TemperatureRow("CPU", cpu, max: cpuMax))
        }
        rows.append(TemperatureRow("GPU", gpu))
        if let ssd { rows.append(TemperatureRow("SSD", ssd)) }
        if hasBattery { rows.append(TemperatureRow(L("电池"), battery)) }
        return rows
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
    private var powerKey: Key?
    private var fanKeys: [(actual: Key, min: Key?, max: Key?, target: Key?)] = []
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

    /// 功耗读数像不像真的：大于 0，不超过 2000 瓦（Mac Pro 的电源也就 1400 瓦）
    static func plausiblePower(_ watts: Double) -> Bool { watts.isFinite && watts > 0.05 && watts < 2000 }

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
            case "TH": group = "s"   // 固态硬盘（NAND）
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
        // 整机功耗：读得出一个像样的数才用
        if let k = key("PSTR"), let w = read(k), SMCReader.plausiblePower(w) { powerKey = k }
        if let n = key("FNum").flatMap(read) {
            for i in 0..<Int(n) {
                if let a = key("F\(i)Ac") { fanKeys.append((a, key("F\(i)Mn"), key("F\(i)Mx"), key("F\(i)Tg"))) }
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
        s.ssd = avg("s")?.0
        if let k = powerKey, let w = read(k), SMCReader.plausiblePower(w) { s.systemPower = w }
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
                let target = f.target.flatMap(read).flatMap { $0.isFinite && $0 >= 0 && $0 < 100_000 ? $0 : nil }
                s.fans.append(FanStat(index: i, rpm: rpm, minRPM: limits.0, maxRPM: limits.1, targetRPM: target))
            }
        }
        return s
    }
}
