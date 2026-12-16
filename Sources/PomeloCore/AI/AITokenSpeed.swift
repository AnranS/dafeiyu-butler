import CoreServices
import Foundation

// 本机 AI 输出速度（TPS，token/秒）：盯着 Claude Code、Codex、Antigravity 正在写的会话记录，估算最近的输出速度。只读本机文件，不联网。
//   · 一条回复的用时：从它前面那一行（你的消息、工具结果）的时间算到这条回复最后一行的时间，
//     包含等第一个 token 的时间，所以比模型的纯生成速度略低
//   · speed()：最近 2 分钟内结束的回复，输出 token 加起来 ÷ 这些回复用时的并集——
//     同时跑几个会话时是加起来的速度；回复之间跑工具、等你打字的时间不算
//   · 只读新写进来的行（记住每个文件读到哪）；第一次看到一个文件时往回读最后 256 KB，好知道前面那一行的时间
//   · Claude：同一条回复会写好几行（每个内容块一行，用量相同），按 message.id + requestId 合并，开始时间取 parentUuid 那一行
//   · Codex：每次回复结束写一条 token_count，按累计输出 token 的增量算；开始时间取前面最近的你的消息、工具结果或上一次回复结束
//   · Antigravity：模型调用那一行的 created_at 是这次调用开始的时间（到秒），回复写完才有这一行。结束时间取下一步
//     （模型发起的工具调用）开始的时间；回复是文件的最后一行时，取它写进文件的时间。只看每行开头，不解析正文
public final class AITokenSpeed: @unchecked Sendable {
    public struct Response: Equatable, Sendable {
        public var tool: AITool
        public var start: Date
        public var end: Date
        public var output: Int64
    }

    struct FileState {
        var inode: UInt64 = 0
        var offset: Int64 = 0
        /// Claude：最近的 uuid → 时间（找 parentUuid 用），order 记先后，超过上限丢最早的
        var times: [String: Date] = [:]
        var order: [String] = []
        /// 上一行的时间
        var lastTime: Date?
        /// Codex：最近的你的消息 / 工具结果，上一次回复结束，上一次的累计输出
        var lastInput: Date?
        var lastReply: Date?
        var codexTotal: Int64?
        /// Antigravity：还不知道什么时候结束的那次回复（recorded：已经按写入时间记过一次）
        var pendingReply: (start: Date, output: Int64, key: String, recorded: Bool)?
    }

    static let primeBytes: Int64 = 256 << 10
    static let maxRead: Int64 = 64 << 20
    static let keepSeconds: TimeInterval = 600
    static let rememberedLines = 4000

    private let claudeRoots: [String]
    private let codexRoots: [String]
    private let antigravityRoots: [String]
    private let queue = DispatchQueue(label: "app.dafeiyu.ai-speed", qos: .utility)
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var files: [String: FileState] = [:]
    private var responses: [String: Response] = [:]

    public init(roots: AITokenLedger.Roots = .standard) {
        // FSEvents 报的是真实路径（~/.claude 是链接、/var 其实是 /private/var 时也要对得上）；
        // 不用 resolvingSymlinksInPath：它会把 /private 去掉。目录还不存在时用原路径
        func real(_ p: String) -> String {
            guard let r = realpath(p, nil) else { return p }
            defer { free(r) }
            return String(cString: r)
        }
        claudeRoots = roots.claude.map(real)
        codexRoots = roots.codex.map(real)
        antigravityRoots = roots.antigravity.map(real)
    }

    /// 开始盯着（重复调用没关系）：先读最近 5 分钟改过的文件，之后靠 FSEvents 知道哪个文件写了新内容
    public func start() {
        queue.async { [self] in
            guard stream == nil else { return }
            let dirs = (claudeRoots + codexRoots + antigravityRoots).filter { FileManager.default.fileExists(atPath: $0) }
            guard !dirs.isEmpty else { return }
            for (path, tool) in recentFiles(within: 300) { poll(path: path, tool: tool) }
            // 流持有自己（retain / release），stop() 之前对象不会被释放，回调里的指针一直有效
            var ctx = FSEventStreamContext(
                version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                retain: { info in
                    guard let info else { return nil }
                    _ = Unmanaged<AITokenSpeed>.fromOpaque(info).retain()
                    return info
                },
                release: { info in
                    guard let info else { return }
                    Unmanaged<AITokenSpeed>.fromOpaque(info).release()
                },
                copyDescription: nil)
            let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
                guard let info else { return }
                let me = Unmanaged<AITokenSpeed>.fromOpaque(info).takeUnretainedValue()
                for case let path as String in Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray {
                    if let tool = me.tool(for: path) { me.poll(path: path, tool: tool) }
                }
            }
            let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                                 | kFSEventStreamCreateFlagNoDefer)
            guard let s = FSEventStreamCreate(nil, callback, &ctx, dirs as CFArray,
                                              FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else { return }
            FSEventStreamSetDispatchQueue(s, queue)
            FSEventStreamStart(s)
            stream = s
        }
    }

    /// 不再盯着，丢掉记下的回复
    public func stop() {
        queue.async { [self] in
            if let s = stream {
                FSEventStreamStop(s)
                FSEventStreamInvalidate(s)
                FSEventStreamRelease(s)
                stream = nil
            }
            files.removeAll()
            lock.withLock { responses.removeAll() }
        }
    }

    /// 最近 window 秒内结束的回复的输出速度（token/秒）；这段时间没有回复时是 nil
    public func speed(now: Date = Date(), window: TimeInterval = 120) -> Double? {
        let from = now.addingTimeInterval(-window)
        let recent = lock.withLock { responses.values.filter { $0.end >= from && $0.end <= now.addingTimeInterval(5) } }
        return Self.speed(of: recent)
    }

    /// 输出 token 总数 ÷ 各条回复用时的并集；用时不合理的（不到 0.3 秒、超过 20 分钟、每秒上千 token）不算
    static func speed(of list: [Response]) -> Double? {
        let ok = list.filter { r in
            let d = r.end.timeIntervalSince(r.start)
            return r.output > 0 && d >= 0.3 && d <= 1200 && Double(r.output) / d <= 3000
        }
        guard !ok.isEmpty else { return nil }
        let spans = ok.map { ($0.start, $0.end) }.sorted { $0.0 < $1.0 }
        var busy: TimeInterval = 0
        var current = spans[0]
        for s in spans.dropFirst() {
            if s.0 <= current.1 {
                current.1 = max(current.1, s.1)
            } else {
                busy += current.1.timeIntervalSince(current.0)
                current = s
            }
        }
        busy += current.1.timeIntervalSince(current.0)
        guard busy >= 0.3 else { return nil }
        return Double(ok.reduce(Int64(0)) { $0 + $1.output }) / busy
    }

    // MARK: - 读文件

    func tool(for path: String) -> AITool? {
        guard path.hasSuffix(".jsonl") else { return nil }
        if claudeRoots.contains(where: { path.hasPrefix($0 + "/") }) { return .claude }
        if codexRoots.contains(where: { path.hasPrefix($0 + "/") }),
           (path as NSString).lastPathComponent.hasPrefix("rollout-") { return .codex }
        if path.hasSuffix("/" + AISessionListing.antigravityTranscript),
           antigravityRoots.contains(where: { path.hasPrefix($0 + "/") }) { return .antigravity }
        return nil
    }

    func recentFiles(within seconds: TimeInterval, now: Date = Date()) -> [(String, AITool)] {
        let cutoff = now.addingTimeInterval(-seconds)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        var out: [(String, AITool)] = []
        for dir in claudeRoots + codexRoots {
            guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: Array(keys),
                                                         options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in e where url.pathExtension == "jsonl" {
                guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true,
                      (v.contentModificationDate ?? .distantPast) >= cutoff, let tool = tool(for: url.path) else { continue }
                out.append((url.path, tool))
            }
        }
        // Antigravity 的记录在隐藏目录里，上面的枚举进不去
        for dir in antigravityRoots {
            for f in AISessionListing.listAntigravity(dir) where Double(f.modifiedSeconds) + 1 > cutoff.timeIntervalSince1970 {
                out.append((f.path, .antigravity))
            }
        }
        return out
    }

    /// 读这个文件新写进来的整行（没写完的最后一行留到下次）
    func poll(path: String, tool: AITool, now: Date = Date()) {
        var st = stat()
        guard stat(path, &st) == 0 else { files[path] = nil; return }
        let size = Int64(st.st_size)
        var f = files[path] ?? FileState()
        var skipFirstLine = false
        if f.inode != UInt64(st.st_ino) || size < f.offset || size - f.offset > Self.maxRead {
            // 第一次看到、换了文件、变短了或一下子多了很多：只从末尾往回读一段
            f = FileState(inode: UInt64(st.st_ino), offset: max(0, size - Self.primeBytes))
            skipFirstLine = f.offset > 0   // 从中间开始读，第一行多半不完整
        }
        guard size > f.offset, let fh = FileHandle(forReadingAtPath: path) else { files[path] = f; return }
        defer { try? fh.close() }
        do { try fh.seek(toOffset: UInt64(f.offset)) } catch { return }
        let data = fh.readData(ofLength: Int(size - f.offset))
        var lineStart = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<raw.count where raw[i] == 0x0A {
                defer { lineStart = i + 1 }
                if skipFirstLine { skipFirstLine = false; continue }
                guard i > lineStart else { continue }
                let line = UnsafeRawBufferPointer(rebasing: raw[lineStart..<i])
                if tool == .antigravity {
                    antigravityLine(line, path: path, file: &f)   // 一行可能有几 MB 的工具输出：只看开头
                    continue
                }
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                switch tool {
                case .claude: claudeLine(obj, file: &f)
                case .codex: codexLine(obj, path: path, file: &f)
                case .antigravity: break
                }
            }
        }
        if tool == .antigravity, let p = f.pendingReply, !p.recorded {
            // 这次回复是文件的最后一行：它写进来的时候就是回复结束的时候
            let written = AISessionListing.date(st.st_mtimespec)
            if written >= p.start {
                lock.withLock { responses[p.key] = Response(tool: .antigravity, start: p.start, end: written, output: p.output) }
                f.pendingReply?.recorded = true
            }
        }
        f.offset += Int64(lineStart)
        files[path] = f
        let cutoff = now.addingTimeInterval(-Self.keepSeconds)
        lock.withLock { responses = responses.filter { $0.value.end >= cutoff } }
    }

    func claudeLine(_ o: [String: Any], file f: inout FileState) {
        guard let ts = (o["timestamp"] as? String).flatMap(AITime.parse) else { return }
        let previous = f.lastTime
        f.lastTime = ts
        if let uuid = o["uuid"] as? String {
            f.times[uuid] = ts
            f.order.append(uuid)
            if f.order.count > Self.rememberedLines {
                for old in f.order.prefix(f.order.count - Self.rememberedLines) { f.times[old] = nil }
                f.order.removeFirst(f.order.count - Self.rememberedLines)
            }
        }
        guard o["type"] as? String == "assistant", let msg = o["message"] as? [String: Any],
              let id = msg["id"] as? String, let usage = msg["usage"] as? [String: Any],
              msg["model"] as? String != "<synthetic>" else { return }
        let output = AITokenLedger.int(usage["output_tokens"])
        let key = "c:\(id):\(o["requestId"] as? String ?? "")"
        let parent = (o["parentUuid"] as? String).flatMap { f.times[$0] } ?? previous
        lock.withLock {
            if var r = responses[key] {
                r.end = max(r.end, ts)
                r.output = max(r.output, output)
                responses[key] = r
            } else if let start = parent, start <= ts {
                responses[key] = Response(tool: .claude, start: start, end: ts, output: output)
            }
        }
    }

    func codexLine(_ o: [String: Any], path: String, file f: inout FileState) {
        guard let ts = (o["timestamp"] as? String).flatMap(AITime.parse), let p = o["payload"] as? [String: Any] else { return }
        let type = o["type"] as? String ?? "", kind = p["type"] as? String ?? ""
        switch (type, kind) {
        case ("turn_context", _), ("event_msg", "user_message"), ("response_item", "function_call_output"),
             ("response_item", "custom_tool_call_output"), ("response_item", "local_shell_call_output"):
            f.lastInput = ts
        case ("response_item", "message") where p["role"] as? String == "user":
            f.lastInput = ts
        case ("event_msg", "token_count"):
            guard let info = p["info"] as? [String: Any] else { return }
            var output = (info["last_token_usage"] as? [String: Any]).map { AITokenLedger.int($0["output_tokens"]) } ?? 0
            if let total = (info["total_token_usage"] as? [String: Any]).map({ AITokenLedger.int($0["output_tokens"]) }) {
                if let before = f.codexTotal {
                    if total == before { return }   // 同一次回复又报了一遍
                    if total > before { output = total - before }
                }
                f.codexTotal = total
            }
            defer { f.lastReply = ts }
            let start = [f.lastInput, f.lastReply].compactMap { $0 }.max()
            guard output > 0, let start, start <= ts else { return }
            lock.withLock {
                responses["x:\(path):\(ts.timeIntervalSince1970)"] = Response(tool: .codex, start: start, end: ts, output: output)
            }
        default:
            break
        }
    }

    /// 每行开头的几个字段都在正文前面：step_index、source、type、status、created_at，模型调用那一行接着是 model 和用量
    static let antigravityHeadBytes = 512

    func antigravityLine(_ line: UnsafeRawBufferPointer, path: String, file f: inout FileState) {
        let head = String(decoding: line.prefix(Self.antigravityHeadBytes), as: UTF8.self)
        guard let ts = Self.headField(head, "created_at").flatMap({ AITime.parse(String($0)) }),
              let type = Self.headField(head, "type") else { return }
        if let p = f.pendingReply {
            // 下一步是模型自己发起的（工具调用）：回复到这里结束。跟在后面的是系统消息、你的下一条消息时，中间隔了多久
            // 和回复用了多久没关系——已经按写入时间记过的留着，没记过的不算
            if !p.recorded, type == "GENERIC", Self.headField(head, "source") == "MODEL", ts >= p.start {
                lock.withLock { responses[p.key] = Response(tool: .antigravity, start: p.start, end: ts, output: p.output) }
            }
            f.pendingReply = nil
        }
        guard type == "PLANNER_RESPONSE", let output = Self.headField(head, "output_tokens").flatMap({ Int64($0) }), output > 0 else { return }
        let step = Self.headField(head, "step_index").map(String.init) ?? "\(ts.timeIntervalSince1970)"
        f.pendingReply = (ts, output, "g:\(path):\(step)", false)
    }

    /// 一行 JSON 的开头里某个字段的值：`"name":"值"` 或 `"name":123`。只用来取枚举、时间、数字——这些值里没有转义。
    /// 正文里的引号都是转义过的（\"name\"），不会被当成字段名
    static func headField(_ head: String, _ name: String) -> Substring? {
        guard let r = head.range(of: "\"" + name + "\"") else { return nil }
        var i = r.upperBound
        while i < head.endIndex, head[i] == " " { i = head.index(after: i) }
        guard i < head.endIndex, head[i] == ":" else { return nil }
        i = head.index(after: i)
        while i < head.endIndex, head[i] == " " { i = head.index(after: i) }
        guard i < head.endIndex else { return nil }
        if head[i] == "\"" {
            let start = head.index(after: i)
            guard let end = head[start...].firstIndex(of: "\"") else { return nil }
            return head[start..<end]
        }
        let end = head[i...].firstIndex(where: { !($0.isASCII && ($0.isNumber || $0 == "-")) }) ?? head.endIndex
        return end > i ? head[i..<end] : nil
    }
}
