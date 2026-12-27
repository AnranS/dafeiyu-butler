import Foundation
import XCTest
@testable import PomeloCore

/// 温度历史（环形记录、分段平均、存取）、温度单位、持续超限才提醒的状态机、按应用归并的 CPU 份额、电源的换算
final class ThermalMonitorTests: XCTestCase {
    let now = 1_800_000_000.0

    // MARK: 温度历史

    func testHistoryKeepsLastHourAndReplacesClosePoints() {
        var h = ThermalHistory()
        for i in 0..<1000 { h.append(ThermalPoint(t: now - 4000 + Double(i) * 4, cpu: 40)) }
        h.trim(now: now)
        XCTAssertTrue(h.points.allSatisfy { $0.t >= now - ThermalHistory.window })
        XCTAssertEqual(h.points.count, h.points.filter { $0.t >= now - 3600 }.count)
        // 不到 1 秒的两个点只留后一个
        let before = h.points.count
        h.append(ThermalPoint(t: h.points.last!.t + 0.4, cpu: 99))
        XCTAssertEqual(h.points.count, before)
        XCTAssertEqual(h.points.last?.cpu, 99)
    }

    func testHistoryClockGoingBackwardsDropsFuturePoints() {
        var h = ThermalHistory()
        for i in 0..<10 { h.append(ThermalPoint(t: now + Double(i) * 10, cpu: 50)) }
        h.append(ThermalPoint(t: now + 35, cpu: 60))
        XCTAssertEqual(h.points.map(\.t), [now, now + 10, now + 20, now + 30, now + 35])
        // trim 也丢掉比现在晚一分钟以上的点
        h.trim(now: now - 100)
        XCTAssertTrue(h.points.isEmpty)
    }

    func testBucketsAverageAndLeaveGaps() {
        var h = ThermalHistory()
        // 前 5 分钟每 4 秒一个点，后 5 分钟没有（App 没开）
        var t = now - 600
        while t < now - 300 {
            h.append(ThermalPoint(t: t, cpu: 40, gpu: 30, fans: [2000, 3000], fanLevel: 0.5))
            t += 4
        }
        let b = h.buckets(600, count: 10, now: now)
        XCTAssertEqual(b.count, 10)
        XCTAssertEqual(b.prefix(5).compactMap { $0 }.count, 5)
        XCTAssertTrue(b.suffix(5).allSatisfy { $0 == nil })
        XCTAssertEqual(b[0]?.cpu ?? 0, 40, accuracy: 0.001)
        XCTAssertEqual(b[0]?.fans ?? [], [2000, 3000])
        XCTAssertEqual(b[0]?.fanLevel ?? 0, 0.5, accuracy: 0.001)
        XCTAssertNil(b[0]?.ssd)
        // 平均：一段里 30° 和 50° 两个点
        var two = ThermalHistory()
        two.append(ThermalPoint(t: now - 50, cpu: 30))
        two.append(ThermalPoint(t: now - 40, cpu: 50))
        XCTAssertEqual(two.buckets(60, count: 1, now: now).first??.cpu ?? 0, 40, accuracy: 0.001)
        XCTAssertEqual(two.peak(60, now: now), 50)
        XCTAssertNil(two.peak(30, now: now))
    }

    func testPointFromSensors() {
        var s = SensorStat()
        s.cpu = 51.234
        s.ssd = 38.06
        s.fans = [FanStat(index: 0, rpm: 2000.4, minRPM: 1000, maxRPM: 3000), FanStat(index: 1, rpm: 3000, minRPM: 1000, maxRPM: 3000)]
        let p = ThermalPoint(t: now, sensors: s)
        XCTAssertEqual(p.cpu, 51.2)
        XCTAssertEqual(p.ssd, 38.1)
        XCTAssertNil(p.gpu)
        XCTAssertEqual(p.fans, [2000, 3000])
        XCTAssertEqual(p.fanLevel ?? 0, 0.75, accuracy: 0.001)
        // 没有风扇（被动散热）
        XCTAssertNil(ThermalPoint(t: now, sensors: SensorStat()).fanLevel)
    }

    func testHistoryRoundTripsThroughFile() {
        var h = ThermalHistory()
        for i in 0..<50 {
            h.append(ThermalPoint(t: now - 500 + Double(i) * 10, cpu: 40 + Double(i % 7), gpu: i % 3 == 0 ? nil : 35,
                                  ssd: 37, battery: 31, fans: [1800, 1900], fanLevel: 0.2))
        }
        let back = ThermalHistory.load(from: h.fileData(now: now), now: now)
        XCTAssertEqual(back, h)
        // 写到磁盘再读回来
        let dir = Paths.join(NSTemporaryDirectory(), "dfy-thermal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = Paths.join(dir, "Monitor/thermal-history.json")
        XCTAssertTrue(h.save(path: path, now: now))
        XCTAssertEqual(ThermalHistory.load(path: path, now: now), h)
        // 过了一个多小时再打开：旧的点都过期了
        XCTAssertTrue(ThermalHistory.load(path: path, now: now + 4000).isEmpty)
    }

    func testHistoryToleratesMissingCorruptAndOtherVersions() {
        XCTAssertTrue(ThermalHistory.load(from: nil, now: now).isEmpty)
        XCTAssertTrue(ThermalHistory.load(path: "/nonexistent/dfy/thermal.json", now: now).isEmpty)
        XCTAssertTrue(ThermalHistory.load(from: Data("{not json".utf8), now: now).isEmpty)
        XCTAssertTrue(ThermalHistory.load(from: Data(), now: now).isEmpty)
        XCTAssertTrue(ThermalHistory.load(from: Data(#"{"version":0,"points":[]}"#.utf8), now: now).isEmpty)
        // 只有一串点、没有外壳的写法也认；缺字段的、坏掉的那一个点跳过，其余照用
        let bare = #"[{"t":\#(now - 10),"cpu":45.5},{"cpu":50},{"t":\#(now - 5),"gpu":"hot","fans":[1200]}]"#
        let h = ThermalHistory.load(from: Data(bare.utf8), now: now)
        XCTAssertEqual(h.points.count, 2)
        XCTAssertEqual(h.points[0].cpu, 45.5)
        XCTAssertNil(h.points[1].gpu)
        XCTAssertEqual(h.points[1].fans, [1200])
        // 将来的版本多了字段：认得的照读
        let newer = #"{"version":7,"savedAt":\#(now),"chip":"M9","points":[{"t":\#(now - 1),"cpu":61,"npu":40,"fanLevel":3}]}"#
        let n = ThermalHistory.load(from: Data(newer.utf8), now: now)
        XCTAssertEqual(n.points.first?.cpu, 61)
        XCTAssertEqual(n.points.first?.fanLevel, 1)   // 超出范围的夹到 0…1
        // 不像样的温度当没有
        let weird = #"{"version":1,"savedAt":0,"points":[{"t":\#(now - 1),"cpu":9999,"ssd":-300}]}"#
        let w = ThermalHistory.load(from: Data(weird.utf8), now: now)
        XCTAssertNil(w.points.first?.cpu)
        XCTAssertNil(w.points.first?.ssd)
    }

    func testPrependKeepsOnlyOlderPoints() {
        var current = ThermalHistory()
        current.append(ThermalPoint(t: now - 20, cpu: 50))
        current.append(ThermalPoint(t: now - 10, cpu: 51))
        let older = ThermalHistory(points: [ThermalPoint(t: now - 60, cpu: 40), ThermalPoint(t: now - 15, cpu: 99)])
        current.prepend(older)
        XCTAssertEqual(current.points.map(\.t), [now - 60, now - 20, now - 10])
    }

    // MARK: 温度单位

    func testTemperatureUnitConversion() {
        let f = TemperatureUnit.fahrenheit, c = TemperatureUnit.celsius
        XCTAssertEqual(f.value(100), 212, accuracy: 0.0001)
        XCTAssertEqual(f.value(-40), -40, accuracy: 0.0001)
        XCTAssertEqual(f.celsius(212), 100, accuracy: 0.0001)
        XCTAssertEqual(c.value(53.4), 53.4)
        XCTAssertEqual(f.delta(10), 18, accuracy: 0.0001)
        XCTAssertEqual(f.format(53.4), "128°F")
        XCTAssertEqual(c.format(53.4), "53°C")
        XCTAssertEqual(c.short(53.6), "54°")
        XCTAssertEqual(TemperatureUnit(stored: "f"), .fahrenheit)
        XCTAssertEqual(TemperatureUnit(stored: nil), .celsius)
        XCTAssertEqual(TemperatureUnit(stored: "kelvin"), .celsius)
        // 换来换去不走样
        for v in stride(from: -20.0, through: 120, by: 7.3) { XCTAssertEqual(f.celsius(f.value(v)), v, accuracy: 1e-9) }
    }

    // MARK: 持续超限才提醒

    func testAlertFiresOnlyAfterSustainedReading() {
        var a = SustainedAlert(hold: 30)
        XCTAssertFalse(a.update(90, limit: 85, now: 0))
        XCTAssertFalse(a.update(91, limit: 85, now: 20))
        // 中途掉下来：重新计时
        XCTAssertFalse(a.update(80, limit: 85, now: 25))
        XCTAssertFalse(a.update(90, limit: 85, now: 26))
        XCTAssertFalse(a.update(90, limit: 85, now: 55))
        XCTAssertTrue(a.update(85, limit: 85, now: 56))   // 等于上限也算
        // 提醒过一次，没开重复：一直高着也不再提醒
        XCTAssertFalse(a.update(95, limit: 85, now: 200))
        XCTAssertFalse(a.update(95, limit: 85, now: 2000))
    }

    func testAlertRepeatsAndRearmsWithHysteresis() {
        var a = SustainedAlert(hold: 30, repeatInterval: 300, margin: 2, rearmAfter: 30)
        XCTAssertFalse(a.update(90, limit: 85, now: 0))
        XCTAssertTrue(a.update(90, limit: 85, now: 30))
        XCTAssertFalse(a.update(90, limit: 85, now: 200))
        XCTAssertTrue(a.update(90, limit: 85, now: 330))   // 每 5 分钟再提醒一次
        // 掉到 84（还在上限 - 2 以上）：不重新布防；再高上去 30 秒也不算新的一次，要等重复间隔
        XCTAssertFalse(a.update(84, limit: 85, now: 340))
        XCTAssertFalse(a.update(90, limit: 85, now: 341))
        XCTAssertFalse(a.update(90, limit: 85, now: 380))
        // 回落到 82（上限 - 2 以下）保持 30 秒才重新布防
        XCTAssertFalse(a.update(82, limit: 85, now: 400))
        XCTAssertNotNil(a.lastFired)
        XCTAssertFalse(a.update(82, limit: 85, now: 431))
        XCTAssertNil(a.lastFired)
        XCTAssertFalse(a.update(90, limit: 85, now: 440))
        XCTAssertTrue(a.update(90, limit: 85, now: 470))
    }

    func testAlertIgnoresMissingReadingsAndClockJumps() {
        var a = SustainedAlert(hold: 30)
        XCTAssertFalse(a.update(90, limit: 85, now: 0))
        XCTAssertFalse(a.update(nil, limit: 85, now: 20))   // 读不到：计时清零
        XCTAssertFalse(a.update(90, limit: 85, now: 31))
        XCTAssertFalse(a.update(.nan, limit: 85, now: 40))
        XCTAssertFalse(a.update(90, limit: 85, now: 45))
        XCTAssertFalse(a.update(90, limit: 85, now: 10))    // 时间往回调：从这里重新算
        XCTAssertFalse(a.update(90, limit: 85, now: 39))
        XCTAssertTrue(a.update(90, limit: 85, now: 40))
        a.reset()
        XCTAssertNil(a.lastFired)
        XCTAssertNil(a.aboveSince)
    }

    func testThermalStateAlertStyle() {
        // 过热降频：一到 serious（2）就提醒；回到 fair 以下（< 1.5）保持 5 分钟才重新布防
        var a = SustainedAlert(hold: 0, margin: 0.5, rearmAfter: 300)
        XCTAssertFalse(a.update(1, limit: 2, now: 0))
        XCTAssertTrue(a.update(2, limit: 2, now: 1))
        XCTAssertFalse(a.update(3, limit: 2, now: 2))
        XCTAssertFalse(a.update(1, limit: 2, now: 10))
        XCTAssertFalse(a.update(2, limit: 2, now: 100))
        XCTAssertFalse(a.update(0, limit: 2, now: 110))
        XCTAssertFalse(a.update(0, limit: 2, now: 411))
        XCTAssertTrue(a.update(2, limit: 2, now: 412))
    }

    // MARK: CPU 占用排行

    func testAppShareGroupsHelpersUnderTheirApp() {
        let procs = [
            ProcessStat(pid: 1, name: "Browser", appPath: "/Applications/Browser.app", cpu: 10, memory: 100),
            ProcessStat(pid: 2, name: "Browser Helper (Renderer)",
                        appPath: "/Applications/Browser.app/Contents/Frameworks/B.framework/Helpers/Browser Helper.app", cpu: 30, memory: 300),
            ProcessStat(pid: 3, name: "node", appPath: nil, cpu: 25, memory: 50),
            ProcessStat(pid: 4, name: "node", appPath: nil, cpu: 5, memory: 60),
            ProcessStat(pid: 5, name: "Editor", appPath: "/Applications/Editor.app", cpu: 12, memory: 900),
            ProcessStat(pid: 6, name: "idle", appPath: nil, cpu: 0.01, memory: 1),
        ]
        let share = AppShare.byCPU(procs, logicalCores: 10, limit: 2)
        XCTAssertEqual(share.count, 3)   // 不到 0.1% 的不算
        XCTAssertEqual(share.apps.map(\.name), ["Browser", "node"])
        XCTAssertEqual(share.apps[0].cpu, 40)
        XCTAssertEqual(share.apps[0].pids.sorted(), [1, 2])
        XCTAssertEqual(share.apps[0].appPath, "/Applications/Browser.app")
        XCTAssertNil(share.apps[1].appPath)
        XCTAssertEqual(share.apps[1].id, "proc:node")
        // 合计按核心数折算：(40 + 30 + 12) / 100 / 10
        XCTAssertEqual(share.total, 0.082, accuracy: 0.0001)
        XCTAssertEqual(AppShare.machineFraction(share.apps[0], logicalCores: 10), 0.04, accuracy: 0.0001)
        // 合计不超过整机
        XCTAssertEqual(AppShare.byCPU(procs, logicalCores: 0).total, 0.82, accuracy: 0.0001)
        let heavy = [ProcessStat(pid: 9, name: "x", appPath: nil, cpu: 900, memory: 1)]
        XCTAssertEqual(AppShare.byCPU(heavy, logicalCores: 4).total, 1)
        // 按内存
        let mem = AppShare.byMemory(procs)
        XCTAssertEqual(mem.apps.first?.name, "Editor")
        XCTAssertEqual(mem.total, 1411)
    }

    func testSharedAppGroupsKeepPIDOrderAndIndependentRankings() {
        let path = "/Applications/Editor.app"
        let procs = [
            ProcessStat(pid: 7, name: "Helper", appPath: path + "/Contents/Helper.app", cpu: 0.06, memory: 2),
            ProcessStat(pid: 5, name: "Editor", appPath: nil, cpu: 0, memory: 100),
            ProcessStat(pid: 4, name: "Editor", appPath: path, cpu: 0.06, memory: 3),
            ProcessStat(pid: 9, name: "worker", appPath: nil, cpu: 20, memory: 0),
            ProcessStat(pid: 2, name: "Editor", appPath: nil, cpu: 0, memory: 1),
        ]
        let grouped = AppUsage.group(procs)
        XCTAssertEqual(grouped.map(\.id), [path, "proc:Editor", "proc:worker"])
        XCTAssertEqual(grouped.map(\.pids), [[7, 4], [5, 2], [9]])
        let cpu = AppShare.byCPU(grouped: grouped, logicalCores: 4)
        let memory = AppShare.byMemory(grouped: grouped)
        XCTAssertEqual(cpu.apps.map(\.id), ["proc:worker", path])
        XCTAssertEqual(memory.apps.map(\.id), ["proc:Editor", path])
        XCTAssertEqual(cpu.total, 0.0503, accuracy: 0.000001)
        XCTAssertEqual(memory.total, 106)
        XCTAssertEqual(cpu, AppShare.byCPU(procs, logicalCores: 4))
        XCTAssertEqual(memory, AppShare.byMemory(procs))
    }

    func testOuterApp() {
        XCTAssertEqual(AppUsage.outerApp("/Applications/A.app/Contents/MacOS/A"), "/Applications/A.app")
        XCTAssertEqual(AppUsage.outerApp("/Applications/A.app"), "/Applications/A.app")
        XCTAssertNil(AppUsage.outerApp("/usr/bin/python3"))
        XCTAssertNil(AppUsage.outerApp(nil))
    }

    // MARK: 电源

    func testPowerMath() {
        // 注册表里按无符号存的负数
        XCTAssertEqual(PowerMath.signed(NSNumber(value: UInt64.max)), -1)
        XCTAssertEqual(PowerMath.signed(NSNumber(value: 1500)), 1500)
        // 12 V × -2 A = 放电 24 W；太小的当 0
        XCTAssertEqual(PowerMath.batteryWatts(millivolts: 12_000, milliamps: -2_000) ?? 0, -24, accuracy: 0.0001)
        XCTAssertEqual(PowerMath.batteryWatts(millivolts: 12_000, milliamps: 3), 0)
        XCTAssertNil(PowerMath.batteryWatts(millivolts: 0, milliamps: 100))
        XCTAssertNil(PowerMath.batteryWatts(millivolts: 12_000, milliamps: nil))
        XCTAssertEqual(PowerMath.health(rawMax: 7896, design: 8579), 92)
        XCTAssertEqual(PowerMath.health(rawMax: 9000, design: 8579), 100)
        XCTAssertNil(PowerMath.health(rawMax: 0, design: 8579))
        XCTAssertNil(PowerMath.watts(milliwatts: NSNumber(value: 0)))
        XCTAssertEqual(PowerMath.watts(milliwatts: NSNumber(value: 36_006)) ?? 0, 36.006, accuracy: 0.0001)
    }

    func testPowerStatFromReadings() {
        // 笔记本接着电源在充电：遥测里的整机负载优先，适配器输入照读
        let charging = PowerMath.make(telemetry: ["SystemLoad": NSNumber(value: 30_000), "SystemPowerIn": NSNumber(value: 45_000)],
                                      millivolts: 12_500, milliamps: 1_200, externalConnected: true, hasBattery: true, smcSystem: 33)
        XCTAssertEqual(charging.system, 30)
        XCTAssertEqual(charging.adapter, 45)
        XCTAssertEqual(charging.battery ?? 0, 15, accuracy: 0.0001)
        XCTAssertTrue(charging.charging)
        XCTAssertTrue(charging.onAC)
        // 用电池：没有适配器；遥测里没有整机负载时用 SMC 的
        let onBattery = PowerMath.make(telemetry: [:], millivolts: 12_000, milliamps: -1_500, externalConnected: false,
                                       hasBattery: true, smcSystem: 18)
        XCTAssertNil(onBattery.adapter)
        XCTAssertEqual(onBattery.system, 18)
        XCTAssertTrue(onBattery.discharging)
        XCTAssertFalse(onBattery.onAC)
        // 台式机：没有电池，一直接着电，整机功耗来自 SMC
        let desktop = PowerMath.make(telemetry: nil, millivolts: nil, milliamps: nil, externalConnected: nil, hasBattery: false, smcSystem: 42)
        XCTAssertTrue(desktop.onAC)
        XCTAssertNil(desktop.battery)
        XCTAssertNil(desktop.adapter)
        XCTAssertEqual(desktop.system, 42)
    }

    // MARK: 示例数据

    func testSampleDataLooksReasonable() {
        let s = MonitorSample.snapshot()
        XCTAssertEqual(s.sensors.fans.count, 2)
        XCTAssertFalse(s.appsByCPU.apps.isEmpty)
        // 示例应用都是编的，路径都在 /Applications 下面、不含用户目录
        XCTAssertTrue(s.processes.allSatisfy { $0.appPath.map { $0.hasPrefix("/Applications/") } ?? true })
        let h = MonitorSample.thermalHistory(now: now)
        XCTAssertGreaterThan(h.points.count, 800)
        XCTAssertGreaterThan(h.peak(3600, now: now) ?? 0, 70)
    }
}
