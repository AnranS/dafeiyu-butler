import AppKit
import PomeloCore
import UniformTypeIdentifiers

// 编辑器里后加的操作：整块选中（多块一起删、复制、缩进、移动、换种类、上色）、块的颜色、表格、目录跳转、附件、
// 提到页面（[[ 或 @ 弹出的选页面的框）、页面改名后提到它的链接跟着换标题
extension NotesModel {
    // MARK: 整块选中

    /// 选中的块在页面里的范围：从看得见的第一块到最后一块（连同它们下面缩进更深的，收起来藏着的也算）
    var selectedRange: Range<Int>? {
        guard let blocks = editing?.blocks, let a = selectionAnchor, let h = selectionHead,
              let ia = blocks.firstIndex(where: { $0.id == a }), let ih = blocks.firstIndex(where: { $0.id == h }) else { return nil }
        let lo = min(ia, ih), hi = max(ia, ih)
        return lo..<subtree(hi).upperBound
    }

    /// 选中的那几块自己（看得见的，不含它们下面的子块）：换种类、上色用
    var selectedTopBlocks: [String] {
        guard let a = selectionAnchor, let h = selectionHead else { return [] }
        let vis = visibleBlocks.map(\.id)
        guard let ia = vis.firstIndex(of: a), let ih = vis.firstIndex(of: h) else { return [] }
        return Array(vis[min(ia, ih)...max(ia, ih)])
    }

    /// 选中从 anchor 到 head 的块（看得见的），按键交给 selectionKeyView
    func selectBlocks(anchor: String, head: String) {
        selectionAnchor = anchor
        selectionHead = head
        slash = nil
        mention = nil
        refreshSelection()
        focusSelectionKeys()
    }

    func selectBlock(_ id: String) { selectBlocks(anchor: id, head: id) }

    /// 块变了（撤销、移动、缩进）：重算选中的块
    func refreshSelection() {
        guard let range = selectedRange, let blocks = editing?.blocks else {
            clearBlockSelection()
            return
        }
        let ids = Set(blocks[range].map(\.id))
        if ids != selectedBlocks { selectedBlocks = ids }
    }

    func clearBlockSelection() {
        selectionAnchor = nil
        selectionHead = nil
        if !selectedBlocks.isEmpty { selectedBlocks = [] }
    }

    func focusSelectionKeys() {
        guard let v = selectionKeyView, let w = v.window else { return }
        if w.firstResponder !== v { w.makeFirstResponder(v) }
    }

    /// ⌘A：选中整页的块
    func selectAllBlocks() {
        let vis = visibleBlocks
        guard let first = vis.first, let last = vis.last else { return }
        selectBlocks(anchor: first.id, head: last.id)
    }

    /// ⇧↑ / ⇧↓：选到上一块 / 下一块
    func extendBlockSelection(up: Bool) {
        let vis = visibleBlocks.map(\.id)
        guard let a = selectionAnchor, let h = selectionHead, let ih = vis.firstIndex(of: h) else { return }
        let j = up ? ih - 1 : ih + 1
        guard vis.indices.contains(j) else { return }
        selectBlocks(anchor: a, head: vis[j])
        scrollTarget = vis[j]
    }

    /// ↑ / ↓：只选上一块 / 下一块
    func moveBlockSelection(up: Bool) {
        let vis = visibleBlocks.map(\.id)
        guard let h = selectionHead, let a = selectionAnchor, let ih = vis.firstIndex(of: h), let ia = vis.firstIndex(of: a) else { return }
        let edge = up ? min(ia, ih) : max(ia, ih)
        let j = up ? edge - 1 : edge + 1
        let target = vis.indices.contains(j) ? vis[j] : vis[edge]
        selectBlocks(anchor: target, head: target)
        scrollTarget = target
    }

    /// ⇧ 点另一块：从现在的块（或已经选中的起点）选到这一块
    func extendBlockSelection(to id: String, from start: String?) {
        guard let anchor = selectionAnchor ?? start else { return }
        selectBlocks(anchor: anchor, head: id)
    }

    /// 回车：编辑选中的那一块（有字的放光标到末尾，表格进第一格）
    func editSelectedBlock() {
        guard let id = selectionHead, let b = block(id) else { return }
        clearBlockSelection()
        if b.kind.isText {
            focusRequest = FocusRequest(block: id, location: nil)
        } else if b.kind == .table {
            focusRequest = FocusRequest(block: id, location: nil, cell: TableCell(row: 0, column: 0))
        }
    }

    /// 删掉选中的块（一步撤销）。光标去前面那块有字的末尾
    func deleteSelectedBlocks() {
        guard let range = selectedRange, let blocks = editing?.blocks else { return }
        let prev = blocks[..<range.lowerBound].last { $0.kind.isText }
        clearBlockSelection()
        mutateBlocks { $0.removeSubrange(range) }
        if let prev {
            focusRequest = FocusRequest(block: prev.id, location: (prev.text as NSString).length)
        } else if let first = editing?.blocks.first, first.kind.isText {
            focusRequest = FocusRequest(block: first.id, location: 0)
        }
    }

    /// 选中的块（缩进按最浅的那块算成顶格）
    func selectedBlocksForCopy() -> [NoteBlock] {
        guard let range = selectedRange, let blocks = editing?.blocks else { return [] }
        let base = blocks[range].map(\.indent).min() ?? 0
        return blocks[range].map { var b = $0; b.indent -= base; return b }
    }

    static let markdownType = NSPasteboard.PasteboardType("net.daringfireball.markdown")

    /// ⌘C：剪贴板里放 Markdown（粘回笔记里还是这些块），另外放一份纯文字（粘到别的 App）
    func copySelectedBlocks() {
        let blocks = selectedBlocksForCopy()
        guard !blocks.isEmpty else { return }
        let lib = library
        let md = NoteMarkdown.markdown(from: blocks, title: { lib.title($0) })
        let plain = blocks.compactMap { b -> String? in
            if b.kind == .page { return lib[b.text]?.displayTitle }
            guard let t = b.plainText else { return nil }
            let pad = String(repeating: "  ", count: max(0, b.indent))
            let mark: String
            switch b.kind {
            case .bullet: mark = "• "
            case .numbered: mark = "\(number(of: b.id)). "
            case .todo: mark = b.checked ? "☑ " : "☐ "
            default: mark = ""
            }
            return pad + mark + t.replacingOccurrences(of: "\n", with: "\n" + pad)
        }.joined(separator: "\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(md, forType: Self.markdownType)
        pb.setString(plain, forType: .string)
    }

    func cutSelectedBlocks() {
        copySelectedBlocks()
        deleteSelectedBlocks()
    }

    /// 选中块的时候粘贴：放在选中的块后面
    func pasteAfterSelection() {
        let pb = NSPasteboard.general
        guard let range = selectedRange, let text = pb.string(forType: Self.markdownType) ?? pb.string(forType: .string) else { return }
        var parsed = NoteMarkdown.blocks(from: text)
        guard !parsed.isEmpty, let blocks = editing?.blocks else { return }
        let base = blocks[range.lowerBound].indent
        for k in parsed.indices { parsed[k].indent += base }
        clearBlockSelection()
        mutateBlocks { $0.insert(contentsOf: parsed, at: range.upperBound) }
        if let last = parsed.last(where: { $0.kind.isText }) {
            focusRequest = FocusRequest(block: last.id, location: (last.text as NSString).length)
        }
    }

    /// ⌘D：选中的块复制一份放在后面，选中复制出来的
    func duplicateSelectedBlocks() {
        guard let range = selectedRange, let blocks = editing?.blocks else { return }
        let copies = blocks[range].map { var b = $0; b.id = NoteBlock.newID(); return b }
        mutateBlocks { $0.insert(contentsOf: copies, at: range.upperBound) }
        // 选中复制出来的（第一块到最后一块里看得见的）
        let ids = Set(copies.map(\.id))
        let vis = visibleBlocks.map(\.id).filter { ids.contains($0) }
        if let first = vis.first, let last = vis.last { selectBlocks(anchor: first, head: last) }
    }

    /// Tab / ⇧Tab：选中的块一起缩进 / 往外挪
    func indentSelectedBlocks(outdent: Bool) {
        guard let range = selectedRange, let blocks = editing?.blocks else { return }
        if outdent {
            guard (blocks[range].map(\.indent).min() ?? 0) > 0 else { NSSound.beep(); return }
            mutateBlocks { bs in for k in range { bs[k].indent -= 1 } }
        } else {
            guard range.lowerBound > 0, blocks[range.lowerBound].indent <= blocks[range.lowerBound - 1].indent else { NSSound.beep(); return }
            mutateBlocks { bs in
                for k in range { bs[k].indent += 1 }
                // 缩进进了收起的折叠块：展开它
                var level = bs[range.lowerBound].indent
                var k = range.lowerBound - 1
                while k >= 0, level > 0 {
                    if bs[k].indent < level {
                        if bs[k].isCollapsible { bs[k].collapsed = false }
                        level = bs[k].indent
                    }
                    k -= 1
                }
            }
        }
        refreshSelection()
    }

    /// ⌥⌘↑ / ⌥⌘↓：选中的块一起和上面 / 下面同一级的块换位置
    func moveSelectedBlocks(up: Bool) {
        guard let range = selectedRange, let blocks = editing?.blocks else { return }
        let level = blocks[range.lowerBound].indent
        if up {
            guard range.lowerBound > 0 else { return }
            var j = range.lowerBound - 1
            while j > 0, blocks[j].indent > level { j -= 1 }
            guard blocks[j].indent == level else { NSSound.beep(); return }
            mutateBlocks { bs in
                let moving = Array(bs[range])
                bs.removeSubrange(range)
                bs.insert(contentsOf: moving, at: j)
            }
        } else {
            guard range.upperBound < blocks.count, blocks[range.upperBound].indent == level else { NSSound.beep(); return }
            let next = subtree(range.upperBound)
            mutateBlocks { bs in
                let moving = Array(bs[range])
                bs.removeSubrange(range)
                bs.insert(contentsOf: moving, at: range.lowerBound + next.count)
            }
        }
        refreshSelection()
    }

    /// 拖动选中的块：一起放到 target 前面（和 target 同一级）
    func moveSelectedBlocks(before target: String) {
        guard let range = selectedRange, let t = index(of: target), !range.contains(t) else { return }
        mutateBlocks { bs in
            var moving = Array(bs[range])
            bs.removeSubrange(range)
            let at = bs.firstIndex { $0.id == target } ?? bs.count
            let delta = (at < bs.count ? bs[at].indent : 0) - moving[0].indent
            for k in moving.indices { moving[k].indent = max(0, moving[k].indent + delta) }
            bs.insert(contentsOf: moving, at: at)
        }
        refreshSelection()
    }

    /// 换种类：选中的那几块（有字的）一起换
    func convertSelectedBlocks(to kind: NoteBlockKind) {
        let ids = Set(selectedTopBlocks)
        guard !ids.isEmpty else { return }
        mutateBlocks { bs in
            for k in bs.indices where ids.contains(bs[k].id) && bs[k].kind.isText { Self.setKind(&bs[k], kind) }
        }
        refreshSelection()
    }

    // MARK: 颜色

    /// 给一块上色（nil 是默认）。这一块在选中的块里：选中的一起上色。一步撤销
    func setColor(_ color: NoteBlockColor?, for id: String) {
        let ids = selectedBlocks.contains(id) ? Set(selectedTopBlocks) : [id]
        mutateBlocks { bs in
            for k in bs.indices where ids.contains(bs[k].id) && bs[k].kind.supportsColor { bs[k].color = color }
        }
    }

    /// 标题做成 / 不再是折叠标题
    func setToggleable(_ id: String, _ on: Bool) {
        guard let i = index(of: id), editing!.blocks[i].kind.isHeading else { return }
        mutateBlocks { bs in
            bs[i].toggleable = on
            if !on { bs[i].collapsed = false }
        }
    }

    // MARK: 表格

    /// 打字改一格（撤销由格子的文字框自己管）
    func setCell(_ id: String, _ cell: TableCell, _ text: String) {
        guard let b = block(id), b.kind == .table else { return }
        var t = b.table
        guard cell.row < t.rowCount, cell.column < t.columnCount, t[cell.row, cell.column] != text else { return }
        t[cell.row, cell.column] = text
        updateBlock(id) { $0.table = t }
    }

    /// 改表格的结构（加删行列、标题行）：一步撤销
    func editTable(_ id: String, focus: TableCell? = nil, _ change: (inout NoteTable) -> Void) {
        guard let i = index(of: id), editing!.blocks[i].kind == .table else { return }
        var t = editing!.blocks[i].table
        change(&t)
        mutateBlocks { $0[i].table = t }
        if let focus {
            let cell = TableCell(row: min(max(0, focus.row), t.rowCount - 1), column: min(max(0, focus.column), t.columnCount - 1))
            focusRequest = FocusRequest(block: id, location: 0, cell: cell)
        }
    }

    func insertTableRow(_ id: String, at row: Int, focusColumn: Int = 0) {
        editTable(id, focus: TableCell(row: row, column: focusColumn)) { $0.insertRow(at: row) }
    }

    func insertTableColumn(_ id: String, at column: Int, focusRow: Int = 0) {
        editTable(id, focus: TableCell(row: focusRow, column: column)) { $0.insertColumn(at: column) }
    }

    func removeTableRow(_ id: String, _ row: Int) {
        editTable(id, focus: TableCell(row: max(0, row - 1), column: 0)) { $0.removeRow(at: row) }
    }

    func removeTableColumn(_ id: String, _ column: Int) {
        editTable(id, focus: TableCell(row: 0, column: max(0, column - 1))) { $0.removeColumn(at: column) }
    }

    func toggleTableHeader(_ id: String) {
        editTable(id) { $0.header.toggle() }
    }

    /// 在格子之间走：Tab 下一格（最后一格再按加一行）、⇧Tab 上一格、↑↓ 上下一格；走出表格时去上一块 / 下一块
    func moveCell(_ id: String, from cell: TableCell, _ step: CellStep) {
        guard let b = block(id), b.kind == .table else { return }
        let t = b.table
        var r = cell.row, c = cell.column
        var location: Int? = 0
        switch step {
        case .next, .right:
            c += 1
            if c >= t.columnCount { c = 0; r += 1 }
            if r >= t.rowCount {
                if step == .next { insertTableRow(id, at: t.rowCount); return }
                leaveTable(id)
                return
            }
        case .previous, .left:
            c -= 1
            if c < 0 { c = t.columnCount - 1; r -= 1 }
            location = nil
            if r < 0 {
                if step == .left { focusNeighbor(of: id, up: true, atStart: false) }
                return
            }
        case .up:
            r -= 1
            location = nil
            if r < 0 { focusNeighbor(of: id, up: true); return }
        case .down:
            r += 1
            if r >= t.rowCount { leaveTable(id); return }
        }
        focusRequest = FocusRequest(block: id, location: location, cell: TableCell(row: r, column: c))
    }

    /// 从表格最下面出去：光标去下一块；表格是最后一块就在后面加一块正文
    private func leaveTable(_ id: String) {
        let vis = visibleBlocks.filter { $0.kind.isText || $0.kind == .table || $0.id == id }
        if let i = vis.firstIndex(where: { $0.id == id }), i + 1 < vis.count {
            focusNeighbor(of: id, up: false, atStart: true)
        } else {
            insertBlock(after: id)
        }
    }

    enum CellStep { case next, previous, up, down, left, right }

    // MARK: 目录

    /// 目录里点了一个标题：收起的上级展开，光标放过去（页面滚到那里）
    func reveal(_ id: String) {
        guard let i = index(of: id), let blocks = editing?.blocks else { return }
        var level = blocks[i].indent
        var open: [Int] = []
        var k = i - 1
        while k >= 0, level > 0 {
            if blocks[k].indent < level {
                if blocks[k].isCollapsible, blocks[k].collapsed { open.append(k) }
                level = blocks[k].indent
            }
            k -= 1
        }
        if !open.isEmpty { mutateBlocks(undoable: false) { bs in for k in open { bs[k].collapsed = false } } }
        clearBlockSelection()
        focusRequest = FocusRequest(block: id, location: 0)
    }

    // MARK: 附件

    /// 选文件插进来（斜杠菜单选了“文件”：那一块先是空的附件块，选好的文件放在它那里）
    func pickFile(after id: String?) {
        let placeholder = id.flatMap { block($0) }.flatMap { $0.kind == .file && $0.text.isEmpty ? $0.id : nil }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("插入")
        guard panel.runModal() == .OK else {
            if let placeholder { delete(placeholder) }
            return
        }
        insertFiles(panel.urls, after: id, replacing: placeholder)
    }

    /// 插入文件：图片是图片块，别的复制进页面的附件、变成附件块（大文件在后台复制）。文件夹不要
    func insertFiles(_ urls: [URL], after id: String?, replacing placeholder: String? = nil) {
        guard let pageID = editing?.id else { return }
        let store = self.store
        Task { @MainActor in
            var anchor = id
            for url in urls {
                let source = url.resolvingSymlinksInPath().path
                let name = url.lastPathComponent
                // 只要普通文件：文件夹、App（也是文件夹）不复制
                guard let size = NoteAttachment.size(source) else {
                    message = L("“\(name)”不是普通文件，加不进来（文件夹、App 这类不行）")
                    continue
                }
                let isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
                let link: String
                if sample {
                    // 示例数据（截图、自测）不往磁盘写：只记个名字和大小
                    link = "assets/\(pageID)/" + name
                    sampleFileSizes[link] = size
                } else {
                    busy = L("正在加附件…")
                    let copied = await Task.detached { Result { try store.importAsset(from: source, for: pageID) } }.value
                    busy = nil
                    switch copied {
                    case .success(let l): link = l
                    case .failure(let error):
                        message = L("附件没加进来：\(error.localizedDescription)")
                        continue
                    }
                }
                guard editing?.id == pageID else { return }
                if isImage {
                    anchor = insertBlock(after: anchor, kind: .image, text: link)
                    continue
                }
                // 复制过来的文件名可能加了编号：显示原来的名字
                let extra = NoteAttachment.name(link) == name ? "" : name
                anchor = insertBlock(after: anchor, kind: .file, text: link, extra: extra)
            }
            // 斜杠菜单留下的空附件块：去掉
            if let placeholder, editing?.id == pageID, let i = index(of: placeholder), editing!.blocks[i].text.isEmpty {
                mutateBlocks(undoable: false) { $0.remove(at: i) }
            }
        }
    }

    /// 附件在磁盘上的真实路径：只认笔记附件文件夹里的普通文件（示例模式不碰磁盘）
    func attachmentFile(_ b: NoteBlock) -> String? {
        guard !sample, b.kind == .file, !b.text.isEmpty, !b.text.contains("://"),
              let real = Paths.realpath(store.resolve(b.text)), let assets = Paths.realpath(store.assetsDirectory),
              Paths.isDescendant(real, of: assets) else { return nil }
        return real
    }

    /// 附件的大小（示例模式用编的）
    func attachmentSize(_ b: NoteBlock) -> Int64? {
        if sample { return sampleFileSizes[b.text] }
        return attachmentFile(b).flatMap { NoteAttachment.size($0) }
    }

    /// 打开附件：普通文档用默认的 App 打开；App、脚本、安装包这类会执行东西的只在访达里显示
    func openAttachment(_ b: NoteBlock) {
        guard let real = attachmentFile(b) else {
            revealAttachment(b)
            return
        }
        if NoteAttachment.canOpenDirectly(real) {
            NSWorkspace.shared.open(URL(fileURLWithPath: real))
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: real)])
        }
    }

    func revealAttachment(_ b: NoteBlock) {
        guard !sample, !b.text.isEmpty, !b.text.contains("://") else { return }
        let path = attachmentFile(b) ?? store.resolve(b.text)
        guard Paths.exists(path) else {
            message = L("附件找不到了：\(b.fileName)")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: 提到页面

    struct MentionItem: Identifiable, Equatable {
        /// 页面 id；新建页面的那一项是空的
        var id: String
        var title: String
        var icon: String?
        /// 在哪个页面下面（上级的标题）
        var detail: String
        var isNew: Bool { id.isEmpty }
    }

    /// 选页面的框里列出来的：标题按拼音、首字母都能搜；最后一项是用打的字新建一个页面
    var mentionItems: [MentionItem] {
        guard let s = mention else { return [] }
        let query = s.query.trimmingCharacters(in: .whitespaces)
        let current = editing?.id
        var pages: [NotePage]
        if query.isEmpty {
            pages = Array(library.pages.values.filter { $0.id != current }.sorted { $0.meta.updated > $1.meta.updated }.prefix(8))
        } else {
            let q = SearchMatcher.Query(query)
            var scored: [(page: NotePage, match: SearchMatcher.Match)] = []
            for p in library.pages.values where p.id != current {
                if mentionKeys[p.id]?.title != p.meta.title {
                    mentionKeys[p.id] = (p.meta.title, SearchMatcher.indexedKeys(for: [p.displayTitle]))
                }
                guard let keys = mentionKeys[p.id]?.keys, let m = SearchMatcher.match(q, keys: keys) else { continue }
                scored.append((p, m))
            }
            scored.sort { a, b in
                if a.match.quality != b.match.quality { return a.match.quality > b.match.quality }
                if a.match.score != b.match.score { return a.match.score > b.match.score }
                return a.page.meta.updated > b.page.meta.updated
            }
            pages = scored.prefix(8).map(\.page)
        }
        var items = pages.map { p in
            MentionItem(id: p.id, title: p.displayTitle, icon: p.meta.icon ?? (p.isDatabase ? "🗂️" : nil),
                        detail: p.meta.parent.flatMap { library[$0]?.displayTitle } ?? "")
        }
        if !query.isEmpty { items.append(MentionItem(id: "", title: query, icon: nil, detail: "")) }
        return items
    }

    func moveMention(_ delta: Int) {
        guard var s = mention else { return }
        let n = mentionItems.count
        guard n > 0 else { return }
        s.index = (s.index + delta + n) % n
        mention = s
    }

    /// 选了一个页面：把 [[查询词 / @查询词 换成 [标题](notes://id)。新建页面那项先建一个子页面
    func chooseMention(_ item: MentionItem? = nil) {
        guard let s = mention else { return }
        let items = mentionItems
        guard let choice = item ?? (items.indices.contains(s.index) ? items[s.index] : nil) else { mention = nil; return }
        mention = nil
        var id = choice.id
        var title = choice.title
        if choice.isNew {
            guard let page = newPage(parent: editing?.id, title: choice.title, open: false) else { return }
            id = page.id
            title = page.meta.title
        }
        let link = NoteMentions.link(id: id, title: title)
        guard let b = block(s.block) else { return }
        let original = s.cell.map { b.table[$0.row, $0.column] } ?? b.text
        let ns = original as NSString
        let start = min(s.anchor, ns.length)
        let end = min(ns.length, s.anchor + s.trigger + (s.query as NSString).length)
        let replaced = ns.replacingCharacters(in: NSRange(location: start, length: max(0, end - start)), with: link)
        let caret = start + (link as NSString).length
        guard let i = index(of: s.block) else { return }
        mutateBlocks { bs in
            if let cell = s.cell {
                var t = bs[i].table
                t[cell.row, cell.column] = replaced
                bs[i].table = t
            } else {
                bs[i].text = replaced
            }
        }
        focusRequest = FocusRequest(block: s.block, location: caret, cell: s.cell)
    }

}
