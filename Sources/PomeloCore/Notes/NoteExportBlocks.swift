import Foundation

// 导出时的表格块、目录、附件、块的颜色、提到的页面（NoteHTML 的网页写法和打印写法都用）

extension NoteHTML {
    /// 写这一页用的：页面里有目录块时记下它的标题（目录列出来，标题带上锚点）
    func forPage(_ page: NotePage) -> NoteHTML {
        var html = self
        html.outline = page.blocks.contains { $0.kind == .toc } ? NoteOutline.headings(page.blocks) : []
        return html
    }

    // MARK: 颜色

    /// 块的颜色写成 style（不能设颜色的块、没颜色的返回 nil）
    func colorStyle(_ b: NoteBlock) -> String? {
        guard b.kind.supportsColor, let c = b.color else { return nil }
        guard c.background else { return "color:#" + c.hex() }
        // 提示框、表格只换底色；别的块再加一点内边距和圆角
        if b.kind == .callout || b.kind == .table { return "background:#" + c.hex() }
        return "background:#" + c.hex() + ";border-radius:4px;padding:2px 6px"
    }

    /// 给 HTML 的第一个标签加上 style（已经有 style 的接在里面）
    static func addStyle(_ style: String, toFirstTagOf html: String) -> String {
        guard html.hasPrefix("<"), let end = html.firstIndex(of: ">") else { return html }
        let tag = html[..<end]
        if let r = tag.range(of: " style=\"") {
            return String(html[..<r.upperBound]) + style + ";" + String(html[r.upperBound...])
        }
        return String(tag) + " style=\"" + style + "\"" + String(html[end...])
    }

    // MARK: 表格块

    /// 网页里的表格块：标题行写成 <th>
    func simpleTable(_ t: NoteTable) -> String {
        var s = "<table class=\"simple\">\n"
        for (r, row) in t.rows.enumerated() {
            let tag = t.header && r == 0 ? "th" : "td"
            s += "<tr>" + row.map { "<" + tag + ">" + inline($0) + "</" + tag + ">" }.joined() + "</tr>\n"
        }
        return s + "</table>\n"
    }

    /// 打印用的表格块：每一格自己画边框、底色（转换器只认格子上的样式）；列宽排版时由 balanceTables 重新分
    func printTable(_ t: NoteTable, margin: Int, textColor: String) -> String {
        var s = "<table style=\"border-collapse:collapse;width:100%;margin:8px 0 8px \(margin)px\">\n"
        for (r, row) in t.rows.enumerated() {
            let head = t.header && r == 0
            s += "<tr>" + row.map { cell in
                "<td style=\"border:1px solid #d0d7de;padding:4px 8px;font-size:14px" + (head ? ";background:#f6f8fa;font-weight:600" : "")
                    + textColor + "\">" + (cell.isEmpty ? "&nbsp;" : inline(cell)) + "</td>"
            }.joined() + "</tr>\n"
        }
        return s + "</table>\n"
    }

    // MARK: 目录、附件

    /// 网页里的目录：页面里的标题，点了跳到标题那里
    func tableOfContents() -> String {
        let items = outline.map { h in
            "<p class=\"toc-\(h.level)\"><a href=\"#h-" + Self.escape(h.id) + "\">" + Self.escape(h.text) + "</a></p>\n"
        }
        return "<nav class=\"toc\">\n" + items.joined() + "</nav>\n"
    }

    /// 附件：笔记附件文件夹里的文件链过去（file://），后面写大小；不在那里的只写名字
    func file(_ b: NoteBlock) -> String {
        let name = Self.escape(b.fileName)
        guard let real = assetFile(of: b) else { return "<p class=\"file missing\">📎 " + name + "</p>\n" }
        let size = NoteAttachment.size(real).map { " <span class=\"file-size\">" + Self.escape(NoteAttachment.formattedSize($0)) + "</span>" } ?? ""
        return "<p class=\"file\">📎 <a href=\"" + Self.escape(URL(fileURLWithPath: real).absoluteString) + "\">" + name + "</a>" + size + "</p>\n"
    }

    /// 附件块的文件（只认笔记附件文件夹里的普通文件）
    func assetFile(of b: NoteBlock) -> String? {
        NoteExporter.assetFile(b.text, store: store, assets: assets)
    }

    /// notes://<页面 id> 这样的链接是提到页面：返回页面 id
    static func mentionTarget(_ url: String) -> String? {
        guard url.hasPrefix("notes://") else { return nil }
        let id = url.dropFirst("notes://".count)
        guard !id.isEmpty, id.count <= 64,
              id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "_" || $0 == "-" }) else { return nil }
        return String(id)
    }

    static let blockCSS = """
    mark { background: #fbeeb8; color: inherit; padding: 0 2px; border-radius: 3px; }
    a.mention { color: inherit; border-bottom: 1px solid #d0d7de; }
    .toc { margin: 10px 0; }
    .toc p { margin: 2px 0; }
    .toc a { color: inherit; border-bottom: 1px solid #d0d7de; }
    .toc-2 { margin-left: 18px; }
    .toc-3 { margin-left: 36px; }
    .file a { color: inherit; border-bottom: 1px solid #d0d7de; }
    .file-size { color: #8b949e; font-size: 13px; margin-left: 4px; }
    """
}
