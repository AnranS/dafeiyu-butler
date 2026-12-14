import Foundation

/// 定时自动清理的规则（默认关闭，用户在设置里打开才会跑）。
/// 只清默认勾选的“安全”条目：可再生的缓存、日志、临时文件。
/// 不清废纸篓、个人数据、安装包、邮件附件、设备备份和快照；不跑命令、不要管理员密码；
/// 相关应用正在运行时跳过它的缓存。
public enum AutoClean {
    public enum Interval: String, CaseIterable, Sendable {
        case daily, weekly

        public var seconds: TimeInterval { self == .daily ? 86_400 : 7 * 86_400 }

        public var title: String { self == .daily ? L("每天") : L("每周") }
    }

    /// 这些类别从不自动清理（就算条目本身标成了安全）
    public static let excludedCategories: Set<JunkCategory> = [.trash, .mail, .iosBackups, .installers, .snapshots]

    /// 从扫描结果里挑出可以自动清理的条目
    /// - Parameters:
    ///   - running: 正在运行的应用的 bundle id
    ///   - own: 大肥鱼管家自己的 bundle id（自己的缓存不算“正在运行的应用”）
    public static func eligible(_ items: [JunkItem], running: Set<String>, own: String) -> [JunkItem] {
        items.filter { item in
            item.safety == .safe && item.selectedByDefault && !item.preferTrash
                && !excludedCategories.contains(item.category)
                && item.commands.isEmpty
                && !item.targets.contains { $0.target.needsAdmin }
                && !item.bundleIDs.contains { $0 != own && running.contains($0) }
        }
    }

    /// 到时间了吗。从没跑过（刚打开这个开关）也算到时间；留 10 分钟余量，免得每小时检查一次时错过一整轮
    public static func isDue(last: Date?, interval: Interval, now: Date = Date()) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= interval.seconds - 600
    }
}
