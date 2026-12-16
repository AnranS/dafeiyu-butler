import Foundation
import SQLite3
import XCTest
@testable import PomeloCore

/// Antigravity CLI 的 token 统计：读 transcript_full.jsonl、单独的账本文件、会话索引里的工作目录、输出速度
final class AntigravityTokensTests: XCTestCase {
    var tmp: String!

    override func setUp() {
        tmp = Paths.join(NSTemporaryDirectory(), "dafeiyu-agy-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
    }

    // MARK: 造数据

    let conversationA = "aaaaaaaa-0000-4000-8000-000000000001"
    let conversationB = "bbbbbbbb-0000-4000-8000-000000000002"

    var brain: String { Paths.join(tmp, "agy/brain") }

    func transcript(_ conversation: String, under root: String? = nil) -> String {
        Paths.join(root ?? brain, conversation + "/.system_generated/logs/transcript_full.jsonl")
    }

    /// 一行记录，字段顺序和真的一样：step_index、source、type、status、created_at、（model、用量）、content
    func line(_ step: Int, _ type: String = "PLANNER_RESPONSE", status: String = "DONE", source: String = "MODEL", at: String,
              model: String? = nil, tokens: (input: Int, cached: Int, output: Int)? = nil, content: String = "hi",
              extra: String = "") -> String {
        var s = #"{"step_index":\#(step),"source":"\#(source)","type":"\#(type)","status":"\#(status)","created_at":"\#(at)""#
        if let model { s += #","model":"\#(model)""# }
        if let t = tokens { s += #","input_tokens":\#(t.input),"cache_read_tokens":\#(t.cached),"output_tokens":\#(t.output)"# }
        let quoted = String(data: try! JSONSerialization.data(withJSONObject: [content]), encoding: .utf8)!.dropFirst().dropLast()
        return s + #","content":\#(quoted)\#(extra)}"#
    }

    func write(_ path: String, _ lines: [String], newlineAtEnd: Bool = true) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let text = lines.joined(separator: "\n") + (newlineAtEnd ? "\n" : "")
        FileManager.default.createFile(atPath: path, contents: Data(text.utf8))
    }

    func append(_ path: String, _ text: String) {
        let fh = FileHandle(forWritingAtPath: path)!
        fh.seekToEndOfFile()
        fh.write(Data(text.utf8))
        fh.closeFile()
    }

    func claudeAssistant(_ id: String, ts: String, output: Int) -> String {
        #"{"type":"assistant","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":10,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":\#(output)}},"requestId":"req-\#(id)","timestamp":"\#(ts)"}"#
    }

    func ledger() -> AITokenLedger {
        AITokenLedger(directory: Paths.join(tmp, "ledger"),
                      roots: .init(claude: [Paths.join(tmp, "claude")], codex: [Paths.join(tmp, "codex")], antigravity: [brain]))
    }

    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    let now = AITime.parse("2026-12-13T20:00:00Z")!

    /// 会话索引：和真的一样有标题、摘要两列（读的时候不能碰）
    func writeIndex(_ rows: [(id: String, uris: String)]) {
        let path = Paths.join(tmp, "agy/conversation_summaries.db")
        try? FileManager.default.createDirectory(atPath: Paths.join(tmp, "agy"), withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var sql = "CREATE TABLE IF NOT EXISTS conversation_summaries (conversation_id TEXT PRIMARY KEY, title TEXT, preview TEXT, workspace_uris TEXT);"
        for r in rows {
            sql += "INSERT OR REPLACE INTO conversation_summaries VALUES ('\(r.id)', 'a title', 'a preview', '\(r.uris)');"
        }
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
    }

    // MARK: 账本

    func testCountsModelCallsAndCheckpointsAndReadsIncrementally() {
        let a = transcript(conversationA)
        write(a, [
            // 正文里写着像字段的东西：引号是转义过的，不算
            line(0, "USER_INPUT", source: "USER_EXPLICIT", at: "2026-12-13T09:00:00Z",
                 content: #"count "input_tokens": 999 and "output_tokens": 5 please"#),
            line(1, at: "2026-12-13T09:00:10Z", model: "gemini-4-neon-xhigh", tokens: (100, 1000, 50), content: #"it says "ok""#),
            // 工具调用的参数里有同名的字段：不是这一行自己的用量，不算
            line(2, "GENERIC", at: "2026-12-13T09:00:30Z",
                 extra: #","tool_calls":[{"name":"run","args":{"max_tokens":5,"input_tokens":77,"output_tokens":88}}]"#),
            // 出错的调用也花了 token
            line(3, status: "ERROR", at: "2026-12-13T09:01:00Z", model: "gemini-4-neon-xhigh", tokens: (10, 0, 0)),
            // 压缩上下文：没有 model，算在这个会话最近用的模型上
            line(4, "CHECKPOINT", source: "SYSTEM", at: "2026-12-13T10:00:00Z", tokens: (10, 2000, 300)),
        ])
        write(transcript(conversationB), [
            line(0, "USER_INPUT", source: "USER_EXPLICIT", at: "2026-12-12T08:00:00Z"),
            line(1, at: "2026-12-12T08:00:05Z", model: "claude-opus-5-5-high", tokens: (5, 50, 500)),
        ])
        let l = ledger()
        var s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.antigravity.input, 120)
        XCTAssertEqual(s.today.antigravity.cacheRead, 3000)
        XCTAssertEqual(s.today.antigravity.output, 350)
        XCTAssertEqual(s.today.antigravity.cacheWrite, 0)
        XCTAssertEqual(s.today.antigravity.requests, 3)
        XCTAssertEqual(s.today.total.total, 3470, "合计里有 Antigravity")
        XCTAssertEqual(s.week.antigravity.total, 3470 + 555)
        XCTAssertEqual(s.hourly[9].antigravity, 1160)
        XCTAssertEqual(s.hourly[10].antigravity, 2310)
        XCTAssertEqual(s.daily.last?.antigravity, 3470)
        XCTAssertEqual(s.daily.last?.total, 3470)
        XCTAssertEqual(s.modelsToday.map(\.id), ["antigravity/gemini-4-neon-xhigh"])
        XCTAssertEqual(s.modelsToday.first?.counts.requests, 3, "CHECKPOINT 算在同一个模型上")
        XCTAssertEqual(s.modelsWeek.first { $0.model == "claude-opus-5-5-high" }?.counts.total, 555)
        XCTAssertEqual(s.tools, [.antigravity])
        XCTAssertEqual(s.listedTools, [.claude, .codex, .antigravity])
        XCTAssertEqual(s.today.claude.total, 0)

        // 写到一半的一行不读；写完了再读，而且只读新的
        append(a, line(5, at: "2026-12-13T11:00:00Z", model: "gemini-4-neon-high", tokens: (1, 2, 3)))
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.antigravity.requests, 3)
        append(a, "\n")
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.antigravity.requests, 4)
        XCTAssertEqual(s.today.antigravity.total, 3476)
        XCTAssertEqual(s.modelsToday.first { $0.model == "gemini-4-neon-high" }?.counts.total, 6)
        // 换了模型以后的 CHECKPOINT 跟着新模型
        append(a, line(6, "CHECKPOINT", source: "SYSTEM", at: "2026-12-13T11:30:00Z", tokens: (0, 0, 4)) + "\n")
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.modelsToday.first { $0.model == "gemini-4-neon-high" }?.counts.total, 10)

        // 另一个进程（命令行）只读账本：数字一样
        let again = ledger()
        XCTAssertEqual(again.cachedSummary(now: now, calendar: utc)?.week.antigravity.total, s.week.antigravity.total)
        XCTAssertEqual(again.refresh(now: now, calendar: utc).today.antigravity.total, 3480)
    }

    /// 老版本的账本格式（只认识两个工具）。还开着的老命令行 / MCP 进程就是这样读 ledger.json 的
    private struct OldState: Codable {
        enum Tool: String, Codable { case claude, codex }
        struct File: Codable {
            var id: UInt32
            var tool: Tool
            var inode: UInt64
            var offset: Int64
        }
        var version: Int
        var nextID: UInt32
        var files: [String: File]
    }

    func testOldVersionsStillReadTheMainLedger() throws {
        let claude = Paths.join(tmp, "claude/-Users-x-proj/s1.jsonl")
        write(claude, [claudeAssistant("msg_1", ts: "2026-12-13T10:00:00Z", output: 50)])
        let a = transcript(conversationA)
        write(a, [line(1, at: "2026-12-13T09:00:10Z", model: "gemini-4-neon-xhigh", tokens: (100, 1000, 50))])
        let l = ledger()
        var s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.claude.total, 1160)
        XCTAssertEqual(s.today.antigravity.total, 1150)
        XCTAssertEqual(s.tools, [.claude, .antigravity])

        // ledger.json 里没有老版本不认识的东西；Antigravity 的在另一个文件里
        let main = try Data(contentsOf: URL(fileURLWithPath: l.statePath))
        XCTAssertFalse(String(decoding: main, as: UTF8.self).contains("antigravity"))
        let old = try JSONDecoder().decode(OldState.self, from: main)
        XCTAssertEqual(old.files.count, 1)
        XCTAssertEqual(old.files.values.first?.tool, .claude)
        XCTAssertTrue(FileManager.default.fileExists(atPath: l.separateStatePath))
        XCTAssertEqual(l.loadState().files[realPath(a)]?.id, 0, "Antigravity 的文件不占去重表的 id")
        XCTAssertEqual(old.nextID, 2)

        // 老版本把 ledger.json 重写了一遍（它不知道另一个文件）：两边的数字都还在，新内容接着读
        try main.write(to: URL(fileURLWithPath: l.statePath))
        append(a, line(2, at: "2026-12-13T09:05:00Z", model: "gemini-4-neon-xhigh", tokens: (1, 1, 1)) + "\n")
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.claude.total, 1160)
        XCTAssertEqual(s.today.antigravity.total, 1153)

        // 只动了 Antigravity：ledger.json 不重写
        let before = FileStamp.current(l.statePath)
        append(a, line(3, at: "2026-12-13T09:06:00Z", model: "gemini-4-neon-xhigh", tokens: (1, 1, 1)) + "\n")
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.antigravity.total, 1156)
        XCTAssertEqual(FileStamp.current(l.statePath), before)
    }

    func testRecordsThatDisappearKeepTheirNumbersAndReplacedOnesAreRereadOnce() throws {
        let claude = Paths.join(tmp, "claude/-Users-x-proj/s1.jsonl")
        write(claude, [claudeAssistant("msg_1", ts: "2026-12-13T10:00:00Z", output: 50)])
        // 会话 B 在“别的盘”上，brain 里只有一个链接
        let elsewhere = Paths.join(tmp, "other-disk/archive/brain")
        write(transcript(conversationB, under: elsewhere), [
            line(1, at: "2026-12-13T08:00:05Z", model: "gemini-4-neon-xhigh", tokens: (5, 50, 500)),
        ])
        try FileManager.default.createDirectory(atPath: brain, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: Paths.join(brain, conversationB),
                                                   withDestinationPath: Paths.join(elsewhere, conversationB))
        let a = transcript(conversationA)
        write(a, [line(1, at: "2026-12-13T09:00:10Z", model: "gemini-4-neon-xhigh", tokens: (100, 1000, 50))])
        let l = ledger()
        var s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.antigravity.total, 1150 + 555, "链到别处的会话目录也读")
        XCTAssertEqual(s.today.claude.total, 1160)

        // 盘拔了（链接指向的地方没了）：已经记下的数字还在
        try FileManager.default.removeItem(atPath: Paths.join(tmp, "other-disk"))
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.antigravity.total, 1150 + 555)

        // 会话 A 的记录被换成了另一个文件（内容一样多一行）：从头读一遍，不会算两次，也不影响 Claude 的去重
        let replacement = a + ".new"
        write(replacement, [
            line(1, at: "2026-12-13T09:00:10Z", model: "gemini-4-neon-xhigh", tokens: (100, 1000, 50)),
            line(2, at: "2026-12-13T09:10:00Z", model: "gemini-4-neon-xhigh", tokens: (1, 1, 1)),
        ])
        XCTAssertEqual(rename(replacement, a), 0)
        // 续聊：新文件复制了 msg_1（不能再算一次）
        Thread.sleep(forTimeInterval: 0.01)
        write(Paths.join(tmp, "claude/-Users-x-proj/s2.jsonl"), [
            claudeAssistant("msg_1", ts: "2026-12-13T10:00:00Z", output: 50),
            claudeAssistant("msg_2", ts: "2026-12-13T11:00:00Z", output: 7),
        ])
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.antigravity.total, 1153 + 555)
        XCTAssertEqual(s.today.claude.requests, 2)
        XCTAssertEqual(s.today.claude.total, 1160 + 1117)
    }

    func testLedgerLostButOwnerTableLeftBehindStillCountsEverything() throws {
        let claude = Paths.join(tmp, "claude/-Users-x-proj/s1.jsonl")
        write(claude, [
            claudeAssistant("msg_1", ts: "2026-12-13T10:00:00Z", output: 50),
            claudeAssistant("msg_2", ts: "2026-12-13T11:00:00Z", output: 7),
        ])
        write(transcript(conversationA), [line(1, at: "2026-12-13T09:00:10Z", model: "gemini-4-neon-xhigh", tokens: (100, 1000, 50))])
        let l = ledger()
        let first = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(first.today.claude.requests, 2)
        XCTAssertGreaterThan(FileStamp.current(l.ownersPath)?.size ?? 0, 0)

        // ledger.json 没了（或者坏了）、去重表还在：以前会把每条消息都当成“别的文件算过了”
        try FileManager.default.removeItem(atPath: l.statePath)
        let s = ledger().refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.claude.requests, 2)
        XCTAssertEqual(s.today.claude.total, first.today.claude.total)
        XCTAssertEqual(s.today.antigravity.total, 1150, "另一个账本文件不受影响")

        try Data("not json".utf8).write(to: URL(fileURLWithPath: l.statePath))
        let t = ledger().refresh(now: now, calendar: utc)
        XCTAssertEqual(t.today.claude.total, first.today.claude.total)
        XCTAssertEqual(t.today.antigravity.total, 1150)
    }

    // MARK: 项目

    func testProjectsComeFromTheConversationIndex() throws {
        let a = transcript(conversationA), b = transcript(conversationB)
        write(a, [line(1, at: "2026-12-13T09:00:10Z", model: "gemini-4-neon-xhigh", tokens: (100, 1000, 50))])
        write(b, [line(1, at: "2026-12-13T09:30:00Z", model: "gemini-4-neon-xhigh", tokens: (1, 2, 3))])
        let claude = Paths.join(tmp, "claude/-Users-x-proj-a/s1.jsonl")
        write(claude, [#"{"type":"user","cwd":"/Users/x/proj-a","timestamp":"2026-12-13T09:59:00Z"}"#,
                       claudeAssistant("msg_1", ts: "2026-12-13T10:00:00Z", output: 50)])
        let l = ledger()

        // 索引还读不了：先不归类，也不记成“没有”
        var s = l.refresh(now: now, calendar: utc)
        XCTAssertNil(l.loadState().files[realPath(a)]?.project)
        XCTAssertEqual(s.projectsToday.first { $0.path.isEmpty }?.antigravity.total, 1156)

        // 索引里有会话 A：和 Claude Code 在同一个目录里的用量并成一行
        writeIndex([(conversationA, #"["file:///Users/x/proj-a","file:///Users/x/other"]"#)])
        s = l.refresh(now: now, calendar: utc)
        let row = try XCTUnwrap(s.projectsToday.first { $0.path == "/Users/x/proj-a" })
        XCTAssertEqual(row.antigravity.total, 1150)
        XCTAssertEqual(row.claude.total, 1160)
        XCTAssertEqual(row.total, 2310)
        XCTAssertEqual(row.name, "proj-a")
        XCTAssertEqual(row.cost, AIPricing.cost(TokenCounts(input: 10, output: 50, cacheWrite: 100, cacheRead: 1000, requests: 1),
                                                AIPricing.builtIn["claude-opus-5-5"]!), accuracy: 1e-12, "Gemini 没有价格，不折算")
        XCTAssertEqual(row.unpricedTokens, 1150)
        XCTAssertEqual(row.costText, "<$0.01")
        // 会话 B 刚开始、索引里还没有：留着下次再查
        XCTAssertNil(l.loadState().files[realPath(b)]?.project)
        writeIndex([(conversationB, #"["file:///Users/x/My%20Proj/"]"#)])
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.projectsToday.first { $0.path == "/Users/x/My Proj" }?.antigravity.total, 6)
        XCTAssertEqual(s.projectsToday.first { $0.path == "/Users/x/My Proj" }?.costText, "—", "只用了没有价格的模型：不是 $0")
        XCTAssertNil(s.projectsToday.first { $0.path.isEmpty })
    }

    func testOldConversationMissingFromTheIndexStopsBeingLookedUp() throws {
        let a = transcript(conversationA)
        write(a, [line(1, at: "2026-12-10T09:00:10Z", model: "gemini-4-neon-xhigh", tokens: (100, 1000, 50))])
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: a)
        writeIndex([])
        let l = ledger()
        let s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(l.loadState().files[realPath(a)]?.project, "")
        XCTAssertEqual(s.projectsWeek.first?.path, "")
        XCTAssertEqual(s.week.antigravity.total, 1150)
    }

    func testIndexReadsOnlyWorkspaces() {
        XCTAssertEqual(AntigravityIndex.directory(fromURIs: #"["file:///Users/x/proj"]"#), "/Users/x/proj")
        XCTAssertEqual(AntigravityIndex.directory(fromURIs: #"["vscode-remote://ssh/home/x","file:///Users/x/b/"]"#), "/Users/x/b")
        XCTAssertNil(AntigravityIndex.directory(fromURIs: "[]"))
        XCTAssertNil(AntigravityIndex.directory(fromURIs: "not json"))
        XCTAssertNil(AntigravityIndex.workspaces(database: Paths.join(tmp, "missing.db")))
        // 不是预期的表：当成读不了，而不是“一个会话都没有”
        let odd = Paths.join(tmp, "odd.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(odd, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE other (x TEXT)", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        XCTAssertNil(AntigravityIndex.workspaces(database: odd))
        writeIndex([(conversationA, #"["file:///Users/x/proj"]"#), (conversationB, "[]")])
        XCTAssertEqual(AntigravityIndex.workspaces(database: Paths.join(tmp, "agy/conversation_summaries.db")), [conversationA: "/Users/x/proj"])
    }

    // MARK: 列目录

    func testListingFollowsSessionLinksOnlyOnLocalVolumes() throws {
        let mounts = [(path: "/", isLocal: true), (path: "/Volumes/NAS", isLocal: false), (path: "/Volumes/Disk", isLocal: true),
                      (path: "/System/Volumes/Data", isLocal: true)]
        XCTAssertTrue(Volumes.isOnLocalVolume("/Users/x/brain/abc", mounts: mounts))
        XCTAssertTrue(Volumes.isOnLocalVolume("/Volumes/Disk/caches/brain/abc", mounts: mounts))
        XCTAssertFalse(Volumes.isOnLocalVolume("/Volumes/NAS/caches/brain/abc", mounts: mounts))
        XCTAssertFalse(Volumes.isOnLocalVolume("/Volumes/NAS", mounts: mounts))
        XCTAssertTrue(Volumes.isOnLocalVolume("/Volumes/NASX/brain", mounts: mounts), "名字只是开头一样的另一个卷")
        XCTAssertFalse(Volumes.isOnLocalVolume("/Volumes/Disk/a/../../NAS/brain", mounts: mounts), ".. 按字面消掉以后在网络卷上")
        XCTAssertTrue(Volumes.mountPoints().contains { $0.path == "/" && $0.isLocal })

        // 普通文件、隐藏目录、没有记录的会话都不算；只有 transcript_full.jsonl
        write(transcript(conversationA), [line(1, at: "2026-12-13T09:00:10Z", model: "m", tokens: (1, 1, 1))])
        write(Paths.join(brain, conversationB + "/.system_generated/logs/transcript.jsonl"), ["{}"])
        write(Paths.join(brain, ".hidden/.system_generated/logs/transcript_full.jsonl"), ["{}"])
        write(Paths.join(brain, "stray.jsonl"), ["{}"])
        let files = AISessionListing().antigravityTranscripts(under: brain)
        XCTAssertEqual(files.map(\.path), [realPath(transcript(conversationA))])
        XCTAssertEqual(files.first?.size, Int64((try FileManager.default.attributesOfItem(atPath: transcript(conversationA))[.size] as? NSNumber)?.intValue ?? -1))
        XCTAssertEqual(AITokenLedger.antigravityConversation(of: files[0].path), conversationA)
        XCTAssertTrue(AISessionListing().antigravityTranscripts(under: Paths.join(tmp, "nowhere")).isEmpty)
    }

    /// 临时目录在 /var 下面，列出来的路径是解开以后的 /private/var/…
    func realPath(_ path: String) -> String {
        let dir = (path as NSString).deletingLastPathComponent
        // 只解 brain 这一层以上的（会话目录是链接时路径里保留链接的名字）
        guard let r = realpath(brain, nil) else { return path }
        defer { free(r) }
        return path.hasPrefix(brain) ? String(cString: r) + path.dropFirst(brain.count) : dir + "/" + (path as NSString).lastPathComponent
    }

    // MARK: 价格、汇总的兼容

    func testPricesIgnoreTheEffortSuffix() {
        let t = AIPricing.builtIn
        XCTAssertEqual(AIPricing.price(for: "claude-opus-5-5-high", in: t), t["claude-opus-5-5"])
        XCTAssertEqual(AIPricing.price(for: "claude-sonnet-5-5-xhigh", in: t), t["claude-sonnet-5-5"])
        XCTAssertNil(AIPricing.price(for: "gemini-4-neon-xhigh", in: t), "没收录的不编价格")
        XCTAssertNil(AIPricing.price(for: "claude-opus-5-6-high", in: t))
        XCTAssertNil(AIPricing.price(for: "gpt-5.3-codex-max", in: t), "-max 是另一个模型，不是档位")
        var mine = t
        mine["gemini-4-neon"] = ModelPrice(input: 1, output: 2, cacheWrite: 1, cacheRead: 0.1)
        XCTAssertEqual(AIPricing.price(for: "gemini-4-neon-xhigh", in: mine)?.output, 2, "prices.json 里补一个不带档位的名字就够了")

        let m = TokenCounts(input: 1_000_000, output: 1_000_000, cacheWrite: 0, cacheRead: 1_000_000, requests: 1)
        let e = AIPricing.estimate([
            AITokenSummary.ModelRow(tool: .antigravity, model: "claude-opus-5-5-high", counts: m),
            AITokenSummary.ModelRow(tool: .antigravity, model: "gemini-4-neon-xhigh", counts: m),
            AITokenSummary.ModelRow(tool: .claude, model: "claude-opus-5-5", counts: m),
        ], table: t)
        XCTAssertEqual(e.antigravity, 24.2, accuracy: 1e-9)
        XCTAssertEqual(e.claude, 24.2, accuracy: 1e-9)
        XCTAssertEqual(e.total, 48.4, accuracy: 1e-9)
        XCTAssertEqual(e.unpriced, ["gemini-4-neon-xhigh"])
        XCTAssertEqual(TokenFormat.modelName("claude-opus-5-5-high", tool: .antigravity), "claude-opus-5-5-high")
        XCTAssertEqual(TokenFormat.modelName("claude-opus-5-5", tool: .claude), "Opus 5.5")
    }

    func testSummaryFromBeforeAntigravityStillDecodes() throws {
        let counts = #"{"i":1,"o":2,"w":3,"r":4,"n":1}"#
        let split = try JSONDecoder().decode(AITokenSummary.Split.self, from: Data(#"{"claude":\#(counts),"codex":\#(counts)}"#.utf8))
        XCTAssertEqual(split.total.total, 20)
        XCTAssertEqual(split.antigravity.total, 0)
        let point = try JSONDecoder().decode(AITokenSummary.Point.self, from: Data(#"{"start":0,"claude":5,"codex":7}"#.utf8))
        XCTAssertEqual(point.total, 12)
        let row = try JSONDecoder().decode(AITokenSummary.ProjectRow.self,
                                           from: Data(#"{"path":"/p","claude":\#(counts),"codex":\#(counts),"cost":1.5}"#.utf8))
        XCTAssertEqual(row.total, 20)
        // 新的写出去再读回来
        var now = AITokenSummary.Split()
        now.antigravity = TokenCounts(input: 9, output: 0, cacheWrite: 0, cacheRead: 0, requests: 1)
        let back = try JSONDecoder().decode(AITokenSummary.Split.self, from: JSONEncoder().encode(now))
        XCTAssertEqual(back.antigravity.input, 9)
        XCTAssertEqual(back[.antigravity].requests, 1)
    }

    // MARK: 输出速度

    private func at(_ hms: String) -> Date { AITime.parse("2026-12-14T\(hms)Z")! }

    func testSpeedRunsFromTheCallToTheNextStep() throws {
        let path = transcript(conversationA)
        let long = String(repeating: "正文 ", count: 3000)
        write(path, [
            line(0, "USER_INPUT", source: "USER_EXPLICIT", at: "2026-12-14T07:00:00Z"),
            line(1, at: "2026-12-14T07:00:05Z", model: "gemini-4-neon-xhigh", tokens: (100, 1000, 1300), content: long),
            line(2, "GENERIC", at: "2026-12-14T07:00:18Z", content: long),
            line(3, at: "2026-12-14T07:00:20Z", model: "gemini-4-neon-xhigh", tokens: (100, 1000, 600)),
        ])
        try FileManager.default.setAttributes([.modificationDate: at("07:00:30")], ofItemAtPath: path)
        let meter = AITokenSpeed(roots: .init(claude: [], codex: [], antigravity: [brain]))
        XCTAssertEqual(meter.tool(for: realPath(path)), .antigravity)
        XCTAssertNil(meter.tool(for: realPath(path).replacingOccurrences(of: "transcript_full", with: "transcript")))
        XCTAssertEqual(meter.recentFiles(within: 300, now: at("07:01:00")).map(\.0), [realPath(path)])
        XCTAssertTrue(meter.recentFiles(within: 300, now: at("08:00:00")).isEmpty)

        meter.poll(path: path, tool: .antigravity, now: at("07:00:40"))
        // 第 1 步：07:00:05 → 下一步开始的 07:00:18；第 3 步是最后一行：07:00:20 → 写进文件的 07:00:30
        XCTAssertEqual(try XCTUnwrap(meter.speed(now: at("07:00:40"))), 1900.0 / 23, accuracy: 0.01)

        // 后面跟的是系统消息、你的下一条消息：隔了多久和回复用时没关系
        append(path, [
            line(4, "SYSTEM_MESSAGE", source: "SYSTEM", at: "2026-12-14T07:05:00Z"),
            line(5, at: "2026-12-14T07:05:01Z", model: "gemini-4-neon-xhigh", tokens: (1, 1, 500)),
            line(6, "USER_INPUT", source: "USER_EXPLICIT", at: "2026-12-14T07:09:00Z"),
            line(7, at: "2026-12-14T07:09:02Z", model: "gemini-4-neon-xhigh", tokens: (1, 1, 900)),
            line(8, "GENERIC", at: "2026-12-14T07:09:12Z"),
        ].joined(separator: "\n") + "\n")
        try FileManager.default.setAttributes([.modificationDate: at("07:09:12")], ofItemAtPath: path)
        meter.poll(path: path, tool: .antigravity, now: at("07:09:20"))
        XCTAssertEqual(try XCTUnwrap(meter.speed(now: at("07:09:20"))), 90, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(meter.speed(now: at("07:00:40"))), 1900.0 / 23, accuracy: 0.01, "第 3 步按写入时间记的那次没被改掉")
    }

    func testHeadFields() {
        let head = #"{"step_index":12,"source":"MODEL","type": "GENERIC","n":-5,"content":"say \"status\":\"X\" and \"m\":3"#
        XCTAssertEqual(AITokenSpeed.headField(head, "type"), "GENERIC")
        XCTAssertEqual(AITokenSpeed.headField(head, "step_index"), "12")
        XCTAssertEqual(AITokenSpeed.headField(head, "n"), "-5")
        XCTAssertNil(AITokenSpeed.headField(head, "status"), "正文里转义过的不算")
        XCTAssertNil(AITokenSpeed.headField(head, "m"))
        XCTAssertNil(AITokenSpeed.headField(head, "missing"))
    }
}
