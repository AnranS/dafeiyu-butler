import AppKit
import Foundation
import Security

public struct AppEntry: Identifiable, Hashable, Sendable {
    public var id: String { app.path }
    /// 安全 / 终端管控 / VPN 类软件：需要用它自带的卸载程序
    public var isProtected: Bool { ProtectedSoftware.matches(app.bundleID) || ProtectedSoftware.matches(app.name) }
    public let app: InstalledApp
    public var size: Int64
    public var lastUsed: Date?
    public var teamID: String?
    public init(app: InstalledApp, size: Int64, lastUsed: Date?, teamID: String? = nil) {
        self.app = app
        self.size = size
        self.lastUsed = lastUsed
        self.teamID = teamID
    }
}

public struct Leftover: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case appSupport, caches, preferences, containers, groupContainers, savedState, webData, logs,
             launchItems, scripts, crashReports, dotFolder, other

        public var title: String {
            switch self {
            case .appSupport: return L("应用数据")
            case .caches: return L("缓存")
            case .preferences: return L("偏好设置")
            case .containers: return L("沙盒容器")
            case .groupContainers: return L("共享容器")
            case .savedState: return L("窗口状态")
            case .webData: return L("网页数据 / Cookies")
            case .logs: return L("日志")
            case .launchItems: return L("启动项 / 后台服务")
            case .scripts: return L("应用脚本")
            case .crashReports: return L("崩溃报告")
            case .dotFolder: return L("主目录中的配置")
            case .other: return L("其他")
            }
        }
    }

    public enum Confidence: Int, Sendable, Comparable {
        case low = 0, medium = 1, high = 2
        public static func < (a: Confidence, b: Confidence) -> Bool { a.rawValue < b.rawValue }
        public var label: String {
            switch self {
            case .high: return L("确定")
            case .medium: return L("很可能")
            case .low: return L("可能（与其他应用共享）")
            }
        }
    }

    public var id: String { path }
    public let path: String
    public let kind: Kind
    public let confidence: Confidence
    public let needsAdmin: Bool
    public var size: Int64 = 0

    public var selectedByDefault: Bool { confidence >= .medium && kind != .dotFolder }
}

public enum AppInventory {
    /// 可卸载的应用：排除系统应用与本应用自身。
    public static func uninstallableApps(catalog: AppCatalog, ownBundleID: String) -> [InstalledApp] {
        catalog.apps.filter { !$0.isSystem && $0.bundleID != ownBundleID && !$0.path.hasPrefix("/System/") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func sizes(of apps: [InstalledApp], cancel: CancelToken? = nil) -> [String: Int64] {
        let r = ParallelSizer.sizes(apps.map { SizeRequest(path: $0.path) }, cancel: cancel)
        var out: [String: Int64] = [:]
        for (i, a) in apps.enumerated() { out[a.path] = r[i].bytes }
        return out
    }

    public static func lastUsed(_ path: String) -> Date? { Spotlight.lastUsedDate(path) }

    /// 代码签名中的 Team ID（用于匹配共享容器）。
    public static func teamID(of path: String) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }
}

public enum LeftoverFinder {
    struct Location {
        let path: String
        let kind: Leftover.Kind
        let admin: Bool
        let allowNameMatch: Bool
    }

    static var locations: [Location] {
        let l = Paths.lib
        return [
            Location(path: l("Application Support"), kind: .appSupport, admin: false, allowNameMatch: true),
            Location(path: l("Caches"), kind: .caches, admin: false, allowNameMatch: true),
            Location(path: l("Preferences"), kind: .preferences, admin: false, allowNameMatch: false),
            Location(path: l("Preferences/ByHost"), kind: .preferences, admin: false, allowNameMatch: false),
            Location(path: l("Containers"), kind: .containers, admin: false, allowNameMatch: false),
            Location(path: l("Group Containers"), kind: .groupContainers, admin: false, allowNameMatch: false),
            Location(path: l("Saved Application State"), kind: .savedState, admin: false, allowNameMatch: false),
            Location(path: l("HTTPStorages"), kind: .webData, admin: false, allowNameMatch: false),
            Location(path: l("WebKit"), kind: .webData, admin: false, allowNameMatch: false),
            Location(path: l("Cookies"), kind: .webData, admin: false, allowNameMatch: false),
            Location(path: l("Logs"), kind: .logs, admin: false, allowNameMatch: true),
            Location(path: l("LaunchAgents"), kind: .launchItems, admin: false, allowNameMatch: false),
            Location(path: l("Application Scripts"), kind: .scripts, admin: false, allowNameMatch: false),
            Location(path: "/Library/Application Support", kind: .appSupport, admin: true, allowNameMatch: true),
            Location(path: "/Library/Caches", kind: .caches, admin: true, allowNameMatch: false),
            Location(path: "/Library/Preferences", kind: .preferences, admin: true, allowNameMatch: false),
            Location(path: "/Library/LaunchAgents", kind: .launchItems, admin: true, allowNameMatch: false),
            Location(path: "/Library/LaunchDaemons", kind: .launchItems, admin: true, allowNameMatch: false),
            Location(path: "/Library/PrivilegedHelperTools", kind: .launchItems, admin: true, allowNameMatch: false),
            Location(path: "/Library/Logs", kind: .logs, admin: true, allowNameMatch: true),
        ]
    }

    /// 太常见、不能用来按名称匹配的词
    static let genericNames: Set<String> = [
        "app", "apps", "code", "data", "cache", "caches", "logs", "log", "helper", "update", "updater", "installer",
        "setup", "settings", "preferences", "notes", "music", "photos", "mail", "maps", "news", "calendar",
        "messages", "books", "podcasts", "tv", "clock", "weather", "stocks", "home", "preview", "terminal",
        "console", "safari", "finder", "keychain", "system", "library", "support", "common", "shared", "user",
        "users", "temp", "tmp", "default", "google", "microsoft", "apple", "adobe", "tencent", "bytedance",
        "electron", "chromium", "java", "python", "node", "unity", "steam", "chat", "browser", "editor", "player",
        "translate", "translator", "screenshot", "recorder", "cloud", "drive", "sync", "agent", "service",
    ]

    static let strippedSuffixes = [".plist", ".savedState", ".binarycookies", ".lockfile"]

    static func stem(_ name: String) -> String {
        var s = name
        for suf in strippedSuffixes where s.hasSuffix(suf) { s = String(s.dropLast(suf.count)) }
        return s
    }

    static func containerIdentifier(_ dir: String) -> String? {
        let meta = NSDictionary(contentsOfFile: Paths.join(dir, ".com.apple.containermanagerd.metadata.plist"))
        return meta?["MCMMetadataIdentifier"] as? String
    }

    public static func find(for app: InstalledApp, catalog: AppCatalog, teamID: String?) -> [Leftover] {
        let bid = app.bundleID.lowercased()
        let isApple = bid.hasPrefix("com.apple.")
        var names = Set<String>()
        for n in [app.name, app.bundleName, app.executable ?? "", Paths.name(app.path).replacingOccurrences(of: ".app", with: "")] {
            let k = AppCatalog.normalize(n)
            if k.count >= 4 && !genericNames.contains(k) { names.insert(k) }
        }
        // 与其他已安装应用重名的名字不用于匹配
        names = names.filter { n in !catalog.apps.contains { $0.bundleID != app.bundleID && AppCatalog.normalize($0.name) == n } }

        // 同一 bundle id 还装了另一份（如 Xcode.app 与 Xcode-beta.app）：数据是共用的，最多算“可能”
        let sharedWithTwin = catalog.apps.contains { $0.bundleID.lowercased() == bid && $0.path != app.path }
        var out: [String: Leftover] = [:]
        func add(_ path: String, _ kind: Leftover.Kind, _ confidence: Leftover.Confidence, _ admin: Bool) {
            let conf = sharedWithTwin ? .low : confidence
            if Paths.isSameOrDescendant(path, of: app.path) { return }
            if let existing = out[path], existing.confidence >= conf { return }
            out[path] = Leftover(path: path, kind: kind, confidence: conf, needsAdmin: admin)
        }

        for loc in locations {
            for entry in Paths.children(loc.path) {
                let p = Paths.join(loc.path, entry)
                let s = stem(entry)
                let sl = s.lowercased()
                if !isApple && (sl.hasPrefix("com.apple.") || sl.hasPrefix("group.com.apple.")) { continue }
                // 属于其他已安装应用的，不动
                if Paths.looksLikeBundleID(s), let owner = catalog.owner(ofBundleID: s), owner.bundleID.lowercased() != bid { continue }

                if sl == bid || sl.hasPrefix(bid + ".") {
                    add(p, loc.kind, .high, loc.admin)
                    continue
                }
                switch loc.kind {
                case .containers:
                    if !Paths.looksLikeBundleID(entry), let ident = containerIdentifier(p)?.lowercased(),
                       ident == bid || ident.hasPrefix(bid + ".") {
                        add(p, .containers, .high, false)
                    }
                case .groupContainers:
                    // 去掉 Team ID 前缀与 group. 前缀后精确比较（不能用子串：com.foo.app 不应匹配 com.foo.app.pro）
                    let stripped = groupContainerIdentifier(sl)
                    if stripped == bid || stripped.hasPrefix(bid + ".") {
                        if let owner = catalog.owner(ofBundleID: stripped), owner.bundleID.lowercased() != bid { break }
                        add(p, .groupContainers, .high, false)
                    } else if let t = teamID?.lowercased(), !t.isEmpty, sl.hasPrefix(t + ".") {
                        // 仅凭 Team ID 匹配：同一开发者的其他应用可能共用，只列出、不默认勾选
                        add(p, .groupContainers, .low, false)
                    }
                case .launchItems:
                    // 同厂商的后台服务：名称里还必须包含应用名，避免误伤同厂商其他产品（如 com.tencent.LemonMonitor ≠ 微信）
                    if sl.hasPrefix(bid + "-") {
                        add(p, .launchItems, .high, loc.admin)
                    } else if sl.hasPrefix(vendorPrefix(bid)) && !vendorPrefix(bid).isEmpty,
                              names.contains(where: { AppCatalog.normalize(s).contains($0) }) {
                        let shared = catalog.hasVendorApp(forBundleID: bid, excluding: app.bundleID)
                        add(p, .launchItems, shared ? .low : .medium, loc.admin)
                    }
                default:
                    if loc.allowNameMatch && names.contains(AppCatalog.normalize(s)) {
                        // 系统目录中按名称匹配的（如 /Library/Application Support/GarageBand 可能与 Logic 共用）只列出、不默认勾选
                        add(p, loc.kind, loc.admin ? .low : .medium, loc.admin)
                    }
                }
            }
        }

        // 已知应用的数据目录（如 VS Code → Application Support/Code）
        for (owner, known) in KnownApps.byOwner where known.bundleIDs.contains(where: { $0.lowercased() == bid }) {
            for base in ["Application Support", "Caches", "Logs"] {
                let p = Paths.lib("\(base)/\(owner)")
                if Paths.exists(p) { add(p, base == "Caches" ? .caches : base == "Logs" ? .logs : .appSupport, .high, false) }
            }
        }
        for dot in KnownApps.dotFolders[bid] ?? [] {
            let p = Paths.join(Paths.home, dot)
            if Paths.exists(p) { add(p, .dotFolder, .medium, false) }
        }

        // 崩溃报告
        if let exe = app.executable, exe.count >= 3 {
            for dir in [Paths.lib("Logs/DiagnosticReports"), "/Library/Logs/DiagnosticReports"] {
                for f in Paths.children(dir) where f.hasPrefix(exe + "_") || f.hasPrefix(exe + "-") {
                    add(Paths.join(dir, f), .crashReports, .high, dir.hasPrefix("/Library"))
                }
            }
        }

        var list = Array(out.values)
        // 去掉被其他条目包含的子路径
        list = list.filter { l in !list.contains { $0.path != l.path && Paths.isDescendant(l.path, of: $0.path) } }
        let sizes = ParallelSizer.sizes(list.map { SizeRequest(path: $0.path) }, workers: 4)
        for i in list.indices { list[i].size = sizes[i].bytes }
        return list.sorted { ($0.confidence, $0.size) > ($1.confidence, $1.size) }
    }

    /// “TEAMID.com.foo.bar” / “group.com.foo.bar” → “com.foo.bar”
    static func groupContainerIdentifier(_ name: String) -> String {
        var s = name
        if let dot = s.firstIndex(of: "."), s.distance(from: s.startIndex, to: dot) == 10,
           s[..<dot].allSatisfy({ $0.isLetter || $0.isNumber }) {
            s = String(s[s.index(after: dot)...])
        }
        if s.hasPrefix("group.") { s = String(s.dropFirst(6)) }
        return s
    }

    static func vendorPrefix(_ bid: String) -> String {
        let parts = bid.split(separator: ".")
        guard parts.count >= 3 else { return "" }
        return parts[0...1].joined(separator: ".").lowercased() + "."
    }
}

/// 已卸载应用留下的残留（孤儿文件）。
public struct OrphanGroup: Identifiable, Hashable, Sendable {
    public var id: String { identifier }
    public let identifier: String
    public let displayName: String
    public var items: [Leftover]
    public var size: Int64 { items.reduce(0) { $0 + $1.size } }
    public var confidence: Leftover.Confidence { items.map(\.confidence).max() ?? .low }
}

public enum OrphanFinder {
    public static func find(catalog: AppCatalog, ownBundleID: String, cancel: CancelToken? = nil) -> [OrphanGroup] {
        guard var groups = candidates(catalog: catalog, ownBundleID: ownBundleID, cancel: cancel) else { return [] }

        let all = groups.flatMap { $0.value }
        let sizes = ParallelSizer.sizes(all.map { SizeRequest(path: $0.path) }, cancel: cancel)
        var sizeByPath: [String: Int64] = [:]
        for (i, l) in all.enumerated() { sizeByPath[l.path] = sizes[i].bytes }

        // 扩展的分组并入宿主应用（tv.danmaku.bilianime.widget → tv.danmaku.bilianime）
        for key in groups.keys.sorted(by: { $0.count > $1.count }) {
            var parts = key.split(separator: ".").map(String.init)
            while parts.count > 3 {
                parts.removeLast()
                let parentKey = parts.joined(separator: ".")
                if groups[parentKey] != nil, let items = groups.removeValue(forKey: key) {
                    groups[parentKey, default: []] += items
                    break
                }
            }
        }

        var result: [OrphanGroup] = []
        for (key, items) in groups {
            var withSizes = items.map { l -> Leftover in var c = l; c.size = sizeByPath[l.path] ?? 0; return c }
            withSizes.sort { $0.size > $1.size }
            let g = OrphanGroup(identifier: key, displayName: displayName(for: key), items: withSizes)
            // 只有一个很小的偏好设置文件的，不打扰用户
            if g.size < 20_000 { continue }
            result.append(g)
        }
        return result.sorted { $0.size > $1.size }
    }

    public struct Recheck: Sendable {
        /// 现在仍然是残留、可以照常删除的
        public var removable: [Leftover] = []
        /// 这次不动的：路径 + 给用户看的原因
        public var skipped: [RemovalReport.Failure] = []
        /// 对应的应用现在装着的那几组（OrphanGroup.id）
        public var staleGroups: Set<String> = []
    }

    public static var installedAgainReason: String { L("对应的应用现在装着，这已经不是残留，已跳过") }

    /// 删除前再对一遍：残留列表可能是很久以前查的，期间把应用装回来了，它的数据就不能再当残留删。
    /// 用刚读的应用索引重新找一遍候选；一组里只要有一项不再是残留，整组都不动
    public static func recheck(_ groups: [OrphanGroup], catalog: AppCatalog, ownBundleID: String) -> Recheck {
        let still = Set((candidates(catalog: catalog, ownBundleID: ownBundleID) ?? [:]).values.flatMap { $0.map(\.path) })
        var out = Recheck()
        for g in groups {
            let present = g.items.filter { Paths.exists($0.path) }
            for item in g.items where !Paths.exists(item.path) {
                out.skipped.append(.init(path: item.path, reason: StaleCheck.missingReason))
            }
            if present.allSatisfy({ still.contains($0.path) }) {
                out.removable += present
            } else {
                out.staleGroups.insert(g.id)
                out.skipped += present.map { .init(path: $0.path, reason: installedAgainReason) }
            }
        }
        return out
    }

    /// 不属于任何已安装应用的数据，按应用标识分组（还没算大小、没合并扩展、没过滤）。取消时返回 nil
    static func candidates(catalog: AppCatalog, ownBundleID: String, cancel: CancelToken? = nil) -> [String: [Leftover]]? {
        var groups: [String: [Leftover]] = [:]
        var lsCache: [String: Bool] = [:]
        func installed(_ bid: String) -> Bool {
            if catalog.owner(ofBundleID: bid) != nil { return true }
            var parts = bid.split(separator: ".").map(String.init)
            while parts.count >= 3 {
                let b = parts.joined(separator: ".")
                if let c = lsCache[b] { if c { return true } } else {
                    let known = AppCatalog.launchServicesKnows(b)
                    lsCache[b] = known
                    if known { return true }
                }
                parts.removeLast()
            }
            return false
        }

        for loc in LeftoverFinder.locations where !loc.admin {
            if cancel?.isCancelled == true { return nil }
            for entry in Paths.children(loc.path) {
                let p = Paths.join(loc.path, entry)
                var ident = LeftoverFinder.stem(entry)
                if loc.kind == .containers && !Paths.looksLikeBundleID(ident) {
                    guard let i = LeftoverFinder.containerIdentifier(p) else { continue }
                    ident = i
                }
                if loc.kind == .groupContainers { continue }   // 共享容器无法可靠判断归属
                guard Paths.looksLikeBundleID(ident) else { continue }
                let lower = ident.lowercased()
                if lower.hasPrefix("com.apple.") || lower.hasPrefix("group.") || lower.hasPrefix("systemgroup.") { continue }
                if sdkPrefixes.contains(where: { lower.hasPrefix($0) }) { continue }
                if lower == ownBundleID.lowercased() || lower.hasPrefix(ownBundleID.lowercased() + ".") { continue }
                if loc.kind == .preferences && lower.hasPrefix("loginwindow") { continue }
                if installed(ident) { continue }
                let shared = catalog.hasVendorApp(forBundleID: ident)
                let key = appKey(ident)
                groups[key, default: []].append(Leftover(path: p, kind: loc.kind, confidence: shared ? .low : .high, needsAdmin: false))
            }
        }
        // 已知应用的数据目录（非 bundle id 命名，如 Application Support/Cursor）
        for (owner, known) in KnownApps.byOwner where !known.bundleIDs.isEmpty {
            if known.bundleIDs.contains(where: installed) { continue }
            // 按名称再确认一次（有些应用的 bundle id 是通用的，比如 com.github.Electron）
            let ownerLast = owner.split(separator: "/").last.map(String.init) ?? owner
            if catalog.app(named: known.name) != nil || catalog.app(named: ownerLast) != nil { continue }
            for base in ["Application Support", "Caches"] {
                let p = Paths.lib("\(base)/\(owner)")
                if Paths.exists(p) {
                    groups[known.bundleIDs[0].lowercased(), default: []].append(
                        Leftover(path: p, kind: base == "Caches" ? .caches : .appSupport, confidence: .medium, needsAdmin: false))
                }
            }
        }
        return groups
    }

    /// SDK / 命令行工具使用的标识，不属于任何应用
    static let sdkPrefixes = [
        "org.swift.", "com.bugsnag.", "io.sentry", "com.crashlytics", "org.sparkle-project.", "com.google.keystone",
        "com.google.googleupdater", "com.microsoft.autoupdate", "com.github.electron", "com.electron.app",
        "com.firebase", "com.segment.", "com.amplitude", "com.mixpanel", "org.python.", "org.nodejs.",
        "com.oracle.java", "net.java.", "com.apple",
    ]

    /// 把 com.foo.app.helper 之类归到 com.foo.app
    static func appKey(_ ident: String) -> String {
        var parts = ident.lowercased().split(separator: ".").map(String.init)
        let noise: Set<String> = ["helper", "agent", "launcher", "updater", "update", "daemon", "extension", "service",
                                  "plugin", "notificationserviceextension", "share", "widget", "shipit", "loginhelper", "xpc"]
        while parts.count > 3, let last = parts.last, noise.contains(last) || last.hasSuffix("helper") || last.hasSuffix("extension") {
            parts.removeLast()
        }
        return parts.joined(separator: ".")
    }

    static func displayName(for key: String) -> String {
        for (_, known) in KnownApps.byOwner where known.bundleIDs.contains(where: { $0.lowercased() == key }) {
            return known.name
        }
        let parts = key.split(separator: ".")
        let last = parts.last.map(String.init) ?? key
        return last.prefix(1).uppercased() + last.dropFirst()
    }
}

public enum Uninstaller {
    /// 卸载前先让应用退出。它不肯退出（比如弹着“要保存吗”）就不能往下做：一边运行一边被搬走本体和数据，
    /// 应用会出错，数据也会被它重新写出来。这时返回一份只有这条失败的报告；已经退出（或本来没在运行）返回 nil
    public static func quitBeforeUninstall(_ app: InstalledApp, timeout: TimeInterval = 10) -> RemovalReport? {
        guard RunningApps.isRunning(app.bundleID),
              !RunningApps.quit([app.bundleID], timeout: timeout).isEmpty else { return nil }
        var report = RemovalReport()
        report.failures.append(.init(path: app.path,
                                     reason: L("“\(app.name)”没有退出（可能有未保存的内容），这次没有卸载。请先手动退出它再试")))
        return report
    }

    /// 卸载：应用与残留都移到废纸篓（系统目录中的残留通过管理员权限移动），可以恢复。
    public static func uninstall(app: InstalledApp?, leftovers: [Leftover], cancel: CancelToken? = nil) -> RemovalReport {
        var report = RemovalReport()
        let remover = Remover()
        var adminCommands: [[String]] = []

        // 先卸载后台服务
        for l in leftovers where l.kind == .launchItems && l.path.hasSuffix(".plist") {
            if l.needsAdmin {
                if l.path.hasPrefix("/Library/LaunchDaemons") {
                    adminCommands.append(["/bin/launchctl", "bootout", "system", l.path])
                }
            } else {
                _ = Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())", l.path], timeout: 15)
            }
        }

        if let app {
            let size = SizeCalculator().size(of: app.path).bytes
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: app.path), resultingItemURL: nil)
                report.trashedBytes += size
                report.removedCount += 1
            } catch {
                // 权限不足 / “App 管理”保护：交给访达处理（会自动请求授权）
                let r = FinderBridge.moveToTrash([app.path])
                if r.ok && !Paths.exists(app.path) {
                    report.trashedBytes += size
                    report.removedCount += 1
                } else {
                    report.failures.append(.init(path: app.path, reason: r.message.isEmpty ? L("无法移到废纸篓") : r.message))
                }
            }
        }

        // 需要管理员权限的部分：同样移到废纸篓（可恢复），而不是直接删除
        struct AdminJob { let command: [String]; let bytes: Int64; let label: String; var ignoreFailure = false }
        // 卸载后台服务失败（例如本来就没加载）不算卸载失败
        var adminJobs: [AdminJob] = adminCommands.map { AdminJob(command: $0, bytes: 0, label: $0.last ?? "", ignoreFailure: true) }
        for l in leftovers {
            if cancel?.isCancelled == true { break }
            if l.needsAdmin {
                let t = CleanTarget(path: l.path, mode: .item)
                guard PathSafety.check(l.path, origin: .user).isAllowed else {
                    report.failures.append(.init(path: l.path, reason: L("已拒绝：受保护的位置")))
                    continue
                }
                let cmds = AdminRunner.commands(for: t, method: .trash)
                if cmds.isEmpty {
                    // 钉不住它所在的目录（上级目录进不去、解析掉符号链接后落在受保护的位置……）：不交给 root，但要说明没处理，
                    // 不能悄悄略过
                    report.failures.append(.init(path: l.path, reason: L("无法安全地交给管理员处理，已跳过")))
                    continue
                }
                for c in cmds { adminJobs.append(AdminJob(command: c, bytes: l.size, label: l.path)) }
                continue
            }
            var r = remover.remove(CleanTarget(path: l.path, mode: .item), method: .trash, origin: .user, cancel: cancel)
            var retried: [String] = []
            for denied in r.permissionDenied {
                let cmds = AdminRunner.commands(for: denied, method: .trash)
                if cmds.isEmpty { continue }   // 无法安全地交给管理员，保留为失败
                retried.append(denied.path)
                for c in cmds {
                    adminJobs.append(AdminJob(command: c, bytes: max(0, l.size - r.trashedBytes), label: denied.path))
                }
            }
            r.failures.removeAll { f in retried.contains { Paths.isSameOrDescendant(f.path, of: $0) } }
            r.permissionDenied = []
            report.merge(r)
        }

        if !adminJobs.isEmpty {
            let outcome = AdminRunner.run(commands: adminJobs.map(\.command),
                                          prompt: L("大肥鱼管家需要管理员权限，把系统目录中的残留文件移到废纸篓。"))
            if outcome.cancelled {
                report.failures.append(.init(path: L("管理员权限"), reason: L("已取消授权，需要管理员权限的残留未处理")))
            } else {
                for (i, job) in adminJobs.enumerated() {
                    if outcome.failedIndexes.contains(i) {
                        if !job.ignoreFailure { report.failures.append(.init(path: job.label, reason: L("管理员命令执行失败"))) }
                    } else {
                        report.trashedBytes += job.bytes
                    }
                }
            }
        }
        return report
    }
}
