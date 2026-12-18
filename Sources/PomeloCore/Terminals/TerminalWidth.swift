import Foundation

// 字在终端里占几列。tmux 排版时按这个算（它用 utf8proc / wcwidth），画的时候也得按同一套算，不然中文、emoji 后面的字会错位：
// - 东亚宽字符（中日韩文字、全角标点、全角字母）和默认按 emoji 显示的字符：2 列；
// - 组合符号、零宽字符、变体选择符：0 列（叠在前一个字上）；
// - 其余（包括框线、“…”、“●”这类宽度不确定的）：1 列——tmux 默认也这么算。

public enum TerminalWidth {
    /// 一个字占几列：0、1 或 2
    public static func of(_ s: Unicode.Scalar) -> Int {
        let v = s.value
        if v < 0x300 { return v < 0x20 || (0x7F..<0xA0).contains(v) ? 0 : 1 }
        switch s.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        if (0x1160...0x11FF).contains(v) || (0xD7B0...0xD7FF).contains(v) { return 0 }   // 韩文字母的中声、终声：拼在前一个字上
        if isWide(v) || s.properties.isEmojiPresentation { return 2 }
        return 1
    }

    /// 一段字占几列
    public static func of(_ text: String) -> Int {
        text.unicodeScalars.reduce(0) { $0 + of($1) }
    }

    /// 东亚宽字符（EastAsianWidth.txt 里的 W 和 F），按起点排好，二分查找
    static let wide: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x231A...0x231B, 0x2329...0x232A, 0x23E9...0x23EC, 0x23F0...0x23F0, 0x23F3...0x23F3,
        0x25FD...0x25FE, 0x2614...0x2615, 0x2648...0x2653, 0x267F...0x267F, 0x2693...0x2693, 0x26A1...0x26A1,
        0x26AA...0x26AB, 0x26BD...0x26BE, 0x26C4...0x26C5, 0x26CE...0x26CE, 0x26D4...0x26D4, 0x26EA...0x26EA,
        0x26F2...0x26F3, 0x26F5...0x26F5, 0x26FA...0x26FA, 0x26FD...0x26FD, 0x2705...0x2705, 0x270A...0x270B,
        0x2728...0x2728, 0x274C...0x274C, 0x274E...0x274E, 0x2753...0x2755, 0x2757...0x2757, 0x2795...0x2797,
        0x27B0...0x27B0, 0x27BF...0x27BF, 0x2B1B...0x2B1C, 0x2B50...0x2B50, 0x2B55...0x2B55,
        0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF, 0xA960...0xA97F,
        0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6,
        0x16FE0...0x16FE4, 0x16FF0...0x16FF1, 0x17000...0x18CD5, 0x18D00...0x18D08, 0x1AFF0...0x1B2FB,
        0x1F004...0x1F004, 0x1F0CF...0x1F0CF, 0x1F18E...0x1F18E, 0x1F191...0x1F19A, 0x1F200...0x1F202,
        0x1F210...0x1F23B, 0x1F240...0x1F248, 0x1F250...0x1F251, 0x1F260...0x1F265,
        0x20000...0x2FFFD, 0x30000...0x3FFFD,
    ]

    static func isWide(_ v: UInt32) -> Bool {
        var lo = 0, hi = wide.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let r = wide[mid]
            if v < r.lowerBound { hi = mid - 1 } else if v > r.upperBound { lo = mid + 1 } else { return true }
        }
        return false
    }
}

/// 排好版的一格：从第几列开始、占几列、是什么字（一个字加上叠在它上面的零宽字符）、什么样式
public struct TerminalCell: Equatable, Sendable {
    public var column: Int
    public var width: Int
    public var text: String
    public var style: TerminalStyle

    public init(column: Int, width: Int, text: String, style: TerminalStyle) {
        self.column = column
        self.width = width
        self.text = text
        self.style = style
    }

    /// 只有一个字（没有组合符号）时就是它
    public var scalar: Unicode.Scalar? {
        var it = text.unicodeScalars.makeIterator()
        guard let first = it.next(), it.next() == nil else { return nil }
        return first
    }
}

extension TerminalLine {
    /// 按列排好的格子（宽字占两列，组合符号叠在前一格上）
    public var cells: [TerminalCell] {
        var out: [TerminalCell] = []
        out.reserveCapacity(runs.reduce(0) { $0 + $1.text.utf8.count })
        var column = 0
        for run in runs {
            for s in run.text.unicodeScalars {
                let w = TerminalWidth.of(s)
                if w == 0 {
                    if !out.isEmpty { out[out.count - 1].text.unicodeScalars.append(s) }
                    continue
                }
                out.append(TerminalCell(column: column, width: w, text: String(s), style: run.style))
                column += w
            }
        }
        return out
    }

    /// 这一行占几列
    public var columns: Int {
        runs.reduce(0) { $0 + TerminalWidth.of($1.text) }
    }

    /// 实际用到几列：行尾的空格不算（有背景色、反色的空格算，那是画出来的条）
    public var usedColumns: Int {
        var used = 0, column = 0
        for run in runs {
            let visible = run.style.bg != nil || run.style.inverse
            for s in run.text.unicodeScalars {
                column += TerminalWidth.of(s)
                if s != " " || visible { used = column }
            }
        }
        return used
    }

    /// 第 from 列到第 to 列（不含）之间的字（复制选中的部分用）。宽字只要有一半在范围里就算
    public func text(columns range: Range<Int>) -> String {
        var out = ""
        for c in cells where c.column + c.width > range.lowerBound && c.column < range.upperBound {
            out += c.style.hidden ? String(repeating: " ", count: c.width) : c.text
        }
        return out
    }
}
