import AppKit
import PomeloCore
import SwiftUI

// 大画面：一个真的能打字的终端视图。
// - 点一下就能打字：按键直接送进窗格（回车、方向键、Ctrl 组合键直接送；字母、中文走输入法，拼音组字时字就显示在光标处）；
// - ⌘C 复制选中的字（拖动选择，双击选一个词，三击选一行），⌘V 粘贴（多行也行，程序要的话包上括号粘贴的标记）；
// - 滚轮、触控板、右边的滚动条往上翻历史（按需去 tmux 读，读过的记着），有新输出时停在原处；回到最底下就跟着走；
//   全屏程序（vim、less）里滚轮变成方向键，程序要鼠标事件时按鼠标事件送给它；
// - 视图多大，tmux 的窗口就改成多大（字号变了也跟着变），画面不会被缩小也不会留一大片空白。

/// 历史的缓存：从最早的一行历史数起第几行 → 这一行。按块（200 行）去读，读过的记着：
/// 历史只会在下面加行，所以记着的行一直有效；清空了（变少了）、宽度变了（tmux 重新折行）、到了上限（开始扔掉最早的行）才作废
@MainActor
final class TerminalScrollback {
    static let chunk = 200
    private(set) var historySize = 0
    private var width = 0
    private var rows: [Int: TerminalLine] = [:]
    private var inFlight = Set<Int>()
    private var failedAt: [Int: Date] = [:]
    private var generation = 0
    /// 读 tmux 的第 start 到第 end 行（负数）
    var fetch: ((_ start: Int, _ end: Int, _ done: @escaping (TmuxHistoryChunk?) -> Void) -> Void)?
    /// 读到了新的行（要重画）
    var changed: (() -> Void)?
    /// 作废了（选中的范围不再对得上）
    var invalidated: (() -> Void)?

    func reset() {
        rows.removeAll()
        inFlight.removeAll()
        failedAt.removeAll()
        generation += 1
    }

    func update(historySize: Int, width: Int, limit: Int) {
        let nearLimit = limit > 0 && historySize >= limit * 9 / 10
        if width != self.width || historySize < self.historySize || (nearLimit && historySize != self.historySize) {
            if !rows.isEmpty { invalidated?() }
            reset()
        }
        self.width = width
        self.historySize = historySize
    }

    func line(_ row: Int) -> TerminalLine? { rows[row] }

    /// 这几行还没有的话去读（按块）
    func need(_ range: Range<Int>) {
        guard let fetch, historySize > 0 else { return }
        let lo = max(0, range.lowerBound), hi = min(historySize, range.upperBound)
        guard lo < hi else { return }
        let now = Date()
        for c in (lo / Self.chunk)...((hi - 1) / Self.chunk) where !inFlight.contains(c) {
            if let t = failedAt[c], now.timeIntervalSince(t) < 0.25 { continue }
            let start = c * Self.chunk, end = min(historySize, start + Self.chunk)
            guard (start..<end).contains(where: { rows[$0] == nil }) else { continue }
            inFlight.insert(c)
            let gen = generation, h = historySize
            fetch(start - h, end - 1 - h) { [weak self] chunk in
                guard let self, gen == self.generation else { return }
                self.inFlight.remove(c)
                guard let chunk, chunk.width == self.width, chunk.historySize >= self.historySize else {
                    self.failedAt[c] = Date()
                    return
                }
                self.failedAt[c] = nil
                for (i, line) in chunk.lines.enumerated() { self.rows[chunk.firstRow + i] = line }
                if self.rows.count > 40_000 {
                    // 只留看着的地方附近的
                    let keep = (start - 15_000)...(start + 15_000)
                    self.rows = self.rows.filter { keep.contains($0.key) }
                }
                self.changed?()
            }
        }
    }
}

/// 格子上的一个位置：第几行（从最早的历史数起）、第几列的左边
struct TerminalGridPoint: Comparable {
    var row: Int
    var col: Int
    static func < (a: Self, b: Self) -> Bool { (a.row, a.col) < (b.row, b.col) }
}

@MainActor
final class TerminalCanvas: NSView, @preconcurrency NSTextInputClient, NSMenuItemValidation {
    // MARK: 外面给的
    var onInput: ((TmuxInput) -> Void)?
    var onBytes: (([UInt8]) -> Void)?
    var onPaste: ((String) -> Void)?
    var onResize: ((Int, Int) -> Void)?
    var onCopyAll: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var optionAsMeta = false
    /// ⇧回车当“换行不发送”（窗格里跑的是 Claude Code、Codex 这类智能体时）
    var shiftEnterNewline = false
    /// 窗格里的程序已经退出：不能打字
    var readOnly = false
    /// 出现在窗口里时自己拿到键盘
    var autofocus = true

    let scrollback = TerminalScrollback()
    private(set) var pane: String?
    private var screen: TerminalScreen?
    private var fonts = TerminalFonts.shared(name: "system", size: 13, lineHeight: 1.1)
    private var accent = NSColor.systemBlue

    private let pad = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 16)
    /// 离最上面（最早的历史）多远，单位是点
    private var offset: CGFloat = 0
    /// 停在最底下：有新输出就跟着走
    private var stick = true
    private var selection: (anchor: TerminalGridPoint, head: TerminalGridPoint)?
    /// 按什么单位选：一个个字（拖动）、按词（双击后拖动）、按行（三击后拖动）；按词、按行时记着最开始选中的那一段
    private enum SelectUnit { case char, word(TerminalGridPoint, TerminalGridPoint), line(Int) }
    private var selectUnit = SelectUnit.char
    private var draggingThumb: CGFloat?
    private var scrollbarHover = false
    private var autoscrollTimer: Timer?
    private var lastDragPoint: NSPoint = .zero
    private var wheelRemainder: CGFloat = 0
    private var fitWork: DispatchWorkItem?
    private var lastFit: (pane: String, cols: Int, rows: Int)?
    private var marked: String?
    private var active = false
    private var observers: [NSObjectProtocol] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        scrollback.changed = { [weak self] in self?.needsDisplay = true }
        scrollback.invalidated = { [weak self] in self?.selection = nil }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: 数据

    /// 换了窗格：历史、选中、滚动位置都重来
    func setPane(_ id: String) {
        guard id != pane else { return }
        pane = id
        screen = nil
        scrollback.reset()
        selection = nil
        marked = nil
        offset = 0
        stick = true
        lastFit = nil
        scheduleFit()
        if autofocus, window != nil { DispatchQueue.main.async { [weak self] in self?.takeFocus() } }
        needsDisplay = true
    }

    func setScreen(_ s: TerminalScreen?) {
        guard s != screen else { return }
        let wasAlternate = screen?.alternate ?? false
        screen = s
        if let s, s.width > 0 {
            scrollback.update(historySize: s.alternate ? scrollback.historySize : s.historySize, width: s.width, limit: s.historyLimit)
        }
        if let s, s.alternate != wasAlternate {
            stick = true
            selection = nil
        }
        if stick { offset = maxOffset } else { offset = min(offset, maxOffset) }
        needsDisplay = true
    }

    func setFonts(name: String, size: CGFloat, lineHeight: CGFloat) {
        let f = TerminalFonts.shared(name: name, size: size, lineHeight: lineHeight)
        guard f !== fonts else { return }
        // 换字号：按比例保持看着的那一行
        let row = offset / fonts.cellHeight
        fonts = f
        offset = stick ? maxOffset : min(maxOffset, row * f.cellHeight)
        resetCursorRects()
        window?.invalidateCursorRects(for: self)
        scheduleFit()
        needsDisplay = true
    }

    func setAccent(_ color: NSColor) {
        guard color != accent else { return }
        accent = color
        needsDisplay = true
    }

    private var historyRows: Int { screen.map { $0.alternate ? 0 : $0.historySize } ?? 0 }
    private var screenRows: Int { screen?.lines.count ?? 0 }
    private var totalRows: Int { historyRows + screenRows }
    private var viewportHeight: CGFloat { max(0, bounds.height - pad.top - pad.bottom) }
    /// 停在最底下时按整行对齐：最上面那行从顶上开始，不满一行的空余留在最下面（和别的终端一样，顶上不露半行字）
    private var maxOffset: CGFloat {
        let ch = fonts.cellHeight
        let content = CGFloat(totalRows) * ch
        guard content > viewportHeight else { return 0 }
        return content - max(ch, floor(viewportHeight / ch) * ch)
    }
    private var columns: Int { max(1, screen?.width ?? Int((bounds.width - pad.left - pad.right) / fonts.cellWidth)) }

    private func line(_ row: Int) -> TerminalLine? {
        guard let screen, row >= 0 else { return nil }
        if row < historyRows { return scrollback.line(row) }
        let i = row - historyRows
        return i < screen.lines.count ? screen.lines[i] : nil
    }

    // MARK: 大小跟着视图走

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed else { return }
        if stick { offset = maxOffset } else { offset = min(offset, maxOffset) }
        scheduleFit()
    }

    private func scheduleFit() {
        fitWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.fit() }
        fitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    /// 视图放得下几列几行，就让 tmux 的窗口变成多大
    private func fit() {
        guard let pane, bounds.width > 0, bounds.height > 0 else { return }
        let cols = Int((bounds.width - pad.left - pad.right) / fonts.cellWidth)
        let rows = Int((bounds.height - pad.top - pad.bottom) / fonts.cellHeight)
        guard cols >= 20, rows >= 5 else { return }
        if let f = lastFit, f.pane == pane, f.cols == cols, f.rows == rows { return }
        lastFit = (pane, cols, rows)
        if let s = screen, s.width == cols, s.height == rows { return }
        onResize?(cols, rows)
    }

    // MARK: 画

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(TerminalColors.cg(TerminalPalette.backgroundRGB))
        ctx.fill(bounds)
        guard let screen else { return }
        let scale = window?.backingScaleFactor ?? 2
        let ch = fonts.cellHeight
        let first = max(0, Int(floor(offset / ch)))
        let last = min(totalRows, Int(ceil((offset + viewportHeight) / ch)) + 1)
        if first < historyRows {
            // 看着的这几块，再往上多读一块（往上翻时不用等）
            scrollback.need(max(0, first - TerminalScrollback.chunk / 2)..<min(last, historyRows))
        }
        let selectionColor = accent.withAlphaComponent(0.38).cgColor
        let cursorColor = accent.withAlphaComponent(active ? 0.9 : 0.75).cgColor
        let cursorRow = screen.cursorY.map { historyRows + $0 }
        let sel = normalizedSelection
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: pad.top - 2, width: bounds.width, height: viewportHeight + 4))
        for row in first..<max(first, last) {
            let top = pad.top + CGFloat(row) * ch - offset
            var options = TerminalRowPainter.Options(maxX: bounds.width - pad.right + fonts.cellWidth)
            if let sel, row >= sel.0.row, row <= sel.1.row {
                let lo = row == sel.0.row ? sel.0.col : 0
                let hi = row == sel.1.row ? sel.1.col : columns
                if hi > lo {
                    options.selection = lo..<hi
                    options.selectionColor = selectionColor
                }
            }
            if row == cursorRow, marked == nil, let x = screen.cursorX {
                options.cursor = x
                options.cursorStyle = active ? .block : .hollow
                options.cursorColor = cursorColor
            }
            guard let line = line(row) else { continue }
            TerminalRowPainter.draw(line.cells, top: top, left: pad.left, fonts: fonts, scale: scale, ctx: ctx, options: options)
        }
        // 输入法正在组的字：画在光标处，带下划线
        if let marked, let x = screen.cursorX, let y = screen.cursorY {
            var style = TerminalStyle.plain
            style.underline = true
            style.fg = .rgb(TerminalPalette.foreground.0, TerminalPalette.foreground.1, TerminalPalette.foreground.2)
            style.bg = .rgb(0x2A, 0x30, 0x3C)
            let cells = TerminalLine([TerminalRun(marked, style)]).cells.map { c -> TerminalCell in
                var c = c
                c.column += x
                return c
            }
            let top = pad.top + CGFloat(historyRows + y) * ch - offset
            TerminalRowPainter.draw(cells, top: top, left: pad.left, fonts: fonts, scale: scale, ctx: ctx, options: .init())
        }
        ctx.restoreGState()
        drawScrollbar(ctx)
    }

    // MARK: 滚动条

    private var scrollbarVisible: Bool { !(screen?.alternate ?? true) && maxOffset > 0 }

    private func trackRect() -> CGRect {
        CGRect(x: bounds.width - 11, y: 6, width: 8, height: max(0, bounds.height - 12))
    }

    private func thumbRect() -> CGRect {
        let track = trackRect()
        let content = CGFloat(totalRows) * fonts.cellHeight
        let h = min(track.height, max(28, track.height * viewportHeight / max(content, 1)))
        let y = track.minY + (track.height - h) * (maxOffset > 0 ? offset / maxOffset : 1)
        return CGRect(x: track.minX, y: y, width: track.width, height: h)
    }

    private func drawScrollbar(_ ctx: CGContext) {
        guard scrollbarVisible else { return }
        let wide = scrollbarHover || draggingThumb != nil
        let track = trackRect()
        if wide {
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.05).cgColor)
            ctx.addPath(CGPath(roundedRect: track, cornerWidth: 4, cornerHeight: 4, transform: nil))
            ctx.fillPath()
        }
        var thumb = thumbRect()
        if !wide { thumb = thumb.insetBy(dx: 1.5, dy: 0) }
        ctx.setFillColor(NSColor.white.withAlphaComponent(wide ? 0.42 : 0.24).cgColor)
        ctx.addPath(CGPath(roundedRect: thumb, cornerWidth: thumb.width / 2, cornerHeight: thumb.width / 2, transform: nil))
        ctx.fillPath()
    }

    private func inScrollbar(_ p: NSPoint) -> Bool { scrollbarVisible && p.x >= bounds.width - 14 }

    private func scroll(to y: CGFloat) {
        offset = min(maxOffset, max(0, y))
        stick = offset >= maxOffset - 0.5
        needsDisplay = true
    }

    /// 回到最底下（打字时）
    private func scrollToBottom() {
        guard !stick || offset != maxOffset else { return }
        stick = true
        offset = maxOffset
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard let screen else { return }
        var dy = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas { dy *= fonts.cellHeight * 3 }
        // 全屏程序（没要鼠标事件的）：滚轮变成上下键；要鼠标事件的：按鼠标事件送。按着 ⇧ 时照样翻大画面自己的历史
        let forward = (screen.alternate || screen.mouseReporting) && !event.modifierFlags.contains(.shift)
        if forward {
            guard !readOnly, event.momentumPhase.isEmpty else { return }
            wheelRemainder += dy
            let p = convert(event.locationInWindow, from: nil)
            let cell = gridPoint(p)
            while abs(wheelRemainder) >= fonts.cellHeight {
                let up = wheelRemainder > 0
                wheelRemainder += up ? -fonts.cellHeight : fonts.cellHeight
                if screen.mouseReporting {
                    onBytes?(Tmux.wheelBytes(up: up, x: max(0, cell.col), y: max(0, cell.row - historyRows), sgr: screen.mouseSGR))
                } else {
                    onInput?(.key(up ? "Up" : "Down"))
                }
            }
            return
        }
        guard dy != 0 else { return }
        scroll(to: offset - dy)
    }

    // MARK: 鼠标：选中、滚动条

    /// 点在哪：nearestEdge 时取离得最近的两个字之间（拖动选字用），否则取点中的那个格子（双击选词用）
    private func gridPoint(_ p: NSPoint, nearestEdge: Bool = true) -> TerminalGridPoint {
        let row = Int(floor((p.y - pad.top + offset) / fonts.cellHeight))
        let x = (p.x - pad.left) / fonts.cellWidth
        let col = nearestEdge ? Int(x.rounded()) : Int(floor(x))
        return TerminalGridPoint(row: min(max(0, row), max(0, totalRows - 1)), col: min(max(0, col), columns))
    }

    private func lineRange(from a: Int, to b: Int) -> (anchor: TerminalGridPoint, head: TerminalGridPoint) {
        b < a ? (TerminalGridPoint(row: a, col: columns), TerminalGridPoint(row: b, col: 0))
              : (TerminalGridPoint(row: a, col: 0), TerminalGridPoint(row: b, col: columns))
    }

    private var normalizedSelection: (TerminalGridPoint, TerminalGridPoint)? {
        guard let s = selection, s.anchor != s.head else { return nil }
        return s.anchor < s.head ? (s.anchor, s.head) : (s.head, s.anchor)
    }

    private var hasSelection: Bool { normalizedSelection != nil }

    override func mouseDown(with event: NSEvent) {
        takeFocus()
        let p = convert(event.locationInWindow, from: nil)
        if inScrollbar(p) {
            let thumb = thumbRect()
            if thumb.contains(CGPoint(x: thumb.midX, y: p.y)) {
                draggingThumb = p.y - thumb.minY
            } else {
                // 点在滚动条的空白处：直接跳过去
                draggingThumb = thumb.height / 2
                dragThumb(to: p.y)
            }
            needsDisplay = true
            return
        }
        let point = gridPoint(p)
        selectUnit = .char
        switch event.clickCount {
        case 2:
            if let w = wordRange(at: gridPoint(p, nearestEdge: false)) {
                selectUnit = .word(w.anchor, w.head)
                selection = w
            }
        case 3:
            selectUnit = .line(point.row)
            selection = lineRange(from: point.row, to: point.row)
        default:
            if event.modifierFlags.contains(.shift), let s = selection {
                selection = (s.anchor, point)
            } else {
                selection = (point, point)
            }
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if draggingThumb != nil {
            dragThumb(to: p.y)
            return
        }
        lastDragPoint = p
        extendSelection(to: p)
        // 拖到上下边外面：一边滚一边选
        if p.y < pad.top || p.y > bounds.height - pad.bottom {
            if autoscrollTimer == nil {
                autoscrollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.autoscroll() }
                }
            }
        } else {
            autoscrollTimer?.invalidate()
            autoscrollTimer = nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        autoscrollTimer?.invalidate()
        autoscrollTimer = nil
        if draggingThumb != nil {
            draggingThumb = nil
            needsDisplay = true
            return
        }
        if let s = selection, s.anchor == s.head { selection = nil }
        needsDisplay = true
    }

    private func autoscroll() {
        let p = lastDragPoint
        let over = p.y < pad.top ? p.y - pad.top : p.y - (bounds.height - pad.bottom)
        scroll(to: offset + max(-fonts.cellHeight * 4, min(fonts.cellHeight * 4, over)))
        extendSelection(to: p)
    }

    private func extendSelection(to p: NSPoint) {
        guard let s = selection else { return }
        switch selectUnit {
        case .char:
            selection = (s.anchor, gridPoint(p))
        case let .word(lo, hi):
            // 往前拖：从拖到的词的开头到最初那个词的结尾；往后拖：从最初那个词的开头到拖到的词的结尾
            guard let w = wordRange(at: gridPoint(p, nearestEdge: false)) else { return }
            selection = w.anchor < lo ? (hi, w.anchor) : (lo, max(hi, w.head))
        case let .line(origin):
            selection = lineRange(from: origin, to: gridPoint(p).row)
        }
        needsDisplay = true
    }

    private func dragThumb(to y: CGFloat) {
        guard let grab = draggingThumb else { return }
        let track = trackRect(), thumb = thumbRect()
        let room = track.height - thumb.height
        guard room > 0 else { return }
        scroll(to: (y - grab - track.minY) / room * maxOffset)
    }

    /// 双击选一个词：连着的非空白、非括号引号的字（路径、网址、变量名都算一个词）
    private func wordRange(at p: TerminalGridPoint) -> (anchor: TerminalGridPoint, head: TerminalGridPoint)? {
        guard let line = line(p.row) else { return nil }
        let cells = line.cells
        let separators = Set(" \t\"'`()[]{}<>|,;".unicodeScalars)
        func isWord(_ c: TerminalCell) -> Bool { !(c.scalar.map(separators.contains) ?? false) }
        guard let i = cells.lastIndex(where: { $0.column <= p.col }), p.col < cells[i].column + cells[i].width else {
            // 空行、或者点在这一行的字后面的空白处：只选点中的那一格（不去选这一行最后那个词）
            return (TerminalGridPoint(row: p.row, col: p.col), TerminalGridPoint(row: p.row, col: min(columns, p.col + 1)))
        }
        let target = cells[i]
        guard isWord(target) else {
            return (TerminalGridPoint(row: p.row, col: target.column), TerminalGridPoint(row: p.row, col: target.column + target.width))
        }
        var lo = i, hi = i
        while lo > 0, isWord(cells[lo - 1]) { lo -= 1 }
        while hi + 1 < cells.count, isWord(cells[hi + 1]) { hi += 1 }
        return (TerminalGridPoint(row: p.row, col: cells[lo].column), TerminalGridPoint(row: p.row, col: cells[hi].column + cells[hi].width))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let hover = inScrollbar(convert(event.locationInWindow, from: nil))
        if hover != scrollbarHover {
            scrollbarHover = hover
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if scrollbarHover {
            scrollbarHover = false
            needsDisplay = true
        }
    }

    override func resetCursorRects() {
        addCursorRect(CGRect(x: 0, y: 0, width: max(0, bounds.width - 14), height: bounds.height), cursor: .iBeam)
    }

    // MARK: 复制、粘贴

    private func selectedText() -> String? {
        guard let (a, b) = normalizedSelection else { return nil }
        var out: [String] = []
        for row in a.row...b.row {
            let lo = row == a.row ? a.col : 0
            let hi = row == b.row ? b.col : columns
            var text = line(row)?.text(columns: lo..<max(lo, hi)) ?? ""
            while text.last == " " { text.removeLast() }
            out.append(text)
        }
        return out.joined(separator: "\n")
    }

    /// 选中的是不是全部（全选以后复制：缓存里不一定有全部历史，整段重新从 tmux 读）
    private var selectsEverything: Bool {
        guard let (a, b) = normalizedSelection else { return false }
        return a.row == 0 && a.col == 0 && b.row >= totalRows - 1 && b.col >= columns && historyRows > 0
    }

    @objc func copy(_ sender: Any?) {
        if selectsEverything, let onCopyAll {
            onCopyAll()
            return
        }
        guard let text = selectedText(), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard !readOnly, let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        selection = nil
        scrollToBottom()
        onPaste?(text)
    }

    override func selectAll(_ sender: Any?) {
        guard totalRows > 0 else { return }
        selection = (TerminalGridPoint(row: 0, col: 0), TerminalGridPoint(row: totalRows - 1, col: columns))
        needsDisplay = true
    }

    @objc func clearSelection(_ sender: Any?) {
        selection = nil
        needsDisplay = true
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(clearSelection(_:)): return hasSelection
        case #selector(paste(_:)): return !readOnly && NSPasteboard.general.string(forType: .string) != nil
        case #selector(selectAll(_:)): return totalRows > 0
        default: return true
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, _ key: String) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.target = self
            menu.addItem(i)
        }
        item(L("复制"), #selector(copy(_:)), "c")
        item(L("粘贴"), #selector(paste(_:)), "v")
        menu.addItem(.separator())
        item(L("全选"), #selector(selectAll(_:)), "a")
        item(L("取消选择"), #selector(clearSelection(_:)), "")
        return menu
    }

    // MARK: 键盘

    func takeFocus() {
        guard let window, window.firstResponder !== self else { return }
        window.makeFirstResponder(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateActive() }
            })
        }
        if autofocus { DispatchQueue.main.async { [weak self] in self?.takeFocus() } }
        scheduleFit()
    }

    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.updateActive() }
        return true
    }

    override func resignFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.updateActive() }
        if marked != nil {
            marked = nil
            inputContext?.discardMarkedText()
        }
        return true
    }

    private func updateActive() {
        let now = window?.isKeyWindow == true && window?.firstResponder === self
        guard now != active else { return }
        active = now
        onFocusChange?(now)
        needsDisplay = true
    }

    private func send(_ input: TmuxInput) {
        guard !readOnly else {
            NSSound.beep()
            return
        }
        if selection != nil {
            selection = nil
            needsDisplay = true
        }
        scrollToBottom()
        onInput?(input)
    }

    override func keyDown(with event: NSEvent) {
        // 输入法正在组字（拼音、日文假名……）：所有键交给输入法
        if marked != nil {
            inputContext?.handleEvent(event)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        func mapped() -> TmuxInput? {
            TerminalKeys.input(keyCode: event.keyCode, characters: event.characters, charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                               control: flags.contains(.control), option: flags.contains(.option), shift: flags.contains(.shift),
                               command: false, optionAsMeta: optionAsMeta, shiftEnterNewline: shiftEnterNewline)
        }
        // 回车、方向键、Tab、Esc、功能键、Ctrl 组合键：直接送（不经过输入法，中文输入法开着时也一样）
        if TerminalKeys.isSpecial(keyCode: event.keyCode, control: flags.contains(.control)) || (flags.contains(.option) && optionAsMeta) {
            if let input = mapped() { send(input) }
            return
        }
        // 字：交给输入法（拼音组字、⌥ 的死键），打好的字从 insertText 回来
        if inputContext?.handleEvent(event) == true { return }
        if let input = mapped() { send(input) }
    }

    /// 输入法以外的地方发来的编辑命令（万一有键走到了这里）
    override func doCommand(by selector: Selector) {
        let keys: [Selector: String] = [
            #selector(NSStandardKeyBindingResponding.insertNewline(_:)): "Enter", #selector(NSStandardKeyBindingResponding.insertTab(_:)): "Tab",
            #selector(NSStandardKeyBindingResponding.insertBacktab(_:)): "BTab", #selector(NSStandardKeyBindingResponding.deleteBackward(_:)): "BSpace",
            #selector(NSStandardKeyBindingResponding.deleteForward(_:)): "DC", #selector(NSStandardKeyBindingResponding.cancelOperation(_:)): "Escape",
            #selector(NSStandardKeyBindingResponding.moveUp(_:)): "Up", #selector(NSStandardKeyBindingResponding.moveDown(_:)): "Down",
            #selector(NSStandardKeyBindingResponding.moveLeft(_:)): "Left", #selector(NSStandardKeyBindingResponding.moveRight(_:)): "Right",
        ]
        if let key = keys[selector] { send(.key(key)) }
    }

    // MARK: NSTextInputClient（输入法）

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        if marked != nil {
            marked = nil
            needsDisplay = true
        }
        guard !text.isEmpty else { return }
        for input in Tmux.lineInputs(text, enter: false) { send(input) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        marked = text.isEmpty ? nil : text
        if marked != nil { scrollToBottom() }
        needsDisplay = true
    }

    func unmarkText() {
        marked = nil
        needsDisplay = true
    }

    func selectedRange() -> NSRange {
        NSRange(location: (marked as NSString?)?.length ?? 0, length: 0)
    }

    func markedRange() -> NSRange {
        guard let marked else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: 0, length: (marked as NSString).length)
    }

    func hasMarkedText() -> Bool { marked != nil }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    /// 候选词窗口放在光标下面
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let window, let screen else { return .zero }
        let x = screen.cursorX ?? 0, y = screen.cursorY ?? 0
        // 组字里光标前面那一段占几列（候选窗口跟着组字里的光标走）
        var before = 0
        if let marked {
            let ns = marked as NSString
            before = TerminalWidth.of(ns.substring(to: min(max(0, range.location), ns.length)))
        }
        let rect = NSRect(x: pad.left + CGFloat(x + before) * fonts.cellWidth,
                          y: pad.top + CGFloat(historyRows + y) * fonts.cellHeight - offset,
                          width: fonts.cellWidth, height: fonts.cellHeight)
        return window.convertToScreen(convert(rect, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    // MARK: 读屏

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { L("终端") }
    override func accessibilityValue() -> Any? { screen?.text }
}

// MARK: - SwiftUI

/// 大画面里的终端（一个窗格）
struct TerminalCanvasView: NSViewRepresentable {
    let pane: TmuxPane
    let screen: TerminalScreen?
    let model: TerminalsModel
    let fontName: String
    let fontSize: CGFloat
    let lineHeight: CGFloat
    let optionAsMeta: Bool
    let accent: NSColor
    var onFocusChange: (Bool) -> Void

    func makeNSView(context: Context) -> TerminalCanvas {
        TerminalCanvas(frame: .zero)
    }

    func updateNSView(_ view: TerminalCanvas, context: Context) {
        let id = pane.paneID
        let model = model
        view.onInput = { model.send([$0], to: id) }
        view.onBytes = { model.sendBytes($0, to: id) }
        view.onPaste = { model.paste($0, to: id) }
        view.onResize = { model.fit(pane: id, cols: $0, rows: $1) }
        view.onCopyAll = { model.copyAll(pane: id) }
        view.onFocusChange = onFocusChange
        view.scrollback.fetch = { start, end, done in model.fetchHistory(pane: id, start: start, end: end, completion: done) }
        view.optionAsMeta = optionAsMeta
        view.shiftEnterNewline = model.agent(for: pane) != nil || TerminalsModel.agentCommands.contains(pane.command.lowercased())
        view.readOnly = pane.dead
        view.setAccent(accent)
        view.setFonts(name: fontName, size: fontSize, lineHeight: lineHeight)
        view.setPane(id)
        view.setScreen(screen)
    }
}

#if DEBUG
extension TerminalCanvas {
    var debugHistoryRows: Int { historyRows }

    /// 调试：在第 row 行（从最早的历史数起）第 col 个格子里点 clicks 下（rightHalf：点在格子的右半边），可以再拖到另一个格子，返回选中的字
    func debugClick(row: Int, col: Int, clicks: Int, rightHalf: Bool = false, dragTo: (row: Int, col: Int)? = nil) -> String? {
        guard let window else { return nil }
        func point(_ r: Int, _ c: Int) -> NSPoint {
            NSPoint(x: pad.left + (CGFloat(c) + (rightHalf ? 0.75 : 0.25)) * fonts.cellWidth,
                    y: pad.top + (CGFloat(r) + 0.5) * fonts.cellHeight - offset)
        }
        func event(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: convert(p, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
        }
        if let e = event(.leftMouseDown, point(row, col)) { mouseDown(with: e) }
        if let d = dragTo, let e = event(.leftMouseDragged, point(d.row, d.col)) { mouseDragged(with: e) }
        if let e = event(.leftMouseUp, point(dragTo?.row ?? row, dragTo?.col ?? col)) { mouseUp(with: e) }
        return selectedText() ?? ""
    }
}
#endif
