import Foundation

// 示例数据：截图（文档、README）和调试渲染用的一台不存在的电脑。
// 应用名、路径都是编的，不含本机的任何进程、文件名；数值按一台正常使用中的笔记本编，看起来像真的。

public enum MonitorSample {
    /// 示例 CPU：10 个性能核 + 4 个能效核（编号小的是能效核，和 M1–M4 一样）
    public static let cpuInfo = CPUInfo(model: "Apple M4 Pro", tiers: [.init("Performance", 10), .init("Efficiency", 4)],
                                        coreTiers: Array(repeating: 1, count: 4) + Array(repeating: 0, count: 10), logicalCores: 14)

    /// 一次采样。thermal：散热状态（截图里看“降频”时的样子）
    public static func snapshot(thermal: ProcessInfo.ThermalState = .nominal) -> MonitorSnapshot {
        var s = MonitorSnapshot(disk: DiskInfo(total: 994_662_584_320, free: 312_480_000_000, importantAvailable: 356_100_000_000,
                                               volumeName: "Macintosh HD"))
        s.cpuInfo = cpuInfo
        let perCore = [0.42, 0.35, 0.28, 0.31, 0.12, 0.66, 0.08, 0.21, 0.05, 0.38, 0.14, 0.03, 0.19, 0.27]
        s.cpu = CPUStat(total: 0.24, user: 0.17, system: 0.07, perCore: perCore)
        let gb: Int64 = 1_073_741_824
        s.memory = MemoryStat(total: 36 * gb, used: Int64(21.4 * Double(gb)), app: Int64(13.2 * Double(gb)), wired: Int64(4.1 * Double(gb)),
                              compressed: Int64(4.1 * Double(gb)), cached: Int64(9.6 * Double(gb)), swapUsed: 0, swapTotal: 0, pressure: .normal)
        s.network = NetworkStat(upload: 86_000, download: 1_420_000, totalUp: 3_800_000_000, totalDown: 41_200_000_000)
        s.diskIO = DiskIOStat(read: 2_400_000, write: 910_000)
        s.battery = BatteryStat(level: 80, isCharging: true, onAC: true, minutesRemaining: nil)
        s.gpu = GPUStat(name: "Apple M4 Pro", cores: 20, utilization: 0.18, renderer: 0.16, tiler: 0.07,
                        memoryInUse: 1_900_000_000, memoryAllocated: 3_100_000_000)
        var sensors = SensorStat()
        sensors.cpu = 52.4
        sensors.cpuMax = 61.8
        sensors.efficiencyCores = 44.1
        sensors.gpu = 46.9
        sensors.ssd = 38.2
        sensors.battery = 32.6
        sensors.fans = [FanStat(index: 0, rpm: 2340, minRPM: 1350, maxRPM: 5777, targetRPM: 2300),
                        FanStat(index: 1, rpm: 2480, minRPM: 1350, maxRPM: 5777, targetRPM: 2450)]
        sensors.systemPower = 31.4
        s.sensors = sensors
        s.power = PowerStat(system: 31.4, adapter: 46.2, battery: 14.8, onAC: true, adapterRated: 96, cycleCount: 212,
                            designCycles: 1000, health: 94)
        s.thermalState = thermal
        s.loadAverage = [3.12, 2.88, 2.61]
        s.uptime = 5 * 86400 + 21 * 3600 + 25 * 60
        let procs = processes()
        s.processes = procs.sorted { $0.memory > $1.memory }
        s.topCPU = Array(procs.sorted { $0.cpu > $1.cpu }.prefix(6))
        s.topMemory = Array(s.processes.prefix(6))
        s.appsByCPU = AppShare.byCPU(procs, logicalCores: cpuInfo.logicalCores)
        s.appsByMemory = AppShare.byMemory(procs)
        return s
    }

    /// 编出来的进程：几个应用（带 Helper）和几个命令行进程
    public static func processes() -> [ProcessStat] {
        let mb: Int64 = 1_048_576
        var pid: Int32 = 900
        var out: [ProcessStat] = []
        func add(_ name: String, app: String?, cpu: Double, memMB: Int64) {
            pid += 7
            out.append(ProcessStat(pid: pid, name: name, appPath: app, cpu: cpu, memory: memMB * mb))
        }
        let browser = "/Applications/Browser.app"
        add("Browser", app: browser, cpu: 18.4, memMB: 820)
        add("Browser Helper (Renderer)", app: browser, cpu: 26.1, memMB: 640)
        add("Browser Helper (GPU)", app: browser, cpu: 9.3, memMB: 310)
        add("Browser Helper", app: browser, cpu: 1.2, memMB: 120)
        let editor = "/Applications/Code Studio.app"
        add("Code Studio", app: editor, cpu: 12.6, memMB: 540)
        add("Code Studio Helper (Plugin)", app: editor, cpu: 22.8, memMB: 760)
        add("Code Studio Helper", app: editor, cpu: 3.1, memMB: 210)
        add("Photo Lab", app: "/Applications/Photo Lab.app", cpu: 31.5, memMB: 1_380)
        add("Music Player", app: "/Applications/Music Player.app", cpu: 4.2, memMB: 260)
        add("Chat", app: "/Applications/Chat.app", cpu: 2.7, memMB: 410)
        add("node", app: nil, cpu: 14.9, memMB: 390)
        add("node", app: nil, cpu: 2.1, memMB: 140)
        add("python3", app: nil, cpu: 6.4, memMB: 180)
        add("zsh", app: nil, cpu: 0.2, memMB: 6)
        add("Notes Lite", app: "/Applications/Notes Lite.app", cpu: 0.4, memMB: 150)
        return out
    }

    /// 最近一小时的温度和风扇：平常 45° 上下，20 分钟前编译了一阵（升到 80° 多、风扇转快），之后慢慢降下来
    public static func thermalHistory(now: Double) -> ThermalHistory {
        var h = ThermalHistory()
        var t = now - ThermalHistory.window + 2
        while t <= now {
            let ago = now - t
            // 一个“负载包”：25 分钟前开始、持续约 9 分钟，前后平滑
            let burst = max(0, 1 - pow((ago - 1260) / 290, 2))
            let wobble = sin(t / 47) * 1.6 + sin(t / 13) * 0.7
            let cpu = 44 + 36 * burst + wobble + (ago < 120 ? 7 : 0)
            let gpu = 40 + 22 * burst + sin(t / 61) * 1.2
            let ssd = 36 + 5 * burst + sin(t / 300) * 0.6
            let battery = 31 + 3 * burst + sin(t / 500) * 0.4
            let level = min(1, max(0, 0.18 + 0.62 * burst + (ago < 120 ? 0.05 : 0)))
            let rpm0 = 1350 + level * (5777 - 1350), rpm1 = rpm0 * 1.05
            func r(_ v: Double) -> Double { (v * 10).rounded() / 10 }
            h.append(ThermalPoint(t: t, cpu: r(cpu), gpu: r(gpu), ssd: r(ssd), battery: r(battery),
                                  fans: [rpm0.rounded(), rpm1.rounded()], fanLevel: (level * 1000).rounded() / 1000))
            t += 4
        }
        return h
    }
}
