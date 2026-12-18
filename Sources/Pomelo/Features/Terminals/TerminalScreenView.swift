import AppKit
import PomeloCore
import SwiftUI

// 终端画面怎么画：深色的“代码块”底（深浅两种外观都一样，和终端里看到的颜色一致），Geist Mono，
// 每一行一个 Text（同一种样式的一段字一段 AttributedString）。中文这类宽字符在等宽字体里不是正好两格，
// 全屏程序画的框线在有中文的行上会差一点点——只是看，不影响打进去的字。

enum TerminalPalette {
    /// 终端的底色、默认字色
    static let background = Color(hex: 0x0E1118)
    static let backgroundNS = NSColor(srgbRed: 0x0E / 255, green: 0x11 / 255, blue: 0x18 / 255, alpha: 1)
    static let foreground: (UInt8, UInt8, UInt8) = (0xD5, 0xD9, 0xE2)
    static let border = Color.white.opacity(0.08)

    /// 16 色：偏柔和的一套（和 App 的配色放在一起不扎眼）
    static let ansi16: [(UInt8, UInt8, UInt8)] = [
        (0x1D, 0x21, 0x29), (0xE0, 0x6C, 0x75), (0x98, 0xC3, 0x79), (0xE5, 0xC0, 0x7B),
        (0x61, 0xAF, 0xEF), (0xC6, 0x78, 0xDD), (0x56, 0xB6, 0xC2), (0xC8, 0xCC, 0xD4),
        (0x5C, 0x63, 0x70), (0xF0, 0x8A, 0x93), (0xB5, 0xE0, 0x8F), (0xF2, 0xD4, 0x9A),
        (0x82, 0xC4, 0xFF), (0xD9, 0x9A, 0xEE), (0x7F, 0xD3, 0xDE), (0xF2, 0xF4, 0xF8),
    ]

    static func color(_ c: (UInt8, UInt8, UInt8), opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double(c.0) / 255, green: Double(c.1) / 255, blue: Double(c.2) / 255, opacity: opacity)
    }

    static func rgb(_ c: TerminalColor?) -> (UInt8, UInt8, UInt8)? {
        c?.rgb(palette16: ansi16)
    }

    /// 一行 → AttributedString（字体在 Text 上统一设；粗体、斜体用 inlinePresentationIntent，跟着那个字体变）
    static func attributed(_ line: TerminalLine) -> AttributedString {
        var out = AttributedString()
        for run in line.runs {
            var a = AttributedString(run.text)
            let st = run.style
            var fg = rgb(st.fg) ?? foreground
            var bg = rgb(st.bg)
            if st.inverse {
                let f = fg
                fg = bg ?? (0x0E, 0x11, 0x18)
                bg = f
            }
            a.foregroundColor = st.hidden ? .clear : color(fg, opacity: st.dim ? 0.55 : 1)
            if let bg { a.backgroundColor = color(bg) }
            var intent: InlinePresentationIntent = []
            if st.bold { intent.insert(.stronglyEmphasized) }
            if st.italic { intent.insert(.emphasized) }
            if !intent.isEmpty { a.inlinePresentationIntent = intent }
            if st.underline { a.underlineStyle = .single }
            if st.strikethrough { a.strikethroughStyle = .single }
            out += a
        }
        return out
    }

    /// 等宽字的宽度和行高（画光标、算缩略图的字号用）
    static func metrics(_ size: CGFloat) -> (advance: CGFloat, row: CGFloat) {
        let font = NSFont(name: "GeistMono-Regular", size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        let advance = ("M" as NSString).size(withAttributes: [.font: font]).width
        return (advance, ceil(size * 1.24))
    }
}

/// 一屏的字。tile = 缩略图：按宽度缩小字号、只显示底下那几行；否则是大画面（字号固定，可以滚）
struct TerminalScreenView: View {
    let box: TerminalScreenBox
    var tile = false
    var fontSize: CGFloat = 12
    var showCursor = false

    var body: some View {
        if tile {
            GeometryReader { geo in
                tileBody(size: geo.size)
            }
        } else {
            lines(box.screen?.lines ?? [], size: fontSize, cursor: showCursor ? box.screen : nil)
        }
    }

    /// 缩略图：字号让窗格的宽度刚好放下（5–10 pt），从底下数放得下的那几行（命令提示、批准框都在下面）
    private func tileBody(size: CGSize) -> some View {
        let screen = box.screen
        let all = screen?.trimmedBottom ?? []
        // 字号按实际用到的宽度算（大部分输出只占窗格的左半边），全屏程序画满整个窗格时就按窗格的宽度；至少按 60 列算
        let used = all.suffix(80).map(\.usedWidth).max() ?? 0
        let paneWidth = (screen?.width ?? 0) > 0 ? screen!.width : Tmux.defaultWidth
        let cols = max(60, min(paneWidth, used + 1))
        let fitted = (size.width - 16) / (CGFloat(cols) * 0.6)
        let font = min(10, max(5, fitted))
        let m = TerminalPalette.metrics(font)
        let rows = max(1, Int((size.height - 12) / m.row))
        let shown = Array(all.suffix(rows))
        return lines(shown, size: font, cursor: nil)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
    }

    private func lines(_ list: [TerminalLine], size: CGFloat, cursor: TerminalScreen?) -> some View {
        let m = TerminalPalette.metrics(size)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.offset) { _, line in
                TerminalLineText(line: line, size: size, row: m.row).equatable()
            }
        }
        .overlay(alignment: .topLeading) {
            if let c = cursor, let x = c.cursorX, let y = c.cursorY {
                // 光标：一个半透明的方块（不闪，闪的话一直要重画）
                Rectangle().fill(Theme.accent.opacity(0.55))
                    .frame(width: m.advance, height: m.row)
                    .offset(x: CGFloat(x) * m.advance, y: CGFloat(y + c.historyLines) * m.row)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension TerminalLine {
    /// 这一行实际用到几列：行尾的空格不算（有背景色的空格算，那是画出来的条）
    var usedWidth: Int {
        var width = 0, total = 0
        for run in runs {
            for ch in run.text {
                total += 1
                if ch != " " || run.style.bg != nil || run.style.inverse { width = total }
            }
        }
        return width
    }
}

/// 一行。内容没变就不重算（Equatable）
private struct TerminalLineText: View, Equatable {
    let line: TerminalLine
    let size: CGFloat
    let row: CGFloat

    var body: some View {
        Text(TerminalPalette.attributed(line))
            .font(.geistMono(size))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(height: row, alignment: .leading)
    }
}
