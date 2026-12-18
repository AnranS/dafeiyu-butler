import AppKit
import PomeloCore
import SwiftUI
import UniformTypeIdentifiers

// 编辑器里后加的几种块和小部件：表格、目录、附件、提到页面的选择框、反向链接、块的菜单（颜色、转换成）、整块选中时接按键的视图

// MARK: - 块的颜色

/// 块的文字颜色 / 背景色（Notion 那九种），跟着浅色 / 深色界面变
enum BlockColors {
    static func nsColor(_ c: NoteBlockColor) -> NSColor {
        let light = NSColor(hex: UInt32(c.hex(dark: false), radix: 16) ?? 0x787774)
        // 深色界面的背景色：用那种颜色的字色淡淡地铺一层（和海蓝的深色底更搭）
        let dark = c.background
            ? NSColor(hex: UInt32(NoteBlockColor(c.color).hex(dark: true), radix: 16) ?? 0x9B9B9B, alpha: 0.2)
            : NSColor(hex: UInt32(c.hex(dark: true), radix: 16) ?? 0x9B9B9B)
        return NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light }
    }

    static func color(_ c: NoteBlockColor) -> Color { Color(nsColor: nsColor(c)) }

    /// 菜单里的色块：字的颜色是一个带颜色的“A”，背景色是一块颜色
    static func swatch(_ c: NoteBlockColor?) -> NSImage {
        NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4)
            if let c, c.background {
                nsColor(c).setFill()
                path.fill()
            } else {
                let text = "A" as NSString  // l10n:keep 色块上的字母
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
                    .foregroundColor: c.map { nsColor($0) } ?? NSColor.labelColor,
                ]
                let size = text.size(withAttributes: attrs)
                text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2), withAttributes: attrs)
            }
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
    }
}

// MARK: - 块的菜单

/// 点了就执行一段代码的菜单项
final class ClosureMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags = [.command], image: NSImage? = nil,
         enabled: Bool = true, checked: Bool = false, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: enabled ? #selector(ClosureMenuItem.fire) : nil, keyEquivalent: key)
        target = self
        keyEquivalentModifierMask = modifiers
        self.image = image
        isEnabled = enabled
        state = checked ? .on : .off
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // 菜单项总是在主线程上触发
    @objc private func fire() { MainActor.assumeIsolated { handler() } }
}

/// 块左边“⋮⋮”点开的菜单。用 AppKit 的菜单（点开时才建）：快捷键只是显示出来，不会每一块都注册一遍
@MainActor
enum BlockMenu {
    static func show(for block: NoteBlock, model m: NotesModel) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items(for: block, model: m) { menu.addItem(item) }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private static func symbol(_ name: String) -> NSImage? { NSImage(systemSymbolName: name, accessibilityDescription: nil) }

    private static func key(_ functionKey: Int) -> String { String(Character(UnicodeScalar(UInt32(functionKey))!)) }

    private static func submenu(_ title: String, _ image: NSImage?, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = image
        let sub = NSMenu(title: title)
        sub.autoenablesItems = false
        for i in items { sub.addItem(i) }
        item.submenu = sub
        return item
    }

    /// 这一块在整块选中的块里：删除、复制、移动、换种类、上色都对选中的那些块
    static func items(for block: NoteBlock, model m: NotesModel) -> [NSMenuItem] {
        let id = block.id
        let many = m.selectedBlocks.contains(id)
        var out: [NSMenuItem] = [
            ClosureMenuItem(L("删除"), key: "\u{8}", modifiers: [], image: symbol("trash")) {
                many ? m.deleteSelectedBlocks() : m.delete(id)
            },
            ClosureMenuItem(L("复制一份"), key: "d", image: symbol("plus.square.on.square")) {
                many ? m.duplicateSelectedBlocks() : m.duplicateBlock(id)
            },
            ClosureMenuItem(L("上移"), key: key(NSUpArrowFunctionKey), modifiers: [.option, .command], image: symbol("arrow.up")) {
                many ? m.moveSelectedBlocks(up: true) : m.move(id, up: true)
            },
            ClosureMenuItem(L("下移"), key: key(NSDownArrowFunctionKey), modifiers: [.option, .command], image: symbol("arrow.down")) {
                many ? m.moveSelectedBlocks(up: false) : m.move(id, up: false)
            },
        ]
        if block.kind.isText {
            out.append(.separator())
            let kinds: [NoteBlockKind] = BlockShortcuts.kinds + [.quote, .callout]
            out.append(submenu(L("转换成"), symbol("arrow.triangle.2.circlepath"), kinds.map { kind in
                ClosureMenuItem(kind.title, key: BlockShortcuts.digit(for: kind) ?? "", modifiers: [.control, .command],
                                image: symbol(kind.symbol), checked: kind == block.kind) {
                    many ? m.convertSelectedBlocks(to: kind) : m.convert(id, to: kind)
                }
            }))
            if block.kind.isHeading {
                out.append(ClosureMenuItem(L("折叠标题"), image: symbol("chevron.right.square"), checked: block.toggleable) {
                    m.setToggleable(id, !block.toggleable)
                })
            }
        }
        if block.kind.supportsColor {
            if !block.kind.isText { out.append(.separator()) }
            out.append(submenu(L("颜色"), symbol("paintpalette"), colorItems(current: block.color) { c in m.setColor(c, for: id) }))
        }
        switch block.kind {
        case .table:
            let t = block.table
            out.append(.separator())
            out.append(ClosureMenuItem(L("第一行做标题行"), checked: t.header) { m.toggleTableHeader(id) })
            out.append(ClosureMenuItem(L("在最下面加一行"), image: symbol("plus")) { m.insertTableRow(id, at: t.rowCount) })
            out.append(ClosureMenuItem(L("在最右边加一列"), image: symbol("plus")) { m.insertTableColumn(id, at: t.columnCount) })
        case .file where !block.text.isEmpty:
            out.append(.separator())
            out.append(ClosureMenuItem(L("打开"), image: symbol("arrow.up.forward.app")) { m.openAttachment(block) })
            out.append(ClosureMenuItem(L("在访达中显示"), image: symbol("folder")) { m.revealAttachment(block) })
        case .image where !block.text.isEmpty && ImageBlockLink.remoteURL(block.text) == nil:
            out.append(.separator())
            out.append(ClosureMenuItem(L("在访达中显示"), image: symbol("folder")) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: m.store.resolve(block.text))])
            })
        default:
            break
        }
        return out
    }

    /// 颜色子菜单：默认 + 九种文字颜色 + 九种背景色
    static func colorItems(current: NoteBlockColor?, _ pick: @escaping @MainActor (NoteBlockColor?) -> Void) -> [NSMenuItem] {
        var out: [NSMenuItem] = [ClosureMenuItem(L("默认"), image: BlockColors.swatch(nil), checked: current == nil) { pick(nil) }]
        out.append(.sectionHeader(title: L("文字颜色")))
        for c in NoteColor.allCases {
            let color = NoteBlockColor(c)
            out.append(ClosureMenuItem(c.title, image: BlockColors.swatch(color), checked: current == color) { pick(color) })
        }
        out.append(.sectionHeader(title: L("背景颜色")))
        for c in NoteColor.allCases {
            let color = NoteBlockColor(c, background: true)
            out.append(ClosureMenuItem(L("\(c.title)背景"), image: BlockColors.swatch(color), checked: current == color) { pick(color) })
        }
        return out
    }

    /// 表格格子的右键菜单：加删行列、标题行
    static func tableItems(block id: String, cell: NotesModel.TableCell, model m: NotesModel) -> [NSMenuItem] {
        guard let b = m.block(id), b.kind == .table else { return [] }
        let t = b.table
        return [
            ClosureMenuItem(L("在上方插入一行")) { m.insertTableRow(id, at: cell.row, focusColumn: cell.column) },
            ClosureMenuItem(L("在下方插入一行")) { m.insertTableRow(id, at: cell.row + 1, focusColumn: cell.column) },
            ClosureMenuItem(L("在左侧插入一列")) { m.insertTableColumn(id, at: cell.column, focusRow: cell.row) },
            ClosureMenuItem(L("在右侧插入一列")) { m.insertTableColumn(id, at: cell.column + 1, focusRow: cell.row) },
            .separator(),
            ClosureMenuItem(L("删除这一行"), enabled: t.rowCount > 1) { m.removeTableRow(id, cell.row) },
            ClosureMenuItem(L("删除这一列"), enabled: t.columnCount > 1) { m.removeTableColumn(id, cell.column) },
            .separator(),
            ClosureMenuItem(L("第一行做标题行"), checked: t.header) { m.toggleTableHeader(id) },
        ]
    }
}

/// 图片块的链接是不是网上的（菜单里用；和 ImageBlock 的判断一样）
enum ImageBlockLink {
    static func remoteURL(_ link: String) -> URL? {
        let lower = link.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") else { return nil }
        return URL(string: link)
    }
}

// MARK: - 文字框（带选页面的框）

/// 一块（或表格的一格）的文字框；在这里打了 [[ 或 @ 时，下面弹出选页面的框
struct BlockText: View {
    @Environment(AppModel.self) private var model
    let block: NoteBlock
    var cell: NotesModel.TableCell? = nil
    var cellText = ""
    var bold = false
    var placeholder = ""

    var body: some View {
        let m = model.notes
        let req = m.focusRequest
        BlockTextView(model: m, block: block, focusToken: req?.block == block.id && req?.cell == cell ? req?.token : nil,
                      placeholder: placeholder, cell: cell, cellText: cellText, bold: bold)
            .overlay(alignment: .topLeading) {
                if let s = m.mention, s.block == block.id, s.cell == cell {
                    GeometryReader { g in
                        MentionMenu()
                            .offset(x: max(0, min(s.caret.x, g.size.width - MentionMenu.width)), y: s.caret.y + 4)
                    }
                }
            }
    }
}

/// 选页面的框：最近的页面，或者按标题（拼音、首字母也行）搜出来的；最后一项是用打的字新建一个子页面
struct MentionMenu: View {
    @Environment(AppModel.self) private var model
    static let width: CGFloat = 290

    var body: some View {
        let m = model.notes
        let items = m.mentionItems
        let selected = m.mention?.index ?? 0
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("提到页面")).font(.uiCaption).foregroundStyle(Theme.ink3).padding(.horizontal, 8).padding(.vertical, 3)
                    if items.isEmpty {
                        Text(L("打字搜页面，或者新建一个")).font(.uiCaption).foregroundStyle(Theme.ink3).padding(.horizontal, 8).padding(.bottom, 6)
                    }
                    ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                        Button { m.chooseMention(item) } label: {
                            HStack(spacing: 8) {
                                Group {
                                    if item.isNew {
                                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink2)
                                    } else if let icon = item.icon, !icon.isEmpty {
                                        Text(verbatim: icon).font(.system(size: 14))
                                    } else {
                                        Image(systemName: "doc.text").font(.system(size: 12)).foregroundStyle(Theme.ink3)
                                    }
                                }
                                .frame(width: 20)
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(verbatim: item.isNew ? L("新建页面「\(item.title)」") : item.title)
                                        .font(.uiCallout).foregroundStyle(Theme.ink).lineLimit(1)
                                    if !item.detail.isEmpty {
                                        Text(verbatim: item.detail).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7).fill(i == selected ? Theme.accent.opacity(0.16) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(i)
                    }
                }
                .padding(6)
            }
            .frame(width: Self.width, height: min(330, CGFloat(max(items.count, 1)) * 40 + 40))
            .onChange(of: selected) { _, i in proxy.scrollTo(i) }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
    }
}

// MARK: - 表格

/// 表格块：每格是一个文字框，一行里的格子一样高、一样宽（字多了换行）。悬停时下面、右边出现“+”加一行 / 加一列；
/// 格子的右键菜单里加删行列
struct TableBlock: View {
    @Environment(AppModel.self) private var model
    let block: NoteBlock
    @State private var hover = false

    var body: some View {
        let m = model.notes
        let t = block.table
        let mention = m.mention?.block == block.id ? m.mention?.cell : nil
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 4) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(0..<t.rowCount, id: \.self) { r in
                        HStack(alignment: .top, spacing: 0) {
                            ForEach(0..<t.columnCount, id: \.self) { c in
                                cell(t, r, c)
                                    .zIndex(mention == NotesModel.TableCell(row: r, column: c) ? 1 : 0)
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .overlay(alignment: .bottom) {
                            if r < t.rowCount - 1 { Rectangle().fill(Theme.line).frame(height: 1) }
                        }
                        .zIndex(mention?.row == r ? 1 : 0)
                    }
                }
                .overlay(Rectangle().strokeBorder(Theme.line2, lineWidth: 1).allowsHitTesting(false))
                addBar(vertical: true) { m.insertTableColumn(block.id, at: t.columnCount) }
                    .help(L("加一列"))
            }
            .fixedSize(horizontal: false, vertical: true)
            addBar(vertical: false) { m.insertTableRow(block.id, at: t.rowCount) }
                .padding(.trailing, 24)
                .help(L("加一行"))
        }
        .padding(.vertical, 2)
        .onHover { hover = $0 }
    }

    private func cell(_ t: NoteTable, _ r: Int, _ c: Int) -> some View {
        let header = t.header && r == 0
        return BlockText(block: block, cell: NotesModel.TableCell(row: r, column: c), cellText: t[r, c], bold: header)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(header ? Theme.overlay(0.045) : Color.clear)
            .overlay(alignment: .trailing) {
                if c < t.columnCount - 1 { Rectangle().fill(Theme.line).frame(width: 1) }
            }
    }

    /// 悬停时出现的“+”条
    private func addBar(vertical: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink3)
                .frame(maxWidth: vertical ? 20 : .infinity, maxHeight: vertical ? .infinity : 18)
                .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: vertical ? 20 : nil, height: vertical ? nil : 18)
        .opacity(hover ? 1 : 0)
    }
}

// MARK: - 目录

/// 目录块：页面里的标题，点一下跳过去（收起的上级会展开）
struct TocBlock: View {
    @Environment(AppModel.self) private var model
    let block: NoteBlock

    var body: some View {
        let m = model.notes
        let headings = NoteOutline.headings(m.editing?.blocks ?? [])
        let ink = block.color.flatMap { $0.background ? nil : BlockColors.color($0) }
        VStack(alignment: .leading, spacing: 1) {
            if headings.isEmpty {
                Text(L("页面里加了标题，目录就列在这里")).font(.uiCallout).foregroundStyle(Theme.ink3).padding(.vertical, 3)
            }
            ForEach(headings, id: \.id) { h in
                TocRow(heading: h, ink: ink) { m.reveal(h.id) }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct TocRow: View {
    let heading: NoteHeading
    let ink: Color?
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: heading.text)
                .font(.geist(14))
                .foregroundStyle(ink ?? Theme.ink2)
                .underline(hover, color: Theme.ink3)
                .lineLimit(1)
                .padding(.leading, CGFloat(heading.level - 1) * 18)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - 附件

/// 附件块：文件的图标、名字、大小。点一下用默认的 App 打开（App、脚本、安装包这类只在访达里显示）
struct FileBlock: View {
    @Environment(AppModel.self) private var model
    let block: NoteBlock
    @State private var hover = false
    @State private var size: Int64?
    @State private var missing = false

    var body: some View {
        let m = model.notes
        if block.text.isEmpty {
            Button { m.pickFile(after: block.id) } label: {
                Label(L("选择文件…"), systemImage: "paperclip")
                    .font(.uiCallout).foregroundStyle(Theme.ink3)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.overlay(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 8) {
                Image(nsImage: Self.icon(for: block.fileName)).resizable().frame(width: 20, height: 20)
                Text(verbatim: block.fileName).font(.geist(14.5, .medium)).foregroundStyle(missing ? Theme.ink3 : Theme.ink)
                    .lineLimit(1).truncationMode(.middle)
                if let size {
                    Text(verbatim: NoteAttachment.formattedSize(size)).font(.uiCaption).foregroundStyle(Theme.ink3)
                } else if missing {
                    Text(L("找不到文件")).font(.uiCaption).foregroundStyle(Theme.warn)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Theme.overlay(0.06) : Color.clear))
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture { m.openAttachment(block) }
            .contextMenu {
                Button(L("打开")) { m.openAttachment(block) }
                Button(L("在访达中显示")) { m.revealAttachment(block) }
            }
            .help(L("点一下打开（App、脚本、安装包这类只在访达里显示，不直接打开）"))
            .task(id: block.text) {
                if m.sample {
                    size = m.sampleFileSizes[block.text]
                    missing = size == nil
                    return
                }
                let path = m.store.resolve(block.text)
                let s = await Task.detached { NoteAttachment.size(path) }.value
                size = s
                missing = s == nil
            }
        }
    }

    /// 按扩展名取系统的文件图标（不读文件本身）
    static func icon(for name: String) -> NSImage {
        let ext = (name as NSString).pathExtension
        let type = ext.isEmpty ? UTType.data : (UTType(filenameExtension: ext) ?? .data)
        return NSWorkspace.shared.icon(for: type)
    }
}

// MARK: - 反向链接

/// 页面最下面：哪些页面提到了这一页（点开就去那一页），可以收起
struct BacklinksSection: View {
    @Environment(AppModel.self) private var model
    let pageID: String
    @State private var expanded = true

    var body: some View {
        let m = model.notes
        let pages = m.library.backlinks(to: pageID)
        if !pages.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                        Text(L("反向链接 · \(pages.count)")).font(.uiCaption.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.ink3)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? L("收起") : L("展开"))
                if expanded {
                    ForEach(pages.prefix(50), id: \.id) { p in
                        BacklinkRow(page: p, target: pageID) { m.open(p.id) }
                    }
                    if pages.count > 50 {
                        Text(L("还有 \(pages.count - 50) 个页面")).font(.uiCaption).foregroundStyle(Theme.ink4).padding(.leading, 8)
                    }
                }
            }
            .padding(.top, 14)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
    }
}

private struct BacklinkRow: View {
    let page: NotePage
    let target: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 8) {
                NoteIcon(page: page, size: 13)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: page.displayTitle).font(.geist(13.5, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                    let snippet = NoteMentions.snippet(in: page, mentioning: target)
                    if !snippet.isEmpty {
                        Text(verbatim: snippet).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hover ? Theme.overlay(0.05) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

// MARK: - 整块选中时的按键

/// 整块选中（Esc、⇧↑↓、⌘A）时没有文字框在打字：按键交给这个看不见的视图
struct SelectionKeyCatcher: NSViewRepresentable {
    let model: NotesModel

    func makeNSView(context: Context) -> SelectionKeyView {
        let v = SelectionKeyView()
        v.model = model
        model.selectionKeyView = v
        return v
    }

    func updateNSView(_ v: SelectionKeyView, context: Context) {
        v.model = model
        if model.selectionKeyView !== v { model.selectionKeyView = v }
    }
}

/// Esc 取消、↑↓ 换一块、⇧↑↓ 多选、回车编辑、删除键删掉、Tab / ⇧Tab 缩进、⌘C / ⌘X / ⌘V / ⌘D / ⌘A / ⌘Z、⌥⌘↑↓ 移动、⌃⌘0…8 换种类
final class SelectionKeyView: NSView {
    weak var model: NotesModel?

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        // 点了别的地方（文字框、标题）：不再选中
        model?.clearBlockSelection()
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard let m = model, !m.selectedBlocks.isEmpty else { return super.keyDown(with: event) }
        let shift = event.modifierFlags.contains(.shift)
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 53:                                                   // Esc
            m.clearBlockSelection()
            window?.makeFirstResponder(nil)
        case 126: shift ? m.extendBlockSelection(up: true) : m.moveBlockSelection(up: true)       // ↑
        case 125: shift ? m.extendBlockSelection(up: false) : m.moveBlockSelection(up: false)     // ↓
        case 36, 76: m.editSelectedBlock()                         // 回车
        case 51, 117: m.deleteSelectedBlocks()                     // 删除键
        case 48: m.indentSelectedBlocks(outdent: shift)            // Tab
        default: break                                             // 别的字不管（不响）
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let m = model, window?.firstResponder === self, !m.selectedBlocks.isEmpty else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, key) {
        case ([.command], "c"): m.copySelectedBlocks(); return true
        case ([.command], "x"): m.cutSelectedBlocks(); return true
        case ([.command], "v"): m.pasteAfterSelection(); return true
        case ([.command], "d"): m.duplicateSelectedBlocks(); return true
        case ([.command], "a"): m.selectAllBlocks(); return true
        case ([.command], "z"): m.undo(); m.refreshSelection(); return true
        case ([.command, .shift], "z"): m.redo(); m.refreshSelection(); return true
        default: break
        }
        if flags == [.command, .option], event.keyCode == 126 || event.keyCode == 125 {
            m.moveSelectedBlocks(up: event.keyCode == 126)
            return true
        }
        if flags == [.command, .control], let kind = BlockShortcuts.kind(for: event) {
            m.convertSelectedBlocks(to: kind)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // 菜单栏“编辑”里的拷贝、剪切、粘贴、全选
    @objc func copy(_ sender: Any?) { model?.copySelectedBlocks() }
    @objc func cut(_ sender: Any?) { model?.cutSelectedBlocks() }
    @objc func paste(_ sender: Any?) { model?.pasteAfterSelection() }
    @objc override func selectAll(_ sender: Any?) { model?.selectAllBlocks() }
}
