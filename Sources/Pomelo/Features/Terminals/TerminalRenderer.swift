import AppKit
import CoreText
import PomeloCore

// 终端画面自己按格子画（CoreText 一个个字摆到格子上），不交给 SwiftUI 的 Text 排版：
// - 每个字放在它那一列的位置上，中文、emoji 占两格（宽度表和 tmux 一致），后面的字不会错位；
// - 框线（─│╭╮）、方块（█▀▄）、盲文点阵、Powerline 的三角自己画，填满整个格子，上下左右接得严丝合缝，不靠字体里有没有；
// - 字体里没有的字（中文、emoji）系统帮忙找替补字体，替补的字居中放在格子里，太宽的缩小。

/// 终端用的一套字体（常规、粗、斜、粗斜）和格子大小。同样的字体、字号、行高只建一份（缩略图、大画面共用）
@MainActor
final class TerminalFonts {
    let name: String
    let size: CGFloat
    let lineHeight: CGFloat
    let cellWidth: CGFloat
    let cellHeight: CGFloat
    /// 基线离格子顶上多远
    let baseline: CGFloat
    /// 下划线在基线下面多远、多粗；删除线在基线上面多远
    let underlineOffset: CGFloat
    let underlineThickness: CGFloat
    let strikeOffset: CGFloat

    private let faces: [CTFont]          // 0 常规 1 粗 2 斜 3 粗斜
    private let fakeBold: [Bool]
    private let fakeItalic: [Bool]
    private var cache: [UInt64: Glyph] = [:]

    struct Glyph {
        let font: CTFont
        let glyph: CGGlyph
        let advance: CGFloat
        let fakeBold: Bool
        let fakeItalic: Bool
    }

    private static var shared: [String: TerminalFonts] = [:]

    static func shared(name: String, size: CGFloat, lineHeight: CGFloat) -> TerminalFonts {
        let key = "\(name)|\(size)|\(lineHeight)"
        if let f = shared[key] { return f }
        let f = TerminalFonts(name: name, size: size, lineHeight: lineHeight)
        if shared.count > 64 { shared.removeAll() }
        shared[key] = f
        return f
    }

    /// 字体设置里能选的：系统等宽（SF Mono）、自带的 Geist Mono，和装在这台 Mac 上的等宽字体
    static func baseFont(name: String, size: CGFloat) -> NSFont {
        if name != "system", !name.isEmpty {
            if let f = NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size) { return f }
            if let f = NSFont(name: name, size: size) { return f }
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private init(name: String, size: CGFloat, lineHeight: CGFloat) {
        self.name = name
        self.size = size
        self.lineHeight = lineHeight
        let base = Self.baseFont(name: name, size: size)
        var faces: [CTFont] = [], fakeBold: [Bool] = [], fakeItalic: [Bool] = []
        for (bold, italic) in [(false, false), (true, false), (false, true), (true, true)] {
            let v = Self.variant(base, bold: bold, italic: italic)
            faces.append(v.font as CTFont)
            fakeBold.append(v.fakeBold)
            fakeItalic.append(v.fakeItalic)
        }
        self.faces = faces
        self.fakeBold = fakeBold
        self.fakeItalic = fakeItalic
        let regular = faces[0]
        // 格子宽度：“M”的宽度（等宽字体里每个字都一样）
        var units: [UniChar] = Array("M".utf16)
        var glyph: [CGGlyph] = [0]
        var advance = CGSize.zero
        if CTFontGetGlyphsForCharacters(regular, &units, &glyph, 1) {
            CTFontGetAdvancesForGlyphs(regular, .horizontal, &glyph, &advance, 1)
        }
        cellWidth = advance.width > 0 ? advance.width : size * 0.6
        let ascent = CTFontGetAscent(regular), descent = CTFontGetDescent(regular), leading = CTFontGetLeading(regular)
        let natural = ascent + descent + max(0, leading)
        cellHeight = max(ceil(size), (natural * lineHeight).rounded())
        baseline = ((cellHeight - (ascent + descent)) / 2 + ascent).rounded()
        underlineOffset = max(1, -CTFontGetUnderlinePosition(regular))
        underlineThickness = max(1, CTFontGetUnderlineThickness(regular))
        strikeOffset = CTFontGetXHeight(regular) / 2
    }

    /// 粗体、斜体：字体有就用它的，没有就自己描粗、倾斜
    private static func variant(_ base: NSFont, bold: Bool, italic: Bool) -> (font: NSFont, fakeBold: Bool, fakeItalic: Bool) {
        guard bold || italic else { return (base, false, false) }
        var traits = base.fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        let desc = base.fontDescriptor.withSymbolicTraits(traits)
        if let f = NSFont(descriptor: desc, size: base.pointSize), f.familyName == base.familyName {
            let got = f.fontDescriptor.symbolicTraits
            return (f, bold && !got.contains(.bold), italic && !got.contains(.italic))
        }
        return (base, bold, italic)
    }

    var lineThickness: CGFloat { max(0.5, size / 14) }

    /// 一个字画成哪个字体里的哪个字形。字体里没有时交给系统找替补（中文：苹方；emoji：Apple Color Emoji）；
    /// 替补的字比它占的格子宽时缩小到放得下。找不到返回 nil
    func glyph(_ s: Unicode.Scalar, bold: Bool, italic: Bool, cells: Int) -> Glyph? {
        let face = (bold ? 1 : 0) + (italic ? 2 : 0)
        let key = UInt64(s.value) << 4 | UInt64(face) << 1 | (cells > 1 ? 1 : 0)
        if let g = cache[key] { return g.glyph == 0 ? nil : g }
        let base = faces[face]
        let text = String(s)
        var units = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        var font = base
        var fallback = false
        if !CTFontGetGlyphsForCharacters(base, &units, &glyphs, units.count) || glyphs[0] == 0 {
            font = CTFontCreateForString(base, text as CFString, CFRange(location: 0, length: units.count))
            fallback = true
            glyphs = [CGGlyph](repeating: 0, count: units.count)
            if !CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) { glyphs[0] = 0 }
        }
        var advance = CGSize.zero
        if glyphs[0] != 0 { CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advance, 1) }
        let room = cellWidth * CGFloat(cells)
        if fallback, glyphs[0] != 0, advance.width > room * 1.02 {
            font = CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * room / advance.width, nil, nil)
            advance.width = room
        }
        let g = Glyph(font: font, glyph: glyphs[0], advance: advance.width, fakeBold: fakeBold[face] && !fallback,
                      fakeItalic: fakeItalic[face] && !fallback)
        if cache.count > 4096 { cache.removeAll() }
        cache[key] = g
        return glyphs[0] == 0 ? nil : g
    }

    func face(bold: Bool, italic: Bool) -> CTFont { faces[(bold ? 1 : 0) + (italic ? 2 : 0)] }
}

/// 颜色：调色板换成 CGColor，用过的记着
@MainActor
enum TerminalColors {
    private static var cache: [UInt32: CGColor] = [:]

    static func cg(_ c: (UInt8, UInt8, UInt8), alpha: CGFloat = 1) -> CGColor {
        let a = UInt8(max(0, min(255, (alpha * 255).rounded())))
        let key = UInt32(c.0) << 24 | UInt32(c.1) << 16 | UInt32(c.2) << 8 | UInt32(a)
        if let color = cache[key] { return color }
        let color = CGColor(srgbRed: CGFloat(c.0) / 255, green: CGFloat(c.1) / 255, blue: CGFloat(c.2) / 255, alpha: CGFloat(a) / 255)
        if cache.count > 2048 { cache.removeAll() }
        cache[key] = color
        return color
    }

    /// 一格的字色、底色（反色时对调；没有底色时为 nil）
    static func resolve(_ st: TerminalStyle) -> (fg: (UInt8, UInt8, UInt8), bg: (UInt8, UInt8, UInt8)?) {
        var fg = TerminalPalette.rgb(st.fg) ?? TerminalPalette.foreground
        var bg = TerminalPalette.rgb(st.bg)
        if st.inverse {
            let f = fg
            fg = bg ?? TerminalPalette.backgroundRGB
            bg = f
        }
        return (fg, bg)
    }
}

/// 画一行。坐标是视图的（y 朝下），top 是这一行的上边，left 是第 0 列的左边
@MainActor
enum TerminalRowPainter {
    enum Cursor { case block, hollow, bar }

    struct Options {
        /// 选中的列（这一行里）
        var selection: Range<Int>?
        var selectionColor: CGColor?
        /// 光标在第几列
        var cursor: Int?
        var cursorStyle: Cursor = .block
        var cursorColor: CGColor?
        /// 超过这个 x 的格子不画（看不见）
        var maxX: CGFloat = .greatestFiniteMagnitude
    }

    static func draw(_ cells: [TerminalCell], top: CGFloat, left: CGFloat, fonts: TerminalFonts, scale: CGFloat,
                     ctx: CGContext, options: Options = Options()) {
        let cw = fonts.cellWidth, ch = fonts.cellHeight
        func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        func cellRect(_ col: Int, _ width: Int) -> CGRect {
            let x0 = px(left + CGFloat(col) * cw), x1 = px(left + CGFloat(col + width) * cw)
            let y0 = px(top), y1 = px(top + ch)
            return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        let cursorBlock = options.cursorStyle == .block ? options.cursor : nil
        let visible = cells.prefix { left + CGFloat($0.column) * cw < options.maxX }

        // 1. 底色（连着的同一种颜色并成一块）
        var run: (start: Int, end: Int, color: CGColor)?
        func flushBackground() {
            if let r = run {
                ctx.setFillColor(r.color)
                ctx.fill(cellRect(r.start, r.end - r.start))
            }
            run = nil
        }
        for c in visible {
            var color: CGColor?
            if c.column == cursorBlock, let cc = options.cursorColor {
                color = cc
            } else if let bg = TerminalColors.resolve(c.style).bg {
                color = TerminalColors.cg(bg)
            }
            if let color, let r = run, r.end == c.column, r.color === color {
                run?.end = c.column + c.width
            } else {
                flushBackground()
                if let color { run = (c.column, c.column + c.width, color) }
            }
        }
        flushBackground()
        // 光标在行尾的空白处（没有字的格子）
        if let col = cursorBlock, let cc = options.cursorColor, !visible.contains(where: { $0.column <= col && col < $0.column + $0.width }) {
            ctx.setFillColor(cc)
            ctx.fill(cellRect(col, 1))
        }

        // 2. 选中的部分
        if let sel = options.selection, !sel.isEmpty, let color = options.selectionColor {
            ctx.setFillColor(color)
            ctx.fill(cellRect(sel.lowerBound, sel.count))
        }

        // 3. 自己画的字（框线、方块、盲文、Powerline）和下划线、删除线
        let thin = px(max(1 / scale, fonts.lineThickness))
        for c in visible {
            let st = c.style
            if st.hidden { continue }
            let colors = TerminalColors.resolve(st)
            let fg = c.column == cursorBlock && options.cursorColor != nil ? TerminalPalette.backgroundRGB : colors.fg
            let color = TerminalColors.cg(fg, alpha: st.dim ? 0.55 : 1)
            if let s = c.scalar, TerminalBoxGlyphs.handles(s.value) {
                TerminalBoxGlyphs.draw(s.value, rect: cellRect(c.column, c.width), color: color, ctx: ctx, scale: scale, light: thin,
                                       cellWidth: cw)
            }
            if st.underline {
                ctx.setFillColor(color)
                let y = px(top + fonts.baseline + fonts.underlineOffset)
                ctx.fill(CGRect(x: px(left + CGFloat(c.column) * cw), y: y, width: px(CGFloat(c.width) * cw), height: max(1 / scale, px(fonts.underlineThickness))))
            }
            if st.strikethrough {
                ctx.setFillColor(color)
                let y = px(top + fonts.baseline - fonts.strikeOffset)
                ctx.fill(CGRect(x: px(left + CGFloat(c.column) * cw), y: y, width: px(CGFloat(c.width) * cw), height: max(1 / scale, px(fonts.underlineThickness))))
            }
        }

        // 4. 字：翻成 y 朝上、原点在基线上，同一个字体、同一种颜色的字一起画
        ctx.saveGState()
        ctx.translateBy(x: 0, y: px(top + fonts.baseline))
        ctx.scaleBy(x: 1, y: -1)
        ctx.textMatrix = .identity
        var glyphs: [CGGlyph] = []
        var positions: [CGPoint] = []
        var batch: (font: CTFont, color: CGColor, bold: Bool, italic: Bool)?
        func flush() {
            guard let b = batch, !glyphs.isEmpty else { return }
            ctx.setFillColor(b.color)
            if b.bold {
                ctx.setTextDrawingMode(.fillStroke)
                ctx.setStrokeColor(b.color)
                ctx.setLineWidth(max(0.35, fonts.size / 32))
            }
            if b.italic { ctx.textMatrix = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0) }
            CTFontDrawGlyphs(b.font, glyphs, positions, glyphs.count, ctx)
            if b.bold { ctx.setTextDrawingMode(.fill) }
            if b.italic { ctx.textMatrix = .identity }
            glyphs.removeAll(keepingCapacity: true)
            positions.removeAll(keepingCapacity: true)
        }
        for c in visible {
            let st = c.style
            if st.hidden { continue }
            let scalar = c.scalar
            if let s = scalar, s == " " || TerminalBoxGlyphs.handles(s.value) { continue }
            let colors = TerminalColors.resolve(st)
            let fg = c.column == cursorBlock && options.cursorColor != nil ? TerminalPalette.backgroundRGB : colors.fg
            let color = TerminalColors.cg(fg, alpha: st.dim ? 0.55 : 1)
            let x = left + CGFloat(c.column) * cw
            let room = CGFloat(c.width) * cw
            guard let s = scalar else {
                // 带组合符号的字（é 的另一种写法、带变体选择符的 emoji）：交给 CoreText 整段排
                flush()
                batch = nil
                drawCluster(c.text, font: fonts.face(bold: st.bold, italic: st.italic), color: color, x: x, room: room, ctx: ctx)
                continue
            }
            guard let g = fonts.glyph(s, bold: st.bold, italic: st.italic, cells: c.width) else { continue }
            if let b = batch, b.font === g.font, b.color === color, b.bold == g.fakeBold, b.italic == g.fakeItalic {
                // 接着攒
            } else {
                flush()
                batch = (g.font, color, g.fakeBold, g.fakeItalic)
            }
            glyphs.append(g.glyph)
            positions.append(CGPoint(x: x + (room - g.advance) / 2, y: 0))
        }
        flush()
        ctx.restoreGState()

        // 5. 空心光标（终端不在打字状态时）、竖线光标
        if let col = options.cursor, let cc = options.cursorColor, options.cursorStyle != .block {
            let width = visible.first(where: { $0.column == col })?.width ?? 1
            let r = cellRect(col, width)
            ctx.setStrokeColor(cc)
            ctx.setFillColor(cc)
            if options.cursorStyle == .hollow {
                ctx.setLineWidth(1)
                ctx.stroke(r.insetBy(dx: 0.5, dy: 0.5))
            } else {
                ctx.fill(CGRect(x: r.minX, y: r.minY, width: max(1, px(fonts.size / 8)), height: r.height))
            }
        }
    }

    private static func drawCluster(_ text: String, font: CTFont, color: CGColor, x: CGFloat, room: CGFloat, ctx: CGContext) {
        func line(_ f: CTFont) -> CTLine {
            let attrs = [kCTFontAttributeName: f, kCTForegroundColorAttributeName: color] as CFDictionary
            return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attrs))
        }
        var l = line(font)
        var width = CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil))
        if width > room * 1.02, width > 0 {
            l = line(CTFontCreateCopyWithAttributes(font, CTFontGetSize(font) * room / width, nil, nil))
            width = room
        }
        ctx.textPosition = CGPoint(x: x + (room - width) / 2, y: 0)
        CTLineDraw(l, ctx)
    }
}

// MARK: - 框线、方块、盲文、Powerline

/// 这些字按格子画：线连到格子边上，相邻的格子接得上；方块填满整个格子（行高再大也没有缝）
enum TerminalBoxGlyphs {
    static func handles(_ v: UInt32) -> Bool {
        (0x2500...0x259F).contains(v) || (0x2800...0x28FF).contains(v) || (0xE0B0...0xE0B4).contains(v) || v == 0xE0B6
    }

    /// U+2500–254B 的四条腿（上 右 下 左）：0 没有，1 细，2 粗；空的是虚线
    private static let arms: [String] = [
        "0101", "0202", "1010", "2020", "", "", "", "", "", "", "", "", "0110", "0210", "0120", "0220",
        "0011", "0012", "0021", "0022", "1100", "1200", "2100", "2200", "1001", "1002", "2001", "2002", "1110", "1210", "2110", "1120",
        "2120", "2210", "1220", "2220", "1011", "1012", "2011", "1021", "2021", "2012", "1022", "2022", "0111", "0112", "0211", "0212",
        "0121", "0122", "0221", "0222", "1101", "1102", "1201", "1202", "2101", "2102", "2201", "2202", "1111", "1112", "1211", "1212",
        "2111", "1121", "2121", "2112", "2211", "1122", "1221", "2212", "1222", "2122", "2221", "2222",
    ]
    /// U+2574–257F：半截的线
    private static let halves: [String] = ["0001", "1000", "0100", "0010", "0002", "2000", "0200", "0020", "0201", "1020", "0102", "2010"]
    /// 虚线：方向（h / v）、粗细、几段
    private static let dashes: [UInt32: (horizontal: Bool, heavy: Bool, count: Int)] = [
        0x2504: (true, false, 3), 0x2505: (true, true, 3), 0x2506: (false, false, 3), 0x2507: (false, true, 3),
        0x2508: (true, false, 4), 0x2509: (true, true, 4), 0x250A: (false, false, 4), 0x250B: (false, true, 4),
        0x254C: (true, false, 2), 0x254D: (true, true, 2), 0x254E: (false, false, 2), 0x254F: (false, true, 2),
    ]
    /// U+2550–256C 双线：每段是“方向 位置 起点 终点”。位置 a / c / b = 中线往左（上）、中线、往右（下）；起止 0 / 1 = 格子的两边
    private static let doubles: [String] = [
        "ha01 hb01", "va01 vb01", "vca1 hac1 hbc1", "hca1 vac1 vbc1", "haa1 vaa1 hbb1 vbb1",
        "vca1 ha0c hb0c", "hc0b vac1 vbc1", "ha0b vba1 hb0a vab1", "vc0b hac1 hbc1", "hca1 va0c vb0c",
        "va0b hba1 vb0a hab1", "vc0b ha0c hb0c", "hc0b va0c vb0c", "vb0b hb0b va0a ha0a", "vc01 hac1 hbc1",
        "va01 vb01 hcb1", "va01 vb0a hab1 vbb1 hbb1", "vc01 ha0c hb0c", "va01 vb01 hc0a", "vb01 va0a ha0a vab1 hb0a",
        "ha01 hb01 vcb1", "hc01 vac1 vbc1", "ha01 hb0a vab1 hbb1 vbb1", "ha01 hb01 vc0a", "hc01 va0c vb0c",
        "hb01 ha0a va0a hab1 vb0a", "ha01 hb01 vc01", "va01 vb01 hc01", "ha0a va0a hab1 vb0a hb0a vab1 hbb1 vbb1",
    ]
    /// U+2596–259F 四分之一块：1 左上 2 右上 4 左下 8 右下
    private static let quadrants: [UInt8] = [4, 8, 1, 13, 9, 7, 11, 2, 6, 14]

    @discardableResult
    static func draw(_ v: UInt32, rect r: CGRect, color: CGColor, ctx: CGContext, scale: CGFloat, light: CGFloat, cellWidth: CGFloat) -> Bool {
        func px(_ x: CGFloat) -> CGFloat { (x * scale).rounded() / scale }
        let heavy = max(light + 1 / scale, px(light * 2))
        let cx = r.midX, cy = r.midY
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)

        /// 竖线 / 横线：中心在 at、粗 t，从 from 到 to
        func vline(_ at: CGFloat, _ t: CGFloat, _ from: CGFloat, _ to: CGFloat) {
            let x0 = px(at - t / 2)
            ctx.fill(CGRect(x: x0, y: from, width: t, height: max(0, to - from)))
        }
        func hline(_ at: CGFloat, _ t: CGFloat, _ from: CGFloat, _ to: CGFloat) {
            let y0 = px(at - t / 2)
            ctx.fill(CGRect(x: from, y: y0, width: max(0, to - from), height: t))
        }

        switch v {
        case 0x2500...0x254B, 0x2574...0x257F:
            let code = v >= 0x2574 ? halves[Int(v - 0x2574)] : arms[Int(v - 0x2500)]
            if code.isEmpty, let d = dashes[v] {
                drawDashes(d, r, light: light, heavy: heavy, px: px, ctx: ctx)
                return true
            }
            let w = code.map { Int(String($0)) ?? 0 }
            func t(_ n: Int) -> CGFloat { n == 2 ? heavy : (n == 1 ? light : 0) }
            let up = t(w[0]), right = t(w[1]), down = t(w[2]), left = t(w[3])
            let vMax = max(up, down), hMax = max(left, right)
            if up > 0 { vline(cx, up, r.minY, px(cy + max(hMax, up) / 2)) }
            if down > 0 { vline(cx, down, px(cy - max(hMax, down) / 2), r.maxY) }
            if left > 0 { hline(cy, left, r.minX, px(cx + max(vMax, left) / 2)) }
            if right > 0 { hline(cy, right, px(cx - max(vMax, right) / 2), r.maxX) }
            return true
        case 0x254C...0x254F:
            if let d = dashes[v] { drawDashes(d, r, light: light, heavy: heavy, px: px, ctx: ctx) }
            return true
        case 0x2550...0x256C:
            let gap = max(px(light * 1.5), px(cellWidth * 0.18))
            func pos(_ c: Character, horizontal: Bool) -> CGFloat {
                let mid = horizontal ? cy : cx
                switch c {
                case "a": return mid - gap
                case "b": return mid + gap
                default: return mid
                }
            }
            func end(_ c: Character, horizontal: Bool, start: Bool) -> CGFloat {
                // 横线的起止是 x，竖线的是 y；在格子里面的端点多伸出半根线的粗细，拐角是实的
                let lo = horizontal ? r.minX : r.minY, hi = horizontal ? r.maxX : r.maxY
                let mid = horizontal ? cx : cy
                switch c {
                case "0": return lo
                case "1": return hi
                case "a": return px(mid - gap + (start ? -light / 2 : light / 2))
                case "b": return px(mid + gap + (start ? -light / 2 : light / 2))
                default: return px(mid + (start ? -light / 2 : light / 2))
                }
            }
            for seg in doubles[Int(v - 0x2550)].split(separator: " ") {
                let f = Array(seg)
                guard f.count == 4 else { continue }
                let horizontal = f[0] == "h"
                let at = pos(f[1], horizontal: horizontal)
                let from = end(f[2], horizontal: horizontal, start: true), to = end(f[3], horizontal: horizontal, start: false)
                if horizontal { hline(at, light, from, to) } else { vline(at, light, from, to) }
            }
            return true
        case 0x256D...0x2570:
            // 圆角：从格子边的中点画四分之一圆弧
            let lx = px(cx - light / 2) + light / 2, ly = px(cy - light / 2) + light / 2
            let radius = min(r.width, r.height) / 2
            let path = CGMutablePath()
            let horizontalEnd = v == 0x256D || v == 0x2570 ? r.maxX : r.minX
            let verticalEnd = v == 0x256D || v == 0x256E ? r.maxY : r.minY
            path.move(to: CGPoint(x: horizontalEnd, y: ly))
            path.addArc(tangent1End: CGPoint(x: lx, y: ly), tangent2End: CGPoint(x: lx, y: verticalEnd), radius: radius)
            path.addLine(to: CGPoint(x: lx, y: verticalEnd))
            ctx.setLineWidth(light)
            ctx.setLineCap(.butt)
            ctx.addPath(path)
            ctx.strokePath()
            return true
        case 0x2571...0x2573:
            ctx.setLineWidth(light)
            if v != 0x2572 {
                ctx.move(to: CGPoint(x: r.minX, y: r.maxY))
                ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            }
            if v != 0x2571 {
                ctx.move(to: CGPoint(x: r.minX, y: r.minY))
                ctx.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            }
            ctx.strokePath()
            return true
        case 0x2580...0x259F:
            drawBlock(v, r, px: px, color: color, ctx: ctx)
            return true
        case 0x2800...0x28FF:
            let bits = v - 0x2800
            guard bits != 0 else { return true }
            let d = min(r.width / 2, r.height / 4) * 0.62
            let order: [(Int, Int)] = [(0, 0), (0, 1), (0, 2), (1, 0), (1, 1), (1, 2), (0, 3), (1, 3)]
            for (i, (col, row)) in order.enumerated() where bits & (1 << UInt32(i)) != 0 {
                let x = r.minX + r.width * (0.25 + 0.5 * CGFloat(col)), y = r.minY + r.height * (0.125 + 0.25 * CGFloat(row))
                ctx.fillEllipse(in: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d))
            }
            return true
        case 0xE0B0...0xE0B4, 0xE0B6:
            let path = CGMutablePath()
            switch v {
            case 0xE0B0, 0xE0B1:
                path.move(to: CGPoint(x: r.minX, y: r.minY))
                path.addLine(to: CGPoint(x: r.maxX, y: cy))
                path.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            case 0xE0B2, 0xE0B3:
                path.move(to: CGPoint(x: r.maxX, y: r.minY))
                path.addLine(to: CGPoint(x: r.minX, y: cy))
                path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            case 0xE0B4:
                ctx.saveGState()
                ctx.clip(to: r)
                ctx.fillEllipse(in: CGRect(x: r.minX - r.width, y: r.minY, width: r.width * 2, height: r.height))
                ctx.restoreGState()
                return true
            default:
                ctx.saveGState()
                ctx.clip(to: r)
                ctx.fillEllipse(in: CGRect(x: r.minX, y: r.minY, width: r.width * 2, height: r.height))
                ctx.restoreGState()
                return true
            }
            if v == 0xE0B0 || v == 0xE0B2 {
                path.closeSubpath()
                ctx.addPath(path)
                ctx.fillPath()
            } else {
                ctx.setLineWidth(light)
                ctx.addPath(path)
                ctx.strokePath()
            }
            return true
        default:
            return false
        }
    }

    private static func drawDashes(_ d: (horizontal: Bool, heavy: Bool, count: Int), _ r: CGRect, light: CGFloat, heavy: CGFloat,
                                   px: (CGFloat) -> CGFloat, ctx: CGContext) {
        let t = d.heavy ? heavy : light
        let length = (d.horizontal ? r.width : r.height) / CGFloat(d.count)
        for i in 0..<d.count {
            let start = (d.horizontal ? r.minX : r.minY) + CGFloat(i) * length + length * 0.2
            if d.horizontal {
                ctx.fill(CGRect(x: start, y: px(r.midY - t / 2), width: length * 0.6, height: t))
            } else {
                ctx.fill(CGRect(x: px(r.midX - t / 2), y: start, width: t, height: length * 0.6))
            }
        }
    }

    private static func drawBlock(_ v: UInt32, _ r: CGRect, px: (CGFloat) -> CGFloat, color: CGColor, ctx: CGContext) {
        func rect(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
            let a = px(r.minX + r.width * x0), b = px(r.minY + r.height * y0)
            let c = px(r.minX + r.width * x1), d = px(r.minY + r.height * y1)
            ctx.fill(CGRect(x: a, y: b, width: c - a, height: d - b))
        }
        switch v {
        case 0x2580: rect(0, 0, 1, 0.5)
        case 0x2581...0x2588: rect(0, 1 - CGFloat(v - 0x2580) / 8, 1, 1)
        case 0x2589...0x258F: rect(0, 0, CGFloat(0x2590 - v) / 8, 1)
        case 0x2590: rect(0.5, 0, 1, 1)
        case 0x2591...0x2593:
            ctx.setFillColor(color.copy(alpha: color.alpha * CGFloat(v - 0x2590) * 0.25) ?? color)
            ctx.fill(r)
            ctx.setFillColor(color)
        case 0x2594: rect(0, 0, 1, 0.125)
        case 0x2595: rect(0.875, 0, 1, 1)
        default:
            let mask = quadrants[Int(v - 0x2596)]
            if mask & 1 != 0 { rect(0, 0, 0.5, 0.5) }
            if mask & 2 != 0 { rect(0.5, 0, 1, 0.5) }
            if mask & 4 != 0 { rect(0, 0.5, 0.5, 1) }
            if mask & 8 != 0 { rect(0.5, 0.5, 1, 1) }
        }
    }
}
