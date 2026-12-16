import Foundation

// 桌面小组件的数据：App 定时写到 ~/Library/Application Support/Dafeiyu/Widgets/snapshot.json，
// 小组件（沙盒里的 App 扩展）通过只读的临时例外权限读它。磁盘、内存小组件自己也能算，读不到快照时照样显示。

public struct WidgetSnapshot: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version = WidgetSnapshot.currentVersion
    /// App 的界面语言：zh-Hans / en（小组件跟随 App，而不是系统）
    public var lang: String
    public var updatedAt: Date
    public var system: SystemInfo?
    public var ai: AIInfo?
    /// 开发：正在监听的端口、有未提交改动的项目（只有桌面上放了“开发”小组件时才有）
    public var dev: DevInfo?

    public init(lang: String, updatedAt: Date, system: SystemInfo? = nil, ai: AIInfo? = nil, dev: DevInfo? = nil) {
        self.lang = lang
        self.updatedAt = updatedAt
        self.system = system
        self.ai = ai
        self.dev = dev
    }

    public struct DevInfo: Codable, Sendable, Equatable {
        public struct Port: Codable, Sendable, Equatable, Identifiable {
            public var port: Int
            public var process: String
            /// 工作目录的文件夹名（看得出是哪个项目）
            public var project: String?
            public var id: Int { port }

            public init(port: Int, process: String, project: String? = nil) {
                self.port = port
                self.process = process
                self.project = project
            }
        }

        public struct Repo: Codable, Sendable, Equatable, Identifiable {
            public var name: String
            /// 改动 + 未跟踪的文件数
            public var changed: Int
            /// 还没推送的提交
            public var ahead: Int
            public var id: String { name }

            public init(name: String, changed: Int, ahead: Int = 0) {
                self.name = name
                self.changed = changed
                self.ahead = ahead
            }
        }

        public var ports: [Port]
        public var portCount: Int
        public var dirtyRepos: [Repo]
        public var dirtyCount: Int
        /// 一共有几个项目（git 仓库）
        public var repoCount: Int
        public var updatedAt: Date

        public init(ports: [Port], portCount: Int, dirtyRepos: [Repo], dirtyCount: Int, repoCount: Int, updatedAt: Date) {
            self.ports = ports
            self.portCount = portCount
            self.dirtyRepos = dirtyRepos
            self.dirtyCount = dirtyCount
            self.repoCount = repoCount
            self.updatedAt = updatedAt
        }
    }

    public struct SystemInfo: Codable, Sendable, Equatable {
        public var volumeName: String
        public var diskFree: Int64
        public var diskTotal: Int64
        public var memoryUsed: Int64
        public var memoryTotal: Int64
        /// 0…1
        public var cpu: Double?
        /// 上次智能清理扫描出的可清理大小
        public var cleanable: Int64?
        /// 累计清理
        public var cleanedTotal: Int64?

        public init(volumeName: String, diskFree: Int64, diskTotal: Int64, memoryUsed: Int64, memoryTotal: Int64,
                    cpu: Double? = nil, cleanable: Int64? = nil, cleanedTotal: Int64? = nil) {
            self.volumeName = volumeName
            self.diskFree = diskFree
            self.diskTotal = diskTotal
            self.memoryUsed = memoryUsed
            self.memoryTotal = memoryTotal
            self.cpu = cpu
            self.cleanable = cleanable
            self.cleanedTotal = cleanedTotal
        }
    }

    public struct AIInfo: Codable, Sendable, Equatable {
        public var accounts: [Account]
        public var tokensToday: Int64?
        public var tokensTodayClaude: Int64?
        public var tokensTodayCodex: Int64?
        /// Antigravity 今天的用量；没找到过它的记录时是 nil（不显示这一行）
        public var tokensTodayAntigravity: Int64?
        public var tokensWeek: Int64?
        /// 最近 7 天每天的总量（旧的在前，最后一个是今天）
        public var last7Days: [Int64]?
        /// token 统计的时间
        public var tokensAt: Date?

        public init(accounts: [Account], tokensToday: Int64? = nil, tokensTodayClaude: Int64? = nil, tokensTodayCodex: Int64? = nil,
                    tokensTodayAntigravity: Int64? = nil, tokensWeek: Int64? = nil, last7Days: [Int64]? = nil, tokensAt: Date? = nil) {
            self.accounts = accounts
            self.tokensToday = tokensToday
            self.tokensTodayClaude = tokensTodayClaude
            self.tokensTodayCodex = tokensTodayCodex
            self.tokensTodayAntigravity = tokensTodayAntigravity
            self.tokensWeek = tokensWeek
            self.last7Days = last7Days
            self.tokensAt = tokensAt
        }
    }

    public struct Account: Codable, Sendable, Equatable, Identifiable {
        public var id: String
        public var provider: String
        public var name: String
        public var plan: String?
        public var windows: [Window]
        public var sampledAt: Date

        public init(id: String, provider: String, name: String, plan: String?, windows: [Window], sampledAt: Date) {
            self.id = id
            self.provider = provider
            self.name = name
            self.plan = plan
            self.windows = windows
            self.sampledAt = sampledAt
        }

        /// 用得最多的套餐窗口
        public var tightest: Window? {
            let plan = windows.filter { $0.model == nil }
            return (plan.isEmpty ? windows : plan).max { $0.usedPercent < $1.usedPercent }
        }
    }

    public struct Window: Codable, Sendable, Equatable, Identifiable {
        public var minutes: Int
        public var usedPercent: Double
        public var resetsAt: Date?
        public var model: String?

        public init(minutes: Int, usedPercent: Double, resetsAt: Date?, model: String? = nil) {
            self.minutes = minutes
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
            self.model = model
        }

        public var id: String { "\(minutes):\(model ?? "")" }
        public var remainingPercent: Double { max(0, 100 - usedPercent) }
    }
}

/// 读写快照文件
public enum WidgetSnapshotStore {
    /// 真正的主目录（沙盒里的 NSHomeDirectory() 是容器目录，所以用 getpwuid）
    public static var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }

    /// 快照所在目录（小组件扩展的权限文件里写的就是它：~/Library/Application Support/Dafeiyu/Widgets/）
    public static var directory: String { realHome + "/Library/Application Support/Dafeiyu/Widgets" }
    public static var path: String { directory + "/snapshot.json" }

    public static func read(from path: String = path) -> WidgetSnapshot? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        guard let s = try? dec.decode(WidgetSnapshot.self, from: data), s.version == WidgetSnapshot.currentVersion else { return nil }
        return s
    }

    /// 原子写入；内容没变时不写，返回 false
    @discardableResult
    public static func write(_ snapshot: WidgetSnapshot, to path: String = path) -> Bool {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(snapshot) else { return false }
        if FileManager.default.contents(atPath: path) == data { return false }
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let tmp = path + ".tmp"
        guard FileManager.default.createFile(atPath: tmp, contents: data) else { return false }
        return rename(tmp, path) == 0
    }
}
