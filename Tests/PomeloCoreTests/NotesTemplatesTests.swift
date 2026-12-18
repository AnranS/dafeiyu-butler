import AppKit
@testable import PomeloCore
import XCTest

/// 模板、封面、全宽、HTML 导出、字数
final class NotesTemplatesTests: XCTestCase {
    var tmp = ""
    var store: NoteStore!

    override func setUp() {
        tmp = NSTemporaryDirectory() + "dfy-templates-" + UUID().uuidString
        store = NoteStore(directory: tmp + "/notes")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
    }

    func date(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    func pngData(width: Int = 40, height: Int = 20) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    // MARK: 变量

    func testExpandVariables() {
        let now = date("2026-12-18 09:05")
        XCTAssertEqual(NoteTemplates.expand("会议 {{date}} / {{今天}}", now: now), "会议 2026-12-18 / 2026-12-18")
        XCTAssertEqual(NoteTemplates.expand("{{now}}|{{现在}}|{{time}}|{{时间}}", now: now), "2026-12-18 09:05|2026-12-18 09:05|09:05|09:05")
        XCTAssertFalse(NoteTemplates.expand("{{weekday}}", now: now).contains("{{"))
        XCTAssertEqual(NoteTemplates.expand("{{星期}}", now: now), NoteTemplates.expand("{{weekday}}", now: now))
        XCTAssertEqual(NoteTemplates.expand("没有变量 {{别的}}", now: now), "没有变量 {{别的}}")
        XCTAssertEqual(NoteTemplates.displayName("周会 {{date}}"), "周会")
        XCTAssertEqual(NoteTemplates.displayName("{{date}} {{weekday}}"), L("无标题模板"))
    }

    func testBuiltInTemplates() {
        let all = NoteTemplates.builtIn()
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertTrue(all.allSatisfy { $0.builtIn && $0.icon != nil && !$0.name.isEmpty })
        // 每次新生成：数据库字段的 id 不一样，看板按自己的状态字段分列（状态的选项分好了组）
        let a = NoteTemplates.taskBoard(), b = NoteTemplates.taskBoard()
        XCTAssertNotEqual(a.schema?[1].id, b.schema?[1].id)
        for t in all where t.kind == .database {
            let schema = t.schema ?? []
            XCTAssertEqual(schema.first?.type, .title)
            for v in t.views ?? [] where v.type == .board {
                let status = schema.first { $0.id == v.groupBy }
                XCTAssertEqual(status?.type, .status)
                XCTAssertEqual(status?.options.compactMap(\.group), [.todo, .inProgress, .complete])
            }
        }
        // 套用：变量换掉、块换新 id
        let meeting = all.first { $0.id == "builtin.meeting" }!
        let (title, blocks) = NoteTemplates.instantiate(meeting, now: date("2026-12-18 09:05"))
        XCTAssertTrue(title.hasSuffix("2026-12-18"), title)
        XCTAssertTrue(blocks[0].text.contains("2026-12-18 09:05"))
        XCTAssertEqual(blocks.count, meeting.blocks.count)
        XCTAssertTrue(zip(blocks, meeting.blocks).allSatisfy { $0.id != $1.id && $0.kind == $1.kind })
    }

    // MARK: 自己存的模板

    func testSaveApplyAndDeleteUserTemplate() throws {
        // 一个带图片、封面、子页面的页面
        var page = try store.create(title: "周会 {{date}}", icon: "🗓️")
        let child = try store.create(title: "附录", parent: page.id)
        try FileManager.default.createDirectory(atPath: tmp + "/src", withIntermediateDirectories: true)
        try pngData().write(to: URL(fileURLWithPath: tmp + "/src/图.png"))
        let image = try store.importAsset(from: tmp + "/src/图.png", for: page.id)
        let cover = try store.importAsset(data: try pngData(width: 80), name: "cover.png", for: page.id)
        page.meta.cover = cover
        page.blocks = [NoteBlock(kind: .heading2, text: "议题"), NoteBlock(kind: .image, text: image, extra: "示意"),
                       NoteBlock(kind: .page, text: child.id), NoteBlock(kind: .todo, text: "整理 {{date}} 的结论")]
        try store.save(page)

        let templates = NoteTemplateStore(store: store)
        let saved = try templates.save(page)
        XCTAssertEqual(saved.name, "周会")
        XCTAssertEqual(saved.title, "周会 {{date}}")
        XCTAssertFalse(saved.blocks.contains { $0.kind == .page }, "子页面入口不带进模板")
        // 附件复制进模板自己的文件夹，路径跟着换
        XCTAssertEqual(saved.blocks[1].text, "assets/\(saved.id)/图.png")
        XCTAssertEqual(saved.cover, "assets/\(saved.id)/cover.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: templates.directory + "/assets/\(saved.id)/图.png"))
        // 模板不算页面
        XCTAssertNil(store.load(saved.id))
        XCTAssertEqual(store.loadAll().count, 2)
        XCTAssertEqual(templates.list().map(\.id), [saved.id])

        // 用模板新建：变量换掉，附件复制给新页面
        let made = try templates.create(from: try XCTUnwrap(templates.list().first), parent: nil, now: date("2026-12-25 10:00"))
        XCTAssertEqual(made.meta.title, "周会 2026-12-25")
        XCTAssertEqual(made.meta.icon, "🗓️")
        XCTAssertEqual(made.blocks.map(\.kind), [.heading2, .image, .todo])
        XCTAssertEqual(made.blocks[1].text, "assets/\(made.id)/图.png")
        XCTAssertEqual(made.blocks[2].text, "整理 2026-12-25 的结论")
        XCTAssertEqual(made.meta.cover, "assets/\(made.id)/cover.png")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.resolve(made.blocks[1].text)))
        XCTAssertEqual(store.load(made.id)?.blocks.count, 3)

        // 删除模板：文件和附件都没了，页面不受影响
        try templates.delete(saved.id)
        XCTAssertTrue(templates.list().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: templates.directory + "/assets/\(saved.id)"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.resolve(made.blocks[1].text)))
    }

    func testApplyToEmptyPageKeepsTitleAndMakesDatabase() throws {
        let templates = NoteTemplateStore(store: store)
        var page = try store.create(title: "我的任务")
        try templates.apply(NoteTemplates.taskBoard(), to: &page)
        XCTAssertEqual(page.meta.title, "我的任务")  // 已经有标题就不换
        XCTAssertEqual(page.meta.icon, "🗂️")
        XCTAssertEqual(page.meta.kind, .database)
        XCTAssertEqual(page.meta.schema?.count, 5)
        XCTAssertEqual(page.meta.views?.first?.type, .board)

        var blank = try store.create(title: "")
        try templates.apply(NoteTemplates.builtIn().first { $0.id == "builtin.todo" }!, to: &blank)
        XCTAssertEqual(blank.meta.title, L("待办清单"))
        XCTAssertEqual(blank.blocks.filter { $0.kind == .todo }.count, 3)
    }

    // MARK: 封面、全宽

    func testCoverAndFullWidthRoundTripAndOldFiles() throws {
        XCTAssertEqual(NoteCover.kind("gradient:2"), .gradient(2))
        XCTAssertEqual(NoteCover.kind("color:blue"), .color(.blue))
        XCTAssertEqual(NoteCover.kind("assets/abc/c.png"), .image("assets/abc/c.png"))
        for bad in ["gradient:0", "gradient:99", "color:black", "/etc/passwd", "assets/../x.png", "https://example.com/a.png", ""] {
            XCTAssertNil(NoteCover.kind(bad), bad)
        }
        var page = try store.create(title: "封面")
        page.meta.cover = "gradient:3"
        page.meta.fullWidth = true
        try store.save(page)
        let text = try String(contentsOfFile: store.path(for: page.id), encoding: .utf8)
        XCTAssertTrue(text.contains("\"cover\" : \"gradient:3\"") || text.contains("\"cover\":\"gradient:3\""), text)
        let back = try XCTUnwrap(store.load(page.id))
        XCTAssertEqual(back.meta.cover, "gradient:3")
        XCTAssertTrue(back.meta.fullWidth)
        // 默认值不写进文件；旧文件（没有这两个字段）照常读
        let plain = try store.create(title: "普通")
        let plainText = try String(contentsOfFile: store.path(for: plain.id), encoding: .utf8)
        XCTAssertFalse(plainText.contains("cover") || plainText.contains("fullWidth"))
        XCTAssertNil(store.load(plain.id)?.meta.cover)
        // 手改成别处的路径：不认
        let hacked = plainText.replacingOccurrences(of: "\"kind\"", with: "\"cover\" : \"/etc/hosts\",\n  \"kind\"")
        try hacked.write(toFile: store.path(for: plain.id), atomically: true, encoding: .utf8)
        XCTAssertNil(store.load(plain.id)?.meta.cover)
    }

    // MARK: HTML 导出

    func testWriteStandaloneHTML() throws {
        var page = try store.create(title: "分享 <页>", icon: "📮")
        let other = try store.create(title: "别的页")
        let image = try store.importAsset(data: try pngData(), name: "a.png", for: page.id)
        page.meta.cover = "gradient:1"
        page.blocks = [
            NoteBlock(text: "看 [别的页](notes://\(other.id)) 和 [网站](https://example.com)"),
            NoteBlock(kind: .image, text: image, extra: "图"),
            NoteBlock(kind: .image, text: "https://example.com/r.png"),
        ]
        try store.save(page)
        let library = NoteLibrary(pages: store.loadAll())
        let path = tmp + "/out/分享.html"
        try FileManager.default.createDirectory(atPath: tmp + "/out", withIntermediateDirectories: true)
        try NoteExporter.writeHTML(pageID: page.id, library: library, store: store, to: path)
        let html = try String(contentsOfFile: path, encoding: .utf8)
        XCTAssertTrue(html.contains("<title>分享 &lt;页&gt;</title>"))
        XCTAssertTrue(html.contains("src=\"data:image/png;base64,"), "本机图片嵌进文件")
        XCTAssertFalse(html.contains("file://"), "不留本机路径")
        XCTAssertFalse(html.contains("notes://"))
        // 提到的页面：图标 + 标题，只留文字（没有图标的页面用 📄）
        XCTAssertTrue(html.contains("<span class=\"local-link\">📄 别的页</span>"), html)
        XCTAssertTrue(html.contains("href=\"https://example.com\""))
        XCTAssertTrue(html.contains("src=\"https://example.com/r.png\""))
        XCTAssertTrue(html.contains("class=\"cover\" style=\"background:linear-gradient(135deg,#38bdf8,#1e3a8a)\""))
        XCTAssertThrowsError(try NoteExporter.writeHTML(pageID: "nope", library: library, store: store, to: path))
    }

    // MARK: 字数

    func testWordCount() {
        XCTAssertEqual(NoteText.counts("你好世界").cjk, 4)
        XCTAssertEqual(NoteText.counts("你好世界").words, 0)
        XCTAssertEqual(NoteText.counts("Hello, world! It's e-mail 2026.").cjk, 0)
        XCTAssertEqual(NoteText.counts("Hello, world! It's e-mail 2026.").words, 5)  // It's、e-mail 各算一个词
        XCTAssertEqual(NoteText.wordCount("用 Swift 写 3 个 app"), 3 + 3)
        XCTAssertEqual(NoteText.readingMinutes(""), 0)
        XCTAssertEqual(NoteText.readingMinutes("字"), 1)
        XCTAssertEqual(NoteText.readingMinutes(String(repeating: "字", count: 900)), 3)
    }

    // MARK: 命令行和 MCP 用的：按名字找模板、用模板新建

    func testFindTemplate() throws {
        let templates = NoteTemplateStore(store: store)
        XCTAssertEqual(templates.find("builtin.meeting")?.id, "builtin.meeting")
        XCTAssertEqual(templates.find(" Meeting ")?.id, "builtin.meeting")
        XCTAssertEqual(templates.find("tasks")?.kind, .database)
        XCTAssertEqual(templates.find(NoteTemplates.builtIn()[1].name)?.id, "builtin.weekly")
        XCTAssertNil(templates.find("nope"))
        XCTAssertNil(templates.find("  "))
        var page = try store.create(title: "Standup notes", icon: "☕️", blocks: [NoteBlock(kind: .todo, text: "Review PRs")])
        page = try store.save(page)
        let mine = try templates.save(page)
        XCTAssertEqual(templates.find(mine.id)?.name, "Standup notes")
        XCTAssertEqual(templates.find("standup NOTES")?.id, mine.id)
        XCTAssertEqual(templates.all().count, NoteTemplates.builtIn().count + 1)
        XCTAssertThrowsError(try NoteEdits.template("nope", store: store)) { error in
            guard case .noTemplate(let ref, let available) = error as? NoteEdits.Failure else { return XCTFail("\(error)") }
            XCTAssertEqual(ref, "nope")
            XCTAssertTrue(available.contains("\(mine.id) Standup notes"))
            XCTAssertTrue(available.contains { $0.hasPrefix("builtin.meeting ") })
        }
    }

    func testCreateWithTemplate() throws {
        let now = date("2026-12-20 09:30")
        let meeting = try NoteEdits.template("meeting", store: store)
        // 不写标题：用模板的（变量换成当天）
        let a = try NoteEdits.create(store, title: "", template: meeting, now: now)
        XCTAssertEqual(a.page.meta.title, NoteTemplates.expand(meeting.title, now: now))
        XCTAssertTrue(a.page.meta.title.contains("2026-12-20"))
        XCTAssertEqual(a.page.meta.icon, "📝")
        XCTAssertEqual(a.page.blocks.map(\.kind), meeting.blocks.map(\.kind))
        XCTAssertTrue(a.page.blocks[0].text.contains("2026-12-20 09:30"))
        // 写了标题、图标、正文、上级：标题图标用写的，正文接在模板后面，上级末尾加入口
        let parent = try NoteEdits.create(store, title: "Team")
        let b = try NoteEdits.create(store, title: "Weekly sync", markdown: "- Extra point", parent: parent.page.id, icon: "🧭",
                                     template: meeting, now: now)
        XCTAssertEqual(b.page.meta.title, "Weekly sync")
        XCTAssertEqual(b.page.meta.icon, "🧭")
        XCTAssertEqual(b.page.blocks.count, meeting.blocks.count + 1)
        XCTAssertEqual(b.page.blocks.last?.kind, .bullet)
        XCTAssertEqual(b.page.blocks.last?.text, "Extra point")
        XCTAssertEqual(b.parent?.blocks.last?.kind, .page)
        XCTAssertEqual(b.parent?.blocks.last?.text, b.page.id)
        let saved = try XCTUnwrap(store.load(b.page.id))
        XCTAssertEqual(saved.meta.title, "Weekly sync")
        XCTAssertEqual(saved.blocks.count, meeting.blocks.count + 1)
        // 数据库模板：变成数据库；不能带正文
        let tasks = try NoteEdits.template("tasks", store: store)
        let c = try NoteEdits.create(store, title: "", template: tasks, now: now)
        XCTAssertTrue(c.page.isDatabase)
        XCTAssertEqual(c.page.meta.schema?.count, tasks.schema?.count)
        XCTAssertEqual(store.load(c.page.id)?.isDatabase, true)
        XCTAssertThrowsError(try NoteEdits.create(store, title: "", markdown: "text", template: tasks)) { error in
            XCTAssertEqual(error as? NoteEdits.Failure, .isDatabase(tasks.name))
        }
        // 没模板也没标题还是不行
        XCTAssertThrowsError(try NoteEdits.create(store, title: " ")) { XCTAssertEqual($0 as? NoteEdits.Failure, .emptyTitle) }
    }

    func testMCPCreateNoteWithTemplate() throws {
        let dir = store.directory
        let tool = try XCTUnwrap(PomeloMCP.noteTools(store: { NoteStore(directory: dir) }).first { $0.name == "create_note" })
        let r = try tool.run(MCPArguments(["template": "journal", "content": "Felt good."]))
        XCTAssertFalse(r.isError, r.text)
        let page = try XCTUnwrap(NoteLibrary(pages: store.loadAll()).pages.values.first)
        XCTAssertEqual(page.meta.icon, "📔")
        XCTAssertEqual(page.blocks.last?.text, "Felt good.")
        XCTAssertFalse(page.meta.title.isEmpty)
        // 模板写错：报错里列出有哪些
        XCTAssertThrowsError(try tool.run(MCPArguments(["title": "X", "template": "nope"]))) { error in
            XCTAssertTrue("\(error)".contains("No template 'nope'"), "\(error)")
            XCTAssertTrue("\(error)".contains("builtin.meeting"), "\(error)")
        }
        // 标题和模板都没有
        XCTAssertThrowsError(try tool.run(MCPArguments([:])))
        XCTAssertEqual(store.files().count, 1)
    }
}
