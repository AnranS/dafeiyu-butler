import Foundation
import XCTest
@testable import PomeloCore

/// 笔记的 MCP 工具（list_notes … add_database_row）和它们用的 NoteEdits。都在临时文件夹里，内容都是编的
final class NotesMCPTests: XCTestCase {
    private var dir: String!

    override func setUp() {
        super.setUp()
        dir = NSTemporaryDirectory() + "dfy-notes-mcp-" + UUID().uuidString
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dir)
        super.tearDown()
    }

    private var store: NoteStore { NoteStore(directory: dir) }

    private func tools() -> [MCPTool] {
        let d = dir!
        return PomeloMCP.noteTools(store: { NoteStore(directory: d) })
    }

    @discardableResult
    private func call(_ name: String, _ args: [String: Any] = [:], file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        let r = try XCTUnwrap(tools().first { $0.name == name }, name).run(MCPArguments(args))
        XCTAssertFalse(r.isError, r.text, file: file, line: line)
        return r.structured as? [String: Any] ?? [:]
    }

    /// 出错时给模型看的提示（抛出的或 isError 的结果）；没出错是 nil
    private func failure(_ name: String, _ args: [String: Any]) -> String? {
        do {
            let r = try tools().first { $0.name == name }!.run(MCPArguments(args))
            return r.isError ? r.text : nil
        } catch {
            return "\(error)"
        }
    }

    /// 文件夹里每个页面文件的内容
    private func snapshot() throws -> [String: String] {
        var out: [String: String] = [:]
        for f in store.files() { out[f.id] = try String(contentsOfFile: store.path(for: f.id), encoding: .utf8) }
        return out
    }

    /// 编的读书清单：状态（单选）、标签（多选）、读完的日子、页数、有没有、链接；第一个视图按页数从多到少
    private func makeDatabase() throws -> NotePage {
        let schema = [
            NoteProperty(id: "title", name: "Name", type: .title),
            NoteProperty(id: "st", name: "Status", type: .select, options: [
                NoteSelectOption(id: "o1", name: "To read", color: .gray), NoteSelectOption(id: "o2", name: "Reading", color: .blue),
            ]),
            NoteProperty(id: "tg", name: "Tags", type: .multiSelect, options: [NoteSelectOption(id: "t1", name: "Sci-fi", color: .green)]),
            NoteProperty(id: "dt", name: "Finished", type: .date),
            NoteProperty(id: "pg", name: "Pages", type: .number),
            NoteProperty(id: "ok", name: "Owned", type: .checkbox),
            NoteProperty(id: "ln", name: "Link", type: .url),
        ]
        return try store.create(title: "Reading list", kind: .database, icon: "📚", schema: schema,
                                views: [NoteView(name: "All", type: .table, sorts: [NoteSort(prop: "pg", ascending: false)]),
                                        NoteView(name: "Board", type: .board, groupBy: "st",
                                                 filters: [NoteFilter(prop: "st", op: .notEquals, value: "o1")])])
    }

    // MARK: 页面

    func testCreateListSearchAndGet() throws {
        let created = try call("create_note", ["title": "Trip ideas", "icon": "🧭",
                                               "content": "# Trip ideas\n\nVisit the *lighthouse* museum.\n\n- [ ] Pack the camera\n  - spare battery"])
        let trip = try XCTUnwrap(created["note"] as? [String: Any])
        let tripID = try XCTUnwrap(trip["id"] as? String)
        XCTAssertEqual(trip["kind"] as? String, "page")
        XCTAssertEqual(trip["icon"] as? String, "🧭")
        XCTAssertNil(created["message"])
        // 开头和标题一样的一级标题去掉了；缩进两格是下一级
        XCTAssertEqual(store.load(tripID)?.blocks.map(\.kind), [.paragraph, .todo, .bullet])
        XCTAssertEqual(store.load(tripID)?.blocks.last?.indent, 1)

        // 上级按标题找（不分大小写）；新页面的入口加在上级正文的最后
        let child = try call("create_note", ["title": "Packing", "parent": "trip IDEAS"])
        let childNote = try XCTUnwrap(child["note"] as? [String: Any])
        let childID = try XCTUnwrap(childNote["id"] as? String)
        XCTAssertEqual(childNote["path"] as? String, "Trip ideas")
        XCTAssertTrue((child["message"] as? String)?.contains("Trip ideas") == true)
        XCTAssertEqual(store.load(childID)?.meta.parent, tripID)
        XCTAssertEqual(store.load(tripID)?.blocks.last?.kind, .page)
        XCTAssertEqual(store.load(tripID)?.blocks.last?.text, childID)
        try call("create_note", ["title": "Recipes"])

        let top = try call("list_notes")
        XCTAssertEqual(top["total"] as? Int, 2)
        let topNotes = try XCTUnwrap(top["notes"] as? [[String: Any]])
        XCTAssertEqual(topNotes.map { $0["title"] as? String }, ["Trip ideas", "Recipes"])
        XCTAssertEqual(topNotes.first?["childCount"] as? Int, 1)
        XCTAssertEqual((try call("list_notes", ["parent": tripID])["notes"] as? [[String: Any]])?.map { $0["id"] as? String }, [childID])
        XCTAssertEqual((try call("list_notes", ["limit": 1])["notes"] as? [[String: Any]])?.count, 1)
        // query：标题里有这几个字的，哪一层都算，带着在哪
        let byTitle = try XCTUnwrap(try call("list_notes", ["query": "PACK"])["notes"] as? [[String: Any]])
        XCTAssertEqual(byTitle.map { $0["id"] as? String }, [childID])
        XCTAssertEqual(byTitle.first?["path"] as? String, "Trip ideas")

        let hits = try XCTUnwrap(try call("search_notes", ["query": "lighthouse"])["results"] as? [[String: Any]])
        XCTAssertEqual(hits.map { $0["id"] as? String }, [tripID])
        XCTAssertTrue((hits.first?["snippet"] as? String)?.contains("lighthouse") == true)
        XCTAssertEqual(try call("search_notes", ["query": "nothing like this"])["total"] as? Int, 0)

        let got = try call("get_note", ["id": tripID])
        let md = try XCTUnwrap(got["markdown"] as? String)
        XCTAssertTrue(md.hasPrefix("Visit the *lighthouse* museum."), md)
        XCTAssertTrue(md.contains("- [ ] Pack the camera\n  - spare battery"), md)
        XCTAssertTrue(md.contains("[Packing](\(childID).md)"), md)
        XCTAssertEqual((got["children"] as? [[String: Any]])?.map { $0["id"] as? String }, [childID])
        XCTAssertNil(got["database"])
        XCTAssertNil(got["order"])          // 内部的字段不给
        XCTAssertNil(got["historyVersions"])
        // 链接里的 “id.md”、带图标的标题也认
        XCTAssertEqual(try call("get_note", ["id": "\(childID).md"])["id"] as? String, childID)
        XCTAssertEqual(try call("get_note", ["id": "🧭 Trip ideas"])["id"] as? String, tripID)
    }

    func testResolveEdgeCases() throws {
        let untitled = try store.create(title: "")
        let readme = try store.create(title: "README.md")
        let lib = NoteLibrary(pages: store.loadAll())
        XCTAssertThrowsError(try NoteEdits.resolve("  ", in: lib))                                  // 空的不会配上没有标题的页面
        XCTAssertEqual(try NoteEdits.resolve("readme.md", in: lib).id, readme.id)                  // 标题本身带 .md
        XCTAssertEqual(try NoteEdits.resolve(untitled.id + ".md", in: lib).id, untitled.id)        // 链接里的写法
        XCTAssertEqual(try NoteEdits.resolve(untitled.id.uppercased(), in: lib).id, untitled.id)
    }

    func testAppendAndUpdateKeepHistory() throws {
        let page = try NoteEdits.create(store, title: "Standup", markdown: "First point").page
        let appended = try call("append_to_note", ["id": page.id, "content": "## Later\n\n- one\n- two"])
        XCTAssertEqual(appended["addedBlocks"] as? Int, 3)
        XCTAssertEqual(store.load(page.id)?.blocks.map(\.text), ["First point", "Later", "one", "two"])
        XCTAssertTrue(store.history(of: page.id).isEmpty)   // 追加不用留旧版本

        // 只改标题、图标：不留旧版本
        let renamed = try call("update_note", ["id": page.id, "title": "Daily standup", "icon": "☕️"])
        XCTAssertEqual(renamed["changed"] as? [String], ["title", "icon"])
        XCTAssertNil(renamed["historySaved"])
        XCTAssertEqual(store.load(page.id)?.meta.title, "Daily standup")
        XCTAssertTrue(store.history(of: page.id).isEmpty)

        // 整段替换正文：先把原来的存进历史版本
        let replaced = try call("update_note", ["id": page.id, "content": "Only this now"])
        XCTAssertEqual(replaced["changed"] as? [String], ["body"])
        XCTAssertEqual(replaced["historySaved"] as? Bool, true)
        XCTAssertEqual(store.load(page.id)?.blocks.map(\.text), ["Only this now"])
        let history = store.history(of: page.id)
        XCTAssertEqual(history.count, 1)
        let old = try String(contentsOfFile: history[0], encoding: .utf8)
        XCTAssertTrue(old.contains("## Later\n\n- one\n- two"), old)
        XCTAssertEqual(NoteMarkdown.parse(old, fallbackID: "x").meta.title, "Daily standup")

        // 内容一样：不写，也不再留一份
        let same = try call("update_note", ["id": page.id, "content": "Only this now"])
        XCTAssertEqual(same["changed"] as? [String], [])
        XCTAssertEqual(store.history(of: page.id).count, 1)
        // null 去掉图标
        try call("update_note", ["id": page.id, "icon": NSNull()])
        XCTAssertNil(store.load(page.id)?.meta.icon)
        XCTAssertEqual(try call("get_note", ["id": page.id])["historyVersions"] as? Int, 1)
    }

    /// 好几个调用同时往一个页面里追加：都在锁里重新读最新的文件，一条都不丢
    func testConcurrentAppendsDontLoseWrites() throws {
        let page = try NoteEdits.create(store, title: "Log").page
        let d = dir!
        DispatchQueue.concurrentPerform(iterations: 12) { i in
            _ = try? NoteEdits.append(NoteStore(directory: d), to: page.id, markdown: "- entry \(i)")
        }
        XCTAssertEqual(Set(store.load(page.id)?.blocks.map(\.text) ?? []), Set((0..<12).map { "entry \($0)" }))
    }

    // MARK: 数据库

    func testAddDatabaseRowMatchesAndCreatesOptions() throws {
        let db = try makeDatabase()
        let out = try call("add_database_row", [
            "database": db.id, "title": "The Long Voyage",
            "properties": ["status": "reading", "Tags": ["sci-fi", "Space opera"], "Finished": "2026-12-20T15:00",
                           "Pages": "412", "Owned": true, "Link": "https://example.com/book"],
            "content": "Borrowed from a friend.",
        ])
        let row = try XCTUnwrap(out["row"] as? [String: Any])
        let values = try XCTUnwrap(row["values"] as? [String: Any])
        XCTAssertEqual(values["Status"] as? String, "Reading")       // 已有的选项：不分大小写
        XCTAssertEqual(values["Tags"] as? [String], ["Sci-fi", "Space opera"])
        XCTAssertEqual(values["Finished"] as? String, "2026-12-20T15:00")
        XCTAssertEqual(values["Pages"] as? Double, 412)
        XCTAssertEqual(values["Owned"] as? Bool, true)
        XCTAssertEqual(values["Link"] as? String, "https://example.com/book")
        XCTAssertEqual(out["createdOptions"] as? [String], ["Tags: Space opera"])
        XCTAssertEqual((out["database"] as? [String: Any])?["id"] as? String, db.id)
        // 新选项写进了数据库的列里，颜色接着用下一种
        let tags = try XCTUnwrap(store.load(db.id)?.meta.schema?.first { $0.id == "tg" })
        XCTAssertEqual(tags.options.map(\.name), ["Sci-fi", "Space opera"])
        XCTAssertEqual(tags.options.last?.color, NoteColor.next(after: [.green]))
        // 行就是数据库下面的一个页面：单选存选项 id，正文是 content
        let saved = try XCTUnwrap(store.load(try XCTUnwrap(row["id"] as? String)))
        XCTAssertEqual(saved.meta.parent, db.id)
        XCTAssertEqual(saved.meta.props?["st"], .text("o2"))
        XCTAssertEqual(saved.meta.props?["tg"], .list(["t1", tags.options[1].id]))
        XCTAssertEqual(saved.meta.props?["ok"], .bool(true))
        XCTAssertEqual(saved.meta.props?["pg"], .number(412))
        XCTAssertEqual(saved.blocks.map(\.text), ["Borrowed from a friend."])

        // 单选的新选项；数据库按标题找；标题也可以写在标题列里
        let second = try call("add_database_row", ["database": "reading list", "title": "Quiet Harbor",
                                                   "properties": ["Status": "Abandoned", "Finished": "2026-11-02", "Pages": 120]])
        XCTAssertEqual(second["createdOptions"] as? [String], ["Status: Abandoned"])
        let status = try XCTUnwrap(store.load(db.id)?.meta.schema?.first { $0.id == "st" })
        XCTAssertEqual(status.options.map(\.name), ["To read", "Reading", "Abandoned"])
        XCTAssertEqual(status.options.last?.color, NoteColor.next(after: [.gray, .blue]))
        let third = try call("add_database_row", ["database": db.id, "properties": ["name": "Third Book", "Owned": "no", "Link": NSNull()]])
        XCTAssertEqual((third["row"] as? [String: Any])?["title"] as? String, "Third Book")
        XCTAssertNil(third["createdOptions"])

        // get_note：列、视图、行（第一个视图的排序：页数从多到少，没填的在最后；视图的筛选不算）
        let got = try call("get_note", ["id": db.id])
        XCTAssertEqual(got["kind"] as? String, "database")
        XCTAssertNil(got["markdown"])
        let database = try XCTUnwrap(got["database"] as? [String: Any])
        XCTAssertEqual(database["totalRows"] as? Int, 3)
        let rows = try XCTUnwrap(database["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["title"] as? String }, ["The Long Voyage", "Quiet Harbor", "Third Book"])
        XCTAssertEqual((rows.last?["values"] as? [String: Any])?["Owned"] as? Bool, false)
        let props = try XCTUnwrap(database["properties"] as? [[String: Any]])
        XCTAssertEqual(props.map { $0["type"] as? String }, ["title", "select", "multiSelect", "date", "number", "checkbox", "url"])
        XCTAssertEqual(props.first { $0["name"] as? String == "Status" }?["options"] as? [String], ["To read", "Reading", "Abandoned"])
        let views = try XCTUnwrap(database["views"] as? [[String: Any]])
        XCTAssertEqual((views.first?["sorts"] as? [[String: Any]])?.first?["property"] as? String, "Pages")
        XCTAssertEqual(views.last?["groupBy"] as? String, "Status")
        // 筛选条件里的选项 id 换成了选项名
        XCTAssertEqual((views.last?["filters"] as? [[String: Any]])?.first?["value"] as? String, "To read")
        // 行数上限
        let capped = try XCTUnwrap(try call("get_note", ["id": db.id, "max_rows": 1])["database"] as? [String: Any])
        XCTAssertEqual(capped["returnedRows"] as? Int, 1)
        XCTAssertEqual(capped["totalRows"] as? Int, 3)

        // 一行本身：get_note 带各列的值；list_notes 的上级是数据库时列它的行
        let rowNote = try call("get_note", ["id": "Quiet Harbor"])
        XCTAssertEqual(rowNote["kind"] as? String, "row")
        XCTAssertEqual((rowNote["properties"] as? [String: Any])?["Status"] as? String, "Abandoned")
        XCTAssertEqual((rowNote["properties"] as? [String: Any])?["Finished"] as? String, "2026-11-02")
        let listed = try call("list_notes", ["parent": db.id])
        XCTAssertEqual(listed["total"] as? Int, 3)
        XCTAssertEqual((listed["notes"] as? [[String: Any]])?.first?["kind"] as? String, "row")
        XCTAssertEqual((try call("list_notes")["notes"] as? [[String: Any]])?.first?["childCount"] as? Int, 3)
        // 行里的值也搜得到
        let found = try XCTUnwrap(try call("search_notes", ["query": "Space opera"])["results"] as? [[String: Any]])
        XCTAssertEqual(found.first?["title"] as? String, "The Long Voyage")
        XCTAssertEqual(found.first?["path"] as? String, "Reading list")
    }

    func testRowValuesAcceptLooseWritings() throws {
        let db = try makeDatabase()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-17T10:00:00+08:00"))
        let r = try NoteEdits.addRow(store, to: db.id, title: "Soon",
                                     properties: ["Finished": .text("tomorrow 15:00"), "Owned": .text("是"), "Pages": .text("1,024"),
                                                  "Tags": .text("Sci-fi, Essays，Sci-fi"), "Status": .list(["READING"])],
                                     now: now, calendar: cal)
        XCTAssertEqual(r.page.meta.props?["dt"], .text("2026-12-18T15:00"))
        XCTAssertEqual(r.page.meta.props?["ok"], .bool(true))
        XCTAssertEqual(r.page.meta.props?["pg"], .number(1024))
        XCTAssertEqual(r.page.meta.props?["st"], .text("o2"))
        // 逗号（中英文）分开的多选；重复的只算一次
        XCTAssertEqual(r.page.meta.props?["tg"]?.list?.count, 2)
        XCTAssertEqual(r.createdOptions, ["Tags: Essays"])
    }

    func testInputFromJSONValues() throws {
        let json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(#"{"b":true,"n":0,"d":2.5,"s":"x","l":["a",3],"z":null,"bad":[true],"o":{}}"#.utf8)) as? [String: Any])
        XCTAssertEqual(NoteEdits.Input(json: json["b"]!), .bool(true))
        XCTAssertEqual(NoteEdits.Input(json: json["n"]!), .number(0))    // 0 不当成 false
        XCTAssertEqual(NoteEdits.Input(json: json["d"]!), .number(2.5))
        XCTAssertEqual(NoteEdits.Input(json: json["s"]!), .text("x"))
        XCTAssertEqual(NoteEdits.Input(json: json["l"]!), .list(["a", "3"]))
        XCTAssertEqual(NoteEdits.Input(json: json["z"]!), .null)
        XCTAssertNil(NoteEdits.Input(json: json["bad"]!))
        XCTAssertNil(NoteEdits.Input(json: json["o"]!))
    }

    // MARK: 出错

    func testHelpfulErrorsAndNothingWritten() throws {
        let db = try makeDatabase()
        let page = try NoteEdits.create(store, title: "Ideas").page
        try NoteEdits.create(store, title: "Twin")
        try NoteEdits.create(store, title: "twin")
        let before = try snapshot()

        XCTAssertTrue(failure("get_note", ["id": "zzzzzzzz"])?.contains("search_notes") == true)
        XCTAssertTrue(failure("get_note", ["id": "Idea"])?.contains(page.id) == true)              // 提示标题相近的
        XCTAssertTrue(failure("get_note", ["id": "TWIN"])?.contains("pass the id") == true)        // 重名的要用 id
        XCTAssertNotNil(failure("get_note", [:]))
        XCTAssertNotNil(failure("list_notes", ["parent": "nowhere"]))
        XCTAssertNotNil(failure("search_notes", [:]))
        // 数据库：不能追加、替换正文，也不能当普通页面的上级
        XCTAssertTrue(failure("append_to_note", ["id": db.id, "content": "- x"])?.contains("add_database_row") == true)
        XCTAssertTrue(failure("update_note", ["id": db.id, "content": "text"])?.contains("add_database_row") == true)
        XCTAssertTrue(failure("create_note", ["title": "Row?", "parent": db.id])?.contains("add_database_row") == true)
        XCTAssertNotNil(failure("create_note", ["title": "Lost", "parent": "missing-parent"]))
        XCTAssertNotNil(failure("create_note", ["title": "  "]))
        XCTAssertTrue(failure("create_note", ["title": "Odd icon", "icon": "not an emoji"])?.contains("emoji") == true)
        XCTAssertNotNil(failure("create_note", ["title": "Odd content", "content": 42]))
        XCTAssertNotNil(failure("append_to_note", ["id": page.id, "content": "   "]))
        XCTAssertNotNil(failure("append_to_note", ["id": "zzzzzzzz", "content": "text"]))
        XCTAssertTrue(failure("update_note", ["id": page.id])?.contains("Nothing to change") == true)
        XCTAssertNotNil(failure("update_note", ["id": page.id, "title": ""]))
        XCTAssertNotNil(failure("update_note", ["id": "zzzzzzzz", "title": "New"]))
        XCTAssertTrue(failure("add_database_row", ["database": page.id, "title": "x"])?.contains("not a database") == true)
        XCTAssertTrue(failure("add_database_row", ["database": db.id, "title": "x", "properties": ["Colour": "red"]])?.contains("Status") == true)
        XCTAssertNotNil(failure("add_database_row", ["database": db.id, "title": "x", "properties": ["Pages": "lots"]]))
        XCTAssertTrue(failure("add_database_row", ["database": db.id, "title": "x", "properties": ["Finished": "someday"]])?.contains("2026-12-20") == true)
        XCTAssertNotNil(failure("add_database_row", ["database": db.id, "title": "x", "properties": ["Owned": "maybe"]]))
        XCTAssertNotNil(failure("add_database_row", ["database": db.id, "title": "x", "properties": ["Status": ["A", "B"]]]))
        XCTAssertNotNil(failure("add_database_row", ["database": db.id, "title": "x", "properties": ["Tags": ["a": 1]]]))
        XCTAssertNotNil(failure("add_database_row", ["database": db.id, "title": "x", "properties": "Status=Done"]))
        XCTAssertNotNil(failure("add_database_row", ["database": db.id, "properties": [String: Any]()]))      // 没有标题
        XCTAssertNotNil(failure("add_database_row", ["database": db.id, "title": "A", "properties": ["Name": "B"]]))   // 标题写了两个
        // 前面的值要新建选项、后面的值不对（小写的 owned 排在最后）：整行不加，选项也不加
        XCTAssertNotNil(failure("add_database_row", ["database": db.id, "title": "x",
                                                     "properties": ["Status": "Brand new", "Tags": "fresh", "owned": "maybe"]]))
        // 出错的调用什么都没写
        XCTAssertEqual(try snapshot(), before)
        XCTAssertFalse(Paths.exists(store.historyDirectory))
    }

    // MARK: 注册

    func testAnnotationsAndRegistration() {
        let all = PomeloMCP.tools { PomeloMCPSettings(projectRoots: [], tasksFile: "/nonexistent/tasks.json", notesDirectory: "/nonexistent/notes") }
        let names = ["list_notes", "search_notes", "get_note", "create_note", "append_to_note", "update_note", "add_database_row"]
        // 接在任务的工具后面（10 + 7），前面的顺序不变；worktree 的工具再往后
        XCTAssertEqual(all.dropFirst(17).prefix(7).map(\.name), names)
        let writes: Set<String> = ["create_note", "append_to_note", "update_note", "add_database_row"]
        for t in all.dropFirst(17).prefix(7) {
            let a = t.definition["annotations"] as! [String: Any]
            XCTAssertEqual(a["readOnlyHint"] as? Bool, !writes.contains(t.name), t.name)
            XCTAssertEqual(a["destructiveHint"] as? Bool, false, t.name)
            XCTAssertEqual(a["openWorldHint"] as? Bool, false, t.name)
        }
        XCTAssertEqual(all.first { $0.name == "update_note" }?.annotations.idempotent, true)
        XCTAssertEqual(all.first { $0.name == "add_database_row" }?.annotations.idempotent, false)
        XCTAssertTrue(all.first { $0.name == "update_note" }?.description.contains("history") == true)
        for n in names { XCTAssertTrue(PomeloMCP.instructions.contains(n), n) }
        XCTAssertTrue(PomeloMCP.instructions.contains("no task or note can be deleted"))
    }

    /// 通过协议调用：用设置里的笔记文件夹，结果带 structuredContent
    func testServerUsesConfiguredNotesFolder() throws {
        try NoteEdits.create(store, title: "Wired up")
        let d = dir!
        let server = PomeloMCP.server(version: "1") { PomeloMCPSettings(projectRoots: [], notesDirectory: d) }
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_notes","arguments":{},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#
        let reply = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try XCTUnwrap(server.handle(line: line)).utf8)) as? [String: Any])
        let result = try XCTUnwrap(reply["result"] as? [String: Any])
        XCTAssertNil(result["isError"])
        let notes = (result["structuredContent"] as? [String: Any])?["notes"] as? [[String: Any]]
        XCTAssertEqual(notes?.map { $0["title"] as? String }, ["Wired up"])
    }
}
