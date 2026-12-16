import Foundation
import PomeloCore

// `dafeiyu <命令> --json`：给脚本和其他外部工具用的机器可读输出。
// 除 `trash` 外都只读。字段只增不改，schema 版本见 `JSONOut.schema`。

enum JSONOut {
    static let schema = 1

    static func emit<T: Encodable>(_ value: T) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.withoutEscapingSlashes]
        enc.dateEncodingStrategy = .secondsSince1970
        do {
            let data = try enc.encode(value)
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write("\n".data(using: .utf8)!)
        } catch {
            fail(L("JSON 编码失败：\(error)"))
        }
    }

    static func fail(_ message: String) -> Never {
        struct Failure: Encodable { let schema: Int; let error: String }
        let data = (try? JSONEncoder().encode(Failure(schema: schema, error: message))) ?? Data()
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write("\n".data(using: .utf8)!)
        exit(1)
    }
}

// MARK: - 智能清理

struct JunkJSON: Encodable {
    struct Item: Encodable {
        let id: String
        let category: String
        let categoryTitle: String
        let title: String
        let detail: String
        let note: String?
        let size: Int64
        let sizeKnown: Bool
        let fileCount: Int
        let safety: String
        let safetyLabel: String
        let selectedByDefault: Bool
        let needsAdmin: Bool
        let moveToTrash: Bool
        let iconPath: String?
        let paths: [String]
        let pathCount: Int
    }
    struct Category: Encodable { let id: String; let title: String; let size: Int64; let count: Int }
    let schema = JSONOut.schema
    let hasFullDiskAccess: Bool
    let duration: Double
    let total: Int64
    let selected: Int64
    let categories: [Category]
    let items: [Item]

    static func run() {
        let t0 = Date()
        let catalog = AppCatalog.load()
        let ctx = JunkContext(catalog: catalog, hasFullDiskAccess: Permissions.hasFullDiskAccess())
        let items = JunkScanner(context: ctx).scan(progress: { _ in }, cancel: CancelToken())
        let appPaths = Dictionary(catalog.apps.map { ($0.bundleID.lowercased(), $0.path) }, uniquingKeysWith: { a, _ in a })
        func iconPath(_ hint: IconHint) -> String? {
            switch hint {
            case .app(let bid): return appPaths[bid.lowercased()]
            case .file(let p): return p
            case .symbol: return nil
            }
        }
        let out = items.map { it in
            Item(id: it.id, category: it.category.rawValue, categoryTitle: it.category.title,
                 title: it.title, detail: it.detail, note: it.note,
                 size: it.size, sizeKnown: it.sizeKnown, fileCount: it.fileCount,
                 safety: ["safe", "caution", "risky"][it.safety.rawValue], safetyLabel: it.safety.label,
                 selectedByDefault: it.selectedByDefault,
                 needsAdmin: it.targets.contains { $0.target.needsAdmin } || it.commands.contains { $0.needsAdmin },
                 moveToTrash: it.preferTrash,
                 iconPath: iconPath(it.icon),
                 paths: it.targets.prefix(50).map(\.target.path), pathCount: it.targets.count)
        }
        let cats = JunkCategory.allCases.compactMap { c -> Category? in
            let list = items.filter { $0.category == c }
            return list.isEmpty ? nil : Category(id: c.rawValue, title: c.title, size: list.reduce(0) { $0 + $1.size }, count: list.count)
        }
        JSONOut.emit(JunkJSON(hasFullDiskAccess: ctx.hasFullDiskAccess, duration: Date().timeIntervalSince(t0),
                              total: items.reduce(0) { $0 + $1.size },
                              selected: items.filter(\.selectedByDefault).reduce(0) { $0 + $1.size },
                              categories: cats, items: out))
    }
}

// MARK: - 空间分析

struct TreeJSON: Encodable {
    struct Child: Encodable {
        let name: String
        let path: String?
        let kind: String
        let size: Int64
        let fileCount: Int64
        let unreadable: Bool
        let modified: Date
    }
    let schema = JSONOut.schema
    let path: String
    let size: Int64
    let fileCount: Int64
    let duration: Double
    let children: [Child]

    static func run(root: String, limit: Int) {
        let t0 = Date()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
            JSONOut.fail(L("不是文件夹：\(root)"))
        }
        let node = TreeScanner.scan(root: root, cancel: CancelToken(), progress: { _ in })
        let kinds = ["directory", "package", "file", "aggregate"]
        // 修改时间不再存在每个节点上（两百万个节点各省 8 字节）：只有这里要用，现查要输出的这几项
        func modified(_ c: FSNode) -> Date {
            guard c.kind != .aggregate else { return Date(timeIntervalSince1970: 0) }
            var st = stat()
            return lstat(c.path, &st) == 0 ? Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec)) : Date(timeIntervalSince1970: 0)
        }
        let children = node.children.prefix(limit).map { c in
            Child(name: c.displayName, path: c.kind == .aggregate ? nil : c.path, kind: kinds[Int(c.kind.rawValue)],
                  size: c.size, fileCount: c.fileCount, unreadable: c.isUnreadable, modified: modified(c))
        }
        JSONOut.emit(TreeJSON(path: root, size: node.size, fileCount: node.fileCount,
                              duration: Date().timeIntervalSince(t0), children: Array(children)))
    }
}

// MARK: - 大文件

struct LargeJSON: Encodable {
    struct File: Encodable {
        let path: String
        let name: String
        let size: Int64
        let kind: String
        let kindTitle: String
        let location: String
        let modified: Date
        let lastOpened: Date?
        let isPackage: Bool
        let isMediaLibrary: Bool
    }
    let schema = JSONOut.schema
    let roots: [String]
    let minSize: Int64
    let duration: Double
    let files: [File]

    static func run(roots: [String], minMB: Int64) {
        let t0 = Date()
        let files = LargeFileFinder.find(roots: roots, minSize: minMB * 1_000_000, cancel: CancelToken())
        JSONOut.emit(LargeJSON(roots: roots, minSize: minMB * 1_000_000, duration: Date().timeIntervalSince(t0),
                               files: files.map {
            File(path: $0.path, name: $0.name, size: $0.size, kind: $0.kind.rawValue, kindTitle: $0.kind.title,
                 location: $0.location.rawValue, modified: $0.modificationDate, lastOpened: $0.lastOpenedDate,
                 isPackage: $0.isPackage, isMediaLibrary: $0.isMediaLibrary)
        }))
    }
}

// MARK: - 应用

struct AppsJSON: Encodable {
    struct App: Encodable {
        let name: String
        let bundleID: String
        let path: String
        let version: String?
        let size: Int64
        let lastUsed: Date?
        let isAppStore: Bool
        let isProtected: Bool
    }
    let schema = JSONOut.schema
    let apps: [App]

    static func run() {
        let catalog = AppCatalog.load()
        let apps = AppInventory.uninstallableApps(catalog: catalog, ownBundleID: Brand.bundleID)
        let sizes = AppInventory.sizes(of: apps)
        let out = apps.map { a -> App in
            let entry = AppEntry(app: a, size: sizes[a.path] ?? 0, lastUsed: AppInventory.lastUsed(a.path))
            return App(name: a.name, bundleID: a.bundleID, path: a.path, version: a.version, size: entry.size,
                       lastUsed: entry.lastUsed, isAppStore: a.isAppStore, isProtected: entry.isProtected)
        }.sorted { $0.size > $1.size }
        JSONOut.emit(AppsJSON(apps: out))
    }
}

struct LeftoversJSON: Encodable {
    struct Item: Encodable {
        let path: String
        let size: Int64
        let kind: String
        let confidence: String
        let selectedByDefault: Bool
        let needsAdmin: Bool
    }
    let schema = JSONOut.schema
    let name: String
    let bundleID: String
    let path: String
    let items: [Item]

    static func run(query: String) {
        let catalog = AppCatalog.load()
        guard let app = catalog.apps.first(where: { $0.bundleID.lowercased() == query.lowercased() || $0.name == query }) else {
            JSONOut.fail(L("没有找到应用：\(query)"))
        }
        let list = LeftoverFinder.find(for: app, catalog: catalog, teamID: AppInventory.teamID(of: app.path))
        JSONOut.emit(LeftoversJSON(name: app.name, bundleID: app.bundleID, path: app.path, items: list.map {
            Item(path: $0.path, size: $0.size, kind: $0.kind.title, confidence: $0.confidence.label,
                 selectedByDefault: $0.selectedByDefault, needsAdmin: $0.needsAdmin)
        }))
    }
}

// MARK: - 项目清理

struct ProjectsJSON: Encodable {
    struct Artifact: Encodable { let name: String; let path: String; let kind: String; let size: Int64 }
    struct Project: Encodable {
        let path: String
        let name: String
        let size: Int64
        let daysInactive: Int
        let lastActivity: Date
        let isGitRepo: Bool
        let artifacts: [Artifact]
    }
    let schema = JSONOut.schema
    let roots: [String]
    let duration: Double
    let projects: [Project]

    static func run(roots: [String]) {
        let t0 = Date()
        let list = ProjectArtifactFinder.find(roots: roots, cancel: CancelToken(), progress: { _ in })
        JSONOut.emit(ProjectsJSON(roots: roots, duration: Date().timeIntervalSince(t0), projects: list.map { p in
            Project(path: p.path, name: p.name, size: p.size, daysInactive: p.daysInactive, lastActivity: p.lastActivity,
                    isGitRepo: p.isGitRepo,
                    artifacts: p.artifacts.map { Artifact(name: $0.name, path: $0.path, kind: $0.kind, size: $0.size) })
        }))
    }
}

// MARK: - 磁盘与系统监控

struct DiskJSON: Encodable {
    let schema = JSONOut.schema
    let volumeName: String
    let total: Int64
    let free: Int64
    let used: Int64
    let purgeable: Int64
    let usedFraction: Double
    /// 启动盘以外的卷：外置硬盘、U 盘、网络共享（只有 `disk` 命令带，监控采样里没有）
    var volumes: [VolumeJSON]?

    init(_ d: DiskInfo) {
        volumeName = d.volumeName; total = d.total; free = d.free; used = d.used
        purgeable = d.purgeable; usedFraction = d.usedFraction
    }

    static func run() {
        var out = DiskJSON(DiskInfo.current())
        out.volumes = Volumes.mounted().filter { $0.kind != .startup }.map(VolumeJSON.init)
        JSONOut.emit(out)
    }
}

struct VolumeJSON: Encodable {
    let name: String
    let mountPath: String
    let kind: String
    let fileSystem: String
    let connection: String?
    let total: Int64
    let free: Int64
    let used: Int64
    let usedFraction: Double
    let readOnly: Bool

    init(_ v: VolumeInfo) {
        name = v.name; mountPath = v.mountPath; kind = v.kind.rawValue; fileSystem = v.fileSystemName
        connection = v.connection; total = v.total; free = v.free; used = v.used
        usedFraction = v.usedFraction; readOnly = v.isReadOnly
    }
}

struct MonitorJSON: Encodable {
    struct CPU: Encodable {
        let total, user, system: Double
        let perCore: [Double]
        let model: String
        /// 性能核、能效核、超级核各有多少（没有的是 0）；Intel 不分组，全算性能核
        let performanceCores, efficiencyCores, superCores: Int
        /// 核心分组，快的在前：[{name: "Super", count: 10}, {name: "Performance", count: 20}]；Intel 是空的
        let coreGroups: [CoreGroup]
        /// 每个逻辑核心在第几组（coreGroups 的下标），顺序和 perCore 一样；Intel 是空的
        let coreGroupOfCore: [Int]
        let loadAverage: [Double]
    }
    struct CoreGroup: Encodable {
        let name: String
        let count: Int
    }
    struct Memory: Encodable {
        let total, used, app, wired, compressed, cached, swapUsed: Int64
        let pressure: String
    }
    struct GPU: Encodable {
        let name: String
        let cores: Int?
        let utilization, renderer, tiler: Double
        let memoryInUse: Int64
    }
    struct Battery: Encodable { let level: Int; let isCharging: Bool; let onAC: Bool; let minutesRemaining: Int? }
    struct Temps: Encodable { let cpu, cpuMax, gpu, battery: Double?; let fans: [Double] }
    struct Proc: Encodable { let pid: Int32; let name: String; let cpu: Double; let memory: Int64; let appPath: String? }
    /// 最耗电的应用：watts 是这段时间里的平均功率
    struct Energy: Encodable { let name: String; let watts: Double; let cpu: Double; let appPath: String? }
    struct Power: Encodable {
        /// 整机功耗（瓦）；机器没有这个传感器（或者读出来是 0）时没有这个字段
        let systemWatts: Double?
        let topApps: [Energy]
    }
    let schema = JSONOut.schema
    let cpu: CPU
    let memory: Memory
    let gpu: GPU?
    let network: [String: Double]
    let diskIO: [String: Double]
    let disk: DiskJSON
    let battery: Battery?
    let temperatures: Temps
    let power: Power
    let thermal: String
    let uptime: Double
    let topCPU: [Proc]
    let topMemory: [Proc]

    static func run(interval: Double) {
        let sampler = SystemSampler()
        _ = sampler.sample(includeProcesses: true)
        Thread.sleep(forTimeInterval: interval)
        let s = sampler.sample(includeProcesses: true)
        func procs(_ list: [ProcessStat]) -> [Proc] {
            list.prefix(8).map { Proc(pid: $0.pid, name: $0.name, cpu: $0.cpu, memory: $0.memory, appPath: $0.appPath) }
        }
        let m = s.memory
        JSONOut.emit(MonitorJSON(
            cpu: CPU(total: s.cpu.total, user: s.cpu.user, system: s.cpu.system, perCore: s.cpu.perCore,
                     model: s.cpuInfo.model, performanceCores: s.cpuInfo.performanceCores,
                     efficiencyCores: s.cpuInfo.efficiencyCores, superCores: s.cpuInfo.superCores,
                     coreGroups: s.cpuInfo.tiers.map { CoreGroup(name: $0.name, count: $0.count) },
                     coreGroupOfCore: s.cpuInfo.coreTiers, loadAverage: s.loadAverage),
            memory: Memory(total: m.total, used: m.used, app: m.app, wired: m.wired, compressed: m.compressed,
                           cached: m.cached, swapUsed: m.swapUsed, pressure: m.pressure.title),
            gpu: s.gpu.map { GPU(name: $0.name, cores: $0.cores, utilization: $0.utilization, renderer: $0.renderer,
                                 tiler: $0.tiler, memoryInUse: $0.memoryInUse) },
            network: ["upload": s.network.upload, "download": s.network.download],
            diskIO: ["read": s.diskIO.read, "write": s.diskIO.write],
            disk: DiskJSON(s.disk),
            battery: s.battery.map { Battery(level: $0.level, isCharging: $0.isCharging, onAC: $0.onAC, minutesRemaining: $0.minutesRemaining) },
            temperatures: Temps(cpu: s.sensors.cpu, cpuMax: s.sensors.cpuMax, gpu: s.sensors.gpu, battery: s.sensors.battery,
                                fans: s.sensors.fans.map(\.rpm)),
            power: Power(systemWatts: s.sensors.systemPower,
                         topApps: s.topEnergy.map { Energy(name: $0.name, watts: $0.power, cpu: $0.cpu, appPath: $0.appPath) }),
            thermal: s.thermalTitle, uptime: s.uptime,
            topCPU: procs(s.topCPU), topMemory: procs(s.topMemory)))
    }
}

// MARK: - 移到废纸篓

/// 只把用户明确指定的路径移到废纸篓：和 app 里“大文件 / 空间透镜”删除走同一个 Remover，
/// 以 `.user` 来源做 PathSafety 检查（系统目录、主目录本身、~/Library 等受保护位置一律拒绝）。
struct TrashJSON: Encodable {
    struct Failure: Encodable { let path: String; let reason: String }
    let schema = JSONOut.schema
    let trashed: [String]
    let trashedBytes: Int64
    let failures: [Failure]

    static func trash(_ paths: [String]) -> (trashed: [String], report: RemovalReport) {
        let remover = Remover()
        var report = RemovalReport()
        var trashed: [String] = []
        for raw in paths {
            let path = Paths.canonical(raw)
            let existed = Paths.exists(path)
            let r = remover.remove(CleanTarget(path: path), method: .trash, origin: .user)
            report.merge(r)
            if existed && r.failures.isEmpty && !Paths.exists(path) { trashed.append(path) }
        }
        return (trashed, report)
    }

    static func run(paths: [String]) {
        let r = trash(paths)
        JSONOut.emit(TrashJSON(trashed: r.trashed, trashedBytes: r.report.trashedBytes,
                               failures: r.report.failures.map { Failure(path: $0.path, reason: $0.reason) }))
    }
}
