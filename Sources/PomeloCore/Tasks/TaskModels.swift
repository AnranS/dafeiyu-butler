import Foundation

// 任务看板：要做的事、截止和提醒、清单、进展记录。
// App、命令行（dafeiyu tasks）和 MCP 服务器（dafeiyu mcp）是三个进程，共用一个 JSON 文件（见 TaskStore）。
// 文件里认不出来的字段、认不出来的任务（更新的版本写的）都原样留着写回去，不会被老版本抹掉。

/// 任务状态：看板上的四列
public enum TaskStatus: String, Codable, CaseIterable, Sendable {
    case todo, doing, blocked, done

    public var title: String {
        switch self {
        case .todo: return L("待办")
        case .doing: return L("进行中")
        case .blocked: return L("卡住")
        case .done: return L("已完成")
        }
    }

    /// 命令行、MCP 里的别名（in_progress、wip、完成……）
    public init?(loose text: String) {
        let k = text.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "_")
        let aliases: [String: TaskStatus] = [
            "todo": .todo, "to_do": .todo, "open": .todo, "backlog": .todo, "待办": .todo,  // l10n:keep 输入别名
            "doing": .doing, "in_progress": .doing, "inprogress": .doing, "wip": .doing, "started": .doing, "active": .doing,
            "进行中": .doing,  // l10n:keep 输入别名
            "blocked": .blocked, "waiting": .blocked, "stuck": .blocked, "卡住": .blocked,  // l10n:keep 输入别名
            "done": .done, "complete": .done, "completed": .done, "finished": .done, "closed": .done,
            "已完成": .done, "完成": .done,  // l10n:keep 输入别名
        ]
        guard let s = aliases[k] else { return nil }
        self = s
    }
}

public enum TaskItemPriority: String, Codable, CaseIterable, Sendable, Comparable {
    case none, low, medium, high

    public var rank: Int {
        switch self {
        case .none: return 0
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        }
    }

    public static func < (a: TaskItemPriority, b: TaskItemPriority) -> Bool { a.rank < b.rank }

    public var title: String {
        switch self {
        case .none: return L("不设")
        case .low: return L("低")
        case .medium: return L("中")
        case .high: return L("高")
        }
    }

    public init?(loose text: String) {
        let k = text.trimmingCharacters(in: .whitespaces).lowercased()
        let aliases: [String: TaskItemPriority] = [
            "none": .none, "no": .none, "0": .none, "无": .none,  // l10n:keep 输入别名
            "low": .low, "1": .low, "p3": .low, "低": .low,  // l10n:keep 输入别名
            "medium": .medium, "med": .medium, "normal": .medium, "2": .medium, "p2": .medium, "中": .medium,  // l10n:keep 输入别名
            "high": .high, "urgent": .high, "3": .high, "p1": .high, "p0": .high, "高": .high,  // l10n:keep 输入别名
        ]
        guard let p = aliases[k] else { return nil }
        self = p
    }
}

/// 谁改的：App 里、AI 工具（MCP）、命令行
public enum TaskSource: String, Codable, CaseIterable, Sendable {
    case app, mcp, cli

    public var title: String {
        switch self {
        case .app: return L("在 App 里")
        case .mcp: return L("AI 工具（MCP）")
        case .cli: return L("命令行")
        }
    }

    /// 接在“由…新建 / 改过”里的短名字
    public var shortTitle: String {
        switch self {
        case .app: return L("在 App 里")
        case .mcp: return L("由 AI 工具")
        case .cli: return L("用命令行")
        }
    }
}

/// 截止：本地日历上的哪一天，可以带几点几分。
/// 只记日期的是“全天”：人出差换了时区，20 号到期还是 20 号到期，不会变成 19 号
public struct TaskDue: Codable, Hashable, Sendable {
    /// yyyy-MM-dd
    public var date: String
    /// HH:mm（24 小时制）；nil = 全天
    public var time: String?

    public init?(date: String, time: String? = nil) {
        guard TaskDue.dayParts(date) != nil, time.map({ TaskDue.timeParts($0) != nil }) ?? true else { return nil }
        self.date = date
        self.time = time
    }

    /// 文件里存成一个字符串："2026-12-20" 或 "2026-12-20T15:00"
    public init?(text: String) {
        let parts = text.split(separator: "T", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return nil }
        self.init(date: first, time: parts.count > 1 ? parts[1] : nil)
    }

    public var text: String { time.map { "\(date)T\($0)" } ?? date }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let due = TaskDue(text: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad due \(s)"))
        }
        self = due
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(text)
    }

    static func dayParts(_ s: String) -> (Int, Int, Int)? {
        let p = s.split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 3, p[0].count == 4, p[1].count == 2, p[2].count == 2,
              let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        // 2 月 30 日这种：用公历算一遍，日期对不上就不认
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: d)),
              cal.component(.day, from: date) == d else { return nil }
        return (y, m, d)
    }

    static func timeParts(_ s: String) -> (Int, Int)? {
        let p = s.split(separator: ":", omittingEmptySubsequences: false)
        guard p.count == 2, p[0].count == 2, p[1].count == 2, let h = Int(p[0]), let m = Int(p[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return (h, m)
    }

    /// 那一天的 0 点（本地日历）
    public func dayStart(_ calendar: Calendar) -> Date? {
        guard let (y, m, d) = Self.dayParts(date) else { return nil }
        return calendar.date(from: DateComponents(year: y, month: m, day: d))
    }

    /// 带时间的是那个时刻，全天的是那天 0 点
    public func start(_ calendar: Calendar) -> Date? {
        guard let day = dayStart(calendar) else { return nil }
        guard let time, let (h, m) = Self.timeParts(time) else { return day }
        return calendar.date(bySettingHour: h, minute: m, second: 0, of: day)
    }

    /// 过了这个时刻就算逾期：带时间的是那个时刻，全天的是第二天 0 点
    public func deadline(_ calendar: Calendar) -> Date? {
        if time != nil { return start(calendar) }
        return dayStart(calendar).flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
    }
}

/// 清单里的一项
public struct TaskChecklistItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var text: String
    public var done: Bool

    public init(id: String, text: String, done: Bool = false) {
        self.id = id
        self.text = text
        self.done = done
    }
}

/// 进展记录的一条：一句话，或者一次状态变化（也可以两样都有，比如“完成：已经发布”）
public struct TaskLogEntry: Codable, Hashable, Sendable {
    public var date: Date
    public var text: String
    public var source: TaskSource
    /// 这一条把状态改成了什么
    public var status: TaskStatus?
    /// 这一条记下的进度（0–100）
    public var progress: Int?

    public init(date: Date, text: String, source: TaskSource, status: TaskStatus? = nil, progress: Int? = nil) {
        self.date = date
        self.text = text
        self.source = source
        self.status = status
        self.progress = progress
    }
}

public struct TaskItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    /// 备注（纯文本 / Markdown）
    public var notes: String
    public var status: TaskStatus
    public var priority: TaskItemPriority
    public var due: TaskDue?
    public var remindAt: Date?
    public var tags: [String]
    /// 所属项目：随便写的名字，或者本机某个仓库的路径
    public var project: String?
    public var checklist: [TaskChecklistItem]
    /// 手动填的进度（0–100），只在没有清单时用
    public var progress: Int?
    public var log: [TaskLogEntry]
    public var createdAt: Date
    public var updatedAt: Date
    public var completedAt: Date?
    public var createdBy: TaskSource
    public var updatedBy: TaskSource
    /// 同一列里的手动顺序（小的在上面）
    public var order: Double
    /// 交给了哪个 AI 编程工具、在哪个 worktree 里干（见 AgentHandoff）
    public var agent: TaskAgentRun?
    /// 文件里有、这个版本不认识的字段：原样写回
    public var extra: [String: JSONValue]

    public init(id: String, title: String, now: Date, source: TaskSource) {
        self.id = id
        self.title = title
        notes = ""
        status = .todo
        priority = .none
        due = nil
        remindAt = nil
        tags = []
        project = nil
        checklist = []
        progress = nil
        log = []
        createdAt = now
        updatedAt = now
        completedAt = nil
        createdBy = source
        updatedBy = source
        order = 0
        agent = nil
        extra = [:]
    }

    /// 进度：有清单按清单勾掉的比例；没有清单时已完成算 100，其余用手动填的进度（没填是 0）
    public var percent: Int {
        if !checklist.isEmpty {
            return Int((Double(checklist.filter(\.done).count) / Double(checklist.count) * 100).rounded())
        }
        if status == .done { return 100 }
        return min(100, max(0, progress ?? 0))
    }

    /// 清单 “2/5”
    public var checklistText: String? {
        checklist.isEmpty ? nil : "\(checklist.filter(\.done).count)/\(checklist.count)"
    }

    /// 最近一条写了字的进展
    public var lastNote: TaskLogEntry? { log.last { !$0.text.isEmpty } }

    // MARK: 读写（宽松：缺的字段用默认值，多的字段留在 extra）

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, title, notes, status, priority, due, remindAt, tags, project, checklist, progress, log
        case createdAt, updatedAt, completedAt, createdBy, updatedBy, order, agent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        status = try c.decodeIfPresent(TaskStatus.self, forKey: .status) ?? .todo
        priority = try c.decodeIfPresent(TaskItemPriority.self, forKey: .priority) ?? .none
        due = try c.decodeIfPresent(TaskDue.self, forKey: .due)
        remindAt = try c.decodeIfPresent(Date.self, forKey: .remindAt)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        project = try c.decodeIfPresent(String.self, forKey: .project)
        checklist = try c.decodeIfPresent([TaskChecklistItem].self, forKey: .checklist) ?? []
        progress = try c.decodeIfPresent(Int.self, forKey: .progress)
        log = try c.decodeIfPresent([TaskLogEntry].self, forKey: .log) ?? []
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        createdBy = (try? c.decodeIfPresent(TaskSource.self, forKey: .createdBy)) ?? .app
        updatedBy = (try? c.decodeIfPresent(TaskSource.self, forKey: .updatedBy)) ?? createdBy
        order = try c.decodeIfPresent(Double.self, forKey: .order) ?? 0
        // 读不懂（更新的版本换了写法）就当没有，原样留在 extra 里写回去
        agent = try? c.decodeIfPresent(TaskAgentRun.self, forKey: .agent)
        var known = Set(CodingKeys.allCases.map(\.rawValue))
        if agent == nil { known.remove(CodingKeys.agent.rawValue) }
        let all = try decoder.container(keyedBy: AnyKey.self)
        var extra: [String: JSONValue] = [:]
        for key in all.allKeys where !known.contains(key.stringValue) {
            extra[key.stringValue] = try all.decode(JSONValue.self, forKey: key)
        }
        self.extra = extra
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        // 不认识的字段先写，认识的后写（同名时以认识的为准）
        for (k, v) in extra { try c.encode(v, forKey: AnyKey(k)) }
        func put<T: Encodable>(_ v: T?, _ k: CodingKeys) throws {
            if let v { try c.encode(v, forKey: AnyKey(k.rawValue)) }
        }
        try put(id, .id)
        try put(title, .title)
        try put(notes.isEmpty ? nil : notes, .notes)
        try put(status, .status)
        try put(priority, .priority)
        try put(due, .due)
        try put(remindAt, .remindAt)
        try put(tags.isEmpty ? nil : tags, .tags)
        try put(project, .project)
        try put(checklist.isEmpty ? nil : checklist, .checklist)
        try put(progress, .progress)
        try put(log.isEmpty ? nil : log, .log)
        try put(createdAt, .createdAt)
        try put(updatedAt, .updatedAt)
        try put(completedAt, .completedAt)
        try put(createdBy, .createdBy)
        try put(updatedBy, .updatedBy)
        try put(order, .order)
        try put(agent, .agent)
    }
}

/// 整个看板（文件的根）
public struct TaskBoard: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var tasks: [TaskItem]
    /// 读不懂的任务（更新的版本写的新状态、新格式）：原样留着，写回时放回去
    public var unreadable: [JSONValue]
    public var extra: [String: JSONValue]

    public init(tasks: [TaskItem] = []) {
        version = Self.currentVersion
        self.tasks = tasks
        unreadable = []
        extra = [:]
    }

    enum CodingKeys: String, CodingKey { case version, tasks }

    /// 一个任务：读得懂就是 TaskItem，读不懂就留原样
    private enum Element: Decodable {
        case task(TaskItem)
        case raw(JSONValue)

        init(from decoder: Decoder) throws {
            if let t = try? TaskItem(from: decoder) {
                self = .task(t)
            } else {
                self = .raw(try JSONValue(from: decoder))
            }
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        let elements = try c.decodeIfPresent([Element].self, forKey: .tasks) ?? []
        tasks = []
        unreadable = []
        for e in elements {
            switch e {
            case .task(let t): tasks.append(t)
            case .raw(let v): unreadable.append(v)
            }
        }
        let all = try decoder.container(keyedBy: AnyKey.self)
        var extra: [String: JSONValue] = [:]
        for key in all.allKeys where CodingKeys(rawValue: key.stringValue) == nil {
            extra[key.stringValue] = try all.decode(JSONValue.self, forKey: key)
        }
        self.extra = extra
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        for (k, v) in extra { try c.encode(v, forKey: AnyKey(k)) }
        try c.encode(max(version, Self.currentVersion), forKey: AnyKey("version"))
        var list = c.nestedUnkeyedContainer(forKey: AnyKey("tasks"))
        for t in tasks { try list.encode(t) }
        for raw in unreadable { try list.encode(raw) }
    }
}

/// 任意 JSON 值（保留不认识的字段用）
public enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let b = try? c.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? c.decode(Double.self) {
            self = .number(n)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else if let a = try? c.decode([JSONValue].self) {
            self = .array(a)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

/// 任务操作出的错（命令行显示中文，MCP 换成英文交给模型）
public enum TaskError: Error, Equatable, CustomStringConvertible {
    /// 没有这个任务；candidates 是标题里含这几个字的任务（id + 标题）
    case notFound(String, candidates: [String])
    /// 好几个任务都叫这个名字
    case ambiguous(String, candidates: [String])
    case emptyTitle
    case checklistItemNotFound(String)
    case badDate(String)
    case badProgress(Int)

    public var description: String {
        switch self {
        case .notFound(let ref, let c):
            return L("没有这个任务：\(ref)") + (c.isEmpty ? "" : L("。是不是：\(c.joined(separator: L("；")))"))
        case .ambiguous(let ref, let c):
            return L("有好几个任务叫“\(ref)”，请用 id：\(c.joined(separator: L("；")))")
        case .emptyTitle: return L("标题不能是空的")
        case .checklistItemNotFound(let ref): return L("清单里没有这一项：\(ref)")
        case .badDate(let s): return L("看不懂这个时间：\(s)（写成 2026-12-20、2026-12-20T15:00、明天、明天 15:00、+2h 这样）")
        case .badProgress(let n): return L("进度要在 0 到 100 之间：\(n)")
        }
    }
}
