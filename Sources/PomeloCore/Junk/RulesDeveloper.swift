import Darwin
import Foundation

enum DevRules {
    /// 开发工具的几条子规则，按认领的先后排列。扫描器把它们各自登记成一条规则（JunkScanner.rules），
    /// 这样 simctl 的两次查询和 docker 可以同时等，不用一个回话了再问下一个。
    /// commandOnly：只产出“执行命令”的条目（没有路径目标），而且要等外部命令
    static let parts: [(commandOnly: Bool, run: @Sendable (JunkContext) -> [JunkItem])] = [
        (false, { xcode($0) }),
        (true, { unavailableSimulators($0) }),
        (true, { simulatorRuntimes($0) }),
        (false, { packageManagers($0) }),
        (false, { homebrew($0) }),
        (true, { docker($0) }),
        (false, { android($0) }),
        (false, { misc($0) }),
    ]

    /// 全部子规则依次跑一遍（和拆开登记的结果、顺序相同）
    static func all(_ ctx: JunkContext) -> [JunkItem] {
        parts.flatMap { $0.run(ctx) }
    }

    static let xcodeIcon: IconHint = .app("com.apple.dt.Xcode")

    // MARK: - Xcode

    static func xcode(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        let dd = ctx.contents(["~/Library/Developer/Xcode/DerivedData"])
        if !dd.isEmpty {
            items.append(JunkItem(
                id: "dev.xcode.deriveddata", category: .developer, title: L("Xcode 编译产物 (DerivedData)"),
                detail: L("中间文件与索引，下次编译时自动重建"), icon: xcodeIcon, targets: dd, safety: .safe,
                note: L("建议先退出 Xcode"), bundleIDs: ["com.apple.dt.Xcode"]))
        }
        let caches = ctx.contents([
            "~/Library/Caches/com.apple.dt.*", "~/Library/Developer/Xcode/DocumentationCache",
            "~/Library/Developer/Xcode/UserData/Previews", "~/Library/Developer/XCPGDevices",
            "~/Library/Developer/Xcode/iOS Device Logs", "~/Library/Developer/CoreSimulator/Caches",
            "~/Library/Developer/Xcode/UserData/IB Support", "~/Library/Developer/Xcode/Products",
            "~/Library/Developer/XCTestDevices",
        ])
        if !caches.isEmpty {
            items.append(JunkItem(
                id: "dev.xcode.caches", category: .developer, title: L("Xcode 缓存与预览数据"),
                detail: L("SwiftUI 预览、文档缓存、设备日志、模拟器缓存"), icon: xcodeIcon, targets: caches,
                safety: .safe, bundleIDs: ["com.apple.dt.Xcode"]))
        }
        let deltas = ctx.contents(["~/Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/Library/Caches"])
        if !deltas.isEmpty {
            items.append(JunkItem(
                id: "dev.coredevice", category: .developer, title: L("真机安装增量缓存"),
                detail: L("Xcode 往 iPhone 安装 App 时生成的二进制增量 (CoreDevice)"), icon: xcodeIcon,
                targets: deltas, safety: .safe))
        }
        // DeviceSupport：30 天未使用的默认勾选
        let dsDirs = ctx.existing([
            "~/Library/Developer/Xcode/iOS DeviceSupport/*", "~/Library/Developer/Xcode/watchOS DeviceSupport/*",
            "~/Library/Developer/Xcode/tvOS DeviceSupport/*", "~/Library/Developer/Xcode/visionOS DeviceSupport/*",
            "~/Library/Developer/Xcode/xrOS DeviceSupport/*", "~/Library/Developer/Xcode/macOS DeviceSupport/*",
        ]).filter { Paths.isDirectory($0) }
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        // 每个平台最新的一个版本始终保留（不出现在“旧的”里）
        var newestPerPlatform = Set<String>()
        for (_, list) in Dictionary(grouping: dsDirs, by: Paths.parent) {
            if let newest = list.max(by: { (Paths.modificationDate($0) ?? .distantPast) < (Paths.modificationDate($1) ?? .distantPast) }) {
                newestPerPlatform.insert(newest)
            }
        }
        let old = dsDirs.filter { (Paths.modificationDate($0) ?? .distantPast) < cutoff && !newestPerPlatform.contains($0) }
        let recent = dsDirs.filter { !old.contains($0) }
        if !old.isEmpty {
            items.append(JunkItem(
                id: "dev.xcode.devicesupport.old", category: .developer, title: L("旧的设备调试符号 (DeviceSupport)"),
                detail: L("30 天内未使用的 iOS / watchOS 版本符号文件"), icon: xcodeIcon,
                targets: old.map { CleanTarget(path: $0) }, safety: .safe,
                note: L("再次连接对应系统版本的设备时，Xcode 会重新准备（需要几分钟）")))
        }
        if !recent.isEmpty {
            items.append(JunkItem(
                id: "dev.xcode.devicesupport.recent", category: .developer, title: L("近期使用的设备调试符号"),
                detail: L("30 天内使用过"), icon: xcodeIcon, targets: recent.map { CleanTarget(path: $0) },
                safety: .caution, note: L("正在调试的设备会用到，删除后需重新准备")))
        }
        let archives = ctx.existing(["~/Library/Developer/Xcode/Archives/*/*.xcarchive"])
        if !archives.isEmpty {
            items.append(JunkItem(
                id: "dev.xcode.archives", category: .developer, title: L("Xcode 归档 (Archives)"),
                detail: L("\(archives.count) 个归档"), icon: xcodeIcon,
                targets: archives.map { CleanTarget(path: $0) }, safety: .risky,
                note: L("归档中包含解析崩溃日志所需的 dSYM，已上架版本的归档请谨慎删除")))
        }
        return items
    }

    // MARK: - 模拟器

    private static let simctlCache = Locked<(at: Date, path: String?)?>(nil)

    /// simctl 在哪儿（跟着 xcode-select 走）。一次扫描里两条规则都要用，一分钟内只问一次
    static var simctlPath: String? {
        if let c = simctlCache.withLock({ $0 }), Date().timeIntervalSince(c.at) < 60 { return c.path }
        var found: String?
        let r = Shell.run("/usr/bin/xcode-select", ["-p"], timeout: 10)
        if r.ok {
            let dev = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            let p = Paths.join(dev, "usr/bin/simctl")
            if FileManager.default.isExecutableFile(atPath: p) { found = p }
        }
        simctlCache.withLock { $0 = (Date(), found) }
        return found
    }

    static func simulators(_ ctx: JunkContext) -> [JunkItem] {
        unavailableSimulators(ctx) + simulatorRuntimes(ctx)
    }

    /// 不可用的模拟器（对应的运行时已被删除）
    static func unavailableSimulators(_ ctx: JunkContext) -> [JunkItem] {
        guard let simctl = simctlPath else { return [] }
        let r = Shell.run(simctl, ["list", "devices", "-j"], timeout: 30)
        guard r.ok, let data = r.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devices = json["devices"] as? [String: [[String: Any]]] else { return [] }
        var unavailable: [String] = []
        for (_, list) in devices {
            for d in list where (d["isAvailable"] as? Bool) == false {
                if let udid = d["udid"] as? String { unavailable.append(udid) }
            }
        }
        guard !unavailable.isEmpty else { return [] }
        let dirs = unavailable.map { ctx.lib("Developer/CoreSimulator/Devices/\($0)") }.filter(Paths.exists)
        // 一个模拟器动辄几个 GB、几万个文件：几个线程一起量，不再一个目录一个目录地走
        let size = ParallelSizer.sizes(dirs.map { SizeRequest(path: $0) }).reduce(Int64(0)) { $0 + $1.bytes }
        return [JunkItem(
            id: "dev.sim.unavailable", category: .developer, title: L("不可用的模拟器"),
            detail: L("\(unavailable.count) 个模拟器对应的系统版本已不存在"),
            icon: .app("com.apple.iphonesimulator"),
            commands: [CommandSpec(executable: simctl, arguments: ["delete", "unavailable"])],
            commandSize: size, safety: .safe)]
    }

    /// 模拟器运行时（每个 5~10 GB）
    static func simulatorRuntimes(_ ctx: JunkContext) -> [JunkItem] {
        guard let simctl = simctlPath else { return [] }
        var items: [JunkItem] = []
        let rt = Shell.run(simctl, ["runtime", "list", "-j"], timeout: 30)
        if rt.ok, let data = rt.stdout.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] {
            let runtimes = json.values.filter { ($0["deletable"] as? Bool) == true }
            var versionCount: [String: Int] = [:]
            for r in runtimes {
                let key = "\(r["platformIdentifier"] ?? "")-\(r["version"] ?? "")"
                versionCount[key, default: 0] += 1
            }
            let iso = ISO8601DateFormatter()
            for r in runtimes {
                guard let ident = r["identifier"] as? String else { continue }
                let version = (r["version"] as? String) ?? "?"
                let build = (r["build"] as? String) ?? ""
                let platform = platformName(r["platformIdentifier"] as? String ?? "")
                let size = (r["sizeBytes"] as? NSNumber)?.int64Value ?? 0
                let lastUsed = (r["lastUsedAt"] as? String).flatMap { iso.date(from: $0) }
                let dupKey = "\(r["platformIdentifier"] ?? "")-\(version)"
                var notes: [String] = [L("删除后如需使用该版本模拟器，需要在 Xcode 中重新下载")]
                if (versionCount[dupKey] ?? 0) > 1 { notes.insert(L("存在多个相同版本 (\(platform) \(version)) 的运行时"), at: 0) }
                items.append(JunkItem(
                    id: "dev.sim.runtime.\(ident)", category: .developer,
                    title: L("\(platform) \(version) 模拟器运行时"),
                    detail: L("\(build) · 上次使用：\(lastUsed.map { DateText.relative($0) } ?? L("从未使用"))"),
                    icon: .app("com.apple.iphonesimulator"),
                    commands: [CommandSpec(executable: simctl, arguments: ["runtime", "delete", ident], timeout: 900)],
                    commandSize: size, safety: .caution, note: notes.joined(separator: L("；")),
                    groupKey: "dev.sim.runtime.\(ident)"))
            }
        }
        return items
    }

    static func platformName(_ id: String) -> String {
        if id.contains("iphone") { return "iOS" }
        if id.contains("watch") { return "watchOS" }
        if id.contains("appletv") { return "tvOS" }
        if id.contains("xr") || id.contains("vision") { return "visionOS" }
        return L("模拟器")
    }

    // MARK: - 包管理器

    static func packageManagers(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        func add(_ id: String, _ title: String, _ detail: String, _ targets: [CleanTarget],
                 safety: Safety = .safe, note: String? = nil, symbol: String = "shippingbox") {
            guard !targets.isEmpty else { return }
            items.append(JunkItem(id: "dev.\(id)", category: .developer, title: title, detail: detail,
                                  icon: .symbol(symbol), targets: targets, safety: safety, note: note))
        }
        // 注意：~/.npm/_npx、~/.yarn/berry/cache（PnP 项目直接引用）、pnpm/dlx 不在清理范围内
        add("npm", L("npm 缓存"), L("~/.npm/_cacache 等，下载过的包"), ctx.contents(["~/.npm/_cacache", "~/.npm/_logs", "~/.npm/_prebuilds"]))
        add("yarn", L("Yarn 缓存"), L("Yarn 1 全局包缓存"), ctx.contents(["~/Library/Caches/Yarn", "~/.cache/yarn", "~/.yarn-cache"]))
        add("pnpm.cache", L("pnpm 元数据缓存"), "~/Library/Caches/pnpm/metadata*", ctx.contents(["~/Library/Caches/pnpm/metadata*"]))
        add("pnpm.store", L("pnpm 全局存储"), "~/Library/pnpm/store", ctx.contents(["~/Library/pnpm/store", "~/.local/share/pnpm/store", "~/.pnpm-store"]),
            safety: .caution, note: L("项目 node_modules 通过硬链接引用这里的文件，仍被引用的部分删除后不会释放空间；更推荐运行 pnpm store prune"))
        add("bun", L("Bun 缓存"), "~/.bun/install/cache", ctx.contents(["~/.bun/install/cache"]))
        add("deno", L("Deno 缓存"), "~/Library/Caches/deno", ctx.contents(["~/Library/Caches/deno"]))
        add("node-gyp", L("node-gyp / Electron 下载缓存"), L("原生模块头文件与 Electron 二进制"),
            ctx.contents(["~/Library/Caches/node-gyp", "~/Library/Caches/electron", "~/Library/Caches/electron-builder"]))
        add("pip", L("Python 包缓存"), "pip / Poetry / Pipenv",
            // 注意：~/Library/Caches/pypoetry/virtualenvs 是 Poetry 的虚拟环境，不能当缓存删
            ctx.contents(["~/Library/Caches/pip", "~/Library/Caches/pypoetry/cache", "~/Library/Caches/pypoetry/artifacts",
                          "~/Library/Caches/pipenv", "~/.cache/pip"]))
        // uv 的缓存里不只是下载过的包：uvx / uv tool run / uv run --with 的运行环境也建在里面
        //（很多 MCP 服务器就是用 uvx 启动、一直开着的），uv 的文档也说不要直接动缓存目录。
        // 所以单独列一项、默认不勾选；有程序正从里面跑的时候整个不动（见 uvCacheTargets）
        let uv = ctx.contents(["~/.cache/uv", "~/Library/Caches/uv"])
        if !uv.isEmpty {
            add("uv", L("uv 缓存"), "~/.cache/uv", uvCacheTargets(uv, running: RunningTools.current()),
                safety: .caution, note: L("uvx / uv tool run 的运行环境也在这里，删除后下次运行要重新下载；更推荐运行 uv cache prune"))
        }
        add("conda", L("Conda 包缓存"), L("pkgs 目录"),
            ctx.contents(["~/miniconda3/pkgs", "~/anaconda3/pkgs", "~/opt/anaconda3/pkgs", "~/opt/miniconda3/pkgs", "~/miniforge3/pkgs", "~/mambaforge/pkgs", "~/.conda/pkgs"]),
            safety: .caution, note: L("更推荐运行 conda clean --all"))
        add("gradle.caches", L("Gradle 依赖缓存"), "~/.gradle/caches", ctx.contents(["~/.gradle/caches"]),
            safety: .caution, note: L("下次构建会重新下载所有依赖，耗时较长"))
        add("gradle.wrapper", L("Gradle 发行版"), "~/.gradle/wrapper/dists", ctx.contents(["~/.gradle/wrapper/dists"]),
            safety: .caution, note: L("各项目用到的 Gradle 版本会被重新下载"))
        add("gradle.daemon", L("Gradle 守护进程日志"), "~/.gradle/daemon", ctx.contents(["~/.gradle/daemon"], olderThanDays: 3))
        add("maven", L("Maven 本地仓库"), "~/.m2/repository", ctx.contents(["~/.m2/repository"]),
            safety: .caution, note: L("下次构建会重新下载依赖；本地 install 的私有包会丢失"))
        add("go.build", L("Go 编译缓存"), "go-build", ctx.contents(["~/Library/Caches/go-build", "~/.cache/go-build"]))
        add("go.mod", L("Go 模块缓存"), "~/go/pkg/mod", ctx.contents(["~/go/pkg/mod"]),
            safety: .caution, note: L("下次构建会重新下载依赖（等同于 go clean -modcache）"))
        add("cargo", L("Cargo 下载缓存"), "~/.cargo/registry", ctx.contents(["~/.cargo/registry/cache", "~/.cargo/registry/src"]))
        add("cargo.git", L("Cargo Git 依赖"), "~/.cargo/git", ctx.contents(["~/.cargo/git/checkouts", "~/.cargo/git/db"]), safety: .caution)
        add("rustup.tmp", L("rustup 下载缓存"), L("~/.rustup/downloads、tmp"), ctx.contents(["~/.rustup/downloads", "~/.rustup/tmp"]))
        let toolchains = ctx.existing(["~/.rustup/toolchains/*"]).filter(Paths.isDirectory)
        if toolchains.count > 1 {
            for t in toolchains {
                add("rustup.toolchain.\(Paths.name(t))", L("Rust 工具链 \(Paths.name(t))"), Paths.display(t),
                    [CleanTarget(path: t)], safety: .caution, note: L("确认不再使用后再删除，也可以用 rustup toolchain uninstall"))
            }
        }
        add("cocoapods", L("CocoaPods 缓存"), "~/Library/Caches/CocoaPods", ctx.contents(["~/Library/Caches/CocoaPods"]))
        add("cocoapods.repos", L("CocoaPods 索引仓库"), "~/.cocoapods/repos", ctx.contents(["~/.cocoapods/repos"]),
            safety: .caution, note: L("使用 CDN 源时通常不再需要 master 仓库"))
        add("carthage", L("Carthage 缓存"), "org.carthage.CarthageKit", ctx.contents(["~/Library/Caches/org.carthage.CarthageKit"]))
        add("swiftpm", L("Swift Package Manager 缓存"), "org.swift.swiftpm", ctx.contents(["~/Library/Caches/org.swift.swiftpm"]))
        add("pub", L("Dart / Flutter 包缓存"), "~/.pub-cache", ctx.contents(["~/.pub-cache"]),
            safety: .caution, note: L("下次 flutter pub get 会重新下载"))
        add("composer", L("Composer 缓存"), "PHP", ctx.contents(["~/.composer/cache", "~/Library/Caches/composer"]))
        add("ccache", L("ccache 编译缓存"), "C/C++", ctx.contents(["~/Library/Caches/ccache", "~/.ccache"]))
        add("playwright", L("自动化测试浏览器内核"), L("Playwright / Puppeteer 下载的浏览器"),
            ctx.contents(["~/Library/Caches/ms-playwright", "~/Library/Caches/ms-playwright-go", "~/.cache/puppeteer", "~/.cache/ms-playwright"]),
            safety: .caution, note: L("删除后需要重新执行 playwright install / 重新下载"))
        add("jetbrains", L("JetBrains IDE 缓存"), L("索引与缓存"), ctx.contents(["~/Library/Caches/JetBrains", "~/Library/Caches/Google/AndroidStudio*"]),
            safety: .caution, note: L("重新打开项目需要重建索引；其中的“本地历史”也会被清除"))
        add("bazel", L("Bazel 缓存"), "~/.cache/bazel", ctx.contents(["~/.cache/bazel", "~/Library/Caches/bazel", "~/Library/Caches/bazelisk"]),
            safety: .caution, note: L("删除后需要完整重新构建"))
        add("unity", L("Unity 缓存"), "~/Library/Unity/cache", ctx.contents(["~/Library/Unity/cache", "~/Library/Caches/com.unity3d.UnityEditor"]))
        return items
    }

    /// uv 缓存的清理目标。有进程正从缓存里跑（uvx 启动的工具）时，把目录里的东西全部排除：
    /// 这一项照样“认领”目录（不然后面的通用缓存规则会把它当成普通缓存、默认勾选），但什么都不删——大小是 0，也就不会显示出来
    static func uvCacheTargets(_ targets: [CleanTarget], running: RunningTools) -> [CleanTarget] {
        targets.map { target in
            guard running.uses(target.path) else { return target }
            var t = target
            t.excluded = Paths.children(t.path).map { Paths.join(t.path, $0) }
            return t
        }
    }

    // MARK: - Homebrew

    static func homebrew(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        // 只清 downloads（api/、bootsnap/ 与锁文件不动）
        let cacheDir = ctx.lib("Caches/Homebrew")
        let cache = ctx.contents([Paths.join(cacheDir, "downloads")])
        if !cache.isEmpty {
            items.append(JunkItem(
                id: "dev.brew.cache", category: .developer, title: L("Homebrew 下载缓存"),
                detail: L("已下载的安装包"), icon: .symbol("mug"), targets: cache, safety: .safe))
        }
        // 旧版本：Cellar 中未被链接、未被 pin 的版本目录，逐个列出、精确删除
        //（不用 brew cleanup：它还会清掉用户没勾选的下载缓存和日志，而且 brew cleanup -n 实测要 50 秒）
        let old = homebrewOldVersions()
        if !old.isEmpty {
            items.append(JunkItem(
                id: "dev.brew.oldversions", category: .developer, title: L("Homebrew 旧版本"),
                detail: L("\(old.count) 个已被新版本替代的软件包"), icon: .symbol("mug"),
                targets: old.map { CleanTarget(path: $0) }, safety: .safe,
                note: L("未被链接、也未被 pin 的旧版本，与 brew cleanup 删除的内容相同")))
        }
        return items
    }

    /// Cellar/<formula>/<version>：未被 opt/<formula> 链接、且未被 pin 的版本即为旧版本。
    static func homebrewOldVersions() -> [String] {
        var paths: [String] = []
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let cellar = Paths.join(prefix, "Cellar")
            guard Paths.isDirectory(cellar) else { continue }
            for formula in Paths.children(cellar) where !formula.hasPrefix(".") {
                if Paths.exists(Paths.join(prefix, "var/homebrew/pinned/\(formula)")) { continue }
                let fdir = Paths.join(cellar, formula)
                let versions = Paths.children(fdir).filter { !$0.hasPrefix(".") && Paths.isDirectory(Paths.join(fdir, $0)) }
                guard versions.count > 1 else { continue }
                guard let linked = Paths.realpath(Paths.join(prefix, "opt/\(formula)")).map(Paths.name),
                      versions.contains(linked) else { continue }
                for v in versions where v != linked { paths.append(Paths.join(fdir, v)) }
            }
        }
        return paths
    }

    /// 解析 “(123 files, 45.6MB)” 这类大小（Homebrew 用 1024 进制）。
    static func parseHumanSize(_ s: String) -> Int64? {
        let pattern = #"([0-9]+(?:\.[0-9]+)?)\s*([KMGT]?B)\)?\s*$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let vr = Range(m.range(at: 1), in: s), let ur = Range(m.range(at: 2), in: s),
              let v = Double(s[vr]) else { return nil }
        let mult: Double
        switch s[ur] {
        case "KB": mult = 1024
        case "MB": mult = 1024 * 1024
        case "GB": mult = 1024 * 1024 * 1024
        case "TB": mult = 1024 * 1024 * 1024 * 1024
        default: mult = 1
        }
        return Int64(v * mult)
    }

    // MARK: - Docker

    static func docker(_ ctx: JunkContext) -> [JunkItem] {
        guard let docker = Shell.which("docker") else { return [] }
        let r = Shell.run(docker, ["system", "df", "--format", "{{json .}}"], timeout: 20)
        guard r.ok else { return [] }
        var items: [JunkItem] = []
        let icon: IconHint = .app("com.docker.docker")
        for line in r.stdout.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = obj["Type"] as? String,
                  let rec = obj["Reclaimable"] as? String else { continue }
            let bytes = parseDockerSize(rec)
            guard bytes > 10_000_000 else { continue }
            let note = L("Docker Desktop 的虚拟磁盘文件不会立即缩小，空间会在 Docker 回收后逐步释放")
            switch type {
            case "Build Cache":
                items.append(JunkItem(id: "dev.docker.build", category: .developer, title: L("Docker 构建缓存"),
                                      detail: "docker builder prune", icon: icon,
                                      commands: [CommandSpec(executable: docker, arguments: ["builder", "prune", "-af"])],
                                      commandSize: bytes, safety: .caution, note: note))
            case "Images":
                items.append(JunkItem(id: "dev.docker.images", category: .developer, title: L("Docker 未使用的镜像"),
                                      detail: L("没有被任何容器使用的镜像（docker image prune -a）"), icon: icon,
                                      commands: [CommandSpec(executable: docker, arguments: ["image", "prune", "-af"])],
                                      commandSize: bytes, safety: .caution, note: note))
            case "Containers":
                items.append(JunkItem(id: "dev.docker.containers", category: .developer, title: L("Docker 已停止的容器"),
                                      detail: "docker container prune", icon: icon,
                                      commands: [CommandSpec(executable: docker, arguments: ["container", "prune", "-f"])],
                                      commandSize: bytes, safety: .caution, note: L("已停止容器中的数据会丢失")))
            default:
                break   // 卷（Volumes）里是数据，不处理
            }
        }
        return items
    }

    /// Docker 输出：“1.234GB (45%)”，1000 进制。
    static func parseDockerSize(_ s: String) -> Int64 {
        let token = s.split(separator: " ").first.map(String.init) ?? s
        let units: [(String, Double)] = [("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1)]
        for (u, m) in units where token.hasSuffix(u) {
            if let v = Double(token.dropLast(u.count)) { return Int64(v * m) }
        }
        return 0
    }

    // MARK: - Android

    static func android(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        let cache = ctx.contents(["~/.android/cache", "~/.android/build-cache"])
        if !cache.isEmpty {
            items.append(JunkItem(id: "dev.android.cache", category: .developer, title: L("Android 构建缓存"),
                                  icon: .symbol("cpu"), targets: cache, safety: .safe))
        }
        for avd in ctx.existing(["~/.android/avd/*.avd"]) where Paths.isDirectory(avd) {
            let name = Paths.name(avd).replacingOccurrences(of: ".avd", with: "")
            var targets = [CleanTarget(path: avd)]
            let ini = Paths.join(Paths.parent(avd), "\(name).ini")
            if Paths.exists(ini) { targets.append(CleanTarget(path: ini)) }
            items.append(JunkItem(
                id: "dev.android.avd.\(name)", category: .developer, title: L("Android 模拟器 \(name)"),
                detail: L("上次修改：\(DateText.relative(Paths.modificationDate(avd)))"), icon: .symbol("cpu"),
                targets: targets, safety: .caution, note: L("模拟器中的应用与数据会一并删除"),
                groupKey: "dev.android.avd.\(name)"))
        }
        let images = ctx.existing(["~/Library/Android/sdk/system-images/*/*/*"]).filter(Paths.isDirectory)
        if !images.isEmpty {
            items.append(JunkItem(
                id: "dev.android.sysimages", category: .developer, title: L("Android 系统镜像"),
                detail: L("\(images.count) 个，供模拟器使用"), icon: .symbol("cpu"),
                targets: images.map { CleanTarget(path: $0) }, safety: .caution,
                note: L("删除后对应的模拟器无法启动，需要在 SDK Manager 中重新下载")))
        }
        return items
    }

    // MARK: - 其他

    /// 命令行工具自动更新后留下的旧版本：保留启动器指向的版本和最新版本。
    static let versionedTools: [(title: String, dir: String, launchers: [String])] = [
        (L("Claude Code 旧版本"), "~/.local/share/claude/versions", ["~/.local/bin/claude"]),
        (L("Cursor Agent 旧版本"), "~/.local/share/cursor-agent/versions", ["~/.local/bin/cursor-agent", "~/.local/bin/agent"]),
    ]

    static func oldToolVersions(_ ctx: JunkContext, tools: [(title: String, dir: String, launchers: [String])] = versionedTools,
                                running: @autoclosure () -> RunningTools = RunningTools.current()) -> [JunkItem] {
        var items: [JunkItem] = []
        for tool in tools {
            let dir = Paths.expand(tool.dir)
            let versions = Paths.children(dir).filter { !$0.hasPrefix(".") }.map { Paths.join(dir, $0) }
            guard versions.count > 1 else { continue }
            var keep = Set<String>()
            for l in tool.launchers {
                guard let real = Paths.realpath(Paths.expand(l)) else { continue }
                if let v = versions.first(where: { Paths.isSameOrDescendant(real, of: $0) }) { keep.insert(v) }
            }
            if let newest = versions.max(by: { (Paths.modificationDate($0) ?? .distantPast) < (Paths.modificationDate($1) ?? .distantPast) }) {
                keep.insert(newest)
            }
            // 还开着的会话正在用的版本也留着：自动更新只是把启动器指向了新版本，之前开的会话跑的还是旧版本的文件
            let inUse = running()
            for v in versions where inUse.uses(v) { keep.insert(v) }
            let old = versions.filter { !keep.contains($0) }
            guard !old.isEmpty else { continue }
            items.append(JunkItem(
                id: "dev.oldversions.\(tool.dir)", category: .developer, title: tool.title,
                detail: L("自动更新后遗留的 \(old.count) 个旧版本（保留当前与最新版本）"), icon: .symbol("terminal"),
                targets: old.map { CleanTarget(path: $0) }, safety: .safe))
        }
        return items
    }

    /// VS Code 系编辑器把被新版本替换掉的扩展记录在 extensions/.obsolete 中，等下次启动时才删除
    static let editorExtensionDirs = [
        "~/.vscode/extensions", "~/.vscode-insiders/extensions", "~/.vscode-oss/extensions", "~/.cursor/extensions",
        "~/.windsurf/extensions", "~/.trae/extensions", "~/.trae-cn/extensions", "~/.kiro/extensions",
        "~/.antigravity/extensions",
    ]

    /// 静态列表 + Home 下任何带 `extensions/.obsolete` 的隐藏目录（覆盖其它 VS Code 系分支）
    static func editorExtensionCandidates() -> [String] {
        var dirs = editorExtensionDirs.map(Paths.expand)
        let home = Paths.expand("~")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home)) ?? []
        for name in names where name.hasPrefix(".") && name.count > 1 {
            let dir = Paths.join(Paths.join(home, name), "extensions")
            if !dirs.contains(dir), FileManager.default.fileExists(atPath: Paths.join(dir, ".obsolete")) {
                dirs.append(dir)
            }
        }
        return dirs
    }

    /// 扩展目录所在的点目录 → 编辑器的 bundle id。扩展是在编辑器开着的时候更新的，被标成废弃的旧版本往往还加载着，
    /// 要等编辑器重启才真的不用了：带上 bundle id，清理前会提示先退出编辑器，自动清理在编辑器开着时也会跳过
    static let editorBundleIDs: [String: [String]] = [
        ".vscode": ["com.microsoft.VSCode"], ".vscode-insiders": ["com.microsoft.VSCodeInsiders"],
        ".vscode-oss": ["com.vscodium"], ".cursor": ["com.todesktop.230313mzl4w4u92"],
        ".windsurf": ["com.exafunction.windsurf"], ".trae": ["com.trae.app"], ".trae-cn": ["cn.trae.app"],
        ".antigravity": ["com.google.antigravity"],
    ]

    static func obsoleteEditorExtensions(_ ctx: JunkContext, candidates: [String]? = nil,
                                         running: @autoclosure () -> RunningTools = RunningTools.current()) -> [JunkItem] {
        var targets: [CleanTarget] = []
        var bundleIDs = Set<String>()
        var inUse: RunningTools?
        for dir in candidates ?? editorExtensionCandidates() {
            let file = Paths.join(dir, ".obsolete")
            guard let data = FileManager.default.contents(atPath: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for (name, flag) in json where (flag as? Bool) == true {
                // 只接受普通的扩展目录名，防止 .obsolete 里出现路径
                guard !name.contains("/"), !name.hasPrefix("."), !name.isEmpty else { continue }
                let p = Paths.join(dir, name)
                guard Paths.isDirectory(p), !Paths.isSymlink(p) else { continue }
                // 旧版本扩展启动的语言服务器之类还在跑：先不删
                if inUse == nil { inUse = running() }
                if inUse?.uses(p) == true { continue }
                targets.append(CleanTarget(path: p))
                bundleIDs.formUnion(editorBundleIDs[Paths.name(Paths.parent(dir))] ?? [])
            }
        }
        guard !targets.isEmpty else { return [] }
        return [JunkItem(
            id: "dev.editor.obsolete", category: .developer, title: L("编辑器的旧版扩展"),
            detail: L("VS Code / Cursor 等更新扩展后遗留的旧版本（\(targets.count) 个）"), icon: .symbol("puzzlepiece.extension"),
            targets: targets, safety: .safe, note: L("编辑器已标记为废弃，本来会在下次启动时自己删除"),
            bundleIDs: bundleIDs.sorted())]
    }

    static func misc(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = oldToolVersions(ctx) + obsoleteEditorExtensions(ctx)
        let dockerLogs = ctx.contents(["~/Library/Containers/com.docker.docker/Data/log"], olderThanDays: 1)
        if !dockerLogs.isEmpty {
            items.append(JunkItem(id: "dev.docker.logs", category: .developer, title: L("Docker Desktop 日志"),
                                  icon: .app("com.docker.docker"), targets: dockerLogs, safety: .safe))
        }
        return items
    }
}

/// 现在有哪些进程在跑、各自是从哪儿启动的。清“旧版本”“工具自己的运行环境”之前先看一眼：还有人在用的不能删。
/// 只在内存里比对路径，不显示、不保存
struct RunningTools: Sendable {
    /// 可执行文件的真实路径（proc_pidpath）
    var executables: [String]
    /// 完整命令行（ps）。脚本交给解释器跑、或者通过符号链接启动时，路径只出现在命令行里
    ///（比如 uvx 建的环境里，bin/python 是指向别处的链接）
    var commandLines: [String]

    init(executables: [String] = [], commandLines: [String] = []) {
        self.executables = executables
        self.commandLines = commandLines
    }

    /// 有没有进程是从 path 启动的：可执行文件就是它 / 在它里面，或者命令行里提到了它或它里面的路径
    func uses(_ path: String) -> Bool {
        var forms = [path]
        if let real = Paths.realpath(path), real != path { forms.append(real) }
        for p in forms {
            let inside = p.hasSuffix("/") ? p : p + "/"
            if executables.contains(where: { $0 == p || $0.hasPrefix(inside) }) { return true }
            if commandLines.contains(where: { line in
                line.contains(inside) || line == p || line.hasPrefix(p + " ") || line.hasSuffix(" " + p) || line.contains(" " + p + " ")
            }) { return true }
        }
        return false
    }

    private static let cache = Locked<(at: Date, value: RunningTools)?>(nil)

    /// 当前的进程快照（几秒内重复问只查一次：一次扫描里好几条规则都要用）
    static func current(maxAge: TimeInterval = 3) -> RunningTools {
        if let c = cache.withLock({ $0 }), Date().timeIntervalSince(c.at) < maxAge { return c.value }
        var executables: [String] = []
        let estimate = proc_listallpids(nil, 0)
        if estimate > 0 {
            var pids = [Int32](repeating: 0, count: Int(estimate) + 64)
            let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.size))
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
            for pid in pids.prefix(Int(max(0, n))) where pid > 0 {
                if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 { executables.append(String(cString: buffer)) }
            }
        }
        let ps = Shell.run("/bin/ps", ["-axww", "-o", "command="], timeout: 10)
        let lines = ps.stdout.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let value = RunningTools(executables: executables, commandLines: lines)
        cache.withLock { $0 = (Date(), value) }
        return value
    }
}
