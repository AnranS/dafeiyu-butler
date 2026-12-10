import CoreGraphics
import Foundation

/// Squarified treemap（Bruls, Huizing & van Wijk）。输入需按大小降序。
public enum Treemap {
    public static func layout(values: [Double], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: values.count)
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return result }
        let scale = Double(rect.width * rect.height) / total
        let areas = values.map { max(0, $0 * scale) }

        var remaining = rect
        var i = 0
        while i < areas.count {
            if areas[i] <= 0 { i += 1; continue }
            let side = Double(min(remaining.width, remaining.height))
            var rowEnd = i + 1
            var rowSum = areas[i]
            var worst = worstRatio(sum: rowSum, minArea: areas[i], maxArea: areas[i], side: side)
            while rowEnd < areas.count {
                let a = areas[rowEnd]
                if a <= 0 { break }
                let newSum = rowSum + a
                let newWorst = worstRatio(sum: newSum, minArea: min(a, areas[rowEnd - 1]), maxArea: areas[i], side: side)
                if newWorst > worst { break }
                rowSum = newSum
                worst = newWorst
                rowEnd += 1
            }
            // 放置这一行
            if remaining.width >= remaining.height {
                let w = CGFloat(rowSum / Double(max(remaining.height, 0.0001)))
                var y = remaining.minY
                for k in i..<rowEnd {
                    let h = CGFloat(areas[k] / Double(max(w, 0.0001)))
                    result[k] = CGRect(x: remaining.minX, y: y, width: w, height: h)
                    y += h
                }
                remaining = CGRect(x: remaining.minX + w, y: remaining.minY,
                                   width: max(0, remaining.width - w), height: remaining.height)
            } else {
                let h = CGFloat(rowSum / Double(max(remaining.width, 0.0001)))
                var x = remaining.minX
                for k in i..<rowEnd {
                    let w = CGFloat(areas[k] / Double(max(h, 0.0001)))
                    result[k] = CGRect(x: x, y: remaining.minY, width: w, height: h)
                    x += w
                }
                remaining = CGRect(x: remaining.minX, y: remaining.minY + h,
                                   width: remaining.width, height: max(0, remaining.height - h))
            }
            i = rowEnd
        }
        return result
    }

    static func worstRatio(sum: Double, minArea: Double, maxArea: Double, side: Double) -> Double {
        guard sum > 0, minArea > 0, side > 0 else { return .infinity }
        let s2 = sum * sum, w2 = side * side
        return max(w2 * maxArea / s2, s2 / (w2 * minArea))
    }
}
