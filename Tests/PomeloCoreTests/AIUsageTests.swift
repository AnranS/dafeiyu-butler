import DafeiyuWidgetUI
import Foundation
import XCTest
@testable import PomeloCore

final class AIUsageTests: XCTestCase {
    var tmp: String!

    override func setUp() {
        tmp = Paths.join(NSTemporaryDirectory(), "dafeiyu-ai-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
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

    // MARK: 时间

    func testTimestampParsing() {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for s in ["2026-12-13T10:22:53.781Z", "2024-02-29T23:59:59.000Z", "1999-01-01T00:00:00.5+08:00", "2026-07-04T12:00:00.250-05:30"] {
            let expected = iso.date(from: s)!
            XCTAssertEqual(AITime.parse(s)!.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.001, s)
        }
        XCTAssertEqual(AITime.parse("2026-12-13T10:22:53Z")!.timeIntervalSince1970, 1_797_157_373)
        XCTAssertNil(AITime.parse("not a date"))
        XCTAssertNil(AITime.parse("2026-13-01T00:00:00Z"))
        // resets_at：秒、毫秒、RFC 3339
        XCTAssertEqual(AITime.resetsAt(NSNumber(value: 1_797_693_059))?.timeIntervalSince1970, 1_797_693_059)
        XCTAssertEqual(AITime.resetsAt(NSNumber(value: 1_797_693_059_000))?.timeIntervalSince1970, 1_797_693_059)
        XCTAssertEqual(AITime.resetsAt("2026-12-19T15:10:59Z")?.timeIntervalSince1970, 1_797_693_059)
    }

    // MARK: Codex 额度

    func codexLine(_ ts: String, used: Double, minutes: Int, resets: Int, limitID: String? = "codex", plan: String = "pro") -> String {
        let id = limitID.map { "\"\($0)\"" } ?? "null"
        return #"{"timestamp":"\#(ts)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10}},"rate_limits":{"limit_id":\#(id),"primary":{"used_percent":\#(used),"window_minutes":\#(minutes),"resets_at":\#(resets)},"secondary":null,"credits":{"has_credits":true},"plan_type":"\#(plan)"}}}"#
    }

    func testCodexRateLimitsLine() {
        let s = AIQuota.parseCodexRateLimits(Data(codexLine("2026-12-13T10:22:53.781Z", used: 32, minutes: 10_080, resets: 1_797_693_059).utf8))
        XCTAssertEqual(s?.plan, "pro")
        XCTAssertEqual(s?.windows.count, 1)
        XCTAssertEqual(s?.windows.first?.minutes, 10_080)
        XCTAssertEqual(s?.windows.first?.usedPercent, 32)
        XCTAssertEqual(s?.windows.first?.resetsAt?.timeIntervalSince1970, 1_797_693_059)
        // 单个模型的额度不算
        XCTAssertNil(AIQuota.parseCodexRateLimits(Data(codexLine("2026-12-13T10:22:53Z", used: 5, minutes: 300, resets: 1, limitID: "premium").utf8)))
        // 老版本：resets_in_seconds
        let old = #"{"timestamp":"2026-12-13T10:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":120,"window_minutes":300,"resets_in_seconds":600}}}}"#
        let o = AIQuota.parseCodexRateLimits(Data(old.utf8))
        XCTAssertEqual(o?.windows.first?.usedPercent, 100, "超过 100 的按 100")
        XCTAssertEqual(o?.windows.first?.resetsAt, AITime.parse("2026-12-13T10:10:00Z"))
    }

    func testCodexAccountFromNewestRollout() {
        let now = AITime.parse("2026-12-13T12:00:00Z")!
        let resets = Int(now.timeIntervalSince1970) + 86_400
        let home = Paths.join(tmp, "codex")
        let p = Paths.join(home, "sessions/2026/12/13/rollout-2026-12-13T10-00-00-a.jsonl")
        write(p, [
            #"{"timestamp":"2026-12-13T10:00:00Z","type":"session_meta","payload":{}}"#,
            codexLine("2026-12-13T10:01:00Z", used: 10, minutes: 10_080, resets: resets),
            codexLine("2026-12-13T10:05:00Z", used: 12, minutes: 10_080, resets: resets),
            #"{"timestamp":"2026-12-13T10:06:00Z","type":"response_item","payload":{"type":"message"}}"#,
        ])
        let loc = AIQuota.Locations(codexHomes: [home], claudeDropDirs: [], personaWindows: nil)
        let list = AIQuota.collect(loc, now: now)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.name, "Codex Pro")
        XCTAssertEqual(list.first?.windows.first?.usedPercent, 12, "取最后一条")
        XCTAssertEqual(list.first?.sources, [.codexLog])
        // 重置时间已过的窗口不要
        XCTAssertTrue(AIQuota.collect(loc, now: now.addingTimeInterval(2 * 86_400)).isEmpty)
    }

    func testCodexConcurrentSessionsAndJitteredResetMerge() {
        let now = AITime.parse("2026-12-13T13:20:00Z")!
        let home = Paths.join(tmp, "codex")
        // 两个同时开着的会话：修改时间较新的文件里，额度记录反而较旧；同一个窗口的 resets_at 差了 318 秒
        let older = Paths.join(home, "sessions/2026/12/13/rollout-a.jsonl")
        let newer = Paths.join(home, "sessions/2026/12/13/rollout-b.jsonl")
        write(newer, [codexLine("2026-12-13T13:12:57Z", used: 42, minutes: 10_080, resets: 1_797_693_059)])
        write(older, [codexLine("2026-12-13T13:11:18Z", used: 41, minutes: 10_080, resets: 1_797_693_377),
                      #"{"timestamp":"2026-12-13T13:13:30Z","type":"response_item","payload":{"type":"message"}}"#])
        try? FileManager.default.setAttributes([.modificationDate: AITime.parse("2026-12-13T13:12:57Z")!], ofItemAtPath: newer)
        try? FileManager.default.setAttributes([.modificationDate: AITime.parse("2026-12-13T13:13:30Z")!], ofItemAtPath: older)
        let codex = AIQuota.codexAccount(home: home, now: now)
        XCTAssertEqual(codex?.windows.first?.usedPercent, 42, "按记录时间取最新的，不按文件修改时间")

        // Persona 里同一个账号（重置时间差 5 分钟）合成一个；重置时间差 11 小时的是另一个账号
        let persona = """
        {"codex:a":{"provider":"codex","name":"Codex Pro","plan":"pro","sampled_at":"2026-12-13T13:12:35Z",
          "windows":[{"label":"7d","window_minutes":10080,"used_percent":42,"resets_at":"2026-12-19T15:16:17Z"}]},
         "codex:b":{"provider":"codex","name":"Codex Plus","plan":"plus","sampled_at":"2026-12-13T12:00:00Z",
          "windows":[{"label":"7d","window_minutes":10080,"used_percent":10,"resets_at":"2026-12-19T04:01:45Z"}]},
         "claude:x":{"provider":"claude","name":"Claude Max","sampled_at":"2026-12-13T13:00:00Z",
          "windows":[{"label":"5h","window_minutes":300,"used_percent":20,"resets_at":"2026-12-13T15:00:00Z"}]},
         "claude:y":{"provider":"claude","name":"Claude Pro","sampled_at":"2026-12-13T13:00:00Z",
          "windows":[{"label":"5h","window_minutes":300,"used_percent":60,"resets_at":"2026-12-13T15:00:30Z"}]}}
        """
        let path = Paths.join(tmp, "windows.json")
        FileManager.default.createFile(atPath: path, contents: Data(persona.utf8))
        let list = AIQuota.collect(AIQuota.Locations(codexHomes: [home], claudeDropDirs: [], personaWindows: path), now: now)
        XCTAssertEqual(list.filter { $0.provider == "codex" }.count, 2)
        XCTAssertEqual(list.first { $0.plan == "pro" }?.sources, [.codexLog, .persona])
        XCTAssertEqual(list.filter { $0.provider == "claude" }.count, 2, "其他家仍要求重置时间相同")
        XCTAssertEqual(AIQuota.resetTolerance(provider: "codex", minutes: 300), 900)
        XCTAssertEqual(AIQuota.resetTolerance(provider: "codex", minutes: 10_080), 1200)
    }

    // MARK: Claude 状态栏、Persona、合并

    func testClaudeStatusLineSaveAndRead() {
        let now = Date()
        let five = Int(now.timeIntervalSince1970) + 3600, week = Int(now.timeIntervalSince1970) + 3 * 86_400
        let input = #"{"session_id":"s","cwd":"/Users/x/proj","model":{"id":"claude-opus-5-5","display_name":"Opus 5.5"},"workspace":{"current_dir":"/Users/x/proj"},"cost":{"total_cost_usd":1.2},"rate_limits":{"five_hour":{"used_percentage":23,"resets_at":\#(five)},"seven_day":{"used_percentage":41.4,"resets_at":\#(week)}}}"#
        let dir = Paths.join(tmp, "drop")
        XCTAssertTrue(ClaudeStatusLine.save(Data(input.utf8), dir: dir))
        let saved = Paths.join(dir, "claude.json")
        let obj = try? JSONSerialization.jsonObject(with: FileManager.default.contents(atPath: saved)!) as? [String: Any]
        XCTAssertEqual(obj?.keys.sorted(), ["rate_limits"], "只存额度，不存会话、目录、花费")
        let perms = (try? FileManager.default.attributesOfItem(atPath: saved)[.posixPermissions]) as? Int
        XCTAssertEqual(perms, 0o600)
        XCTAssertEqual(ClaudeStatusLine.line(Data(input.utf8)), "Opus 5.5 · proj · 5h 23% · 7d 41%")
        // 没有 rate_limits（API Key 登录）：不存
        XCTAssertFalse(ClaudeStatusLine.save(Data(#"{"model":{"display_name":"Opus"}}"#.utf8), name: "work", dir: dir))

        let list = AIQuota.collect(AIQuota.Locations(codexHomes: [], claudeDropDirs: [dir], personaWindows: nil), now: now)
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.provider, "claude")
        XCTAssertEqual(list.first?.windows.map(\.minutes), [300, 10_080])
        XCTAssertEqual(list.first?.fullest ?? 0, 41.4, accuracy: 0.001)
    }

    func testPersonaWindowsMergeWithOwnCodexAndHideEmails() {
        let now = AITime.parse("2026-12-13T12:00:00Z")!
        let resets = "2026-12-19T15:10:59Z"
        let persona = """
        {"codex:abc":{"provider":"codex","name":"Codex Pro","plan":"pro","sampled_at":"2026-12-13T11:00:00Z",
          "windows":[{"label":"7d","window_minutes":10080,"used_percent":30,"resets_at":"\(resets)"}]},
         "runtime:agy":{"provider":"agy","name":"Antigravity","sampled_at":"2026-12-13T11:30:00Z",
          "windows":[{"label":"7d","window_minutes":10080,"used_percent":4.7,"resets_at":"2026-12-20T00:42:45Z","model":"Gemini Models"},
                     {"label":"5h","window_minutes":300,"used_percent":0,"model":"Claude and GPT models"}]},
         "runtime:agy:x":{"provider":"agy","name":"someone@example.com","plan":"Google AI Ultra","sampled_at":"2026-12-13T11:30:00Z",
          "windows":[{"label":"7d","window_minutes":10080,"used_percent":4.7,"resets_at":"2026-12-20T00:42:45Z","model":"Gemini Models"},
                     {"label":"5h","window_minutes":300,"used_percent":0,"model":"Claude and GPT models"}]},
         "old":{"provider":"codex","name":"Codex","sampled_at":"2026-12-01T00:00:00Z","windows":[{"label":"5h","window_minutes":300,"used_percent":99}]}}
        """
        let path = Paths.join(tmp, "windows.json")
        FileManager.default.createFile(atPath: path, contents: Data(persona.utf8))
        let home = Paths.join(tmp, "codex")
        write(Paths.join(home, "sessions/2026/12/13/rollout-b.jsonl"),
              [codexLine("2026-12-13T11:50:00Z", used: 33, minutes: 10_080, resets: Int(AITime.parse(resets)!.timeIntervalSince1970))])
        let list = AIQuota.collect(AIQuota.Locations(codexHomes: [home], claudeDropDirs: [], personaWindows: path), now: now)
        XCTAssertEqual(list.count, 2, "Codex 本机 + Persona 合成一个；Persona 里重复的 Antigravity 合成一个；3 天前的样本不要")
        let codex = list.first { $0.provider == "codex" }
        XCTAssertEqual(codex?.windows.first?.usedPercent, 33, "取最新的样本")
        XCTAssertEqual(codex?.sources, [.codexLog, .persona])
        let agy = list.first { $0.provider == "agy" }
        XCTAssertEqual(agy?.name, "Antigravity")
        XCTAssertEqual(agy?.plan, "Google AI Ultra")
        XCTAssertFalse(list.contains { $0.name.contains("@") }, "不显示邮箱")
        XCTAssertEqual(list.first?.provider, "codex", "按最紧张的窗口排序")
    }

    // MARK: Antigravity（agy usage）

    /// `agy usage --json` 输出的样子（数字是编的）
    static let agyUsageJSON = """
    {"conversation_id":"","status":"SUCCESS","response":"Usage","num_turns":0,
     "usage":{"input_tokens":0,"output_tokens":0,"total_tokens":0},
     "command":{"name":"usage","data":{"description":"Quota","groups":[
       {"name":"Gemini Models","description":"x","buckets":[
         {"id":"gemini-weekly","name":"Weekly Limit Remaining","window":"weekly","remaining_fraction":0.4,"reset_time":"2026-12-20T00:42:45Z"},
         {"id":"gemini-5h","name":"Five Hour Limit Remaining","window":"5h","remaining_fraction":0.9,"reset_time":"2026-12-19T15:12:55Z"}]},
       {"name":"Claude and GPT models","description":"y","buckets":[
         {"id":"3p-weekly","window":"weekly","remaining_fraction":1},
         {"id":"3p-5h","window":"5h","reset_time":"2026-12-19T16:00:00Z"},
         {"id":"odd","window":"5h"},
         {"id":"unknown","window":"fortnightly","remaining_fraction":0.5}]}]}}}
    """

    func testAgyUsageParsing() {
        let now = AITime.parse("2026-12-19T12:00:00Z")!
        let a = AIQuota.parseAgyUsage(Data(Self.agyUsageJSON.utf8), sampledAt: now, now: now)
        XCTAssertEqual(a?.provider, "agy")
        XCTAssertEqual(a?.name, "Antigravity")
        XCTAssertEqual(a?.sources, [.agyUsage])
        let w = a?.windows ?? []
        XCTAssertEqual(w.count, 4, "看不懂的窗口、还剩多少和重置时间都没写的不算")
        func find(_ model: String, _ minutes: Int) -> AIQuotaWindow? { w.first { $0.model == model && $0.minutes == minutes } }
        XCTAssertEqual(find("Gemini Models", 10_080)?.usedPercent ?? -1, 60, accuracy: 0.001, "给的是还剩的比例：已用 = 1 − 它")
        XCTAssertEqual(find("Gemini Models", 10_080)?.remainingPercent ?? -1, 40, accuracy: 0.001)
        XCTAssertEqual(find("Gemini Models", 300)?.usedPercent ?? -1, 10, accuracy: 0.001)
        XCTAssertEqual(find("Claude and GPT models", 10_080)?.usedPercent, 0, "没用过：还剩 100%")
        XCTAssertEqual(find("Claude and GPT models", 300)?.usedPercent, 100, "没写还剩多少、但有重置时间：用完了")
        XCTAssertNil(AIQuota.parseAgyUsage(Data("not json".utf8), sampledAt: now, now: now))
        // 5 小时的窗口过了重置时间就不要了
        let later = AITime.parse("2026-12-19T16:30:00Z")!
        XCTAssertEqual(AIQuota.parseAgyUsage(Data(Self.agyUsageJSON.utf8), sampledAt: later, now: later)?.windows.count, 2)
    }

    func testAgyUsageReplacesStalePersonaNumbers() {
        let now = AITime.parse("2026-12-19T12:00:00Z")!
        // Persona 三天前记下的（那时这一周才用了 20%），同一个一周窗口
        let persona = """
        {"runtime:agy:x":{"provider":"agy","name":"someone@example.com","plan":"Google AI Ultra","sampled_at":"2026-12-16T13:00:00Z",
          "windows":[{"label":"7d","window_minutes":10080,"used_percent":20,"resets_at":"2026-12-20T00:42:45Z","model":"Gemini Models"},
                     {"label":"7d","window_minutes":10080,"used_percent":0,"model":"Claude and GPT models"},
                     {"label":"1d","window_minutes":1440,"used_percent":50,"resets_at":"2026-12-19T20:00:00Z","model":"Gemini Models"}]}}
        """
        let personaPath = Paths.join(tmp, "windows.json")
        FileManager.default.createFile(atPath: personaPath, contents: Data(persona.utf8))
        let cache = Paths.join(tmp, "AIUsage/agy-usage.json")
        let loc = AIQuota.Locations(codexHomes: [], claudeDropDirs: [], personaWindows: personaPath, agyUsageFile: cache)
        let sampled = now.addingTimeInterval(-60)
        AIQuota.saveAgyUsage(AIQuota.parseAgyUsage(Data(Self.agyUsageJSON.utf8), sampledAt: sampled, now: now)!, to: cache)
        XCTAssertEqual((try? FileManager.default.attributesOfItem(atPath: cache))?[.posixPermissions] as? Int, 0o600)

        let list = AIQuota.collect(loc, now: now)
        XCTAssertEqual(list.count, 1, "agy usage 和 Persona 里的 Antigravity 是同一个账号")
        let agy = list.first
        XCTAssertEqual(agy?.sources, [.agyUsage], "Persona 的旧数字不用")
        XCTAssertEqual(agy?.plan, "Google AI Ultra", "套餐名还是从 Persona 来")
        XCTAssertEqual(agy?.windows.first { $0.model == "Gemini Models" && $0.minutes == 10_080 }?.usedPercent ?? -1, 60, accuracy: 0.001)
        XCTAssertFalse(agy?.windows.contains { $0.minutes == 1440 } ?? true, "旧样本里多出来的窗口也不补")
        XCTAssertEqual(agy?.sampledAt.timeIntervalSince1970 ?? 0, sampled.timeIntervalSince1970, accuracy: 1)
        XCTAssertFalse(list.contains { $0.name.contains("@") })

        // 存的样本超过 3 天：不用，退回 Persona 的
        AIQuota.saveAgyUsage(AIQuota.parseAgyUsage(Data(Self.agyUsageJSON.utf8), sampledAt: now.addingTimeInterval(-4 * 86_400), now: now)!, to: cache)
        XCTAssertEqual(AIQuota.collect(loc, now: now).first?.sources, [.persona])
    }

    /// 用一个假的 agy 走一遍：参数对才输出；成功了存下来，失败时原来存的不动
    func testRefreshAgyUsageRunsCommandAndKeepsOldSampleOnFailure() throws {
        let bin = Paths.join(tmp, "bin")
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        let fake = Paths.join(bin, "agy")
        let script = "#!/bin/sh\n[ \"$1\" = usage ] && [ \"$2\" = --json ] || exit 2\n[ -f \"$(dirname \"$0\")/fail\" ] && exit 1\ncat <<'EOF'\n" + Self.agyUsageJSON + "\nEOF\n"
        FileManager.default.createFile(atPath: fake, contents: Data(script.utf8), attributes: [.posixPermissions: 0o755])
        let cache = Paths.join(tmp, "AIUsage/agy-usage.json")
        let a = AIQuota.refreshAgyUsage(executable: fake, file: cache)
        XCTAssertNotNil(a)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache))
        let saved = try Data(contentsOf: URL(fileURLWithPath: cache))
        let text = String(decoding: saved, as: UTF8.self)
        XCTAssertFalse(text.contains("SUCCESS") || text.contains("Limit Remaining"), "只存窗口的数字，不存输出里别的东西")
        FileManager.default.createFile(atPath: Paths.join(bin, "fail"), contents: Data())
        XCTAssertNil(AIQuota.refreshAgyUsage(executable: fake, file: cache))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: cache)), saved, "失败时原来存的不动")
    }

    // MARK: 节奏

    func testPaceAndProjection() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func w(_ used: Double, resetsIn: TimeInterval) -> AIQuotaWindow {
            AIQuotaWindow(minutes: 300, usedPercent: used, resetsAt: now.addingTimeInterval(resetsIn))
        }
        // 5 小时窗口过了一半：预期 50%
        XCTAssertEqual(AIQuota.pace(w(50, resetsIn: 9000), now: now)?.expected ?? 0, 50, accuracy: 0.001)
        XCTAssertEqual(AIQuota.pace(w(56, resetsIn: 9000), now: now)?.state, .ahead)
        XCTAssertEqual(AIQuota.pace(w(54, resetsIn: 9000), now: now)?.state, .onTrack)
        XCTAssertEqual(AIQuota.pace(w(44, resetsIn: 9000), now: now)?.state, .behind)
        XCTAssertNil(AIQuota.pace(w(10, resetsIn: 17_900), now: now), "开头 5% 不判断")
        XCTAssertNil(AIQuota.pace(AIQuotaWindow(minutes: 300, usedPercent: 10, resetsAt: nil), now: now))
        // 1 小时用了 50%：再 1 小时用完，在重置（4 小时后）之前
        XCTAssertEqual(AIQuota.projectedExhaustion(w(50, resetsIn: 4 * 3600), now: now)?.timeIntervalSince(now) ?? 0, 3600, accuracy: 1)
        XCTAssertNil(AIQuota.projectedExhaustion(w(10, resetsIn: 4 * 3600), now: now), "重置前用不完")
        XCTAssertEqual(AIQuota.shortLabel(300), "5h")
        XCTAssertEqual(AIQuota.shortLabel(10_080), "7d")
        XCTAssertEqual(AIQuota.minutesFromLabel("1w"), 10_080)
    }

    // MARK: Token 账本

    func claudeAssistant(_ id: String, req: String, ts: String, model: String = "claude-opus-5-5",
                         input: Int = 10, output: Int, cacheWrite: Int = 100, cacheRead: Int = 1000) -> String {
        #"{"parentUuid":"p","isSidechain":false,"type":"assistant","message":{"id":"\#(id)","type":"message","role":"assistant","model":"\#(model)","content":[{"type":"text","text":"hi"}],"usage":{"input_tokens":\#(input),"cache_creation_input_tokens":\#(cacheWrite),"cache_read_input_tokens":\#(cacheRead),"output_tokens":\#(output)}},"requestId":"\#(req)","uuid":"u-\#(id)-\#(output)","timestamp":"\#(ts)"}"#
    }

    func ledger(now: Date) -> AITokenLedger {
        AITokenLedger(directory: Paths.join(tmp, "ledger"), roots: .init(claude: [Paths.join(tmp, "claude")], codex: [Paths.join(tmp, "codex")]))
    }

    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func testClaudeLedgerDedupesStreamingAndCopiesAndReadsIncrementally() {
        let now = AITime.parse("2026-12-13T20:00:00Z")!
        let a = Paths.join(tmp, "claude/-Users-x-proj/s1.jsonl")
        write(a, [
            claudeAssistant("msg_2", req: "req_2", ts: "2026-12-12T09:00:00Z", model: "claude-fable-5-2", output: 7),
            #"{"type":"assistant","message":{"id":"msg_s","model":"<synthetic>","usage":{"input_tokens":0,"output_tokens":0}},"requestId":"r","timestamp":"2026-12-13T09:59:00Z"}"#,
            #"{"type":"user","message":{"role":"user","content":"usage?"},"timestamp":"2026-12-13T10:00:00Z"}"#,
            // 同一条消息流式输出：两行，第二行输出更多
            claudeAssistant("msg_1", req: "req_1", ts: "2026-12-13T10:00:01Z", output: 5),
            claudeAssistant("msg_1", req: "req_1", ts: "2026-12-13T10:00:02Z", output: 50),
        ])
        // 续聊：新文件复制了 msg_1（比原文件新，算在原文件上）
        Thread.sleep(forTimeInterval: 0.01)
        write(Paths.join(tmp, "claude/-Users-x-proj/s1/subagents/agent-1.jsonl"), [
            claudeAssistant("msg_1", req: "req_1", ts: "2026-12-13T10:00:02Z", output: 50),
            claudeAssistant("msg_3", req: "req_3", ts: "2026-12-13T11:00:00Z", model: "claude-sonnet-5-5", output: 3),
        ])
        let l = ledger(now: now)
        var s = l.refresh(now: now, calendar: utc)
        // msg_1：10 + 50 + 100 + 1000；msg_3：10 + 3 + 100 + 1000
        XCTAssertEqual(s.today.claude.total, 1160 + 1113)
        XCTAssertEqual(s.today.claude.output, 53)
        XCTAssertEqual(s.today.claude.requests, 2)
        XCTAssertEqual(s.week.claude.total, 1160 + 1113 + 1117)
        XCTAssertEqual(s.modelsWeek.map(\.model).sorted(), ["claude-fable-5-2", "claude-opus-5-5", "claude-sonnet-5-5"])
        XCTAssertEqual(s.hourly[10].claude, 1160)
        XCTAssertEqual(s.daily.last?.claude, 1160 + 1113)
        XCTAssertEqual(s.tools, [.claude])

        // 追加：流式的下一行（同一条消息）+ 一条还没写完的行
        append(a, claudeAssistant("msg_1", req: "req_1", ts: "2026-12-13T10:00:03Z", output: 80) + "\n")
        append(a, String(claudeAssistant("msg_4", req: "req_4", ts: "2026-12-13T12:00:00Z", output: 1).prefix(40)))
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.claude.output, 83, "msg_1 的输出从 50 变成 80，只补差值")
        XCTAssertEqual(s.today.claude.requests, 2)
        // 写完那一行
        append(a, String(claudeAssistant("msg_4", req: "req_4", ts: "2026-12-13T12:00:00Z", output: 1).dropFirst(40)) + "\n")
        s = l.refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.claude.requests, 3)
        XCTAssertEqual(s.today.claude.output, 84)

        // 换一个新的账本对象（重新从磁盘读）结果一样
        let again = ledger(now: now).refresh(now: now, calendar: utc)
        XCTAssertEqual(again.today.claude.total, s.today.claude.total)
        XCTAssertEqual(ledger(now: now).cachedSummary(now: now, calendar: utc)?.week.claude.total, s.week.claude.total)
    }

    func testCodexLedgerRecordsAndTokenCountFallback() {
        let now = AITime.parse("2026-12-13T20:00:00Z")!
        func record(_ rid: String, _ ts: String, input: Int, cached: Int, output: Int) -> String {
            #"{"timestamp":"\#(ts)","type":"token_usage_record","payload":{"response_id":"\#(rid)","model":"gpt-6.3-astra","usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"cache_write_input_tokens":0,"output_tokens":\#(output),"reasoning_output_tokens":0,"total_tokens":\#(input + output)}}}"#
        }
        func count(_ ts: String, input: Int, cached: Int, output: Int) -> String {
            #"{"timestamp":"\#(ts)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(output),"total_tokens":\#(input + output)}},"rate_limits":null}}"#
        }
        // 新版本：token_usage_record（同一个 response_id 只算一次），token_count 不再用
        write(Paths.join(tmp, "codex/2026/12/13/rollout-new.jsonl"), [
            #"{"timestamp":"2026-12-13T09:00:00Z","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}"#,
            record("resp_1", "2026-12-13T09:00:01Z", input: 1000, cached: 800, output: 50),
            count("2026-12-13T09:00:01Z", input: 1000, cached: 800, output: 50),
            record("resp_1", "2026-12-13T09:00:01Z", input: 1000, cached: 800, output: 50),
            record("resp_2", "2026-12-13T09:05:00Z", input: 2000, cached: 1500, output: 20),
        ])
        // 老版本：只有 token_count（累计值），用差值，模型取 turn_context
        write(Paths.join(tmp, "codex/2026/12/12/rollout-old.jsonl"), [
            #"{"timestamp":"2026-12-12T09:00:00Z","type":"turn_context","payload":{"model":"gpt-5-codex"}}"#,
            count("2026-12-12T09:00:01Z", input: 100, cached: 0, output: 10),
            count("2026-12-12T09:00:02Z", input: 100, cached: 0, output: 10),
            count("2026-12-12T09:01:00Z", input: 300, cached: 150, output: 30),
        ])
        let s = ledger(now: now).refresh(now: now, calendar: utc)
        XCTAssertEqual(s.today.codex.input, 200 + 500, "input_tokens 含命中缓存的部分，要减掉")
        XCTAssertEqual(s.today.codex.cacheRead, 800 + 1500)
        XCTAssertEqual(s.today.codex.output, 70)
        XCTAssertEqual(s.today.codex.requests, 2)
        XCTAssertEqual(s.week.codex.total, 3070 + 330)
        XCTAssertEqual(s.modelsWeek.first { $0.model == "gpt-5-codex" }?.counts.total, 330)
        XCTAssertEqual(s.modelsWeek.first { $0.model == "gpt-5-codex" }?.counts.requests, 2, "重复的 token_count 不算")
    }

    // MARK: 显示、小组件快照

    func testFormatting() {
        XCTAssertEqual(TokenFormat.short(117_363_661), "117M")
        XCTAssertEqual(TokenFormat.short(4_363_752_818), "4.36B")
        XCTAssertEqual(TokenFormat.short(151_234), "151K")
        XCTAssertEqual(TokenFormat.short(999), "999")
        XCTAssertEqual(TokenFormat.modelName("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(TokenFormat.modelName("claude-sonnet-4-5-20250929"), "Sonnet 4.5")
        XCTAssertEqual(TokenFormat.modelName("gpt-6.3-astra"), "gpt-6.3-astra")
        XCTAssertEqual(WidgetFormat.tokens(2_302_455_917, .en), "2.3B")
        XCTAssertEqual(WidgetFormat.tokens(2_302_455_917, .zhHans), "2.3B", "中文也用 B")
        XCTAssertEqual(WidgetFormat.bytes(205_130_000_000), "205 GB")
    }

    func testWidgetSnapshotRoundTrip() {
        let path = Paths.join(tmp, "Widgets/snapshot.json")
        let snap = WidgetSamples.sample(lang: "en", now: Date(timeIntervalSince1970: 1_797_000_000))
        XCTAssertTrue(WidgetSnapshotStore.write(snap, to: path))
        XCTAssertFalse(WidgetSnapshotStore.write(snap, to: path), "内容没变不重写")
        XCTAssertEqual(WidgetSnapshotStore.read(from: path), snap)
        XCTAssertEqual(WidgetLanguage(snapshot: "en"), .en)
        XCTAssertEqual(WidgetLanguage(snapshot: "zh-Hans"), .zhHans)
        XCTAssertEqual(snap.ai?.accounts.first?.tightest?.usedPercent, 63)
    }
}

final class VersionCompareTests: XCTestCase {
    func testOrdering() {
        XCTAssertTrue(VersionCompare.isNewer("2.10.0", than: "2.9.1"))
        XCTAssertTrue(VersionCompare.isNewer("v2.2.0", than: "2.1.0"))
        XCTAssertTrue(VersionCompare.isNewer("2.1.1", than: "2.1"))
        XCTAssertFalse(VersionCompare.isNewer("2.1.0", than: "2.1"))
        XCTAssertFalse(VersionCompare.isNewer("1.0.0", than: "2.1.0"))
        XCTAssertFalse(VersionCompare.isNewer("2.2.0-beta", than: "2.2.0"))
        XCTAssertTrue(VersionCompare.isNewer("3", than: "2.99.99"))
    }
}

final class AIPricingAndProjectTests: XCTestCase {
    var tmp: String!

    override func setUp() {
        tmp = Paths.join(NSTemporaryDirectory(), "dafeiyu-price-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
    }

    func write(_ path: String, _ lines: [String], modified: Date? = nil) {
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: path, contents: Data((lines.joined(separator: "\n") + "\n").utf8))
        if let modified { try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: path) }
    }

    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func assistant(_ id: String, ts: String, model: String = "claude-opus-5-5", output: Int = 1000) -> String {
        #"{"type":"assistant","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":10,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":\#(output)}},"requestId":"r-\#(id)","timestamp":"\#(ts)"}"#
    }

    func testPriceLookup() {
        let t = AIPricing.builtIn
        XCTAssertEqual(AIPricing.price(for: "claude-opus-5-5", in: t), ModelPrice(input: 4, output: 20, cacheWrite: 5, cacheRead: 0.2))
        XCTAssertEqual(AIPricing.price(for: "us.anthropic.claude-opus-5-5", in: t)?.input, 4)
        XCTAssertEqual(AIPricing.price(for: "claude-opus-4-6[1m]", in: t)?.input, 5)
        XCTAssertEqual(AIPricing.price(for: "claude-haiku-4-5-20251001", in: t)?.input, 1)
        XCTAssertEqual(AIPricing.price(for: "claude-fable-5-2", in: t)?.cacheWrite, 10)
        XCTAssertNil(AIPricing.price(for: "claude-opus-5-6", in: t), "没收录的新版本不能按旧版本算")
        XCTAssertNil(AIPricing.price(for: "codex-auto-review", in: t))
        XCTAssertEqual(AIPricing.price(for: "gpt-6.3-astra", in: t), ModelPrice(input: 8, output: 40, cacheWrite: 8, cacheRead: 0.4))
        XCTAssertEqual(AIPricing.price(for: "gpt-6.1-sol-2026-10-01", in: t)?.input, 2)
    }

    func testCostAndEstimate() {
        let m = TokenCounts(input: 1_000_000, output: 1_000_000, cacheWrite: 1_000_000, cacheRead: 1_000_000, requests: 3)
        XCTAssertEqual(AIPricing.cost(m, AIPricing.builtIn["claude-opus-5-5"]!), 4 + 20 + 5 + 0.2, accuracy: 1e-9)
        let rows = [
            AITokenSummary.ModelRow(tool: .claude, model: "claude-opus-5-5", counts: m),
            AITokenSummary.ModelRow(tool: .codex, model: "gpt-6.2-sol", counts: TokenCounts(input: 2_000_000, output: 0, cacheWrite: 0, cacheRead: 0, requests: 1)),
            AITokenSummary.ModelRow(tool: .codex, model: "codex-auto-review", counts: TokenCounts(input: 500, output: 0, cacheWrite: 0, cacheRead: 0, requests: 1)),
        ]
        let e = AIPricing.estimate(rows, table: AIPricing.builtIn)
        XCTAssertEqual(e.claude, 29.2, accuracy: 1e-9)
        XCTAssertEqual(e.codex, 4, accuracy: 1e-9)
        XCTAssertEqual(e.total, 33.2, accuracy: 1e-9)
        XCTAssertEqual(e.unpriced, ["codex-auto-review"])
        XCTAssertEqual(e.unpricedTokens, 500)
        XCTAssertNil(e.byModel["codex/codex-auto-review"])
        XCTAssertEqual(CostFormat.usd(0), "$0")
        XCTAssertEqual(CostFormat.usd(0.004), "<$0.01")
        XCTAssertEqual(CostFormat.usd(12.5), "$12.50")
        XCTAssertEqual(CostFormat.usd(123.4), "$123")
        XCTAssertEqual(CostFormat.usd(1234.5), "$1,235")
    }

    func testProjectsFromSessionWorkingDirectory() {
        let now = AITime.parse("2026-12-13T20:00:00Z")!
        // Claude Code：开头几行没有 cwd，第一条带 cwd 的记录就是项目
        write(Paths.join(tmp, "claude/-Users-x-proj-a/s1.jsonl"), [
            #"{"type":"summary","summary":"hello","leafUuid":"l"}"#,
            #"{"type":"user","cwd":"/Users/x/proj-a","message":{"role":"user","content":"hi"},"timestamp":"2026-12-13T10:00:00Z"}"#,
            assistant("m1", ts: "2026-12-13T10:00:01Z"),
        ])
        // 没有 cwd 的记录：项目记为空
        write(Paths.join(tmp, "claude/-Users-x-other/s2.jsonl"), [assistant("m2", ts: "2026-12-13T11:00:00Z", output: 10)])
        // Codex：session_meta 里的 cwd
        write(Paths.join(tmp, "codex/2026/12/13/rollout-1.jsonl"), [
            #"{"timestamp":"2026-12-13T09:00:00Z","type":"session_meta","payload":{"id":"s","cwd":"/Users/x/proj-b","originator":"codex_cli_rs"}}"#,
            #"{"timestamp":"2026-12-13T09:00:01Z","type":"token_usage_record","payload":{"response_id":"r1","model":"gpt-6.3-astra","usage":{"input_tokens":1000000,"cached_input_tokens":0,"cache_write_input_tokens":0,"output_tokens":0,"total_tokens":1000000}}}"#,
        ])
        let ledger = AITokenLedger(directory: Paths.join(tmp, "ledger"),
                                   roots: .init(claude: [Paths.join(tmp, "claude")], codex: [Paths.join(tmp, "codex")]))
        let s = ledger.refresh(now: now, calendar: utc)
        let byPath = Dictionary(uniqueKeysWithValues: s.projectsToday.map { ($0.path, $0) })
        XCTAssertEqual(Set(byPath.keys), ["/Users/x/proj-a", "/Users/x/proj-b", ""])
        XCTAssertEqual(byPath["/Users/x/proj-a"]?.claude.total, 10 + 1000 + 100 + 1000)
        XCTAssertEqual(byPath["/Users/x/proj-a"]?.name, "proj-a")
        XCTAssertEqual(byPath["/Users/x/proj-b"]?.codex.input, 1_000_000)
        XCTAssertEqual(byPath["/Users/x/proj-b"]?.cost ?? 0, 8, accuracy: 1e-9)
        XCTAssertEqual(byPath[""]?.name, "")
        XCTAssertEqual(s.projectsToday.first?.path, "/Users/x/proj-b", "按用量从多到少")
        // 7 天、30 天里也有
        XCTAssertEqual(s.projectsMonth.count, 3)
    }

    func testFirstReadShowsRecentFilesFirst() {
        let now = AITime.parse("2026-12-13T20:00:00Z")!
        write(Paths.join(tmp, "claude/p/old.jsonl"), [assistant("old", ts: "2026-12-10T10:00:00Z")], modified: now.addingTimeInterval(-3 * 86_400))
        write(Paths.join(tmp, "claude/p/new.jsonl"), [assistant("new", ts: "2026-12-13T10:00:00Z")], modified: now.addingTimeInterval(-3600))
        let ledger = AITokenLedger(directory: Paths.join(tmp, "ledger"), roots: .init(claude: [Paths.join(tmp, "claude")], codex: []))
        ledger.twoPhaseBytes = 1
        var early: AITokenSummary?
        let final = ledger.refresh(now: now, calendar: utc, partial: { early = $0 })
        XCTAssertNotNil(early)
        XCTAssertEqual(early?.today.claude.requests, 1)
        XCTAssertEqual(early?.week.claude.requests, 1, "先交出的汇总里还没有旧文件")
        XCTAssertEqual(final.week.claude.requests, 2)
        XCTAssertEqual(final.today.claude.requests, 1)
        // 不是第一次（要读的很少）时不分两段
        var again: AITokenSummary?
        ledger.twoPhaseBytes = 256 << 20
        _ = ledger.refresh(now: now, calendar: utc, partial: { again = $0 })
        XCTAssertNil(again)
    }
}
