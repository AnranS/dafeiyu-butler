import Foundation

/// 每 100 万 token 的美元价格
public struct ModelPrice: Codable, Equatable, Sendable {
    public var input: Double
    public var output: Double
    /// 写入缓存（Anthropic 按 5 分钟缓存的价格：输入价 × 1.25；OpenAI 不另收，按输入价）
    public var cacheWrite: Double
    /// 命中缓存
    public var cacheRead: Double

    public init(input: Double, output: Double, cacheWrite: Double, cacheRead: Double) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
    }

    static func anthropic(_ input: Double, _ output: Double, read: Double) -> ModelPrice {
        ModelPrice(input: input, output: output, cacheWrite: input * 1.25, cacheRead: read)
    }

    static func openAI(_ input: Double, _ output: Double, cached: Double) -> ModelPrice {
        ModelPrice(input: input, output: output, cacheWrite: input, cacheRead: cached)
    }
}

/// 按官方 API 标准价折算 token 消耗（订阅用户并不按这个付钱，只是换算成“如果走 API 要花多少”）。
/// 内置的只有 Anthropic、OpenAI 的价格；Gemini 的没有收录（Antigravity 里的 Gemini 模型不折算，除非在 prices.json 里补上）。
/// 内置价格表可以被 ~/Library/Application Support/Dafeiyu/AIUsage/prices.json 覆盖或补充：
/// `{"模型 id": {"input": 3, "output": 15, "cacheWrite": 3.75, "cacheRead": 0.3}}`（美元 / 100 万 token）
public enum AIPricing {
    /// 内置价格的日期
    public static let updated = "2026-12-14"

    /// Anthropic、OpenAI 官网公布的标准价（Anthropic 2026-11 价格表；OpenAI ≤272K 上下文的 Standard 价）
    public static let builtIn: [String: ModelPrice] = [
        "claude-fable-5-2": .anthropic(8, 40, read: 0.20),
        "claude-mythos-5-2": .anthropic(8, 40, read: 0.20),
        "claude-fable-5-1": .anthropic(10, 50, read: 0.25),
        "claude-mythos-5-1": .anthropic(10, 50, read: 0.25),
        "claude-fable-5": .anthropic(10, 50, read: 1.00),
        "claude-mythos-5": .anthropic(10, 50, read: 1.00),
        "claude-opus-5-5": .anthropic(4, 20, read: 0.20),
        "claude-opus-5": .anthropic(5, 25, read: 0.50),
        "claude-opus-4-8": .anthropic(5, 25, read: 0.50),
        "claude-opus-4-7": .anthropic(5, 25, read: 0.50),
        "claude-opus-4-6": .anthropic(5, 25, read: 0.50),
        "claude-sonnet-5-5": .anthropic(2, 10, read: 0.10),
        "claude-sonnet-5": .anthropic(2, 10, read: 0.20),
        "claude-sonnet-4-6": .anthropic(3, 15, read: 0.30),
        "claude-haiku-5-5": .anthropic(0.10, 0.50, read: 0.01),
        "claude-haiku-4-5": .anthropic(1, 5, read: 0.10),
        "gpt-6.3-astra": .openAI(8, 40, cached: 0.40),
        "gpt-6.2-astra": .openAI(8, 40, cached: 0.40),
        "gpt-6-astra": .openAI(10, 50, cached: 1.00),
        "gpt-6.2-sol": .openAI(2, 10, cached: 0.10),
        "gpt-6.1-sol": .openAI(2, 10, cached: 0.10),
        "gpt-6-sol": .openAI(2, 10, cached: 0.20),
        "gpt-6.1-terra": .openAI(1, 5, cached: 0.05),
        "gpt-6-luna": .openAI(0.10, 0.50, cached: 0.01),
        "gpt-5.3-codex": .openAI(1.75, 14, cached: 0.175),
    ]

    public static var overridesPath: String { Brand.support("AIUsage/prices.json") }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cached: (stamp: Date?, table: [String: ModelPrice])?

    /// 内置价格 + 用户的 prices.json（文件改了会重新读）
    public static func table() -> [String: ModelPrice] {
        let stamp = (try? FileManager.default.attributesOfItem(atPath: overridesPath))?[.modificationDate] as? Date
        return cacheLock.withLock {
            if let c = cached, c.stamp == stamp { return c.table }
            var t = builtIn
            if stamp != nil, let data = FileManager.default.contents(atPath: overridesPath),
               let user = try? JSONDecoder().decode([String: ModelPrice].self, from: data) {
                for (k, v) in user { t[k.lowercased()] = v }
            }
            cached = (stamp, t)
            return t
        }
    }

    /// 模型名后面的推理档位。Antigravity 把它写在模型名里（claude-opus-5-5-high、gemini-…-xhigh），价格和不带档位的一样
    static let effortSuffixes = ["-minimal", "-low", "-medium", "-high", "-xhigh"]

    /// 按模型 id 找价格：去掉云平台前缀（us.anthropic.）、[1m] 这类后缀，兼容带日期的 id（claude-haiku-4-5-20251001）；
    /// 都找不到、模型名以推理档位结尾时，按去掉档位的名字再找一次
    public static func price(for model: String, in table: [String: ModelPrice]) -> ModelPrice? {
        var id = model.lowercased().trimmingCharacters(in: .whitespaces)
        if let r = id.range(of: "claude-") { id = String(id[r.lowerBound...]) }
        if let b = id.firstIndex(of: "[") { id = String(id[..<b]) }
        if let p = lookup(id, in: table) { return p }
        if let suffix = effortSuffixes.first(where: { id.hasSuffix($0) }) {
            return lookup(String(id.dropLast(suffix.count)), in: table)
        }
        return nil
    }

    private static func lookup(_ id: String, in table: [String: ModelPrice]) -> ModelPrice? {
        if let p = table[id] { return p }
        // 只认“已知 id + 日期”，免得把没收录的新版本（claude-opus-5-6）算成旧版本的价格
        for key in table.keys.sorted(by: { $0.count > $1.count }) where id.hasPrefix(key) {
            let rest = id.dropFirst(key.count)
            guard let sep = rest.first, sep == "-" || sep == "@" else { continue }
            let digits = rest.dropFirst().filter { $0 != "-" }
            if digits.count == 8, digits.allSatisfy(\.isNumber) { return table[key] }
        }
        return nil
    }

    public static func cost(_ c: TokenCounts, _ p: ModelPrice) -> Double {
        (Double(c.input) * p.input + Double(c.output) * p.output
            + Double(c.cacheWrite) * p.cacheWrite + Double(c.cacheRead) * p.cacheRead) / 1_000_000
    }

    public struct Estimate: Equatable, Sendable {
        public var total = 0.0
        public var claude = 0.0
        public var codex = 0.0
        public var antigravity = 0.0
        /// 每个模型的费用（key 是 ModelRow.id）；没有价格的不在里面
        public var byModel: [String: Double] = [:]
        /// 没有价格、没算进去的模型
        public var unpriced: [String] = []
        public var unpricedTokens: Int64 = 0
    }

    public static func estimate(_ rows: [AITokenSummary.ModelRow], table: [String: ModelPrice] = table()) -> Estimate {
        var e = Estimate()
        for r in rows {
            guard let p = price(for: r.model, in: table) else {
                if r.counts.total > 0 {
                    e.unpriced.append(r.model)
                    e.unpricedTokens += r.counts.total
                }
                continue
            }
            let c = cost(r.counts, p)
            e.byModel[r.id] = c
            e.total += c
            switch r.tool {
            case .claude: e.claude += c
            case .codex: e.codex += c
            case .antigravity: e.antigravity += c
            }
        }
        return e
    }
}

public enum CostFormat {
    /// $1,234 / $12.34 / $0.05 / <$0.01
    public static func usd(_ v: Double) -> String {
        if v <= 0 { return "$0" }
        if v < 0.01 { return "<$0.01" }
        if v >= 1000 { return "$" + TokenFormat.grouped(Int64(v.rounded())) }
        if v >= 100 { return String(format: "$%.0f", v) }
        return String(format: "$%.2f", v)
    }
}
