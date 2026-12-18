import Foundation

// 终端画面：tmux 的 capture-pane -e 交出来的是带 SGR 转义（颜色、粗体……）的文字，这里把它拆成一行行“同一种样式的一段字”，
// 界面照着画。只认 SGR（ESC [ … m）；别的转义（光标移动、OSC 标题和超链接、字符集切换……）一律跳过——
// capture-pane 交出来的本来就是排好版的画面，用不着它们。半截的转义（最后被截断的）直接丢掉。

/// 终端颜色：0–255 号色（0–15 是 16 色，16–231 是 6×6×6 的色块，232–255 是灰阶），或者 24 位真彩
public enum TerminalColor: Hashable, Sendable {
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)

    /// 换成 RGB（16 色由调用方给调色板）
    public func rgb(palette16: [(UInt8, UInt8, UInt8)]) -> (UInt8, UInt8, UInt8) {
        switch self {
        case .rgb(let r, let g, let b): return (r, g, b)
        case .indexed(let i):
            if i < 16 { return palette16.count == 16 ? palette16[Int(i)] : (200, 200, 200) }
            if i >= 232 {
                let v = UInt8(8 + Int(i - 232) * 10)
                return (v, v, v)
            }
            let n = Int(i) - 16
            func level(_ c: Int) -> UInt8 { c == 0 ? 0 : UInt8(55 + c * 40) }
            return (level(n / 36), level((n / 6) % 6), level(n % 6))
        }
    }
}

public struct TerminalStyle: Hashable, Sendable {
    public var fg: TerminalColor?
    public var bg: TerminalColor?
    public var bold = false
    public var dim = false
    public var italic = false
    public var underline = false
    public var inverse = false
    public var strikethrough = false
    /// 隐藏（SGR 8）：照样占位置，画成空白
    public var hidden = false

    public init(fg: TerminalColor? = nil, bg: TerminalColor? = nil, bold: Bool = false, dim: Bool = false, italic: Bool = false,
                underline: Bool = false, inverse: Bool = false, strikethrough: Bool = false, hidden: Bool = false) {
        self.fg = fg
        self.bg = bg
        self.bold = bold
        self.dim = dim
        self.italic = italic
        self.underline = underline
        self.inverse = inverse
        self.strikethrough = strikethrough
        self.hidden = hidden
    }

    public static let plain = TerminalStyle()
}

/// 一段样式相同的字
public struct TerminalRun: Hashable, Sendable {
    public var text: String
    public var style: TerminalStyle

    public init(_ text: String, _ style: TerminalStyle = .plain) {
        self.text = text
        self.style = style
    }
}

public struct TerminalLine: Hashable, Sendable {
    public var runs: [TerminalRun]

    public init(_ runs: [TerminalRun] = []) { self.runs = runs }

    public var text: String { runs.map(\.text).joined() }
    public var isBlank: Bool { runs.allSatisfy { $0.style.bg == nil && !$0.style.inverse && $0.text.allSatisfy { $0 == " " } } }
}

/// 一个窗格现在的画面（以及光标位置），界面照着画
public struct TerminalScreen: Hashable, Sendable {
    public var lines: [TerminalLine]
    /// 窗格的列数、行数
    public var width: Int
    public var height: Int
    /// 光标在第几列、第几行（从 0 数；看不见光标时为 nil）
    public var cursorX: Int?
    public var cursorY: Int?
    /// 全屏程序（vim、Claude Code 这类）在用备用画面
    public var alternate = false
    /// 往上还有多少行历史
    public var historySize = 0
    /// 这份画面里最前面有多少行是历史（显示更早的输出时）
    public var historyLines = 0
    /// 历史最多留多少行（到了上限 tmux 会一次扔掉最早的十分之一）
    public var historyLimit = 0
    /// 窗格里的程序要鼠标事件（滚轮要按鼠标事件送给它）；用的是 SGR 编码
    public var mouseReporting = false
    public var mouseSGR = false
    /// 窗格所在窗口的大小（窗口里拆了几个窗格时比窗格大）
    public var windowWidth = 0
    public var windowHeight = 0

    public init(lines: [TerminalLine], width: Int, height: Int, cursorX: Int? = nil, cursorY: Int? = nil) {
        self.lines = lines
        self.width = width
        self.height = height
        self.cursorX = cursorX
        self.cursorY = cursorY
    }

    public static let empty = TerminalScreen(lines: [], width: 0, height: 0)

    /// 纯文字（测试、复制用）
    public var text: String { lines.map(\.text).joined(separator: "\n") }

    /// 去掉底下的空行（画缩略图时只看有字的部分）
    public var trimmedBottom: [TerminalLine] {
        var end = lines.count
        while end > 0, lines[end - 1].isBlank, (cursorY.map { $0 + historyLines < end - 1 } ?? true) { end -= 1 }
        return Array(lines[..<end])
    }
}

/// 把 capture-pane -e 的输出拆成带样式的行
public enum TerminalANSI {
    /// 制表位每 8 列一个
    static let tabWidth = 8

    public static func parse(_ text: String) -> [TerminalLine] {
        var parser = Parser()
        for scalar in text.unicodeScalars { parser.feed(scalar) }
        return parser.finish()
    }

    /// 解析一组 SGR 参数（ESC [ 和 m 之间的部分），在 style 上改。公开给测试用
    public static func applySGR(_ params: String, to style: inout TerminalStyle) {
        // 分号隔开的每一项；一项里可以有冒号隔开的子参数（38:2::r:g:b、4:3）
        let items = params.isEmpty ? [""] : params.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        func number(_ s: String) -> Int? { s.isEmpty ? nil : Int(s) }
        /// 38 / 48 / 58 后面的颜色。冒号写法在同一项里；分号写法往后吃几项
        func extendedColor(_ item: String) -> TerminalColor? {
            let sub = item.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if sub.count > 1 {
                switch number(sub[1]) {
                case 5?: return sub.count > 2 ? number(sub[2]).flatMap(color256) : nil
                case 2?:
                    // 38:2:<色彩空间>:r:g:b 或者 38:2:r:g:b
                    let rest = Array(sub.dropFirst(2))
                    let rgb = rest.count >= 4 ? Array(rest.suffix(3)) : rest
                    guard rgb.count == 3 else { return nil }
                    return rgbColor(number(rgb[0]), number(rgb[1]), number(rgb[2]))
                default: return nil
                }
            }
            guard i + 1 < items.count else { return nil }
            switch number(items[i + 1]) {
            case 5?:
                guard i + 2 < items.count else { i = items.count; return nil }
                defer { i += 2 }
                return number(items[i + 2]).flatMap(color256)
            case 2?:
                guard i + 4 < items.count else { i = items.count; return nil }
                defer { i += 4 }
                return rgbColor(number(items[i + 2]), number(items[i + 3]), number(items[i + 4]))
            default:
                i += 1
                return nil
            }
        }
        while i < items.count {
            let item = items[i]
            let head = item.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let code = head.isEmpty ? 0 : (Int(head) ?? -1)
            switch code {
            case 0: style = .plain
            case 1: style.bold = true
            case 2: style.dim = true
            case 3: style.italic = true
            case 4:
                // 4:0 是关掉下划线，4:1–4:5 是各种下划线
                let sub = item.split(separator: ":").dropFirst().first.flatMap { Int($0) }
                style.underline = sub.map { $0 != 0 } ?? true
            case 7: style.inverse = true
            case 8: style.hidden = true
            case 9: style.strikethrough = true
            case 21: style.underline = true
            case 22:
                style.bold = false
                style.dim = false
            case 23: style.italic = false
            case 24: style.underline = false
            case 27: style.inverse = false
            case 28: style.hidden = false
            case 29: style.strikethrough = false
            case 30...37: style.fg = .indexed(UInt8(code - 30))
            case 38: if let c = extendedColor(item) { style.fg = c }
            case 39: style.fg = nil
            case 40...47: style.bg = .indexed(UInt8(code - 40))
            case 48: if let c = extendedColor(item) { style.bg = c }
            case 49: style.bg = nil
            case 58: _ = extendedColor(item)   // 下划线颜色：不画，但要把后面的参数吃掉
            case 90...97: style.fg = .indexed(UInt8(code - 90 + 8))
            case 100...107: style.bg = .indexed(UInt8(code - 100 + 8))
            default: break   // 闪烁、上划线、字体……不画
            }
            i += 1
        }
    }

    static func color256(_ n: Int) -> TerminalColor? {
        (0...255).contains(n) ? .indexed(UInt8(n)) : nil
    }

    static func rgbColor(_ r: Int?, _ g: Int?, _ b: Int?) -> TerminalColor? {
        func clamp(_ v: Int?) -> UInt8 { UInt8(max(0, min(255, v ?? 0))) }
        return .rgb(clamp(r), clamp(g), clamp(b))
    }

    /// 逐个字符读的状态机
    struct Parser {
        enum State { case text, escape, csi, osc, oscEscape, string, stringEscape, charset }

        var state = State.text
        var style = TerminalStyle.plain
        var lines: [TerminalLine] = []
        var runs: [TerminalRun] = []
        var current = ""
        var column = 0
        var params = ""

        mutating func flushRun() {
            guard !current.isEmpty else { return }
            if let last = runs.last, last.style == style {
                runs[runs.count - 1].text += current
            } else {
                runs.append(TerminalRun(current, style))
            }
            current = ""
        }

        mutating func endLine() {
            flushRun()
            lines.append(TerminalLine(runs))
            runs = []
            column = 0
        }

        mutating func feed(_ c: Unicode.Scalar) {
            switch state {
            case .text:
                switch c.value {
                case 0x1B: state = .escape
                case 0x0A: endLine()
                case 0x09:
                    let n = TerminalANSI.tabWidth - column % TerminalANSI.tabWidth
                    current += String(repeating: " ", count: n)
                    column += n
                case 0x00..<0x20, 0x7F: break   // 别的控制字符（含 \r）不显示
                case 0x80..<0xA0: break         // C1 控制字符
                default:
                    current.unicodeScalars.append(c)
                    column += TerminalWidth.of(c)
                }
            case .escape:
                switch c {
                case "[":
                    params = ""
                    state = .csi
                case "]": state = .osc
                case "P", "X", "^", "_": state = .string
                case "(", ")", "*", "+", "-", ".", "/", "#", "%", " ": state = .charset
                default: state = .text   // ESC 7、ESC =、ESC \ 之类：一个字符就完
                }
            case .csi:
                // 参数是 0x30–0x3F，中间字节 0x20–0x2F，结束字节 0x40–0x7E
                if (0x40...0x7E).contains(c.value) {
                    if c == "m" {
                        // ESC [ > 4 ; 1 m 这类带私有标记的不是 SGR
                        if let first = params.unicodeScalars.first, "<=>?".unicodeScalars.contains(first) {
                            // 跳过
                        } else if params.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) || $0 == ";" || $0 == ":" }) {
                            flushRun()
                            TerminalANSI.applySGR(params, to: &style)
                        }
                    }
                    state = .text
                } else if (0x20...0x3F).contains(c.value) {
                    params.unicodeScalars.append(c)
                    if params.unicodeScalars.count > 256 { state = .text }   // 不像样的长序列：不要了
                } else if c.value == 0x1B {
                    state = .escape
                } else {
                    state = .text   // 序列被别的字符打断了
                }
            case .osc:
                if c.value == 0x07 { state = .text } else if c.value == 0x1B { state = .oscEscape }
            case .oscEscape:
                state = c == "\\" ? .text : .osc
            case .string:
                if c.value == 0x1B { state = .stringEscape }
            case .stringEscape:
                state = c == "\\" ? .text : .string
            case .charset:
                state = .text
            }
        }

        mutating func finish() -> [TerminalLine] {
            // 半截的转义不要；最后一行没有换行也算一行
            flushRun()
            if !runs.isEmpty { lines.append(TerminalLine(runs)) }
            return lines
        }
    }
}
