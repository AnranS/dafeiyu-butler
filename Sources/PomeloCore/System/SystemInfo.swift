import AppKit
import Foundation

public struct DiskInfo: Sendable, Equatable {
    public var total: Int64
    /// 真正空闲的空间
    public var free: Int64
    /// 系统在需要时可以腾出的空间（APFS 可清除空间，含本地快照、iCloud 可卸载文件等）
    public var importantAvailable: Int64
    public var volumeName: String

    public var used: Int64 { max(0, total - free) }
    public var purgeable: Int64 { max(0, importantAvailable - free) }
    public var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    /// - Parameter includePurgeable: 是否计算“可清除空间”。这一项每次要好几毫秒，
    ///   频繁刷新的地方（菜单栏监控）可以传 false，并复用之前的值。
    public static func current(path: String = "/", includePurgeable: Bool = true, previousPurgeable: Int64 = 0) -> DiskInfo {
        let url = URL(fileURLWithPath: path)
        var keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeLocalizedNameKey]
        if includePurgeable { keys.insert(.volumeAvailableCapacityForImportantUsageKey) }
        let v = try? url.resourceValues(forKeys: keys)
        let total = Int64(v?.volumeTotalCapacity ?? 0)
        let free = Int64(v?.volumeAvailableCapacity ?? 0)
        let important = includePurgeable ? (v?.volumeAvailableCapacityForImportantUsage ?? Int64(free)) : free + previousPurgeable
        return DiskInfo(total: total, free: free, importantAvailable: max(important, free),
                        volumeName: v?.volumeLocalizedName ?? "Macintosh HD")
    }
}

public enum Permissions {
    /// 检测“完全磁盘访问权限”：尝试读取几个受 TCC 保护的位置，任何一个能读就说明已授权。
    /// （新系统里 TCC.db 本身对第三方 App 不可读，所以不能只靠它判断。）
    public static func hasFullDiskAccess() -> Bool {
        let probes = [
            Paths.lib("Mail"), Paths.lib("Safari"), Paths.lib("Messages"),
            Paths.lib("Containers/com.apple.stocks"), Paths.lib("Application Support/com.apple.TCC"),
            Paths.lib("Cookies"),
        ]
        var sawDenied = false
        for p in probes where Paths.exists(p) {
            if let d = opendir(p) {
                closedir(d)
                return true
            }
            if errno == EPERM || errno == EACCES { sawDenied = true }
        }
        return !sawDenied
    }

    /// 打开设置页，同时在访达中选中本应用，方便直接拖进列表
    public static func openFullDiskAccessSettingsAndRevealApp() {
        openFullDiskAccessSettings()
        if Bundle.main.bundleURL.pathExtension == "app" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            }
        }
    }

    public static func openFullDiskAccessSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
        ]
        for s in urls {
            if let u = URL(string: s), NSWorkspace.shared.open(u) { return }
        }
    }
}

/// 正在运行的应用。
public enum RunningApps {
    public static func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
    }

    public static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// 请求退出，等待最多 timeout 秒。返回仍在运行的 bundle id。
    public static func quit(_ bundleIDs: [String], timeout: TimeInterval = 8) -> [String] {
        let apps = bundleIDs.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        for app in apps { app.terminate() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if apps.allSatisfy(hasExited) { return [] }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return Array(Set(apps.filter { !hasExited($0) }.compactMap { $0.bundleIdentifier }))
    }

    /// 这个应用的进程是不是已经没了。isTerminated 只在主线程的运行循环转起来时才更新（主线程正忙、
    /// 或者命令行里根本没有运行循环时会一直是 false），所以再直接问一次内核：进程号已经不存在也算退出了
    private static func hasExited(_ app: NSRunningApplication) -> Bool {
        if app.isTerminated { return true }
        let pid = app.processIdentifier
        guard pid > 0 else { return false }
        return kill(pid, 0) != 0 && errno == ESRCH
    }
}
