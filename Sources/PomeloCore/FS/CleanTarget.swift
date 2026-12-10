import Foundation

/// 一个可删除的目标。规则引擎、卸载器、大文件等模块最终都会落到这里。
public struct CleanTarget: Hashable, Codable, Sendable {
    public enum Mode: String, Codable, Sendable {
        /// 删除路径本身（文件或整个文件夹）
        case item
        /// 只删除文件夹里的内容，保留文件夹本身（缓存目录推荐用这个，应用不会因目录消失而异常）
        case contents
    }

    public var path: String
    public var mode: Mode
    /// 只删除修改时间早于 N 天前的文件（nil 表示全部）
    public var olderThanDays: Int?
    /// 需要跳过的子路径（被更具体的规则认领、或在用户忽略列表中）
    public var excluded: [String]
    /// 需要管理员权限（系统级目录）
    public var needsAdmin: Bool
    /// 允许清除“已锁定”标记（仅用于清空废纸篓）
    public var allowUnlock: Bool

    public init(path: String, mode: Mode = .item, olderThanDays: Int? = nil,
                excluded: [String] = [], needsAdmin: Bool = false, allowUnlock: Bool = false) {
        self.path = path
        self.mode = mode
        self.olderThanDays = olderThanDays
        self.excluded = excluded
        self.needsAdmin = needsAdmin
        self.allowUnlock = allowUnlock
    }

    public var cutoffDate: Date? {
        guard let d = olderThanDays, d > 0 else { return nil }
        return Date().addingTimeInterval(-Double(d) * 86400)
    }
}

/// 需要执行外部命令的清理动作（例如 simctl / brew / docker / tmutil）。
public struct CommandSpec: Hashable, Codable, Sendable {
    public var executable: String
    public var arguments: [String]
    public var needsAdmin: Bool
    public var timeout: TimeInterval

    public init(executable: String, arguments: [String], needsAdmin: Bool = false, timeout: TimeInterval = 600) {
        self.executable = executable
        self.arguments = arguments
        self.needsAdmin = needsAdmin
        self.timeout = timeout
    }

    public var commandLine: [String] { [executable] + arguments }
}
