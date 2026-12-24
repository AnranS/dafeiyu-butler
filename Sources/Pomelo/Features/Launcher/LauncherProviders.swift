import AppKit
import PomeloCore
import SwiftUI

// MARK: - 应用索引

/// 可启动的应用（/Applications、~/Applications、系统应用、访达、应用包里带的应用），以及系统设置的各个面板
struct LaunchableApp: Sendable {
    let path: String
    let bundleID: String
    let name: String
    /// 搜索键（各语言的名字、拼音、首字母），建索引时在后台处理成能直接按字节比的形式
    let keys: SearchMatcher.Keys
    let isSystem: Bool
    /// App Store 装的 iPhone / iPad 应用（大肥鱼管家的卸载列表里没有它们）
    var isWrappediOS = false
    /// 安全软件、VPN、输入法等（不提供退出、卸载）。建索引时在后台算好，打字时不用再查
    var isProtected = false
    /// 放在别的应用包里的应用（Xcode 里的 Instruments 等），不单独卸载
    var isEmbedded = false
    /// 系统设置的面板（x-apple.systempreferences: 链接）
    var settingsURL: URL? = nil
}

@MainActor
final class AppIndex {
    private(set) var apps: [LaunchableApp] = []
    private var builtAt = Date.distantPast
    private var building = false
    /// 路径 → 上次读到的结果和当时的修改时间：没变的应用包不再读 Info.plist、不再算拼音
    private var cache: [String: AppIndex.Cached] = [:]
    var onUpdate: (() -> Void)?

    struct Cached: Sendable {
        let stamp: Double
        /// nil 表示这个路径不是能打开的应用（也记下来，下次不用再读）
        let app: LaunchableApp?
    }

    /// 超过一分钟没刷新就在后台重建（新装 / 删除的应用能及时出现）
    func refreshIfNeeded() {
        guard !building, Date().timeIntervalSince(builtAt) > 60 else { return }
        building = true
        let previous = cache
        Task.detached(priority: .userInitiated) {
            let (list, cache) = AppIndex.build(previous: previous)
            await MainActor.run {
                self.apps = list
                self.cache = cache
                self.builtAt = Date()
                self.building = false
                self.onUpdate?()
            }
        }
    }

    /// 要读的名字的语言：英文、中文，以及系统和大肥鱼管家自己的首选语言
    nonisolated static var languages: Set<String> {
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String] ?? []
        return AppNames.wantedLanguages(preferred: global + Locale.preferredLanguages)
    }

    nonisolated static func build(previous: [String: Cached] = [:]) -> (apps: [LaunchableApp], cache: [String: Cached]) {
        let roots: [(String, Int, Bool)] = [
            ("/Applications", 3, false),
            (Paths.join(Paths.home, "Applications"), 3, false),
            ("/System/Applications", 2, true),
            ("/System/Library/CoreServices/Applications", 1, true),
        ]
        var paths: [(path: String, system: Bool)] = [("/System/Library/CoreServices/Finder.app", true)]
        func collect(_ dir: String, _ depth: Int, _ system: Bool) {
            guard depth > 0 else { return }
            for name in Paths.children(dir) where !name.hasPrefix(".") {
                let p = Paths.join(dir, name)
                if name.hasSuffix(".app") { paths.append((p, system)) }
                else if Paths.isDirectory(p) && !Paths.isSymlink(p) { collect(p, depth - 1, system) }
            }
        }
        for (root, depth, system) in roots { collect(root, depth, system) }
        // 应用包里带的应用：Xcode 的 Instruments、Accessibility Inspector、Simulator 等
        var embedded: [(path: String, system: Bool)] = []
        for (p, system) in paths {
            for sub in ["Contents/Applications", "Contents/Developer/Applications"] {
                let dir = Paths.join(p, sub)
                for name in Paths.children(dir) where name.hasSuffix(".app") { embedded.append((Paths.join(dir, name), system)) }
            }
        }

        let languages = Self.languages
        var cache: [String: Cached] = [:]
        func cached(_ path: String, _ read: () -> LaunchableApp?) -> LaunchableApp? {
            let s = stamp(path)
            if let c = previous[path], c.stamp == s { cache[path] = c; return c.app }
            let app = read()
            cache[path] = Cached(stamp: s, app: app)
            return app
        }

        var seen = Set<String>()
        var out: [LaunchableApp] = []
        func add(_ app: LaunchableApp?) {
            guard let app, seen.insert(app.bundleID.lowercased()).inserted else { return }
            out.append(app)
        }
        for (path, system) in paths { add(cached(path) { readApp(path, system: system, languages: languages) }) }
        for (path, system) in embedded {
            add(cached(path) {
                guard var app = readApp(path, system: system, languages: languages) else { return nil }
                app.isEmbedded = true
                return app
            })
        }
        // 系统设置的面板（声音、蓝牙、通用……）
        let extensions = "/System/Library/ExtensionKit/Extensions"
        for name in Paths.children(extensions) where name.hasSuffix(".appex") {
            let path = Paths.join(extensions, name)
            add(cached(path) { readSettingsPane(path, languages: languages) })
        }
        return (out, cache)
    }

    /// 应用包的修改时间（目录本身和 Info.plist 取较晚的：应用更新时通常整个包被替换）
    nonisolated static func stamp(_ path: String) -> Double {
        func mtime(_ p: String) -> Double {
            var st = stat()
            guard stat(p, &st) == 0 else { return 0 }
            return Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        }
        return max(mtime(path), mtime(Paths.join(path, "Contents/Info.plist")))
    }

    nonisolated static func readApp(_ path: String, system: Bool, languages: Set<String>) -> LaunchableApp? {
        let fileName = Paths.name(path).replacingOccurrences(of: ".app", with: "")
        if let app = AppCatalog.readApp(path: path, isSystem: system) {
            let info = NSDictionary(contentsOfFile: Paths.join(path, "Contents/Info.plist")) as? [String: Any] ?? [:]
            let names = [app.name, fileName, app.bundleName] + localizedNames(Paths.join(path, "Contents/Resources"), info: info, languages: languages)
            let unique = AppNames.unique(names)
            return LaunchableApp(path: path, bundleID: app.bundleID, name: app.name,
                                 keys: SearchMatcher.indexedKeys(for: unique),
                                 isSystem: system || path.hasPrefix("/System/"),
                                 isProtected: ProtectedSoftware.matches(app.bundleID) || unique.contains(where: ProtectedSoftware.matches))
        }
        if let w = readWrappediOSApp(path, languages: languages) {
            let unique = AppNames.unique([w.name, fileName] + w.names)
            return LaunchableApp(path: path, bundleID: w.bundleID, name: w.name, keys: SearchMatcher.indexedKeys(for: unique),
                                 isSystem: false, isWrappediOS: true,
                                 isProtected: ProtectedSoftware.matches(w.bundleID) || unique.contains(where: ProtectedSoftware.matches))
        }
        return nil
    }

    /// 没有像样名字的面板（CFBundleName 是“PowerPreferences”这种）补几个名字
    nonisolated static let paneNames: [String: [String]] = [
        "com.apple.Battery-Settings.extension": ["电池", "Battery", "节能", "Energy Saver"],  // l10n:keep 搜索用的名字
    ]

    nonisolated static func readSettingsPane(_ path: String, languages: Set<String>) -> LaunchableApp? {
        guard let info = NSDictionary(contentsOfFile: Paths.join(path, "Contents/Info.plist")) as? [String: Any],
              (info["EXAppExtensionAttributes"] as? [String: Any])?["EXExtensionPointIdentifier"] as? String == AppNames.settingsExtensionPoint
        else { return nil }
        let loctable = NSDictionary(contentsOfFile: Paths.join(path, "Contents/Resources/InfoPlist.loctable")) as? [String: Any]
        let bid = info["CFBundleIdentifier"] as? String ?? ""
        guard let pane = AppNames.settingsPane(info: info, loctable: loctable, languages: languages, extraNames: paneNames[bid] ?? []),
              let url = AppNames.settingsURL(bundleID: pane.bundleID) else { return nil }
        // 标题用界面语言的名字
        let lang = L10n.isEnglish ? "en" : "zh"
        let preferred = loctable.map { AppNames.loctableNames($0, languages: [lang]) } ?? []
        let english = lang == "en" ? pane.names.first(where: { $0.allSatisfy(\.isASCII) }) : nil
        let title = preferred.first(where: { !AppNames.looksLikeIdentifier($0) }) ?? english ?? pane.names[0]
        return LaunchableApp(path: path, bundleID: pane.bundleID, name: title,
                             keys: SearchMatcher.indexedKeys(for: AppNames.unique([title] + pane.names)),
                             isSystem: true, settingsURL: url)
    }

    /// App Store 装的 iPhone / iPad 应用（Apple 芯片）：外层的 xxx.app 里没有 Contents，
    /// 真正的应用包在 WrappedBundle（→ Wrapper/yyy.app）里，例如 rednote.app → discover.app（显示名“小红书”）
    nonisolated static func readWrappediOSApp(_ path: String, languages: Set<String>) -> (bundleID: String, name: String, names: [String])? {
        let inner = Paths.join(path, "WrappedBundle")
        guard let info = NSDictionary(contentsOfFile: Paths.join(inner, "Info.plist")) as? [String: Any],
              let bid = info["CFBundleIdentifier"] as? String, !bid.isEmpty else { return nil }
        var display = FileManager.default.displayName(atPath: path)
        if display.hasSuffix(".app") { display = String(display.dropLast(4)) }
        let names = ["CFBundleDisplayName", "CFBundleName"].compactMap { info[$0] as? String } + localizedNames(inner, info: info, languages: languages)
        return (bid, display, names)
    }

    /// 应用在各语言下的名字，这样中文系统里也能用英文名搜到，反过来也一样：
    /// xx.lproj/InfoPlist.strings、系统应用的 InfoPlist.loctable，以及 CFBundleAlternateNames（“系统偏好设置”“iCal”这类旧名字）
    nonisolated static func localizedNames(_ resources: String, info: [String: Any], languages: Set<String>) -> [String] {
        let alternates = AppNames.alternateNames(info)
        var out = alternates.names
        for lang in ["en", "English", "Base", "zh-Hans", "zh_CN", "zh-Hant"] {
            let file = Paths.join(resources, "\(lang).lproj/InfoPlist.strings")
            guard let d = NSDictionary(contentsOfFile: file) as? [String: Any] else { continue }
            out += AppNames.names(inStrings: d, alternateKeys: alternates.keys)
        }
        if let table = NSDictionary(contentsOfFile: Paths.join(resources, "InfoPlist.loctable")) as? [String: Any] {
            out += AppNames.loctableNames(table, languages: languages, alternateKeys: alternates.keys)
        }
        return out
    }
}

// MARK: - 文件搜索（Spotlight 索引）

@MainActor
final class FileSearch {
    private var query: NSMetadataQuery?
    private var observers: [NSObjectProtocol] = []
    private var pending: DispatchWorkItem?
    private(set) var isSearching = false
    private(set) var results: [String] = []
    /// 当前结果对应的“关键词 + 数量上限”（同样的搜索不重复执行）
    private var key = ""
    var onUpdate: (() -> Void)?
    /// Spotlight 收到这么多条就停下（不等它把整个主目录找完），从里面挑最近用过的
    static let gatherCap = 240

    /// 输入停顿 0.18 秒后才真正搜索；太短不搜（含汉字至少 2 个字，否则至少 3 个字符，见 FileSearchRule）。
    /// 调用方接着就会读 results，所以这里不回调 onUpdate（之前同步回调会让整个列表重算两遍）
    func search(_ text: String, limit: Int) {
        let t = text.trimmingCharacters(in: .whitespaces)
        let newKey = "\(limit)|\(t)"
        guard newKey != key else { return }
        cancel()
        key = newKey
        results = []
        guard FileSearchRule.shouldSearch(t) else { return }
        isSearching = true
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.start(t, limit: limit) }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    func cancel() {
        pending?.cancel()
        pending = nil
        stopQuery()
        isSearching = false
        key = ""
    }

    private func stopQuery() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        query?.stop()
        query = nil
    }

    private func start(_ text: String, limit: Int) {
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryUserHomeScope]
        q.predicate = NSPredicate(format: "(%K CONTAINS[cd] %@) && (%K != %@)",
                                  NSMetadataItemFSNameKey, text,
                                  NSMetadataItemContentTypeKey, "com.apple.application-bundle")
        q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)]
        // 边找边出结果
        q.notificationBatchingInterval = 0.1
        let queryID = ObjectIdentifier(q)
        for name in [Notification.Name.NSMetadataQueryGatheringProgress, .NSMetadataQueryDidFinishGathering] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: q, queue: .main) { [weak self] note in
                let finished = note.name == .NSMetadataQueryDidFinishGathering
                MainActor.assumeIsolated { self?.collect(queryID, limit: limit, finished: finished) }
            })
        }
        query = q
        if !q.start() {
            stopQuery()
            isSearching = false
            onUpdate?()
        }
    }

    private func collect(_ queryID: ObjectIdentifier, limit: Int, finished: Bool) {
        guard let q = query, ObjectIdentifier(q) == queryID else { return }
        q.disableUpdates()
        let count = q.resultCount
        var paths: [String] = []
        for i in 0..<count {
            guard let item = q.result(at: i) as? NSMetadataItem,
                  let p = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            // 跳过资源库、隐藏目录里的东西
            if p.contains("/Library/") || p.contains("/.") { continue }
            paths.append(p)
            if paths.count >= limit { break }
        }
        let done = finished || count >= Self.gatherCap
        if done {
            stopQuery()
            isSearching = false
        } else {
            q.enableUpdates()
        }
        if paths != results || done {
            results = paths
            onUpdate?()
        }
    }
}

// MARK: - 系统命令

@MainActor
enum SystemCommands {
    static func lockScreen() {
        // 和菜单栏“锁定屏幕”相同的系统接口；拿不到时退回到“关闭显示器”（设置了立即要求密码时等同锁屏）
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            typealias Fn = @convention(c) () -> Int32
            _ = unsafeBitCast(sym, to: Fn.self)()
            return
        }
        _ = Shell.run("/usr/bin/pmset", ["displaysleepnow"])
    }

    static func sleep() { background { _ = Shell.run("/usr/bin/pmset", ["sleepnow"]) } }
    static func displaySleep() { background { _ = Shell.run("/usr/bin/pmset", ["displaysleepnow"]) } }

    /// 通过“系统事件”执行（第一次会请求“自动化”权限）
    static func systemEvents(_ command: String, done: (@MainActor (Bool, String) -> Void)? = nil) {
        background {
            let r = Shell.run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to \(command)"], timeout: 30)
            let ok = r.status == 0
            let msg = r.stderr
            DispatchQueue.main.async { MainActor.assumeIsolated { done?(ok, msg) } }
        }
    }

    static var isDarkMode: Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle")?.lowercased() == "dark"
    }

    static var showsHiddenFiles: Bool {
        (CFPreferencesCopyAppValue("AppleShowAllFiles" as CFString, "com.apple.finder" as CFString) as? Bool) ?? false
    }

    static func setShowsHiddenFiles(_ on: Bool) {
        background {
            _ = Shell.run("/usr/bin/defaults", ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", on ? "true" : "false"])
            _ = Shell.run("/usr/bin/killall", ["Finder"])   // 访达会自动重新打开
        }
    }

    /// 废纸篓里的顶层项目数（没有完全磁盘访问权限时读不到，返回 nil）。
    /// 这是文件系统查询，哪个线程都能调；启动器只在后台线程调（见 LauncherSystemState）
    nonisolated static var trashCount: Int? {
        (try? FileManager.default.contentsOfDirectory(atPath: Paths.join(Paths.home, ".Trash")))?
            .filter { $0 != ".DS_Store" }.count
    }

    /// 可推出的磁盘：/Volumes 下的外接盘、磁盘映像、网络卷。
    /// 要问每个卷的属性，网络卷没响应时会一直卡着，所以只能在后台线程调
    nonisolated static func ejectableVolumes() -> [URL] {
        let keys: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey,
                                      .volumeIsLocalKey, .volumeIsRootFileSystemKey]
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return vols.filter { url in
            guard url.path.hasPrefix("/Volumes/"), let r = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            if r.volumeIsRootFileSystem == true { return false }
            return r.volumeIsEjectable == true || r.volumeIsRemovable == true || r.volumeIsInternal == false || r.volumeIsLocal == false
        }
    }

    static func eject(_ volumes: [URL], done: @escaping @MainActor (Int, [String]) -> Void) {
        background {
            var ok = 0
            var failed: [String] = []
            for v in volumes {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: v); ok += 1 } catch { failed.append(v.lastPathComponent) }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(ok, failed) } }
        }
    }

    /// 重新列一遍可推出的磁盘，全部推出；列和推出都在后台线程。found 是这一刻列到的个数（0：没有可推出的磁盘）
    static func ejectAllVolumes(done: @escaping @MainActor (_ found: Int, _ ejected: Int, _ failed: [String]) -> Void) {
        background {
            let volumes = ejectableVolumes()
            var ok = 0
            var failed: [String] = []
            for v in volumes {
                do { try NSWorkspace.shared.unmountAndEjectDevice(at: v); ok += 1 } catch { failed.append(v.lastPathComponent) }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(volumes.count, ok, failed) } }
        }
    }

    private static func background(_ work: @escaping @Sendable () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
    }
}

// MARK: - 屏幕下方的提示（启动器关闭后显示结果）

@MainActor
enum LauncherHUD {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(_ text: String, symbol: String = "checkmark.circle.fill", appearance: ColorScheme? = .dark) {
        let host = NSHostingView(rootView:
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Theme.accent)
                Text(text).font(.uiBody).foregroundStyle(Theme.ink).lineLimit(2)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .glassCapsule()
            .padding(10)
            .momentsAppearance(appearance))
        let size = host.fittingSize
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            panel = p
            return p
        }()
        p.contentView = host
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? .zero
        p.setFrame(NSRect(x: vf.midX - size.width / 2, y: vf.minY + 90, width: size.width, height: size.height), display: true)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; p.animator().alphaValue = 1 }
        hideWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }) {
                    MainActor.assumeIsolated { if p.alphaValue == 0 { p.orderOut(nil) } }
                }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}
