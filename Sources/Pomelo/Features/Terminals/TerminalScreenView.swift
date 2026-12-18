import AppKit
import PomeloCore
import SwiftUI

// 终端的配色和缩略图。画面是深色的“代码块”底（深浅两种外观都一样，和终端里看到的颜色一致）；
// 字按格子画（见 TerminalRenderer），中文、框线都对得齐。

enum TerminalPalette {
    /// 终端的底色、默认字色
    static let background = Color(hex: 0x0E1118)
    static let backgroundNS = NSColor(srgbRed: 0x0E / 255, green: 0x11 / 255, blue: 0x18 / 255, alpha: 1)
    static let backgroundRGB: (UInt8, UInt8, UInt8) = (0x0E, 0x11, 0x18)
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
}

/// 一屏字，不能打字：墙上的缩略图（字号按宽度缩小、只显示底下那几行），或者设置里的字体预览（固定字号、从上往下）
struct TerminalLinesView: NSViewRepresentable {
    var screen: TerminalScreen?
    var fontName: String
    /// nil = 缩略图：按宽度定字号
    var fontSize: CGFloat?
    var lineHeight: CGFloat = 1

    func makeNSView(context: Context) -> TerminalLinesCanvas { TerminalLinesCanvas() }

    func updateNSView(_ view: TerminalLinesCanvas, context: Context) {
        view.update(screen: screen, fontName: fontName, fontSize: fontSize, lineHeight: lineHeight)
    }
}

final class TerminalLinesCanvas: NSView {
    private var screen: TerminalScreen?
    private var fontName = "system"
    private var fontSize: CGFloat?
    private var lineHeight: CGFloat = 1

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    /// 点击交给外面的 SwiftUI（缩略图点一下打开大画面）
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(screen: TerminalScreen?, fontName: String, fontSize: CGFloat?, lineHeight: CGFloat) {
        guard screen != self.screen || fontName != self.fontName || fontSize != self.fontSize || lineHeight != self.lineHeight else { return }
        self.screen = screen
        self.fontName = fontName
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(TerminalColors.cg(TerminalPalette.backgroundRGB))
        ctx.fill(bounds)
        guard let screen else { return }
        let scale = window?.backingScaleFactor ?? 2
        let padX: CGFloat = 8, padY: CGFloat = 6
        let fonts: TerminalFonts
        let lines: ArraySlice<TerminalLine>
        if let fontSize {
            fonts = TerminalFonts.shared(name: fontName, size: fontSize, lineHeight: lineHeight)
            lines = screen.lines[...]
        } else {
            // 字号按实际用到的宽度算（大部分输出只占窗格的左半边），全屏程序画满整个窗格时就按窗格的宽度；至少按 60 列算
            let all = screen.trimmedBottom
            let used = all.suffix(80).map(\.usedColumns).max() ?? 0
            let paneWidth = screen.width > 0 ? screen.width : Tmux.defaultWidth
            let cols = max(60, min(paneWidth, used + 1))
            let probe = TerminalFonts.shared(name: fontName, size: 10, lineHeight: 1)
            let fitted = (bounds.width - padX * 2) / (CGFloat(cols) * probe.cellWidth / 10)
            let size = min(10, max(4, (fitted * 2).rounded(.down) / 2))
            fonts = TerminalFonts.shared(name: fontName, size: size, lineHeight: 1)
            let rows = max(1, Int((bounds.height - padY * 2) / fonts.cellHeight))
            lines = all.suffix(rows)
        }
        var top = padY
        for line in lines {
            if top > bounds.height { break }
            TerminalRowPainter.draw(line.cells, top: top, left: padX, fonts: fonts, scale: scale, ctx: ctx,
                                    options: .init(maxX: bounds.width))
            top += fonts.cellHeight
        }
    }
}
