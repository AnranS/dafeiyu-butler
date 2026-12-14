import Foundation

/// 启动器记住“用什么查询找到了什么”：每个条目一个会随时间减半的使用分（frecency），
/// 以及最近几次找到它时输入的查询。
///
/// 使用分不直接存一个会衰减的数，而是存“分数正好等于 1 的时刻”（锚点）：
/// 当前分数 = 2^((锚点 − 现在) / 半衰期)。锚点越晚分数越高，比较两个条目时不用知道现在几点；
/// 每用一次在当前分数上加 100，再换算回新的锚点。
public struct LauncherMemory: Codable, Sendable, Equatable {
    /// 半衰期 10 天
    public static let halfLife: TimeInterval = 10 * 86_400
    /// 每用一次加的分
    public static let useScore: Double = 100
    /// 记住的查询 17 天内有效
    public static let queryLifetime: TimeInterval = 17 * 86_400
    /// 每个条目记住最近几次的查询
    public static let maxQueries = 3
    /// 最多记多少个条目（超过时去掉分数最低的）
    public static let maxRecords = 2000

    public struct QueryUse: Codable, Sendable, Equatable {
        /// 归一化后的查询（SearchMatcher.normalize）
        public var text: String
        public var date: Date
    }

    public struct Record: Codable, Sendable, Equatable {
        /// 分数为 1 的时刻（距 2001-01-01 的秒数）
        public var anchor: Double
        public var lastUsed: Date
        public var queries: [QueryUse]
    }

    public var version = 1
    public private(set) var records: [String: Record] = [:]

    public init() {}

    public var isEmpty: Bool { records.isEmpty }

    /// 用了一次：加分，记下这次的查询（空查询不记）
    public mutating func record(_ id: String, query: String, at date: Date = Date()) {
        let now = date.timeIntervalSinceReferenceDate
        var r = records[id] ?? Record(anchor: -.infinity, lastUsed: date, queries: [])
        let value = Self.value(anchor: r.anchor, at: now) + Self.useScore
        r.anchor = now + Self.halfLife * log2(value)
        r.lastUsed = date
        let q = SearchMatcher.normalize(query)
        if !q.isEmpty {
            r.queries.removeAll { $0.text == q || date.timeIntervalSince($0.date) > Self.queryLifetime }
            r.queries.insert(QueryUse(text: q, date: date), at: 0)
            if r.queries.count > Self.maxQueries { r.queries.removeLast(r.queries.count - Self.maxQueries) }
        }
        records[id] = r
        if records.count > Self.maxRecords {
            let keep = records.sorted { $0.value.anchor > $1.value.anchor }.prefix(Self.maxRecords * 3 / 4)
            records = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
    }

    public mutating func forget(_ id: String) { records[id] = nil }

    /// 当前的使用分（没用过为 0）
    public func score(_ id: String, at date: Date = Date()) -> Double {
        Self.value(anchor: records[id]?.anchor ?? -.infinity, at: date.timeIntervalSinceReferenceDate)
    }

    /// 锚点：和使用分的大小顺序一致（没用过为 -∞）
    public func anchor(_ id: String) -> Double { records[id]?.anchor ?? -.infinity }

    public func hasUsed(_ id: String) -> Bool { records[id] != nil }

    /// 这个条目有没有被同样的查询（exact）或以它开头的查询（prefix）找到过（17 天内）
    public func remembered(_ id: String, query: SearchMatcher.Query, at date: Date = Date()) -> (exact: Bool, prefix: Bool) {
        guard !query.isEmpty, let r = records[id] else { return (false, false) }
        var exact = false, prefix = false
        for u in r.queries where date.timeIntervalSince(u.date) <= Self.queryLifetime {
            if u.text == query.text { exact = true } else if u.text.hasPrefix(query.text) { prefix = true }
        }
        return (exact, prefix)
    }

    /// 按使用分从高到低
    public func mostUsed(limit: Int) -> [String] {
        records.sorted { $0.value.anchor != $1.value.anchor ? $0.value.anchor > $1.value.anchor : $0.key < $1.key }
            .prefix(limit).map(\.key)
    }

    static func value(anchor: Double, at now: Double) -> Double {
        anchor.isFinite ? pow(2, (anchor - now) / halfLife) : 0
    }

    /// 从旧版的使用记录（次数 + 最后一次的时间）换算：当作那几次都发生在最后一次的时刻
    public static func migrated(from usage: [String: (count: Int, last: Date)]) -> LauncherMemory {
        var m = LauncherMemory()
        for (id, u) in usage where u.count > 0 {
            let at = u.last.timeIntervalSinceReferenceDate
            m.records[id] = Record(anchor: at + halfLife * log2(useScore * Double(u.count)), lastUsed: u.last, queries: [])
        }
        return m
    }
}

/// 启动器结果的排序规则链（前一条分出高下就不再往后比）：
/// 别名完全一致 > 标题完全一致 > 记住的查询完全一致 > 记住的查询以当前输入开头 > 匹配程度 > 使用分 > 匹配得分 > 应用优先 > 标题
///
/// “匹配程度”是 SearchMatcher.Match.quality（完全一致 / 开头一致 / 单词开头 / 包含 / 按顺序出现）；
/// 同一档里先看使用分，再看具体得分（名字越短、越靠前得分越高），这样常用的应用不会被名字更短的冷门应用挤下去。
public enum LauncherRanking {
    public struct Candidate: Sendable {
        public var id: String
        public var title: String
        public var isApp: Bool
        /// 别名（已归一化）：快捷链接的关键词等
        public var aliases: [String]
        public var match: SearchMatcher.Match

        public init(id: String, title: String, isApp: Bool = false, aliases: [String] = [], match: SearchMatcher.Match) {
            self.id = id
            self.title = title
            self.isApp = isApp
            self.aliases = aliases
            self.match = match
        }
    }

    /// 每个条目的排序键，按数组顺序比较
    struct Key {
        var flags: [Bool]       // 别名、标题、记住的查询（完全一致、开头）
        var quality: Int
        var anchor: Double
        var score: Int
        var isApp: Bool
        var title: String
    }

    static func key(_ c: Candidate, query: SearchMatcher.Query, memory: LauncherMemory, now: Date) -> Key {
        let remembered = memory.remembered(c.id, query: query, at: now)
        let alias = !query.isEmpty && c.aliases.contains(query.text)
        // 标题完全一致时它的搜索键一定也完全一致（quality 5），其余的不用再归一化标题
        let title = !query.isEmpty && c.match.quality == 5 && SearchMatcher.normalize(c.title) == query.text
        return Key(flags: [alias, title, remembered.exact, remembered.prefix], quality: c.match.quality,
                   anchor: memory.anchor(c.id), score: c.match.score, isApp: c.isApp, title: c.title)
    }

    static func before(_ a: Key, _ b: Key) -> Bool {
        for (x, y) in zip(a.flags, b.flags) where x != y { return x }
        if a.quality != b.quality { return a.quality > b.quality }
        if a.anchor != b.anchor { return a.anchor > b.anchor }
        if a.score != b.score { return a.score > b.score }
        if a.isApp != b.isApp { return a.isApp }
        return a.title.localizedStandardCompare(b.title) == .orderedAscending
    }

    /// 排好序的条目
    public static func sorted<T>(_ items: [T], query: SearchMatcher.Query, memory: LauncherMemory, now: Date = Date(),
                                 candidate: (T) -> Candidate) -> [T] {
        items.map { (item: $0, key: key(candidate($0), query: query, memory: memory, now: now)) }
            .sorted { before($0.key, $1.key) }
            .map(\.item)
    }

    public static func sorted(_ items: [Candidate], query: SearchMatcher.Query, memory: LauncherMemory, now: Date = Date()) -> [Candidate] {
        sorted(items, query: query, memory: memory, now: now) { $0 }
    }
}
