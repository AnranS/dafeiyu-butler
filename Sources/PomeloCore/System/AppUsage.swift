import Foundation

/// 一个应用（它的各个进程加在一起）用了多少 CPU、内存：“CPU 占用排行”用。
/// 同一个 .app 里的进程算一起（浏览器、编辑器的一堆 Helper 算在它头上），命令行进程按名字算
public struct AppUsage: Identifiable, Sendable, Equatable {
    /// 外层 .app 的路径；命令行进程是 "proc:" + 名字
    public var id: String
    public var name: String
    /// 外层 .app 的路径（取图标、退出用），命令行进程是 nil
    public var appPath: String?
    /// 各进程占单个核心的百分比加起来（和进程列表一样，可以超过 100）
    public var cpu: Double
    public var memory: Int64
    public var pids: [Int32]

    public init(id: String, name: String, appPath: String?, cpu: Double, memory: Int64, pids: [Int32]) {
        self.id = id
        self.name = name
        self.appPath = appPath
        self.cpu = cpu
        self.memory = memory
        self.pids = pids
    }

    /// 嵌在别的应用里的 Helper（…/Foo.app/Contents/Frameworks/…/Foo Helper.app）归到最外层的应用上
    public static func outerApp(_ path: String?) -> String? {
        guard let path else { return nil }
        guard let r = path.range(of: ".app/") else { return path.hasSuffix(".app") ? path : nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    /// 按应用归并（不排序）
    public static func group(_ processes: [ProcessStat]) -> [AppUsage] {
        // 用下标原地累加，保留首次出现的顺序，也避免每加一个 Helper 就复制整组 PID。
        var indexByKey: [String: Int] = [:]
        var groups: [AppUsage] = []
        for p in processes {
            let outer = outerApp(p.appPath)
            let key = outer ?? "proc:" + p.name
            if let i = indexByKey[key] {
                groups[i].cpu += p.cpu
                groups[i].memory += p.memory
                groups[i].pids.append(p.pid)
            } else {
                let name = outer.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? p.name
                indexByKey[key] = groups.count
                groups.append(AppUsage(id: key, name: name, appPath: outer, cpu: p.cpu, memory: p.memory, pids: [p.pid]))
            }
        }
        return groups
    }
}

/// “CPU 占用排行”（或者按内存排）的一次结果
public struct AppShare: Sendable, Equatable {
    /// 从高到低（只留前 limit 个）
    public var apps: [AppUsage]
    /// 用着 CPU（或内存）的应用一共几个
    public var count: Int
    /// 所有应用加起来：CPU 是占整机的比例（0…1，按逻辑核心数折算），内存是字节数
    public var total: Double

    public init(apps: [AppUsage] = [], count: Int = 0, total: Double = 0) {
        self.apps = apps
        self.count = count
        self.total = total
    }

    /// 按 CPU 排：每个应用占单核的百分比加起来，再按核心数折算成占整机的比例。
    /// 不到 minimum（单核百分比）的不算“在用”
    public static func byCPU(_ processes: [ProcessStat], logicalCores: Int, limit: Int = 8, minimum: Double = 0.1) -> AppShare {
        byCPU(grouped: AppUsage.group(processes), logicalCores: logicalCores, limit: limit, minimum: minimum)
    }

    static func byCPU(grouped: [AppUsage], logicalCores: Int, limit: Int = 8, minimum: Double = 0.1) -> AppShare {
        let cores = Double(max(1, logicalCores))
        let apps = grouped.filter { $0.cpu >= minimum }
            .sorted { ($0.cpu, $1.name) > ($1.cpu, $0.name) }
        let total = min(1, apps.reduce(0) { $0 + $1.cpu } / 100 / cores)
        return AppShare(apps: Array(apps.prefix(limit)), count: apps.count, total: total)
    }

    /// 按内存排：每个应用的内存加起来
    public static func byMemory(_ processes: [ProcessStat], limit: Int = 8) -> AppShare {
        byMemory(grouped: AppUsage.group(processes), limit: limit)
    }

    static func byMemory(grouped: [AppUsage], limit: Int = 8) -> AppShare {
        let apps = grouped.filter { $0.memory > 0 }
            .sorted { ($0.memory, $1.name) > ($1.memory, $0.name) }
        return AppShare(apps: Array(apps.prefix(limit)), count: apps.count, total: Double(apps.reduce(Int64(0)) { $0 + $1.memory }))
    }

    /// 某个应用占整机 CPU 的比例（0…1）
    public static func machineFraction(_ app: AppUsage, logicalCores: Int) -> Double {
        min(1, app.cpu / 100 / Double(max(1, logicalCores)))
    }
}
