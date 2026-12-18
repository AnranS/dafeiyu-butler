import AppKit
import Foundation
import PDFKit
import XCTest
@testable import PomeloCore

/// 笔记的导入导出：CSV 读写和类型推断；Notion 导出（文件夹、zip、zip 套 zip）、Markdown 文件夹（Obsidian）、单个 .md / .csv 的导入；
/// 导出 Markdown 文件夹、HTML、PDF。内容都是编的，都在临时文件夹里
final class NotesImportExportTests: XCTestCase {
    var tmp = ""
    var store: NoteStore!

    override func setUpWithError() throws {
        tmp = NSTemporaryDirectory() + "dfy-notes-io-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        store = NoteStore(directory: tmp + "/store")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
    }

    /// 1×1 的 PNG
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!

    func write(_ path: String, _ text: String) {
        writeData(path, Data(text.utf8))
    }

    func writeData(_ path: String, _ data: Data) {
        try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! data.write(to: URL(fileURLWithPath: path))
    }

    func library(_ s: NoteStore? = nil) -> NoteLibrary { NoteLibrary(pages: (s ?? store).loadAll()) }

    func child(_ lib: NoteLibrary, of parent: String?, titled title: String) -> NotePage? {
        lib.pages.values.first { $0.meta.parent == parent && $0.meta.title == title }
    }

    func zip(_ source: String, to zipPath: String, keepParent: Bool) {
        var args = ["-c", "-k", "--sequesterRsrc"]
        if keepParent { args.append("--keepParent") }
        let r = Shell.run("/usr/bin/ditto", args + [source, zipPath])
        XCTAssertTrue(r.ok, r.stderr)
    }

    func importLeftovers() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []).filter { $0.hasPrefix("dafeiyu-import-") })
    }

    // MARK: CSV

    func testCSVParseEdgeCases() {
        let text = "\u{FEFF}名称,备注,数量\r\n甲,\"带逗号, 的\",1\r\n乙,\"两行\n第二行\",\r\n\r\n丙,\"引号\"\"里\"\"面\",\"\"\n丁"
        XCTAssertEqual(NoteCSV.parse(text), [
            ["名称", "备注", "数量"],
            ["甲", "带逗号, 的", "1"],
            ["乙", "两行\n第二行", ""],
            ["丙", "引号\"里\"面", ""],
            ["丁"],
        ])
        // 只用 CR 换行；最后一格是空的；空文件
        XCTAssertEqual(NoteCSV.parse("a,b\rc,"), [["a", "b"], ["c", ""]])
        XCTAssertEqual(NoteCSV.parse(""), [])
        // 写出去再读回来一样
        let rows = [["标题", "说明"], ["有,逗号", "有\"引号\""], ["换\r\n行", " 前后空格 "], ["", "普通"]]
        let csv = NoteCSV.write(rows)
        XCTAssertTrue(csv.hasSuffix("\r\n"))
        XCTAssertEqual(NoteCSV.parse(csv), rows)
        XCTAssertEqual(NoteCSV.escape("plain"), "plain")
        XCTAssertEqual(NoteCSV.escape("a,b"), "\"a,b\"")
        XCTAssertEqual(NoteCSV.escape("say \"hi\""), "\"say \"\"hi\"\"\"")
        // 编码：UTF-8 带 BOM、UTF-16、GB18030；二进制的不认
        XCTAssertEqual(NoteCSV.text(from: Data([0xEF, 0xBB, 0xBF]) + Data("中文".utf8)), "中文")
        XCTAssertEqual(NoteCSV.text(from: "中文,ab".data(using: .utf16)!), "中文,ab")
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        XCTAssertEqual(NoteCSV.text(from: "简体中文".data(using: gb18030)!), "简体中文")
        XCTAssertNil(NoteCSV.text(from: Data([0x89, 0x50, 0x00, 0x01])))
    }

    func testInferType() {
        XCTAssertEqual(NoteCSV.inferType(["Yes", "No", "", "yes"]), .checkbox)
        XCTAssertEqual(NoteCSV.inferType(["是", "否", "是"]), .checkbox)
        XCTAssertEqual(NoteCSV.inferType(["true", "FALSE"]), .checkbox)
        XCTAssertEqual(NoteCSV.inferType(["1", "-2.5", "1,234.5", "3e2", ""]), .number)
        XCTAssertEqual(NoteCSV.inferType(["007", "008", "009"]), .text)  // 补了零的是编号
        XCTAssertEqual(NoteCSV.inferType(["2026-12-17", "2026/12/18", "December 19, 2026", "December 20, 2026 3:00 PM", "2026年12月21日"]), .date)
        XCTAssertEqual(NoteCSV.inferType(["https://example.com/a", "http://example.org"]), .url)
        XCTAssertEqual(NoteCSV.inferType(["进行中", "已完成", "进行中", ""]), .select)
        XCTAssertEqual(NoteCSV.inferType(["工作, 紧急", "工作", "学习, 工作"]), .multiSelect)
        XCTAssertEqual(NoteCSV.inferType(["一", "二", "三"]), .text)  // 没有重复的
        XCTAssertEqual(NoteCSV.inferType(["你好, 世界", "再见, 朋友"]), .text)  // 有逗号，但拆开的各项都不重复
        XCTAssertEqual(NoteCSV.inferType(["", "  "]), .text)
        XCTAssertEqual(NoteCSV.inferType((1...13).map { "选项\($0)" } + ["选项1"]), .text)  // 超过 12 种
        // 日期统一成存的写法
        XCTAssertEqual(NoteCSV.date("December 17, 2026"), "2026-12-17")
        XCTAssertEqual(NoteCSV.date("December 17, 2026 3:00 PM"), "2026-12-17T15:00")
        XCTAssertEqual(NoteCSV.date("Dec 17, 2026 12:05 AM"), "2026-12-17T00:05")
        XCTAssertEqual(NoteCSV.date("17 December 2026"), "2026-12-17")
        XCTAssertEqual(NoteCSV.date("2026/12/17"), "2026-12-17")
        XCTAssertEqual(NoteCSV.date("2026-12-17 09:30"), "2026-12-17T09:30")
        XCTAssertEqual(NoteCSV.date("2026-12-17T09:30:00.000Z"), "2026-12-17T09:30")
        XCTAssertEqual(NoteCSV.date("2026年12月17日 8:05"), "2026-12-17T08:05")
        XCTAssertEqual(NoteCSV.date("December 17, 2026 → December 20, 2026"), "2026-12-17")
        XCTAssertEqual(NoteCSV.date("12/17/2026"), "2026-12-17")
        XCTAssertEqual(NoteCSV.date("17/12/2026"), "2026-12-17")
        XCTAssertNil(NoteCSV.date("2026-02-30"))
        XCTAssertNil(NoteCSV.date("Smarch 17, 2026"))
        XCTAssertNil(NoteCSV.date("下周一"))
        XCTAssertNil(NoteCSV.date("December 17, 2026 13:00 PM"))
        XCTAssertEqual(NoteCSV.number("1,234"), 1234)
        XCTAssertNil(NoteCSV.number("1,2"))
        XCTAssertNil(NoteCSV.number("nan"))
    }

    func testCSVTableBuildsSchemaRowsAndOptions() {
        let table = NoteCSV.table(NoteCSV.parse("编号,名称,价格,上架,类别,标签\n007,苹果,3.5,是,水果,\"红, 甜\"\n008,香蕉,2,否,水果,\"甜, 软\"\n,白菜,,是,蔬菜,\n"))
        XCTAssertEqual(table.schema.map(\.name), ["名称", "编号", "价格", "上架", "类别", "标签"])
        XCTAssertEqual(table.schema.map(\.type), [.title, .text, .number, .checkbox, .select, .multiSelect])
        XCTAssertEqual(table.schema[0].id, "title")
        XCTAssertEqual(table.schema[4].options.map(\.name), ["水果", "蔬菜"])
        XCTAssertEqual(table.schema[5].options.map(\.name), ["红", "甜", "软"])
        XCTAssertEqual(Set(table.schema[5].options.map(\.color)).count, 3)  // 颜色依次换
        XCTAssertEqual(table.rows.map(\.title), ["苹果", "香蕉", "白菜"])
        XCTAssertEqual(table.rows[0].props[table.schema[1].id], .text("007"))
        XCTAssertEqual(table.rows[1].props[table.schema[2].id], .number(2))
        XCTAssertEqual(table.rows[1].props[table.schema[3].id], .bool(false))
        let tags = table.schema[5]
        XCTAssertEqual(table.rows[1].props[tags.id]?.list?.compactMap { tags.option($0)?.name }, ["甜", "软"])
        XCTAssertNil(table.rows[2].props[table.schema[1].id])  // 空格子没有值
        XCTAssertNil(table.rows[2].props[tags.id])
        // 表头少了的列：起个名字
        XCTAssertEqual(NoteCSV.table([["a"], ["1", "x"]]).schema.map(\.name), ["a", "第 2 列"])
    }

    // MARK: Notion 导出

    /// 编一个 Notion 的 “Markdown & CSV” 导出：两个顶层页面；一个子页面、一个数据库（两份 CSV，有一行带页面）、两张图
    func makeNotionExport(in dir: String) {
        let home = "Team Home 0123456789abcdef0123456789abcdef"
        let meeting = "Meeting Notes 11111111111111111111111111111111"
        let tasks = "Tasks 22222222222222222222222222222222"
        let draft = "Write draft 33333333333333333333333333333333"
        let reading = "Reading List 44444444444444444444444444444444"
        func enc(_ s: String) -> String { s.replacingOccurrences(of: " ", with: "%20") }
        write("\(dir)/\(home).md", """
        # Team Home

        Welcome to the **team** space.

        [Meeting Notes](\(enc(home))/\(enc(meeting)).md)

        [Tasks](\(enc(home))/\(enc(tasks)).csv)

        ![diagram.png](\(enc(home))/diagram.png)

        See [the notes](\(enc(home))/\(enc(meeting)).md), [Reading List](\(enc(reading)).md) and [gone](Nowhere%2055555555555555555555555555555555.md).

        [Reading List](https://www.notion.so/Reading-List-44444444444444444444444444444444)

        ```
        [kept](\(enc(home))/\(enc(meeting)).md)
        ```
        """)
        writeData("\(dir)/\(home)/diagram.png", png)
        write("\(dir)/\(home)/\(meeting).md", "# Meeting Notes\n\n- Agenda\n    - Budget\n\n<aside>\n💡 Bring snacks\n</aside>\n\n![escape](../../outside.png)\n")
        write("\(dir)/\(home)/\(tasks).csv", "\u{FEFF}Name,Status\nWrite draft,Done\n")
        write("\(dir)/\(home)/\(tasks)_all.csv", "\u{FEFF}Name,Status,Tags,Due,Done,Points,Link\n"
              + "Write draft,Done,\"Docs, Urgent\",\"December 17, 2026\",Yes,3,https://example.com/a\n"
              + "Review,In progress,Docs,\"December 18, 2026 3:00 PM\",No,1.5,https://example.com/b\n"
              + "Ship,Done,\"Urgent, Docs\",2026/12/20,No,8,https://example.com/c\n")
        write("\(dir)/\(home)/\(tasks)/\(draft).md",
              "# Write draft\n\nStatus: Done\nTags: Docs, Urgent\nDue: December 17, 2026\n\nFirst paragraph of the draft.\n\n![chart.png](\(enc(draft))/chart.png)\n")
        writeData("\(dir)/\(home)/\(tasks)/\(draft)/chart.png", png)
        write("\(dir)/\(reading).md", "# Reading List\n\nBooks to read.\n")
    }

    func assertNotionImport(_ report: NoteImportReport, rootTitle: String, line: UInt = #line) throws {
        let lib = library()
        let root = try XCTUnwrap(report.rootID.flatMap { lib[$0] })
        XCTAssertEqual(root.meta.title, rootTitle, line: line)
        XCTAssertNil(root.meta.parent, line: line)
        let home = try XCTUnwrap(child(lib, of: root.id, titled: "Team Home"))
        let reading = try XCTUnwrap(child(lib, of: root.id, titled: "Reading List"))
        // 外面包的那一页：正文是下级页面的入口
        XCTAssertEqual(root.blocks.map(\.kind), [.page, .page], line: line)
        XCTAssertEqual(root.blocks.map(\.text), [reading.id, home.id], line: line)
        let meeting = try XCTUnwrap(child(lib, of: home.id, titled: "Meeting Notes"))
        let tasks = try XCTUnwrap(child(lib, of: home.id, titled: "Tasks"))
        XCTAssertTrue(tasks.isDatabase, line: line)
        XCTAssertLessThan(meeting.meta.order, tasks.meta.order, line: line)  // 正文里先提到的排前面

        // Team Home：单独一行的链接是入口，句子里的是 notes://，对不上的原样，代码块里的不动
        XCTAssertEqual(home.blocks.map(\.kind), [.paragraph, .page, .page, .image, .paragraph, .page, .code], line: line)
        XCTAssertEqual(home.blocks[0].text, "Welcome to the **team** space.", line: line)
        XCTAssertEqual(home.blocks[1].text, meeting.id, line: line)
        XCTAssertEqual(home.blocks[2].text, tasks.id, line: line)
        XCTAssertEqual(home.blocks[3].text, "assets/\(home.id)/diagram.png", line: line)
        XCTAssertEqual(home.blocks[3].extra, "", line: line)  // Notion 拿文件名当说明的不要
        XCTAssertTrue(Paths.exists(store.resolve(home.blocks[3].text)), line: line)
        XCTAssertEqual(home.blocks[4].text, "See [the notes](notes://\(meeting.id)), [Reading List](notes://\(reading.id)) "
                       + "and [gone](Nowhere%2055555555555555555555555555555555.md).", line: line)
        XCTAssertEqual(home.blocks[5].text, reading.id, line: line)  // 单独一行的 notion.so 链接
        XCTAssertTrue(home.blocks[6].text.contains("Meeting%20Notes"), line: line)

        // Meeting Notes：Notion 的四个空格缩进、提示框；跑出导入文件夹的图片不导入，原样留着
        XCTAssertEqual(meeting.blocks.map(\.kind), [.bullet, .bullet, .callout, .image], line: line)
        XCTAssertEqual(meeting.blocks.map(\.indent), [0, 1, 0, 0], line: line)
        XCTAssertEqual(meeting.blocks[2].text, "Bring snacks", line: line)
        XCTAssertEqual(meeting.blocks[3].text, "../../outside.png", line: line)
        XCTAssertFalse(Paths.exists(store.assetsDirectory + "/" + meeting.id), line: line)
        XCTAssertTrue(report.skipped.contains { $0.path == "../../outside.png" }, line: line)

        // 数据库：用的是 _all.csv（三行），类型都猜对了
        let schema = try XCTUnwrap(tasks.meta.schema)
        XCTAssertEqual(schema.map(\.name), ["Name", "Status", "Tags", "Due", "Done", "Points", "Link"], line: line)
        XCTAssertEqual(schema.map(\.type), [.title, .select, .multiSelect, .date, .checkbox, .number, .url], line: line)
        XCTAssertEqual(schema[1].options.map(\.name), ["Done", "In progress"], line: line)
        XCTAssertEqual(Set(schema[1].options.map(\.color)).count, 2, line: line)
        XCTAssertEqual(tasks.meta.views?.map(\.type), [.table, .board], line: line)
        let rows = lib.rows(of: tasks.id)
        XCTAssertEqual(rows.map(\.meta.title), ["Write draft", "Review", "Ship"], line: line)
        func shown(_ row: NotePage, _ name: String) -> String? {
            guard let p = schema.first(where: { $0.name == name }) else { return nil }
            return NoteDatabase.stored(row, p).flatMap { NoteDatabase.display($0, p) }
        }
        XCTAssertEqual(rows.map { shown($0, "Status") }, ["Done", "In progress", "Done"], line: line)
        XCTAssertEqual(rows.map { shown($0, "Tags") }, ["Docs, Urgent", "Docs", "Urgent, Docs"], line: line)
        XCTAssertEqual(rows.map { shown($0, "Due") }, ["2026-12-17", "2026-12-18 15:00", "2026-12-20"], line: line)
        XCTAssertEqual(rows.map { $0.meta.props?[schema[4].id] }, [.bool(true), .bool(false), .bool(false)], line: line)
        XCTAssertEqual(rows.map { shown($0, "Points") }, ["3", "1.5", "8"], line: line)
        // 带页面的那一行：标题下面的 “字段: 值” 去掉了，图片导进来了
        XCTAssertEqual(rows[0].blocks.map(\.kind), [.paragraph, .image], line: line)
        XCTAssertEqual(rows[0].blocks[0].text, "First paragraph of the draft.", line: line)
        XCTAssertEqual(rows[0].blocks[1].text, "assets/\(rows[0].id)/chart.png", line: line)
        XCTAssertTrue(rows[1].blocks.isEmpty, line: line)

        XCTAssertEqual(report.pages, 4, line: line)  // 外面包的、Team Home、Meeting Notes、Reading List
        XCTAssertEqual(report.databases, 1, line: line)
        XCTAssertEqual(report.rows, 3, line: line)
        XCTAssertEqual(report.attachments, 2, line: line)
        XCTAssertEqual(report.summary, "导入了 4 个页面、1 个数据库（3 行）、2 个附件，跳过了 \(report.skipped.count) 项", line: line)
    }

    func testImportNotionFolder() throws {
        let export = tmp + "/Notion Sample"
        makeNotionExport(in: export)
        // 指向导入文件夹外面的符号链接：不跟过去
        write(tmp + "/private.md", "# 不该被导入\n")
        try FileManager.default.createSymbolicLink(atPath: export + "/Linked 66666666666666666666666666666666.md",
                                                   withDestinationPath: tmp + "/private.md")
        let report = try NoteImporter(store: store).importItem(at: export)
        try assertNotionImport(report, rootTitle: "Notion Sample")
        XCTAssertTrue(report.skipped.contains { $0.path == "Linked 66666666666666666666666666666666.md" })
        XCTAssertFalse(library().pages.values.contains { $0.meta.title == "不该被导入" })
        // 报告里不写本机的完整路径
        XCTAssertFalse(report.skipped.contains { $0.path.hasPrefix("/") })
    }

    func testImportNotionZip() throws {
        let export = tmp + "/src/Notion Sample"
        makeNotionExport(in: export)
        let zipPath = tmp + "/notion-sample.zip"
        zip(export, to: zipPath, keepParent: true)
        let before = importLeftovers()
        let report = try NoteImporter(store: store).importItem(at: zipPath)
        // zip 里最上面就一个文件夹：它就是最上面那一页，不再包一层
        try assertNotionImport(report, rootTitle: "Notion Sample")
        XCTAssertEqual(importLeftovers(), before)  // 解压用的临时文件夹删掉了
    }

    func testImportNestedNotionZip() throws {
        // Notion 的大导出：外面的 zip 里是 Export-…-Part-1.zip，里面才是页面
        let export = tmp + "/parts/content"
        makeNotionExport(in: export)
        let partDir = tmp + "/parts/outer"
        try FileManager.default.createDirectory(atPath: partDir, withIntermediateDirectories: true)
        zip(export, to: partDir + "/Export-0a1b2c3d-1111-2222-3333-444455556666-Part-1.zip", keepParent: false)
        let outer = tmp + "/Export-0a1b2c3d-1111-2222-3333-444455556666.zip"
        zip(partDir, to: outer, keepParent: false)
        let report = try NoteImporter(store: store).importItem(at: outer)
        try assertNotionImport(report, rootTitle: "从 Notion 导入")
    }

    // MARK: 别的 Markdown

    func testImportMarkdownFolderWithWikiLinks() throws {
        let vault = tmp + "/Sample Vault"
        write(vault + "/.obsidian/app.json", "{}")
        write(vault + "/Home.md", """
        ---
        title: Start Here
        tags: [demo]
        ---
        # Start Here

        See [[Plan]], [[Projects/Plan|the plan]] and [[Missing note]].

        ![[photo.png]]

        Inline ![[photo.png|200]] and [a file](attachments/report.pdf) and `[[Plan]]` in code.

        ~~~python
        print("[[Plan]]")
        ~~~
        """)
        write(vault + "/Projects/Plan.md", "# Project Plan\n\n- [ ] first step\n- [x] done step\n")
        writeData(vault + "/attachments/photo.png", png)
        write(vault + "/attachments/report.pdf", "%PDF-1.4 sample")
        let report = try NoteImporter(store: store).importItem(at: vault)
        let lib = library()
        let root = try XCTUnwrap(report.rootID.flatMap { lib[$0] })
        XCTAssertEqual(root.meta.title, "Sample Vault")
        let home = try XCTUnwrap(child(lib, of: root.id, titled: "Start Here"))
        let projects = try XCTUnwrap(child(lib, of: root.id, titled: "Projects"))
        let plan = try XCTUnwrap(child(lib, of: projects.id, titled: "Project Plan"))
        XCTAssertNil(child(lib, of: root.id, titled: "attachments"))  // 只放着附件的文件夹不建页面
        XCTAssertEqual(projects.blocks.map(\.kind), [.page])
        XCTAssertEqual(projects.blocks.first?.text, plan.id)
        XCTAssertEqual(home.blocks.map(\.kind), [.paragraph, .image, .paragraph, .code])
        XCTAssertEqual(home.blocks[0].text, "See [Plan](notes://\(plan.id)), [the plan](notes://\(plan.id)) and [[Missing note]].")
        XCTAssertEqual(home.blocks[1].text, "assets/\(home.id)/photo.png")
        XCTAssertEqual(home.blocks[2].text,
                       "Inline [photo.png](assets/\(home.id)/photo.png) and [a file](assets/\(home.id)/report.pdf) and `[[Plan]]` in code.")
        XCTAssertEqual(home.blocks[3].extra, "python")  // ~~~ 的代码块也认
        XCTAssertEqual(home.blocks[3].text, "print(\"[[Plan]]\")")
        XCTAssertEqual(plan.blocks.map(\.kind), [.todo, .todo])
        XCTAssertEqual(plan.blocks.map(\.checked), [false, true])
        XCTAssertEqual(report.attachments, 2)  // 同一页里同一张图只复制一次
        XCTAssertEqual(report.pages, 4)
    }

    func testImportSingleMarkdownFileUnderParent() throws {
        let parent = try store.create(title: "收件箱")
        let dir = tmp + "/single"
        write(dir + "/Daily Log.md", "# Log Title\n\nSome text with ![pic](images/pic%201.png) inline.\n\n![pic](images/pic%201.png)\n\n[Next](next.md)\n")
        writeData(dir + "/images/pic 1.png", png)
        let report = try NoteImporter(store: store).importItem(at: dir + "/Daily Log.md", parent: parent.id)
        let page = try XCTUnwrap(report.rootID.flatMap { store.load($0) })
        XCTAssertEqual(page.meta.title, "Log Title")
        XCTAssertEqual(page.meta.parent, parent.id)
        XCTAssertEqual(page.blocks.map(\.kind), [.paragraph, .image, .paragraph])
        XCTAssertEqual(page.blocks[0].text, "Some text with [pic](assets/\(page.id)/pic%201.png) inline.")
        XCTAssertEqual(page.blocks[1].text, "assets/\(page.id)/pic 1.png")
        XCTAssertEqual(page.blocks[1].extra, "pic")
        // 没导入的 next.md：还是一句带链接的话，不变成指向不存在页面的入口
        XCTAssertEqual(page.blocks[2].text, "[Next](next.md)")
        XCTAssertEqual(report.attachments, 1)
        XCTAssertEqual(report.pages, 1)
        // 不碰已有的页面；再导一次是新的 id
        let again = try NoteImporter(store: store).importItem(at: dir + "/Daily Log.md")
        XCTAssertNotEqual(again.rootID, report.rootID)
        XCTAssertEqual(store.loadAll().count, 3)
        XCTAssertEqual(store.load(parent.id)?.meta.title, "收件箱")
        XCTAssertNil(store.load(again.rootID!)?.meta.parent)
    }

    func testImportSingleCSV() throws {
        let file = tmp + "/货架.csv"
        write(file, "编号,名称,价格,上架,类别,标签,网址,日期\n"
              + "007,苹果,3.5,是,水果,\"红, 甜\",https://example.com/1,2026-12-01\n"
              + "008,香蕉,2,否,水果,\"甜, 软\",https://example.com/2,2026/12/02\n"
              + "009,白菜,1.2,是,蔬菜,\"绿, 软\",https://example.com/3,2026年12月3日\n")
        let report = try NoteImporter(store: store).importItem(at: file)
        let lib = library()
        let db = try XCTUnwrap(report.rootID.flatMap { lib[$0] })
        XCTAssertTrue(db.isDatabase)
        XCTAssertEqual(db.meta.title, "货架")
        let schema = try XCTUnwrap(db.meta.schema)
        XCTAssertEqual(schema.map(\.name), ["名称", "编号", "价格", "上架", "类别", "标签", "网址", "日期"])
        XCTAssertEqual(schema.map(\.type), [.title, .text, .number, .checkbox, .select, .multiSelect, .url, .date])
        XCTAssertEqual(schema[4].options.map(\.name), ["水果", "蔬菜"])
        XCTAssertEqual(schema[5].options.map(\.name), ["红", "甜", "软", "绿"])
        XCTAssertEqual(Set(schema[5].options.map(\.color)).count, 4)
        let rows = lib.rows(of: db.id)
        XCTAssertEqual(rows.map(\.meta.title), ["苹果", "香蕉", "白菜"])
        XCTAssertEqual(rows.map { $0.meta.props?[schema[1].id] }, [.text("007"), .text("008"), .text("009")])
        XCTAssertEqual(rows.map { $0.meta.props?[schema[2].id] }, [.number(3.5), .number(2), .number(1.2)])
        XCTAssertEqual(rows.map { $0.meta.props?[schema[7].id] }, [.text("2026-12-01"), .text("2026-12-02"), .text("2026-12-03")])
        XCTAssertEqual(report.databases, 1)
        XCTAssertEqual(report.rows, 3)
        XCTAssertEqual(report.pages, 0)
        XCTAssertEqual(report.summary, "导入了 1 个数据库（3 行）")
    }

    func testUntrustedInputIsContained() throws {
        let dir = tmp + "/Odd Export"
        write(dir + "/Big.md", "# Big\n\n" + String(repeating: "x", count: 2_000))
        write(dir + "/Small.md", "# Small\n\n![a](/tmp/dfy-sample-outside.png)\n\n![b](sub/../../outside.png)\n\n![c](linked.png)\n")
        writeData(tmp + "/outside.png", png)
        // 指向外面的符号链接：文件、文件夹都不跟
        try FileManager.default.createSymbolicLink(atPath: dir + "/linked.png", withDestinationPath: tmp + "/outside.png")
        try FileManager.default.createSymbolicLink(atPath: dir + "/Linked folder", withDestinationPath: tmp)
        var importer = NoteImporter(store: store)
        importer.maxTextBytes = 1_000
        let report = try importer.importItem(at: dir)
        let page = try XCTUnwrap(report.rootID.flatMap { store.load($0) })
        // 太大的跳过了，只剩一个页面：不再包一层
        XCTAssertEqual(page.meta.title, "Small")
        XCTAssertEqual(store.loadAll().count, 1)
        // 图片都没有复制，原样留着
        XCTAssertEqual(page.blocks.map(\.text), ["/tmp/dfy-sample-outside.png", "sub/../../outside.png", "linked.png"])
        XCTAssertFalse(Paths.exists(store.assetsDirectory))
        XCTAssertEqual(report.attachments, 0)
        let skipped = Set(report.skipped.map(\.path))
        // 绝对路径只报文件名（报告里不写本机的完整路径）
        XCTAssertTrue(skipped.isSuperset(of: ["Big.md", "Linked folder", "linked.png", "dfy-sample-outside.png", "sub/../../outside.png"]),
                      "\(skipped)")

        // 不认识的文件、没有笔记的文件夹、导入到数据库里：报错，什么都不建
        write(tmp + "/notes.txt", "x")
        XCTAssertThrowsError(try importer.importItem(at: tmp + "/notes.txt"))
        try FileManager.default.createDirectory(atPath: tmp + "/empty/images", withIntermediateDirectories: true)
        writeData(tmp + "/empty/images/a.png", png)
        XCTAssertThrowsError(try importer.importItem(at: tmp + "/empty"))
        let db = try store.create(title: "表", kind: .database, schema: NoteDatabase.newSchema())
        XCTAssertThrowsError(try importer.importItem(at: dir, parent: db.id))
        XCTAssertThrowsError(try importer.importItem(at: dir, parent: "nope"))
        XCTAssertEqual(store.loadAll().count, 2)
    }

    func testImportHelpers() {
        XCTAssertEqual(NoteImportRun.splitNotionName("Team Home 0123456789abcdef0123456789abcdef").title, "Team Home")
        XCTAssertEqual(NoteImportRun.splitNotionName("Team Home 0123456789abcdef0123456789abcdef").hex, "0123456789abcdef0123456789abcdef")
        XCTAssertNil(NoteImportRun.splitNotionName("Plain name").hex)
        XCTAssertEqual(NoteImportRun.wrapperTitle("Export-0a1b2c3d-1111-2222-3333-444455556666"), "从 Notion 导入")
        XCTAssertEqual(NoteImportRun.wrapperTitle("My Notes"), "My Notes")
        XCTAssertEqual(NoteImportRun.notionHexInURL("https://www.notion.so/team/Plan-0123456789abcdef0123456789abcdef?pvs=4"),
                       "0123456789abcdef0123456789abcdef")
        XCTAssertNil(NoteImportRun.notionHexInURL("https://example.com/0123456789abcdef0123456789abcdef"))
        XCTAssertEqual(NoteImportRun.fileExtension("v1.2 notes"), "")
        XCTAssertEqual(NoteImportRun.fileExtension("a/b.PNG"), "png")
        // 找链接：括号配对、代码里的、反斜杠转义的、图片的标题、双链
        let scanned = NoteLinkScanner.rewrite(#"a [x](Plan%20(draft)%20abc.md) `[y](z.md)` \[no](n.md) ![i](p.png "t") [[w|alias]] ![[e.png]]"#) {
            "<\($0.kind):\($0.target)>"
        }
        XCTAssertEqual(scanned, #"a <link:Plan%20(draft)%20abc.md> `[y](z.md)` \[no](n.md) <image:p.png> <wiki:w> <embed:e.png>"#)
        XCTAssertEqual(NoteLinkScanner.whole("[a](<b c.md>)"), NoteLinkScanner.Item(kind: .link, label: "a", target: "b c.md"))
        XCTAssertNil(NoteLinkScanner.whole("[a](b.md) more"))
        // 数据库的行：标题下面的 “字段: 值”
        let row = NoteImportRun.parsePage("# Row\n\nStatus: Done\nOther: x\nNot a property\n\nBody", fallbackTitle: "f", rowNames: ["Status", "Other"])
        XCTAssertEqual(row.title, "Row")
        XCTAssertTrue(row.titleFromHeading)
        XCTAssertEqual(row.propLines.map(\.key), ["Status", "Other"])
        XCTAssertEqual(row.propLines.map(\.value), ["Done", "x"])
        XCTAssertEqual(row.body.trimmingCharacters(in: .whitespacesAndNewlines), "Not a property\n\nBody")
        // 我们自己的文件（JSON 元数据）：只用标题和图标，不用原来的 id
        let raw = NoteMarkdown.render(NotePage(meta: NoteMeta(id: "oldid123", title: "原来的", icon: "📗", parent: "someparent"),
                                               blocks: [NoteBlock(text: "正文")]))
        let own = NoteImportRun.parsePage(raw, fallbackTitle: "x", rowNames: nil)
        XCTAssertEqual(own.title, "原来的")
        XCTAssertEqual(own.icon, "📗")
        XCTAssertEqual(own.body.trimmingCharacters(in: .whitespacesAndNewlines), "正文")
        XCTAssertEqual(NoteImportRun.dropTrailingTable("说明\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n"), "说明\n")
        XCTAssertEqual(NoteImportRun.dropTrailingTable("| 不是表格 |\n普通的一行"), "| 不是表格 |\n普通的一行")
    }

    // MARK: 导出

    /// 编一组笔记：一个页面（各种块、一张图、子页面和数据库的入口），一个子页面，一个三行的数据库
    @discardableResult
    func makeNotes() throws -> (root: NotePage, child: NotePage, db: NotePage) {
        var root = try store.create(title: "项目计划", icon: "📘")
        let child = try store.create(title: "会议记录", parent: root.id, blocks: [
            NoteBlock(kind: .paragraph, text: "讨论了 [示例网站](https://example.com) 和 [上级](notes://\(root.id))"),
        ])
        let status = NoteProperty(name: "状态", type: .select, options: [NoteSelectOption(name: "待办", color: .blue),
                                                                       NoteSelectOption(name: "完成", color: .green)])
        let tags = NoteProperty(name: "标签", type: .multiSelect, options: [NoteSelectOption(name: "文档", color: .orange),
                                                                         NoteSelectOption(name: "紧急", color: .red)])
        let hours = NoteProperty(name: "工时", type: .number)
        let due = NoteProperty(name: "截止", type: .date)
        let ok = NoteProperty(name: "确认", type: .checkbox)
        let link = NoteProperty(name: "链接", type: .url)
        let schema = [NoteProperty(id: "title", name: "名称", type: .title), status, tags, hours, due, ok, link]
        let db = try store.create(title: "任务表", parent: root.id, kind: .database, blocks: [NoteBlock(text: "本周的任务")],
                                  schema: schema, views: NoteDatabase.newViews(schema: schema))
        let values: [(title: String, status: Int, tags: [Int], hours: Double, due: String, ok: Bool)] = [
            ("写文档", 0, [0, 1], 3, "2026-12-20", true),
            ("测试", 1, [0], 1.5, "2026-12-21T09:30", false),
            ("发布", 1, [1, 0], 2, "2026-12-22", false),
        ]
        for (i, v) in values.enumerated() {
            let props: [String: NoteValue] = [status.id: .text(status.options[v.status].id), tags.id: .list(v.tags.map { tags.options[$0].id }),
                                              hours.id: .number(v.hours), due.id: .text(v.due), ok.id: .bool(v.ok),
                                              link.id: .text("https://example.com/\(i)")]
            try store.create(title: v.title, parent: db.id, blocks: i == 0 ? [NoteBlock(text: "先写大纲")] : [], props: props)
        }
        let src = tmp + "/图 1.png"
        writeData(src, png)
        let asset = try store.importAsset(from: src, for: root.id)
        root.blocks = [
            NoteBlock(kind: .heading1, text: "目标"),
            NoteBlock(kind: .paragraph, text: "**重要**：按时完成 `v2`，<不要> & \"引号\""),
            NoteBlock(kind: .bullet, text: "第一项"),
            NoteBlock(kind: .bullet, text: "子项", indent: 1),
            NoteBlock(kind: .numbered, text: "步骤一"),
            NoteBlock(kind: .numbered, text: "步骤二"),
            NoteBlock(kind: .todo, text: "已完成的事", checked: true),
            NoteBlock(kind: .todo, text: "没做完的事"),
            NoteBlock(kind: .quote, text: "引用一句"),
            NoteBlock(kind: .callout, text: "记得备份", extra: "⚠️"),
            NoteBlock(kind: .code, text: "let a = 1 < 2", extra: "swift"),
            NoteBlock(kind: .toggle, text: "点开看"),
            NoteBlock(kind: .paragraph, text: "藏起来的", indent: 1),
            NoteBlock(kind: .divider),
            NoteBlock(kind: .image, text: asset, extra: "示意图"),
            NoteBlock(kind: .page, text: child.id),
            NoteBlock(kind: .page, text: db.id),
            NoteBlock(kind: .paragraph, text: "看 [会议记录](notes://\(child.id))"),
        ]
        try store.save(root)
        return (root, child, db)
    }

    func testExportMarkdownFolder() throws {
        let (root, _, _) = try makeNotes()
        let out = tmp + "/export"
        let top = try NoteExporter.exportMarkdown(pageID: root.id, library: library(), store: store, to: out)
        XCTAssertEqual(Paths.name(top), "项目计划.md")
        let base = Paths.parent(top)
        let text = try String(contentsOfFile: top, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("# 项目计划\n\n# 目标\n"))
        XCTAssertFalse(text.contains("\"id\""))  // 不带元数据
        XCTAssertTrue(text.contains("\n[会议记录](项目计划/会议记录.md)\n"))
        XCTAssertTrue(text.contains("\n[任务表](项目计划/任务表.md)\n"))
        XCTAssertTrue(text.contains("![示意图](项目计划/图%201.png)"))
        XCTAssertTrue(text.contains("看 [会议记录](项目计划/会议记录.md)"))
        XCTAssertTrue(Paths.exists(base + "/项目计划/图 1.png"))
        // 子页面里指向上级的链接：相对路径
        let childText = try String(contentsOfFile: base + "/项目计划/会议记录.md", encoding: .utf8)
        XCTAssertEqual(childText, "# 会议记录\n\n讨论了 [示例网站](https://example.com) 和 [上级](../项目计划.md)\n")
        // 数据库：说明 + 表格、CSV（带 BOM）、每一行一个文件
        let dbText = try String(contentsOfFile: base + "/项目计划/任务表.md", encoding: .utf8)
        XCTAssertTrue(dbText.hasPrefix("# 任务表\n\n本周的任务\n\n| 名称 | 状态 | 标签 | 工时 | 截止 | 确认 | 链接 |\n| --- | --- |"))
        XCTAssertTrue(dbText.contains("| [写文档](任务表/写文档.md) | 待办 | 文档, 紧急 | 3 | 2026-12-20 | 是 | https://example.com/0 |"))
        let csvData = try Data(contentsOf: URL(fileURLWithPath: base + "/项目计划/任务表.csv"))
        XCTAssertEqual(Array(csvData.prefix(3)), [0xEF, 0xBB, 0xBF])
        let csv = NoteCSV.parse(try XCTUnwrap(NoteCSV.text(from: csvData)))
        XCTAssertEqual(csv.first, ["名称", "状态", "标签", "工时", "截止", "确认", "链接"])
        XCTAssertEqual(csv.dropFirst().map { $0[0] }, ["写文档", "测试", "发布"])
        XCTAssertEqual(csv[2][4], "2026-12-21 09:30")
        let rowText = try String(contentsOfFile: base + "/项目计划/任务表/写文档.md", encoding: .utf8)
        XCTAssertTrue(rowText.hasPrefix("# 写文档\n\n状态: 待办\n标签: 文档, 紧急\n"))
        XCTAssertTrue(rowText.hasSuffix("\n\n先写大纲\n"))
        XCTAssertTrue(Paths.exists(base + "/项目计划/任务表/发布.md"))
        // 再导出到同一个文件夹：不覆盖，加编号
        let second = try NoteExporter.exportMarkdown(pageID: root.id, library: library(), store: store, to: out)
        XCTAssertEqual(Paths.name(second), "项目计划 2.md")
        XCTAssertTrue(Paths.exists(base + "/项目计划 2/图 1.png"))
        // 不能导出到笔记文件夹里
        XCTAssertThrowsError(try NoteExporter.exportMarkdown(pageID: root.id, library: library(), store: store, to: store.directory + "/x"))
        XCTAssertThrowsError(try NoteExporter.exportMarkdown(pageID: "nope", library: library(), store: store, to: out))
    }

    func testExportThenImportRoundTrip() throws {
        let (root, _, db) = try makeNotes()
        let out = tmp + "/roundtrip"
        try NoteExporter.exportMarkdown(pageID: root.id, library: library(), store: store, to: out)
        let other = NoteStore(directory: tmp + "/store2")
        let report = try NoteImporter(store: other).importItem(at: out)
        let before = library(), after = library(other)
        let root2 = try XCTUnwrap(report.rootID.flatMap { after[$0] })
        XCTAssertEqual(root2.meta.title, "项目计划")  // 导出的文件夹里只有一个顶层页面：不再包一层
        XCTAssertEqual(after.pages.values.map(\.meta.title).sorted(), before.pages.values.map(\.meta.title).sorted())
        XCTAssertEqual(report.attachments, 1)
        // 正文的块一样（子页面入口按标题比，图片按文件名比，notes:// 链接不比 id）
        func blocks(_ page: NotePage?, _ lib: NoteLibrary) -> [String] {
            (page?.blocks ?? []).map { b in
                var text = b.text
                if b.kind == .page { text = lib[b.text]?.meta.title ?? "?" }
                if b.kind == .image { text = Paths.name(b.text) }
                text = text.replacingOccurrences(of: #"notes://[A-Za-z0-9]+"#, with: "notes://", options: .regularExpression)
                return "\(b.kind.rawValue)|\(b.indent)|\(b.checked)|\(b.collapsed)|\(b.extra)|\(text)"
            }
        }
        XCTAssertEqual(blocks(root2, after), blocks(before[root.id], before))
        let child2 = try XCTUnwrap(child(after, of: root2.id, titled: "会议记录"))
        XCTAssertEqual(blocks(child2, after), blocks(child(before, of: root.id, titled: "会议记录"), before))
        XCTAssertTrue(child2.blocks[0].text.contains("(notes://\(root2.id))"))
        // 数据库：字段的名字和类型、说明、每一行的值和正文
        let db2 = try XCTUnwrap(child(after, of: root2.id, titled: "任务表"))
        XCTAssertTrue(db2.isDatabase)
        let schema1 = try XCTUnwrap(before[db.id]?.meta.schema), schema2 = try XCTUnwrap(db2.meta.schema)
        XCTAssertEqual(schema2.map(\.name), schema1.map(\.name))
        XCTAssertEqual(schema2.map(\.type), schema1.map(\.type))
        XCTAssertEqual(blocks(db2, after), blocks(before[db.id], before))
        func values(_ rows: [NotePage], _ schema: [NoteProperty]) -> [[String]] {
            rows.map { row in schema.map { p in NoteDatabase.stored(row, p).flatMap { NoteDatabase.display($0, p) } ?? "" } }
        }
        XCTAssertEqual(values(after.rows(of: db2.id), schema2), values(before.rows(of: db.id), schema1))
        XCTAssertEqual(after.rows(of: db2.id).map { $0.blocks.map(\.text) }, [["先写大纲"], [], []])
    }

    func testExportAllPutsEveryTopLevelPageInOneFolder() throws {
        try makeNotes()
        try store.create(title: "项目计划")  // 和第一个重名
        try store.create(title: "a/b: c")
        let files = try NoteExporter.exportAll(library: library(), store: store, to: tmp + "/all")
        XCTAssertEqual(files.map { Paths.name($0) }, ["项目计划.md", "项目计划 2.md", "a-b- c.md"])
        XCTAssertTrue(files.allSatisfy { Paths.exists($0) })
    }

    func testHTMLEscapesAndRendersBlocks() throws {
        let (root, _, db) = try makeNotes()
        var page = try XCTUnwrap(store.load(root.id))
        page.blocks.append(NoteBlock(text: "<script>alert(1)</script> [坏链接](javascript:alert(1)) [好链接](https://example.com/?a=1&b=2)"))
        page.blocks.append(NoteBlock(kind: .image, text: "/tmp/dfy-sample-outside.png"))
        try store.save(page)
        let lib = library()
        let html = NoteExporter.html(for: root.id, library: lib, store: store)
        XCTAssertTrue(html.hasPrefix("<!DOCTYPE html>"))
        XCTAssertTrue(html.contains("<title>项目计划</title>"))
        XCTAssertTrue(html.contains("<h1>📘 项目计划</h1>"))
        XCTAssertTrue(html.contains("<p><strong>重要</strong>：按时完成 <code>v2</code>，&lt;不要&gt; &amp; &quot;引号&quot;</p>"))
        XCTAssertTrue(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("javascript:"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com/?a=1&amp;b=2\">好链接</a>"))
        XCTAssertTrue(html.contains("<ul>\n<li>第一项\n<ul>\n<li>子项</li>\n</ul>\n</li>\n</ul>"))
        XCTAssertTrue(html.contains("<ol>\n<li>步骤一</li>\n<li>步骤二</li>\n</ol>"))
        XCTAssertTrue(html.contains("<li class=\"done\"><span class=\"box\">☑</span> <span class=\"text\">已完成的事</span></li>"))
        XCTAssertTrue(html.contains("<li><span class=\"box\">☐</span> 没做完的事</li>"))
        XCTAssertTrue(html.contains("<p class=\"toggle-title\">▸ 点开看</p><div class=\"toggle-body\">\n<p>藏起来的</p>"))
        XCTAssertTrue(html.contains("<span class=\"callout-icon\">⚠️</span>"))
        XCTAssertTrue(html.contains("<pre data-lang=\"swift\"><code>let a = 1 &lt; 2</code></pre>"))
        XCTAssertTrue(html.contains("<img src=\"file://"))
        XCTAssertTrue(html.contains("<figcaption>示意图</figcaption>"))
        XCTAssertTrue(html.contains("<a href=\"notes://\(db.id)\">任务表</a>"))
        // 笔记附件文件夹外面的图片不引用
        XCTAssertFalse(html.contains("dfy-sample-outside.png\""))
        // 数据库：表格
        let dbHTML = NoteExporter.html(for: db.id, library: lib, store: store)
        XCTAssertTrue(dbHTML.contains("<th>名称</th><th>状态</th>"))
        XCTAssertTrue(dbHTML.contains("<td>写文档</td><td><span class=\"tag blue\">待办</span></td>"))
        XCTAssertTrue(dbHTML.contains("<td>☑</td>"))
        XCTAssertTrue(dbHTML.contains("<a href=\"https://example.com/0\">https://example.com/0</a>"))
        // 数据库的行：标题下面列出字段
        let rowHTML = NoteExporter.html(for: lib.rows(of: db.id)[0].id, library: lib, store: store)
        XCTAssertTrue(rowHTML.contains("<table class=\"props\"><tr><th>状态</th>"))
    }

    /// PDF 里的文字（复制、搜索用的那一层）。PDF 放在和笔记文件夹不相干的文件夹里
    @MainActor
    func pdfText(_ html: String, name: String) throws -> (pdf: PDFDocument, text: String) {
        try FileManager.default.createDirectory(atPath: tmp + "/pdf", withIntermediateDirectories: true)
        let path = tmp + "/pdf/\(name).pdf"
        try NoteExporter.writePDF(html: html, to: path)
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: path)))
        return (pdf, pdf.string ?? "")
    }

    /// 部首区（⺀–⿟）的字：苹方排出来的 PDF 会把 “一 目 长” 记成这些
    func radicals(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { (0x2E80...0x2FDF).contains($0.value) }))
    }

    func testRemoteImagesBecomeLinksForPDF() {
        let html = #"<figure><img src="https://example.com/a.png?x=1&amp;y=2" alt="图"><figcaption>图</figcaption></figure>"#
            + #"<figure><img src="file:///tmp/dfy-sample/b.png" alt=""></figure><IMG alt="x" SRC="http://example.com/c.png">"#
        XCTAssertEqual(NoteExporter.remoteImagesAsLinks(html),
                       #"<figure><a href="https://example.com/a.png?x=1&amp;y=2">（网上的图片：https://example.com/a.png?x=1&amp;y=2）</a>"#
                       + #"<figcaption>图</figcaption></figure><figure><img src="file:///tmp/dfy-sample/b.png" alt=""></figure>"#
                       + #"<a href="http://example.com/c.png">（网上的图片：http://example.com/c.png）</a>"#)
        XCTAssertEqual(NoteHTML.unescape(NoteHTML.escape(#"a<b>&"c'"#)), #"a<b>&"c'"#)
    }

    @MainActor
    func testWritePDFShowsImagesShrunkToPageWidth() throws {
        let (root, _, _) = try makeNotes()
        // 一张比一页宽的橙色图
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1600, pixelsHigh: 800, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.orange.setFill()
        NSRect(x: 0, y: 0, width: 1600, height: 800).fill()
        NSGraphicsContext.restoreGraphicsState()
        writeData(tmp + "/宽 图.png", try XCTUnwrap(rep.representation(using: .png, properties: [:])))
        let asset = try store.importAsset(from: tmp + "/宽 图.png", for: root.id)
        var page = try XCTUnwrap(store.load(root.id))
        page.blocks = [NoteBlock(kind: .image, text: asset, extra: "宽图")]
        try store.save(page)
        let html = NoteExporter.html(for: root.id, library: library(), store: store)
        // 本机图片换成占位的记号再交给 HTML 转换器（转换器不读本机文件），记下的是附件文件夹里的那个文件
        let assets = try XCTUnwrap(Paths.realpath(store.directory + "/assets/" + root.id))
        let (marked, images) = NoteExporter.localImagesAsMarkers(html)
        XCTAssertEqual(images.count, 1)
        let file = try XCTUnwrap(images.first?.file)
        XCTAssertEqual((file as NSString).deletingLastPathComponent, assets)
        XCTAssertFalse(marked.contains("file://"))
        XCTAssertTrue(marked.contains(images[0].marker))
        XCTAssertEqual(NoteExporter.localImagesAsMarkers("<p>没有图</p>").images.count, 0)

        // 排版前：记号换成了图，缩到版心宽（A4 595 - 2 × 56）
        let (text, width) = try XCTUnwrap(NoteExporter.printableText(html: html, width: 483.28, baseURL: URL(fileURLWithPath: tmp)))
        XCTAssertFalse(text.string.contains("dfyimg"))
        var cells: [NSTextAttachmentCell] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? NSTextAttachmentCell { cells.append(cell) }
        }
        XCTAssertEqual(cells.count, 1)
        XCTAssertEqual(cells.first?.image?.size.width ?? 0, width, accuracy: 1)
        XCTAssertEqual(cells.first?.image?.size.height ?? 0, width / 2, accuracy: 1)
        // 文件读不出来的：写成 “（图片：文件名）”
        let missing = URL(fileURLWithPath: tmp + "/不在了.png").absoluteString
        let gone = NoteExporter.printableText(html: "<figure><img src=\"\(missing)\" alt=\"\"></figure>", width: 483.28,
                                               baseURL: URL(fileURLWithPath: tmp))
        XCTAssertEqual(gone?.text.string.trimmingCharacters(in: .whitespacesAndNewlines), "（图片：不在了.png）")

        let (pdf, _) = try pdfText(html, name: "image")
        XCTAssertEqual(pdf.pageCount, 1)
        // 画出来看：有橙色（图读进来了，不是问号），宽度是一页的版心（595 - 2 × 56）
        let thumb = try XCTUnwrap(pdf.page(at: 0)).thumbnail(of: NSSize(width: 595, height: 842), for: .mediaBox)
        let bitmap = try XCTUnwrap(thumb.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) })
        var minX = Int.max, maxX = Int.min
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 4) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      c.redComponent > 0.85, c.greenComponent > 0.3, c.greenComponent < 0.7, c.blueComponent < 0.25 else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
            }
        }
        guard minX < maxX else { return XCTFail("PDF 里没有图") }
        let share = Double(maxX - minX) / Double(bitmap.pixelsWide)
        XCTAssertEqual(share, 483.0 / 595.0, accuracy: 0.03)
    }

    @MainActor
    func testWritePDFDatabaseTable() throws {
        let (_, _, db) = try makeNotes()
        let (pdf, text) = try pdfText(NoteExporter.html(for: db.id, library: library(), store: store), name: "db")
        XCTAssertEqual(pdf.pageCount, 1)
        XCTAssertEqual(radicals(text), "")
        // 列宽按内容分：短的中文和日期、网址都不折行
        for cell in ["写文档", "名称", "状态", "确认", "2026-12-21 09:30", "https://example.com/0"] {
            XCTAssertTrue(text.contains(cell), "\(cell) 折行了：\(text)")
        }
    }

    @MainActor
    func testWritePDF() throws {
        let (root, _, _) = try makeNotes()
        var page = try XCTUnwrap(store.load(root.id))
        page.blocks += (1...120).map { NoteBlock(text: "第 \($0) 段：一段足够长、需要换行的正文，用来把内容撑到好几页。") }
        page.blocks.append(NoteBlock(kind: .image, text: "https://example.com/r.png"))
        try store.save(page)
        let html = NoteExporter.html(for: root.id, library: library(), store: store)
        let (pdf, text) = try pdfText(html, name: "page")
        let path = tmp + "/pdf/page.pdf"
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        XCTAssertEqual(String(decoding: data.prefix(4), as: UTF8.self), "%PDF")
        XCTAssertGreaterThan(pdf.pageCount, 1)  // 分页了
        let size = try XCTUnwrap(pdf.page(at: 0)?.bounds(for: .mediaBox).size)
        XCTAssertEqual(size.width, 595, accuracy: 2)  // A4
        XCTAssertEqual(size.height, 842, accuracy: 2)
        // 文字层是原来的字（不是 “⼀ ⾜ ⻓” 这样的部首），复制、搜索对得上
        XCTAssertEqual(radicals(text), "")
        XCTAssertTrue(text.contains("项目计划"))
        XCTAssertTrue(text.contains("第 120 段：一段足够长、需要换行的正文"), String(text.prefix(300)))
        XCTAssertTrue(text.contains("（网上的图片：https://example.com/r.png）"))  // 网上的图片写成链接
        // 同名文件已经有了就换掉
        try NoteExporter.writePDF(html: html, to: path)
        XCTAssertGreaterThan(try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: path))).pageCount, 1)
    }

    /// PDF 用的写法：每块一个段落，方框、圆点、编号直接写成字；勾掉的待办只划掉自己，下面缩进的不跟着划；编号按层数
    func testPrintDocumentForPDF() throws {
        let store = NoteStore(directory: NSTemporaryDirectory() + "dfy-print-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(atPath: store.directory) }
        let page = try store.create(title: "打印", blocks: [
            NoteBlock(kind: .todo, text: "做完的", checked: true),
            NoteBlock(kind: .todo, text: "下面没做完的", indent: 1),
            NoteBlock(kind: .numbered, text: "一"),
            NoteBlock(kind: .numbered, text: "一点一", indent: 1),
            NoteBlock(kind: .numbered, text: "二"),
            NoteBlock(kind: .paragraph, text: "隔开"),
            NoteBlock(kind: .numbered, text: "重新数"),
            NoteBlock(kind: .divider),
            NoteBlock(kind: .callout, text: "提示", extra: "🔥"),
        ])
        // 缩进的图片和子页面入口也按层数缩进（figure 的边距转换器不认）
        try FileManager.default.createDirectory(atPath: store.directory + "/src", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: store.directory + "/src/a.png", contents: Data([0x89, 0x50, 0x4E, 0x47]))
        let asset = try store.importAsset(from: store.directory + "/src/a.png", for: page.id)
        let child = try store.create(title: "下级", parent: page.id)
        var withImage = try XCTUnwrap(store.load(page.id))
        withImage.blocks += [NoteBlock(kind: .image, text: asset, indent: 1, extra: "图注"),
                             NoteBlock(kind: .page, text: child.id, indent: 2)]
        try store.save(withImage)
        let lib = NoteLibrary(pages: store.loadAll())
        let html = NoteHTML(library: lib, store: store).printDocument(for: page.id)
        XCTAssertTrue(html.contains("<p style=\"margin-left:24px\"><img src=\"file://"), html)
        XCTAssertTrue(html.contains("<p style=\"margin-left:24px;margin-top:4px;color:#6e7781;font-size:13px\">图注</p>"))
        XCTAssertTrue(html.contains("<p class=\"subpage\" style=\"margin-left:48px\">📄 <a href=\"notes://\(child.id)\">下级</a></p>"), html)
        XCTAssertFalse(html.contains("<figure"))
        XCTAssertFalse(html.contains("<ul") || html.contains("<ol") || html.contains("<hr"))
        XCTAssertTrue(html.contains("☑&nbsp;&nbsp;<span style=\"color:#8b949e;text-decoration:line-through\">做完的</span>"))
        XCTAssertTrue(html.contains("<p style=\"margin-left:24px\">☐&nbsp;&nbsp;下面没做完的</p>"))
        XCTAssertTrue(html.contains(">1.&nbsp;&nbsp;一<") && html.contains(">1.&nbsp;&nbsp;一点一<") && html.contains(">2.&nbsp;&nbsp;二<"))
        XCTAssertTrue(html.contains(">1.&nbsp;&nbsp;重新数<"))
        XCTAssertTrue(html.contains("border-top:1px solid") && html.contains("🔥&nbsp;&nbsp;提示"))
        // 网页导出：勾掉的待办只划掉自己那一行的字
        let web = NoteExporter.html(for: page.id, library: lib, store: store)
        XCTAssertTrue(web.contains("li.done > .text { text-decoration: line-through; }"))
        XCTAssertFalse(web.contains("li.done { color: #8b949e; text-decoration: line-through; }"))
    }
}
