import AppKit
import CryptoKit
@testable import PomeloCore
import XCTest

/// 导入 Word、RTF、网页、印象笔记（.enex）。都在临时文件夹里，内容都是编的
final class NotesRichImportTests: XCTestCase {
    var tmp = ""
    var store: NoteStore!

    override func setUp() {
        tmp = NSTemporaryDirectory() + "dfy-rich-import-" + UUID().uuidString
        store = NoteStore(directory: tmp + "/notes")
        try? FileManager.default.createDirectory(atPath: tmp + "/src", withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tmp)
    }

    func png(_ width: Int = 8, _ height: Int = 6) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    func write(_ data: Data, _ path: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: path))
    }

    func page(_ id: String?) throws -> NotePage { try XCTUnwrap(id.flatMap { store.load($0) }) }

    // MARK: 网页

    func testHTMLToMarkdown() {
        let media = NoteMediaFolder(dir: tmp + "/media", relative: "_media", maxBytes: 1 << 20)
        let md = NoteHTMLMarkdown.convert(html: """
            <html><head><title>Plan</title><style>p { color: red }</style><script>alert("x")</script></head><body>
            <p>Intro with <strong> bold </strong>, <em>italic</em>, <code>a`b</code>, <s>old</s> and a
               <a href="https://example.com/a b?(x)">link</a>, <a href="javascript:alert(1)">not a link</a>.</p>
            <h4>Small heading</h4>
            <p>line one<br>- not a list</p>
            <table><tr><th>Day</th><th>Plan</th></tr><tr><td>1</td><td>Beach | sun</td></tr><tr><td>2</td></tr></table>
            <table><tr><td><p>Layout cell</p></td></tr></table>
            <div style="-en-codeblock:true"><div>a = 1</div><div>b = 2</div></div>
            </body></html>
            """, localImages: nil, media: media)
        XCTAssertTrue(md.hasPrefix("# Plan\n"), md)
        XCTAssertTrue(md.contains("Intro with **bold** , *italic*, `` a`b ``, ~~old~~ and a [link](https://example.com/a%20b?%28x%29), not a link."), md)
        XCTAssertTrue(md.contains("### Small heading"), md)
        XCTAssertTrue(md.contains("line one\n\\- not a list"), md)
        XCTAssertTrue(md.contains("| Day | Plan |\n| --- | --- |\n| 1 | Beach \\| sun |\n| 2 |  |"), md)
        XCTAssertTrue(md.contains("Layout cell"), md)
        XCTAssertFalse(md.contains("| Layout"), md)
        XCTAssertTrue(md.contains("```\na = 1\nb = 2\n```"), md)
        XCTAssertFalse(md.contains("alert"), md)
        XCTAssertFalse(md.contains("color"), md)
    }

    func testImportHTMLFile() throws {
        let src = tmp + "/src/site"
        let image = try png()
        try write(image, src + "/img/pic.png")
        try write(image, tmp + "/src/secret.png")
        try FileManager.default.createSymbolicLink(atPath: src + "/img/link.png", withDestinationPath: tmp + "/src/secret.png")
        let html = """
            <!DOCTYPE html>
            <html><head><meta charset="utf-8"><title>Trip Plan</title></head><body>
            <p>Intro with <b>bold</b> text.</p>
            <h2>Packing</h2>
            <ul>
              <li>Passport</li>
              <li><input type="checkbox" checked> Charger</li>
              <li><input type="checkbox"> Hat</li>
              <li>Clothes
                <ul><li>Socks</li></ul>
              </li>
            </ul>
            <ol start="3"><li>Third</li><li>Fourth</li></ol>
            <blockquote><p>Travel light.</p></blockquote>
            <pre><code class="language-swift">let x = 1
            print(x)</code></pre>
            <hr>
            <table><tr><th>Day</th><th>Plan</th></tr><tr><td>1</td><td>Beach | <b>sun</b></td></tr></table>
            <p><img src="img/pic.png" alt="Pic"></p>
            <p><img src="../secret.png"></p>
            <p><img src="img/link.png"></p>
            <p><img src="https://example.com/remote.png" alt="Remote"></p>
            <p><img src="data:image/png;base64,\(image.base64EncodedString())"></p>
            </body></html>
            """
        try write(Data(html.utf8), src + "/trip.html")
        let report = try NoteImporter(store: store).importItem(at: src + "/trip.html")
        XCTAssertEqual(report.pages, 1)
        XCTAssertEqual(report.attachments, 2, "\(report)")
        XCTAssertEqual(Set(report.skipped.map(\.path)), ["../secret.png", "img/link.png"], "\(report.skipped)")
        let p = try page(report.rootID)
        XCTAssertEqual(p.meta.title, "Trip Plan")
        let blocks = p.blocks
        func find(_ kind: NoteBlockKind, _ text: String) -> NoteBlock? { blocks.first { $0.kind == kind && $0.text == text } }
        XCTAssertNotNil(find(.paragraph, "Intro with **bold** text."), "\(blocks)")
        XCTAssertNotNil(find(.heading2, "Packing"))
        XCTAssertNotNil(find(.bullet, "Passport"))
        XCTAssertEqual(find(.todo, "Charger")?.checked, true)
        XCTAssertEqual(find(.todo, "Hat")?.checked, false)
        XCTAssertEqual(find(.bullet, "Clothes")?.indent, 0)
        XCTAssertEqual(find(.bullet, "Socks")?.indent, 1)
        XCTAssertNotNil(find(.numbered, "Third"))
        XCTAssertNotNil(find(.quote, "Travel light."))
        XCTAssertEqual(blocks.first { $0.kind == .code }?.text, "let x = 1\nprint(x)")
        XCTAssertEqual(blocks.first { $0.kind == .code }?.extra, "swift")
        XCTAssertTrue(blocks.contains { $0.kind == .divider })
        // 网页里的表格变成表格块
        let table = try XCTUnwrap(blocks.first { $0.kind == .table }, "\(blocks)")
        XCTAssertEqual(table.table.rows, [["Day", "Plan"], ["1", "Beach | **sun**"]])
        XCTAssertTrue(table.table.header)
        let images = blocks.filter { $0.kind == .image }
        XCTAssertEqual(images.count, 3, "\(images)")
        XCTAssertEqual(images.filter { $0.text.hasPrefix("assets/\(p.id)/") }.count, 2)
        XCTAssertTrue(images.contains { $0.text == "https://example.com/remote.png" })
        for local in images where local.text.hasPrefix("assets/") {
            XCTAssertEqual(FileManager.default.contents(atPath: store.resolve(local.text)), image)
        }
        // 临时文件夹收拾干净了
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory()))?.filter { $0.hasPrefix("dafeiyu-import-") } ?? []
        XCTAssertTrue(leftovers.isEmpty, "\(leftovers)")
    }

    // MARK: 印象笔记

    func testImportENEX() throws {
        let image = try png(5, 5)
        let hash = Insecure.MD5.hash(data: image).map { String(format: "%02x", $0) }.joined()
        let pdf = Data("%PDF-1.4 sample".utf8)
        let enex = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE en-export SYSTEM "http://xml.evernote.com/pub/evernote-export4.dtd">
            <en-export export-date="20261201T000000Z" application="Evernote" version="10.0">
            <note><title>Groceries</title><created>20261201T080000Z</created><tag>home</tag><tag>weekly</tag>
            <note-attributes><source-url>https://example.com/list</source-url></note-attributes>
            <content><![CDATA[<?xml version="1.0" encoding="UTF-8" standalone="no"?>
            <!DOCTYPE en-note SYSTEM "http://xml.evernote.com/pub/enml2.dtd">
            <en-note><div>Buy&nbsp;these:</div><div><en-todo checked="true"/>Milk</div><div><en-todo checked="false"/>Eggs</div>
            <div><br/></div><div><en-media type="image/png" hash="\(hash)"/></div>
            <div style="-en-codeblock:true"><div>line 1</div><div>line 2</div></div></en-note>]]></content>
            <resource><data encoding="base64">\(image.base64EncodedString())</data><mime>image/png</mime>
            <resource-attributes><file-name>photo.png</file-name></resource-attributes></resource>
            <resource><data encoding="base64">\(pdf.base64EncodedString())</data><mime>application/pdf</mime>
            <resource-attributes><file-name>receipt.pdf</file-name></resource-attributes></resource>
            </note>
            <note><title>Second</title><content><![CDATA[<en-note><h2>Big</h2><ul><li>One</li><li><en-todo checked="true"/>Two</li></ul></en-note>]]></content></note>
            </en-export>
            """
        try write(Data(enex.utf8), tmp + "/src/My Notebook.enex")
        let report = try NoteImporter(store: store).importItem(at: tmp + "/src/My Notebook.enex")
        XCTAssertEqual(report.pages, 3, "\(report)")  // 外面包的一页 + 两条笔记
        XCTAssertEqual(report.attachments, 2, "\(report)")
        XCTAssertTrue(report.skipped.isEmpty, "\(report.skipped)")
        let lib = NoteLibrary(pages: store.loadAll())
        let root = try page(report.rootID)
        XCTAssertEqual(root.meta.title, "My Notebook")
        let notes = lib.children(of: root.id)
        XCTAssertEqual(notes.map(\.meta.title), ["Groceries", "Second"])

        let g = notes[0].blocks
        XCTAssertTrue(g.contains { $0.kind == .paragraph && $0.text.contains("home") && $0.text.contains("weekly") }, "\(g)")
        XCTAssertTrue(g.contains { $0.text.contains("[https://example.com/list](https://example.com/list)") }, "\(g)")
        XCTAssertTrue(g.contains { $0.kind == .paragraph && $0.text == "Buy these:" }, "\(g)")
        XCTAssertEqual(g.first { $0.kind == .todo && $0.text == "Milk" }?.checked, true)
        XCTAssertEqual(g.first { $0.kind == .todo && $0.text == "Eggs" }?.checked, false)
        let img = try XCTUnwrap(g.first { $0.kind == .image })
        XCTAssertEqual(FileManager.default.contents(atPath: store.resolve(img.text)), image)
        XCTAssertEqual(g.first { $0.kind == .code }?.text, "line 1\nline 2")
        // 正文里没提到的附件放在最后（链接到复制进来的文件）
        let last = try XCTUnwrap(g.last)
        XCTAssertTrue(last.text.contains("receipt.pdf") && last.text.contains("assets/\(notes[0].id)/"), "\(last)")

        let s = notes[1].blocks
        XCTAssertTrue(s.contains { $0.kind == .heading2 && $0.text == "Big" }, "\(s)")
        XCTAssertTrue(s.contains { $0.kind == .bullet && $0.text == "One" })
        XCTAssertEqual(s.first { $0.kind == .todo && $0.text == "Two" }?.checked, true)
    }

    func testRejectsFilesThatAreNotENEX() throws {
        try write(Data("<html><body>nope</body></html>".utf8), tmp + "/src/fake.enex")
        XCTAssertThrowsError(try NoteImporter(store: store).importItem(at: tmp + "/src/fake.enex"))
        XCTAssertTrue(store.files().isEmpty)
    }

    // MARK: Word、RTF

    /// 编一份文档：大字号的标题、带粗体和链接的段落、项目符号列表、结尾一段
    func sampleDocument() -> NSAttributedString {
        let body = NSFont.systemFont(ofSize: 12)
        let doc = NSMutableAttributedString()
        doc.append(NSAttributedString(string: "Quarterly Report\n", attributes: [.font: NSFont.systemFont(ofSize: 26)]))
        doc.append(NSAttributedString(string: "Sales went ", attributes: [.font: body]))
        doc.append(NSAttributedString(string: "up", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)]))
        doc.append(NSAttributedString(string: " this quarter, see ", attributes: [.font: body]))
        doc.append(NSAttributedString(string: "the site", attributes: [.font: body, .link: URL(string: "https://example.com/q")!]))
        doc.append(NSAttributedString(string: ".\n", attributes: [.font: body]))
        let list = NSTextList(markerFormat: .disc, options: 0)
        let style = NSMutableParagraphStyle()
        style.textLists = [list]
        for item in ["First point", "Second point"] {
            doc.append(NSAttributedString(string: "\t\(list.marker(forItemNumber: 1))\t\(item)\n", attributes: [.font: body, .paragraphStyle: style]))
        }
        doc.append(NSAttributedString(string: "Closing words.\n", attributes: [.font: body]))
        return doc
    }

    func testImportRTF() throws {
        let doc = sampleDocument()
        let data = try doc.data(from: NSRange(location: 0, length: doc.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        try write(data, tmp + "/src/report.rtf")
        let report = try NoteImporter(store: store).importItem(at: tmp + "/src/report.rtf")
        let p = try page(report.rootID)
        XCTAssertEqual(p.meta.title, "Quarterly Report")
        XCTAssertEqual(p.blocks.map(\.kind), [.paragraph, .bullet, .bullet, .paragraph], "\(p.blocks)")
        XCTAssertEqual(p.blocks[0].text, "Sales went **up** this quarter, see [the site](https://example.com/q).")
        XCTAssertEqual(p.blocks[1].text, "First point")
        XCTAssertEqual(p.blocks[2].text, "Second point")
        XCTAssertEqual(p.blocks[3].text, "Closing words.")
    }

    func testImportDocx() throws {
        let doc = sampleDocument()
        let data = try doc.data(from: NSRange(location: 0, length: doc.length),
                                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
        try write(data, tmp + "/src/report.docx")
        let report = try NoteImporter(store: store).importItem(at: tmp + "/src/report.docx")
        let p = try page(report.rootID)
        XCTAssertEqual(p.meta.title, "Quarterly Report")
        XCTAssertTrue(p.blocks.contains { $0.text.contains("**up**") }, "\(p.blocks)")
        XCTAssertTrue(p.blocks.contains { $0.text.contains("First point") }, "\(p.blocks)")
        XCTAssertEqual(p.blocks.last?.text, "Closing words.")
    }

    func testDocumentImagesBecomeAttachments() throws {
        let image = try png(12, 9)
        let doc = NSMutableAttributedString(string: "Before\n", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let wrapper = FileWrapper(regularFileWithContents: image)
        wrapper.preferredFilename = "chart.png"
        doc.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper)))
        doc.append(NSAttributedString(string: "\nAfter\n", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
        let media = NoteMediaFolder(dir: tmp + "/media", relative: "_media", maxBytes: 1 << 20)
        let md = NoteRichTextMarkdown.convert(doc, media: media)
        XCTAssertEqual(md, "Before\n\n![](_media/chart.png)\n\nAfter\n")
        XCTAssertEqual(FileManager.default.contents(atPath: tmp + "/media/chart.png"), image)
        // 太大的跳过并记下来
        let small = NoteMediaFolder(dir: tmp + "/media2", relative: "_media", maxBytes: 10)
        XCTAssertEqual(NoteRichTextMarkdown.convert(doc, media: small), "Before\n\nAfter\n")
        XCTAssertEqual(small.skipped.map(\.path), ["chart.png"])
    }
}
