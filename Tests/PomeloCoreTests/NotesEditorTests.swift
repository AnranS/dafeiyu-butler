import AppKit
import Foundation
import PDFKit
import XCTest
@testable import PomeloCore

/// 编辑器新加的块和写法：表格、目录、附件、折叠标题、块的颜色、==高亮==、提到页面和反向链接。
/// Markdown 读写、导入、导出（Markdown / HTML / PDF）。内容都是编的，文件都在临时文件夹里
final class NotesEditorTests: XCTestCase {
    var tmp = ""
    var store: NoteStore!

    override func setUpWithError() throws {
        tmp = NSTemporaryDirectory() + "dfy-notes-editor-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        store = NoteStore(directory: tmp + "/store")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
    }

    func write(_ path: String, _ text: String) {
        try! FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    func library() -> NoteLibrary { NoteLibrary(pages: store.loadAll()) }

    func assertRoundTrip(_ blocks: [NoteBlock], file: StaticString = #filePath, line: UInt = #line) {
        let md = NoteMarkdown.markdown(from: blocks, title: { "T-" + $0 })
        let back = NoteMarkdown.blocks(from: md)
        XCTAssertEqual(back.count, blocks.count, "\n" + md, file: file, line: line)
        for (a, b) in zip(blocks, back) where !a.sameContent(as: b) {
            XCTFail("\(a) ≠ \(b)\n\(md)", file: file, line: line)
        }
        // 再写一遍一字不差
        XCTAssertEqual(NoteMarkdown.markdown(from: back, title: { "T-" + $0 }), md, file: file, line: line)
    }

    func table(_ rows: [[String]], header: Bool = true, indent: Int = 0, color: NoteBlockColor? = nil) -> NoteBlock {
        var b = NoteBlock(kind: .table, indent: indent, color: color)
        b.table = NoteTable(rows: rows, header: header)
        return b
    }

    // MARK: Markdown 读写

    func testNewBlocksRoundTrip() {
        assertRoundTrip([
            NoteBlock(kind: .toc),
            NoteBlock(kind: .heading1, text: "可以收起的一级标题", toggleable: true),
            NoteBlock(kind: .paragraph, text: "标题下面的内容", indent: 1),
            NoteBlock(kind: .heading2, text: "收起来的 **二级** <标题>", collapsed: true, toggleable: true),
            NoteBlock(kind: .bullet, text: "藏着的列表", indent: 1),
            NoteBlock(kind: .heading3, text: "普通的三级标题"),
            table([["名字", "说明"], ["a|b", "第一行\n第二行"], ["**粗**", "[页面](notes://p1)"]]),
            table([["没有", "标题行"], ["1", ""]], header: false),
            NoteBlock(kind: .file, text: "assets/k3j2/报价单 (终版).pdf"),
            NoteBlock(kind: .file, text: "assets/k3j2/合同.docx", extra: "签好的合同"),
            NoteBlock(kind: .paragraph, text: "一句 ==高亮== 和 [会议记录](notes://abc123) 提到的页面"),
            NoteBlock(kind: .toggle, text: "折叠块"),
            NoteBlock(kind: .heading2, text: "折叠块里的折叠标题", indent: 1, toggleable: true),
            NoteBlock(kind: .paragraph, text: "更深一层", indent: 2),
            table([["折叠块里的表格"]], indent: 1),
            NoteBlock(kind: .toc, indent: 1),
        ])
    }

    func testColorsRoundTripOnEveryKind() {
        let colors = NoteColor.allCases.flatMap { [NoteBlockColor($0), NoteBlockColor($0, background: true)] }
        var blocks: [NoteBlock] = []
        for (i, kind) in NoteBlockKind.allCases.enumerated() {
            let color = colors[i % colors.count]
            var b = NoteBlock(kind: kind, text: kind.isText ? "带颜色的\(kind.rawValue)" : "", color: color)
            switch kind {
            case .image: b.text = "assets/x/图.png"
            case .page: b.text = "child1"
            case .file: b.text = "assets/x/文件.zip"
            case .table: b.table = NoteTable(rows: [["a", "b"]])
            case .callout: b.extra = "⚠️"
            default: break
            }
            blocks.append(b)
            if kind == .toggle { blocks.append(NoteBlock(kind: .paragraph, text: "里面", indent: 1, color: NoteBlockColor(.red))) }
        }
        assertRoundTrip(blocks)
        // 连着的列表项（中间不空行）、缩进的子项、编号接着数
        assertRoundTrip([
            NoteBlock(kind: .numbered, text: "一"),
            NoteBlock(kind: .numbered, text: "二", color: NoteBlockColor(.blue)),
            NoteBlock(kind: .numbered, text: "二之一", indent: 1, color: NoteBlockColor(.green, background: true)),
            NoteBlock(kind: .numbered, text: "三"),
            NoteBlock(kind: .bullet, text: "项", indent: 0),
            NoteBlock(kind: .bullet, text: "子项", indent: 1, color: NoteBlockColor(.pink)),
            NoteBlock(kind: .todo, text: "待办", indent: 2, checked: true, color: NoteBlockColor(.gray, background: true)),
        ])
        let md = NoteMarkdown.markdown(from: [NoteBlock(kind: .numbered, text: "一"), NoteBlock(kind: .numbered, text: "二", color: NoteBlockColor(.red))])
        XCTAssertEqual(md, "1. 一\n<!-- color: red -->\n2. 二")
        // 认不出的颜色不要；大小写不管
        XCTAssertNil(NoteMarkdown.blocks(from: "<!-- color: rainbow -->\n一段")[0].color)
        XCTAssertEqual(NoteMarkdown.blocks(from: "<!-- Color: Blue_Background -->\n一段")[0].color, NoteBlockColor(.blue, background: true))
        XCTAssertEqual(NoteBlockColor(rawValue: "red_background")?.rawValue, "red_background")
        XCTAssertNil(NoteBlockColor(rawValue: "default"))
    }

    func testFileFormatOfNewBlocks() {
        let md = NoteMarkdown.markdown(from: [
            NoteBlock(kind: .heading2, text: "标题", toggleable: true),
            NoteBlock(kind: .paragraph, text: "内容", indent: 1),
            table([["a", "b"], ["1", "2"]], header: false, color: NoteBlockColor(.red, background: true)),
            NoteBlock(kind: .toc),
            NoteBlock(kind: .file, text: "assets/p/a b.pdf"),
        ])
        XCTAssertEqual(md, """
        <details open>
        <summary><h2>标题</h2></summary>

          内容
        </details>

        <!-- color: red_background -->
        <!-- table: no-header -->
        | a | b |
        | --- | --- |
        | 1 | 2 |

        [TOC]

        [📎 a b.pdf](assets/p/a%20b.pdf)
        """)
    }

    func testTextThatLooksLikeNewSyntaxStaysText() {
        assertRoundTrip([
            NoteBlock(kind: .paragraph, text: "[TOC]"),
            NoteBlock(kind: .paragraph, text: "<!-- color: red -->"),
            NoteBlock(kind: .paragraph, text: "| --- | --- |"),
            NoteBlock(kind: .paragraph, text: "a | b\n--- | ---\n1 | 2"),
            NoteBlock(kind: .paragraph, text: "[📎 不是附件](assets/x/y.pdf)"),
            NoteBlock(kind: .bullet, text: "列表\n| x | y |\n| - | - |"),
            NoteBlock(kind: .toggle, text: "<h2>不是标题</h2>"),
            NoteBlock(kind: .paragraph, text: "a == b == c 不是高亮"),
            NoteBlock(kind: .paragraph, text: "| 单独一行 |"),
        ])
        XCTAssertEqual(NoteInline.plain("a == b == c"), "a == b == c")
    }

    func testOldFilesStillLoadTheSame() {
        // 以前写的文件：读进来再写回去一字不差（竖线表格现在是表格块，原样留着，对齐的冒号也在）
        let old = """
        ## 小标题

        一段正文，**粗体**

        - 列表
          - 子项

        | 名字 | 数量 |
        |:---|---:|
        | 苹果 | 3 |

        <details>
        <summary>点开看</summary>

          藏起来的
        </details>

        [📄 子页面](abc123.md)
        """
        let blocks = NoteMarkdown.blocks(from: old)
        XCTAssertEqual(blocks.map(\.kind), [.heading2, .paragraph, .bullet, .bullet, .table, .toggle, .paragraph, .page])
        XCTAssertEqual(blocks[4].table.rows, [["名字", "数量"], ["苹果", "3"]])
        XCTAssertEqual(NoteMarkdown.markdown(from: blocks, title: { _ in "📄 子页面" }), old)
    }

    func testPipeTablesFromOtherTools() {
        // 正文后面紧跟着表格、表格后面紧跟着正文（GitHub：表格到空行或者别的块为止）、没有两边竖线的写法
        let blocks = NoteMarkdown.blocks(from: """
        前面一段
        名字 | 说明
        --- | ---
        甲 | 第一行<br>第二行
        乙 \\| 丙 | x
        - 列表

        | 一列 |
        | :-: |
        """)
        XCTAssertEqual(blocks.map(\.kind), [.paragraph, .table, .bullet, .table])
        XCTAssertEqual(blocks[0].text, "前面一段")
        XCTAssertEqual(blocks[1].table.rows, [["名字", "说明"], ["甲", "第一行\n第二行"], ["乙 | 丙", "x"]])
        XCTAssertEqual(blocks[1].text, "| 名字 | 说明 |\n| --- | --- |\n| 甲 | 第一行<br>第二行 |\n| 乙 \\| 丙 | x |")  // 整理成统一的写法
        XCTAssertEqual(blocks[3].table.rows, [["一列"]])
        XCTAssertEqual(blocks[3].text, "| 一列 |\n| :-: |")  // 规整的原样留着
        // 表头和分隔行的格子数不一样：不是表格
        XCTAssertEqual(NoteMarkdown.blocks(from: "| a | b |\n| --- |").map(\.kind), [.paragraph, .paragraph])
        // 表格的行比表头多 / 少格子：按表头补齐、截掉
        XCTAssertEqual(NoteMarkdown.blocks(from: "| a | b |\n| --- | --- |\n| 1 |\n| 1 | 2 | 3 |")[0].table.rows, [["a", "b"], ["1", ""], ["1", "2"]])
    }

    func testTableModel() {
        var t = NoteTable.empty()
        XCTAssertEqual(t.columnCount, 3)
        XCTAssertEqual(t.rowCount, 3)
        t[0, 0] = "名字"
        t[1, 2] = "a|b\nc"
        t[9, 9] = "越界的不写"
        t.insertColumn(at: 1)
        t.insertRow(at: 0)
        XCTAssertEqual(t.rows[1], ["名字", "", "", ""])
        XCTAssertEqual(t.rows[2][3], "a|b\nc")
        t.removeRow(at: 0)
        t.removeColumn(at: 1)
        XCTAssertEqual(t.rows, [["名字", "", ""], ["", "", "a|b\nc"], ["", "", ""]])
        XCTAssertEqual(NoteTable(markdown: t.markdown), t)
        // 最后一行、一列不删
        var one = NoteTable(rows: [["x"]])
        one.removeRow(at: 0)
        one.removeColumn(at: 0)
        XCTAssertEqual(one.rows, [["x"]])
        XCTAssertEqual(NoteTable.cells("| a \\| b | `c` | |"), ["a | b", "`c`", ""])
        XCTAssertTrue(NoteTable.isDelimiterRow("|:--|--:|:-:|"))
        XCTAssertFalse(NoteTable.isDelimiterRow("| a | --- |"))
        XCTAssertFalse(NoteTable.isDelimiterRow("---"))
        var b = NoteBlock(kind: .table)
        b.table = NoteTable(rows: [["a"]], header: false)
        XCTAssertEqual(b.extra, NoteTable.plainOption)
        XCTAssertFalse(b.table.header)
        XCTAssertEqual(b.plainText, "a")
    }

    func testHighlight() {
        let spans = NoteInline.spans(in: "先 ==重点== 后")
        XCTAssertEqual(spans.map(\.style), [.highlight])
        XCTAssertEqual(("先 ==重点== 后" as NSString).substring(with: spans[0].content), "重点")
        XCTAssertEqual(spans[0].markers.map(\.length), [2, 2])
        XCTAssertEqual(NoteInline.plain("先 ==重点== 后，**粗**"), "先 重点 后，粗")
        XCTAssertTrue(NoteInline.spans(in: "`==代码里的==`").allSatisfy { $0.style == .code })
        let on = NoteInline.toggle(.highlight, in: "abc", selection: NSRange(location: 1, length: 1))
        XCTAssertEqual(on.text, "a==b==c")
        XCTAssertEqual(on.selection, NSRange(location: 3, length: 1))
        let off = NoteInline.toggle(.highlight, in: on.text, selection: on.selection)
        XCTAssertEqual(off.text, "abc")
    }

    func testPlainTextIncludesTablesAndFiles() {
        let page = NotePage(meta: NoteMeta(id: "p", title: "T", created: Date(), updated: Date()), blocks: [
            NoteBlock(text: "正文 ==高亮=="),
            table([["表头", "**粗**"], ["格子", "x"]]),
            NoteBlock(kind: .file, text: "assets/p/报价单.pdf"),
            NoteBlock(kind: .toc),
        ])
        XCTAssertEqual(page.plainText, "正文 高亮\n表头 粗\n格子 x\n报价单.pdf")
        let lib = NoteLibrary(pages: [page])
        XCTAssertEqual(lib.search("格子").map(\.id), ["p"])
        XCTAssertEqual(lib.search("报价单").map(\.id), ["p"])
    }

    // MARK: 提到页面、反向链接

    func page(_ id: String, _ title: String, _ texts: [String], updated: TimeInterval = 0) -> NotePage {
        NotePage(meta: NoteMeta(id: id, title: title, created: Date(timeIntervalSince1970: 0), updated: Date(timeIntervalSince1970: updated)),
                 blocks: texts.map { NoteBlock(text: $0) })
    }

    func testMentionLinksAndRelabel() {
        XCTAssertEqual(NoteMentions.link(id: "abc", title: "周会 [草稿]"), "[周会 草稿](notes://abc)")
        XCTAssertEqual(NoteMentions.targets(in: "看 [甲](notes://a1) 和 [乙](notes://b2)，[网页](https://x)"), ["a1", "b2"])
        XCTAssertEqual(NoteMentions.targets(in: "没有链接"), [])
        // 改名：字还是旧标题的换掉，自己改过字的、指向别的页面的不动
        let text = "见 [旧名](notes://b) 和 [自己起的](notes://b) 和 [旧名](notes://c)"
        XCTAssertEqual(NoteMentions.relabel(text, id: "b", from: "旧名", to: "新 [名]"),
                       "见 [新 名](notes://b) 和 [自己起的](notes://b) 和 [旧名](notes://c)")
        XCTAssertNil(NoteMentions.relabel(text, id: "b", from: "别的", to: "新名"))
        var blocks = [NoteBlock(text: text), NoteBlock(kind: .code, text: "[旧名](notes://b)")]
        XCTAssertEqual(NoteMentions.relabel(&blocks, id: "b", from: "旧名", to: "新名"), 1)
        XCTAssertEqual(blocks[1].text, "[旧名](notes://b)")  // 代码块不动
        let p = page("p", "P", ["第一段", "这里提到了 **[目标](notes://t)** 页面"])
        XCTAssertEqual(NoteMentions.snippet(in: p, mentioning: "t"), "这里提到了 目标 页面")
    }

    func testBacklinkIndexUpdatesIncrementally() {
        var lib = NoteLibrary(pages: [
            page("a", "甲", ["提到 [乙](notes://b)"], updated: 10),
            page("b", "乙", ["自己 [乙](notes://b)"]),
            page("c", "丙", ["也提到 [乙](notes://b) 和 [甲](notes://a)"], updated: 20),
        ])
        XCTAssertEqual(lib.backlinks(to: "b").map(\.id), ["c", "a"])  // 不算自己；最近改过的在前
        XCTAssertEqual(lib.backlinks(to: "a").map(\.id), ["c"])
        XCTAssertEqual(lib.mentions(from: "c"), ["a", "b"])
        // 改了正文：少掉的去掉，多出来的加上
        lib.upsert(page("a", "甲", ["不提了", "改提 [丙](notes://c)"], updated: 30))
        XCTAssertEqual(lib.backlinks(to: "b").map(\.id), ["c"])
        XCTAssertEqual(lib.backlinks(to: "c").map(\.id), ["a"])
        // 代码块里的不算，表格里的算
        var d = page("d", "丁", [])
        d.blocks = [NoteBlock(kind: .code, text: "[乙](notes://b)"), table([["[乙](notes://b)"]])]
        lib.upsert(d)
        XCTAssertEqual(Set(lib.backlinks(to: "b").map(\.id)), ["c", "d"])
        d.blocks.removeLast()
        lib.upsert(d)
        XCTAssertEqual(lib.backlinks(to: "b").map(\.id), ["c"])
        // 删掉的页面不再算
        lib.remove("c")
        XCTAssertEqual(lib.backlinks(to: "b").map(\.id), [])
        XCTAssertEqual(lib.backlinks(to: "a").map(\.id), [])
        // 只改标题：不用重算
        lib.upsert(page("a", "甲改名", ["不提了", "改提 [丙](notes://c)"], updated: 40))
        XCTAssertEqual(lib.mentions(from: "a"), ["c"])
    }

    func testBacklinkIndexIsFastForLargeLibraries() {
        // 3000 页、每页 30 块，每 10 页提到一次 p0
        let pages = (0..<3000).map { i in
            page("p\(i)", "页面 \(i)", (0..<30).map { j in j == 0 && i % 10 == 0 ? "提到 [页面 0](notes://p0)" : "第 \(j) 段普通的正文，没有链接" })
        }
        var lib = NoteLibrary(pages: pages)
        XCTAssertEqual(lib.backlinks(to: "p0").count, 299)
        let start = Date()
        for k in 0..<200 {
            var p = pages[1]
            p.blocks[0].text = k % 2 == 0 ? "提到 [页面 0](notes://p0)" : "不提"
            lib.upsert(p)
            _ = lib.backlinks(to: "p0")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.0)
        XCTAssertEqual(lib.backlinks(to: "p0").count, 299)
    }

    // MARK: 附件、目录

    func testAttachmentsThatRunThingsAreNotOpenedDirectly() throws {
        let dir = tmp + "/files"
        try FileManager.default.createDirectory(atPath: dir + "/Some.app/Contents", withIntermediateDirectories: true)
        for name in ["报告.pdf", "notes.txt", "photo.jpg", "data.zip", "run.sh", "Install.pkg", "go.command", "disk.dmg", "x.terminal",
                     "site.webloc", "flow.workflow", "script.scpt", "tool"] {
            write(dir + "/" + name, "sample")
        }
        chmod(dir + "/tool", 0o755)
        write(dir + "/plain-but-executable.txt", "sample")
        chmod(dir + "/plain-but-executable.txt", 0o744)
        try FileManager.default.createSymbolicLink(atPath: dir + "/link.pdf", withDestinationPath: dir + "/报告.pdf")
        for ok in ["报告.pdf", "notes.txt", "photo.jpg", "data.zip"] {
            XCTAssertTrue(NoteAttachment.canOpenDirectly(dir + "/" + ok), ok)
        }
        for no in ["run.sh", "Install.pkg", "go.command", "disk.dmg", "x.terminal", "site.webloc", "flow.workflow", "script.scpt", "tool",
                   "plain-but-executable.txt", "link.pdf", "Some.app", "missing.pdf"] {
            XCTAssertFalse(NoteAttachment.canOpenDirectly(dir + "/" + no), no)
        }
        XCTAssertEqual(NoteAttachment.size(dir + "/notes.txt"), 6)
        XCTAssertNil(NoteAttachment.size(dir + "/Some.app"))
        XCTAssertEqual(NoteAttachment.name("assets/p/a%20b.pdf"), "a b.pdf")
        XCTAssertEqual(NoteBlock(kind: .file, text: "assets/p/a.pdf", extra: "合同").fileName, "合同")
    }

    func testOutline() {
        let blocks = [
            NoteBlock(kind: .heading1, text: "一 **级**"),
            NoteBlock(kind: .paragraph, text: "正文"),
            NoteBlock(kind: .heading2, text: "  "),
            NoteBlock(kind: .heading3, text: "三级", indent: 1, toggleable: true),
        ]
        XCTAssertEqual(NoteOutline.headings(blocks).map { "\($0.level) \($0.text)" }, ["1 一 级", "3 三级"])
        XCTAssertEqual(NoteOutline.headings(blocks).first?.id, blocks[0].id)
    }

    // MARK: 导入

    func testImportTablesAttachmentsAndMentions() throws {
        let vault = tmp + "/Vault"
        write(vault + "/Home.md", """
        # Home

        | 名字 | 数量 |
        | :--- | ---: |
        | 苹果 | 3 |
        | 香蕉 \\| 大 | 5 |

        [报价单.pdf](files/%E6%8A%A5%E4%BB%B7%E5%8D%95.pdf)

        [📎 合同](files/合同.docx)

        ![[合同.docx]]

        See [Other](Other.md) and ==重点==.
        """)
        write(vault + "/Other.md", "# Other\n\nText.\n")
        write(vault + "/files/报价单.pdf", "%PDF-1.4 sample")
        write(vault + "/files/合同.docx", "sample docx")
        let report = try NoteImporter(store: store).importItem(at: vault)
        let lib = library()
        let root = try XCTUnwrap(report.rootID.flatMap { lib[$0] })
        let home = try XCTUnwrap(lib.pages.values.first { $0.meta.parent == root.id && $0.meta.title == "Home" })
        let other = try XCTUnwrap(lib.pages.values.first { $0.meta.parent == root.id && $0.meta.title == "Other" })
        XCTAssertEqual(home.blocks.map(\.kind), [.table, .file, .file, .file, .paragraph])
        XCTAssertEqual(home.blocks[0].table.rows, [["名字", "数量"], ["苹果", "3"], ["香蕉 | 大", "5"]])
        XCTAssertEqual(home.blocks[1].text, "assets/\(home.id)/报价单.pdf")
        XCTAssertEqual(home.blocks[1].extra, "")
        XCTAssertEqual(home.blocks[2].text, "assets/\(home.id)/合同.docx")
        XCTAssertEqual(home.blocks[2].extra, "合同")
        XCTAssertEqual(home.blocks[3].text, "assets/\(home.id)/合同.docx")  // 同一个文件只复制一次
        XCTAssertTrue(Paths.exists(store.resolve(home.blocks[1].text)))
        XCTAssertEqual(home.blocks[4].text, "See [Other](notes://\(other.id)) and ==重点==.")
        XCTAssertEqual(report.attachments, 2)
        XCTAssertEqual(lib.backlinks(to: other.id).map(\.id), [home.id])
        // AI 工具、命令行写进来的 Markdown 也一样
        let blocks = NoteEdits.blocks(fromMarkdown: "| a | b |\n| --- | --- |\n| 1 | 2 |\n\n[TOC]\n\n<!-- color: red -->\n红色的一段", title: nil)
        XCTAssertEqual(blocks.map(\.kind), [.table, .toc, .paragraph])
        XCTAssertEqual(blocks[2].color, NoteBlockColor(.red))
    }

    // MARK: 导出

    /// 编一页：表格、目录、折叠标题、附件、颜色、高亮、提到页面（一个会一起导出，一个不会）
    func makePage() throws -> (page: NotePage, child: NotePage, outside: NotePage) {
        var page = try store.create(title: "编辑器示例", icon: "🧪")
        let child = try store.create(title: "会议记录", parent: page.id)
        let outside = try store.create(title: "别处的页面")
        write(tmp + "/src/报价单.pdf", "%PDF-1.4 sample")
        let asset = try store.importAsset(from: tmp + "/src/报价单.pdf", for: page.id)
        page.blocks = [
            NoteBlock(kind: .toc),
            NoteBlock(kind: .heading1, text: "第一部分"),
            NoteBlock(kind: .paragraph, text: "红色的字", color: NoteBlockColor(.red)),
            NoteBlock(kind: .paragraph, text: "蓝色底的段落", color: NoteBlockColor(.blue, background: true)),
            NoteBlock(kind: .paragraph, text: "一句 ==高亮的字== 和 [会议记录](notes://\(child.id))、[别处的页面](notes://\(outside.id))"),
            NoteBlock(kind: .heading2, text: "可以收起的标题", toggleable: true),
            NoteBlock(kind: .paragraph, text: "标题下面", indent: 1),
            table([["名字", "说明"], ["甲", "[会议记录](notes://\(child.id))"], ["乙", "a|b"]]),
            NoteBlock(kind: .file, text: asset),
            NoteBlock(kind: .bullet, text: "绿色的列表项", color: NoteBlockColor(.green)),
        ]
        try store.save(page)
        return (page, child, outside)
    }

    func testExportMarkdownWithNewBlocks() throws {
        let (page, _, _) = try makePage()
        let top = try NoteExporter.exportMarkdown(pageID: page.id, library: library(), store: store, to: tmp + "/export")
        let text = try String(contentsOfFile: top, encoding: .utf8)
        XCTAssertTrue(text.contains("\n[TOC]\n"), text)
        XCTAssertTrue(text.contains("<!-- color: red -->\n红色的字\n"), text)
        XCTAssertTrue(text.contains("<!-- color: blue_background -->\n蓝色底的段落\n"), text)
        // 一起导出的页面换成相对路径，没导出的只留标题
        XCTAssertTrue(text.contains("一句 ==高亮的字== 和 [会议记录](编辑器示例/会议记录.md)、别处的页面\n"), text)
        XCTAssertTrue(text.contains("<details open>\n<summary><h2>可以收起的标题</h2></summary>\n\n  标题下面\n</details>"), text)
        XCTAssertTrue(text.contains("| 名字 | 说明 |\n| --- | --- |\n| 甲 | [会议记录](编辑器示例/会议记录.md) |\n| 乙 | a\\|b |"), text)
        XCTAssertTrue(text.contains("\n[📎 报价单.pdf](编辑器示例/报价单.pdf)\n"), text)
        XCTAssertTrue(Paths.exists(Paths.parent(top) + "/编辑器示例/报价单.pdf"))
        XCTAssertFalse(text.contains("notes://"))
        // 导回来：块还是那些
        let other = NoteStore(directory: tmp + "/store2")
        let report = try NoteImporter(store: other).importItem(at: top)
        let back = try XCTUnwrap(report.rootID.flatMap { other.load($0) })
        XCTAssertEqual(back.blocks.map(\.kind), page.blocks.map(\.kind))
        XCTAssertEqual(back.blocks.map(\.color), page.blocks.map(\.color))
        XCTAssertEqual(back.blocks[8].fileName, "报价单.pdf")
        XCTAssertTrue(back.blocks[8].text.hasPrefix("assets/\(back.id)/"))
    }

    func testHTMLWithNewBlocks() throws {
        let (page, child, _) = try makePage()
        let lib = library()
        let html = NoteExporter.html(for: page.id, library: lib, store: store)
        // 块的 id 不写进文件：用读进来的那份
        let loaded = try XCTUnwrap(lib[page.id])
        let h1 = loaded.blocks[1].id, h2 = loaded.blocks[5].id
        XCTAssertTrue(html.contains("<nav class=\"toc\">\n<p class=\"toc-1\"><a href=\"#h-\(h1)\">第一部分</a></p>\n"
                                    + "<p class=\"toc-2\"><a href=\"#h-\(h2)\">可以收起的标题</a></p>\n</nav>"), html)
        XCTAssertTrue(html.contains("<h2 id=\"h-\(h1)\">第一部分</h2>"), html)
        XCTAssertTrue(html.contains("<h3 id=\"h-\(h2)\" class=\"toggle-title\">▸ 可以收起的标题</h3><div class=\"toggle-body\">\n<p>标题下面</p>"), html)
        XCTAssertTrue(html.contains("<p style=\"color:#D44C47\">红色的字</p>"), html)
        XCTAssertTrue(html.contains("<p style=\"background:#E7F3F8;border-radius:4px;padding:2px 6px\">蓝色底的段落</p>"), html)
        XCTAssertTrue(html.contains("<mark>高亮的字</mark>"), html)
        XCTAssertTrue(html.contains("<a class=\"mention\" href=\"notes://\(child.id)\">📄 会议记录</a>"), html)
        XCTAssertTrue(html.contains("<table class=\"simple\">\n<tr><th>名字</th><th>说明</th></tr>\n"), html)
        XCTAssertTrue(html.contains("<tr><td>乙</td><td>a|b</td></tr>"), html)
        XCTAssertTrue(html.contains("<p class=\"file\">📎 <a href=\"file://"), html)
        XCTAssertTrue(html.contains("\">报价单.pdf</a> <span class=\"file-size\">"), html)
        XCTAssertTrue(html.contains("<li style=\"color:#448361\">绿色的列表项</li>"), html)
        // 附件文件夹外面的文件不链过去
        var other = try XCTUnwrap(store.load(child.id))
        other.blocks = [NoteBlock(kind: .file, text: "/etc/hosts")]
        try store.save(other)
        let childHTML = NoteExporter.html(for: child.id, library: library(), store: store)
        XCTAssertTrue(childHTML.contains("<p class=\"file missing\">📎 hosts</p>"), childHTML)
        XCTAssertFalse(childHTML.contains("file:///etc"))
    }

    @MainActor
    func testPDFWithNewBlocks() throws {
        let (page, _, _) = try makePage()
        let html = NoteHTML(library: library(), store: store).printDocument(for: page.id)
        let (text, _) = try XCTUnwrap(NoteExporter.printableText(html: html, width: 480, baseURL: URL(fileURLWithPath: tmp)))
        let s = text.string as NSString
        func attribute(_ key: NSAttributedString.Key, at needle: String) -> Any? {
            let r = s.range(of: needle)
            XCTAssertNotEqual(r.location, NSNotFound, needle)
            return r.location == NSNotFound ? nil : text.attribute(key, at: r.location + 1, effectiveRange: nil)
        }
        /// 颜色差不多是这个（转换器可能换了色彩空间，差一两个数不算）
        func near(_ color: Any?, _ hex: String) -> Bool {
            guard let c = (color as? NSColor)?.usingColorSpace(.sRGB), let v = Int(hex, radix: 16) else { return false }
            let want = [(v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF].map { CGFloat($0) / 255 }
            return zip([c.redComponent, c.greenComponent, c.blueComponent], want).allSatisfy { abs($0 - $1) <= 3 / 255 }
        }
        XCTAssertTrue(near(attribute(.foregroundColor, at: "红色的字"), "D44C47"), "\(String(describing: attribute(.foregroundColor, at: "红色的字")))")
        XCTAssertTrue(near(attribute(.foregroundColor, at: "绿色的列表项"), "448361"))
        XCTAssertNotNil(attribute(.backgroundColor, at: "高亮的字"))
        // 背景色：一格的表格画底色
        let style = attribute(.paragraphStyle, at: "蓝色底的段落") as? NSParagraphStyle
        XCTAssertTrue(near(style?.textBlocks.last?.backgroundColor, "E7F3F8"), "\(String(describing: style?.textBlocks))")
        // 表格是真的两列
        let cell = attribute(.paragraphStyle, at: "名字") as? NSParagraphStyle
        XCTAssertEqual((cell?.textBlocks.last as? NSTextTableBlock)?.table.numberOfColumns, 2)
        for needle in ["第一部分", "可以收起的标题", "▾", "📎", "报价单.pdf", "a|b", "📄 会议记录"] {
            XCTAssertTrue(text.string.contains(needle), needle)
        }
        // 真的生成 PDF：字都在
        try FileManager.default.createDirectory(atPath: tmp + "/pdf", withIntermediateDirectories: true)
        try NoteExporter.writePDF(pageID: page.id, library: library(), store: store, to: tmp + "/pdf/a.pdf")
        let pdf = try XCTUnwrap(PDFDocument(url: URL(fileURLWithPath: tmp + "/pdf/a.pdf")))
        let pdfText = pdf.string ?? ""
        for needle in ["红色的字", "蓝色底的段落", "高亮的字", "名字", "报价单.pdf", "标题下面"] {
            XCTAssertTrue(pdfText.contains(needle), needle)
        }
    }
}
