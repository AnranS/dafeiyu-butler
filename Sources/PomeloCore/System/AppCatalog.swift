import AppKit
import Foundation

public struct InstalledApp: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let bundleID: String
    /// 本地化显示名（如“飞书”）
    public let name: String
    /// CFBundleName
    public let bundleName: String
    public let executable: String?
    public let version: String?
    /// 系统自带、不可卸载（位于 /System 或签名卷）
    public let isSystem: Bool
    public let isAppStore: Bool
}

/// 已安装应用索引：用于把缓存目录名解析成应用名、查找卸载残留等。
public final class AppCatalog: @unchecked Sendable {
    public let apps: [InstalledApp]
    private var byBundleID: [String: InstalledApp] = [:]
    private var byName: [String: InstalledApp] = [:]

    public init(apps: [InstalledApp]) {
        self.apps = apps
        for a in apps {
            let key = a.bundleID.lowercased()
            // /Applications 中的优先于系统目录
            if byBundleID[key] == nil || byBundleID[key]!.isSystem { byBundleID[key] = a }
            for n in [a.name, a.bundleName, Paths.name(a.path).replacingOccurrences(of: ".app", with: "")] {
                let nk = AppCatalog.normalize(n)
                if nk.count >= 2 && byName[nk] == nil { byName[nk] = a }
            }
        }
    }

    public static let searchRoots: [(String, Int, Bool)] = [
        ("/Applications", 3, false),
        (Paths.join(Paths.home, "Applications"), 3, false),
        ("/System/Applications", 2, true),
        ("/System/Library/CoreServices", 1, true),
    ]

    public static func load() -> AppCatalog {
        var found: [InstalledApp] = []
        var seen = Set<String>()
        for (root, depth, system) in searchRoots {
            collect(dir: root, depth: depth, system: system, into: &found, seen: &seen)
        }
        return AppCatalog(apps: found)
    }

    private static func collect(dir: String, depth: Int, system: Bool,
                                into found: inout [InstalledApp], seen: inout Set<String>) {
        guard depth > 0 else { return }
        for name in Paths.children(dir) {
            let p = Paths.join(dir, name)
            if name.hasSuffix(".app") {
                let real = Paths.realpath(p) ?? p
                if seen.contains(real) { continue }
                seen.insert(real)
                // /Applications/Safari.app 之类指向系统卷的链接视为系统应用
                let isSystem = system || real.hasPrefix("/System/")
                if let app = readApp(path: p, isSystem: isSystem) { found.append(app) }
            } else if Paths.isDirectory(p) && !name.hasPrefix(".") {
                collect(dir: p, depth: depth - 1, system: system, into: &found, seen: &seen)
            }
        }
    }

    public static func readApp(path: String, isSystem: Bool = false) -> InstalledApp? {
        let plistPath = Paths.join(path, "Contents/Info.plist")
        guard let info = NSDictionary(contentsOfFile: plistPath) as? [String: Any],
              let bid = info["CFBundleIdentifier"] as? String, !bid.isEmpty else { return nil }
        let bundleName = (info["CFBundleName"] as? String) ?? Paths.name(path).replacingOccurrences(of: ".app", with: "")
        var display = FileManager.default.displayName(atPath: path)
        if display.hasSuffix(".app") { display = String(display.dropLast(4)) }
        let masReceipt = Paths.exists(Paths.join(path, "Contents/_MASReceipt/receipt"))
        return InstalledApp(
            path: path, bundleID: bid, name: display, bundleName: bundleName,
            executable: info["CFBundleExecutable"] as? String,
            version: (info["CFBundleShortVersionString"] as? String) ?? (info["CFBundleVersion"] as? String),
            isSystem: isSystem, isAppStore: masReceipt)
    }

    public func app(bundleID: String) -> InstalledApp? { byBundleID[bundleID.lowercased()] }

    public func app(named name: String) -> InstalledApp? {
        let k = AppCatalog.normalize(name)
        guard k.count >= 2 else { return nil }
        return byName[k]
    }

    /// bundle id 是否属于某个已安装应用（含其扩展 / 辅助程序，如 com.foo.app.helper）。
    public func owner(ofBundleID bid: String) -> InstalledApp? {
        let lower = bid.lowercased()
        if let a = byBundleID[lower] { return a }
        var parts = lower.split(separator: ".")
        while parts.count > 2 {
            parts.removeLast()
            if let a = byBundleID[parts.joined(separator: ".")] { return a }
        }
        return nil
    }

    /// LaunchServices 是否还知道这个 bundle id 的应用（应用可能在其他位置）。
    public static func launchServicesKnows(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    public func displayName(forBundleID bid: String) -> String? { owner(ofBundleID: bid)?.name }

    /// 同一开发商（bundle id 前两段相同）是否还有已安装应用。
    public func hasVendorApp(forBundleID bid: String, excluding: String? = nil) -> Bool {
        let parts = bid.lowercased().split(separator: ".")
        guard parts.count >= 2 else { return false }
        let vendor = parts[0...1].joined(separator: ".") + "."
        return apps.contains { $0.bundleID.lowercased().hasPrefix(vendor) && $0.bundleID != excluding }
    }

    public static func normalize(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }
}
