import XCTest
@testable import PomeloCore

/// 智能体状态提醒：钩子输入的解析、事件 → 状态、会话表、通知规则、事件文件、配置文件的安装 / 卸载
final class AgentHooksTests: XCTestCase {
    private var root: String!

    override func setUp() {
        super.setUp()
        root = NSTemporaryDirectory() + "dafeiyu-agents-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
        super.tearDown()
    }

    private func hook(_ json: String, agent: AgentKind = .claude, now: Double = 1000) -> AgentEvent? {
        AgentHookInput.parse(agent: agent, stdin: Data(json.utf8), arguments: [], now: Date(timeIntervalSince1970: now))
    }

    private func event(_ name: String, _ t: Double, session: String = "s1", kind: String? = nil, reply: String? = nil,
                       tool: String? = nil, app: String? = nil) -> AgentEvent {
        var e = AgentEvent(time: t, agent: .claude, session: session, event: name, cwd: "/work/demo")
        e.kind = kind
        e.reply = reply
        e.tool = tool
        e.app = app
        return e
    }

    // MARK: JSONSpans

    func testSpansFindValuesAndDecodeEscapes() throws {
        let text = #"{"a": [1, {"b": "x\"y"}], "名字": "值", "n": null, "e": {}}"#
        let b = [UInt8](text.utf8)
        let root = try JSONSpans.parse(b)
        XCTAssertEqual(root.members?.map(\.key), ["a", "名字", "n", "e"])
        let a = try XCTUnwrap(root.member("a")?.value.elements)
        XCTAssertEqual(a.count, 2)
        XCTAssertEqual(String(decoding: b[a[0].start..<a[0].end], as: UTF8.self), "1")
        XCTAssertEqual(JSONSpans.string(try XCTUnwrap(a[1].member("b")?.value), in: b), "x\"y")
        XCTAssertEqual(JSONSpans.string(try XCTUnwrap(root.member("名字")?.value), in: b), "值")
        XCTAssertEqual(root.member("e")?.value.members?.count, 0)
        XCTAssertThrowsError(try JSONSpans.parse([UInt8](#"{"a": [1, 2}"#.utf8)))
        XCTAssertThrowsError(try JSONSpans.parse([UInt8](#"{"a": 1} x"#.utf8)))
    }

    // MARK: 钩子输入

    func testClaudePermissionRequestKeepsToolAndCommand() throws {
        let e = try XCTUnwrap(hook(#"{"session_id":"abc","hook_event_name":"PermissionRequest","cwd":"/tmp/demo","transcript_path":"/tmp/t.jsonl","tool_name":"Bash","tool_input":{"command":"npm install\nnpm test","description":"Install"}}"#))
        XCTAssertEqual(e.session, "abc")
        XCTAssertEqual(e.event, "PermissionRequest")
        XCTAssertEqual(e.cwd, "/tmp/demo")
        XCTAssertEqual(e.transcript, "/tmp/t.jsonl")
        XCTAssertEqual(e.tool, "Bash")
        XCTAssertEqual(e.detail, "npm install …")
        XCTAssertEqual(e.signal, .approval)
        XCTAssertEqual(e.time, 1000)
    }

    func testFileToolsShowOnlyTheFileName() throws {
        let e = try XCTUnwrap(hook(#"{"session_id":"s","hook_event_name":"PermissionRequest","tool_name":"Edit","tool_input":{"file_path":"/a/b/main.swift","old_string":"x"}}"#))
        XCTAssertEqual(e.detail, "main.swift")
    }

    func testNotificationTypesMapToStates() throws {
        func signal(_ type: String?, _ message: String = "") throws -> AgentEvent.Signal {
            let typeField = type.map { #","notification_type":"\#($0)""# } ?? ""
            return try XCTUnwrap(hook(#"{"session_id":"s","hook_event_name":"Notification","message":"\#(message)"\#(typeField)}"#)).signal
        }
        XCTAssertEqual(try signal("permission_prompt"), .approval)
        XCTAssertEqual(try signal("elicitation_dialog"), .input)
        XCTAssertEqual(try signal("idle_prompt"), .idle)
        XCTAssertEqual(try signal("auth_success"), .ignore)
        // 老版本没有 notification_type：看原话
        XCTAssertEqual(try signal(nil, "Claude needs your permission to use Bash"), .approval)
        XCTAssertEqual(try signal(nil, "Claude is waiting for your input"), .idle)
    }

    func testStopReplyIsFlattenedAndClipped() throws {
        let long = String(repeating: "很长的回复 ", count: 200)
        let e = try XCTUnwrap(hook(#"{"session_id":"s","hook_event_name":"Stop","last_assistant_message":"Done.\n\nAll \#(long)"}"#))
        XCTAssertEqual(e.signal, .stop)
        let reply = try XCTUnwrap(e.reply)
        XCTAssertTrue(reply.hasPrefix("Done. All 很长的回复"))
        XCTAssertEqual(reply.count, AgentHookInput.replyLimit)
        XCTAssertTrue(reply.hasSuffix("…"))
        XCTAssertFalse(reply.contains("\n"))
    }

    func testStopFailureSessionEndAndUnknown() throws {
        let f = try XCTUnwrap(hook(#"{"session_id":"s","hook_event_name":"StopFailure","error":"rate_limit","last_assistant_message":"API Error: Rate limit reached"}"#))
        XCTAssertEqual(f.signal, .failure)
        XCTAssertEqual(f.kind, "rate_limit")
        XCTAssertEqual(f.reply, "API Error: Rate limit reached")
        let end = try XCTUnwrap(hook(#"{"session_id":"s","hook_event_name":"SessionEnd","reason":"prompt_input_exit"}"#))
        XCTAssertEqual(end.signal, .end)
        XCTAssertEqual(end.kind, "prompt_input_exit")
        XCTAssertEqual(try XCTUnwrap(hook(#"{"session_id":"s","hook_event_name":"FileChanged"}"#)).signal, .ignore)
        // 没有会话、不是 JSON：不记
        XCTAssertNil(hook(#"{"hook_event_name":"Stop"}"#))
        XCTAssertNil(hook("not json"))
        XCTAssertNil(hook(""))
    }

    func testCodexHookAndNotifyProgram() throws {
        let e = try XCTUnwrap(hook(#"{"session_id":"th","hook_event_name":"Stop","turn_id":"1","cwd":"/w","model":"m","last_assistant_message":"ok","stop_hook_active":false}"#, agent: .codex))
        XCTAssertEqual(e.agent, .codex)
        XCTAssertEqual(e.reply, "ok")
        // 旧版 Codex 的 notify：JSON 是最后一个参数
        let n = try XCTUnwrap(AgentHookInput.parse(agent: .codex, stdin: Data(), arguments: [
            #"{"type":"agent-turn-complete","thread-id":"t1","turn-id":"x","cwd":"/c","input-messages":["hi"],"last-assistant-message":"finished"}"#,
        ], now: Date(timeIntervalSince1970: 5)))
        XCTAssertEqual(n.session, "t1")
        XCTAssertEqual(n.event, "Stop")
        XCTAssertEqual(n.reply, "finished")
        XCTAssertEqual(n.cwd, "/c")
        XCTAssertNil(AgentHookInput.parse(agent: .codex, stdin: Data(), arguments: [#"{"type":"something-else"}"#]))
    }

    func testHugeToolOutputIsSkimmedNotDecoded() throws {
        // PostToolUse 带着几 MB 的工具输出：照样认出会话和事件
        let big = String(repeating: "x", count: 3_000_000)
        let json = #"{"session_id":"s","hook_event_name":"PostToolUse","tool_name":"Read","tool_input":{"file_path":"/a"},"tool_response":{"content":"\#(big)"},"cwd":"/w"}"#
        let e = try XCTUnwrap(hook(json))
        XCTAssertEqual(e.signal, .toolDone)
        XCTAssertEqual(e.cwd, "/w")
        XCTAssertNil(e.detail)
    }

    // MARK: 会话表

    func testTurnLifecycleAndPriorities() {
        var table = AgentSessionTable()
        var s = table.apply(event("SessionStart", 1)).new
        XCTAssertEqual(s.status, .idle)
        s = table.apply(event("UserPromptSubmit", 2)).new
        XCTAssertEqual(s.status, .working)
        XCTAssertEqual(s.turn, 1)
        var e = event("PermissionRequest", 3, tool: "Bash")
        e.detail = "rm -rf build"
        s = table.apply(e).new
        XCTAssertEqual(s.status, .needsApproval)
        XCTAssertEqual(s.waitSeq, 1)
        XCTAssertEqual(s.preview, L("Bash：rm -rf build"))
        // 同一次等待里又来一个提醒：还是第 1 次
        s = table.apply(event("Notification", 4, kind: "permission_prompt")).new
        XCTAssertEqual(s.waitSeq, 1)
        // 60 秒没动静的 idle_prompt 不能盖掉“等你批准”
        s = table.apply(event("Notification", 5, kind: "idle_prompt")).new
        XCTAssertEqual(s.status, .needsApproval)
        XCTAssertEqual(table.waitingCount, 1)
        s = table.apply(event("PostToolUse", 6)).new
        XCTAssertEqual(s.status, .working)
        s = table.apply(event("PermissionRequest", 7)).new
        XCTAssertEqual(s.waitSeq, 2)
        s = table.apply(event("Stop", 8, reply: "All done")).new
        XCTAssertEqual(s.status, .done)
        XCTAssertEqual(s.preview, "All done")
        XCTAssertEqual(table.waitingCount, 0)
        s = table.apply(event("UserPromptSubmit", 9)).new
        XCTAssertEqual(s.turn, 2)
        XCTAssertNil(s.reply)
        s = table.apply(event("StopFailure", 10, kind: "rate_limit", reply: "API Error")).new
        XCTAssertEqual(s.status, .failed)
        s = table.apply(event("SessionEnd", 11)).new
        XCTAssertEqual(s.status, .ended)
    }

    func testOutOfOrderEventDoesNotRollBackStatus() {
        var table = AgentSessionTable()
        table.apply(event("UserPromptSubmit", 100))
        table.apply(event("Stop", 110))
        // 晚到的一个 10 秒前的 PostToolUse：不能把“做完了”改回“进行中”
        let s = table.apply(event("PostToolUse", 100)).new
        XCTAssertEqual(s.status, .done)
    }

    func testSortingExpiryAndEndedSessions() {
        var table = AgentSessionTable()
        table.apply(event("Stop", 100, session: "done"))
        table.apply(event("UserPromptSubmit", 200, session: "busy"))
        table.apply(event("PermissionRequest", 150, session: "wait"))
        XCTAssertEqual(table.sorted.map(\.sessionID), ["wait", "busy", "done"])
        let now = Date(timeIntervalSince1970: 300)
        XCTAssertNotNil(table.markEnded(AgentSession.key(.claude, "busy"), at: now))
        XCTAssertEqual(table.waitingCount, 1)
        XCTAssertEqual(table.nextExpiry(), now.addingTimeInterval(table.endedGrace))
        // 结束 3 分钟后拿掉；6 小时没动静的也拿掉
        XCTAssertTrue(table.expire(now: now.addingTimeInterval(table.endedGrace + 1)))
        XCTAssertEqual(Set(table.sessions.values.map(\.sessionID)), ["wait", "done"])
        table.expire(now: Date(timeIntervalSince1970: 100 + table.staleAfter + 1))
        XCTAssertEqual(table.sessions.values.map(\.sessionID), ["wait"])
    }

    func testAppAndProjectNames() {
        var table = AgentSessionTable()
        let s = table.apply(event("Stop", 1, app: "com.apple.Terminal")).new
        XCTAssertEqual(s.app, "com.apple.Terminal")
        let repos = [(name: "demo", path: "/work/demo"), (name: "work", path: "/work")]
        XCTAssertEqual(AgentSessionText.project(cwd: "/work/demo", repos: repos), "demo")
        XCTAssertEqual(AgentSessionText.project(cwd: "/work/demo/app", repos: repos), "demo/app")
        XCTAssertEqual(AgentSessionText.project(cwd: "/elsewhere/tool", repos: repos), "tool")
        XCTAssertEqual(AgentSessionText.title(s, project: "demo"), L("Claude Code 做完了 · demo"))
    }

    // MARK: 通知规则

    private let both = AgentAlertRules.Settings(waiting: true, done: true)

    func testWaitingNotifiesOncePerRequestAndNeverOnReplay() {
        var table = AgentSessionTable()
        var rules = AgentAlertRules()
        let t0 = Date(timeIntervalSince1970: 1000)
        // 启动时读到的旧事件：不发，之后同一次等待也不补发
        var r = table.apply(event("PermissionRequest", 990))
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: true, settings: both, frontmost: nil, now: t0), .none)
        r = table.apply(event("Notification", 1001, kind: "permission_prompt"))
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: false, settings: both, frontmost: nil, now: t0), .none)
        // 批准以后又要一次：新的等待，发
        table.apply(event("PostToolUse", 1002))
        r = table.apply(event("PermissionRequest", 1010))
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: false, settings: both, frontmost: nil,
                                    now: t0.addingTimeInterval(10)), .waiting)
        r = table.apply(event("Notification", 1011, kind: "permission_prompt"))
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: false, settings: both, frontmost: nil,
                                    now: t0.addingTimeInterval(11)), .none)
    }

    func testBurstCooldownFrontmostAndSettings() {
        var table = AgentSessionTable()
        var rules = AgentAlertRules()
        let t = Date(timeIntervalSince1970: 2000)
        var r = table.apply(event("PermissionRequest", 2000, app: "com.apple.Terminal"))
        // 终端就在最前面：你正看着，不发
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: false, settings: both, frontmost: "com.apple.Terminal", now: t), .none)
        table.apply(event("PostToolUse", 2001))
        r = table.apply(event("PermissionRequest", 2002, app: "com.apple.Terminal"))
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: false, settings: both, frontmost: "com.other", now: t.addingTimeInterval(2)), .waiting)
        // 5 秒内又一次等待：冷却中，不发
        table.apply(event("PostToolUse", 2003))
        r = table.apply(event("PermissionRequest", 2004, app: "com.apple.Terminal"))
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: false, settings: both, frontmost: nil, now: t.addingTimeInterval(4)), .none)
        // 关掉“等你”的提醒
        table.apply(event("PostToolUse", 2020))
        r = table.apply(event("PermissionRequest", 2030))
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: false, settings: .init(waiting: false, done: true), frontmost: nil,
                                    now: t.addingTimeInterval(30)), .none)
    }

    func testDoneWaitsAndSkipsIfWorkingAgain() {
        var table = AgentSessionTable()
        var rules = AgentAlertRules()
        let t = Date(timeIntervalSince1970: 3000)
        table.apply(event("UserPromptSubmit", 2990))
        var r = table.apply(event("Stop", 3000, reply: "ok"))
        let decision = rules.decide(old: r.old, new: r.new, replay: false, settings: both, frontmost: nil, now: t)
        XCTAssertEqual(decision, .doneLater(turn: 1))
        // 3 秒内又开始干活（新的一轮）：不发
        table.apply(event("UserPromptSubmit", 3001))
        XCTAssertFalse(rules.confirmDone(table.sessions[r.new.id], turn: 1, settings: both, frontmost: nil, now: t.addingTimeInterval(3)))
        // 这一轮做完：3 秒后还是做完了，发
        r = table.apply(event("Stop", 3010))
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: false, settings: both, frontmost: nil, now: t.addingTimeInterval(10)),
                       .doneLater(turn: 2))
        XCTAssertTrue(rules.confirmDone(table.sessions[r.new.id], turn: 2, settings: both, frontmost: nil, now: t.addingTimeInterval(13)))
        // Stop 之后的 idle_prompt：不是新的“做完了”
        r = table.apply(event("Notification", 3070, kind: "idle_prompt"))
        XCTAssertEqual(rules.decide(old: r.old, new: r.new, replay: false, settings: both, frontmost: nil, now: t.addingTimeInterval(70)), .none)
        // 设置里关掉了
        XCTAssertFalse(rules.confirmDone(table.sessions[r.new.id], turn: 2, settings: .init(waiting: true, done: false), frontmost: nil,
                                         now: t.addingTimeInterval(80)))
    }

    // MARK: 事件文件

    func testSpoolAppendsDecodesAndSkipsPartialLines() throws {
        let spool = AgentEventSpool(directory: Paths.join(root, "Agents"))
        XCTAssertTrue(spool.append(event("Stop", 1)))
        XCTAssertTrue(spool.append(event("UserPromptSubmit", 2)))
        var data = try XCTUnwrap(FileManager.default.contents(atPath: spool.file))
        data.append(Data(#"{"t":3,"a":"claude""#.utf8))   // 写了一半
        let (events, consumed) = AgentEventSpool.decodeLines(data)
        XCTAssertEqual(events.map(\.event), ["Stop", "UserPromptSubmit"])
        XCTAssertEqual(consumed, data.count - 19)
        // 文件只有自己能读
        let attrs = try FileManager.default.attributesOfItem(atPath: spool.file)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testTailReadsOnlyNewEventsAcrossRotation() {
        var spool = AgentEventSpool(directory: Paths.join(root, "Agents"))
        spool.maxBytes = 400   // 两三行就换文件
        let tail = AgentEventTail(path: spool.file)
        XCTAssertEqual(tail.readNew().count, 0)   // 还没有文件
        var seen: [Double] = []
        for i in 1...4 { spool.append(event("Stop", Double(i))) }
        seen += tail.readNew().map(\.time)
        for i in 5...20 {
            spool.append(event("Stop", Double(i)))
            if i % 3 == 0 { seen += tail.readNew().map(\.time) }
        }
        seen += tail.readNew().map(\.time)
        XCTAssertEqual(seen, (1...20).map(Double.init))
        XCTAssertTrue(Paths.exists(spool.rotatedFile))
        XCTAssertEqual(tail.readNew().count, 0)
        // 一次换了两回文件（App 那段时间没读）：events.1 里的会丢，但不会重复、不会卡住
        for i in 21...40 { spool.append(event("Stop", Double(i))) }
        let later = tail.readNew().map(\.time)
        XCTAssertEqual(later, later.sorted())
        XCTAssertEqual(later.last, 40)
        XCTAssertEqual(Set(later).count, later.count)
    }

    func testTailStartsOverWhenTruncated() throws {
        let spool = AgentEventSpool(directory: Paths.join(root, "Agents"))
        let tail = AgentEventTail(path: spool.file)
        spool.append(event("Stop", 1))
        spool.append(event("Stop", 2))
        XCTAssertEqual(tail.readNew().count, 2)
        try Data().write(to: URL(fileURLWithPath: spool.file))
        spool.append(event("Stop", 3))
        XCTAssertEqual(tail.readNew().map(\.time), [3])
    }

    func testLoadTableFromSpoolDropsStaleSessions() {
        let spool = AgentEventSpool(directory: Paths.join(root, "Agents"))
        let now = Date(timeIntervalSince1970: 100_000)
        spool.append(event("Stop", now.timeIntervalSince1970 - 7 * 3600, session: "old"))
        spool.append(event("PermissionRequest", now.timeIntervalSince1970 - 60, session: "new"))
        let table = AgentSessionTable.load(spool: spool, now: now)
        XCTAssertEqual(table.sessions.values.map(\.sessionID), ["new"])
        XCTAssertEqual(table.waitingCount, 1)
    }

    func testTranscriptTailFindsLastAssistantText() throws {
        let file = Paths.join(root, "t.jsonl")
        let filler = String(repeating: #"{"type":"user","message":{"role":"user","content":"padding padding padding"}}"# + "\n", count: 2000)
        let lines = filler + #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"First answer"}]}}"# + "\n"
            + #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash"},{"type":"text","text":"Final answer"}]}}"# + "\n"
            + #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"x"}]}}"# + "\n"
        try lines.write(toFile: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(AgentTranscript.lastAssistantText(path: file), "Final answer")
        XCTAssertNil(AgentTranscript.lastAssistantText(path: Paths.join(root, "missing.jsonl")))
    }

    // MARK: 进程

    func testAppBundleFromExecutablePath() {
        XCTAssertEqual(AgentProcess.appBundle(forExecutable: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"),
                       "/System/Applications/Utilities/Terminal.app")
        XCTAssertEqual(AgentProcess.appBundle(forExecutable: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)"),
                       "/Applications/Visual Studio Code.app")
        XCTAssertNil(AgentProcess.appBundle(forExecutable: "/usr/bin/login"))
        XCTAssertNil(AgentProcess.appBundle(forExecutable: "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"))
        XCTAssertTrue(AgentProcess.isAlive(getpid(), start: AgentProcess.info(getpid())?.start))
        XCTAssertFalse(AgentProcess.isAlive(getpid(), start: 1))
    }
}

/// 把钩子写进 ~/.claude/settings.json、~/.codex/hooks.json（测试里全是临时文件）
final class AgentHookConfigTests: XCTestCase {
    private var root: String!
    private let command = AgentHookConfig.command(cli: "/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu", agent: .claude)
    private let events = ["UserPromptSubmit", "Notification", "Stop"]

    override func setUp() {
        super.setUp()
        root = NSTemporaryDirectory() + "dafeiyu-hookcfg-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: root)
        super.tearDown()
    }

    /// 像真的一样的用户设置：别的键、状态栏、自己的钩子（Stop、Notification 已经有了，UserPromptSubmit 还没有）
    private let userSettings = """
    {
      "model": "opus",
      "statusLine": {
        "type": "command",
        "command": "~/bin/my-status"
      },
      "hooks": {
        "Stop": [
          {
            "hooks": [
              {
                "type": "command",
                "command": "say done",
                "async": true
              }
            ]
          }
        ],
        "Notification": [
          {
            "matcher": "*",
            "hooks": [
              {
                "type": "command",
                "command": "/opt/relay --source 'claude'"
              }
            ]
          }
        ]
      },
      "theme": "dark"
    }

    """

    private func json(_ s: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
    }

    func testCommandIsGuardedAndMarked() {
        XCTAssertEqual(command, "[ -x '/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu' ] && exec '/Applications/Dafeiyu.app/Contents/Helpers/dafeiyu' hook claude; cat >/dev/null 2>&1; exit 0 # dafeiyu-agent-hook")
        // 路径里有单引号也不会断开
        XCTAssertTrue(AgentHookConfig.command(cli: "/tmp/it's/dafeiyu", agent: .codex).contains(#"'/tmp/it'\''s/dafeiyu'"#))
    }

    func testAddKeepsUserHooksAndRemoveRestoresBytes() throws {
        let added = try AgentHookConfig.adding(to: userSettings, command: command, events: events)
        let obj = json(added)
        XCTAssertEqual(obj["model"] as? String, "opus")
        XCTAssertEqual((obj["statusLine"] as? [String: Any])?["command"] as? String, "~/bin/my-status")
        let hooks = try XCTUnwrap(obj["hooks"] as? [String: [[String: Any]]])
        // 用户的钩子在前、原样；我们的接在后面
        XCTAssertEqual(hooks["Stop"]?.count, 2)
        XCTAssertEqual(((hooks["Stop"]?[0]["hooks"] as? [[String: Any]])?[0])?["command"] as? String, "say done")
        XCTAssertEqual(((hooks["Stop"]?[1]["hooks"] as? [[String: Any]])?[0])?["command"] as? String, command)
        XCTAssertEqual(hooks["Notification"]?[0]["matcher"] as? String, "*")
        XCTAssertEqual(hooks["UserPromptSubmit"]?.count, 1)
        // 原文是排好版的：我们加的也按两个空格缩进
        XCTAssertTrue(added.contains("\n        \"Stop\": [") == false)
        XCTAssertTrue(added.contains("    \"UserPromptSubmit\": [\n      {\n        \"hooks\": [\n          {\n            \"type\": \"command\","))
        // 原文前面的部分一个字节都没变
        let firstInsert = try XCTUnwrap(userSettings.range(of: "\"async\": true\n          }\n        ]\n      }"))
        XCTAssertTrue(added.hasPrefix(String(userSettings[..<firstInsert.upperBound])))
        let i = AgentHookConfig.inspect(text: added)
        XCTAssertEqual(AgentHookConfig.state(i, command: command, events: events), .installed)
        // 再加一次：一模一样（不重复）
        XCTAssertEqual(try AgentHookConfig.adding(to: added, command: command, events: events), added)
        // 拿掉：和原来一模一样
        XCTAssertEqual(try AgentHookConfig.removing(from: added), userSettings)
    }

    func testOutdatedCommandOrEventsAndUpdate() throws {
        let old = try AgentHookConfig.adding(to: userSettings, command: AgentHookConfig.command(cli: "/old/dafeiyu", agent: .claude), events: events)
        XCTAssertEqual(AgentHookConfig.state(AgentHookConfig.inspect(text: old), command: command, events: events), .outdated)
        XCTAssertEqual(AgentHookConfig.state(AgentHookConfig.inspect(text: old), command: AgentHookConfig.command(cli: "/old/dafeiyu", agent: .claude),
                                             events: events + ["StopFailure"]), .outdated)
        let updated = try AgentHookConfig.adding(to: old, command: command, events: events + ["StopFailure"])
        XCTAssertEqual(AgentHookConfig.state(AgentHookConfig.inspect(text: updated), command: command, events: events + ["StopFailure"]), .installed)
        XCTAssertFalse(updated.contains("/old/dafeiyu"))
        XCTAssertEqual(try AgentHookConfig.removing(from: updated), userSettings)
        XCTAssertEqual(AgentHookConfig.state(AgentHookConfig.inspect(text: userSettings), command: command, events: events), .notInstalled)
    }

    func testEmptyNoHooksCompactAndTabbedFiles() throws {
        // 没有文件 / 空文件：新写一份
        let fresh = try AgentHookConfig.adding(to: "", command: command, events: events)
        XCTAssertEqual(Set((json(fresh)["hooks"] as? [String: Any])?.keys ?? [:].keys), Set(events))
        XCTAssertEqual(try AgentHookConfig.removing(from: fresh), "{}\n")
        // 有设置、没有 hooks
        for original in ["{\n  \"model\": \"opus\"\n}\n", "{}", "{\"model\":\"opus\",\"theme\":\"dark\"}", "{\n\t\"model\": \"opus\"\n}"] {
            let added = try AgentHookConfig.adding(to: original, command: command, events: events)
            XCTAssertEqual(AgentHookConfig.state(AgentHookConfig.inspect(text: added), command: command, events: events), .installed, original)
            XCTAssertEqual(try AgentHookConfig.removing(from: added), original, original)
        }
        // 写在一行里的文件：我们也写成一行
        let compact = try AgentHookConfig.adding(to: "{\"model\":\"opus\"}", command: command, events: ["Stop"])
        XCTAssertFalse(compact.contains("\n"))
        // 用 Tab 缩进的：跟着用 Tab
        let tabbed = try AgentHookConfig.adding(to: "{\n\t\"model\": \"opus\"\n}", command: command, events: ["Stop"])
        XCTAssertTrue(tabbed.contains("\n\t\"hooks\": {\n\t\t\"Stop\": ["))
        // 原来就有空的 hooks：加上再拿掉，hooks 也拿掉了（语义一样）
        let emptyHooks = "{\n  \"hooks\": {}\n}"
        let back = try AgentHookConfig.removing(from: try AgentHookConfig.adding(to: emptyHooks, command: command, events: ["Stop"]))
        XCTAssertEqual(json(back).count, 0)
    }

    func testUserHookAddedAfterOursSurvivesRemoval() throws {
        let added = try AgentHookConfig.adding(to: userSettings, command: command, events: ["Stop"])
        // 用户后来在我们后面又加了一组
        var obj = json(added)
        var hooks = obj["hooks"] as! [String: Any]
        var stop = hooks["Stop"] as! [[String: Any]]
        stop.append(["hooks": [["type": "command", "command": "echo later"]]])
        hooks["Stop"] = stop
        obj["hooks"] = hooks
        let edited = String(decoding: try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
        let removed = try AgentHookConfig.removing(from: edited)
        let commands = ((json(removed)["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?
            .compactMap { (($0["hooks"] as? [[String: Any]])?.first)?["command"] as? String }
        XCTAssertEqual(commands, ["say done", "echo later"])
        // 和我们的混在同一组里的别人的钩子：整组不动
        let mixed = #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"x # dafeiyu-agent-hook"},{"type":"command","command":"mine"}]}]}}"#
        XCTAssertEqual(try AgentHookConfig.removing(from: mixed), mixed)
    }

    func testRefusesFilesItCannotEditSafely() {
        let withComment = "{\n  // comment\n  \"model\": \"opus\"\n}"
        XCTAssertThrowsError(try AgentHookConfig.adding(to: withComment, command: command, events: events, file: "/x/settings.json")) {
            XCTAssertEqual($0 as? AgentHookConfig.Failure, .unparseable("/x/settings.json"))
        }
        XCTAssertThrowsError(try AgentHookConfig.adding(to: "{\"a\": 1,}", command: command, events: events))
        XCTAssertThrowsError(try AgentHookConfig.adding(to: "[1, 2]", command: command, events: events))
        XCTAssertThrowsError(try AgentHookConfig.adding(to: "{\"hooks\": []}", command: command, events: events)) {
            XCTAssertEqual($0 as? AgentHookConfig.Failure, .unsupported(""))
        }
        XCTAssertThrowsError(try AgentHookConfig.adding(to: "{\"hooks\": {\"Stop\": {}}}", command: command, events: events))
        XCTAssertEqual(AgentHookConfig.state(AgentHookConfig.inspect(text: withComment), command: command, events: events), .unreadable)
        XCTAssertTrue(AgentHookConfig.inspect(text: "{\"disableAllHooks\": true}").allHooksDisabled)
    }

    func testInstallAndUninstallFilesWithBackupAndSymlink() throws {
        // 设置文件是指向 dotfiles 仓库的符号链接：写进它指向的文件，链接还在
        let real = Paths.join(root, "dotfiles/settings.json")
        try FileManager.default.createDirectory(atPath: Paths.parent(real), withIntermediateDirectories: true)
        try userSettings.write(toFile: real, atomically: true, encoding: .utf8)
        let link = Paths.join(root, "home/.claude/settings.json")
        try FileManager.default.createDirectory(atPath: Paths.parent(link), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: real)
        let backup = try XCTUnwrap(try AgentHookConfig.install(file: link, command: command, events: events))
        XCTAssertEqual(try String(contentsOfFile: backup, encoding: .utf8), userSettings)
        XCTAssertTrue(Paths.isSymlink(link))
        XCTAssertTrue(try String(contentsOfFile: real, encoding: .utf8).contains("dafeiyu-agent-hook"))
        // 再装一次：没有变化，不写也不备份
        XCTAssertNil(try AgentHookConfig.install(file: link, command: command, events: events))
        XCTAssertNotNil(try AgentHookConfig.uninstall(file: link))
        XCTAssertEqual(try String(contentsOfFile: real, encoding: .utf8), userSettings)
        XCTAssertNil(try AgentHookConfig.uninstall(file: link))
        // 没有文件：新建（连目录）
        let codex = Paths.join(root, "home/.codex/hooks.json")
        XCTAssertNil(try AgentHookConfig.install(file: codex, command: command, events: AgentHookConfig.codexEvents))
        XCTAssertEqual(Set(AgentHookConfig.inspect(text: try String(contentsOfFile: codex, encoding: .utf8)).ours.keys),
                       Set(AgentHookConfig.codexEvents))
        // 读不懂的文件：不改
        let broken = Paths.join(root, "broken.json")
        try "{ // nope\n}".write(toFile: broken, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AgentHookConfig.install(file: broken, command: command, events: events))
        XCTAssertEqual(try String(contentsOfFile: broken, encoding: .utf8), "{ // nope\n}")
    }

    func testVersionsAndFeatureDetection() {
        XCTAssertEqual(AgentHookConfig.parseVersion("2.1.349 (Claude Code)"), "2.1.349")
        XCTAssertEqual(AgentHookConfig.parseVersion("codex-cli 0.177.4"), "0.177.4")
        XCTAssertNil(AgentHookConfig.parseVersion("command not found"))
        let latest = AgentHookConfig.claudeEvents(version: "2.1.349 (Claude Code)")
        XCTAssertTrue(latest.contains("StopFailure"))
        XCTAssertTrue(latest.contains("PermissionRequest"))
        let older = AgentHookConfig.claudeEvents(version: "2.0.30")
        XCTAssertFalse(older.contains("PermissionRequest"))
        XCTAssertFalse(older.contains("StopFailure"))
        XCTAssertEqual(AgentHookConfig.claudeEvents(version: nil), AgentHookConfig.claudeEvents(version: "garbage"))
        let features = """
        guardian_approval                        experimental       false
        hooks                                    stable             true
        plugin_hooks                             removed            false
        """
        XCTAssertEqual(AgentHookConfig.codexHooksFeature(features), true)
        XCTAssertEqual(AgentHookConfig.codexHooksFeature("hooks   experimental   false"), false)
        XCTAssertNil(AgentHookConfig.codexHooksFeature("plugin_hooks removed false"))
    }
}

/// 编程智能体命令行的版本和登录状态（只解析输出，不真的运行）
final class CodingAgentsTests: XCTestCase {
    private func result(_ out: String, status: Int32 = 0, timedOut: Bool = false) -> ShellResult {
        ShellResult(status: status, stdout: out, stderr: "", timedOut: timedOut)
    }

    func testVersionText() {
        XCTAssertEqual(CodingAgents.versionText("2.1.349 (Claude Code)\n"), "2.1.349")
        XCTAssertEqual(CodingAgents.versionText("codex-cli 0.177.4"), "0.177.4")
        XCTAssertEqual(CodingAgents.versionText("2026.08.11-e8db854"), "2026.08.11-e8db854")
        XCTAssertEqual(CodingAgents.versionText("Warning: something\nkimi, version 1.2.0"), "1.2.0")
        XCTAssertNil(CodingAgents.versionText(""))
    }

    func testHelpListsSubcommand() {
        XCTAssertTrue(CodingAgents.listsSubcommand("Commands:\n  help [command]\n  status [options]  Show authentication status", "status"))
        XCTAssertTrue(CodingAgents.listsSubcommand("Commands:\n  status  Show login status\n", "status"))
        XCTAssertTrue(CodingAgents.listsSubcommand("  status|whoami [options]      View authentication status", "status"))
        // 老版本的主帮助：没有这个子命令
        XCTAssertFalse(CodingAgents.listsSubcommand("Usage: claude [options] [prompt]\n  --status-line  x\n  mcp  Configure", "status"))
    }

    func testClaudeAuthStatus() {
        var r = CodingAgents.parseClaudeAuth(result(#"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","email":"someone@example.com"}"#))
        XCTAssertEqual(r.0, .signedIn)
        XCTAssertEqual(r.1, L("Claude 订阅账号"))
        r = CodingAgents.parseClaudeAuth(result(#"{"loggedIn":true,"authMethod":"api_key","apiProvider":"bedrock"}"#))
        XCTAssertEqual(r.1, "API Key · Amazon Bedrock")
        XCTAssertEqual(CodingAgents.parseClaudeAuth(result(#"{"loggedIn":false}"#)).0, .signedOut)
        XCTAssertEqual(CodingAgents.parseClaudeAuth(result("error: unknown command", status: 1)).0, .unknown)
        XCTAssertEqual(CodingAgents.parseClaudeAuth(result("", timedOut: true)).0, .unknown)
    }

    func testCodexAndCursorStatus() {
        XCTAssertEqual(CodingAgents.parseCodexLogin(result("Logged in using ChatGPT")).1, "ChatGPT")
        let key = CodingAgents.parseCodexLogin(result("Logged in using an API key - sk-proj-***abcd"))
        XCTAssertEqual(key.0, .signedIn)
        XCTAssertEqual(key.1, "API Key")
        XCTAssertEqual(CodingAgents.parseCodexLogin(result("Not logged in", status: 1)).0, .signedOut)
        XCTAssertEqual(CodingAgents.parseCodexLogin(result("weird")).0, .unknown)
        XCTAssertEqual(CodingAgents.parseCursorStatus(result("✓ ok\n{\"status\":\"x\",\"isAuthenticated\":true}")).0, .signedIn)
        XCTAssertEqual(CodingAgents.parseCursorStatus(result(#"{"isAuthenticated":false}"#)).0, .signedOut)
        XCTAssertEqual(CodingAgents.parseCursorStatus(result("nope")).0, .unknown)
    }

    func testScanWithFakeBinariesUsesCacheKeyedByBinary() throws {
        let dir = NSTemporaryDirectory() + "dafeiyu-clis-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let log = Paths.join(dir, "calls.log")
        // 假的 codex：记下每次被怎么调用
        let script = """
        #!/bin/sh
        echo "$@" >> '\(log)'
        case "$1 $2" in
          "--version ") echo "codex-cli 9.9.9" ;;
          "login --help") printf 'Commands:\\n  status  Show login status\\n' ;;
          "login status") echo "Logged in using ChatGPT" ;;
        esac
        """
        let codex = Paths.join(dir, "codex")
        try script.write(toFile: codex, atomically: true, encoding: .utf8)
        chmod(codex, 0o755)
        let env = LoginEnvironment(variables: ["PATH": dir, "HOME": dir], shell: "/bin/sh", startupTime: 0)
        let cache = CodingAgentProbeCache(path: Paths.join(dir, "cache.json"))
        let list = CodingAgents.scan(env: env, cache: cache)
        let c = try XCTUnwrap(list.first { $0.command == "codex" })
        XCTAssertEqual(c.version, "9.9.9")
        XCTAssertEqual(c.auth, .signedIn)
        XCTAssertEqual(c.authDetail, "ChatGPT")
        let claude = try XCTUnwrap(list.first { $0.command == "claude" })
        XCTAssertFalse(claude.isInstalled)
        XCTAssertNotNil(claude.installCommand)
        // 第二次：版本、帮助都用缓存（换了个缓存对象，从文件读回来）
        _ = CodingAgents.scan(env: env, cache: CodingAgentProbeCache(path: Paths.join(dir, "cache.json")))
        let calls = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(calls.filter { $0 == "--version" }.count, 1)
        XCTAssertEqual(calls.filter { $0 == "login --help" }.count, 1)
        XCTAssertEqual(calls.filter { $0 == "login status" }.count, 1)
        // 要求重新问登录状态
        _ = CodingAgents.scan(env: env, refreshAuth: true, cache: CodingAgentProbeCache(path: Paths.join(dir, "cache.json")))
        XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").filter { $0 == "login status" }.count, 2)
    }
}
