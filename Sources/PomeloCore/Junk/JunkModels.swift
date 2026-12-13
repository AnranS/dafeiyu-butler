import Foundation

/// 安全等级决定默认是否勾选、确认框里是否需要特别提示。
public enum Safety: Int, Codable, Sendable, Comparable, Hashable {
    /// 可再生的缓存 / 日志：默认勾选
    case safe = 0
    /// 可再生但代价较大（需重新下载 / 重新编译 / 可能丢失离线数据）：默认不勾选
    case caution = 1
    /// 个人数据（聊天文件、备份、安装包、归档）：默认不勾选，默认移到废纸篓
    case risky = 2

    public static func < (a: Safety, b: Safety) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .safe: return L("可安全清理")
        case .caution: return L("谨慎")
        case .risky: return L("个人数据")
        }
    }
}

public enum JunkCategory: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case appCache, browser, chat, developer, logs, temporary, installers, trash, mail, iosBackups, snapshots

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appCache: return L("应用缓存")
        case .browser: return L("浏览器缓存")
        case .chat: return L("聊天与办公软件")
        case .developer: return L("开发工具")
        case .logs: return L("日志与崩溃报告")
        case .temporary: return L("临时文件")
        case .installers: return L("安装包与固件")
        case .trash: return L("废纸篓")
        case .mail: return L("邮件附件")
        case .iosBackups: return L("iOS 设备备份")
        case .snapshots: return L("Time Machine 本地快照")
        }
    }

    public var symbol: String {
        switch self {
        case .appCache: return "square.stack.3d.up"
        case .browser: return "globe"
        case .chat: return "bubble.left.and.bubble.right"
        case .developer: return "hammer"
        case .logs: return "doc.text.magnifyingglass"
        case .temporary: return "clock.arrow.circlepath"
        case .installers: return "shippingbox"
        case .trash: return "trash"
        case .mail: return "paperclip"
        case .iosBackups: return "iphone"
        case .snapshots: return "clock.badge.checkmark"
        }
    }

    public var summary: String {
        switch self {
        case .appCache: return L("应用运行时生成的缓存，删除后会自动重新生成")
        case .browser: return L("网页缓存、Service Worker 缓存等；网站数据默认不勾选")
        case .chat: return L("飞书、微信、QQ 等的缓存与日志；聊天图片视频文件默认不勾选")
        case .developer: return L("Xcode、模拟器、包管理器、构建缓存等")
        case .logs: return L("应用与系统日志、崩溃报告")
        case .temporary: return L("超过 3 天的临时文件、未完成的下载")
        case .installers: return L("下载过的 dmg / pkg 安装包、iOS 固件")
        case .trash: return L("废纸篓中的文件仍然占用磁盘空间")
        case .mail: return L("邮件 App 下载的附件")
        case .iosBackups: return L("iPhone / iPad 的本地备份")
        case .snapshots: return L("本地快照会占用“可清除”空间，删除后立即释放")
        }
    }

    /// 结果列表中的展示顺序
    public var order: Int { JunkCategory.allCases.firstIndex(of: self) ?? 0 }
}

public enum IconHint: Hashable, Sendable, Codable {
    case app(String)       // bundle id
    case file(String)      // 文件路径（用访达图标）
    case symbol(String)    // SF Symbol
}

public struct JunkTarget: Hashable, Sendable {
    public var target: CleanTarget
    public var size: Int64 = 0
    public var files: Int = 0
    public init(target: CleanTarget, size: Int64 = 0, files: Int = 0) {
        self.target = target
        self.size = size
        self.files = files
    }
}

public struct JunkItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var category: JunkCategory
    public var title: String
    public var detail: String
    public var icon: IconHint
    public var targets: [JunkTarget]
    public var commands: [CommandSpec]
    public var size: Int64
    public var fileCount: Int
    /// 大小只是估计（例如来自 simctl / brew 的输出）或无法得知
    public var sizeKnown: Bool
    public var safety: Safety
    public var selectedByDefault: Bool
    public var note: String?
    /// 相关应用：清理前若正在运行需要提示退出
    public var bundleIDs: [String]
    /// 个人数据：默认移到废纸篓而不是直接删除
    public var preferTrash: Bool
    /// 小于该大小时不显示（用于 Apple 自带缓存等“不大就不打扰”的条目）
    public var minimumSizeToShow: Int64
    /// 同一 groupKey 的候选会被合并为一个条目
    public var groupKey: String

    public init(id: String, category: JunkCategory, title: String, detail: String = "",
                icon: IconHint, targets: [CleanTarget] = [], commands: [CommandSpec] = [],
                commandSize: Int64? = nil, safety: Safety, selectedByDefault: Bool? = nil,
                note: String? = nil, bundleIDs: [String] = [], preferTrash: Bool? = nil,
                minimumSizeToShow: Int64 = 0, groupKey: String? = nil) {
        self.id = id
        self.category = category
        self.title = title
        self.detail = detail
        self.icon = icon
        self.targets = targets.map { JunkTarget(target: $0) }
        self.commands = commands
        self.size = 0
        self.commandSizeEstimate = commandSize ?? 0
        self.fileCount = 0
        self.sizeKnown = commands.isEmpty || commandSize != nil
        self.safety = safety
        self.selectedByDefault = selectedByDefault ?? (safety == .safe)
        self.note = note
        self.bundleIDs = bundleIDs
        self.preferTrash = preferTrash ?? (safety == .risky)
        self.minimumSizeToShow = minimumSizeToShow
        self.groupKey = groupKey ?? id
    }

    public var commandSizeEstimate: Int64 = 0
}

/// 扫描结果按类别汇总。
public struct JunkCategoryResult: Identifiable, Hashable, Sendable {
    public var id: JunkCategory { category }
    public var category: JunkCategory
    public var items: [JunkItem]
    public var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
    public init(category: JunkCategory, items: [JunkItem]) {
        self.category = category
        self.items = items
    }
}
