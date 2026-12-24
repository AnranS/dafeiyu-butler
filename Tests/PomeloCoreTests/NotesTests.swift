import Foundation
import XCTest
@testable import PomeloCore

/// 笔记：Markdown 读写、行内样式、存储、数据库的筛选排序。内容都是编的
final class NotesTests: XCTestCase {
    var dir = ""

    override func setUp() {
        dir = NSTemporaryDirectory() + "dfy-notes-tests-" + UUID().uuidString
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: dir)
    }

    // MARK: Markdown

    func block(_ kind: NoteBlockKind, _ text: String = "", indent: Int = 0, checked: Bool = false, extra: String = "",
               collapsed: Bool = false) -> NoteBlock {
        NoteBlock(kind: kind, text: text, indent: indent, checked: checked, extra: extra, collapsed: collapsed)
    }

    func assertRoundTrip(_ blocks: [NoteBlock], file: StaticString = #filePath, line: UInt = #line) {
        let md = NoteMarkdown.markdown(from: blocks, title: { "T-" + $0 })
        let back = NoteMarkdown.blocks(from: md)
        XCTAssertEqual(back.count, blocks.count, "\n" + md, file: file, line: line)
        for (a, b) in zip(blocks, back) where !a.sameContent(as: b) {
            XCTFail("\(a) ≠ \(b)\n\(md)", file: file, line: line)
        }
    }

    func testEveryBlockKindRoundTrips() {
        assertRoundTrip([
            block(.heading1, "大标题"),
            block(.heading2, "二级 **粗**"),
            block(.heading3, "三级"),
            block(.paragraph, "一段正文，`代码`、[链接](https://example.com)、~~删掉~~、*斜体*"),
            block(.paragraph, "两行的正文\n第二行"),
            block(.paragraph),
            block(.bullet, "第一项"),
            block(.bullet, "子项", indent: 1),
            block(.bullet, "孙项", indent: 2),
            block(.bullet, "第二项"),
            block(.numbered, "一"),
            block(.numbered, "二"),
            block(.numbered, "二之一", indent: 1),
            block(.todo, "没做完"),
            block(.todo, "做完了", checked: true),
            block(.quote, "引用一行\n引用第二行"),
            block(.callout, "记得备份\n第二行", extra: "⚠️"),
            block(.code, "let a = 1\n\n  print(a)", extra: "swift"),
            block(.divider),
            block(.image, "assets/abc/图 1.png", extra: "截图"),
            block(.page, "child123"),
            block(.toggle, "点开看", collapsed: true),
            block(.paragraph, "藏起来的", indent: 1),
            block(.bullet, "折叠里的列表", indent: 1),
            block(.toggle, "展开着的", collapsed: false),
            block(.paragraph, "看得见", indent: 1),
            block(.paragraph, "折叠块后面"),
        ])
    }

    func testTextThatLooksLikeMarkupIsEscaped() {
        assertRoundTrip([
            block(.paragraph, "# 不是标题"),
            block(.paragraph, "- 不是列表\n1. 也不是"),
            block(.paragraph, "> 不是引用"),
            block(.paragraph, "---"),
            block(.bullet, "列表\n- 续行像列表"),
            block(.paragraph, "\\server\\share 正常的反斜杠"),
        ])
    }

    func testNumberingRestartsAndListsAreTight() {
        let md = NoteMarkdown.markdown(from: [
            block(.numbered, "a"), block(.numbered, "b"), block(.paragraph, "隔开"), block(.numbered, "c"),
            block(.bullet, "x"), block(.todo, "y"),
        ])
        XCTAssertEqual(md, "1. a\n2. b\n\n隔开\n\n1. c\n- x\n- [ ] y")
    }

    func testWholeFileRoundTripsWithMetadata() throws {
        var meta = NoteMeta(id: "page001", title: "读书清单", icon: "📚", parent: "root01", kind: .database,
                            created: Date(timeIntervalSince1970: 1_800_000_000), order: 3)
        meta.schema = NoteDatabase.newSchema()
        meta.views = NoteDatabase.newViews(schema: meta.schema!)
        meta.props = ["p1": .text("o1"), "n": .number(4.5), "c": .bool(true), "m": .list(["a", "b"])]
        let page = NotePage(meta: meta, blocks: [block(.paragraph, "说明")])
        let text = NoteMarkdown.render(page)
        XCTAssertTrue(text.hasPrefix("---\n{"))
        let back = NoteMarkdown.parse(text, fallbackID: "x")
        XCTAssertEqual(back.meta, page.meta)
        XCTAssertTrue(back.sameContent(as: page))
    }

    func testForeignMarkdownGetsTitleFromHeadingOrYAML() {
        let plain = NoteMarkdown.parse("# 会议记录\n\n- 议题一\n", fallbackID: "m1", fallbackTitle: "文件名")
        XCTAssertEqual(plain.meta.title, "会议记录")
        XCTAssertEqual(plain.blocks.map(\.kind), [.bullet])
        let yaml = NoteMarkdown.parse("---\ntitle: \"周报\"\ntags: [a]\n---\n正文", fallbackID: "m2")
        XCTAssertEqual(yaml.meta.title, "周报")
        XCTAssertEqual(yaml.blocks.map(\.text), ["正文"])
        let bare = NoteMarkdown.parse("只有正文", fallbackID: "m3", fallbackTitle: "文件名")
        XCTAssertEqual(bare.meta.title, "文件名")
    }

    func testNotionStyleMarkup() {
        // Notion 导出：四个空格缩进的列表、<aside> 提示框、GitHub 的 > [!TIP]、* 号列表
        let md = """
        * 一级
            * 二级
                * 三级
        <aside>
        💡 别忘了

        第二段
        </aside>

        > [!WARNING]
        > 小心

        1) 括号编号
        """
        let blocks = NoteMarkdown.blocks(from: md)
        XCTAssertEqual(blocks.map(\.kind), [.bullet, .bullet, .bullet, .callout, .callout, .numbered])
        XCTAssertEqual(blocks.map(\.indent), [0, 1, 2, 0, 0, 0])
        XCTAssertEqual(blocks[3].extra, "💡")
        XCTAssertEqual(blocks[3].text, "别忘了\n\n第二段")
        XCTAssertEqual(blocks[4].extra, "⚠️")
        XCTAssertEqual(blocks[4].text, "小心")
        // 没写 open 的折叠块是收起的；摘要在下一行也认
        let toggle = NoteMarkdown.blocks(from: "<details>\n<summary>标题 &lt;b&gt;</summary>\n\n内容\n</details>\n后面")
        XCTAssertEqual(toggle.map(\.kind), [.toggle, .paragraph, .paragraph])
        XCTAssertEqual(toggle[0].text, "标题 <b>")
        XCTAssertTrue(toggle[0].collapsed)
        XCTAssertEqual(toggle.map(\.indent), [0, 1, 0])
    }

    func testFrontMatterSplitting() {
        XCTAssertEqual(NoteMarkdown.splitFrontMatter("---\na: 1\n---\nbody").front, "a: 1")
        XCTAssertEqual(NoteMarkdown.splitFrontMatter("---\na: 1\n---\nbody").body, "body")
        XCTAssertNil(NoteMarkdown.splitFrontMatter("no front\n---\n").front)
        // 正文里的分隔线不算结束
        XCTAssertEqual(NoteMarkdown.splitFrontMatter("---\na: 1\n----x\n---\n").front, "a: 1\n----x")
    }

    // MARK: 行内

    func testInlineSpansAndPlainText() {
        let text = "**粗** *斜* `a*b*c` ~~删~~ [网站](https://example.com)"
        let styles = NoteInline.spans(in: text).map(\.style)
        XCTAssertEqual(styles, [.bold, .italic, .code, .strike, .link])
        XCTAssertEqual(NoteInline.spans(in: text).last?.url, "https://example.com")
        XCTAssertEqual(NoteInline.plain(text), "粗 斜 a*b*c 删 网站")
        XCTAssertEqual(NoteInline.plain("没有记号"), "没有记号")
        // 乘法、单个星号不算斜体
        XCTAssertTrue(NoteInline.spans(in: "2 * 3 = 6").isEmpty)
    }

    func testToggleInlineStyle() {
        let (t1, s1) = NoteInline.toggle(.bold, in: "hello world", selection: NSRange(location: 6, length: 5))
        XCTAssertEqual(t1, "hello **world**")
        XCTAssertEqual(s1, NSRange(location: 8, length: 5))
        let (t2, s2) = NoteInline.toggle(.bold, in: t1, selection: s1)
        XCTAssertEqual(t2, "hello world")
        XCTAssertEqual(s2, NSRange(location: 6, length: 5))
        let (t3, _) = NoteInline.toggle(.code, in: "a `b` c", selection: NSRange(location: 2, length: 3))
        XCTAssertEqual(t3, "a b c")
        let (t4, s4) = NoteInline.toggle(.link, in: "看这里", selection: NSRange(location: 1, length: 2))
        XCTAssertEqual(t4, "看[这里](https://)")
        XCTAssertEqual((t4 as NSString).substring(with: s4), "https://")
    }

    // MARK: 存储

    @MainActor
    func testFailedAutosaveSurvivesSwitchReloadAndRetry() throws {
        let store = NoteStore(directory: dir), saves = NoteAutosave()
        let page = try store.create(title: "A"), other = try store.create(title: "B")
        var library = NoteLibrary(pages: [page, other])
        var editing: NotePage? = page
        editing?.blocks = [block(.paragraph, "draft")]
        let baseline = try XCTUnwrap(NoteStore.modificationDate(store.path(for: page.id)))
        var stamps = [page.id: baseline]
        saves.mark(page.id)
        // 让目录位置是个普通文件，稳定模拟写失败，不依赖当前账户的权限。
        let unavailable = NoteStore(directory: store.path(for: other.id))
        saves.begin(editing: editing, library: &library, mtimes: stamps, store: unavailable) {}
        editing = other
        XCTAssertNotNil(saves.finish(library: &library, editing: &editing, mtimes: &stamps))
        XCTAssertEqual(saves.pending, [page.id])
        for full in [false, true] {
            saves.merge(changed: [other], times: [:], full: full, library: &library, mtimes: &stamps)
            XCTAssertEqual(library[page.id]?.blocks.first?.text, "draft")
            XCTAssertEqual(stamps[page.id], baseline)
        }
        saves.begin(editing: editing, library: &library, mtimes: stamps, store: store) {}
        XCTAssertNil(saves.finish(library: &library, editing: &editing, mtimes: &stamps))
        XCTAssertTrue(saves.pending.isEmpty)
        XCTAssertEqual(store.load(page.id)?.blocks.first?.text, "draft")
        XCTAssertEqual(editing?.id, other.id)
    }

    @MainActor
    func testAutosaveDoesNotBlockEditingOrOverwriteNewerDraft() throws {
        let store = NoteStore(directory: dir), saves = NoteAutosave()
        let page = try store.create(title: "A")
        var library = NoteLibrary(pages: [page]), editing: NotePage? = page
        var stamps: [String: Date] = [:]
        // 同线程持锁时 begin 必须能返回，不能等文件锁。第一批写完前又改了正文并切页。
        try store.withLock {
            editing?.blocks = [block(.paragraph, "first")]
            saves.mark(page.id)
            saves.begin(editing: editing, library: &library, mtimes: stamps, store: store) {}
            XCTAssertFalse(saves.begin(editing: editing, library: &library, mtimes: stamps, store: store) {},
                           "上次保存还没返回时，重试也要排到下一批")
            editing?.blocks = [block(.paragraph, "second")]
            saves.mark(page.id)
            XCTAssertFalse(saves.begin(editing: editing, library: &library, mtimes: stamps, store: store) {})
            editing = nil
        }
        XCTAssertNil(saves.finish(library: &library, editing: &editing, mtimes: &stamps))
        XCTAssertEqual(store.load(page.id)?.blocks.first?.text, "first")
        XCTAssertEqual(library[page.id]?.blocks.first?.text, "second")
        XCTAssertEqual(saves.pending, [page.id])
        saves.begin(editing: editing, library: &library, mtimes: stamps, store: store) {}
        XCTAssertNil(saves.finish(library: &library, editing: &editing, mtimes: &stamps))
        XCTAssertEqual(store.load(page.id)?.blocks.first?.text, "second")
        XCTAssertTrue(store.history(of: page.id).isEmpty)
        try store.trash(page.id)
        XCTAssertNil(store.load(page.id))
        XCTAssertEqual(store.loadTrash().first?.blocks.first?.text, "second")
    }

    @MainActor
    func testAutosaveKeepsBothVersionsWhenHistoryCannotBeWritten() throws {
        let store = NoteStore(directory: dir), saves = NoteAutosave()
        let page = try store.create(title: "external")
        var editing: NotePage? = page, library = NoteLibrary(pages: [page])
        editing?.meta.title = "local"
        // 两个版本发生在同一秒内，仍须识别外部写入。
        let baseline = Date(timeIntervalSince1970: 1_800_000_000.125)
        try FileManager.default.setAttributes([.modificationDate: baseline.addingTimeInterval(0.5)],
                                              ofItemAtPath: store.path(for: page.id))
        var stamps = [page.id: baseline]
        saves.mark(page.id)
        let blocker = URL(fileURLWithPath: store.historyDirectory)
        try Data().write(to: blocker)
        saves.begin(editing: editing, library: &library, mtimes: stamps, store: store) {}
        XCTAssertNotNil(saves.finish(library: &library, editing: &editing, mtimes: &stamps))
        XCTAssertEqual(store.load(page.id)?.meta.title, "external")
        let times = [page.id: try XCTUnwrap(store.files().first?.modified)]
        XCTAssertEqual(times[page.id], baseline.addingTimeInterval(0.5))
        saves.merge(changed: [page], times: times, full: true, library: &library, mtimes: &stamps)
        XCTAssertEqual(library[page.id]?.meta.title, "local")
        XCTAssertEqual(stamps[page.id], baseline)
        try FileManager.default.removeItem(at: blocker)
        saves.begin(editing: nil, library: &library, mtimes: stamps, store: store) {}
        XCTAssertNil(saves.finish(library: &library, editing: &editing, mtimes: &stamps))
        XCTAssertEqual(store.load(page.id)?.meta.title, "local")
        let file = try XCTUnwrap(store.history(of: page.id).first)
        let text = try String(contentsOfFile: file, encoding: .utf8)
        XCTAssertEqual(NoteMarkdown.parse(text, fallbackID: page.id).meta.title, "external")
    }

    func testStoreCreateSaveTrashRestore() throws {
        let store = NoteStore(directory: dir)
        let root = try store.create(title: "工作")
        let child = try store.create(title: "周报", parent: root.id)
        let grandchild = try store.create(title: "草稿", parent: child.id)
        let other = try store.create(title: "生活")
        XCTAssertEqual(other.meta.order, root.meta.order + 1)
        XCTAssertEqual(Set(store.loadAll().map(\.id)), [root.id, child.id, grandchild.id, other.id])

        var edited = child
        edited.blocks = [block(.todo, "交周报")]
        try store.save(edited)
        XCTAssertEqual(store.load(child.id)?.blocks.map(\.text), ["交周报"])
        XCTAssertGreaterThanOrEqual(store.load(child.id)!.meta.updated, child.meta.updated)

        // 删掉“周报”：连“草稿”一起进最近删除
        let moved = try store.trash(child.id)
        XCTAssertEqual(Set(moved), [child.id, grandchild.id])
        XCTAssertEqual(Set(store.loadAll().map(\.id)), [root.id, other.id])
        XCTAssertEqual(Set(store.loadTrash().map(\.id)), [child.id, grandchild.id])

        // 上级也删了再恢复下级：放到顶层
        try store.trash(root.id)
        try store.restore(child.id)
        XCTAssertNil(store.load(child.id)?.meta.parent)
        XCTAssertEqual(store.load(grandchild.id)?.meta.parent, child.id)

        try store.purge(root.id)
        XCTAssertTrue(store.loadTrash().isEmpty)
        XCTAssertNil(store.load("../etc"))   // 不合法的 id 读不了
    }

    func testHistoryAndAssets() throws {
        let store = NoteStore(directory: dir)
        let page = try store.create(title: "带图")
        for i in 0..<23 {
            var p = page
            p.blocks = [block(.paragraph, "版本 \(i)")]
            store.saveHistory(p, now: Date(timeIntervalSince1970: 1_800_000_000 + Double(i)))
        }
        XCTAssertEqual(store.history(of: page.id).count, 20)
        XCTAssertTrue(store.history(of: page.id).first?.hasSuffix(".md") == true)

        let src = dir + "/pic.png"
        FileManager.default.createFile(atPath: src, contents: Data([1, 2, 3]))
        let a = try store.importAsset(from: src, for: page.id)
        let b = try store.importAsset(from: src, for: page.id)
        XCTAssertEqual(a, "assets/\(page.id)/pic.png")
        XCTAssertEqual(b, "assets/\(page.id)/pic 2.png")
        XCTAssertTrue(Paths.exists(store.resolve(b)))
    }

    func testLibraryTreeAndSearch() throws {
        let store = NoteStore(directory: dir)
        let db = try store.create(title: "读书", kind: .database, schema: NoteDatabase.newSchema())
        let row = try store.create(title: "三体", parent: db.id, props: [:])
        let note = try store.create(title: "随笔", blocks: [block(.paragraph, "今天读了一本关于宇宙的书，很好看")])
        let lib = NoteLibrary(pages: store.loadAll())
        XCTAssertEqual(lib.roots.map(\.id).sorted(), [db.id, note.id].sorted())
        XCTAssertTrue(lib.isRow(lib[row.id]!))
        XCTAssertEqual(lib.rows(of: db.id).map(\.id), [row.id])
        XCTAssertEqual(lib.path(to: row.id).map(\.id), [db.id, row.id])
        let hits = lib.search("宇宙")
        XCTAssertEqual(hits.map(\.id), [note.id])
        XCTAssertTrue(hits[0].snippet.contains("宇宙"))
        XCTAssertEqual(lib.search("三体").first?.titleMatch, true)
        XCTAssertTrue(lib.search("  ").isEmpty)
    }

    func testSearchFoldsCaseAndAccentsAndRanksTitlesFirst() throws {
        let store = NoteStore(directory: dir)
        let older = try store.create(title: "咖啡笔记", blocks: [block(.paragraph, "在 CAFÉ 里写代码，顺便记一下 Résumé 的格式")])
        let title = try store.create(title: "Cafe 清单")
        var lib = NoteLibrary(pages: store.loadAll())
        // 不分大小写、不管变音符号；标题里有的排前面；摘要取原文
        XCTAssertEqual(lib.search("cafe").map(\.id), [title.id, older.id])
        XCTAssertTrue(lib.search("cafe")[1].snippet.contains("CAFÉ"))
        XCTAssertEqual(lib.search("RESUME").map(\.id), [older.id])
        XCTAssertEqual(lib.search("cafe", limit: 1).map(\.id), [title.id])
        XCTAssertTrue(lib.search("没有这个词").isEmpty)
        // 改了正文、标题以后搜索跟着变
        var page = lib[older.id]!
        page.blocks = [block(.paragraph, "换成了别的内容")]
        page.meta.title = "茶"
        lib.upsert(page)
        XCTAssertEqual(lib.search("cafe").map(\.id), [title.id])
        XCTAssertEqual(lib.search("别的").map(\.id), [older.id])
        lib.remove(title.id)
        XCTAssertTrue(lib.search("cafe").isEmpty)
        // 数据库的行：字段的值也能搜到
        let db = try store.create(title: "读书", kind: .database, schema: NoteDatabase.newSchema())
        let status = try XCTUnwrap(db.meta.schema?.first { $0.type == .status })
        let row = try store.create(title: "某本书", parent: db.id, props: [status.id: .text(status.options[1].id)])
        lib = NoteLibrary(pages: store.loadAll())
        let hit = lib.search(status.options[1].name)
        XCTAssertEqual(hit.map(\.id), [row.id])
        XCTAssertTrue(hit.first?.snippet.contains(status.name) == true)
    }

    func testCreateWithOrderAndWriteHoldingLock() throws {
        let store = NoteStore(directory: dir)
        let a = try store.create(title: "甲")
        let b = try store.create(title: "乙", order: 0.5)
        XCTAssertEqual(a.meta.order, 1)
        XCTAssertEqual(b.meta.order, 0.5)
        XCTAssertEqual(NoteLibrary(pages: store.loadAll()).roots.map(\.id), [b.id, a.id])
        // 锁里再写：不能再拿一次锁（同一个进程会一直等），用 writeHoldingLock
        try store.withLock {
            var p = store.load(a.id)!
            p.blocks = [block(.paragraph, "锁里写的")]
            try store.writeHoldingLock(p)
        }
        XCTAssertEqual(store.load(a.id)?.blocks.map(\.text), ["锁里写的"])
        XCTAssertThrowsError(try store.writeHoldingLock(NotePage(meta: NoteMeta(id: "../x", title: "坏的"))))
    }

    // MARK: 数据库

    func makeRows() -> (schema: [NoteProperty], rows: [NotePage]) {
        let status = NoteProperty(id: "st", name: "状态", type: .select, options: [
            NoteSelectOption(id: "todo", name: "未开始"), NoteSelectOption(id: "doing", name: "进行中"), NoteSelectOption(id: "done", name: "已完成"),
        ])
        let schema = [NoteProperty(id: "title", name: "名称", type: .title), status,
                      NoteProperty(id: "pts", name: "分数", type: .number), NoteProperty(id: "day", name: "日期", type: .date),
                      NoteProperty(id: "ok", name: "确认", type: .checkbox), NoteProperty(id: "tags", name: "标签", type: .multiSelect,
                                                                                    options: [NoteSelectOption(id: "a", name: "甲")])]
        func row(_ title: String, _ st: String?, _ pts: Double?, _ day: String?, _ ok: Bool, order: Double) -> NotePage {
            var props: [String: NoteValue] = ["ok": .bool(ok)]
            if let st { props["st"] = .text(st) }
            if let pts { props["pts"] = .number(pts) }
            if let day { props["day"] = .text(day) }
            if title == "乙" { props["tags"] = .list(["a"]) }
            return NotePage(meta: NoteMeta(id: "r" + String(Int(order)), title: title, parent: "db", order: order, props: props))
        }
        return (schema, [row("甲", "doing", 3, "2026-12-01", true, order: 1), row("乙", "todo", 10, "2026-11-01", false, order: 2),
                         row("丙", nil, nil, nil, false, order: 3), row("丁", "done", 7, "2026-12-20", true, order: 4)])
    }

    func testQueryFilterSortSearch() {
        let (schema, rows) = makeRows()
        func titles(_ v: NoteView, _ q: String = "") -> [String] { NoteDatabase.query(rows, schema: schema, view: v, search: q, in: .empty()).map(\.meta.title) }
        XCTAssertEqual(titles(NoteView(name: "t", type: .table)), ["甲", "乙", "丙", "丁"])
        // 数字降序：空的在最后
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, sorts: [NoteSort(prop: "pts", ascending: false)])), ["乙", "丁", "甲", "丙"])
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, sorts: [NoteSort(prop: "pts", ascending: true)])), ["甲", "丁", "乙", "丙"])
        // 单选按选项的先后
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, sorts: [NoteSort(prop: "st")])), ["乙", "甲", "丁", "丙"])
        // 筛选
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, filters: [NoteFilter(prop: "ok", op: .checked)])), ["甲", "丁"])
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, filters: [NoteFilter(prop: "pts", op: .greater, value: "5")])), ["乙", "丁"])
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, filters: [NoteFilter(prop: "day", op: .before, value: "2026-12-10")])), ["甲", "乙"])
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, filters: [NoteFilter(prop: "st", op: .isEmpty)])), ["丙"])
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, filters: [NoteFilter(prop: "tags", op: .contains, value: "a")])), ["乙"])
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, filters: [NoteFilter(prop: "title", op: .contains, value: "丁")])), ["丁"])
        // 字段被删掉了的条件不影响
        XCTAssertEqual(titles(NoteView(name: "t", type: .table, filters: [NoteFilter(prop: "gone", op: .isEmpty)])).count, 4)
        // 搜索：标题和各个字段显示出来的值
        XCTAssertEqual(titles(NoteView(name: "t", type: .table), "进行"), ["甲"])
        XCTAssertEqual(titles(NoteView(name: "t", type: .table), "2026-11"), ["乙"])
    }

    func testBoardGroupsAndValues() {
        let (schema, rows) = makeRows()
        let groups = NoteDatabase.groups(rows, schema: schema, view: NoteView(name: "b", type: .board, groupBy: "st"), in: .empty())
        XCTAssertEqual(groups.map(\.id), ["__none", "todo", "doing", "done"])
        XCTAssertEqual(groups.map { $0.rows.map(\.meta.title) }, [["丙"], ["乙"], ["甲"], ["丁"]])

        var row = rows[2]
        let status = schema[1]
        NoteDatabase.setValue(.text("done"), for: status, in: &row)
        XCTAssertEqual(NoteDatabase.display(NoteDatabase.stored(row, status)!, status), "已完成")
        NoteDatabase.setValue(nil, for: status, in: &row)
        XCTAssertNil(row.meta.props?["st"])
        NoteDatabase.setValue(.text("新标题"), for: schema[0], in: &row)
        XCTAssertEqual(row.meta.title, "新标题")
        XCTAssertEqual(NoteDatabase.display(.number(3), schema[2]), "3")
        XCTAssertEqual(NoteDatabase.display(.number(2.5), schema[2]), "2.5")
        XCTAssertEqual(NoteDatabase.display(.text("2026-12-17T15:00"), schema[3]), "2026-12-17 15:00")
        XCTAssertEqual(NoteDatabase.parseDate("2026-12-17").map { NoteDatabase.formatDate($0) }, "2026-12-17")
        XCTAssertEqual(NoteDatabase.parseDate("2026-12-17T08:30").map { NoteDatabase.formatDate($0, withTime: true) }, "2026-12-17T08:30")
        XCTAssertEqual(NoteDatabase.ops(for: .checkbox), [.checked, .unchecked])
        XCTAssertEqual(NoteDatabase.normalized([NoteProperty(name: "x", type: .text)]).first?.type, .title)
    }
}
