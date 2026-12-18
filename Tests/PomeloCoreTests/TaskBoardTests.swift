import XCTest
@testable import PomeloCore

final class TaskBoardTests: XCTestCase {
    /// 固定的时区和“现在”：2026-12-16（周三）10:00，北京时间
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        c.firstWeekday = 2
        return c
    }()

    private var now: Date { at("2026-12-16T10:00:00+08:00") }

    private func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func tempFile() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dfy-tasks-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir + "/tasks.json"
    }

    private func task(_ id: String, _ title: String, _ status: TaskStatus = .todo, priority: TaskItemPriority = .none,
                      due: String? = nil, order: Double = 0) -> TaskItem {
        var t = TaskItem(id: id, title: title, now: now.addingTimeInterval(-86_400), source: .app)
        t.status = status
        t.priority = priority
        t.due = due.flatMap { TaskDue(text: $0) }
        t.order = order
        if status == .done { t.completedAt = now.addingTimeInterval(-3600) }
        return t
    }

    // MARK: 状态、进度

    func testStatusTransitionsSetAndClearCompletedAt() {
        var b = TaskBoard(tasks: [task("a", "A"), task("b", "B", .doing)])
        b.changeStatus(0, to: .done, now: now, source: .app)
        XCTAssertEqual(b.tasks[0].status, .done)
        XCTAssertEqual(b.tasks[0].completedAt, now)
        XCTAssertEqual(b.tasks[0].log.last?.status, .done)
        XCTAssertEqual(b.tasks[0].log.last?.source, .app)
        // 移出“已完成”：清掉完成时间，排到新那一列最上面
        let later = now.addingTimeInterval(60)
        b.changeStatus(0, to: .doing, now: later, source: .mcp)
        XCTAssertNil(b.tasks[0].completedAt)
        XCTAssertEqual(b.tasks[0].updatedBy, .mcp)
        XCTAssertLessThan(b.tasks[0].order, b.tasks[1].order)
        XCTAssertEqual(b.column(.doing).map(\.id), ["a", "b"])
        // 同一个状态：什么都不记
        let count = b.tasks[0].log.count
        b.changeStatus(0, to: .doing, now: later, source: .app)
        XCTAssertEqual(b.tasks[0].log.count, count)
        // 新建成“已完成”的有完成时间
        let inserted = b.insert(task("c", "C", .done), now: now)
        XCTAssertNotNil(inserted.completedAt)
    }

    func testProgressComputation() {
        var t = task("a", "A")
        XCTAssertEqual(t.percent, 0)
        t.progress = 40
        XCTAssertEqual(t.percent, 40)
        t.progress = 140
        XCTAssertEqual(t.percent, 100)
        t.progress = 40
        t.status = .done
        XCTAssertEqual(t.percent, 100)   // 没有清单：完成就是 100
        t.checklist = [TaskChecklistItem(id: "1", text: "x", done: true), TaskChecklistItem(id: "2", text: "y"),
                       TaskChecklistItem(id: "3", text: "z")]
        XCTAssertEqual(t.percent, 33)    // 有清单按清单（手动进度不管用）
        XCTAssertEqual(t.checklistText, "1/3")
    }

    func testPatchChecklistTagsAndErrors() throws {
        var b = TaskBoard(tasks: [task("a", "A")])
        var p = TaskPatch()
        p.checklistAdd = ["写测试", "  ", "发版"]
        p.addTags = ["#Work", "work", "发布"]
        p.due = .some(TaskDue(text: "2026-12-20"))
        let t = try b.apply(p, to: 0, now: now, source: .mcp)
        XCTAssertEqual(t.checklist.map(\.text), ["写测试", "发版"])
        XCTAssertEqual(Set(t.checklist.map(\.id)).count, 2)
        XCTAssertEqual(t.tags, ["Work", "发布"])
        XCTAssertEqual(t.due?.text, "2026-12-20")
        // 按文字、按序号勾，按 id 删
        var q = TaskPatch()
        q.checklistCheck = ["写测试", "2"]
        q.removeTags = ["WORK"]
        q.due = .some(nil)
        let t2 = try b.apply(q, to: 0, now: now, source: .mcp)
        XCTAssertEqual(t2.checklist.map(\.done), [true, true])
        XCTAssertEqual(t2.tags, ["发布"])
        XCTAssertNil(t2.due)
        var r = TaskPatch()
        r.checklistRemove = [t2.checklist[0].id]
        XCTAssertEqual(try b.apply(r, to: 0, now: now, source: .app).checklist.map(\.text), ["发版"])
        // 出错时什么都不改
        var bad = TaskPatch()
        bad.checklistCheck = ["没有这一项"]
        XCTAssertThrowsError(try b.apply(bad, to: 0, now: now, source: .app)) {
            XCTAssertEqual($0 as? TaskError, .checklistItemNotFound("没有这一项"))
        }
        var empty = TaskPatch()
        empty.title = "  "
        XCTAssertThrowsError(try b.apply(empty, to: 0, now: now, source: .app))
        var progress = TaskPatch()
        progress.progress = .some(101)
        XCTAssertThrowsError(try b.apply(progress, to: 0, now: now, source: .app))
    }

    func testLogProgressStartsTodoAndTicksChecklist() throws {
        var t = task("a", "A")
        t.checklist = [TaskChecklistItem(id: "x1", text: "one"), TaskChecklistItem(id: "x2", text: "two")]
        var b = TaskBoard(tasks: [t])
        let r = try b.logProgress(0, note: "做完第一步", check: ["x1"], now: now, source: .mcp)
        XCTAssertEqual(r.status, .doing)
        XCTAssertEqual(r.percent, 50)
        XCTAssertEqual(r.log.count, 1)   // 状态变化和这句话记在同一条里
        XCTAssertEqual(r.log[0].text, "做完第一步")
        XCTAssertEqual(r.log[0].status, .doing)
        XCTAssertEqual(r.lastNote?.source, .mcp)
        let r2 = try b.logProgress(0, note: "等接口", status: .blocked, now: now, source: .mcp)
        XCTAssertEqual(r2.status, .blocked)
        let done = b.complete(0, note: "上线了", now: now, source: .mcp)
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.log.last?.text, "上线了")
    }

    func testResolveByIDOrTitle() throws {
        let b = TaskBoard(tasks: [task("k3f9a", "写周报"), task("abcde", "买菜"), task("fghjk", "买菜")])
        XCTAssertEqual(try b.resolve("#K3F9A"), 0)
        XCTAssertEqual(try b.resolve("写周报"), 0)
        XCTAssertThrowsError(try b.resolve("买菜")) {
            guard case .ambiguous = $0 as? TaskError else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try b.resolve("周报")) {
            XCTAssertEqual($0 as? TaskError, .notFound("周报", candidates: ["k3f9a 写周报"]))
        }
    }

    func testMoveOrdersWithinColumn() {
        var b = TaskBoard(tasks: [task("a", "A", order: 0), task("b", "B", order: 1), task("c", "C", order: 2),
                                  task("d", "D", .doing, order: 0)])
        b.move("c", to: .todo, before: "a", now: now, source: .app)
        XCTAssertEqual(b.column(.todo).map(\.id), ["c", "a", "b"])
        b.move("d", to: .todo, before: "b", now: now, source: .app)
        XCTAssertEqual(b.column(.todo).map(\.id), ["c", "a", "d", "b"])
        XCTAssertEqual(b.task("d")?.status, .todo)
        b.move("c", to: .todo, before: nil, now: now, source: .app)
        XCTAssertEqual(b.column(.todo).map(\.id), ["a", "d", "b", "c"])
        // 来回拖很多次，夹缝变小了也排得对
        for _ in 0..<80 {
            b.move("b", to: .todo, before: "d", now: now, source: .app)
            b.move("d", to: .todo, before: "b", now: now, source: .app)
        }
        XCTAssertEqual(b.column(.todo).map(\.id), ["a", "d", "b", "c"])
    }

    func testSaveEditKeepsConcurrentChanges() {
        var original = task("a", "A")
        original.checklist = [TaskChecklistItem(id: "c1", text: "one"), TaskChecklistItem(id: "c2", text: "two")]
        var b = TaskBoard(tasks: [original])
        // 编辑框开着的时候，AI 工具记了一笔进展、改了优先级、加了一项清单
        b.tasks[0].log.append(TaskLogEntry(date: now, text: "AI 的进展", source: .mcp))
        b.tasks[0].priority = .high
        b.tasks[0].checklist.append(TaskChecklistItem(id: "c3", text: "AI 加的"))
        // 编辑框里：改了标题、勾了 c1、删了 c2、新加 c4、记了一笔
        var edited = original
        edited.title = "A2"
        edited.checklist[0].done = true
        edited.checklist.remove(at: 1)
        edited.checklist.append(TaskChecklistItem(id: "c4", text: "mine"))
        edited.log.append(TaskLogEntry(date: now, text: "我的进展", source: .app))
        edited.status = .doing
        let saved = b.saveEdit(original: original, edited: edited, now: now, source: .app)!
        XCTAssertEqual(saved.title, "A2")
        XCTAssertEqual(saved.priority, .high)   // 框里没改的，留着 AI 改的
        XCTAssertEqual(saved.checklist.map(\.id), ["c1", "c3", "c4"])
        XCTAssertEqual(saved.checklist.first?.done, true)
        XCTAssertEqual(saved.log.map(\.text), ["AI 的进展", "我的进展", ""])
        XCTAssertEqual(saved.status, .doing)
        // 新建
        var fresh = TaskItem(id: "new01", title: "新的", now: now, source: .app)
        fresh.status = .blocked
        XCTAssertEqual(b.saveEdit(original: nil, edited: fresh, now: now, source: .app)?.id, "new01")
        XCTAssertEqual(b.tasks.count, 2)
    }

    // MARK: 查询

    private func sampleBoard() -> TaskBoard {
        var done = task("d1", "Done recently", .done)
        done.completedAt = now.addingTimeInterval(-2 * 86_400)
        var old = task("d2", "Done long ago", .done)
        old.completedAt = now.addingTimeInterval(-30 * 86_400)
        return TaskBoard(tasks: [
            task("n1", "No due, low", priority: .low),
            task("n2", "No due, high", priority: .high),
            task("o1", "Overdue yesterday", due: "2026-12-15"),
            task("o2", "Overdue this morning", due: "2026-12-16T09:00"),
            task("t1", "Due today afternoon", due: "2026-12-16T15:00"),
            task("t2", "Due today all day", priority: .high, due: "2026-12-16"),
            task("p1", "In progress", .doing, due: "2026-12-20"),
            task("w1", "Due in 3 days", priority: .medium, due: "2026-12-19"),
            task("l1", "Due later", priority: .medium, due: "2027-01-10"),
            task("b1", "Blocked", .blocked, due: "2026-12-10"),
            done, old,
        ])
    }

    func testAgendaOrdering() {
        let a = sampleBoard().agenda(now: now, calendar: cal, nextLimit: 10)
        XCTAssertEqual(a.overdue.map(\.id), ["o1", "o2"])
        XCTAssertEqual(a.dueToday.map(\.id), ["t1", "t2"])   // 有具体时间的在前
        XCTAssertEqual(a.inProgress.map(\.id), ["p1"])
        // 高优先级在前；同优先级截止早的在前；没有截止的最后
        XCTAssertEqual(a.nextUp.map(\.id), ["n2", "w1", "l1", "n1"])
        XCTAssertEqual(a.blocked.map(\.id), ["b1"])         // 逾期了也只在“卡住”里
        XCTAssertEqual(a.focus.first?.id, "o1")
        XCTAssertEqual(sampleBoard().agenda(now: now, calendar: cal, nextLimit: 2).nextUp.count, 2)

        let s = sampleBoard().summary(now: now, calendar: cal)
        XCTAssertEqual(s.overdue, 3)      // o1、o2、b1
        XCTAssertEqual(s.dueToday, 2)
        XCTAssertEqual(s.doing, 1)
        XCTAssertEqual(s.blocked, 1)
        XCTAssertEqual(s.doneThisWeek, 1)  // 本周一（12-14）以后完成的
        XCTAssertEqual(s.open, 10)
    }

    func testFiltersWithFixedNowAndTimeZone() {
        let b = sampleBoard()
        func ids(_ q: TaskQuery) -> Set<String> { Set(b.filter(q, now: now, calendar: cal).map(\.id)) }
        XCTAssertEqual(ids(TaskQuery(due: .overdue)), ["o1", "o2", "b1"])
        XCTAssertEqual(ids(TaskQuery(due: .today)), ["t1", "t2"])
        XCTAssertEqual(ids(TaskQuery(due: .week)), ["t1", "t2", "p1", "w1"])
        XCTAssertEqual(ids(TaskQuery(due: .unscheduled, done: .none)), ["n1", "n2"])
        // 默认：没完成的 + 最近 7 天完成的
        XCTAssertTrue(ids(TaskQuery()).contains("d1"))
        XCTAssertFalse(ids(TaskQuery()).contains("d2"))
        XCTAssertTrue(ids(TaskQuery(done: .all)).contains("d2"))
        XCTAssertFalse(ids(TaskQuery(done: .none)).contains("d1"))
        XCTAssertEqual(ids(TaskQuery(statuses: [.done])), ["d1", "d2"])
        XCTAssertEqual(ids(TaskQuery(text: "due today")), ["t1", "t2"])

        // 同一个时刻换到纽约：那边还是 12-15 晚上，“今天到期”变成 12-15 的
        var ny = cal
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        let today = Set(b.filter(TaskQuery(due: .today), now: now, calendar: ny).map(\.id))
        XCTAssertEqual(today, ["o1"])
        XCTAssertFalse(b.tasks.first { $0.id == "o1" }!.isOverdue(now: now, calendar: ny))
        XCTAssertEqual(b.tasks.first { $0.id == "w1" }!.dueState(now: now, calendar: cal), .later)
        XCTAssertEqual(b.tasks.first { $0.id == "o1" }!.dueState(now: now, calendar: cal), .overdue)
    }

    // MARK: 时间

    func testDateParsing() {
        func due(_ s: String) -> String? { TaskDates.parseDue(s, now: now, calendar: cal)?.text }
        func moment(_ s: String) -> Date? { TaskDates.parseMoment(s, now: now, calendar: cal) }
        XCTAssertEqual(due("2026-12-20"), "2026-12-20")
        XCTAssertEqual(due("2026-12-20T15:00"), "2026-12-20T15:00")
        XCTAssertEqual(due("2026-12-20 15:00"), "2026-12-20T15:00")
        XCTAssertEqual(due("2026-12-20T15:00:30"), "2026-12-20T15:00")
        // 带时区：换成本地时间（UTC 23:30 = 北京第二天 07:30）
        XCTAssertEqual(due("2026-12-20T23:30:00Z"), "2026-12-21T07:30")
        XCTAssertEqual(due("2026-12-20T10:00:00-05:00"), "2026-12-20T23:00")
        XCTAssertEqual(due("today"), "2026-12-16")
        XCTAssertEqual(due("明天"), "2026-12-17")
        XCTAssertEqual(due("后天 9:30"), "2026-12-18T09:30")
        XCTAssertEqual(due("tomorrow 3pm"), "2026-12-17T15:00")
        XCTAssertEqual(due("今晚"), "2026-12-16T20:00")
        XCTAssertEqual(due("18:00"), "2026-12-16T18:00")
        XCTAssertEqual(due("+2h"), "2026-12-16T12:00")
        XCTAssertEqual(due("in 3 days"), "2026-12-19")
        XCTAssertEqual(due("3 天后"), "2026-12-19")
        XCTAssertEqual(due("+1w"), "2026-12-23")
        for bad in ["", "2026-02-30", "2026-13-01", "25:00", "next blue moon", "2026-12-20T24:00", "15"] {
            XCTAssertNil(due(bad), bad)
        }
        // 提醒：只写日期是那天 9 点；相对时间精确到秒
        XCTAssertEqual(moment("2026-12-20"), at("2026-12-20T09:00:00+08:00"))
        XCTAssertEqual(moment("30 分钟后"), now.addingTimeInterval(1800))
        XCTAssertEqual(moment("2026-12-20T07:00:00Z"), at("2026-12-20T15:00:00+08:00"))
        // 截止的时刻
        XCTAssertEqual(TaskDue(text: "2026-12-20")!.deadline(cal), at("2026-12-21T00:00:00+08:00"))
        XCTAssertEqual(TaskDue(text: "2026-12-20T15:00")!.deadline(cal), at("2026-12-20T15:00:00+08:00"))
        XCTAssertNil(TaskDue(text: "2026-12-20T7:00"))
        XCTAssertEqual(TaskDates.isoString(now, calendar: cal), "2026-12-16T10:00:00+08:00")
    }

    // MARK: 文件

    func testJSONRoundTripKeepsUnknownFields() throws {
        let json = """
        {"version": 3, "owner": {"name": "x"}, "tasks": [
          {"id": "a1", "title": "Known", "status": "doing", "due": "2026-12-20T15:00", "createdAt": "2026-12-01T00:00:00Z",
           "future": [1, "two", null, true], "log": [{"date": "2026-12-02T01:02:03.500Z", "text": "hi", "source": "mcp"}]},
          {"id": "b2", "title": "From the future", "status": "review"},
          {"id": "c3", "title": "Minimal"}
        ]}
        """
        let board = try TaskStore.makeDecoder().decode(TaskBoard.self, from: Data(json.utf8))
        XCTAssertEqual(board.tasks.map(\.id), ["a1", "c3"])
        XCTAssertEqual(board.unreadable.count, 1)   // 不认识的状态：整个任务原样留着
        XCTAssertEqual(board.tasks[0].status, .doing)
        XCTAssertEqual(board.tasks[0].extra["future"], .array([.number(1), .string("two"), .null, .bool(true)]))
        XCTAssertEqual(board.tasks[0].log.first?.source, .mcp)
        XCTAssertEqual(board.tasks[1].status, .todo)
        XCTAssertEqual(board.tasks[1].priority, .none)
        XCTAssertEqual(board.extra["owner"], .object(["name": .string("x")]))

        let data = try TaskStore.makeEncoder().encode(board)
        let again = try TaskStore.makeDecoder().decode(TaskBoard.self, from: data)
        XCTAssertEqual(again, board)
        let raw = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(raw["version"] as? Int, 3)
        XCTAssertNotNil(raw["owner"])
        let tasks = raw["tasks"] as! [[String: Any]]
        XCTAssertEqual(tasks.count, 3)
        XCTAssertEqual(tasks.last?["status"] as? String, "review")
        XCTAssertNotNil(tasks.first?["future"])
    }

    func testConcurrentMutateFromTwoStoresKeepsEveryChange() throws {
        let path = try tempFile()
        let app = TaskStore(path: path), mcp = TaskStore(path: path)
        let n = 40
        DispatchQueue.concurrentPerform(iterations: n * 2) { i in
            let store = i % 2 == 0 ? app : mcp
            _ = try? store.mutate { board in
                board.insert(TaskItem(id: "", title: "task \(i)", now: Date(), source: i % 2 == 0 ? .app : .mcp), now: Date())
            }
        }
        let board = app.load().board
        XCTAssertEqual(board.tasks.count, n * 2)
        XCTAssertEqual(Set(board.tasks.map(\.title)).count, n * 2)
        XCTAssertEqual(Set(board.tasks.map(\.id)).count, n * 2)
        // 两边同时给同一个任务记进展
        let id = board.tasks[0].id
        DispatchQueue.concurrentPerform(iterations: 20) { i in
            _ = try? (i % 2 == 0 ? app : mcp).mutate { b in
                try b.logProgress(try b.resolve(id), note: "note \(i)", now: Date(), source: .mcp)
            }
        }
        XCTAssertEqual(mcp.load().board.task(id)?.log.filter { !$0.text.isEmpty }.count, 20)
    }

    func testCorruptFileIsQuarantined() throws {
        let path = try tempFile()
        try Data("{ not json".utf8).write(to: URL(fileURLWithPath: path))
        let store = TaskStore(path: path)
        let snap = store.load()
        XCTAssertTrue(snap.board.tasks.isEmpty)
        let moved = try XCTUnwrap(snap.quarantined)
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved))
        XCTAssertEqual(try String(contentsOfFile: moved, encoding: .utf8), "{ not json")
        // 之后照常能写
        try store.mutate { $0.insert(TaskItem(id: "x", title: "X", now: Date(), source: .app), now: Date()) }
        XCTAssertEqual(store.load().board.tasks.map(\.id), ["x"])
        XCTAssertNil(store.load().quarantined)
    }

    func testMutateErrorWritesNothing() throws {
        let path = try tempFile()
        let store = TaskStore(path: path)
        try store.mutate { $0.insert(TaskItem(id: "a", title: "A", now: now, source: .app), now: now) }
        let before = try Data(contentsOf: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try store.mutate { b in
            b.tasks[0].title = "changed"
            _ = try b.resolve("missing")
        })
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), before)
    }

    // MARK: 提醒

    func testReminderPlan() {
        var a = task("a", "Explicit reminder", due: "2026-12-20")
        a.remindAt = at("2026-12-16T11:00:00+08:00")
        let b = task("b", "Timed due", due: "2026-12-16T15:00")
        var past = task("c", "Past reminder")
        past.remindAt = at("2026-12-16T09:00:00+08:00")
        var done = task("d", "Done", .done)
        done.remindAt = at("2026-12-16T12:00:00+08:00")
        let allDay = task("e", "All-day due", due: "2026-12-17")
        let board = TaskBoard(tasks: [a, b, past, done, allDay])
        let plan = TaskReminders.plan(board, now: now, calendar: cal)
        XCTAssertEqual(plan.map(\.taskID), ["a", "b"])
        XCTAssertEqual(plan.map(\.fireDate), [at("2026-12-16T11:00:00+08:00"), at("2026-12-16T15:00:00+08:00")])
        XCTAssertTrue(plan.allSatisfy { $0.id.hasPrefix(TaskReminders.prefix) })
        // 同样的看板，id 不变；改了标题或时间，id 就变
        XCTAssertEqual(TaskReminders.plan(board, now: now, calendar: cal).map(\.id), plan.map(\.id))
        var renamed = board
        renamed.tasks[0].title = "Renamed"
        XCTAssertNotEqual(TaskReminders.plan(renamed, now: now, calendar: cal)[0].id, plan[0].id)
        XCTAssertTrue(TaskReminders.plan(board, now: now, calendar: cal, reminders: false).isEmpty)

        // 每日摘要（9:00）：今天的已经过了，从明天排；那天没有到期、逾期的不发
        let digests = TaskReminders.plan(TaskBoard(tasks: [allDay]), now: now, calendar: cal, reminders: false, digestMinutes: 9 * 60)
        XCTAssertEqual(digests.first?.fireDate, at("2026-12-17T09:00:00+08:00"))
        XCTAssertEqual(digests.first?.kind, .digest)
        XCTAssertTrue(digests.first?.body.contains("All-day due") == true)
        // 第二天起它已经逾期了，每天都提
        XCTAssertEqual(digests.count, TaskReminders.digestDays)
        XCTAssertTrue(TaskReminders.plan(TaskBoard(tasks: [task("z", "No due")]), now: now, calendar: cal, digestMinutes: 540).isEmpty)
    }
}

// MARK: - MCP

final class TaskMCPTests: XCTestCase {
    private var path: String!

    override func setUp() {
        super.setUp()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dfy-task-mcp-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        path = dir + "/tasks.json"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: Paths.parent(path))
        super.tearDown()
    }

    private func tools() -> [MCPTool] {
        let p = path!
        return PomeloMCP.taskTools(store: { TaskStore(path: p) })
    }

    @discardableResult
    private func call(_ name: String, _ args: [String: Any] = [:]) throws -> [String: Any] {
        let r = try tools().first { $0.name == name }!.run(MCPArguments(args))
        XCTAssertFalse(r.isError, r.text)
        return r.structured as? [String: Any] ?? [:]
    }

    func testCreateListUpdateLogComplete() throws {
        let created = try call("create_task", ["title": "Ship the release", "priority": "high", "due": "tomorrow",
                                               "tags": ["work"], "checklist": ["Write changelog", "Tag", "Publish"],
                                               "notes": "Version 3"])
        let task = created["task"] as! [String: Any]
        let id = task["id"] as! String
        XCTAssertEqual(task["status"] as? String, "todo")
        XCTAssertEqual(task["priority"] as? String, "high")
        XCTAssertEqual(task["checklist"] as? String, "0/3")
        XCTAssertEqual(task["createdBy"] as? String, "mcp")
        let items = task["checklistItems"] as! [[String: Any]]
        XCTAssertEqual(items.count, 3)

        // 同名的不重复建
        let dup = try call("create_task", ["title": "ship the release"])
        XCTAssertEqual((dup["task"] as? [String: Any])?["id"] as? String, id)
        XCTAssertEqual(dup["created"] as? Bool, false)
        try call("create_task", ["title": "Something else"])

        let list = try call("list_tasks")
        XCTAssertEqual(list["total"] as? Int, 2)
        XCTAssertEqual(((list["tasks"] as? [[String: Any]])?.first)?["id"] as? String, id)   // 高优先级在前
        XCTAssertEqual(try call("list_tasks", ["tag": "#WORK"])["total"] as? Int, 1)
        XCTAssertEqual(try call("list_tasks", ["query": "else"])["total"] as? Int, 1)

        let updated = try call("update_task", ["id": id, "status": "doing", "checklist_check": [items[0]["id"] as! String],
                                               "add_tags": ["release"], "due": NSNull(), "note": "Started"])["task"] as! [String: Any]
        XCTAssertEqual(updated["status"] as? String, "doing")
        XCTAssertNil(updated["due"])
        XCTAssertEqual(updated["tags"] as? [String], ["work", "release"])
        XCTAssertEqual(updated["progress"] as? Int, 33)

        let logged = try call("log_progress", ["id": id, "note": "Tagged v3", "check": ["Tag"]])["task"] as! [String: Any]
        XCTAssertEqual(logged["checklist"] as? String, "2/3")
        XCTAssertEqual(logged["lastNote"] as? String, "Tagged v3")
        let log = logged["log"] as! [[String: Any]]
        XCTAssertEqual(log.map { $0["source"] as? String }, ["mcp", "mcp"])

        let agenda = try call("task_agenda")
        XCTAssertEqual(((agenda["inProgress"] as? [[String: Any]])?.first)?["id"] as? String, id)
        XCTAssertTrue((agenda["suggestion"] as? String)?.contains(id) == true)

        let done = try call("complete_task", ["id": id, "note": "Published"])["task"] as! [String: Any]
        XCTAssertEqual(done["status"] as? String, "done")
        XCTAssertNotNil(done["completedAt"])
        XCTAssertEqual((done["log"] as? [[String: Any]])?.last?["text"] as? String, "Published")
        let again = try call("complete_task", ["id": id])
        XCTAssertEqual(again["note"] as? String, "The task was already done.")

        let full = try call("get_task", ["id": id])
        XCTAssertEqual(full["notes"] as? String, "Version 3")
        XCTAssertEqual(full["updatedBy"] as? String, "mcp")
        XCTAssertEqual(try call("list_tasks", ["status": "open"])["total"] as? Int, 1)

        // 写进的是同一个文件，App / 命令行读得到
        XCTAssertEqual(TaskStore(path: path).load().board.task(id)?.status, .done)
    }

    func testHelpfulErrors() throws {
        let t = tools()
        func run(_ name: String, _ args: [String: Any]) -> String? {
            do {
                let r = try t.first { $0.name == name }!.run(MCPArguments(args))
                return r.isError ? r.text : nil
            } catch {
                return "\(error)"
            }
        }
        try call("create_task", ["title": "Pay rent"])
        XCTAssertTrue(run("get_task", ["id": "nope1"])?.contains("list_tasks") == true)
        XCTAssertTrue(run("get_task", ["id": "rent"])?.contains("Pay rent") == true)   // 提示标题相近的
        XCTAssertNotNil(run("create_task", [:]))
        XCTAssertTrue(run("create_task", ["title": "X", "due": "someday"])?.contains("2026-12-20") == true)
        XCTAssertNotNil(run("create_task", ["title": "X", "status": "review"]))
        XCTAssertNotNil(run("update_task", ["id": "Pay rent"]))                           // 什么都没改
        XCTAssertNotNil(run("update_task", ["id": "Pay rent", "progress": 120]))
        XCTAssertNotNil(run("log_progress", ["id": "Pay rent"]))
        XCTAssertNotNil(run("log_progress", ["id": "Pay rent", "note": "x", "check": ["missing"]]))
        XCTAssertNotNil(run("list_tasks", ["due": "yesterday"]))
        // 出错的调用什么都没写
        XCTAssertEqual(TaskStore(path: path).load().board.tasks.count, 1)
    }

    func testAnnotationsAndOrder() {
        let all = PomeloMCP.tools { PomeloMCPSettings(projectRoots: [], tasksFile: "/nonexistent/tasks.json") }
        // 任务的工具接在原来的 10 个后面（笔记的工具再往后，见 NotesMCPTests）
        XCTAssertEqual(all.dropFirst(10).prefix(7).map(\.name),
                       ["list_tasks", "get_task", "task_agenda", "create_task", "update_task", "log_progress", "complete_task"])
        XCTAssertEqual(all.prefix(10).last?.name, "ai_usage")   // 原来的顺序不变，新的加在后面
        let writes: Set<String> = ["create_task", "update_task", "log_progress", "complete_task",
                                   "create_note", "append_to_note", "update_note", "add_database_row",
                                   "create_worktree", "remove_worktree"]
        for t in all {
            let a = t.definition["annotations"] as! [String: Any]
            XCTAssertEqual(a["readOnlyHint"] as? Bool, !writes.contains(t.name), t.name)
            // 只有 remove_worktree 会删东西（只删干净、已合并的 worktree）
            XCTAssertEqual(a["destructiveHint"] as? Bool, t.name == "remove_worktree", t.name)
            XCTAssertEqual(a["openWorldHint"] as? Bool, false, t.name)
        }
        XCTAssertTrue(PomeloMCP.instructions.contains("except the task tools"))
        // 通过协议调用：tools/call 能写，结果带 structuredContent
        let p = path!
        let server = MCPServer(name: "t", title: "t", version: "1", instructions: "", tools: PomeloMCP.taskTools(store: { TaskStore(path: p) }))
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"create_task","arguments":{"title":"Via protocol"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#
        let reply = try! JSONSerialization.jsonObject(with: Data(server.handle(line: line)!.utf8)) as! [String: Any]
        let result = reply["result"] as! [String: Any]
        XCTAssertNil(result["isError"])
        XCTAssertEqual(((result["structuredContent"] as? [String: Any])?["task"] as? [String: Any])?["title"] as? String, "Via protocol")
    }
}
