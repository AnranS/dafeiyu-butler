import AppKit
import PomeloCore
import SwiftUI

// MARK: - 应用索引

/// 可启动的应用（/Applications、~/Applications、系统应用、访达）
struct LaunchableApp: Sendable {
    let path: String
    let bundleID: String
    let name: String
    let keys: [String]
    let isSystem: Bool
    /// App Store 装的 iPhone / iPad 应用（Pomelo 的卸载列表里没有它们）
    var isWrappediOS = false
}

@MainActor
final class AppIndex {
    private(set) var apps: [LaunchableApp] = []
    private var builtAt = Date.distantPast
    private var building = false
    var onUpdate: (() -> Void)?

    /// 超过一分钟没刷新就在后台重建（新装 / 删除的应用能及时出现）
    func refreshIfNeeded() {
        guard !building, Date().timeIntervalSince(builtAt) > 60 else { return }
        building = true
        Task.detached(priority: .userInitiated) {
            let list = AppIndex.build()
            await MainActor.run {
                self.apps = list
                self.builtAt = Date()
                self.building = false
                self.onUpdate?()
            }
        }
    }

    nonisolated static func build() -> [LaunchableApp] {
        let roots: [(String, Int, Bool)] = [
            ("/Applications", 3, false),
            (Paths.join(Paths.home, "Applications"), 3, false),
            ("/System/Applications", 2, true),
            ("/System/Library/CoreServices/Applications", 1, true),
        ]
        var paths: [(String, Bool)] = [("/System/Library/CoreServices/Finder.app", true)]
        func collect(_ dir: String, _ depth: Int, _ system: Bool) {
            guard depth > 0 else { return }
            for name in Paths.children(dir) where !name.hasPrefix(".") {
                let p = Paths.join(dir, name)
                if name.hasSuffix(".app") { paths.append((p, system)) }
                else if Paths.isDirectory(p) && !Paths.isSymlink(p) { collect(p, depth - 1, system) }
            }
        }
        for (root, depth, system) in roots { collect(root, depth, system) }

        var seen = Set<String>()
        var out: [LaunchableApp] = []
        for (path, system) in paths {
            let fileName = Paths.name(path).replacingOccurrences(of: ".app", with: "")
            if let app = AppCatalog.readApp(path: path, isSystem: system) {
                let key = app.bundleID.lowercased()
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                let names = [app.name, fileName, app.bundleName] + localizedNames(Paths.join(path, "Contents/Resources"))
                out.append(LaunchableApp(path: path, bundleID: app.bundleID, name: app.name,
                                         keys: SearchMatcher.keys(for: unique(names)),
                                         isSystem: system || path.hasPrefix("/System/")))
            } else if let w = readWrappediOSApp(path) {
                let key = w.bundleID.lowercased()
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                out.append(LaunchableApp(path: path, bundleID: w.bundleID, name: w.name,
                                         keys: SearchMatcher.keys(for: unique([w.name, fileName] + w.names)),
                                         isSystem: false, isWrappediOS: true))
            }
        }
        return out
    }

    /// App Store 装的 iPhone / iPad 应用（Apple 芯片）：外层的 xxx.app 里没有 Contents，
    /// 真正的应用包在 WrappedBundle（→ Wrapper/yyy.app）里，例如 rednote.app → discover.app（显示名“小红书”）
    nonisolated static func readWrappediOSApp(_ path: String) -> (bundleID: String, name: String, names: [String])? {
        let inner = Paths.join(path, "WrappedBundle")
        guard let info = NSDictionary(contentsOfFile: Paths.join(inner, "Info.plist")) as? [String: Any],
              let bid = info["CFBundleIdentifier"] as? String, !bid.isEmpty else { return nil }
        var display = FileManager.default.displayName(atPath: path)
        if display.hasSuffix(".app") { display = String(display.dropLast(4)) }
        let names = ["CFBundleDisplayName", "CFBundleName"].compactMap { info[$0] as? String } + localizedNames(inner)
        return (bid, display, names)
    }

    /// 应用在各语言下的名字（InfoPlist.strings），这样中文系统里也能用英文名搜到，反过来也一样
    nonisolated static func localizedNames(_ resources: String) -> [String] {
        var out: [String] = []
        for lang in ["en", "English", "Base", "zh-Hans", "zh_CN", "zh-Hant"] {
            let file = Paths.join(resources, "\(lang).lproj/InfoPlist.strings")
            guard let d = NSDictionary(contentsOfFile: file) else { continue }
            for k in ["CFBundleDisplayName", "CFBundleName"] {
                if let v = d[k] as? String, !v.isEmpty { out.append(v) }
            }
        }
        return out
    }

    nonisolated private static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

// MARK: - 文件搜索（Spotlight 索引）

@MainActor
final class FileSearch {
    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var pending: DispatchWorkItem?
    private(set) var isSearching = false
    private(set) var results: [String] = []
    /// 当前结果对应的“关键词 + 数量上限”（同样的搜索不重复执行）
    private var key = ""
    var onUpdate: (() -> Void)?

    /// 输入停顿 0.18 秒后才真正搜索；少于 2 个字符不搜
    func search(_ text: String, limit: Int) {
        let t = text.trimmingCharacters(in: .whitespaces)
        let newKey = "\(limit)|\(t)"
        guard newKey != key else { return }
        cancel()
        key = newKey
        results = []
        guard t.count >= 2 else { onUpdate?(); return }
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
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        query?.stop()
        query = nil
        isSearching = false
        key = ""
    }

    private func start(_ text: String, limit: Int) {
        let q = NSMetadataQuery()
        q.searchScopes = [NSMetadataQueryUserHomeScope]
        q.predicate = NSPredicate(format: "(%K CONTAINS[cd] %@) && (%K != %@)",
                                  NSMetadataItemFSNameKey, text,
                                  NSMetadataItemContentTypeKey, "com.apple.application-bundle")
        q.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)]
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: q,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(q, limit: limit) }
        }
        query = q
        if !q.start() { isSearching = false; onUpdate?() }
    }

    private func finish(_ q: NSMetadataQuery, limit: Int) {
        guard q === query else { return }
        q.disableUpdates()
        var paths: [String] = []
        let count = min(q.resultCount, limit * 3)
        for i in 0..<count {
            guard let item = q.result(at: i) as? NSMetadataItem,
                  let p = item.value(forAttribute: NSMetadataItemPathKey) as? String else { continue }
            // 跳过资源库、隐藏目录里的东西
            if p.contains("/Library/") || p.contains("/.") { continue }
            paths.append(p)
            if paths.count >= limit { break }
        }
        q.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        query = nil
        results = paths
        isSearching = false
        onUpdate?()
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

    /// 废纸篓里的顶层项目数（没有完全磁盘访问权限时读不到，返回 nil）
    static var trashCount: Int? {
        (try? FileManager.default.contentsOfDirectory(atPath: Paths.join(Paths.home, ".Trash")))?
            .filter { $0 != ".DS_Store" }.count
    }

    /// 可推出的磁盘：/Volumes 下的外接盘、磁盘映像、网络卷
    static func ejectableVolumes() -> [URL] {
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
