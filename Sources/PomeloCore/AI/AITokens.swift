import Foundation

// Token 消耗：读 Claude Code（~/.claude/projects/**/*.jsonl）、Codex（~/.codex/sessions/**/rollout-*.jsonl）和
// Antigravity CLI（~/.gemini/antigravity-cli/brain/<会话>/.system_generated/logs/transcript_full.jsonl）的本地会话记录，
// 只取用量数字（模型、输入 / 输出 / 缓存 token、时间），不保存任何对话内容。
//
// 记录可能有十几 GB，所以做成增量账本（Application Support/Dafeiyu/AIUsage/ledger.json）：
//   · 每个文件记住读到的位置，下次只读新追加的部分；文件被替换或变短时从头重读
//   · 按“小时 × 模型”汇总，保留 62 天
//   · Claude：同一条消息流式输出时会写好几行（每个内容块一行，用量相同或递增）——按 message.id + requestId 去重，
//     连续的同一条消息取各项最大值；续聊 / 子代理把旧消息复制到别的文件时，只算第一次见到的（全局去重表 owners.bin）
//   · Codex：新版本每次请求写一条 token_usage_record（带模型、response_id），直接累加；
//     老版本只有 token_count（会话累计），用相邻两次的差值，模型取最近的 turn_context
//   · Antigravity：一步一行，模型调用那一行直接带这次的用量，逐行累加（不同会话之间没有重复的行，不用去重表）。
//     它的账本单独放在 ledger-antigravity.json：老版本的程序（还开着的命令行 / MCP 进程）不认识这个工具，
//     让它在 ledger.json 里读到就会把整本账当成坏的重来
//   · App 和命令行都会更新账本：用文件锁串行

/// AI 编程工具
public enum AITool: String, Codable, CaseIterable, Sendable {
    case claude, codex
    /// Antigravity CLI（agy）：Google 的编程助手，跑的是 Gemini（也能选 Claude）
    case antigravity

    public var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    /// 账本单独放一个文件的工具（老版本不认识它们）
    var isSeparate: Bool { self == .antigravity }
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
        public var antigravity = TokenCounts()
        public var total: TokenCounts { claude + codex + antigravity }
        public subscript(tool: AITool) -> TokenCounts {
            get {
                switch tool {
                case .claude: return claude
                case .codex: return codex
                case .antigravity: return antigravity
                }
            }
            set {
                switch tool {
                case .claude: claude = newValue
                case .codex: codex = newValue
                case .antigravity: antigravity = newValue
                }
            }
        }
    }

    public struct Point: Codable, Sendable, Identifiable {
        /// 这一天（或这一小时）的开始
        public var start: Date
        public var claude: Int64
        public var codex: Int64
        public var antigravity: Int64 = 0
        public var total: Int64 { claude + codex + antigravity }
        public var id: Date { start }
        public subscript(tool: AITool) -> Int64 {
            switch tool {
            case .claude: return claude
            case .codex: return codex
            case .antigravity: return antigravity
            }
        }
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
        public var antigravity = TokenCounts()
        /// 按 API 标准价折算（没有价格的模型不算）
        public var cost: Double
        /// 用的模型没有价格、没折算进 cost 的 token 数
        public var unpricedTokens: Int64 = 0
        public var total: Int64 { claude.total + codex.total + antigravity.total }
        public var id: String { path }
        /// 列表里显示的费用：一分钱都没折算出来、又有没价格的用量时是“—”（不是 $0）
        public var costText: String { cost <= 0 && unpricedTokens > 0 ? "—" : CostFormat.usd(cost) }
        public subscript(tool: AITool) -> TokenCounts {
            switch tool {
            case .claude: return claude
            case .codex: return codex
            case .antigravity: return antigravity
            }
        }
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

    /// 界面、命令行里分开列出的工具：Claude Code、Codex 一直列；Antigravity 只在找到过它的记录时列
    public var listedTools: [AITool] {
        AITool.allCases.filter { $0 == .claude || $0 == .codex || tools.contains($0) }
    }
}

// 老版本输出的汇总里没有 antigravity 这一项：读的时候当 0（写在扩展里，原来的逐项初始化方法还在）
extension AITokenSummary.Split {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        claude = try c.decodeIfPresent(TokenCounts.self, forKey: .claude) ?? TokenCounts()
        codex = try c.decodeIfPresent(TokenCounts.self, forKey: .codex) ?? TokenCounts()
        antigravity = try c.decodeIfPresent(TokenCounts.self, forKey: .antigravity) ?? TokenCounts()
    }
}

extension AITokenSummary.Point {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(start: try c.decode(Date.self, forKey: .start), claude: try c.decode(Int64.self, forKey: .claude),
                  codex: try c.decode(Int64.self, forKey: .codex),
                  antigravity: try c.decodeIfPresent(Int64.self, forKey: .antigravity) ?? 0)
    }
}

extension AITokenSummary.ProjectRow {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(path: try c.decode(String.self, forKey: .path), claude: try c.decode(TokenCounts.self, forKey: .claude),
                  codex: try c.decode(TokenCounts.self, forKey: .codex),
                  antigravity: try c.decodeIfPresent(TokenCounts.self, forKey: .antigravity) ?? TokenCounts(),
                  cost: try c.decode(Double.self, forKey: .cost),
                  unpricedTokens: try c.decodeIfPresent(Int64.self, forKey: .unpricedTokens) ?? 0)
    }
}

/// 会话记录目录的一次列举：某个目录下面所有的 .jsonl 文件，连同文件号、大小、修改时间（只到秒）。
///
/// 用 getattrlistbulk 一个目录一次系统调用地列（以前用 FileManager 的枚举，每个文件一个 URL 和一份属性字典）。
/// 同一轮里额度（要找最近的几个 Codex 会话）和 token 账本（要全部会话）都要列 ~/.codex/sessions：
/// 把同一个对象传给两边就只列一次。用完就丢——它不会自己发现后来的变化。
public final class AISessionListing: @unchecked Sendable {
    public struct File: Sendable {
        /// 完整路径。和 FileManager 的目录枚举给出的一样：上级目录里的符号链接已经解开（/var → /private/var）
        public let path: String
        public let name: String
        public let fileID: UInt64
        /// 列目录时报的大小（一般就是文件长度）
        public let size: Int64
        /// 修改时间，只到秒：整秒 ≤ 真实的修改时间 < 整秒 + 1
        public let modifiedSeconds: Int
    }

    private let lock = NSLock()
    private var cache: [String: (files: [File], at: UInt64)] = [:]
    /// 真的去列了几次（测试用）
    private(set) var listCount = 0

    public init() {}

    /// root 下面所有的 .jsonl 普通文件。不进隐藏目录、不跟符号链接；root 不存在、不是目录或者本身是符号链接时为空
    /// （都和以前 FileManager 枚举的结果一样）。maxAge：这份列举超过这么多秒就重新列
    public func files(under root: String, maxAge: TimeInterval = .infinity) -> [File] {
        guard let base = Self.canonical(root) else { return [] }
        lock.lock()
        defer { lock.unlock() }
        let now = DispatchTime.now().uptimeNanoseconds
        if let c = cache[base], Double(now &- c.at) / 1e9 <= maxAge { return c.files }
        let files = Self.list(base)
        listCount += 1
        cache[base] = (files, now)
        return files
    }

    /// 目录的规范路径；不是目录、或者最后一段是符号链接时为 nil
    static func canonical(_ root: String) -> String? {
        var path = root
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    static func list(_ base: String) -> [File] {
        var out: [File] = []
        let reader = BulkDirectoryReader(bufferSize: 64 << 10)
        var stack = [base]
        while let dir = stack.popLast() {
            let prefix = dir == "/" ? "/" : dir + "/"
            reader.forEach(dir) { e in
                guard !e.isHidden else { return }
                switch e.kind {
                case .directory:
                    stack.append(prefix + e.name)
                case .file:
                    guard e.name.hasSuffix(".jsonl") else { return }
                    out.append(File(path: prefix + e.name, name: e.name, fileID: e.fileID, size: e.logicalSize,
                                    modifiedSeconds: Int(e.modificationTime)))
                default:
                    break
                }
            }
        }
        return out
    }

    // MARK: Antigravity

    /// 会话目录里记录文件的位置
    static let antigravityTranscript = ".system_generated/logs/transcript_full.jsonl"

    /// Antigravity CLI 的会话记录：root（…/antigravity-cli/brain）下面每个会话一个目录，记录在
    /// <会话>/.system_generated/logs/transcript_full.jsonl——藏在隐藏目录里，上面那种列法进不去，所以一个会话 lstat 一次。
    ///
    /// 会话目录可以是符号链接（把旧会话挪到别的盘、再链回来的做法）：只跟这一层，而且链接指向的地方要在本地卷上。
    /// 给出的路径是 brain 下面的名字、不解开链接——会话挪到别的盘以后还是同一个路径
    public func antigravityTranscripts(under root: String, maxAge: TimeInterval = .infinity) -> [File] {
        guard let base = Self.canonical(root) else { return [] }
        let key = "antigravity\u{0}" + base
        lock.lock()
        defer { lock.unlock() }
        let now = DispatchTime.now().uptimeNanoseconds
        if let c = cache[key], Double(now &- c.at) / 1e9 <= maxAge { return c.files }
        let files = Self.listAntigravity(base)
        listCount += 1
        cache[key] = (files, now)
        return files
    }

    static func listAntigravity(_ base: String) -> [File] {
        var sessions: [(name: String, isLink: Bool)] = []
        BulkDirectoryReader(bufferSize: 64 << 10).forEach(base) { e in
            guard !e.isHidden else { return }
            if e.kind == .directory {
                sessions.append((e.name, false))
            } else if e.kind == .symlink {
                sessions.append((e.name, true))
            }
        }
        var out: [File] = []
        out.reserveCapacity(sessions.count)
        var mounts: [(path: String, isLocal: Bool)]?
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        for s in sessions {
            let dir = base + "/" + s.name
            if s.isLink {
                // 链到哪去了：只看链接里写的路径落在哪个卷上，不去碰目标
                let n = readlink(dir, &buffer, Int(PATH_MAX))
                guard n > 0 else { continue }
                buffer[n] = 0
                var target = String(cString: buffer)
                if !target.hasPrefix("/") { target = base + "/" + target }
                if mounts == nil { mounts = Volumes.mountPoints() }
                guard Volumes.isOnLocalVolume(target, mounts: mounts ?? []) else { continue }
            }
            let path = dir + "/" + antigravityTranscript
            var st = stat()
            guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            out.append(File(path: path, name: "transcript_full.jsonl", fileID: UInt64(st.st_ino), size: Int64(st.st_size),
                            modifiedSeconds: Int(st.st_mtimespec.tv_sec)))
        }
        return out
    }

    /// stat 的修改时间 → Date（和 FileManager 给的 contentModificationDate 同一种换算）
    static func date(_ ts: timespec) -> Date {
        Date(timeIntervalSinceReferenceDate: Double(ts.tv_sec) - 978_307_200 + 1.0e-9 * Double(ts.tv_nsec))
    }
}

/// 读一行记录时消息去重表要会的两件事
protocol AIMessageOwners: AnyObject {
    /// 这条消息最先是在哪个文件里见到的
    func owner(of key: UInt64) -> UInt32?
    /// 记下：这条消息第一次出现在这个文件里（调用前已经确认过表里没有它）
    func claim(_ key: UInt64, for id: UInt32)
}

/// 消息去重表（owners.bin）：消息哈希 → 第一次见到它的文件 id。每项 12 字节（8 字节哈希 + 4 字节文件 id，小端），
/// 项与项之间没有顺序。文件格式和以前一样，老版本（每次整个读进来、整个重写）照样能读能写。
///
///   · 用到才读：这一轮没有新的 Claude / Codex 请求记录要去重，就不读这个文件（十万条消息时是 1 MB 多）
///   · 读进来以后留在内存里；下一轮先看文件是不是还是自己上次看到的那份（文件号、大小、修改时间），不是就丢掉重读
///   · 只多了新消息：把新的几项接在文件后面（一次 write）。只有删过东西（forget）才整个重写
///   · 文件结尾有写到一半的一项（不是 12 的整数倍）：截掉。老版本读到这样的文件会把整张表当成空的
///
/// 所有方法都要在拿着账本的文件锁时调用。
final class AIOwnerTable: AIMessageOwners {
    static let recordSize = 12

    let path: String
    private var map: [UInt64: UInt32]?
    /// 内存里这份对应的文件（nil：读的时候文件不存在）
    private var stamp: FileStamp?
    /// 这一轮新认领的项，还没写进文件
    private var pending: [UInt8] = []
    /// 删过东西、或者文件和内存里的对不上：下次整个重写
    private var rewrite = false
    // 测试用：读了几次、接了几次、整个重写了几次
    private(set) var loads = 0
    private(set) var appends = 0
    private(set) var rewrites = 0

    init(path: String) { self.path = path }

    var isLoaded: Bool { map != nil }
    var count: Int? { map?.count }

    /// 一轮更新开始
    func begin() {
        pending.removeAll(keepingCapacity: true)
        var now = FileStamp.current(path)
        if let s = now, !s.isDirectory, s.size % Int64(Self.recordSize) != 0 {
            _ = truncate(path, s.size - s.size % Int64(Self.recordSize))
            now = FileStamp.current(path)
        }
        if map != nil, now != stamp { drop() }
    }

    /// 放掉内存里的表（下次用到再读）
    func drop() {
        map = nil
        stamp = nil
        rewrite = false
        pending.removeAll()
    }

    /// 账本里一个 Claude / Codex 文件都没有（第一次用，或者 ledger.json 丢了、坏了要从头读）：表里剩下的认领全部作废。
    /// 不清掉的话，文件 id 重新从 1 发，每条消息都会被当成“别的文件已经算过”，从头读出来的数字几乎是 0
    func reset() {
        drop()
        if let s = FileStamp.current(path), !s.isDirectory, s.size > 0 { _ = truncate(path, 0) }
    }

    func owner(of key: UInt64) -> UInt32? {
        if map == nil { load() }
        return map![key]
    }

    func claim(_ key: UInt64, for id: UInt32) {
        if map == nil { load() }
        map![key] = id
        withUnsafeBytes(of: key.littleEndian) { pending.append(contentsOf: $0) }
        withUnsafeBytes(of: id.littleEndian) { pending.append(contentsOf: $0) }
    }

    /// 去掉这些文件认领过的消息（文件被换掉 / 变短了要从头重读，或者文件已经没了）。不管几个文件都只扫一遍表
    func forget(_ ids: Set<UInt32>) {
        guard !ids.isEmpty else { return }
        if map == nil { load() }
        let before = map!.count
        map = map!.filter { !ids.contains($0.value) }
        if map!.count != before { rewrite = true }
    }

    /// 写回文件。返回 false：没写成（内存里的表留着，下一轮整个重写）
    @discardableResult
    func commit() -> Bool {
        guard let map else {
            pending.removeAll(keepingCapacity: true)
            return true   // 这一轮没用到去重表，文件不动
        }
        // 文件不是读进来时的那份了（被删了、被别的程序换了）：按内存里的整个重写
        if FileStamp.current(path) != stamp { rewrite = true }
        if rewrite {
            var data = Data(capacity: map.count * Self.recordSize)
            for (k, v) in map {
                withUnsafeBytes(of: k.littleEndian) { data.append(contentsOf: $0) }
                withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
            }
            let tmp = path + ".tmp"
            guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]),
                  rename(tmp, path) == 0 else { return false }
            rewrite = false
            rewrites += 1
            pending.removeAll(keepingCapacity: true)
            stamp = FileStamp.current(path)
            return true
        }
        guard !pending.isEmpty else { return true }
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            rewrite = true
            return false
        }
        let start = lseek(fd, 0, SEEK_END)
        var written = 0
        let total = pending.count
        pending.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while written < total {
                let n = write(fd, base + written, total - written)
                if n > 0 { written += n } else if n < 0, errno == EINTR { continue } else { break }
            }
        }
        let ok = written == total
        // 没写全（磁盘满了）：退回到原来的长度，文件里不留半项；下一轮整个重写
        if !ok {
            if start >= 0 { _ = ftruncate(fd, start) }
            rewrite = true
        }
        close(fd)
        pending.removeAll(keepingCapacity: true)
        stamp = FileStamp.current(path)
        if ok { appends += 1 }
        return ok
    }

    private func load() {
        loads += 1
        var out: [UInt64: UInt32] = [:]
        if let data = FileManager.default.contents(atPath: path) {
            let n = data.count / Self.recordSize
            out.reserveCapacity(n)
            data.withUnsafeBytes { raw in
                for i in 0..<n {
                    let k = raw.loadUnaligned(fromByteOffset: i * Self.recordSize, as: UInt64.self)
                    let v = raw.loadUnaligned(fromByteOffset: i * Self.recordSize + 8, as: UInt32.self)
                    out[UInt64(littleEndian: k)] = UInt32(littleEndian: v)
                }
            }
            // 结尾多出来的半项不要（begin 里已经截过，这里只是以防万一）
            if data.count % Self.recordSize != 0 { rewrite = true }
        }
        map = out
        stamp = FileStamp.current(path)
    }
}

/// 增量账本
public final class AITokenLedger: @unchecked Sendable {
    /// 去哪找会话记录
    public struct Roots: Sendable {
        public var claude: [String]
        public var codex: [String]
        /// Antigravity CLI 的 brain 目录（每个会话一个子目录）。会话的工作目录从它旁边的 conversation_summaries.db 里查
        public var antigravity: [String]
        public init(claude: [String], codex: [String], antigravity: [String] = []) {
            self.claude = claude
            self.codex = codex
            self.antigravity = antigravity
        }

        public static var standard: Roots {
            let h = Paths.home
            return Roots(claude: [Paths.join(h, ".claude/projects"), Paths.join(h, ".config/claude/projects")],
                         codex: [Paths.join(h, ".codex/sessions"), Paths.join(h, ".codex/archived_sessions")],
                         antigravity: [Paths.join(h, ".gemini/antigravity-cli/brain")])
        }
    }

    public let directory: String
    public let roots: Roots
    /// 保留多少天
    public let horizonDays: Int
    private let lock = NSLock()
    /// 上次解码好的账本，和它对应的两个账本文件（文件号 + 大小 + 修改时间；还没有这个文件时是 nil）。
    /// 一直开着的 App 不用每次重新解码几百 KB 的 JSON；每一轮在拿到文件锁以后核对，文件被别的进程（命令行、MCP）换过就重新读
    private var memory: (state: State, main: FileStamp?, separate: FileStamp?)?
    private let owners: AIOwnerTable
    /// 解码了几次 ledger.json（测试用）
    private(set) var stateLoads = 0

    /// 要读的超过这么多字节时分两段读（先读最近 36 小时的文件）
    var twoPhaseBytes: Int64 = 256 << 20

    public init(directory: String = Brand.support("AIUsage"), roots: Roots = .standard, horizonDays: Int = 62) {
        self.directory = directory
        self.roots = roots
        self.horizonDays = horizonDays
        owners = AIOwnerTable(path: Paths.join(directory, "owners.bin"))
    }

    /// Claude Code、Codex 的账本（格式和老版本一样，老版本照样读写）
    var statePath: String { Paths.join(directory, "ledger.json") }
    /// Antigravity 的账本。单独一个文件：老版本解码时遇到不认识的工具会整份解不出来，然后把账本当成空的重读、重写
    var separateStatePath: String { Paths.join(directory, "ledger-antigravity.json") }
    var ownersPath: String { Paths.join(directory, "owners.bin") }

    /// 内存里那份账本还对得上磁盘上的两个文件吗
    private var memoryIsCurrent: Bool {
        guard let m = memory else { return false }
        return FileStamp.current(statePath) == m.main && FileStamp.current(separateStatePath) == m.separate
    }

    /// 读新增的记录、更新账本，返回汇总。第一次要读全部记录（几 GB 时十几秒），progress 报告 0…1；
    /// 要读的很多时先读最近 36 小时改过的文件，读完先用 partial 交出一份汇总（今天的数字已经完整），再读更早的。
    /// listing：这一轮已经列过会话目录（读额度时）就传进来，不再列第二遍
    public func refresh(now: Date = Date(), calendar: Calendar = .current, progress: ((Double) -> Void)? = nil,
                        partial: ((AITokenSummary) -> Void)? = nil, listing: AISessionListing? = nil) -> AITokenSummary {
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
        var state: State
        if let m = memory, memoryIsCurrent {
            state = m.state
        } else {
            state = loadState()
            stateLoads += 1
        }
        memory = nil   // 这份接下来要改：先从缓存里拿走，改的时候就不用整份拷贝
        owners.begin()
        if !state.files.values.contains(where: { !$0.tool.isSeparate }) { owners.reset() }
        let horizon = Int32((now.timeIntervalSince1970 - Double(horizonDays) * 86_400) / 3600)
        let changes = update(&state, owners: owners, now: now, horizonHour: horizon, progress: progress,
                             phase1: partial.map { cb in { cb(Self.summarize($0, now: now, calendar: calendar)) } },
                             listing: listing ?? AISessionListing())
        // 先存账本、再存去重表（和以前的顺序一样）。ledger.json 没存成：去重表不动，下一轮从文件重来
        let mainSaved = !changes.main || save(state, separate: false)
        let separateSaved = !changes.separate || save(state, separate: true)
        if mainSaved { owners.commit() } else { owners.drop() }
        // 两个文件都和内存里的一样才留着这份；有一个没存成，下一轮就从文件重新读
        if mainSaved, separateSaved {
            memory = (state, FileStamp.current(statePath), FileStamp.current(separateStatePath))
        }
        return Self.summarize(state, now: now, calendar: calendar)
    }

    /// 只读账本汇总，不读新记录（命令行 --cached、快速显示）
    public func cachedSummary(now: Date = Date(), calendar: Calendar = .current) -> AITokenSummary? {
        lock.lock()
        defer { lock.unlock() }
        if let m = memory, memoryIsCurrent {
            return Self.summarize(m.state, now: now, calendar: calendar)
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: statePath) || fm.fileExists(atPath: separateStatePath) else { return nil }
        return Self.summarize(loadState(), now: now, calendar: calendar)
    }

    /// 放掉留在内存里的账本和去重表（没有人在看 token 数的时候）。下次更新会重新读文件，结果不变
    public func trimMemory() {
        lock.lock()
        defer { lock.unlock() }
        memory = nil
        owners.drop()
    }

    /// 内存里留着什么、各读写了几次（测试用）
    var diagnostics: (stateCached: Bool, stateLoads: Int, ownersLoaded: Bool, ownerLoads: Int, ownerAppends: Int, ownerRewrites: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (memory != nil, stateLoads, owners.isLoaded, owners.loads, owners.appends, owners.rewrites)
    }

    // MARK: 账本格式

    struct Bucket: Codable, Equatable {
        /// 第几个小时（Unix 时间 / 3600）
        var h: Int32
        /// 模型
        var m: String
        var c: TokenCounts
    }

    struct FileState: Codable, Equatable {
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

    struct State: Codable, Equatable {
        var version = 1
        var nextID: UInt32 = 1
        var files: [String: FileState] = [:]
    }

    /// 两个账本文件合成一份：ledger.json（Claude Code、Codex）+ ledger-antigravity.json
    func loadState() -> State {
        func read(_ path: String) -> State? {
            guard let data = FileManager.default.contents(atPath: path),
                  let s = try? JSONDecoder().decode(State.self, from: data), s.version == 1 else { return nil }
            return s
        }
        var state = State()
        if let main = read(statePath) {
            state = main
            state.files = main.files.filter { !$0.value.tool.isSeparate }
        }
        if let separate = read(separateStatePath) {
            for (path, f) in separate.files where f.tool.isSeparate { state.files[path] = f }
        }
        return state
    }

    /// 写其中一个账本文件（先写临时文件再改名）。返回有没有写成
    func save(_ state: State, separate: Bool) -> Bool {
        var part = State()
        if !separate { part.nextID = state.nextID }
        part.files = state.files.filter { $0.value.tool.isSeparate == separate }
        guard let data = try? JSONEncoder().encode(part) else { return false }
        let path = separate ? separateStatePath : statePath
        let tmp = path + ".tmp"
        guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        return rename(tmp, path) == 0
    }

    // MARK: 更新

    struct Candidate {
        var path: String
        var tool: AITool
        var inode: UInt64
        var size: Int64
        var modified: Date
    }

    /// 列出要跟踪的记录文件（62 天内改过的），旧的在前。
    ///
    /// 目录是批量列的，给的修改时间只到秒、大小和文件号是列目录那一刻的。账本里已经有、文件号和大小都没变的文件
    /// （known）直接用这些；其余的（新文件、长度变了、换了文件、修改时间卡在截止线上的）再 stat 一次，
    /// 取精确的大小、文件号和修改时间——有新内容要读的文件之间的先后顺序和以前完全一样
    func candidates(now: Date, known: [String: FileState] = [:], listing: AISessionListing = AISessionListing()) -> [Candidate] {
        let cutoff = now.addingTimeInterval(-Double(horizonDays) * 86_400)
        let cutoffSeconds = cutoff.timeIntervalSince1970
        var out: [Candidate] = []
        func consider(_ e: AISessionListing.File, _ tool: AITool) {
            let seconds = Double(e.modifiedSeconds)
            if seconds + 1 <= cutoffSeconds { return }   // 真实的修改时间 < 整秒 + 1：一定在截止线之前
            if seconds >= cutoffSeconds, let f = known[e.path], !f.gone, f.tool == tool, f.inode == e.fileID, f.offset == e.size {
                // 没有新内容。它排在哪都一样（下面只有“有新内容的文件”之间的先后有影响），不用知道精确的修改时间
                out.append(Candidate(path: e.path, tool: tool, inode: e.fileID, size: e.size,
                                     modified: Date(timeIntervalSince1970: seconds)))
                return
            }
            var st = stat()
            guard stat(e.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return }
            let modified = AISessionListing.date(st.st_mtimespec)
            guard modified >= cutoff else { return }
            out.append(Candidate(path: e.path, tool: tool, inode: UInt64(st.st_ino), size: Int64(st.st_size), modified: modified))
        }
        for (tool, dirs) in [(AITool.claude, roots.claude), (AITool.codex, roots.codex)] {
            for dir in dirs {
                for e in listing.files(under: dir, maxAge: 2) where tool == .claude || e.name.hasPrefix("rollout-") {
                    consider(e, tool)
                }
            }
        }
        for dir in roots.antigravity {
            for e in listing.antigravityTranscripts(under: dir, maxAge: 2) { consider(e, .antigravity) }
        }
        // 旧文件先读：续聊时新文件会复制旧对话，消息算在原来的文件上；顺序固定，结果也固定
        return out.sorted { ($0.modified, $0.path) < ($1.modified, $1.path) }
    }

    /// 这一轮改了哪个账本文件
    struct Changes: Equatable {
        /// ledger.json（Claude Code、Codex）
        var main = false
        /// ledger-antigravity.json
        var separate = false
        mutating func mark(_ tool: AITool) {
            if tool.isSeparate { separate = true } else { main = true }
        }
    }

    /// 返回账本的哪一部分变了
    func update(_ state: inout State, owners: AIOwnerTable, now: Date, horizonHour: Int32,
                progress: ((Double) -> Void)?, phase1: ((State) -> Void)? = nil,
                listing: AISessionListing = AISessionListing()) -> Changes {
        var changes = Changes()
        let found = candidates(now: now, known: state.files, listing: listing)
        let foundPaths = Set(found.map(\.path))
        // 被移动的文件（Codex 归档）：inode 相同就接着用原来的进度。
        // Antigravity 的路径里就是会话 id，不会“移动”；它的会话可以在别的盘上，文件号在不同的盘之间会撞，不参与
        var goneByInode: [UInt64: String] = [:]
        for (path, f) in state.files where !foundPaths.contains(path) && !f.tool.isSeparate {
            goneByInode[f.inode] = path
        }
        var todo: [(Candidate, Int64)] = []
        // 要从头重读的文件：它们以前认领的消息先全部去掉（攒在一起，只扫一遍去重表）。
        // Antigravity 的文件不用去重表、id 都是 0，不能放进来（会把别的文件的认领去掉）
        var reset = Set<UInt32>()
        for c in found {
            if !c.tool.isSeparate, state.files[c.path] == nil, let old = goneByInode[c.inode], let moved = state.files[old],
               moved.tool == c.tool {
                state.files[c.path] = moved
                state.files[old] = nil
                goneByInode[c.inode] = nil
                changes.mark(c.tool)
            }
            if var f = state.files[c.path] {
                if f.inode != c.inode || c.size < f.offset || f.tool != c.tool {   // 换了文件或变短了：从头读
                    if !f.tool.isSeparate { reset.insert(f.id) }
                    changes.mark(f.tool)
                    f = FileState(id: c.tool.isSeparate ? 0 : (f.tool.isSeparate ? Self.takeID(&state) : f.id), tool: c.tool,
                                  inode: c.inode, offset: 0)
                    state.files[c.path] = f
                    changes.mark(c.tool)
                }
                if f.gone {
                    state.files[c.path]?.gone = false
                    changes.mark(c.tool)
                }
                if c.size > f.offset { todo.append((c, c.size - f.offset)) }
            } else {
                state.files[c.path] = FileState(id: c.tool.isSeparate ? 0 : Self.takeID(&state), tool: c.tool, inode: c.inode, offset: 0)
                todo.append((c, c.size))
                changes.mark(c.tool)
            }
        }
        owners.forget(reset)
        for (path, f) in state.files where !foundPaths.contains(path) && !f.gone {
            state.files[path]?.gone = true
            changes.mark(f.tool)
        }
        // 项目：只读文件开头（老账本里的文件第一次补上）；Antigravity 的记录里没有工作目录，去它的会话索引里查
        var workspaces: [String: String]?
        var workspacesRead = false
        for c in found where state.files[c.path]?.project == nil {
            if c.tool == .antigravity {
                if !workspacesRead {
                    workspaces = antigravityWorkspaces()
                    workspacesRead = true
                }
                // 索引读不了（不存在、正被占用）：这一轮先不管，下次再查
                guard let workspaces else { continue }
                if let dir = workspaces[Self.antigravityConversation(of: c.path)] {
                    state.files[c.path]?.project = dir
                } else if now.timeIntervalSince(c.modified) > 86_400 {
                    state.files[c.path]?.project = ""   // 一天没动过、索引里还是没有：不再找
                } else {
                    continue   // 刚开始的会话，索引里可能还没写进去
                }
            } else {
                state.files[c.path]?.project = Self.projectDirectory(path: c.path, tool: c.tool)
            }
            changes.mark(c.tool)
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
                let before = f
                scan(path: c.path, file: &f, owners: owners, horizonHour: horizonHour) { read in
                    guard let progress else { return }
                    let now = Date()
                    if now.timeIntervalSince(lastReport) > 0.2 {
                        lastReport = now
                        progress(Double(doneBytes + read) / Double(totalBytes))
                    }
                }
                doneBytes += bytes
                // 只多了半行（还在写、没有换行）：什么都没读进来，账本不用重写
                if f != before {
                    state.files[c.path] = f
                    changes.mark(c.tool)
                }
            }
        }
        progress?(1)
        // 清理：过期的桶；已经不存在、也没有桶的文件（它们认领的消息攒在一起去掉）
        var dead = Set<UInt32>()
        for (path, f) in state.files {
            var g = f
            g.buckets.removeAll { $0.h < horizonHour }
            g.fallback.removeAll { $0.h < horizonHour }
            if g.buckets.count != f.buckets.count || g.fallback.count != f.fallback.count {
                state.files[path] = g
                changes.mark(f.tool)
            }
            if g.gone && g.buckets.isEmpty && g.fallback.isEmpty {
                state.files[path] = nil
                if !g.tool.isSeparate { dead.insert(g.id) }
                changes.mark(f.tool)
            }
        }
        owners.forget(dead)
        return changes
    }

    /// 发一个新的文件 id（去重表里用它记“这条消息是哪个文件的”）
    static func takeID(_ state: inout State) -> UInt32 {
        let id = state.nextID
        state.nextID &+= 1
        return id
    }

    // MARK: 项目

    /// 记录文件路径里的会话 id：…/brain/<会话 id>/.system_generated/logs/transcript_full.jsonl
    static func antigravityConversation(of path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count >= 4 ? String(parts[parts.count - 4]) : ""
    }

    /// Antigravity 每个会话的工作目录（会话 id → 目录），从 brain 旁边的 conversation_summaries.db 里查。
    /// 一个索引都读不了时是 nil
    func antigravityWorkspaces() -> [String: String]? {
        var out: [String: String]?
        for root in roots.antigravity {
            let db = Paths.join((root as NSString).deletingLastPathComponent, "conversation_summaries.db")
            guard let found = AntigravityIndex.workspaces(database: db) else { continue }
            out = (out ?? [:]).merging(found) { a, _ in a }
        }
        return out
    }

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
    func scan<Owners: AIMessageOwners>(path: String, file f: inout FileState, owners: Owners, horizonHour: Int32,
                                       progress: (Int64) -> Void) {
        guard let fh = FileHandle(forReadingAtPath: path) else { return }
        defer { try? fh.close() }
        do { try fh.seek(toOffset: UInt64(f.offset)) } catch { return }
        var acc = BucketAccumulator(f.buckets, f.fallback)
        var pending = Data()
        var consumed = f.offset
        var read: Int64 = 0
        var more = true
        while more {
            // 每读一块就清一次自动释放池：读文件得到的数据块、解析 JSON 得到的字典和字符串都是自动释放的，
            // 不清的话第一次读（几个 GB 的记录）会一直攒到整轮结束，内存涨到一两个 GB
            more = autoreleasepool {
                guard let chunk = try? fh.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                read += Int64(chunk.count)
                pending.append(chunk)
                let used: Int = pending.withUnsafeBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return 0 }
                    var start = 0
                    while start < raw.count, let nl = memchr(base + start, 0x0A, raw.count - start) {
                        let len = base.distance(to: UnsafeRawPointer(nl)) - start
                        if len > 0 {
                            let line = UnsafeRawBufferPointer(start: base + start, count: len)
                            switch f.tool {
                            case .claude: claudeLine(line, file: &f, owners: owners, acc: &acc, horizonHour: horizonHour)
                            case .codex: codexLine(line, file: &f, owners: owners, acc: &acc, horizonHour: horizonHour)
                            case .antigravity: antigravityLine(line, file: &f, acc: &acc, horizonHour: horizonHour)
                            }
                        }
                        start += len + 1
                    }
                    return start
                }
                consumed += Int64(used)
                if used > 0 { pending.removeSubrange(0..<used) }
                progress(read)
                return true
            }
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

    func claudeLine<Owners: AIMessageOwners>(_ line: UnsafeRawBufferPointer, file f: inout FileState, owners: Owners,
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
        if let owner = owners.owner(of: key) {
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
        owners.claim(key, for: f.id)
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

    func codexLine<Owners: AIMessageOwners>(_ line: UnsafeRawBufferPointer, file f: inout FileState, owners: Owners,
                                            acc: inout BucketAccumulator, horizonHour: Int32) {
        // 事件类型都写在每行的开头，只看前 256 字节，省得解析几 MB 的工具输出
        if Self.contains(line, "\"token_usage_record\"", within: 256) {
            guard let obj = Self.json(line), obj["type"] as? String == "token_usage_record",
                  let p = obj["payload"] as? [String: Any], let usage = p["usage"] as? [String: Any],
                  let hour = Self.hour(obj["timestamp"]) else { return }
            f.hasRecords = true
            if let rid = p["response_id"] as? String {
                let key = Hash.fnv64("codex:" + rid)
                if owners.owner(of: key) != nil { return }
                owners.claim(key, for: f.id)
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

    // MARK: Antigravity

    /// Antigravity CLI 的 transcript_full.jsonl：一步一行，开头是 step_index、source、type、status、created_at，正文在后面。
    /// 带用量的行有两种：
    ///   · PLANNER_RESPONSE——一次模型调用：model、input_tokens（不含命中缓存的部分）、cache_read_tokens、output_tokens。
    ///     出错、被取消的调用也有用量，照样算
    ///   · CHECKPOINT——上下文太长时压缩一次，也是一次模型调用，但行里没有 model：算在这个会话最近用的那个模型上
    ///     （它读的缓存和前一次调用的上下文一样大，用的是同一个模型的缓存）
    /// created_at 是这一步开始的时间（UTC，到秒）。同一行不会在别的会话里再出现，不用去重。
    /// 正文、思考过程、工具调用的内容都不保留。
    func antigravityLine(_ line: UnsafeRawBufferPointer, file f: inout FileState, acc: inout BucketAccumulator, horizonHour: Int32) {
        // 正文里的引号都是转义过的（\"），所以整行里出现 _tokens" 就一定是个真的字段名——没有的行不用解析
        guard Self.contains(line, "_tokens\""), let obj = Self.json(line) else { return }
        let input = obj["input_tokens"] as? NSNumber, output = obj["output_tokens"] as? NSNumber
        let cached = obj["cache_read_tokens"] as? NSNumber
        guard input != nil || output != nil || cached != nil else { return }
        if let model = obj["model"] as? String, !model.isEmpty { f.model = model }
        guard let hour = Self.hour(obj["created_at"]) else { return }
        let counts = TokenCounts(input: max(0, input?.int64Value ?? 0), output: max(0, output?.int64Value ?? 0), cacheWrite: 0,
                                 cacheRead: max(0, cached?.int64Value ?? 0), requests: 1)
        guard counts.total > 0, hour >= horizonHour else { return }
        acc.main[BucketKey(hour: hour, model: f.model ?? "antigravity"), default: TokenCounts()] += counts
    }

    // MARK: 汇总

    static func summarize(_ state: State, now: Date, calendar: Calendar) -> AITokenSummary {
        var s = AITokenSummary(generatedAt: now)
        let todayStart = calendar.startOfDay(for: now)
        let dayStarts: [Date] = (0..<30).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: todayStart) }
        // 每一项：Claude Code、Codex、Antigravity
        var daily = Array(repeating: (Int64(0), Int64(0), Int64(0)), count: 30)
        var hourly = Array(repeating: (Int64(0), Int64(0), Int64(0)), count: 24)
        func add(_ total: Int64, to slot: inout (Int64, Int64, Int64), _ tool: AITool) {
            switch tool {
            case .claude: slot.0 += total
            case .codex: slot.1 += total
            case .antigravity: slot.2 += total
            }
        }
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
                add(total, to: &daily[index], f.tool)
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
                    switch f.tool {
                    case .claude: row.claude += b.c
                    case .codex: row.codex += b.c
                    case .antigravity: row.antigravity += b.c
                    }
                    row.cost += cost
                    if price == nil { row.unpricedTokens += total }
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
                    add(total, to: &hourly[hr], f.tool)
                }
            }
        }
        s.daily = zip(dayStarts, daily).map { AITokenSummary.Point(start: $0, claude: $1.0, codex: $1.1, antigravity: $1.2) }
        s.hourly = hourly.enumerated().map { i, v in
            AITokenSummary.Point(start: calendar.date(byAdding: .hour, value: i, to: todayStart) ?? todayStart,
                                 claude: v.0, codex: v.1, antigravity: v.2)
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

    /// 列表里显示的模型名。Antigravity 的原样显示（gemini-…-xhigh、claude-opus-5-5-high：后面的推理档位是它自己加的，
    /// 也好和 Claude Code 里的同一个模型分开）；别的工具按 modelName(_:) 缩短
    public static func modelName(_ id: String, tool: AITool) -> String {
        tool == .antigravity ? (id.isEmpty ? "?" : id) : modelName(id)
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
