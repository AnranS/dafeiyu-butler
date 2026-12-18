import Foundation
import PomeloCore

// dafeiyu（大肥鱼管家的命令行工具）：预览 / 调试工具。除了 `trash` 命令外只扫描和统计，**不会删除任何文件**。
// `trash` 只把用户明确指定的路径移到废纸篓（可恢复），并经过和 app 相同的 PathSafety 检查。

// 智能体的钩子命令最先处理：每次 Claude Code / Codex 跑工具、做完一轮都会调用它，
// 下面这些全局变量（用法说明要过一遍本地化）它都用不着，越早退出越好
if CommandLine.arguments.count > 1 && CommandLine.arguments[1] == "hook" { HookCommand.run(CommandLine.arguments) }

// --json 可以放在任意位置；其余参数按位置解析
let jsonMode = CommandLine.arguments.dropFirst().contains("--json")
let args = CommandLine.arguments.filter { $0 != "--json" }
let cmd = args.count > 1 ? args[1] : "help"
let arg2 = args.count > 2 ? Paths.expand(args[2]) : nil
// 在 App 里的位置是 Contents/Helpers/dafeiyu，版本号读所在 App 的 Info.plist
let version = Brand.version

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }

func timed<T>(_ label: String, _ body: () -> T) -> T {
    let t0 = Date()
    let r = body()
    FileHandle.standardError.write("[\(label)] \(String(format: "%.1f", Date().timeIntervalSince(t0)))s\n".data(using: .utf8)!)
    return r
}

let usage = L("""
用法：dafeiyu <命令> [参数]      （除 trash、worktree remove 外不会删除任何文件；tasks、notes 只改大肥鱼管家自己的任务看板和笔记）

  junk [-v]              智能清理预览：列出所有可清理项目（-v 显示每个位置）
  tree [路径]            空间分析：列出目录下最大的子项（默认主目录）
  large [路径] [MB]      大文件（默认主目录，≥500 MB）
  dup [路径]             重复文件（默认 ~/Downloads）
  similar [路径]         相似照片（默认 ~/Pictures）
  apps                   已安装应用及大小
  leftovers <bundle id>  某个应用的相关文件
  orphans                已删除应用留下的残留
  projects [路径]        项目依赖与构建产物（默认主目录）
  size <路径>            计算占用空间
  monitor                采样 CPU / 内存 / 网络 / 磁盘读写（菜单栏监控的数据）
  disk [-a]              磁盘容量与可用空间：启动盘、外置硬盘、网络共享（-a 连磁盘映像和隐藏的卷也列出来）；
                         要分析某个盘里是什么占了空间：dafeiyu tree /Volumes/<名字>
  version                版本号
  trash <路径>...        把指定的文件 / 文件夹移到废纸篓（可恢复；系统和受保护目录会被拒绝）
\(ExtraCommands.usage)

  加 --json 输出机器可读的 JSON（junk / tree / large / apps / leftovers / projects / disk / monitor / version / trash），
  供脚本和其他工具使用。
""")

// MCP 服务器：stdout 只能有协议消息，所以最先处理
if cmd == "mcp" { MCPCommand.run(version: version) }

// 新命令（显示器、开发环境……）在 ExtraCommands 里
if ExtraCommands.handle(cmd, args, json: jsonMode) { exit(0) }

if jsonMode {
    switch cmd {
    case "junk": JunkJSON.run()
    case "tree": TreeJSON.run(root: arg2 ?? Paths.home, limit: 300)
    case "large": LargeJSON.run(roots: [arg2 ?? Paths.home], minMB: args.count > 3 ? Int64(args[3]) ?? 100 : 100)
    case "apps": AppsJSON.run()
    case "leftovers":
        guard args.count > 2 else { JSONOut.fail(L("缺少 bundle id")) }
        LeftoversJSON.run(query: args[2])
    case "projects": ProjectsJSON.run(roots: [arg2 ?? Paths.home])
    case "disk": DiskJSON.run()
    case "monitor": MonitorJSON.run(interval: 0.7)
    case "version":
        struct V: Encodable { let schema: Int; let version: String }
        JSONOut.emit(V(schema: JSONOut.schema, version: version))
    case "trash":
        let paths = args.dropFirst(2).map(Paths.expand)
        guard !paths.isEmpty else { JSONOut.fail(L("缺少要移到废纸篓的路径")) }
        TrashJSON.run(paths: Array(paths))
    default: JSONOut.fail(L("这个命令不支持 --json：\(cmd)"))
    }
    exit(0)
}

switch cmd {
case "trash":
    let paths = args.dropFirst(2).map(Paths.expand)
    guard !paths.isEmpty else { print(usage); exit(1) }
    let r = TrashJSON.trash(Array(paths))
    for p in r.trashed { print(L("已移到废纸篓  \(Paths.display(p))")) }
    for f in r.report.failures { print(L("失败  \(Paths.display(f.path))：\(f.reason)")) }
    exit(r.report.failures.isEmpty ? 0 : 1)

case "size":
    guard let p = arg2 else { print(usage); exit(1) }
    let r = timed("size") { SizeCalculator().size(of: p) }
    print(L("\(ByteFormat.string(r.bytes))  \(r.files) 个文件  \(r.unreadableDirectories) 个目录无法读取"))

case "junk":
    let catalog = AppCatalog.load()
    let ctx = JunkContext(catalog: catalog, hasFullDiskAccess: Permissions.hasFullDiskAccess())
    print(L("已安装应用 \(catalog.apps.count) 个，完全磁盘访问权限：\(ctx.hasFullDiskAccess ? L("有") : L("无"))"))
    let items = timed("junk") { JunkScanner(context: ctx).scan(progress: { _ in }, cancel: CancelToken()) }
    let verbose = args.contains("-v")
    var lastCat: JunkCategory? = nil
    var selected: Int64 = 0, total: Int64 = 0
    for it in items {
        if it.category != lastCat {
            let catTotal = items.filter { $0.category == it.category }.reduce(Int64(0)) { $0 + $1.size }
            print("\n== \(it.category.title)  \(ByteFormat.string(catTotal))")
            lastCat = it.category
        }
        total += it.size
        if it.selectedByDefault { selected += it.size }
        let mark = it.selectedByDefault ? "[x]" : "[ ]"
        let size = it.sizeKnown ? ByteFormat.string(it.size) : L("未知")
        print("  \(mark) \(pad(size, 10)) \(it.title)  ·\(it.safety.label)  \(it.detail)")
        if verbose {
            for t in it.targets.prefix(10) {
                let flags = [t.target.mode == .contents ? L("清空内容") : nil,
                             t.target.olderThanDays.map { L("\($0)天前") },
                             t.target.excluded.isEmpty ? nil : L("排除\(t.target.excluded.count)处")].compactMap { $0 }
                print("        \(pad(ByteFormat.string(t.size), 10)) \(Paths.display(t.target.path)) \(flags.joined(separator: ","))")
            }
            if it.targets.count > 10 { print(L("        … 还有 \(it.targets.count - 10) 个位置")) }
            for c in it.commands { print("        $ \(c.commandLine.joined(separator: " "))\(c.needsAdmin ? L("  (需管理员)") : "")") }
        }
    }
    print(L("\n共发现 \(ByteFormat.string(total))，默认勾选 \(ByteFormat.string(selected))"))

case "tree":
    let root = arg2 ?? Paths.home
    let node = timed("tree") { TreeScanner.scan(root: root, cancel: CancelToken(), progress: { _ in }) }
    print(L("\(Paths.display(root))  \(ByteFormat.string(node.size))  \(node.fileCount) 个文件"))
    for c in node.children.prefix(25) {
        print("  \(pad(ByteFormat.string(c.size), 10)) \(c.displayName)\(c.isUnreadable ? L("  (无法读取)") : "")")
    }

case "large":
    let root = arg2 ?? Paths.home
    let mb = args.count > 3 ? Int64(args[3]) ?? 500 : 500
    let files = timed("large") { LargeFileFinder.find(roots: [root], minSize: mb * 1_000_000, cancel: CancelToken()) }
    for f in files.prefix(40) {
        print("  \(pad(ByteFormat.string(f.size), 10)) \(pad(f.kind.title, 6)) \(f.location == .appData ? L("[应用数据] ") : "")\(Paths.display(f.path))")
    }
    print(L("共 \(files.count) 个，\(ByteFormat.string(files.reduce(0) { $0 + $1.size }))"))

case "dup":
    let root = arg2 ?? Paths.join(Paths.home, "Downloads")
    let groups = timed("dup") { DuplicateFinder.find(roots: [root], minSize: 1_000_000, cancel: CancelToken(), progress: { _ in }) }
    for g in groups.prefix(20) {
        let files = g.files.map { Paths.display($0.path) + ($0.isClone ? L("（APFS 克隆）") : "") }
        print("  \(pad(ByteFormat.string(g.wasted), 10)) ×\(g.files.count)\(g.isUserContent ? "" : L(" [不自动勾选]"))  \(files.joined(separator: "  |  "))")
    }
    print(L("\(groups.count) 组，最多可释放 \(ByteFormat.string(groups.reduce(0) { $0 + $1.wasted }))"))

case "similar":
    let root = arg2 ?? Paths.join(Paths.home, "Pictures")
    let groups = timed("similar") { SimilarImageFinder.find(roots: [root], sensitivity: .normal, cancel: CancelToken(), progress: { _ in }) }
    for g in groups.prefix(20) {
        print("  \(pad(ByteFormat.string(g.reclaimable), 10)) \(g.images.map(\.name).joined(separator: ", "))")
    }
    print(L("\(groups.count) 组"))

case "apps":
    let catalog = AppCatalog.load()
    let apps = AppInventory.uninstallableApps(catalog: catalog, ownBundleID: Brand.bundleID)
    let sizes = timed("apps") { AppInventory.sizes(of: apps) }
    for a in apps.sorted(by: { (sizes[$0.path] ?? 0) > (sizes[$1.path] ?? 0) }) {
        print("  \(pad(ByteFormat.string(sizes[a.path] ?? 0), 10)) \(a.name)  (\(a.bundleID))\(a.isAppStore ? "  [App Store]" : "")")
    }

case "leftovers":
    guard args.count > 2 else { print(usage); exit(1) }
    let catalog = AppCatalog.load()
    guard let app = catalog.apps.first(where: { $0.bundleID.lowercased() == args[2].lowercased() || $0.name == args[2] }) else {
        print(L("没有找到应用：\(args[2])")); exit(1)
    }
    let list = timed("leftovers") { LeftoverFinder.find(for: app, catalog: catalog, teamID: AppInventory.teamID(of: app.path)) }
    print("\(app.name)  \(app.bundleID)")
    for l in list {
        print("  \(l.selectedByDefault ? "[x]" : "[ ]") \(pad(ByteFormat.string(l.size), 10)) \(pad(l.kind.title, 8)) \(l.confidence.label)\(l.needsAdmin ? L(" [需管理员]") : "")  \(Paths.display(l.path))")
    }

case "orphans":
    let catalog = AppCatalog.load()
    let groups = timed("orphans") { OrphanFinder.find(catalog: catalog, ownBundleID: Brand.bundleID) }
    for g in groups {
        print("  \(pad(ByteFormat.string(g.size), 10)) \(g.displayName) [\(g.identifier)] \(g.confidence.label)")
        for l in g.items { print("        \(pad(ByteFormat.string(l.size), 10)) \(Paths.display(l.path))") }
    }

case "projects":
    let root = arg2 ?? Paths.home
    let projects = timed("projects") { ProjectArtifactFinder.find(roots: [root], cancel: CancelToken(), progress: { _ in }) }
    for p in projects.prefix(40) {
        let names = p.artifacts.prefix(4).map { "\($0.name)(\(ByteFormat.string($0.size)))" }.joined(separator: ", ")
        print(L("  \(pad(ByteFormat.string(p.size), 10)) \(Paths.display(p.path))  \(p.daysInactive) 天未活动  \(names)"))
    }
    print(L("\(projects.count) 个项目，共 \(ByteFormat.string(projects.reduce(0) { $0 + $1.size }))"))

case "monitor":
    // 采样 3 次（间隔 1 秒），验证菜单栏监控的数据
    let sampler = SystemSampler()
    var snap = sampler.sample(includeProcesses: true)
    for _ in 0..<3 {
        Thread.sleep(forTimeInterval: 1)
        snap = sampler.sample(includeProcesses: true)
        let m = snap.memory
        print(String(format: L("CPU %.0f%% (用户 %.0f%% 系统 %.0f%%, %d 核)"), snap.cpu.total * 100, snap.cpu.user * 100, snap.cpu.system * 100, snap.cpu.perCore.count),
              L("| 内存 \(ByteFormat.string(m.used))/\(ByteFormat.string(m.total)) 压力\(m.pressure.title) 交换 \(ByteFormat.string(m.swapUsed))"),
              "| ↑\(SpeedFormat.full(snap.network.upload)) ↓\(SpeedFormat.full(snap.network.download))",
              L("| 读 \(SpeedFormat.full(snap.diskIO.read)) 写 \(SpeedFormat.full(snap.diskIO.write))"),
              L("| 电池 \(snap.battery.map { "\($0.level)%\($0.isCharging ? L(" 充电中") : "")" } ?? L("无"))"))
    }
    print(L("CPU：\(snap.cpuInfo.model) · \(snap.cpuInfo.summary) · 散热\(snap.thermalTitle)"))
    if let g = snap.gpu {
        print(L("GPU：\(g.name)\(g.cores.map { L(" · \($0) 核") } ?? "") · 使用率 \(Int(g.utilization * 100))%（渲染 \(Int(g.renderer * 100))% / Tiler \(Int(g.tiler * 100))%）· 显存 \(ByteFormat.string(g.memoryInUse)) / 已分配 \(ByteFormat.string(g.memoryAllocated))"))
    }
    let t = snap.sensors
    // 分“性能核 + 能效核”的芯片才有两组读数；没装电池的机器没有电池温度
    print(L("温度：") + t.rows(cpu: snap.cpuInfo, hasBattery: snap.battery != nil).map { row in
        "\(row.title) \(row.value.map { String(format: "%.1f°C", $0) } ?? "-")" + (row.max.map { L("（最高 \(String(format: "%.1f", $0))）") } ?? "")
    }.joined(separator: " "))
    print(L("风扇："), t.fans.map { L("#\($0.index + 1) \(Int($0.rpm)) RPM（\(Int($0.minRPM))–\(Int($0.maxRPM))）") }.joined(separator: L("，")))
    if let w = t.systemPower { print(L("整机功耗：\(String(format: "%.1f", w)) W")) }
    if !snap.topEnergy.isEmpty {
        print(L("最耗电的应用："), snap.topEnergy.prefix(4).map { "\($0.name) \(String(format: "%.1f", $0.power)) W" }.joined(separator: L("，")))
    }
    print(L("CPU 占用最高："), snap.topCPU.prefix(4).map { "\($0.name) \(String(format: "%.0f", $0.cpu))%" }.joined(separator: L("，")))
    print(L("内存占用最高："), snap.topMemory.prefix(4).map { "\($0.name) \(ByteFormat.string($0.memory))" }.joined(separator: L("，")))

case "disk":
    let d = DiskInfo.current()
    print(L("\(d.volumeName)  可用 \(ByteFormat.string(d.free)) / 共 \(ByteFormat.string(d.total))（可清除 \(ByteFormat.string(d.purgeable))）"))
    // 外置硬盘、U 盘、网络共享（-a 连挂载的磁盘映像、不在访达里显示的卷也列出来）
    let all = args.contains("-a")
    let others = Volumes.mounted(includeDiskImages: all, includeHidden: all).filter { $0.kind != .startup }
    for v in others {
        print(L("\(v.name)  可用 \(ByteFormat.string(v.free)) / 共 \(ByteFormat.string(v.total))（剩余 \(v.freePercent)%）  \(v.summary)  \(v.mountPath)"))
    }

case "version":
    print("dafeiyu \(version)")

case "monitor-bench":
    let sampler = SystemSampler()
    for procs in [false, true] {
        _ = sampler.sample(includeProcesses: procs)
        let t0 = Date()
        for _ in 0..<20 { _ = sampler.sample(includeProcesses: procs) }
        print(procs ? L("含进程") : L("不含进程"), String(format: L("%.1f ms/次"), Date().timeIntervalSince(t0) * 1000 / 20))
    }

default:
    print(usage)
}
