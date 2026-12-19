import Foundation

// 本机 AI 订阅的剩余额度（5 小时、每周……）。思路参考 Persona（docs/server/usage-windows.md）：
//   · 只读本机文件，从不读、也不发送任何登录凭据：不调 ChatGPT 的 wham/usage，也不调 Claude 的 /api/oauth/usage
//   · Codex：会话记录（~/.codex/sessions/…/rollout-*.jsonl）里每个 token_count 事件都带 rate_limits，
//     读最近 12 个记录的末尾 512 KB，取最后一条 limit_id 是 codex（或没写）的；单个模型的额度（premium 等）不算
//   · Claude Code：额度只出现在“状态栏命令”的输入里（rate_limits.five_hour / seven_day），不写进任何文件。
//     用户把状态栏命令设成 `dafeiyu statusline` 后，它把 rate_limits 存到 Application Support/Dafeiyu/AIUsage/claude*.json；
//     Persona 的 ~/.persona/usage/claude*.json 也认
//   · Persona 汇总好的 ~/.persona/usage/windows.json（装了 Persona 时才有，还包括 Antigravity 等）
//   · Antigravity：agy 不把额度写进任何文件，Persona 里的数字只在 Persona 自己跑 agy 时更新（会停在几天前）。
//     所以由 App 定时跑 agy 自带的 `agy usage --json`（不开会话；agy 用它自己的登录去查，这里不碰登录凭据），
//     只把各个窗口的数字存到 Application Support/Dafeiyu/AIUsage/agy-usage.json
// 合并：同一家、任一个窗口“长度相同、重置时间相同”就是同一个账号；每种长度取最新的样本。
// 节奏：已用比例和“按时间均匀用掉”的预期比（已过时间 / 窗口长度），差 5 个百分点以上算偏快 / 偏慢，窗口开头 5% 不判断。

/// 一个额度窗口：多长、用了多少、什么时候重置
public struct AIQuotaWindow: Codable, Hashable, Sendable {
    /// 窗口长度（分钟）：300 是 5 小时，10080 是 7 天
    public var minutes: Int
    /// 已用百分比 0…100
    public var usedPercent: Double
    public var resetsAt: Date?
    /// 只限某个模型的额度（和整个套餐的额度并列）；nil 是套餐本身的
    public var model: String?

    public init(minutes: Int, usedPercent: Double, resetsAt: Date?, model: String? = nil) {
        self.minutes = minutes
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.model = model
    }

    public var remainingPercent: Double { max(0, 100 - usedPercent) }
    public var exhausted: Bool { usedPercent >= 99.95 }
    /// 5h / 7d / 45m
    public var label: String { AIQuota.shortLabel(minutes) }
}

/// 额度数字从哪来
public enum AIQuotaSource: String, Codable, Hashable, Sendable {
    /// Codex 自己的会话记录
    case codexLog
    /// Claude Code 状态栏命令存下的 rate_limits
    case claudeStatusLine
    /// Persona 汇总的 ~/.persona/usage/windows.json
    case persona
    /// Antigravity 自带的 `agy usage --json`（App 定时跑，存在 AIUsage/agy-usage.json）
    case agyUsage
}

/// 一个订阅账号
public struct AIQuotaAccount: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// codex / claude / agy（Antigravity）……
    public var provider: String
    /// 显示名：Codex Pro、Claude……（不含邮箱）
    public var name: String
    public var plan: String?
    /// 先短后长；套餐的窗口在前，单个模型的在后
    public var windows: [AIQuotaWindow]
    /// 这组数字是什么时候写下的（不是读取时间）
    public var sampledAt: Date
    public var sources: [AIQuotaSource]

    public init(id: String = "", provider: String, name: String, plan: String? = nil, windows: [AIQuotaWindow],
                sampledAt: Date, sources: [AIQuotaSource]) {
        self.id = id
        self.provider = provider
        self.name = name
        self.plan = plan
        self.windows = windows
        self.sampledAt = sampledAt
        self.sources = sources
    }

    /// 套餐本身的窗口（不含单个模型的）
    public var planWindows: [AIQuotaWindow] {
        let plan = windows.filter { $0.model == nil }
        return plan.isEmpty ? windows : plan
    }

    /// 用得最多的那个窗口的百分比（单个模型用完不代表账号用完，套餐窗口存在时不算它）
    public var fullest: Double { planWindows.map(\.usedPercent).max() ?? 0 }

    /// 最紧张的窗口
    public var tightest: AIQuotaWindow? { planWindows.max { $0.usedPercent < $1.usedPercent } }
}

public enum AIQuota {
    /// 超过 3 天的样本不要了（来源这么久没写，说明不了现在）
    public static let sampleMaxAge: TimeInterval = 3 * 86_400
    /// 用到这个比例，进度条变成警示色
    public static let warnPercent: Double = 80
    /// 窗口刚开始的这一段不判断节奏（几分钟里用一点都算“偏快”）
    public static let paceQuietFraction: Double = 0.05
    /// 和预期差多少个百分点以上才算偏快 / 偏慢
    public static let paceTolerance: Double = 5
    static let rolloutTail = 512 << 10
    static let rolloutScan = 12

    // MARK: 位置

    /// 去哪里读
    public struct Locations: Sendable {
        public var codexHomes: [String]
        /// 存 Claude 状态栏 rate_limits 的目录（里面的 claude*.json）
        public var claudeDropDirs: [String]
        public var personaWindows: String?
        /// `agy usage` 存下来的样本
        public var agyUsageFile: String?

        public init(codexHomes: [String], claudeDropDirs: [String], personaWindows: String?, agyUsageFile: String? = nil) {
            self.codexHomes = codexHomes
            self.claudeDropDirs = claudeDropDirs
            self.personaWindows = personaWindows
            self.agyUsageFile = agyUsageFile
        }

        public static var standard: Locations {
            Locations(codexHomes: [Paths.join(Paths.home, ".codex")],
                      claudeDropDirs: [dropDirectory, Paths.join(Paths.home, ".persona/usage")],
                      personaWindows: Paths.join(Paths.home, ".persona/usage/windows.json"),
                      agyUsageFile: AIQuota.agyUsageFile)
        }
    }

    /// `dafeiyu statusline` 存 Claude rate_limits 的目录
    public static var dropDirectory: String { Brand.support("AIUsage") }

    // MARK: 读取

    /// 读所有来源并合并（几毫秒，只读文件末尾）
    public static func collect(_ loc: Locations = .standard, now: Date = Date()) -> [AIQuotaAccount] {
        var found: [AIQuotaAccount] = []
        for home in loc.codexHomes {
            if let a = codexAccount(home: home, now: now) { found.append(a) }
        }
        let fm = FileManager.default
        for dir in loc.claudeDropDirs {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasPrefix("claude") && name.hasSuffix(".json") {
                let path = Paths.join(dir, name)
                guard let attrs = try? fm.attributesOfItem(atPath: path),
                      attrs[.type] as? FileAttributeType == .typeRegular,
                      let size = attrs[.size] as? Int, size < 1 << 20,
                      let mod = attrs[.modificationDate] as? Date, now.timeIntervalSince(mod) <= sampleMaxAge,
                      let data = fm.contents(atPath: path),
                      let a = parseClaudeStatus(data, modified: mod, now: now) else { continue }
                found.append(a)
            }
        }
        if let p = loc.personaWindows, let data = fm.contents(atPath: p) {
            found += parsePersonaWindows(data, now: now)
        }
        if let p = loc.agyUsageFile, let a = loadAgyUsage(p, now: now) { found.append(a) }
        return merge(found, now: now)
    }

    // MARK: Codex

    /// 一个 Codex 目录登录的账号：最近几个会话记录里最新的一次额度（同时开着几个会话时，按记录时间取最新的，和 Persona 一样）
    static func codexAccount(home: String, now: Date) -> AIQuotaAccount? {
        var best: CodexSample?
        for (i, r) in rollouts(Paths.join(home, "sessions")).enumerated() {
            if i >= rolloutScan || now.timeIntervalSince(r.modified) > sampleMaxAge { break }
            if let b = best, r.modified < b.at { break }   // 按修改时间排序：后面的文件不会有更新的记录
            guard let s = lastCodexSample(r.path), now.timeIntervalSince(s.at) <= sampleMaxAge,
                  !live(s.windows, now: now).isEmpty else { continue }
            if best.map({ s.at > $0.at }) ?? true { best = s }
        }
        guard let s = best else { return nil }
        return AIQuotaAccount(provider: "codex", name: codexName(s.plan), plan: s.plan, windows: live(s.windows, now: now),
                              sampledAt: s.at, sources: [.codexLog])
    }

    static func codexName(_ plan: String?) -> String {
        guard let plan, let first = plan.first else { return "Codex" }
        return "Codex " + first.uppercased() + plan.dropFirst()
    }

    /// 会话记录，最新修改的在前
    static func rollouts(_ dir: String) -> [(path: String, modified: Date)] {
        let url = URL(fileURLWithPath: dir)
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                                                     options: [.skipsHiddenFiles]) else { return [] }
        var out: [(String, Date)] = []
        for case let f as URL in e {
            let name = f.lastPathComponent
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl"),
                  let v = try? f.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                  v.isRegularFile == true else { continue }
            out.append((f.path, v.contentModificationDate ?? .distantPast))
        }
        return out.sorted { $0.1 > $1.1 }
    }

    struct CodexSample {
        var at: Date
        var plan: String?
        var windows: [AIQuotaWindow]
    }

    /// 记录末尾最新的一条 token_count rate_limits
    static func lastCodexSample(_ path: String) -> CodexSample? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        guard let size = try? fh.seekToEnd(), size > 0 else { return nil }
        let offset = size > UInt64(rolloutTail) ? size - UInt64(rolloutTail) : 0
        try? fh.seek(toOffset: offset)
        guard var tail = try? fh.readToEnd() else { return nil }
        if offset > 0 {   // 第一行被截断了
            guard let nl = tail.firstIndex(of: 0x0A) else { return nil }
            tail = tail.subdata(in: tail.index(after: nl)..<tail.endIndex)
        }
        let marker = Data(#""rate_limits""#.utf8)
        var end = tail.endIndex
        while end > tail.startIndex {
            let start = tail[tail.startIndex..<end].lastIndex(of: 0x0A).map { tail.index(after: $0) } ?? tail.startIndex
            let line = tail[start..<end]
            if line.range(of: marker) != nil, let s = parseCodexRateLimits(Data(line)) { return s }
            end = start > tail.startIndex ? tail.index(before: start) : tail.startIndex
        }
        return nil
    }

    /// 一行会话记录：只认 token_count 事件里 Codex 自己的额度，至少一个窗口有长度
    static func parseCodexRateLimits(_ line: Data) -> CodexSample? {
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let payload = obj["payload"] as? [String: Any], payload["type"] as? String == "token_count",
              let rl = payload["rate_limits"] as? [String: Any],
              let ts = obj["timestamp"] as? String, let at = AITime.parse(ts) else { return nil }
        if let id = rl["limit_id"] as? String, !id.isEmpty, id != "codex" { return nil }   // 某个模型自己的额度（premium）
        var s = CodexSample(at: at, plan: nil, windows: [])
        if let plan = (rl["plan_type"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased(), !plan.isEmpty { s.plan = plan }
        for key in ["primary", "secondary"] {
            guard let w = rl[key] as? [String: Any], let used = number(w["used_percent"]),
                  let minutes = number(w["window_minutes"]), minutes > 0 else { continue }
            var resets = AITime.resetsAt(w["resets_at"])
            if resets == nil, let secs = number(w["resets_in_seconds"]) { resets = at.addingTimeInterval(secs) }   // 老版本
            s.windows.append(AIQuotaWindow(minutes: Int(minutes.rounded()), usedPercent: clamp(used), resetsAt: resets))
        }
        return s.windows.isEmpty ? nil : s
    }

    // MARK: Claude Code 状态栏

    static let claudeWindows: [(key: String, minutes: Int)] = [("five_hour", 300), ("seven_day", 10_080)]

    /// 状态栏命令存下的 rate_limits（整段状态栏输入或只有 rate_limits 都行）；modified 是文件写入时间
    static func parseClaudeStatus(_ data: Data, modified: Date, now: Date) -> AIQuotaAccount? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rl = obj["rate_limits"] as? [String: Any] else { return nil }
        var windows: [AIQuotaWindow] = []
        for def in claudeWindows {
            guard let w = rl[def.key] as? [String: Any], let used = number(w["used_percentage"] ?? w["used_percent"]) else { continue }
            windows.append(AIQuotaWindow(minutes: def.minutes, usedPercent: clamp(used), resetsAt: AITime.resetsAt(w["resets_at"])))
        }
        windows = live(windows, now: now)
        guard !windows.isEmpty else { return nil }
        return AIQuotaAccount(provider: "claude", name: "Claude", windows: windows, sampledAt: modified, sources: [.claudeStatusLine])
    }

    // MARK: Persona

    /// ~/.persona/usage/windows.json：{来源: 账号} 或 {"accounts": [账号]}
    static func parsePersonaWindows(_ data: Data, now: Date) -> [AIQuotaAccount] {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let raw: [[String: Any]]
        if let list = obj["accounts"] as? [[String: Any]] {
            raw = list
        } else {
            raw = obj.keys.sorted().compactMap { obj[$0] as? [String: Any] }
        }
        var out: [AIQuotaAccount] = []
        for a in raw {
            guard let provider = (a["provider"] as? String)?.lowercased(), !provider.isEmpty,
                  let list = a["windows"] as? [[String: Any]] else { continue }
            let sampled = (a["sampled_at"] as? String).flatMap(AITime.parse) ?? .distantPast
            guard now.timeIntervalSince(sampled) <= sampleMaxAge else { continue }
            var windows: [AIQuotaWindow] = []
            for w in list {
                let minutes = minutesFromLabel(w["label"] as? String) ?? number(w["window_minutes"]).map { Int($0.rounded()) } ?? 0
                guard minutes > 0, let used = number(w["used_percent"]) else { continue }
                let model = (w["model"] as? String)?.trimmingCharacters(in: .whitespaces)
                windows.append(AIQuotaWindow(minutes: minutes, usedPercent: clamp(used), resetsAt: AITime.resetsAt(w["resets_at"]),
                                             model: model?.isEmpty == false ? model : nil))
            }
            windows = live(windows, now: now)
            guard !windows.isEmpty else { continue }
            let plan = (a["plan"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            out.append(AIQuotaAccount(provider: provider, name: displayName(provider: provider, name: a["name"] as? String, plan: plan),
                                      plan: plan, windows: windows, sampledAt: sampled, sources: [.persona]))
        }
        return out
    }

    /// 账号名：邮箱不显示（截图、共享屏幕时不泄露），换成服务名
    static func displayName(provider: String, name: String?, plan: String?) -> String {
        let n = (name ?? "").trimmingCharacters(in: .whitespaces)
        if n.isEmpty || n.contains("@") {
            if provider == "codex" { return codexName(plan?.lowercased()) }
            return providerName(provider)
        }
        return n
    }

    // MARK: Antigravity（agy usage）

    /// `agy usage` 存下来的样本放在哪
    public static var agyUsageFile: String { Paths.join(dropDirectory, "agy-usage.json") }

    /// `agy usage --json` 的输出：command.data.groups[] 按模型分组（Gemini Models、Claude and GPT models），
    /// 每组的 buckets[] 有 window（5h / weekly）、remaining_fraction（还剩的比例 0…1）、reset_time。
    /// 已用 = (1 − 还剩的比例) × 100。没写还剩多少、但有重置时间的当成用完（protobuf 的 0 会被省掉）；两样都没有的不算
    public static func parseAgyUsage(_ data: Data, sampledAt: Date, now: Date) -> AIQuotaAccount? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let command = obj["command"] as? [String: Any], let payload = command["data"] as? [String: Any],
              let groups = payload["groups"] as? [[String: Any]] else { return nil }
        var windows: [AIQuotaWindow] = []
        for g in groups {
            let model = (g["name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            for b in (g["buckets"] as? [[String: Any]]) ?? [] {
                guard let minutes = agyWindowMinutes(b["window"] as? String) else { continue }
                let resets = AITime.resetsAt(b["reset_time"])
                let remaining: Double
                if let r = number(b["remaining_fraction"]) {
                    remaining = r
                } else if resets != nil {
                    remaining = 0
                } else {
                    continue
                }
                windows.append(AIQuotaWindow(minutes: minutes, usedPercent: clamp((1 - remaining) * 100), resetsAt: resets,
                                             model: model.isEmpty ? nil : model))
            }
        }
        windows = live(windows, now: now)
        guard !windows.isEmpty else { return nil }
        return AIQuotaAccount(provider: "agy", name: providerName("agy"), windows: windows, sampledAt: sampledAt, sources: [.agyUsage])
    }

    /// agy 的窗口名：5h、weekly……
    static func agyWindowMinutes(_ window: String?) -> Int? {
        guard let w = window?.trimmingCharacters(in: .whitespaces).lowercased(), !w.isEmpty else { return nil }
        switch w {
        case "weekly", "week": return 10_080
        case "daily", "day": return 1_440
        case "hourly", "hour": return 60
        default: return minutesFromLabel(w)
        }
    }

    /// 跑一次 `agy usage --json`：不开会话、不花额度，agy 用它自己的登录去查，这里不读任何登录凭据。
    /// 成功时只把解析出来的窗口存到 file；失败（没登录、没网、超时）时返回 nil，原来存的不动
    @discardableResult
    public static func refreshAgyUsage(executable: String, environment: [String: String]? = nil,
                                       file: String = agyUsageFile, timeout: TimeInterval = 20) -> AIQuotaAccount? {
        let r = Shell.run(executable, ["usage", "--json"], timeout: timeout, environment: environment)
        let now = Date()
        guard r.ok, let a = parseAgyUsage(Data(r.stdout.utf8), sampledAt: now, now: now) else { return nil }
        saveAgyUsage(a, to: file)
        return a
    }

    /// 命令行用：存的样本没有、或者超过 maxAge 秒时重新跑一次 agy usage。没用过 Antigravity、找不到 agy 时什么都不做
    public static func refreshAgyUsageIfStale(maxAge: TimeInterval = 300, file: String = agyUsageFile, timeout: TimeInterval = 10) {
        guard Paths.isDirectory(Paths.join(Paths.home, ".gemini/antigravity-cli")) else { return }
        if let mod = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date,
           Date().timeIntervalSince(mod) < maxAge { return }
        let env = LoginEnvironment.current()
        guard let agy = env.which("agy") else { return }
        refreshAgyUsage(executable: agy, environment: env.processEnvironment, file: file, timeout: timeout)
    }

    static func saveAgyUsage(_ a: AIQuotaAccount, to file: String) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(a) else { return }
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        guard (try? data.write(to: URL(fileURLWithPath: file), options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
    }

    /// 存下来的样本：超过 3 天的不要，过了重置时间的窗口去掉
    static func loadAgyUsage(_ file: String, now: Date) -> AIQuotaAccount? {
        guard let data = FileManager.default.contents(atPath: file), data.count < 1 << 20 else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard var a = try? dec.decode(AIQuotaAccount.self, from: data), a.provider == "agy",
              now.timeIntervalSince(a.sampledAt) <= sampleMaxAge else { return nil }
        a.id = ""
        a.sources = [.agyUsage]
        a.windows = live(a.windows, now: now)
        return a.windows.isEmpty ? nil : a
    }

    /// 服务的名字
    public static func providerName(_ provider: String) -> String {
        switch provider.lowercased() {
        case "codex": return "Codex"
        case "claude": return "Claude"
        case "agy", "antigravity": return "Antigravity"
        case "gemini": return "Gemini"
        case "cursor": return "Cursor"
        case "kimi": return "Kimi"
        case "grok": return "Grok"
        case "kiro": return "Kiro"
        default: return provider.prefix(1).uppercased() + provider.dropFirst()
        }
    }

    // MARK: 合并

    /// 去掉已经重置过的窗口（那是上一个周期的数字），先短后长、套餐的在前
    static func live(_ windows: [AIQuotaWindow], now: Date) -> [AIQuotaWindow] {
        windows.filter { $0.resetsAt.map { $0 > now } ?? true }
            .sorted { ($0.model != nil ? 1 : 0, $0.minutes) < ($1.model != nil ? 1 : 0, $1.minutes) }
    }

    /// 两个样本是不是同一个账号：同一家，并且
    ///   · 有一个套餐窗口长度相同、重置时间相同（差 2 秒以内；Codex 见 resetTolerance），或者
    ///   · 同一时刻写下、所有窗口一模一样（Persona 的文件里同一个账号会以两个来源各出现一次）
    static func sameAccount(_ a: AIQuotaAccount, _ b: AIQuotaAccount) -> Bool {
        guard a.provider == b.provider else { return false }
        // agy usage 查的是 agy 现在登录的账号，Persona 里的 Antigravity 也是用同一个 agy 跑出来的：当成一个账号
        if a.sources.contains(.agyUsage) != b.sources.contains(.agyUsage) { return true }
        // 同一个窗口（长度、模型都相同）重置时间相同。Antigravity 只有按模型分的窗口，所以模型窗口也算
        for x in a.windows {
            for y in b.windows where y.model == x.model && y.minutes == x.minutes {
                if let r1 = x.resetsAt, let r2 = y.resetsAt,
                   abs(r1.timeIntervalSince(r2)) <= resetTolerance(provider: a.provider, minutes: x.minutes) { return true }
            }
        }
        guard abs(a.sampledAt.timeIntervalSince(b.sampledAt)) <= 2, a.windows.count == b.windows.count, !a.windows.isEmpty else { return false }
        return zip(a.windows, b.windows).allSatisfy { x, y in
            x.minutes == y.minutes && x.model == y.model && abs(x.usedPercent - y.usedPercent) < 0.01
                && (x.resetsAt == nil) == (y.resetsAt == nil)
                && abs((x.resetsAt ?? .distantPast).timeIntervalSince(y.resetsAt ?? .distantPast)) <= 2
        }
    }

    /// 同一个窗口的重置时间最多差多少。Codex 的 resets_at 是各个会话按“收到回复的时间 + 剩余秒数”算的，
    /// 同时开着的几个会话报的同一个窗口能差十几分钟（实测一周窗口差到 701 秒），所以放宽到窗口长度的 5%、
    /// 最多 20 分钟；其他家的重置时间是固定的，按 Persona 的规则要相同（差 2 秒以内）
    static func resetTolerance(provider: String, minutes: Int) -> TimeInterval {
        provider == "codex" ? min(1200, Double(minutes) * 3) : 2
    }

    static func merge(_ list: [AIQuotaAccount], now: Date) -> [AIQuotaAccount] {
        var out: [AIQuotaAccount] = []
        for a in list.sorted(by: { $0.sampledAt > $1.sampledAt }) {
            if let i = out.firstIndex(where: { sameAccount($0, a) }) {
                // out[i] 更新；只补上它没有的窗口。agy usage 一次给全所有窗口，旧样本（Persona）里的是旧数字，不补也不算来源
                if out[i].sources.contains(.agyUsage) {
                    if out[i].plan == nil { out[i].plan = a.plan }
                    continue
                }
                for w in a.windows where !out[i].windows.contains(where: { $0.minutes == w.minutes && $0.model == w.model }) {
                    out[i].windows.append(w)
                }
                for s in a.sources where !out[i].sources.contains(s) { out[i].sources.append(s) }
                out[i].sources.sort { sourceOrder($0) < sourceOrder($1) }
                if out[i].plan == nil { out[i].plan = a.plan }
                out[i].windows = live(out[i].windows, now: now)
            } else {
                out.append(a)
            }
        }
        for i in out.indices { out[i].id = accountID(out[i], index: i) }
        return out.sorted { $0.fullest != $1.fullest ? $0.fullest > $1.fullest : $0.name < $1.name }
    }

    /// 本机自己读到的来源排在 Persona 前面
    static func sourceOrder(_ s: AIQuotaSource) -> Int {
        switch s {
        case .codexLog: return 0
        case .claudeStatusLine: return 1
        case .agyUsage: return 2
        case .persona: return 3
        }
    }

    /// 稳定的 id：来源 + 最长套餐窗口的长度和重置时间（一周内不变）
    static func accountID(_ a: AIQuotaAccount, index: Int) -> String {
        guard let w = a.planWindows.max(by: { $0.minutes < $1.minutes }), let r = w.resetsAt else { return "\(a.provider)-\(index)" }
        return "\(a.provider)-\(String(Hash.fnv64("\(w.minutes):\(Int(r.timeIntervalSince1970.rounded()))") & 0xFFFF_FFFF, radix: 16))"
    }

    // MARK: 节奏、预计用完

    public enum PaceState: String, Codable, Sendable {
        /// 比均匀消耗快
        case ahead
        /// 比均匀消耗慢
        case behind
        case onTrack
    }

    public struct Pace: Equatable, Sendable {
        /// 均匀消耗时此刻应该用到的百分比
        public var expected: Double
        public var state: PaceState
    }

    /// 和“按时间均匀用掉”比：预期 = 已过时间 / 窗口长度；差 5 个百分点以上算偏快 / 偏慢。没有重置时间、窗口开头 5% 时返回 nil
    public static func pace(_ w: AIQuotaWindow, now: Date = Date()) -> Pace? {
        let total = Double(w.minutes) * 60
        guard total > 0, let resets = w.resetsAt else { return nil }
        let elapsed = total - resets.timeIntervalSince(now)
        guard elapsed >= 0, elapsed <= total, elapsed / total >= paceQuietFraction else { return nil }
        let expected = elapsed / total * 100
        let diff = w.usedPercent - expected
        return Pace(expected: expected, state: diff > paceTolerance ? .ahead : diff < -paceTolerance ? .behind : .onTrack)
    }

    /// 照这个窗口到现在的平均速度，什么时候用完；重置前用不完、或判断不了时返回 nil
    public static func projectedExhaustion(_ w: AIQuotaWindow, now: Date = Date()) -> Date? {
        let total = Double(w.minutes) * 60
        guard total > 0, let resets = w.resetsAt, w.usedPercent > 0, !w.exhausted else { return nil }
        let elapsed = total - resets.timeIntervalSince(now)
        guard elapsed > 0, elapsed / total >= paceQuietFraction else { return nil }
        let rate = w.usedPercent / elapsed   // 每秒用掉的百分比
        let at = now.addingTimeInterval((100 - w.usedPercent) / rate)
        return at < resets ? at : nil
    }

    // MARK: 文字

    /// 5h / 7d / 45m
    public static func shortLabel(_ minutes: Int) -> String {
        if minutes <= 0 { return "" }
        if minutes % 1440 == 0 { return "\(minutes / 1440)d" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }

    /// 5 小时 / 7 天 / 45 分钟
    public static func windowTitle(_ minutes: Int) -> String {
        if minutes > 0 && minutes % 1440 == 0 { return L("\(minutes / 1440) 天") }
        if minutes > 0 && minutes % 60 == 0 { return L("\(minutes / 60) 小时") }
        return L("\(minutes) 分钟")
    }

    /// 45 分钟后重置 / 今天 13:05 重置 / 2 天 3 小时后重置
    public static func resetText(_ at: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let at else { return "" }
        let secs = at.timeIntervalSince(now)
        if secs <= 0 { return L("即将重置") }
        let mins = Int((secs / 60).rounded(.up))
        if mins < 60 { return L("\(mins) 分钟后重置") }
        if calendar.isDate(at, inSameDayAs: now) {
            let f = DateFormatter()
            f.locale = Locale(identifier: L10n.isEnglish ? "en_US_POSIX" : "zh_CN")
            f.dateFormat = "HH:mm"
            return L("今天 \(f.string(from: at)) 重置")
        }
        let hours = mins / 60, days = hours / 24
        if days == 0 { return L("\(hours) 小时后重置") }
        return hours % 24 == 0 ? L("\(days) 天后重置") : L("\(days) 天 \(hours % 24) 小时后重置")
    }

    /// 剩余时间：3 小时 20 分 / 2 天 4 小时 / 45 分钟
    public static func durationText(_ secs: TimeInterval) -> String {
        let mins = max(1, Int((secs / 60).rounded(.up)))
        if mins < 60 { return L("\(mins) 分钟") }
        let hours = mins / 60
        if hours < 24 { return mins % 60 == 0 ? L("\(hours) 小时") : L("\(hours) 小时 \(mins % 60) 分钟") }
        return hours % 24 == 0 ? L("\(hours / 24) 天") : L("\(hours / 24) 天 \(hours % 24) 小时")
    }

    /// 样本多久以前：刚刚 / 12 分钟前 / 3 小时前 / 2 天前
    public static func ageText(_ at: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(at)))
        if s < 60 { return L("刚刚") }
        if s < 3600 { return L("\(s / 60) 分钟前") }
        if s < 86_400 { return L("\(s / 3600) 小时前") }
        return L("\(s / 86_400) 天前")
    }

    // MARK: 小工具

    static func number(_ v: Any?) -> Double? {
        switch v {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    static func clamp(_ p: Double) -> Double { p.isNaN || p < 0 ? 0 : min(p, 100) }

    /// "5h" / "7d" / "45m" / "1w" → 分钟
    static func minutesFromLabel(_ label: String?) -> Int? {
        guard let s = label?.trimmingCharacters(in: .whitespaces).lowercased(), let unit = s.last,
              let mult = ["m": 1.0, "h": 60, "d": 1440, "w": 10_080][String(unit)],
              let n = Double(s.dropLast().trimmingCharacters(in: .whitespaces)), n > 0 else { return nil }
        return Int((n * mult).rounded())
    }
}

// MARK: - Claude Code 状态栏命令

/// `dafeiyu statusline`：Claude Code 的状态栏命令。存下输入里的 rate_limits（只存这一项，不存会话、目录、花费），
/// 再输出一行状态：模型 · 目录 · 5h 23% · 7d 41%。加 `-- 原来的命令` 时把同样的输入交给原来的命令、输出它的结果。
public enum ClaudeStatusLine {
    /// 存下 rate_limits；name 用来区分多个 Claude 配置目录（claude-<name>.json）
    @discardableResult
    public static func save(_ input: Data, name: String? = nil, dir: String = AIQuota.dropDirectory) -> Bool {
        guard let obj = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any],
              let rl = obj["rate_limits"] as? [String: Any], !rl.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: ["rate_limits": rl], options: [.sortedKeys]) else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let safe = (name ?? "").filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let path = Paths.join(dir, safe.isEmpty ? "claude.json" : "claude-\(safe).json")
        let tmp = path + ".tmp"
        guard fm.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        return rename(tmp, path) == 0
    }

    /// 默认显示的一行
    public static func line(_ input: Data) -> String {
        let obj = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:]
        var parts: [String] = []
        if let m = obj["model"] as? [String: Any], let name = (m["display_name"] as? String) ?? (m["id"] as? String) { parts.append(name) }
        let ws = obj["workspace"] as? [String: Any]
        if let dir = (ws?["current_dir"] as? String) ?? (obj["cwd"] as? String), !dir.isEmpty {
            parts.append((dir as NSString).lastPathComponent)
        }
        if let rl = obj["rate_limits"] as? [String: Any] {
            for def in AIQuota.claudeWindows {
                if let w = rl[def.key] as? [String: Any], let used = AIQuota.number(w["used_percentage"] ?? w["used_percent"]) {
                    parts.append("\(AIQuota.shortLabel(def.minutes)) \(Int(used.rounded()))%")
                }
            }
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 时间

enum AITime {
    /// RFC 3339："2026-12-13T10:22:53.781Z"、"…+08:00"。手写解析：一次扫描几十万行时比 ISO8601DateFormatter 快得多
    static func parse(_ s: String) -> Date? {
        var u = Array(s.utf8)
        guard u.count >= 19, u[4] == 0x2D, u[7] == 0x2D, u[10] == 0x54 || u[10] == 0x20, u[13] == 0x3A, u[16] == 0x3A else {
            return nil
        }
        func num(_ from: Int, _ n: Int) -> Int? {
            var v = 0
            for i in from..<(from + n) {
                let c = u[i]
                guard c >= 0x30, c <= 0x39 else { return nil }
                v = v * 10 + Int(c - 0x30)
            }
            return v
        }
        guard let y = num(0, 4), let mo = num(5, 2), let d = num(8, 2), let h = num(11, 2), let mi = num(14, 2), let sec = num(17, 2),
              (1...12).contains(mo), (1...31).contains(d) else { return nil }
        var i = 19
        var frac = 0.0
        if i < u.count, u[i] == 0x2E {
            i += 1
            var scale = 0.1
            while i < u.count, u[i] >= 0x30, u[i] <= 0x39 {
                frac += Double(u[i] - 0x30) * scale
                scale /= 10
                i += 1
            }
        }
        var offset = 0
        if i < u.count {
            let c = u[i]
            if c == 0x2B || c == 0x2D {   // ±hh:mm
                u.append(contentsOf: [0x30, 0x30, 0x30, 0x30, 0x30])
                guard let oh = num(i + 1, 2) else { return nil }
                let om = u[i + 3] == 0x3A ? (num(i + 4, 2) ?? 0) : (num(i + 3, 2) ?? 0)
                offset = (oh * 3600 + om * 60) * (c == 0x2B ? 1 : -1)
            }
        }
        // 公历日期 → 天数（Howard Hinnant 的 days_from_civil）
        let yy = mo <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        let t = Double(days * 86_400 + h * 3600 + mi * 60 + sec - offset) + frac
        return Date(timeIntervalSince1970: t)
    }

    /// resets_at：秒、毫秒或 RFC 3339
    static func resetsAt(_ v: Any?) -> Date? {
        switch v {
        case let n as NSNumber:
            let x = n.doubleValue
            guard x > 0 else { return nil }
            return Date(timeIntervalSince1970: x > 1e12 ? x / 1000 : x)
        case let s as String:
            if let x = Double(s), x > 0 { return Date(timeIntervalSince1970: x > 1e12 ? x / 1000 : x) }
            return parse(s)
        default:
            return nil
        }
    }
}

/// FNV-1a 64 位哈希（消息去重、稳定 id）
enum Hash {
    static func fnv64(_ s: String) -> UInt64 {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01B3
        }
        return h
    }
}
