import Foundation

// Token 消耗：读 Claude Code（~/.claude/projects/**/*.jsonl）和 Codex（~/.codex/sessions/**/rollout-*.jsonl）的本地会话记录，
// 只取用量数字（模型、输入 / 输出 / 缓存 token、时间），不保存任何对话内容。
//
// 记录可能有十几 GB，所以做成增量账本（Application Support/Dafeiyu/AIUsage/ledger.json）：
//   · 每个文件记住读到的位置，下次只读新追加的部分；文件被替换或变短时从头重读
//   · 按“小时 × 模型”汇总，保留 62 天
//   · Claude：同一条消息流式输出时会写好几行（每个内容块一行，用量相同或递增）——按 message.id + requestId 去重，
//     连续的同一条消息取各项最大值；续聊 / 子代理把旧消息复制到别的文件时，只算第一次见到的（全局去重表 owners.bin）
//   · Codex：新版本每次请求写一条 token_usage_record（带模型、response_id），直接累加；
//     老版本只有 token_count（会话累计），用相邻两次的差值，模型取最近的 turn_context
//   · App 和命令行都会更新账本：用文件锁串行

/// AI 编程工具
public enum AITool: String, Codable, CaseIterable, Sendable {
    case claude, codex
    public var title: String { self == .claude ? "Claude Code" : "Codex" }
}

/// 一组 token 数
public struct TokenCounts: Codable, Hashable, Sendable {
    /// 没命中缓存的输入
    public var input: Int64 = 0
    /// 输出（含推理）
    public var output: Int64 = 0
    /// 写入缓存
    public var cacheWrite: Int64 = 0
    /// 从缓存读取
    public var cacheRead: Int64 = 0
    /// 模型调用次数
    public var requests: Int64 = 0

    public init() {}

    public init(input: Int64, output: Int64, cacheWrite: Int64, cacheRead: Int64, requests: Int64) {
        self.input = input
        self.output = output
        self.cacheWrite = cacheWrite
        self.cacheRead = cacheRead
        self.requests = requests
    }

    public var total: Int64 { input + output + cacheWrite + cacheRead }
    var isZero: Bool { input == 0 && output == 0 && cacheWrite == 0 && cacheRead == 0 && requests == 0 }

    public static func + (a: TokenCounts, b: TokenCounts) -> TokenCounts {
        TokenCounts(input: a.input + b.input, output: a.output + b.output, cacheWrite: a.cacheWrite + b.cacheWrite,
                    cacheRead: a.cacheRead + b.cacheRead, requests: a.requests + b.requests)
    }

    public static func += (a: inout TokenCounts, b: TokenCounts) { a = a + b }

    /// 各项取较大值（流式输出的同一条消息）
    func maxed(_ o: TokenCounts) -> TokenCounts {
        TokenCounts(input: max(input, o.input), output: max(output, o.output), cacheWrite: max(cacheWrite, o.cacheWrite),
                    cacheRead: max(cacheRead, o.cacheRead), requests: max(requests, o.requests))
    }

    func minus(_ o: TokenCounts) -> TokenCounts {
        TokenCounts(input: input - o.input, output: output - o.output, cacheWrite: cacheWrite - o.cacheWrite,
                    cacheRead: cacheRead - o.cacheRead, requests: requests - o.requests)
    }

    // 账本里用短名字，文件小一些
    enum CodingKeys: String, CodingKey { case input = "i", output = "o", cacheWrite = "w", cacheRead = "r", requests = "n" }
}

/// 汇总结果（给界面、小组件、命令行、MCP）
public struct AITokenSummary: Codable, Sendable {
    public struct Split: Codable, Sendable {
        public var claude = TokenCounts()
        public var codex = TokenCounts()
        public var total: TokenCounts { claude + codex }
        public subscript(tool: AITool) -> TokenCounts {
            get { tool == .claude ? claude : codex }
            set { if tool == .claude { claude = newValue } else { codex = newValue } }
        }
    }

    public struct Point: Codable, Sendable, Identifiable {
        /// 这一天（或这一小时）的开始
        public var start: Date
        public var claude: Int64
        public var codex: Int64
        public var total: Int64 { claude + codex }
        public var id: Date { start }
    }

    public struct ModelRow: Codable, Sendable, Identifiable {
        public var tool: AITool
        public var model: String
        public var counts: TokenCounts
        public var id: String { tool.rawValue + "/" + model }
    }

    public var generatedAt: Date
    /// 今天（本地时区）
    public var today = Split()
    /// 最近 7 天（含今天）
    public var week = Split()
    /// 最近 30 天（含今天）
    public var month = Split()
    /// 最近 30 天每天，旧的在前
    public var daily: [Point] = []
    /// 今天每小时（0…23 点）
    public var hourly: [Point] = []
    public var modelsToday: [ModelRow] = []
    public var modelsWeek: [ModelRow] = []
    public var modelsMonth: [ModelRow] = []

    /// 一个项目（会话启动时的工作目录）用了多少
    public struct ProjectRow: Codable, Sendable, Identifiable {
        /// 项目目录；空字符串表示没读到
        public var path: String
        public var claude: TokenCounts
        public var codex: TokenCounts
        /// 按 API 标准价折算（没有价格的模型不算）
        public var cost: Double
        public var total: Int64 { claude.total + codex.total }
        public var id: String { path }
        /// 文件夹名；主目录显示 ~
        public var name: String {
            if path.isEmpty { return "" }
            if path == NSHomeDirectory() { return "~" }
            return (path as NSString).lastPathComponent
        }
    }

    public var projectsToday: [ProjectRow] = []
    public var projectsWeek: [ProjectRow] = []
    public var projectsMonth: [ProjectRow] = []
    /// 找到了哪些工具的记录
    public var tools: [AITool] = []
    /// 跟踪的记录文件数
    public var files: Int = 0
}

/// 增量账本
public final class AITokenLedger: @unchecked Sendable {
    /// 去哪找会话记录
    public struct Roots: Sendable {
        public var claude: [String]
        public var codex: [String]
        public init(claude: [String], codex: [String]) {
            self.claude = claude
            self.codex = codex
        }

        public static var standard: Roots {
            let h = Paths.home
            return Roots(claude: [Paths.join(h, ".claude/projects"), Paths.join(h, ".config/claude/projects")],
                         codex: [Paths.join(h, ".codex/sessions"), Paths.join(h, ".codex/archived_sessions")])
        }
    }

    public let directory: String
    public let roots: Roots
    /// 保留多少天
    public let horizonDays: Int
    private let lock = NSLock()

    /// 要读的超过这么多字节时分两段读（先读最近 36 小时的文件）
    var twoPhaseBytes: Int64 = 256 << 20

    public init(directory: String = Brand.support("AIUsage"), roots: Roots = .standard, horizonDays: Int = 62) {
        self.directory = directory
        self.roots = roots
        self.horizonDays = horizonDays
    }

    var statePath: String { Paths.join(directory, "ledger.json") }
    var ownersPath: String { Paths.join(directory, "owners.bin") }

    /// 读新增的记录、更新账本，返回汇总。第一次要读全部记录（几 GB 时十几秒），progress 报告 0…1；
    /// 要读的很多时先读最近 36 小时改过的文件，读完先用 partial 交出一份汇总（今天的数字已经完整），再读更早的
    public func refresh(now: Date = Date(), calendar: Calendar = .current, progress: ((Double) -> Void)? = nil,
                        partial: ((AITokenSummary) -> Void)? = nil) -> AITokenSummary {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // 和另一个进程（App / 命令行）错开
        let lockFD = open(Paths.join(directory, "ledger.lock"), O_CREAT | O_RDWR, 0o600)
        if lockFD >= 0 { flock(lockFD, LOCK_EX) }
        defer {
            if lockFD >= 0 {
                flock(lockFD, LOCK_UN)
                close(lockFD)
            }
        }
        var state = loadState()
        var owners = loadOwners()
        let horizon = Int32((now.timeIntervalSince1970 - Double(horizonDays) * 86_400) / 3600)
        let changed = update(&state, owners: &owners, now: now, horizonHour: horizon, progress: progress,
                             phase1: partial.map { cb in { cb(Self.summarize($0, now: now, calendar: calendar)) } })
        if changed {
            save(state, owners: owners)
        }
        return Self.summarize(state, now: now, calendar: calendar)
    }

    /// 只读账本汇总，不读新记录（命令行 --cached、快速显示）
    public func cachedSummary(now: Date = Date(), calendar: Calendar = .current) -> AITokenSummary? {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: statePath) else { return nil }
        return Self.summarize(loadState(), now: now, calendar: calendar)
    }

    // MARK: 账本格式

    struct Bucket: Codable {
        /// 第几个小时（Unix 时间 / 3600）
        var h: Int32
        /// 模型
        var m: String
        var c: TokenCounts
    }

    struct FileState: Codable {
        var id: UInt32
        var tool: AITool
        var inode: UInt64
        /// 已经读完的字节数（最后一个完整行之后）
        var offset: Int64
        var gone = false
        var buckets: [Bucket] = []
        // Claude：上一条消息（流式输出时下一行可能还是它）
        var lastKey: UInt64?
        var lastCounts: TokenCounts?
        var lastHour: Int32?
        var lastModel: String?
        // Codex
        var model: String?
        var prevTotals: [Int64]?
        var hasRecords = false
        /// 老版本 Codex：token_count 差值（文件里没有 token_usage_record 时才用）
        var fallback: [Bucket] = []
        /// 会话启动时的工作目录（项目）；"" 表示读过但没找到
        var project: String?
    }

    struct State: Codable {
        var version = 1
        var nextID: UInt32 = 1
        var files: [String: FileState] = [:]
    }

    func loadState() -> State {
        guard let data = FileManager.default.contents(atPath: statePath),
              let s = try? JSONDecoder().decode(State.self, from: data), s.version == 1 else { return State() }
        return s
    }

    /// 消息去重表：每项 12 字节（8 字节消息哈希 + 4 字节文件 id）
    func loadOwners() -> [UInt64: UInt32] {
        guard let data = FileManager.default.contents(atPath: ownersPath), data.count % 12 == 0 else { return [:] }
        var out: [UInt64: UInt32] = [:]
        out.reserveCapacity(data.count / 12)
        data.withUnsafeBytes { raw in
            var i = 0
            while i + 12 <= raw.count {
                let k = raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)
                let v = raw.loadUnaligned(fromByteOffset: i + 8, as: UInt32.self)
                out[UInt64(littleEndian: k)] = UInt32(littleEndian: v)
                i += 12
            }
        }
        return out
    }

    func save(_ state: State, owners: [UInt64: UInt32]) {
        let enc = JSONEncoder()
        if let data = try? enc.encode(state) { write(data, to: statePath) }
        var data = Data(capacity: owners.count * 12)
        for (k, v) in owners {
            withUnsafeBytes(of: k.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        }
        write(data, to: ownersPath)
    }

    private func write(_ data: Data, to path: String) {
        let tmp = path + ".tmp"
        if FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) {
            _ = rename(tmp, path)
        }
    }

    // MARK: 更新

    struct Candidate {
        var path: String
        var tool: AITool
        var inode: UInt64
        var size: Int64
        var modified: Date
    }

    /// 列出要跟踪的记录文件（62 天内改过的）
    func candidates(now: Date) -> [Candidate] {
        let cutoff = now.addingTimeInterval(-Double(horizonDays) * 86_400)
        var out: [Candidate] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        for (tool, dirs) in [(AITool.claude, roots.claude), (AITool.codex, roots.codex)] {
            for dir in dirs {
                guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: keys,
                                                             options: [.skipsHiddenFiles]) else { continue }
                for case let url as URL in e {
                    let name = url.lastPathComponent
                    guard name.hasSuffix(".jsonl"), tool == .claude || name.hasPrefix("rollout-"),
                          let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                          (v.contentModificationDate ?? .distantPast) >= cutoff else { continue }
                    var st = stat()
                    guard stat(url.path, &st) == 0 else { continue }
                    out.append(Candidate(path: url.path, tool: tool, inode: UInt64(st.st_ino), size: Int64(st.st_size),
                                         modified: v.contentModificationDate ?? .distantPast))
                }
            }
        }
        // 旧文件先读：续聊时新文件会复制旧对话，消息算在原来的文件上；顺序固定，结果也固定
        return out.sorted { ($0.modified, $0.path) < ($1.modified, $1.path) }
    }

    /// 返回账本有没有变
    func update(_ state: inout State, owners: inout [UInt64: UInt32], now: Date, horizonHour: Int32,
                progress: ((Double) -> Void)?, phase1: ((State) -> Void)? = nil) -> Bool {
        var changed = false
        let found = candidates(now: now)
        let foundPaths = Set(found.map(\.path))
        // 被移动的文件（Codex 归档）：inode 相同就接着用原来的进度
        var goneByInode: [UInt64: String] = [:]
        for (path, f) in state.files where !foundPaths.contains(path) {
            goneByInode[f.inode] = path
        }
        var todo: [(Candidate, Int64)] = []
        for c in found {
            if state.files[c.path] == nil, let old = goneByInode[c.inode], let moved = state.files[old], moved.tool == c.tool {
                state.files[c.path] = moved
                state.files[old] = nil
                goneByInode[c.inode] = nil
                changed = true
            }
            if var f = state.files[c.path] {
                if f.inode != c.inode || c.size < f.offset {   // 换了文件或变短了：从头读
                    Self.forget(f.id, owners: &owners)
                    f = FileState(id: f.id, tool: c.tool, inode: c.inode, offset: 0)
                    state.files[c.path] = f
                    changed = true
                }
                if f.gone {
                    state.files[c.path]?.gone = false
                    changed = true
                }
                if c.size > f.offset { todo.append((c, c.size - f.offset)) }
            } else {
                state.files[c.path] = FileState(id: state.nextID, tool: c.tool, inode: c.inode, offset: 0)
                state.nextID &+= 1
                todo.append((c, c.size))
                changed = true
            }
        }
        for (path, f) in state.files where !foundPaths.contains(path) && !f.gone {
            state.files[path]?.gone = true
            changed = true
        }
        // 项目：只读文件开头（老账本里的文件第一次补上）
        for c in found where state.files[c.path]?.project == nil {
            state.files[c.path]?.project = Self.projectDirectory(path: c.path, tool: c.tool)
            changed = true
        }
        // 读新内容。要读的很多（第一次）时先读最近 36 小时的文件，读完先交出一份汇总
        let totalBytes = max(1, todo.reduce(Int64(0)) { $0 + $1.1 })
        var doneBytes: Int64 = 0
        var lastReport = Date.distantPast
        var phases = [todo]
        if phase1 != nil, totalBytes > twoPhaseBytes {
            let recentCutoff = now.addingTimeInterval(-36 * 3600)
            let recent = todo.filter { $0.0.modified >= recentCutoff }
            if !recent.isEmpty && recent.count < todo.count {
                phases = [recent, todo.filter { $0.0.modified < recentCutoff }]
            }
        }
        for (i, list) in phases.enumerated() {
            if i == 1 { phase1?(state) }
            for (c, bytes) in list {
                guard var f = state.files[c.path] else { continue }
                scan(path: c.path, file: &f, owners: &owners, horizonHour: horizonHour) { read in
                    guard let progress else { return }
                    let now = Date()
                    if now.timeIntervalSince(lastReport) > 0.2 {
                        lastReport = now
                        progress(Double(doneBytes + read) / Double(totalBytes))
                    }
                }
                state.files[c.path] = f
                doneBytes += bytes
                changed = true
            }
        }
        progress?(1)
        // 清理：过期的桶；已经不存在、也没有桶的文件
        for (path, f) in state.files {
            var g = f
            g.buckets.removeAll { $0.h < horizonHour }
            g.fallback.removeAll { $0.h < horizonHour }
            if g.buckets.count != f.buckets.count || g.fallback.count != f.fallback.count {
                state.files[path] = g
                changed = true
            }
            if g.gone && g.buckets.isEmpty && g.fallback.isEmpty {
                state.files[path] = nil
                Self.forget(g.id, owners: &owners)
                changed = true
            }
        }
        return changed
    }

    static func forget(_ id: UInt32, owners: inout [UInt64: UInt32]) {
        let keys = owners.compactMap { $0.value == id ? $0.key : nil }
        for k in keys { owners[k] = nil }
    }

    // MARK: 项目

    /// 会话的项目目录：Codex 看开头的 session_meta，Claude Code 看第一条带 cwd 的记录。最多读开头 256 KB，找不到返回 ""
    static func projectDirectory(path: String, tool: AITool) -> String {
        guard let fh = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? fh.close() }
        var data = Data()
        var start = 0
        while data.count < 256 << 10, let chunk = try? fh.read(upToCount: 16 << 10), !chunk.isEmpty {
            data.append(chunk)
            // 只看完整的行
            while let nl = data[start...].firstIndex(of: 0x0A) {
                let line = data[start..<nl]
                start = nl + 1
                let marker = tool == .codex ? Data("\"session_meta\"".utf8) : Data("\"cwd\"".utf8)
                guard line.range(of: marker) != nil,
                      let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                let cwd = tool == .codex ? (obj["payload"] as? [String: Any])?["cwd"] as? String : obj["cwd"] as? String
                if let cwd, !cwd.isEmpty { return cwd }
            }
        }
        return ""
    }

    // MARK: 读一个文件

    /// 从上次的位置读到最后一个完整行
    func scan(path: String, file f: inout FileState, owners: inout [UInt64: UInt32], horizonHour: Int32,
              progress: (Int64) -> Void) {
        guard let fh = FileHandle(forReadingAtPath: path) else { return }
        defer { try? fh.close() }
        do { try fh.seek(toOffset: UInt64(f.offset)) } catch { return }
        var acc = BucketAccumulator(f.buckets, f.fallback)
        var pending = Data()
        var consumed = f.offset
        var read: Int64 = 0
        while let chunk = try? fh.read(upToCount: 4 << 20), !chunk.isEmpty {
            read += Int64(chunk.count)
            pending.append(chunk)
            let used: Int = pending.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return 0 }
                var start = 0
                while start < raw.count, let nl = memchr(base + start, 0x0A, raw.count - start) {
                    let len = base.distance(to: UnsafeRawPointer(nl)) - start
                    if len > 0 {
                        let line = UnsafeRawBufferPointer(start: base + start, count: len)
                        if f.tool == .claude {
                            claudeLine(line, file: &f, owners: &owners, acc: &acc, horizonHour: horizonHour)
                        } else {
                            codexLine(line, file: &f, owners: &owners, acc: &acc, horizonHour: horizonHour)
                        }
                    }
                    start += len + 1
                }
                return start
            }
            consumed += Int64(used)
            if used > 0 { pending.removeSubrange(0..<used) }
            progress(read)
        }
        f.offset = consumed   // 没有换行结尾的最后一行（还在写）留到下次
        f.buckets = acc.main.map { Bucket(h: $0.key.hour, m: $0.key.model, c: $0.value) }.sorted { ($0.h, $0.m) < ($1.h, $1.m) }
        f.fallback = acc.fallback.map { Bucket(h: $0.key.hour, m: $0.key.model, c: $0.value) }.sorted { ($0.h, $0.m) < ($1.h, $1.m) }
    }

    struct BucketKey: Hashable {
        var hour: Int32
        var model: String
    }

    struct BucketAccumulator {
        var main: [BucketKey: TokenCounts] = [:]
        var fallback: [BucketKey: TokenCounts] = [:]
        init(_ main: [Bucket], _ fallback: [Bucket]) {
            for b in main { self.main[BucketKey(hour: b.h, model: b.m), default: TokenCounts()] += b.c }
            for b in fallback { self.fallback[BucketKey(hour: b.h, model: b.m), default: TokenCounts()] += b.c }
        }
    }

    static func contains(_ line: UnsafeRawBufferPointer, _ needle: StaticString, within limit: Int = .max) -> Bool {
        guard let base = line.baseAddress else { return false }
        return needle.withUTF8Buffer { n in
            memmem(base, min(line.count, limit), n.baseAddress!, n.count) != nil
        }
    }

    static func json(_ line: UnsafeRawBufferPointer) -> [String: Any]? {
        guard let base = line.baseAddress else { return nil }
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: line.count, deallocator: .none)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func int(_ v: Any?) -> Int64 { (v as? NSNumber)?.int64Value ?? 0 }

    static func hour(_ timestamp: Any?) -> Int32? {
        guard let s = timestamp as? String, let d = AITime.parse(s) else { return nil }
        return Int32((d.timeIntervalSince1970 / 3600).rounded(.down))
    }

    // MARK: Claude Code

    func claudeLine(_ line: UnsafeRawBufferPointer, file f: inout FileState, owners: inout [UInt64: UInt32],
                    acc: inout BucketAccumulator, horizonHour: Int32) {
        guard Self.contains(line, "\"usage\""), Self.contains(line, "\"assistant\""),
              let obj = Self.json(line), obj["type"] as? String == "assistant",
              let msg = obj["message"] as? [String: Any], let usage = msg["usage"] as? [String: Any],
              let hour = Self.hour(obj["timestamp"]) else { return }
        let model = (msg["model"] as? String) ?? ""
        if model == "<synthetic>" { return }   // Claude Code 自己生成的提示，不是模型调用
        let counts = TokenCounts(input: Self.int(usage["input_tokens"]), output: Self.int(usage["output_tokens"]),
                                 cacheWrite: Self.int(usage["cache_creation_input_tokens"]),
                                 cacheRead: Self.int(usage["cache_read_input_tokens"]), requests: 1)
        let keyText: String?
        if let id = msg["id"] as? String, let req = obj["requestId"] as? String {
            keyText = id + ":" + req
        } else {
            keyText = (msg["id"] as? String) ?? (obj["uuid"] as? String)
        }
        guard let keyText else {
            if hour >= horizonHour { acc.main[BucketKey(hour: hour, model: model), default: TokenCounts()] += counts }
            return
        }
        let key = Hash.fnv64(keyText)
        if let owner = owners[key] {
            // 同一条消息流式输出的下一行：只补上增加的部分；别处复制过来的旧消息不再算
            if owner == f.id, f.lastKey == key, let last = f.lastCounts, let h = f.lastHour, let m = f.lastModel {
                let merged = last.maxed(counts)
                let delta = merged.minus(last)
                if !delta.isZero {
                    if h >= horizonHour { acc.main[BucketKey(hour: h, model: m), default: TokenCounts()] += delta }
                    f.lastCounts = merged
                }
            }
            return
        }
        owners[key] = f.id
        if hour >= horizonHour { acc.main[BucketKey(hour: hour, model: model), default: TokenCounts()] += counts }
        f.lastKey = key
        f.lastCounts = counts
        f.lastHour = hour
        f.lastModel = model
    }

    // MARK: Codex

    static let codexTotalFields = ["input_tokens", "cached_input_tokens", "cache_write_input_tokens", "output_tokens"]

    /// Codex 的 input_tokens 包含命中缓存的部分
    static func codexCounts(_ u: [String: Any], requests: Int64) -> TokenCounts {
        let input = int(u["input_tokens"]), cached = int(u["cached_input_tokens"]), written = int(u["cache_write_input_tokens"])
        return TokenCounts(input: max(0, input - cached - written), output: int(u["output_tokens"]), cacheWrite: written,
                           cacheRead: cached, requests: requests)
    }

    func codexLine(_ line: UnsafeRawBufferPointer, file f: inout FileState, owners: inout [UInt64: UInt32],
                   acc: inout BucketAccumulator, horizonHour: Int32) {
        // 事件类型都写在每行的开头，只看前 256 字节，省得解析几 MB 的工具输出
        if Self.contains(line, "\"token_usage_record\"", within: 256) {
            guard let obj = Self.json(line), obj["type"] as? String == "token_usage_record",
                  let p = obj["payload"] as? [String: Any], let usage = p["usage"] as? [String: Any],
                  let hour = Self.hour(obj["timestamp"]) else { return }
            f.hasRecords = true
            if let rid = p["response_id"] as? String {
                let key = Hash.fnv64("codex:" + rid)
                if owners[key] != nil { return }
                owners[key] = f.id
            }
            let model = (p["model"] as? String) ?? f.model ?? "codex"
            if hour >= horizonHour { acc.main[BucketKey(hour: hour, model: model), default: TokenCounts()] += Self.codexCounts(usage, requests: 1) }
        } else if Self.contains(line, "\"turn_context\"", within: 256) {
            guard let obj = Self.json(line), obj["type"] as? String == "turn_context",
                  let p = obj["payload"] as? [String: Any], let model = p["model"] as? String, !model.isEmpty else { return }
            f.model = model
        } else if Self.contains(line, "\"token_count\"", within: 256) {
            guard let obj = Self.json(line), let p = obj["payload"] as? [String: Any], p["type"] as? String == "token_count",
                  let info = p["info"] as? [String: Any], let total = info["total_token_usage"] as? [String: Any],
                  let hour = Self.hour(obj["timestamp"]) else { return }
            let cur = Self.codexTotalFields.map { Self.int(total[$0]) }
            let delta: [Int64]
            if let prev = f.prevTotals, prev.count == cur.count, !zip(cur, prev).contains(where: { $0 < $1 }) {
                delta = zip(cur, prev).map { $0 - $1 }
            } else {
                delta = cur   // 第一次，或会话重新开始
            }
            f.prevTotals = cur
            guard delta.contains(where: { $0 > 0 }) else { return }
            var u: [String: Any] = [:]
            for (k, v) in zip(Self.codexTotalFields, delta) { u[k] = NSNumber(value: v) }
            if hour >= horizonHour {
                acc.fallback[BucketKey(hour: hour, model: f.model ?? "codex"), default: TokenCounts()] += Self.codexCounts(u, requests: 1)
            }
        }
    }

    // MARK: 汇总

    static func summarize(_ state: State, now: Date, calendar: Calendar) -> AITokenSummary {
        var s = AITokenSummary(generatedAt: now)
        let todayStart = calendar.startOfDay(for: now)
        let dayStarts: [Date] = (0..<30).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: todayStart) }
        var daily = Array(repeating: (Int64(0), Int64(0)), count: 30)
        var hourly = Array(repeating: (Int64(0), Int64(0)), count: 24)
        var models: [[String: TokenCounts]] = [[:], [:], [:]]   // 今天、7 天、30 天，key 是 "tool/model"
        var tools = Set<AITool>()
        var dayCache: [Int32: Int] = [:]   // 小时 → 第几天（0 是 29 天前，29 是今天，-1 是更早）
        // 项目：今天、7 天、30 天
        var projects: [[String: AITokenSummary.ProjectRow]] = [[:], [:], [:]]
        let prices = AIPricing.table()
        var priceCache: [String: ModelPrice?] = [:]
        for f in state.files.values {
            tools.insert(f.tool)
            let buckets = f.tool == .codex && !f.hasRecords ? f.fallback : f.buckets
            let project = f.project ?? ""
            for b in buckets {
                let index: Int
                if let i = dayCache[b.h] {
                    index = i
                } else {
                    let start = calendar.startOfDay(for: Date(timeIntervalSince1970: Double(b.h) * 3600))
                    index = dayStarts.firstIndex(of: start) ?? -1
                    dayCache[b.h] = index
                }
                guard index >= 0 else { continue }
                let total = b.c.total
                if f.tool == .claude { daily[index].0 += total } else { daily[index].1 += total }
                let price: ModelPrice?
                if let cached = priceCache[b.m] {
                    price = cached
                } else {
                    price = AIPricing.price(for: b.m, in: prices)
                    priceCache[b.m] = price
                }
                let cost = price.map { AIPricing.cost(b.c, $0) } ?? 0
                for r in (index == 29 ? [0, 1, 2] : index >= 23 ? [1, 2] : [2]) {
                    var row = projects[r][project] ?? AITokenSummary.ProjectRow(path: project, claude: TokenCounts(), codex: TokenCounts(), cost: 0)
                    if f.tool == .claude { row.claude += b.c } else { row.codex += b.c }
                    row.cost += cost
                    projects[r][project] = row
                }
                let key = f.tool.rawValue + "/" + b.m
                models[2][key, default: TokenCounts()] += b.c
                s.month[f.tool] += b.c
                if index >= 23 {
                    s.week[f.tool] += b.c
                    models[1][key, default: TokenCounts()] += b.c
                }
                if index == 29 {
                    s.today[f.tool] += b.c
                    models[0][key, default: TokenCounts()] += b.c
                    let hr = calendar.component(.hour, from: Date(timeIntervalSince1970: Double(b.h) * 3600))
                    if f.tool == .claude { hourly[hr].0 += total } else { hourly[hr].1 += total }
                }
            }
        }
        s.daily = zip(dayStarts, daily).map { AITokenSummary.Point(start: $0, claude: $1.0, codex: $1.1) }
        s.hourly = hourly.enumerated().map { i, v in
            AITokenSummary.Point(start: calendar.date(byAdding: .hour, value: i, to: todayStart) ?? todayStart, claude: v.0, codex: v.1)
        }
        func rows(_ m: [String: TokenCounts]) -> [AITokenSummary.ModelRow] {
            m.compactMap { key, c in
                let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
                guard let tool = AITool(rawValue: parts[0]), c.total > 0 else { return nil }
                return AITokenSummary.ModelRow(tool: tool, model: parts.count > 1 ? parts[1] : "", counts: c)
            }.sorted { $0.counts.total > $1.counts.total }
        }
        s.modelsToday = rows(models[0])
        s.modelsWeek = rows(models[1])
        s.modelsMonth = rows(models[2])
        func projectRows(_ m: [String: AITokenSummary.ProjectRow]) -> [AITokenSummary.ProjectRow] {
            m.values.filter { $0.total > 0 }.sorted { ($0.total, $1.path) > ($1.total, $0.path) }
        }
        s.projectsToday = projectRows(projects[0])
        s.projectsWeek = projectRows(projects[1])
        s.projectsMonth = projectRows(projects[2])
        s.tools = AITool.allCases.filter { tools.contains($0) }
        s.files = state.files.count
        return s
    }
}

// MARK: - 显示

public enum TokenFormat {
    /// 1.2 亿 / 3,456 万 / 8,900（中文）；1.2B / 34.6M / 8.9K（英文）
    /// 中英文都用 K / M / B / T（和各家用量页、账单的写法一致）：151K、960M、4.36B
    public static func short(_ n: Int64) -> String {
        let v = Double(n)
        switch abs(v) {
        case 1e12...: return trim(v / 1e12) + "T"
        case 1e9...: return trim(v / 1e9) + "B"
        case 1e6...: return trim(v / 1e6) + "M"
        case 1e3...: return trim(v / 1e3) + "K"
        default: return "\(n)"
        }
    }

    /// 三位一组：1,234,567
    public static func grouped(_ n: Int64) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.groupingSeparator = ","
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    /// 最多三位有效数字：1.23 / 12.3 / 123
    static func trim(_ v: Double) -> String {
        let a = abs(v)
        let s = a >= 100 ? String(format: "%.0f", v) : a >= 10 ? String(format: "%.1f", v) : String(format: "%.2f", v)
        guard s.contains(".") else { return s }
        var t = s
        while t.hasSuffix("0") { t.removeLast() }
        if t.hasSuffix(".") { t.removeLast() }
        return t
    }

    /// claude-opus-5-5 → Opus 5.5，claude-sonnet-4-5-20250929 → Sonnet 4.5；其他模型名原样
    public static func modelName(_ id: String) -> String {
        guard id.hasPrefix("claude-") else { return id.isEmpty ? "?" : id }
        let parts = id.dropFirst("claude-".count).split(separator: "-").map(String.init)
        guard let family = parts.first, !family.isEmpty, family.first!.isLetter else { return id }
        let version = parts.dropFirst().prefix { $0.count <= 2 && Int($0) != nil }
        let name = family.prefix(1).uppercased() + family.dropFirst()
        return version.isEmpty ? name : name + " " + version.joined(separator: ".")
    }
}
