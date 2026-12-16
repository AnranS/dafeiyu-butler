import Foundation
import XCTest
@testable import PomeloCore

/// 核心分组：以前的 Apple 芯片是“性能核 + 能效核”，M5 Pro / Max / Ultra 是“超级核 + 性能核”，
/// 而且后者两组核心的编号是交错的，不能再按“编号靠前的是慢的那一组”来画
final class CPUInfoTests: XCTestCase {
    let classic = [CPUInfo.Tier("Performance", 4), CPUInfo.Tier("Efficiency", 2)]
    let modern = [CPUInfo.Tier("Super", 4), CPUInfo.Tier("Performance", 8)]

    /// 设备树里每个核心的集群类型：0–3 M，4–5 P，6–9 M，10–11 P（交错）
    var interleaved: [Int: String] {
        var types: [Int: String] = [:]
        for cpu in 0..<12 { types[cpu] = [4, 5, 10, 11].contains(cpu) ? "P" : "M" }
        return types
    }

    func testClusterTypesMapToTiers() {
        // 老芯片：E 在前、P 在后
        let old: [Int: String] = [0: "E", 1: "E", 2: "P", 3: "P", 4: "P", 5: "P"]
        XCTAssertEqual(CPUInfo.coreTiers(clusterTypes: old, tiers: classic, logical: 6), [1, 1, 0, 0, 0, 0])
        // 新芯片：P 是超级核（第 0 组），M 是性能核（第 1 组），编号交错
        XCTAssertEqual(CPUInfo.coreTiers(clusterTypes: interleaved, tiers: modern, logical: 12), [1, 1, 1, 1, 0, 0, 1, 1, 1, 1, 0, 0])
        // 对不上就不用：少一个核心、每组个数不一致、种类数不一样、不认得的字母、不分组
        var missing = interleaved
        missing[7] = nil
        XCTAssertEqual(CPUInfo.coreTiers(clusterTypes: missing, tiers: modern, logical: 12), [])
        XCTAssertEqual(CPUInfo.coreTiers(clusterTypes: interleaved, tiers: [CPUInfo.Tier("Super", 6), CPUInfo.Tier("Performance", 6)], logical: 12), [])
        XCTAssertEqual(CPUInfo.coreTiers(clusterTypes: old.mapValues { _ in "P" }, tiers: classic, logical: 6), [])
        XCTAssertEqual(CPUInfo.coreTiers(clusterTypes: old.mapValues { $0 == "E" ? "X" : $0 }, tiers: classic, logical: 6), [])
        XCTAssertEqual(CPUInfo.coreTiers(clusterTypes: old, tiers: [], logical: 6), [])
        XCTAssertEqual(CPUInfo.coreTiers(clusterTypes: [:], tiers: classic, logical: 6), [])
    }

    func testLegacyGuessOnlyForPerformancePlusEfficiency() {
        XCTAssertEqual(CPUInfo.legacyCoreTiers(tiers: classic, logical: 6), [1, 1, 0, 0, 0, 0])
        // 别的分法不知道编号怎么排：不猜
        XCTAssertEqual(CPUInfo.legacyCoreTiers(tiers: modern, logical: 12), [])
        XCTAssertEqual(CPUInfo.legacyCoreTiers(tiers: classic, logical: 8), [])
        XCTAssertEqual(CPUInfo.legacyCoreTiers(tiers: [], logical: 8), [])
    }

    func testSummariesAndCounts() {
        let old = CPUInfo(model: "Apple M4", tiers: classic, coreTiers: [1, 1, 0, 0, 0, 0], logicalCores: 6)
        XCTAssertEqual(old.summary, "4 性能核 + 2 能效核")
        XCTAssertEqual(old.shortSummary, "4P + 2E")
        XCTAssertEqual([old.superCores, old.performanceCores, old.efficiencyCores], [0, 4, 2])
        let new = CPUInfo(model: "Apple M5 Max", tiers: modern, coreTiers: CPUInfo.coreTiers(clusterTypes: interleaved, tiers: modern, logical: 12),
                          logicalCores: 12)
        XCTAssertEqual(new.summary, "4 超级核 + 8 性能核")
        XCTAssertEqual(new.shortSummary, "4S + 8P")
        XCTAssertEqual([new.superCores, new.performanceCores, new.efficiencyCores], [4, 8, 0])
        // Intel：不分组，全算性能核
        let intel = CPUInfo(model: "Intel Core i9", logicalCores: 16)
        XCTAssertEqual(intel.summary, "16 核")
        XCTAssertEqual(intel.shortSummary, "16 核")
        XCTAssertEqual([intel.superCores, intel.performanceCores, intel.efficiencyCores], [0, 16, 0])
        // 只有一组的不算分组
        XCTAssertTrue(CPUInfo(model: "VM", tiers: [CPUInfo.Tier("Performance", 4)], coreTiers: [0, 0, 0, 0], logicalCores: 4).tiers.isEmpty)
        XCTAssertEqual(CPUInfo.tierTitle("Efficiency"), "能效核")
        XCTAssertEqual(CPUInfo.tierTitle("Turbo"), "Turbo")
    }

    func testCoreSlotsGroupByTierSlowestFirst() {
        let old = CPUInfo(model: "Apple M4", tiers: classic, coreTiers: [1, 1, 0, 0, 0, 0], logicalCores: 6)
        // 老芯片上和以前一样：E1 E2 P1…P4，顺序就是编号
        XCTAssertEqual(old.coreSlots(count: 6).map(\.label), ["E1", "E2", "P1", "P2", "P3", "P4"])
        XCTAssertEqual(old.coreSlots(count: 6).map(\.index), [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(old.coreSlots(count: 6).map(\.tier), [1, 1, 0, 0, 0, 0])
        // 交错的：性能核（慢的一组）排前面，超级核排后面，各自按编号
        let new = CPUInfo(model: "Apple M5 Max", tiers: modern, coreTiers: CPUInfo.coreTiers(clusterTypes: interleaved, tiers: modern, logical: 12),
                          logicalCores: 12)
        let slots = new.coreSlots(count: 12)
        XCTAssertEqual(slots.map(\.index), [0, 1, 2, 3, 6, 7, 8, 9, 4, 5, 10, 11])
        XCTAssertEqual(slots.map(\.label), ["P1", "P2", "P3", "P4", "P5", "P6", "P7", "P8", "S1", "S2", "S3", "S4"])
        XCTAssertEqual(slots.map(\.number), [1, 2, 3, 4, 5, 6, 7, 8, 1, 2, 3, 4])
        XCTAssertEqual(new.tier(ofCore: 4), 0)
        XCTAssertEqual(new.tier(ofCore: 6), 1)
        XCTAssertEqual(new.tier(ofCore: 99), 0)
        // 每个核心都只出现一次
        XCTAssertEqual(Set(slots.map(\.index)), Set(0..<12))
        // 不分组、或者采样到的核心数和分组对不上：按编号画，只写数字
        XCTAssertEqual(CPUInfo(model: "Intel", logicalCores: 4).coreSlots(count: 4).map(\.label), ["1", "2", "3", "4"])
        XCTAssertEqual(new.coreSlots(count: 8).map(\.label), ["1", "2", "3", "4", "5", "6", "7", "8"])
        XCTAssertEqual(new.coreSlots(count: 8).map(\.tier), [Int](repeating: 0, count: 8))
    }

    func testTemperatureRows() {
        var sensors = SensorStat()
        sensors.cpu = 61
        sensors.cpuMax = 70
        sensors.efficiencyCores = 55
        sensors.gpu = 50
        sensors.battery = 33
        let old = CPUInfo(model: "Apple M4", tiers: classic, coreTiers: [1, 1, 0, 0, 0, 0], logicalCores: 6)
        // 分“性能核 + 能效核”的芯片：传感器也是这么分的，分两行说
        XCTAssertEqual(sensors.rows(cpu: old, hasBattery: true),
                       [TemperatureRow("性能核", 61, max: 70), TemperatureRow("能效核", 55), TemperatureRow("GPU", 50), TemperatureRow("电池", 33)])
        // 没有能效核的芯片、Intel：CPU 一行；台式机没有电池那一行
        let new = CPUInfo(model: "Apple M5 Max", tiers: modern, logicalCores: 12)
        XCTAssertEqual(sensors.rows(cpu: new, hasBattery: false), [TemperatureRow("CPU", 61, max: 70), TemperatureRow("GPU", 50)])
        XCTAssertEqual(sensors.rows(cpu: CPUInfo(model: "Intel", logicalCores: 8), hasBattery: true).map(\.title), ["CPU", "GPU", "电池"])
    }

    /// 这台机器上真读一遍：分了组的话，每个核心都有归属，各组的个数和系统说的一致
    func testThisMachine() {
        let info = CPUInfo.current
        XCTAssertGreaterThan(info.logicalCores, 0)
        guard !info.tiers.isEmpty else { return }
        XCTAssertEqual(info.tiers.reduce(0) { $0 + $1.count }, info.logicalCores)
        XCTAssertEqual(info.superCores + info.performanceCores + info.efficiencyCores, info.logicalCores)
        guard !info.coreTiers.isEmpty else { return }
        XCTAssertEqual(info.coreTiers.count, info.logicalCores)
        for (index, tier) in info.tiers.enumerated() {
            XCTAssertEqual(info.coreTiers.filter { $0 == index }.count, tier.count)
        }
        XCTAssertEqual(Set(info.coreSlots(count: info.logicalCores).map(\.index)), Set(0..<info.logicalCores))
    }

    /// 没装电池的机器不报电池温度（台式机上也有 TB 开头的传感器，但那不是电池）
    func testSamplerDropsBatteryTemperatureWithoutABattery() {
        let snapshot = SystemSampler().sample(includeProcesses: false)
        if snapshot.battery == nil { XCTAssertNil(snapshot.sensors.battery) }
    }
}
