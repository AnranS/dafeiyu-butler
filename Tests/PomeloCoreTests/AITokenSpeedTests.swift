import XCTest
@testable import PomeloCore

final class AITokenSpeedTests: XCTestCase {
    private var dir = ""

    override func setUpWithError() throws {
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("ai-speed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    private func t(_ hms: String) -> Date { AITime.parse("2026-12-14T\(hms).000Z")! }

    private func write(_ name: String, _ text: String) -> String {
        let path = (dir as NSString).appendingPathComponent(name)
        FileManager.default.createFile(atPath: path, contents: Data(text.utf8))
        return path
    }

    private func append(_ path: String, _ text: String) throws {
        let fh = try XCTUnwrap(FileHandle(forWritingAtPath: path))
        fh.seekToEndOfFile()
        fh.write(Data(text.utf8))
        try fh.close()
    }

    private func user(_ uuid: String, _ hms: String, parent: String? = nil) -> String {
        let p = parent.map { "\"\($0)\"" } ?? "null"
        return #"{"type":"user","uuid":"\#(uuid)","parentUuid":\#(p),"timestamp":"2026-12-14T\#(hms).000Z","message":{"role":"user","content":"hi"}}"# + "\n"
    }

    private func assistant(_ uuid: String, _ hms: String, parent: String, id: String, out: Int, model: String = "claude-x") -> String {
        #"{"type":"assistant","uuid":"\#(uuid)","parentUuid":"\#(parent)","timestamp":"2026-12-14T\#(hms).000Z","requestId":"r-\#(id)","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":3,"output_tokens":\#(out)}}}"# + "\n"
    }

    func testClaudeMergesBlocksAndStartsAtParentLine() throws {
        let path = write("claude.jsonl",
                         user("u1", "07:00:00")
                         + assistant("a1", "07:00:40", parent: "u1", id: "m1", out: 4000)
                         + assistant("a2", "07:00:50", parent: "a1", id: "m1", out: 4000)
                         + user("t1", "07:00:51", parent: "a2")
                         + assistant("a3", "07:01:21", parent: "t1", id: "m2", out: 1500)
                         + assistant("s1", "07:01:22", parent: "a3", id: "m3", out: 99, model: "<synthetic>"))
        let meter = AITokenSpeed(roots: .init(claude: [dir], codex: []))
        meter.poll(path: path, tool: .claude, now: t("07:01:30"))
        // m1：07:00:00 → 07:00:50，4000；m2：07:00:51 → 07:01:21，1500；中间跑工具的 1 秒不算
        XCTAssertEqual(try XCTUnwrap(meter.speed(now: t("07:01:30"))), 5500.0 / 80, accuracy: 0.01)
        // 2 分钟窗口：m1 移出去以后只剩 m2
        XCTAssertEqual(try XCTUnwrap(meter.speed(now: t("07:03:00"))), 1500.0 / 30, accuracy: 0.01)
        XCTAssertNil(meter.speed(now: t("07:03:30")))
    }

    func testUnfinishedLastLineIsReadNextTime() throws {
        let full = assistant("a2", "07:00:50", parent: "a1", id: "m1", out: 4000)
        let half = full.index(full.startIndex, offsetBy: 40)
        let path = write("claude.jsonl", user("u1", "07:00:00") + assistant("a1", "07:00:40", parent: "u1", id: "m1", out: 4000)
                         + String(full[..<half]))
        let meter = AITokenSpeed(roots: .init(claude: [dir], codex: []))
        meter.poll(path: path, tool: .claude, now: t("07:01:00"))
        XCTAssertEqual(try XCTUnwrap(meter.speed(now: t("07:01:00"))), 100, accuracy: 0.01)
        try append(path, String(full[half...]))
        meter.poll(path: path, tool: .claude, now: t("07:01:00"))
        // 同一条回复的第二行：只延长用时，不重复算 token
        XCTAssertEqual(try XCTUnwrap(meter.speed(now: t("07:01:00"))), 80, accuracy: 0.01)
    }

    func testStartsNearTheEndOfABigFile() throws {
        var text = ""
        while text.utf8.count < Int(AITokenSpeed.primeBytes) + 50_000 {
            text += user("f\(text.utf8.count)", "06:00:00")
        }
        let path = write("claude.jsonl", text + user("u1", "07:00:00") + assistant("a1", "07:00:20", parent: "u1", id: "m1", out: 1000))
        let meter = AITokenSpeed(roots: .init(claude: [dir], codex: []))
        meter.poll(path: path, tool: .claude, now: t("07:00:30"))
        XCTAssertEqual(try XCTUnwrap(meter.speed(now: t("07:00:30"))), 50, accuracy: 0.01)
    }

    func testCodexUsesTotalDeltasAndLastInput() throws {
        func line(_ hms: String, _ type: String, _ payload: String) -> String {
            #"{"timestamp":"2026-12-14T\#(hms).000Z","type":"\#(type)","payload":\#(payload)}"# + "\n"
        }
        func tokens(_ total: Int, _ last: Int) -> String {
            #"{"type":"token_count","info":{"total_token_usage":{"output_tokens":\#(total)},"last_token_usage":{"output_tokens":\#(last)}}}"#
        }
        let path = write("rollout-x.jsonl",
                         line("07:00:00", "turn_context", "{}")
                         + line("07:00:10", "event_msg", tokens(200, 200))
                         + line("07:00:11", "event_msg", tokens(200, 200))   // 同一次回复又报了一遍
                         + line("07:00:20", "response_item", #"{"type":"function_call_output","call_id":"c1","output":"ok"}"#)
                         + line("07:00:25", "event_msg", tokens(350, 150))
                         + line("07:00:26", "event_msg", #"{"type":"token_count","info":null}"#))
        let meter = AITokenSpeed(roots: .init(claude: [], codex: [dir]))
        meter.poll(path: path, tool: .codex, now: t("07:00:30"))
        // 07:00:00 → 07:00:10 输出 200，07:00:20 → 07:00:25 输出 150
        XCTAssertEqual(try XCTUnwrap(meter.speed(now: t("07:00:30"))), 350.0 / 15, accuracy: 0.01)
    }

    func testConcurrentRepliesAddUpAndBogusOnesAreIgnored() throws {
        let base = t("07:00:00")
        func r(_ from: Double, _ to: Double, _ out: Int64) -> AITokenSpeed.Response {
            .init(tool: .claude, start: base.addingTimeInterval(from), end: base.addingTimeInterval(to), output: out)
        }
        // 两个会话同时在跑：用时取并集（15 秒），速度加起来
        XCTAssertEqual(try XCTUnwrap(AITokenSpeed.speed(of: [r(0, 10, 1000), r(5, 15, 1000), r(20, 20.1, 900)])),
                       2000.0 / 15, accuracy: 0.01)
        XCTAssertNil(AITokenSpeed.speed(of: [r(0, 0.1, 50)]))
    }

    func testToolForPath() throws {
        // 根目录存在时按真实路径比（临时目录其实在 /private/var 下），不存在时用原路径
        try FileManager.default.createDirectory(atPath: dir + "/claude", withIntermediateDirectories: true)
        func real(_ p: String) -> String {
            guard let r = realpath(p, nil) else { return p }
            defer { free(r) }
            return String(cString: r)
        }
        let claude = real(dir + "/claude"), codex = dir + "/codex"
        let meter = AITokenSpeed(roots: .init(claude: [dir + "/claude"], codex: [dir + "/codex"]))
        XCTAssertEqual(meter.tool(for: claude + "/proj/s.jsonl"), .claude)
        XCTAssertEqual(meter.tool(for: codex + "/2026/12/14/rollout-1.jsonl"), .codex)
        XCTAssertNil(meter.tool(for: codex + "/2026/12/14/other.jsonl"))
        XCTAssertNil(meter.tool(for: claude + "/proj/s.json"))
    }
}
