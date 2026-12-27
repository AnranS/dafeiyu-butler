import Darwin
import Foundation
import IOKit
import IOKit.ps

// 菜单栏监控用的系统指标采样（全部使用公开接口：mach host 统计、sysctl、IOKit、libproc）。

public struct CPUStat: Sendable {
    /// 0...1
    public var total: Double = 0
    public var user: Double = 0
    public var system: Double = 0
    public var perCore: [Double] = []
}

public enum MemoryPressure: Int, Sendable {
    case normal = 1, warning = 2, critical = 4

    public var title: String {
        switch self {
        case .normal: return L("正常")
        case .warning: return L("偏高")
        case .critical: return L("紧张")
        }
    }
}

public struct MemoryStat: Sendable {
    public var total: Int64 = 0
    /// 已使用 = App 内存 + 联动内存 + 被压缩（与“活动监视器”一致）
    public var used: Int64 = 0
    public var app: Int64 = 0
    public var wired: Int64 = 0
    public var compressed: Int64 = 0
    /// 缓存的文件（可随时回收）
    public var cached: Int64 = 0
    public var swapUsed: Int64 = 0
    public var swapTotal: Int64 = 0
    public var pressure: MemoryPressure = .normal
    public var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

public struct NetworkStat: Sendable {
    /// 字节 / 秒
    public var upload: Double = 0
    public var download: Double = 0
    /// 开机以来的累计流量（物理网卡）
    public var totalUp: UInt64 = 0
    public var totalDown: UInt64 = 0
}

public struct DiskIOStat: Sendable {
    public var read: Double = 0
    public var write: Double = 0
}

public struct BatteryStat: Sendable {
    public var level: Int
    public var isCharging: Bool
    public var onAC: Bool
    /// 剩余使用时间（分钟），计算中为 nil
    public var minutesRemaining: Int?
}

public struct ProcessStat: Identifiable, Sendable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    /// 外层 .app 的路径（用于取图标），命令行进程为 nil
    public let appPath: String?
    /// 占单个核心的百分比（多线程可超过 100）
    public var cpu: Double
    /// 内存占用（物理内存足迹，与“活动监视器”的“内存”一列一致）
    public var memory: Int64
    /// 这段时间里的耗电（瓦）：系统记在这个进程账上的能量 ÷ 时间。第一次采样、Intel 上是 0
    public var power: Double = 0
}

/// 一个应用（把它的各个进程加起来）用了多少电
public struct AppEnergy: Identifiable, Sendable, Equatable {
    public var id: String { appPath ?? name }
    public var name: String
    public var appPath: String?
    public var power: Double
    public var cpu: Double

    public init(name: String, appPath: String?, power: Double, cpu: Double) {
        self.name = name
        self.appPath = appPath
        self.power = power
        self.cpu = cpu
    }

    /// 按应用归并、从高到低排。同一个 .app 里的进程算一起（浏览器的一堆 Helper 算在浏览器头上），
    /// 命令行进程按名字归并；低于 minimum 瓦的不列
    public static func rank(_ processes: [ProcessStat], limit: Int = 5, minimum: Double = 0.05) -> [AppEnergy] {
        var byKey: [String: AppEnergy] = [:]
        for p in processes where p.power > 0 {
            // 嵌在别的应用里的 Helper（…/Foo.app/Contents/Frameworks/…/Foo Helper.app）算到最外层的应用上
            let outer = p.appPath.map { path -> String in
                guard let r = path.range(of: ".app/") else { return path }
                return String(path[..<r.lowerBound]) + ".app"
            }
            let key = outer ?? p.name
            let name = outer.map { Paths.name($0).replacingOccurrences(of: ".app", with: "") } ?? p.name
            var e = byKey[key] ?? AppEnergy(name: name, appPath: outer, power: 0, cpu: 0)
            e.power += p.power
            e.cpu += p.cpu
            byKey[key] = e
        }
        return Array(byKey.values.filter { $0.power >= minimum }.sorted { ($0.power, $1.name) > ($1.power, $0.name) }.prefix(limit))
    }
}

public struct MonitorSnapshot: Sendable {
    public var date = Date()
    public var cpu = CPUStat()
    public var memory = MemoryStat()
    public var network = NetworkStat()
    public var diskIO = DiskIOStat()
    public var disk: DiskInfo
    public var battery: BatteryStat?
    public var topCPU: [ProcessStat] = []
    public var topMemory: [ProcessStat] = []
    /// 最耗电的几个应用（只在采样进程时有）
    public var topEnergy: [AppEnergy] = []
    /// 按应用归并后的 CPU、内存排行（只在采样进程时有，“CPU 占用排行”用）
    public var appsByCPU = AppShare()
    public var appsByMemory = AppShare()
    /// 当前用户可读取的进程（按内存排序，最多 300 个；只在打开详情时采样）
    public var processes: [ProcessStat] = []
    public var loadAverage: [Double] = []
    public var uptime: TimeInterval = 0
    public var gpu: GPUStat?
    public var sensors = SensorStat()
    /// 温度和风扇是哪一刻读的（开机以来的秒数）。温度不是每次采样都读，历史曲线只在读到新的一次时记一个点
    public var sensorsTime: Double = 0
    /// 电源（只在有界面显示电源、或菜单栏显示整机功耗时读）
    public var power: PowerStat?
    public var cpuInfo = CPUInfo.current
    public var thermalState: ProcessInfo.ThermalState = .nominal

    public var thermalTitle: String { Self.thermalTitle(thermalState) }

    public static func thermalTitle(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return L("正常")
        case .fair: return L("略高")
        case .serious: return L("偏高，可能降频")
        case .critical: return L("过热，正在降频")
        @unknown default: return L("未知")
        }
    }
}

/// 有状态的采样器（需要前一次的计数器来计算速率）。只能在一个串行队列上使用。
public final class SystemSampler: @unchecked Sendable {
    private var lastCPU: [[UInt32]] = []
    private var lastNet: (up: UInt64, down: UInt64, time: Double)?
    private var lastDisk: (read: UInt64, write: UInt64, time: Double)?
    private var lastProcCPU: [Int32: UInt64] = [:]
    private var lastProcEnergy: [Int32: UInt64] = [:]
    private var lastProcTime: Double = 0
    private let nanosPerTick: Double
    /// pid → (启动时间, 名称, 所属 .app)。启动时间用来识别 pid 被复用的情况
    private var processInfoCache: [Int32: (start: UInt64, name: String, appPath: String?)] = [:]
    private var purgeable: Int64 = 0
    private var purgeableTime: Double = -1000
    private let smc = SMCReader()
    private let powerReader = PowerReader()
    private var lastSensors = SensorStat()
    private var sensorTime: Double = -1000

    public init() {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        nanosPerTick = tb.denom == 0 ? 1 : Double(tb.numer) / Double(tb.denom)
    }

    /// - Parameter sensorInterval: 温度和风扇最多多久读一次。读一遍要几十次 SMC 调用（约 7 ms），
    ///   没有界面在看、菜单栏也不显示温度的时候可以放慢
    /// - Parameter includePower: 读电源（适配器、电池的功率）。只在有界面显示、或菜单栏上显示整机功耗时读
    public func sample(includeProcesses: Bool, sensorInterval: Double = 3.9, includePower: Bool = false) -> MonitorSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        // “可清除空间”计算较慢（约 8 ms，还会唤醒系统的 cache_delete 服务），2 分钟刷新一次
        let refreshPurgeable = now - purgeableTime > 120
        let disk = DiskInfo.current(includePurgeable: refreshPurgeable, previousPurgeable: purgeable)
        if refreshPurgeable {
            purgeable = disk.purgeable
            purgeableTime = now
        }
        var s = MonitorSnapshot(disk: disk)
        s.cpu = sampleCPU()
        s.memory = sampleMemory()
        s.network = sampleNetwork(now: now)
        s.diskIO = sampleDiskIO(now: now)
        s.battery = SystemSampler.battery()
        s.gpu = GPUReader.read()
        // 温度和风扇变化慢，最多每 4 秒读一次（后台更慢，见 sensorInterval）
        if now - sensorTime >= sensorInterval {
            lastSensors = smc.read()
            sensorTime = now
        }
        s.sensors = lastSensors
        s.sensorsTime = sensorTime
        // 台式机上也有 TB 开头的温度传感器，但那不是电池：没装电池就不报电池温度
        if s.battery == nil { s.sensors.battery = nil }
        if includePower { s.power = powerReader.read(smcSystem: s.sensors.systemPower, now: now) }
        s.thermalState = ProcessInfo.processInfo.thermalState
        var load = [Double](repeating: 0, count: 3)
        if getloadavg(&load, 3) == 3 { s.loadAverage = load }
        s.uptime = now
        if includeProcesses {
            let procs = sampleProcesses(now: now)
            let byMemory = procs.sorted { $0.memory > $1.memory }
            s.topCPU = Array(procs.sorted { $0.cpu > $1.cpu }.prefix(6))
            s.topMemory = Array(byMemory.prefix(6))
            s.topEnergy = AppEnergy.rank(procs)
            let grouped = AppUsage.group(procs)
            s.appsByCPU = AppShare.byCPU(grouped: grouped, logicalCores: s.cpuInfo.logicalCores)
            s.appsByMemory = AppShare.byMemory(grouped: grouped)
            s.processes = Array(byMemory.prefix(300))
        } else {
            // 面板关闭期间不采样进程；清空基线，避免下次打开时算出一个很长区间的平均值
            lastProcCPU = [:]
            lastProcEnergy = [:]
        }
        return s
    }

    // MARK: CPU

    private func sampleCPU() -> CPUStat {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS,
              let info else { return CPUStat() }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride))
        }
        var current: [[UInt32]] = []
        for i in 0..<Int(cpuCount) {
            let base = Int(CPU_STATE_MAX) * i
            current.append([
                UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]),
            ])
        }
        defer { lastCPU = current }
        guard lastCPU.count == current.count else { return CPUStat(perCore: Array(repeating: 0, count: current.count)) }
        var stat = CPUStat()
        var sumUser = 0.0, sumSys = 0.0, sumAll = 0.0
        for (cur, prev) in zip(current, lastCPU) {
            // 计数器是 32 位，可能回绕，用溢出减法
            let user = Double(cur[0] &- prev[0]) + Double(cur[3] &- prev[3])
            let sys = Double(cur[1] &- prev[1])
            let idle = Double(cur[2] &- prev[2])
            let all = user + sys + idle
            stat.perCore.append(all > 0 ? (user + sys) / all : 0)
            sumUser += user; sumSys += sys; sumAll += all
        }
        if sumAll > 0 {
            stat.user = sumUser / sumAll
            stat.system = sumSys / sumAll
            stat.total = stat.user + stat.system
        }
        return stat
    }

    // MARK: 内存

    private func sampleMemory() -> MemoryStat {
        var m = MemoryStat()
        m.total = Int64(ProcessInfo.processInfo.physicalMemory)
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = Int64(pageSize)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            m.app = max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count)) * page
            m.wired = Int64(stats.wire_count) * page
            m.compressed = Int64(stats.compressor_page_count) * page
            m.cached = (Int64(stats.external_page_count) + Int64(stats.purgeable_count)) * page
            m.used = min(m.total, m.app + m.wired + m.compressed)
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            m.swapUsed = Int64(swap.xsu_used)
            m.swapTotal = Int64(swap.xsu_total)
        }
        var level: Int32 = 1
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            m.pressure = MemoryPressure(rawValue: Int(level)) ?? .normal
        }
        return m
    }

    // MARK: 网络

    /// 只统计物理网卡（Wi-Fi / 以太网 / 蜂窝），避免 VPN（utun）、桥接接口重复计算
    static func isPhysicalInterface(_ name: String) -> Bool {
        name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }

    private static let physicalIndexCache = Locked<(time: Double, indexes: Set<UInt32>)>((-1000, []))

    /// 物理网卡的接口序号。
    ///
    /// 以前每次采样对每个接口调一次 if_indextoname 来按名字判断，而它每调一次都把全部接口枚举一遍：
    /// 机器上有几十个接口（VPN、桥接、隔空投送……）时，光这一项就占了后台采样的大半时间（约 1.6 ms / 次）。
    /// 现在一次 if_nameindex 把名字都拿到，序号缓存 10 秒（插拔网卡、开关热点后序号会变）
    static func physicalInterfaceIndexes(now: Double = ProcessInfo.processInfo.systemUptime) -> Set<UInt32> {
        physicalIndexCache.withLock { cache in
            if now - cache.time < 10, now >= cache.time { return cache.indexes }
            var set = Set<UInt32>()
            if let list = if_nameindex() {
                var p = list
                while p.pointee.if_index != 0, let name = p.pointee.if_name {
                    if isPhysicalInterface(String(cString: name)) { set.insert(p.pointee.if_index) }
                    p += 1
                }
                if_freenameindex(list)
            }
            cache = (now, set)
            return set
        }
    }

    static func interfaceCounters() -> (up: UInt64, down: UInt64) {
        let physical = physicalInterfaceIndexes()
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        // 直接给一块够大的缓冲区，不先问一遍长度（问长度和取数据一样要把接口走一遍）；不够大再加
        var capacity = 64 * 1024
        for _ in 0..<3 {
            let buf = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
            defer { buf.deallocate() }
            var len = capacity
            if sysctl(&mib, 6, buf, &len, nil, 0) != 0 {
                if errno == ENOMEM {
                    capacity *= 4
                    continue
                }
                return (0, 0)
            }
            var up: UInt64 = 0, down: UInt64 = 0
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= len {
                let hdr = (buf + offset).loadUnaligned(as: if_msghdr.self)
                let msgLen = Int(hdr.ifm_msglen)
                if msgLen <= 0 { break }
                if Int32(hdr.ifm_type) == RTM_IFINFO2 && offset + MemoryLayout<if_msghdr2>.size <= len {
                    let h2 = (buf + offset).loadUnaligned(as: if_msghdr2.self)
                    if physical.contains(UInt32(h2.ifm_index)) {
                        up &+= h2.ifm_data.ifi_obytes
                        down &+= h2.ifm_data.ifi_ibytes
                    }
                }
                offset += msgLen
            }
            return (up, down)
        }
        return (0, 0)
    }

    private func sampleNetwork(now: Double) -> NetworkStat {
        let c = SystemSampler.interfaceCounters()
        var stat = NetworkStat(totalUp: c.up, totalDown: c.down)
        if let last = lastNet, now > last.time {
            let dt = now - last.time
            // 接口重置时计数器会变小，此时这一轮记为 0
            stat.upload = c.up >= last.up ? Double(c.up - last.up) / dt : 0
            stat.download = c.down >= last.down ? Double(c.down - last.down) / dt : 0
        }
        lastNet = (c.up, c.down, now)
        return stat
    }

    // MARK: 磁盘读写

    static func diskCounters() -> (read: UInt64, write: UInt64) {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iter) }
        var read: UInt64 = 0, write: UInt64 = 0
        while case let service = IOIteratorNext(iter), service != 0 {
            if let props = IORegistryEntryCreateCFProperty(service, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] {
                read &+= (props["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
                write &+= (props["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
            }
            IOObjectRelease(service)
        }
        return (read, write)
    }

    private func sampleDiskIO(now: Double) -> DiskIOStat {
        let c = SystemSampler.diskCounters()
        var stat = DiskIOStat()
        if let last = lastDisk, now > last.time {
            let dt = now - last.time
            stat.read = c.read >= last.read ? Double(c.read - last.read) / dt : 0
            stat.write = c.write >= last.write ? Double(c.write - last.write) / dt : 0
        }
        lastDisk = (c.read, c.write, now)
        return stat
    }

    // MARK: 电池

    static func battery() -> BatteryStat? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let cur = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = desc[kIOPSMaxCapacityKey] as? Int ?? 100
            let charging = desc[kIOPSIsChargingKey] as? Bool ?? false
            let onAC = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            let mins = desc[kIOPSTimeToEmptyKey] as? Int
            return BatteryStat(level: max > 0 ? cur * 100 / max : cur, isCharging: charging, onAC: onAC,
                               minutesRemaining: (mins ?? -1) > 0 ? mins : nil)
        }
        return nil
    }

    // MARK: 进程

    private func sampleProcesses(now: Double) -> [ProcessStat] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard n > 0 else { return [] }
        let dt = (now - lastProcTime) * 1_000_000_000
        let haveBaseline = !lastProcCPU.isEmpty && dt > 0
        var current: [Int32: UInt64] = [:]
        var energy: [Int32: UInt64] = [:]
        var out: [ProcessStat] = []
        var nameBuf = [CChar](repeating: 0, count: 256)
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for pid in pids.prefix(Int(n)) where pid > 0 {
            // V6 比 V4 多了 ri_energy_nj（这个进程用掉的能量，纳焦）
            var info = rusage_info_v6()
            let r = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard r == 0 else { continue }   // 其他用户 / 系统进程无权读取，跳过
            let cpuTicks = info.ri_user_time &+ info.ri_system_time
            current[pid] = cpuTicks
            var cpu = 0.0
            if haveBaseline, let prev = lastProcCPU[pid], cpuTicks >= prev {
                cpu = Double(cpuTicks - prev) * nanosPerTick / dt * 100
            }
            let start = info.ri_proc_start_abstime
            var name: String
            var appPath: String?
            if let cached = processInfoCache[pid], cached.start == start {
                name = cached.name
                appPath = cached.appPath
            } else {
                name = ""
                appPath = nil
                if proc_name(pid, &nameBuf, UInt32(nameBuf.count)) > 0 { name = String(cString: nameBuf) }
                if proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count)) > 0 {
                    let path = String(cString: pathBuf)
                    if name.isEmpty { name = Paths.name(path) }
                    if let r = path.range(of: ".app/") { appPath = String(path[..<r.lowerBound]) + ".app" }
                }
                processInfoCache[pid] = (start, name, appPath)
            }
            // 这个进程用掉的能量（纳焦），两次采样的差 ÷ 时间就是瓦
            energy[pid] = info.ri_energy_nj
            var power = 0.0
            if haveBaseline, let prev = lastProcEnergy[pid], info.ri_energy_nj >= prev {
                power = Double(info.ri_energy_nj - prev) / dt
            }
            out.append(ProcessStat(pid: pid, name: name, appPath: appPath, cpu: cpu, memory: Int64(info.ri_phys_footprint), power: power))
        }
        lastProcEnergy = energy
        lastProcCPU = current
        lastProcTime = now
        // 已退出的进程从缓存中移除
        if processInfoCache.count > current.count + 200 {
            processInfoCache = processInfoCache.filter { current[$0.key] != nil }
        }
        return out
    }
}

public enum SpeedFormat {
    /// 菜单栏用的紧凑写法：“12K/s”“1.2M/s”
    public static func compact(_ bytesPerSecond: Double) -> String {
        let b = max(0, bytesPerSecond)
        if b < 1000 { return "\(Int(b))B/s" }
        let units = ["K", "M", "G"]
        var v = b / 1000
        var i = 0
        while v >= 1000 && i < units.count - 1 { v /= 1000; i += 1 }
        return (v >= 100 ? String(format: "%.0f", v) : v >= 10 ? String(format: "%.0f", v) : String(format: "%.1f", v)) + units[i] + "/s"
    }

    public static func full(_ bytesPerSecond: Double) -> String { ByteFormat.string(Int64(max(0, bytesPerSecond))) + "/s" }
}
