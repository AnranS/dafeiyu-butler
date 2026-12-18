import AppKit
import PomeloCore
import SwiftUI

/// 一块的文字框。用 NSTextView 自己管按键：
/// - 回车分块（代码块里是换行，Shift+回车是块内换行）、在最前面按删除键合并到上一块、↑↓ 在第一 / 最后一行时换块
/// - Tab / Shift+Tab 缩进；⌥⌘↑↓ 上下移动这一块；⌘回车 勾选待办 / 展开折叠块
/// - 斜杠菜单（打“/”弹出，↑↓ 选、回车确认、Esc 关）；行首打 “# ”“- ”“[] ”“> ”“```”“---” 直接变成对应的块
/// - ⌘B 粗体、⌘I 斜体、⌘E 代码、⌘⇧X 删除线、⌘K 链接（写成 Markdown 记号，记号显示得淡一些）；⌘点链接打开
/// - 粘贴多行文字变成多个块，粘贴图片变成图片块
/// - Esc 整块选中这一块（接着 ↑↓ 换一块、⇧↑↓ 多选几块）；⌘A 按第二次选中整页的块；⇧点另一块选中中间所有的块
/// - ⌃⌘0…8 换种类（正文、一二三级标题、待办、项目符号、编号、折叠块、代码）；⌘⇧H 高亮
/// - 打 [[ 或 @ 弹出选页面的框。提到的页面显示成图标 + 标题：点一下打开，光标不进到里面，删除时整个删
/// - 表格的一格也是它（cell 不是 nil）：Tab / ⇧Tab 换格、回车去下一行、方向键走到边上换格
/// 中文输入法正在组字时不碰文字（不然拼音会被打断）
struct BlockTextView: NSViewRepresentable {
    let model: NotesModel
    let block: NoteBlock
    /// 这一块的光标请求（变了才会调用 updateNSView）
    let focusToken: UUID?
    var placeholder: String
    /// 表格的哪一格（nil：普通的块）
    var cell: NotesModel.TableCell? = nil
    /// 那一格的字
    var cellText = ""
    /// 标题行的格子：字粗一些
    var bold = false

    private var text: String { cell == nil ? block.text : cellText }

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
        tv.cell = cell
        tv.kind = block.kind
        tv.checked = block.checked
        tv.color = block.color
        tv.bold = bold
        tv.placeholder = placeholder
        tv.string = text
        context.coordinator.restyle(tv)
        context.coordinator.consumeFocus(tv)
        return tv
    }

    func updateNSView(_ tv: BlockNSTextView, context: Context) {
        context.coordinator.parent = self
        tv.placeholder = placeholder
        let styleChanged = tv.kind != block.kind || tv.checked != block.checked || tv.color != block.color || tv.bold != bold
        tv.blockID = block.id
        tv.cell = cell
        tv.kind = block.kind
        tv.checked = block.checked
        tv.color = block.color
        tv.bold = bold
        let text = self.text
        // 表格的格子存进去时前后的空格会去掉：正在打的“你好 ”和存着的“你好”算一样（不然打不了空格）
        let shown = cell == nil ? tv.string : tv.string.trimmingCharacters(in: .whitespaces)
        if !tv.hasMarkedText(), shown != text {
            // 文字被别处改了（分块、合并、撤销……）：换掉，光标尽量留在原处（换的时候光标跳动不算用户挪了光标）
            let sel = tv.selectedRange()
            tv.syncing = true
            tv.string = text
            tv.blockUndo.removeAllActions()
            let len = (text as NSString).length
            tv.setSelectedRange(NSRange(location: min(sel.location, len), length: 0))
            tv.syncing = false
            context.coordinator.restyle(tv)
        } else if styleChanged {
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
        case .table: return font(14, .regular)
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
        /// 最近一次改的字（看 [[ 和 @ 是不是刚打的）
        private var lastEdit: (range: NSRange, text: String)?

        init(_ parent: BlockTextView) { self.parent = parent }

        /// 有这一块（这一格）的光标请求：拿焦点、放光标
        func consumeFocus(_ tv: BlockNSTextView) {
            guard let req = model.focusRequest, req.block == tv.blockID, req.cell == tv.cell else { return }
            DispatchQueue.main.async { [weak tv, weak model] in
                guard let tv, let model, model.focusRequest == req, let window = tv.window else { return }
                window.makeFirstResponder(tv)
                let len = (tv.string as NSString).length
                tv.setSelectedRange(NSRange(location: min(req.location ?? len, len), length: 0))
                model.focusRequest = nil
                // 斜杠菜单里选了“提到页面”：选页面的框放在 @ 下面
                if var s = model.mention, s.block == tv.blockID, s.cell == tv.cell, s.caret == .zero {
                    s.caret = tv.caretPoint(at: s.anchor)
                    model.mention = s
                }
            }
        }

        /// 按块的种类和行内 Markdown 上样式（记号淡一些，代码块不认行内样式）
        func restyle(_ tv: BlockNSTextView) {
            guard let storage = tv.textStorage, !tv.hasMarkedText() else { return }
            let kind = tv.kind
            var base = BlockTextView.baseFont(kind)
            if tv.bold { base = BlockTextView.font(base.pointSize, .semibold) }
            // 块的文字颜色（背景色在外面画）
            let ink = tv.color.flatMap { $0.background ? nil : BlockColors.nsColor($0) } ?? NSColor.labelColor
            var attrs: [NSAttributedString.Key: Any] = [
                .font: base, .foregroundColor: ink, .paragraphStyle: BlockTextView.paragraphStyle(kind),
            ]
            if kind == .todo, tv.checked {
                attrs[.foregroundColor] = NSColor.tertiaryLabelColor
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
            let full = NSRange(location: 0, length: storage.length)
            var mentions: [BlockNSTextView.Mention] = []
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
                    if span.style == .link, let url = span.url, url.hasPrefix("notes://") {
                        mentions.append(BlockNSTextView.Mention(range: span.range, label: span.content, id: String(url.dropFirst("notes://".count))))
                    }
                }
                for m in mentions { styleMention(m, in: storage, base: base, ink: attrs[.foregroundColor] as? NSColor ?? ink) }
            }
            storage.endEditing()
            tv.mentions = mentions
            tv.baseAttributes = attrs
            tv.typingAttributes = attrs
        }

        /// 提到的页面：[ 让出放图标的位置（图标在 draw 里画），](notes://…) 缩到看不见，标题加一条淡的下划线
        private func styleMention(_ m: BlockNSTextView.Mention, in storage: NSTextStorage, base: NSFont, ink: NSColor) {
            guard NSMaxRange(m.range) <= storage.length, m.label.length > 0 else { return }
            let exists = model.editing?.id == m.id || model.library[m.id] != nil
            let open = NSRange(location: m.range.location, length: 1)
            let close = NSRange(location: NSMaxRange(m.label), length: NSMaxRange(m.range) - NSMaxRange(m.label))
            let bracket = ("[" as NSString).size(withAttributes: [.font: base]).width
            storage.addAttributes([.foregroundColor: NSColor.clear, .kern: BlockNSTextView.iconWidth(base) - bracket, .dfyHidden: true], range: open)
            storage.addAttributes([.font: BlockNSTextView.hiddenFont, .foregroundColor: NSColor.clear, .dfyHidden: true], range: close)
            storage.removeAttribute(.underlineStyle, range: m.label)
            var label: [NSAttributedString.Key: Any] = [
                .foregroundColor: exists ? ink : NSColor.tertiaryLabelColor,
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .underlineColor: NSColor.tertiaryLabelColor,
            ]
            if !exists { label[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if base.pointSize < 16 { label[.font] = BlockTextView.font(base.pointSize, .medium) }
            storage.addAttributes(label, range: m.label)
        }

        // MARK: 打字

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            lastEdit = (range, replacementString ?? "")
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? BlockNSTextView, !tv.hasMarkedText() else { return }
            let id = tv.blockID
            let text = tv.string
            let caret = tv.selectedRange().location
            if let cell = tv.cell {
                model.setCell(id, cell, text)
            } else {
                // 行首的 Markdown 写法：变成对应的块
                if tv.kind == .paragraph, let shortcut = Self.shortcut(text, caret: caret) {
                    applyShortcut(shortcut, id: id, text: text)
                    return
                }
                model.setText(id, text)
                updateSlash(tv, text: text, caret: caret)
            }
            restyle(tv)
            updateMention(tv, text: text, caret: caret)
            tv.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? BlockNSTextView, !tv.syncing else { return }
            let caret = tv.selectedRange().location
            if let s = model.slash, s.block == tv.blockID, tv.cell == nil, caret <= s.anchor { model.slash = nil }
            if let s = model.mention, s.block == tv.blockID, s.cell == tv.cell, caret < s.anchor + s.trigger { model.mention = nil }
        }

        /// 光标不进到提到的页面里面：落在里面就挪到它前面或后面
        func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange,
                      toCharacterRange new: NSRange) -> NSRange {
            guard let tv = textView as? BlockNSTextView, !tv.mentions.isEmpty else { return new }
            return tv.snapped(new, from: old)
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
            model.mention = nil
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

        /// 弹选页面的框的字：@（中文输入法下是全角的 ＠）、[[（中文输入法下是【【）
        static let mentionAt: Set<String> = ["@", "＠"]  // l10n:keep 按键打出来的字
        static let mentionBrackets: Set<String> = ["[[", "【【"]  // l10n:keep 按键打出来的字

        static func isMentionTrigger(_ ns: NSString, at location: Int, length: Int) -> Bool {
            guard location >= 0, location + length <= ns.length else { return false }
            let s = ns.substring(with: NSRange(location: location, length: length))
            return length == 1 ? mentionAt.contains(s) : mentionBrackets.contains(s)
        }

        /// 选页面的框：刚打了 [[ 或 @（@ 前面不是字母数字，邮箱地址不算）就弹出；接着打的字是搜索词；
        /// 光标退到前面、换行、打了 ]] 就关
        private func updateMention(_ tv: BlockNSTextView, text: String, caret: Int) {
            let ns = text as NSString
            let edit = lastEdit
            lastEdit = nil
            if var s = model.mention, s.block == tv.blockID, s.cell == tv.cell {
                let start = s.anchor + s.trigger
                guard start <= ns.length, caret >= start, Self.isMentionTrigger(ns, at: s.anchor, length: s.trigger) else {
                    model.mention = nil
                    return
                }
                let query = ns.substring(with: NSRange(location: start, length: caret - start))
                if query.contains(where: { $0 == "\n" || $0 == "]" || $0 == "】" }) || (query as NSString).length > 40
                    || (s.trigger == 1 && query.hasPrefix(" ")) {
                    model.mention = nil
                    return
                }
                guard query != s.query else { return }
                s.query = query
                s.index = 0
                model.mention = s
                // @ 后面打的字对不上任何页面、又打了空格：不是要提到页面
                if s.trigger == 1, query.hasSuffix(" "), model.mentionItems.allSatisfy(\.isNew) { model.mention = nil }
                return
            }
            guard tv.kind != .code, let edit, caret >= 1, caret <= ns.length else { return }
            if Self.mentionAt.contains(edit.text), Self.isMentionTrigger(ns, at: caret - 1, length: 1) {
                if caret >= 2, let u = UnicodeScalar(ns.character(at: caret - 2)), u.isASCII,
                   CharacterSet.alphanumerics.contains(u) { return }
                openMention(tv, anchor: caret - 1, trigger: 1)
            } else if edit.text == "[" || edit.text == "【", caret >= 2, Self.isMentionTrigger(ns, at: caret - 2, length: 2) {  // l10n:keep 按键打出来的字
                openMention(tv, anchor: caret - 2, trigger: 2)
            }
        }

        private func openMention(_ tv: BlockNSTextView, anchor: Int, trigger: Int) {
            model.slash = nil
            model.mention = NotesModel.MentionState(block: tv.blockID, cell: tv.cell, anchor: anchor, trigger: trigger, query: "",
                                                    caret: tv.caretPoint(at: anchor))
        }

        // MARK: 按键

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard let tv = textView as? BlockNSTextView else { return false }
            let id = tv.blockID
            let sel = tv.selectedRange()
            // 选页面的框开着：↑↓ 选、回车 / Tab 确认、Esc 关
            if let s = model.mention, s.block == id, s.cell == tv.cell {
                switch selector {
                case #selector(NSResponder.moveUp(_:)): model.moveMention(-1); return true
                case #selector(NSResponder.moveDown(_:)): model.moveMention(1); return true
                case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                    model.chooseMention()
                    return true
                case #selector(NSResponder.cancelOperation(_:)):
                    model.mention = nil
                    return true
                default: break
                }
            }
            // 斜杠菜单开着：↑↓ 选、回车 / Tab 确认、Esc 关
            if let s = model.slash, s.block == id, tv.cell == nil {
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
            // 提到的页面：紧挨着按删除键，整个删掉
            if sel.length == 0 {
                if selector == #selector(NSResponder.deleteBackward(_:)), let m = tv.mentions.first(where: { NSMaxRange($0.range) == sel.location }) {
                    tv.insertText("", replacementRange: m.range)
                    return true
                }
                if selector == #selector(NSResponder.deleteForward(_:)), let m = tv.mentions.first(where: { $0.range.location == sel.location }) {
                    tv.insertText("", replacementRange: m.range)
                    return true
                }
            }
            if let cell = tv.cell { return cellCommand(tv, cell: cell, selector) }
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
            case #selector(NSResponder.moveUpAndModifySelection(_:)):
                // 字已经选到最前面还往上：变成整块选中（这一块和上一块）
                let len = (tv.string as NSString).length
                guard sel.location == 0, sel.length == 0 || sel.length == len, let prev = neighbor(of: id, up: true) else { return false }
                model.selectBlocks(anchor: id, head: prev)
                return true
            case #selector(NSResponder.moveDownAndModifySelection(_:)):
                let len = (tv.string as NSString).length
                guard NSMaxRange(sel) == len, sel.length == 0 || sel.location == 0, let next = neighbor(of: id, up: false) else { return false }
                model.selectBlocks(anchor: id, head: next)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                // Esc：整块选中这一块（再按一次 Esc 取消）
                model.selectBlock(id)
                return true
            default:
                return false
            }
        }

        /// 表格的一格里的按键
        private func cellCommand(_ tv: BlockNSTextView, cell: NotesModel.TableCell, _ selector: Selector) -> Bool {
            let id = tv.blockID
            let sel = tv.selectedRange()
            let len = (tv.string as NSString).length
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                model.moveCell(id, from: cell, .down)
                return true
            case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                tv.insertText("\n", replacementRange: sel)
                return true
            case #selector(NSResponder.insertTab(_:)):
                model.moveCell(id, from: cell, .next)
                return true
            case #selector(NSResponder.insertBacktab(_:)):
                model.moveCell(id, from: cell, .previous)
                return true
            case #selector(NSResponder.moveUp(_:)):
                guard tv.caretOnFirstLine else { return false }
                model.moveCell(id, from: cell, .up)
                return true
            case #selector(NSResponder.moveDown(_:)):
                guard tv.caretOnLastLine else { return false }
                model.moveCell(id, from: cell, .down)
                return true
            case #selector(NSResponder.moveLeft(_:)):
                guard sel.location == 0, sel.length == 0 else { return false }
                model.moveCell(id, from: cell, .left)
                return true
            case #selector(NSResponder.moveRight(_:)):
                guard sel.length == 0, sel.location == len else { return false }
                model.moveCell(id, from: cell, .right)
                return true
            case #selector(NSResponder.deleteBackward(_:)):
                // 格子最前面按删除：不和别的格子合并
                return sel.location == 0 && sel.length == 0
            case #selector(NSResponder.cancelOperation(_:)):
                model.selectBlock(id)
                return true
            default:
                return false
            }
        }

        /// 上一块 / 下一块（看得见的）
        private func neighbor(of id: String, up: Bool) -> String? {
            let vis = model.visibleBlocks
            guard let i = vis.firstIndex(where: { $0.id == id }) else { return nil }
            let j = up ? i - 1 : i + 1
            return vis.indices.contains(j) ? vis[j].id : nil
        }

        func textDidBeginEditing(_ notification: Notification) {}

        func textDidEndEditing(_ notification: Notification) {
            guard let tv = notification.object as? BlockNSTextView else { return }
            if model.slash?.block == tv.blockID, tv.cell == nil { model.slash = nil }
            if let s = model.mention, s.block == tv.blockID, s.cell == tv.cell { model.mention = nil }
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

        /// ⌃⌘0…8：这一块换种类，光标留在原处
        func convert(_ tv: BlockNSTextView, to kind: NoteBlockKind) {
            guard tv.cell == nil, tv.kind.isText, kind != tv.kind else { return }
            let caret = tv.selectedRange().location
            model.setText(tv.blockID, tv.string)
            model.convert(tv.blockID, to: kind)
            model.focusRequest = NotesModel.FocusRequest(block: tv.blockID, location: caret)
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
            // 表格的格子里只粘纯文字
            guard tv.cell == nil else { return false }
            let pb = NSPasteboard.general
            // 从笔记里整块复制的（Markdown）：还是那些块
            if tv.kind != .code, let md = pb.string(forType: NotesModel.markdownType) {
                let parsed = NoteMarkdown.blocks(from: md)
                if parsed.count > 1 || parsed.first.map({ $0.kind != .paragraph || $0.indent > 0 || $0.color != nil }) == true {
                    let sel = tv.selectedRange()
                    if sel.length > 0 { tv.insertText("", replacementRange: sel) }
                    model.setText(tv.blockID, tv.string)
                    model.pasteBlocks(md, into: tv.blockID, at: tv.selectedRange().location)
                    return true
                }
            }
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

extension NSAttributedString.Key {
    /// 提到页面时藏起来的记号（[ 和 ](notes://…)）：在它后面打字不能沿用它的样式
    static let dfyHidden = NSAttributedString.Key("dfyHidden")
}

/// ⌃⌘0…8 换成哪种块
enum BlockShortcuts {
    static let kinds: [NoteBlockKind] = [.paragraph, .heading1, .heading2, .heading3, .todo, .bullet, .numbered, .toggle, .code]
    /// 0…8 的键位（不同键盘布局下数字键打出来的字不一样，用键位兜底）
    private static let digitKeyCodes: [UInt16] = [29, 18, 19, 20, 21, 23, 22, 26, 28]

    static func kind(for event: NSEvent) -> NoteBlockKind? {
        if let c = event.charactersIgnoringModifiers, c.count == 1, let d = Int(c), kinds.indices.contains(d) { return kinds[d] }
        return digitKeyCodes.firstIndex(of: event.keyCode).map { kinds[$0] }
    }

    /// 菜单里显示的数字
    static func digit(for kind: NoteBlockKind) -> String? { kinds.firstIndex(of: kind).map(String.init) }
}

/// 块的 NSTextView：自己的撤销（和别的块分开）、占位字、量高度、几个快捷键
final class BlockNSTextView: NSTextView {
    weak var coordinator: BlockTextView.Coordinator?
    var blockID = ""
    /// 表格的哪一格（nil：普通的块）
    var cell: NotesModel.TableCell?
    var kind: NoteBlockKind = .paragraph
    var checked = false
    var color: NoteBlockColor?
    var bold = false
    var placeholder = ""
    let blockUndo = UndoManager()
    /// 正在把模型里的字换进来（不是用户在打字、挪光标）
    var syncing = false

    /// 字里提到的页面
    struct Mention {
        /// 整段 [标题](notes://id)
        var range: NSRange
        /// 标题
        var label: NSRange
        var id: String
    }
    var mentions: [Mention] = []
    /// 没有行内样式时的字体、颜色
    var baseAttributes: [NSAttributedString.Key: Any] = [:]

    /// 提到的页面前面图标占的宽度
    static func iconWidth(_ font: NSFont) -> CGFloat { (font.pointSize * 1.45).rounded() }
    /// 藏起来的记号用的字号（几乎没有宽度）
    static let hiddenFont = NSFont.systemFont(ofSize: 0.1)

    override var undoManager: UndoManager? { blockUndo }

    // 光标在藏起来的记号后面打字：用正常的样式（不然打出来的字也看不见，中文输入法组字时尤其明显）
    override var typingAttributes: [NSAttributedString.Key: Any] {
        get { super.typingAttributes }
        set { super.typingAttributes = newValue[.dfyHidden] != nil && !baseAttributes.isEmpty ? baseAttributes : newValue }
    }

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

    /// 某个字所在那一行的左下角（选页面的框放在这下面）
    func caretPoint(at index: Int) -> CGPoint {
        guard let lm = layoutManager, let tc = textContainer else { return .zero }
        lm.ensureLayout(for: tc)
        let len = (string as NSString).length
        guard len > 0, lm.numberOfGlyphs > 0 else {
            return CGPoint(x: 0, y: lm.defaultLineHeight(for: BlockTextView.baseFont(kind)))
        }
        let g = lm.glyphIndexForCharacter(at: min(max(0, index), len - 1))
        let line = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let x = line.minX + lm.location(forGlyphAt: g).x
        return CGPoint(x: x + textContainerOrigin.x, y: line.maxY + textContainerOrigin.y)
    }

    /// 光标、选中的范围不切开提到的页面：光标往右走跳到它后面、往左走跳到前面，点在上面去近的那头；选中的一段盖住整个
    func snapped(_ new: NSRange, from old: NSRange) -> NSRange {
        var r = new
        for m in mentions {
            let lo = m.range.location, hi = NSMaxRange(m.range)
            if r.length == 0 {
                guard r.location > lo, r.location < hi else { continue }
                if old.length == 0, old.location <= lo, r.location > old.location {
                    r.location = hi
                } else if old.length == 0, old.location >= hi, r.location < old.location {
                    r.location = lo
                } else {
                    r.location = r.location < m.label.location + m.label.length / 2 ? lo : hi
                }
            } else {
                var a = r.location, b = NSMaxRange(r)
                if a > lo, a < hi { a = lo }
                if b > lo, b < hi { b = hi }
                r = NSRange(location: a, length: b - a)
            }
        }
        return r
    }

    /// 点的地方是不是提到的页面（图标或标题上）
    func mention(at point: NSPoint) -> Mention? {
        guard !mentions.isEmpty, let lm = layoutManager, let tc = textContainer else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = lm.glyphIndex(for: p, in: tc, fractionOfDistanceThroughGlyph: nil)
        guard glyph < lm.numberOfGlyphs, lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc).contains(p) else { return nil }
        let index = lm.characterIndexForGlyph(at: glyph)
        return mentions.first { NSLocationInRange(index, NSRange(location: $0.range.location, length: NSMaxRange($0.label) - $0.range.location)) }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, let c = coordinator {
            c.model.focusedBlock = blockID
            if !c.model.selectedBlocks.isEmpty { c.model.clearBlockSelection() }
        }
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
        drawMentionIcons()
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty, kind != .paragraph || isFocused else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: BlockTextView.baseFont(kind), .foregroundColor: NSColor.tertiaryLabelColor]
        (placeholder as NSString).draw(at: NSPoint(x: 0, y: 0), withAttributes: attrs)
    }

    /// 提到的页面前面画页面的图标（没设图标的是 📄，数据库是 🗂️）
    private func drawMentionIcons() {
        guard !mentions.isEmpty, let lm = layoutManager, let model = coordinator?.model else { return }
        let base = BlockTextView.baseFont(kind)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: (base.pointSize * 0.9).rounded())]
        let lineHeight = lm.defaultLineHeight(for: base)
        for m in mentions where NSMaxRange(m.range) <= (string as NSString).length {
            let g = lm.glyphIndexForCharacter(at: m.range.location)
            guard g < lm.numberOfGlyphs else { continue }
            let line = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let x = line.minX + lm.location(forGlyphAt: g).x + textContainerOrigin.x
            let page = model.editing?.id == m.id ? model.editing : model.library[m.id]
            let icon = (page?.meta.icon).flatMap { $0.isEmpty ? nil : $0 } ?? (page?.isDatabase == true ? "🗂️" : "📄")
            let s = icon as NSString
            let size = s.size(withAttributes: attrs)
            s.draw(at: NSPoint(x: x + 1, y: line.minY + textContainerOrigin.y + (lineHeight - size.height) / 2), withAttributes: attrs)
        }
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
        case ([.command, .shift], "h"): c.toggleStyle(.highlight, in: self); return true
        case ([.command], "z"):
            if blockUndo.canUndo { blockUndo.undo() } else { c.model.undo() }
            return true
        case ([.command, .shift], "z"):
            if blockUndo.canRedo { blockUndo.redo() } else { c.model.redo() }
            return true
        case ([.command], "d"): c.model.duplicateBlock(blockID); return true
        case ([.command], "a"):
            // 字已经全选了（或者是空的）再按 ⌘A：选中整页的块
            let len = (string as NSString).length
            if len == 0 || selectedRange() == NSRange(location: 0, length: len) {
                c.model.selectAllBlocks()
            } else {
                selectAll(nil)
            }
            return true
        case ([.command], "\r"):
            if cell != nil { return true }
            if kind == .todo {
                c.model.toggleChecked(blockID)
            } else if c.model.block(blockID)?.isCollapsible == true {
                c.model.toggleCollapsed(blockID)
            }
            return true
        default: break
        }
        if flags == [.command, .option] {
            if event.keyCode == 126 { c.model.move(blockID, up: true); return true }      // ↑
            if event.keyCode == 125 { c.model.move(blockID, up: false); return true }     // ↓
        }
        if flags == [.command, .control], let target = BlockShortcuts.kind(for: event) {
            if cell == nil { c.convert(self, to: target) } else { NSSound.beep() }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        if coordinator?.paste(into: self) == true { return }
        pasteAsPlainText(sender)
    }

    override func mouseDown(with event: NSEvent) {
        guard let c = coordinator else { return super.mouseDown(with: event) }
        // ⇧点另一块：整块选中从正在编辑的那块（或已经选中的块）到这一块
        if event.modifierFlags.contains(.shift), window?.firstResponder !== self {
            let from = (window?.firstResponder as? BlockNSTextView)?.blockID
            if from != blockID, from != nil || !c.model.selectedBlocks.isEmpty {
                c.model.extendBlockSelection(to: blockID, from: from)
                return
            }
        }
        let point = convert(event.locationInWindow, from: nil)
        // 点提到的页面：打开它
        if !event.modifierFlags.contains(.shift), let m = mention(at: point) {
            c.model.open(m.id)
            return
        }
        if event.modifierFlags.contains(.command) {
            let index = characterIndexForInsertion(at: point)
            if c.openLink(at: index, in: self) { return }
        }
        super.mouseDown(with: event)
    }

    /// 表格的格子：右键菜单前面加上加删行列
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let cell, let c = coordinator else { return menu }
        let items = BlockMenu.tableItems(block: blockID, cell: cell, model: c.model)
        for (i, item) in items.enumerated() { menu.insertItem(item, at: i) }
        menu.insertItem(.separator(), at: items.count)
        return menu
    }
}
