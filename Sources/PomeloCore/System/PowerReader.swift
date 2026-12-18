import Foundation
import IOKit

// 电源：整机在用多少瓦、适配器送进来多少瓦、电池在充还是在放（多少瓦），以及电池的最大容量、循环次数。
// 笔记本读电池管理芯片在注册表里公开的读数（AppleSmartBattery，只读）：PowerTelemetryData 里的 SystemLoad（整机负载）、
// SystemPowerIn（适配器输入），电压 × 电流算电池的功率。台式机没有电池，整机功耗用 SMC 的 PSTR 传感器（Sensors.swift）。
// 这些读数苹果没有写进文档，有的机型、系统版本上可能没有，读不到的就不显示。

public struct PowerStat: Sendable, Equatable {
    /// 整机在用的功率（瓦）
    public var system: Double?
    /// 电源适配器送进来的功率（瓦）；没接电源是 nil
    public var adapter: Double?
    /// 电池：正数在充电，负数在放电（瓦）；没装电池是 nil
    public var battery: Double?
    /// 接着电源
    public var onAC = false
    /// 适配器的额定功率（瓦）
    public var adapterRated: Int?
    public var cycleCount: Int?
    /// 设计的循环寿命
    public var designCycles: Int?
    /// 最大容量（%）：现在充满时的容量 ÷ 出厂设计容量，和“本机信息”里的算法一样。
    /// 系统设置里的“最大容量”是苹果自己再修正过的，两边可能差几个百分点
    public var health: Int?

    public init(system: Double? = nil, adapter: Double? = nil, battery: Double? = nil, onAC: Bool = false,
                adapterRated: Int? = nil, cycleCount: Int? = nil, designCycles: Int? = nil, health: Int? = nil) {
        self.system = system
        self.adapter = adapter
        self.battery = battery
        self.onAC = onAC
        self.adapterRated = adapterRated
        self.cycleCount = cycleCount
        self.designCycles = designCycles
        self.health = health
    }

    /// 电池在充电（超过 0.1 瓦才算，免得满电时的小波动来回跳）
    public var charging: Bool { (battery ?? 0) > 0.1 }
    /// 电池在供电
    public var discharging: Bool { (battery ?? 0) < -0.1 }
}

public enum PowerMath {
    /// 注册表里有符号的数常常按无符号存（-1 存成 18446744073709551615）：按 64 位补码读回来
    public static func signed(_ n: NSNumber?) -> Int64? {
        guard let n else { return nil }
        return Int64(bitPattern: n.uint64Value)
    }

    /// 电压（毫伏）× 电流（毫安，充电为正、放电为负）→ 瓦。太小的当 0
    public static func batteryWatts(millivolts: Int64?, milliamps: Int64?) -> Double? {
        guard let mv = millivolts, let ma = milliamps, mv > 0, mv < 100_000, abs(ma) < 100_000 else { return nil }
        let w = Double(mv) * Double(ma) / 1_000_000
        return abs(w) < 0.05 ? 0 : w
    }

    /// 最大容量（%）：满充容量 ÷ 设计容量，最多 100
    public static func health(rawMax: Int?, design: Int?) -> Int? {
        guard let rawMax, let design, rawMax > 0, design > 0 else { return nil }
        return min(100, Int((Double(rawMax) / Double(design) * 100).rounded()))
    }

    /// 毫瓦 → 瓦；不像样的（0、负数、超过 2000 瓦）当没有
    public static func watts(milliwatts: NSNumber?) -> Double? {
        guard let n = milliwatts else { return nil }
        let w = n.doubleValue / 1000
        return w.isFinite && w > 0.05 && w < 2000 ? w : nil
    }

    /// 把读到的几项拼起来。
    /// - telemetry: PowerTelemetryData（SystemLoad、SystemPowerIn，毫瓦）
    /// - smcSystem: SMC 的整机功耗（台式机、没有遥测数据时用）
    public static func make(telemetry: [String: Any]?, millivolts: Int64?, milliamps: Int64?, externalConnected: Bool?,
                            hasBattery: Bool, smcSystem: Double?) -> PowerStat {
        var p = PowerStat()
        p.onAC = externalConnected ?? !hasBattery
        p.system = watts(milliwatts: telemetry?["SystemLoad"] as? NSNumber) ?? smcSystem
        if p.onAC, hasBattery { p.adapter = watts(milliwatts: telemetry?["SystemPowerIn"] as? NSNumber) }
        if hasBattery { p.battery = batteryWatts(millivolts: millivolts, milliamps: milliamps) }
        return p
    }
}

/// 读电源的那几项。只在有界面显示电源、或者菜单栏上显示整机功耗时才读。只能在一个串行队列上用
public final class PowerReader: @unchecked Sendable {
    private var service: io_service_t = 0
    private var looked = false
    /// 循环次数、最大容量、适配器额定功率变得很慢：10 分钟读一次
    private var slow: (cycles: Int?, designCycles: Int?, health: Int?, rated: Int?)?
    private var slowTime: Double = -10_000

    public init() {}

    deinit {
        if service != 0 { IOObjectRelease(service) }
    }

    private func battery() -> io_service_t {
        if !looked {
            looked = true
            service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        }
        return service
    }

    private func property(_ s: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    public func read(smcSystem: Double?, now: Double = ProcessInfo.processInfo.systemUptime) -> PowerStat {
        let s = battery()
        guard s != 0, (property(s, "BatteryInstalled") as? Bool) ?? true else {
            return PowerMath.make(telemetry: nil, millivolts: nil, milliamps: nil, externalConnected: nil, hasBattery: false,
                                  smcSystem: smcSystem)
        }
        let telemetry = property(s, "PowerTelemetryData") as? [String: Any]
        let amps = PowerMath.signed(property(s, "InstantAmperage") as? NSNumber) ?? PowerMath.signed(property(s, "Amperage") as? NSNumber)
        var p = PowerMath.make(telemetry: telemetry, millivolts: PowerMath.signed(property(s, "Voltage") as? NSNumber),
                               milliamps: amps, externalConnected: property(s, "ExternalConnected") as? Bool,
                               hasBattery: true, smcSystem: smcSystem)
        if slow == nil || now - slowTime > 600 || now < slowTime {
            slowTime = now
            let data = property(s, "BatteryData") as? [String: Any]
            func int(_ key: String) -> Int? { ((property(s, key) as? NSNumber) ?? (data?[key] as? NSNumber))?.intValue }
            // Apple 芯片的 MaxCapacity 是百分比，真正的毫安时在 AppleRawMaxCapacity；Intel 的 MaxCapacity 就是毫安时
            let max = int("AppleRawMaxCapacity") ?? int("NominalChargeCapacity") ?? int("MaxCapacity").flatMap { $0 > 100 ? $0 : nil }
            let adapter = property(s, "AdapterDetails") as? [String: Any]
            slow = (int("CycleCount"), int("DesignCycleCount9C"), PowerMath.health(rawMax: max, design: int("DesignCapacity")),
                    (adapter?["Watts"] as? NSNumber)?.intValue)
        }
        p.cycleCount = slow?.cycles
        p.designCycles = slow?.designCycles
        p.health = slow?.health
        if p.onAC { p.adapterRated = slow?.rated }
        return p
    }
}
