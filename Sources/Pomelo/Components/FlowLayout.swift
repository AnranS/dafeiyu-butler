import SwiftUI

/// 从左到右排，一行放不下就换到下一行（数量不定的小标签、小按钮用：窗口窄的时候不会把一行撑出窗口）。
/// 同一行里高矮不一的上下居中
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(maxWidth: proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arranged = arrange(maxWidth: bounds.width, subviews)
        for (i, origin) in arranged.origins.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), anchor: .topLeading, proposal: .unspecified)
        }
    }

    private func arrange(maxWidth: CGFloat, _ subviews: Subviews) -> (origins: [CGPoint], size: CGSize) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        // 先分行
        var lines: [[Int]] = [[]]
        var x: CGFloat = 0
        for (i, s) in sizes.enumerated() {
            if x > 0, x + s.width > maxWidth {
                lines.append([])
                x = 0
            }
            lines[lines.count - 1].append(i)
            x += s.width + spacing
        }
        // 再定位置：每行按最高的那个定行高，矮的上下居中
        var origins = [CGPoint](repeating: .zero, count: sizes.count)
        var y: CGFloat = 0
        var width: CGFloat = 0
        for line in lines where !line.isEmpty {
            let height = line.map { sizes[$0].height }.max() ?? 0
            var lineX: CGFloat = 0
            for i in line {
                origins[i] = CGPoint(x: lineX, y: y + (height - sizes[i].height) / 2)
                lineX += sizes[i].width + spacing
            }
            width = max(width, lineX - spacing)
            y += height + lineSpacing
        }
        return (origins, CGSize(width: width, height: max(0, y - lineSpacing)))
    }
}
