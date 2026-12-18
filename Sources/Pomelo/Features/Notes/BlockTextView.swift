import AppKit
import PomeloCore
import SwiftUI

/// 一块的文字框。用 NSTextView 自己管按键：
/// - 回车分块（代码块里是换行，Shift+回车是块内换行）、在最前面按删除键合并到上一块、↑↓ 在第一 / 最后一行时换块
/// - Tab / Shift+Tab 缩进；⌥⌘↑↓ 上下移动这一块；⌘回车 勾选待办 / 展开折叠块
/// - 斜杠菜单（打“/”弹出，↑↓ 选、回车确认、Esc 关）；行首打 “# ”“- ”“[] ”“> ”“```”“---” 直接变成对应的块
/// - ⌘B 粗体、⌘I 斜体、⌘E 代码、⌘⇧X 删除线、⌘K 链接（写成 Markdown 记号，记号显示得淡一些）；⌘点链接打开
/// - 粘贴多行文字变成多个块，粘贴图片变成图片块
/// 中文输入法正在组字时不碰文字（不然拼音会被打断）
struct BlockTextView: NSViewRepresentable {
    let model: NotesModel
    let block: NoteBlock
    /// 这一块的光标请求（变了才会调用 updateNSView）
    let focusToken: UUID?
    var placeholder: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> BlockNSTextView {
        let tv = BlockNSTextView(usingTextLayoutManager: false)
        tv.coordinator = context.coordinator
        tv.delegate = context.coordinator
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.textContainerInset = .zero
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.focusRingType = .none
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = block.kind != .code
        tv.smartInsertDeleteEnabled = false
        tv.usesFindBar = false
        tv.blockID = block.id
        tv.kind = block.kind
        tv.checked = block.checked
        tv.placeholder = placeholder
        tv.string = block.text
        context.coordinator.restyle(tv)
        context.coordinator.consumeFocus(tv)
        return tv
    }

    func updateNSView(_ tv: BlockNSTextView, context: Context) {
        context.coordinator.parent = self
        tv.placeholder = placeholder
        let kindChanged = tv.kind != block.kind || tv.checked != block.checked
        tv.blockID = block.id
        tv.kind = block.kind
        tv.checked = block.checked
        if !tv.hasMarkedText(), tv.string != block.text {
            // 文字被别处改了（分块、合并、撤销……）：换掉，光标尽量留在原处
            let sel = tv.selectedRange()
            tv.string = block.text
            tv.blockUndo.removeAllActions()
            let len = (block.text as NSString).length
            tv.setSelectedRange(NSRange(location: min(sel.location, len), length: 0))
            context.coordinator.restyle(tv)
        } else if kindChanged {
            context.coordinator.restyle(tv)
        }
        tv.isContinuousSpellCheckingEnabled = block.kind != .code
        tv.needsDisplay = true
        context.coordinator.consumeFocus(tv)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: BlockNSTextView, context: Context) -> CGSize? {
        let width = max(40, proposal.width ?? 400)
        return CGSize(width: width, height: tv.height(for: width))
    }

    // MARK: 样式

    static func baseFont(_ kind: NoteBlockKind) -> NSFont {
        switch kind {
        case .heading1: return font(26, .bold)
        case .heading2: return font(21, .semibold)
        case .heading3: return font(17, .semibold)
        case .code: return mono(12.5)
        default: return font(14.5, .regular)
        }
    }

    static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        if PomeloFonts.available {
            let d = NSFontDescriptor(fontAttributes: [.family: "Geist", .traits: [NSFontDescriptor.TraitKey.weight: weight]])
            if let f = NSFont(descriptor: d, size: size), f.familyName == "Geist" { return f }
        }
        return .systemFont(ofSize: size, weight: weight)
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
        if PomeloFonts.available {
            let d = NSFontDescriptor(fontAttributes: [.family: "Geist Mono", .traits: [NSFontDescriptor.TraitKey.weight: weight]])
            if let f = NSFont(descriptor: d, size: size), f.familyName == "Geist Mono" { return f }
        }
        return .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func paragraphStyle(_ kind: NoteBlockKind) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = kind == .code ? 2 : 3.5
        return p
    }

    /// ==高亮== 的底色：浅色界面是淡黄，深色界面是暗一些的黄
    static let highlight = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.55, green: 0.45, blue: 0.12, alpha: 0.55) : NSColor(srgbRed: 1, green: 0.88, blue: 0.4, alpha: 0.55)
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: BlockTextView
        var model: NotesModel { parent.model }

        init(_ parent: BlockTextView) { self.parent = parent }

        /// 有这一块的光标请求：拿焦点、放光标
        func consumeFocus(_ tv: BlockNSTextView) {
            guard let req = model.focusRequest, req.block == tv.blockID else { return }
            DispatchQueue.main.async { [weak tv, weak model] in
                guard let tv, let model, model.focusRequest == req, let window = tv.window else { return }
                window.makeFirstResponder(tv)
                let len = (tv.string as NSString).length
                tv.setSelectedRange(NSRange(location: min(req.location ?? len, len), length: 0))
                model.focusRequest = nil
            }
        }

        /// 按块的种类和行内 Markdown 上样式（记号淡一些，代码块不认行内样式）
        func restyle(_ tv: BlockNSTextView) {
            guard let storage = tv.textStorage, !tv.hasMarkedText() else { return }
            let kind = tv.kind
            let base = BlockTextView.baseFont(kind)
            var attrs: [NSAttributedString.Key: Any] = [
                .font: base, .foregroundColor: NSColor.labelColor, .paragraphStyle: BlockTextView.paragraphStyle(kind),
            ]
            if kind == .todo, tv.checked {
                attrs[.foregroundColor] = NSColor.tertiaryLabelColor
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            let full = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.setAttributes(attrs, range: full)
            if kind != .code {
                for span in NoteInline.spans(in: tv.string) {
                    switch span.style {
                    case .bold:
                        storage.addAttribute(.font, value: NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask), range: span.content)
                    case .italic:
                        storage.addAttribute(.obliqueness, value: 0.18, range: span.content)
                    case .code:
                        storage.addAttribute(.font, value: BlockTextView.mono(base.pointSize * 0.88), range: span.content)
                        storage.addAttribute(.foregroundColor, value: NSColor.systemPink, range: span.content)
                        storage.addAttribute(.backgroundColor, value: NSColor.labelColor.withAlphaComponent(0.07), range: span.range)
                    case .strike:
                        storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
                    case .highlight:
                        storage.addAttribute(.backgroundColor, value: BlockTextView.highlight, range: span.content)
                    case .link:
                        storage.addAttribute(.foregroundColor, value: NSColor(Theme.accent), range: span.content)
                        storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
                    }
                    for m in span.markers where NSMaxRange(m) <= storage.length {
                        storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: m)
                    }
                }
            }
            storage.endEditing()
            tv.typingAttributes = attrs
        }

        // MARK: 打字

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? BlockNSTextView, !tv.hasMarkedText() else { return }
            let id = tv.blockID
            let text = tv.string
            let caret = tv.selectedRange().location
            // 行首的 Markdown 写法：变成对应的块
            if tv.kind == .paragraph, let shortcut = Self.shortcut(text, caret: caret) {
                applyShortcut(shortcut, id: id, text: text)
                return
            }
            model.setText(id, text)
            updateSlash(tv, text: text, caret: caret)
            restyle(tv)
            tv.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? BlockNSTextView, let s = model.slash, s.block == tv.blockID else { return }
            let caret = tv.selectedRange().location
            if caret <= s.anchor { model.slash = nil }
        }

        struct Shortcut {
            var kind: NoteBlockKind
            var length: Int
            var checked = false
        }

        /// 刚在行首打完的 Markdown 写法（光标正好在记号后面）
        static func shortcut(_ text: String, caret: Int) -> Shortcut? {
            let table: [(String, NoteBlockKind, Bool)] = [
                ("### ", .heading3, false), ("## ", .heading2, false), ("# ", .heading1, false),
                ("- [ ] ", .todo, false), ("- [x] ", .todo, true), ("[] ", .todo, false), ("[ ] ", .todo, false), ("[x] ", .todo, true),
                ("- ", .bullet, false), ("* ", .bullet, false), ("+ ", .bullet, false), ("> ", .quote, false), ("```", .code, false),
                ("---", .divider, false), ("》 ", .quote, false), ("、 ", .bullet, false),  // l10n:keep 中文标点的写法
            ]
            for (prefix, kind, checked) in table where text.hasPrefix(prefix) {
                let len = (prefix as NSString).length
                guard caret == len else { continue }
                // 代码和分隔线：要整块只有这几个字
                if (kind == .code || kind == .divider), text != prefix { continue }
                return Shortcut(kind: kind, length: len, checked: checked)
            }
            // “1. ”“2. ”……
            if let m = text.range(of: #"^\d{1,3}[.)] "#, options: .regularExpression) {
                let len = (String(text[m]) as NSString).length
                if caret == len { return Shortcut(kind: .numbered, length: len) }
            }
            return nil
        }

        private func applyShortcut(_ s: Shortcut, id: String, text: String) {
            guard let i = model.index(of: id) else { return }
            model.slash = nil
            let rest = (text as NSString).substring(from: s.length)
            model.mutateBlocks { blocks in
                blocks[i].kind = s.kind
                blocks[i].text = s.kind == .divider ? "" : rest
                blocks[i].checked = s.checked
            }
            if s.kind == .divider {
                model.insertBlock(after: id)
            } else {
                model.focusRequest = NotesModel.FocusRequest(block: id, location: 0)
            }
        }

        /// 弹斜杠菜单的字：中文输入法下按 / 键打出来的是“、”
        static let slashTriggers: Set<String> = ["/", "、"]  // l10n:keep 按键打出来的字

        /// 斜杠菜单：刚打了“/”（在行首或空格后面）就弹出；接着打的字是搜索词；光标退到“/”前面、打了空格就关
        private func updateSlash(_ tv: BlockNSTextView, text: String, caret: Int) {
            let ns = text as NSString
            if var s = model.slash, s.block == tv.blockID {
                guard caret > s.anchor, s.anchor < ns.length, Self.slashTriggers.contains(ns.substring(with: NSRange(location: s.anchor, length: 1))) else {
                    model.slash = nil
                    return
                }
                let query = ns.substring(with: NSRange(location: s.anchor + 1, length: caret - s.anchor - 1))
                if query.contains(where: { $0 == " " || $0 == "\n" }) || query.count > 16 {
                    model.slash = nil
                    return
                }
                if query != s.query {
                    s.query = query
                    s.index = 0
                    model.slash = s
                }
                if model.slashItems.isEmpty, query.count > 3 { model.slash = nil }
                return
            }
            guard caret >= 1, caret <= ns.length, Self.slashTriggers.contains(ns.substring(with: NSRange(location: caret - 1, length: 1))) else { return }
            let before = caret >= 2 ? ns.substring(with: NSRange(location: caret - 2, length: 1)) : " "
            guard before == " " || before == "\n" || caret == 1, tv.kind != .code else { return }
            model.slash = NotesModel.SlashState(block: tv.blockID, anchor: caret - 1, query: "")
        }

        // MARK: 按键

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let tv = textView as? BlockNSTextView else { return false }
            let id = tv.blockID
            let sel = tv.selectedRange()
            // 斜杠菜单开着：↑↓ 选、回车 / Tab 确认、Esc 关
            if let s = model.slash, s.block == id {
                switch selector {
                case #selector(NSResponder.moveUp(_:)): model.moveSlash(-1); return true
                case #selector(NSResponder.moveDown(_:)): model.moveSlash(1); return true
                case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                    model.chooseSlash()
                    return true
                case #selector(NSResponder.cancelOperation(_:)):
                    model.slash = nil
                    return true
                default: break
                }
            }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                // 代码块里回车是换行；有选中的字先删掉再分
                if tv.kind == .code { return false }
                if sel.length > 0 { tv.insertText("", replacementRange: sel) }
                model.setText(id, tv.string)
                model.split(id, at: tv.selectedRange().location)
                return true
            case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                tv.insertText("\n", replacementRange: sel)
                return true
            case #selector(NSResponder.deleteBackward(_:)):
                guard sel.location == 0, sel.length == 0 else { return false }
                model.backspaceAtStart(id)
                return true
            case #selector(NSResponder.insertTab(_:)):
                if tv.kind == .code {
                    tv.insertText("  ", replacementRange: sel)
                    return true
                }
                model.indent(id)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                model.outdent(id)
                return true
            case #selector(NSResponder.moveUp(_:)):
                guard tv.caretOnFirstLine else { return false }
                model.focusNeighbor(of: id, up: true)
                return true
            case #selector(NSResponder.moveDown(_:)):
                guard tv.caretOnLastLine else { return false }
                model.focusNeighbor(of: id, up: false)
                return true
            case #selector(NSResponder.moveLeft(_:)):
                guard sel.location == 0, sel.length == 0 else { return false }
                model.focusNeighbor(of: id, up: true, atStart: false)
                return true
            case #selector(NSResponder.moveRight(_:)):
                guard sel.length == 0, sel.location == (tv.string as NSString).length else { return false }
                model.focusNeighbor(of: id, up: false, atStart: true)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                tv.window?.makeFirstResponder(nil)
                return true
            default:
                return false
            }
        }

        func textDidBeginEditing(_ notification: Notification) {}

        func textDidEndEditing(_ notification: Notification) {
            guard let tv = notification.object as? BlockNSTextView else { return }
            if model.slash?.block == tv.blockID { model.slash = nil }
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            (view as? BlockNSTextView)?.blockUndo
        }

        /// 行内样式快捷键
        func toggleStyle(_ style: NoteInline.Style, in tv: BlockNSTextView) {
            guard tv.kind != .code else { return }
            let (text, sel) = NoteInline.toggle(style, in: tv.string, selection: tv.selectedRange())
            let full = NSRange(location: 0, length: (tv.string as NSString).length)
            guard tv.shouldChangeText(in: full, replacementString: text) else { return }
            tv.textStorage?.replaceCharacters(in: full, with: text)
            tv.didChangeText()
            tv.setSelectedRange(sel)
        }

        /// ⌘点链接：网页用浏览器打开，notes://页面 在这里打开
        func openLink(at index: Int, in tv: BlockNSTextView) -> Bool {
            for span in NoteInline.spans(in: tv.string) where span.style == .link && NSLocationInRange(index, span.range) {
                guard let url = span.url else { return false }
                if url.hasPrefix("notes://") {
                    model.open(String(url.dropFirst("notes://".count)))
                } else if let u = URL(string: url), let scheme = u.scheme, ["http", "https", "mailto", "dafeiyu"].contains(scheme.lowercased()) {
                    NSWorkspace.shared.open(u)
                }
                return true
            }
            return false
        }

        func paste(into tv: BlockNSTextView) -> Bool {
            let pb = NSPasteboard.general
            // 图片（截图、从别处复制的图）
            if pb.string(forType: .string) == nil, let data = pb.data(forType: .png) ?? pb.data(forType: .tiff).flatMap({ NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }) {
                model.insertImage(data: data, name: L("粘贴的图片") + ".png", after: tv.blockID)
                return true
            }
            // 多行文字：按 Markdown 拆成多个块
            guard tv.kind != .code, let s = pb.string(forType: .string), s.contains("\n") else { return false }
            let sel = tv.selectedRange()
            if sel.length > 0 { tv.insertText("", replacementRange: sel) }
            model.setText(tv.blockID, tv.string)
            model.pasteBlocks(s, into: tv.blockID, at: tv.selectedRange().location)
            return true
        }
    }
}

/// 块的 NSTextView：自己的撤销（和别的块分开）、占位字、量高度、几个快捷键
final class BlockNSTextView: NSTextView {
    weak var coordinator: BlockTextView.Coordinator?
    var blockID = ""
    var kind: NoteBlockKind = .paragraph
    var checked = false
    var placeholder = ""
    let blockUndo = UndoManager()

    override var undoManager: UndoManager? { blockUndo }

    /// 文字框按宽度量出来的高度（空的时候是一行的高度）
    func height(for width: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return 22 }
        if abs(tc.containerSize.width - width) > 0.5 { tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude) }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc).height
        let font = BlockTextView.baseFont(kind)
        let line = lm.defaultLineHeight(for: font) + BlockTextView.paragraphStyle(kind).lineSpacing
        return ceil(max(used, line))
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, let c = coordinator { c.model.focusedBlock = blockID }
        needsDisplay = true
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        needsDisplay = true
        return ok
    }

    private var isFocused: Bool { window?.firstResponder === self }

    // 占位字：空的时候。正文只在有光标时显示（不然满页都是“输入 /……”）
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty, kind != .paragraph || isFocused else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: BlockTextView.baseFont(kind), .foregroundColor: NSColor.tertiaryLabelColor]
        (placeholder as NSString).draw(at: NSPoint(x: 0, y: 0), withAttributes: attrs)
    }

    /// 光标在第一行
    var caretOnFirstLine: Bool {
        let sel = selectedRange()
        guard sel.length == 0, let lm = layoutManager, !string.isEmpty else { return true }
        let len = (string as NSString).length
        if sel.location == len, string.hasSuffix("\n") { return false }
        let glyph = lm.glyphIndexForCharacter(at: min(sel.location, len - 1))
        let caret = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let first = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        return caret.minY <= first.minY + 0.5
    }

    /// 光标在最后一行
    var caretOnLastLine: Bool {
        let sel = selectedRange()
        guard sel.length == 0, let lm = layoutManager, !string.isEmpty else { return true }
        let len = (string as NSString).length
        if sel.location == len { return true }
        let glyph = lm.glyphIndexForCharacter(at: sel.location)
        let caret = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let last = lm.lineFragmentRect(forGlyphAt: max(0, lm.numberOfGlyphs - 1), effectiveRange: nil)
        if string.hasSuffix("\n") { return false }
        return caret.minY >= last.minY - 0.5
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, let c = coordinator else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (flags, key) {
        case ([.command], "b"): c.toggleStyle(.bold, in: self); return true
        case ([.command], "i"): c.toggleStyle(.italic, in: self); return true
        case ([.command], "e"): c.toggleStyle(.code, in: self); return true
        case ([.command], "k"): c.toggleStyle(.link, in: self); return true
        case ([.command, .shift], "x"): c.toggleStyle(.strike, in: self); return true
        case ([.command], "z"):
            if blockUndo.canUndo { blockUndo.undo() } else { c.model.undo() }
            return true
        case ([.command, .shift], "z"):
            if blockUndo.canRedo { blockUndo.redo() } else { c.model.redo() }
            return true
        case ([.command], "d"): c.model.duplicateBlock(blockID); return true
        case ([.command], "\r"):
            if kind == .todo { c.model.toggleChecked(blockID) } else if kind == .toggle { c.model.toggleCollapsed(blockID) }
            return true
        default: break
        }
        if flags == [.command, .option] {
            if event.keyCode == 126 { c.model.move(blockID, up: true); return true }      // ↑
            if event.keyCode == 125 { c.model.move(blockID, up: false); return true }     // ↓
        }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        if coordinator?.paste(into: self) == true { return }
        pasteAsPlainText(sender)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), let c = coordinator {
            let point = convert(event.locationInWindow, from: nil)
            let index = characterIndexForInsertion(at: point)
            if c.openLink(at: index, in: self) { return }
        }
        super.mouseDown(with: event)
    }
}
