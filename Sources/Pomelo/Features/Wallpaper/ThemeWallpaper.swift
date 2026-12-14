import AppKit
import DafeiyuWidgetUI
import PomeloCore

/// 主题壁纸：用两套形象主题的配色在本机画，不联网，按屏幕分辨率出图。
///   · 深海 / 海雾：大肥鱼的海蓝色系，光晕、斜照下来的光束、往上飘的气泡
///   · 奶节夜 / 奶油：奶蛙的奶节配色，奶条黄 / 奶橙 / 嫩绿的光晕、奶泡，奶节夜的暗处还有一双绿眼睛
/// variant 换一组气泡的位置（“换一张”时用），同一个 variant 每次画出来都一样。
enum ThemeWallpaper: String, CaseIterable, Identifiable {
    case deepSea, mist, naijie, cream

    var id: String { rawValue }

    var title: String {
        switch self {
        case .deepSea: return L("深海")
        case .mist: return L("海雾")
        case .naijie: return L("奶节夜")
        case .cream: return L("奶油")
        }
    }

    var skin: ThemeSkin { self == .deepSea || self == .mist ? .dafeiyu : .naiwa }
    var dark: Bool { self == .deepSea || self == .naijie }

    /// 这个形象主题、这个深浅外观对应的那张
    static func matching(skin: ThemeSkin, dark: Bool) -> ThemeWallpaper {
        switch (skin, dark) {
        case (.dafeiyu, true): return .deepSea
        case (.dafeiyu, false): return .mist
        case (.naiwa, true): return .naijie
        case (.naiwa, false): return .cream
        }
    }

    // MARK: - 绘制

    private struct Glow { let x, y, r: CGFloat; let color: UInt32; let alpha: CGFloat }

    private var base: (top: UInt32, bottom: UInt32) {
        switch self {
        case .deepSea: return (0x0C2645, 0x020812)
        case .mist: return (0xF6FAFE, 0xD9E8F6)
        case .naijie: return (0x1A1915, 0x080807)
        case .cream: return (0xFFFCF3, 0xF4E7C6)
        }
    }

    private var glows: [Glow] {
        switch self {
        case .deepSea:
            return [Glow(x: 0.18, y: 0.86, r: 0.62, color: 0x5AAEF5, alpha: 0.34),
                    Glow(x: 0.88, y: 0.58, r: 0.48, color: 0x7FD8F5, alpha: 0.20),
                    Glow(x: 0.50, y: -0.08, r: 0.55, color: 0x5FD9C2, alpha: 0.22)]
        case .mist:
            return [Glow(x: 0.16, y: 0.88, r: 0.60, color: 0x5AAEF5, alpha: 0.26),
                    Glow(x: 0.90, y: 0.55, r: 0.50, color: 0x7FD8F5, alpha: 0.30),
                    Glow(x: 0.48, y: -0.10, r: 0.55, color: 0x5FD9C2, alpha: 0.22)]
        case .naijie:
            // 黄光压在黑底上一大片会发橄榄色：收小、光心亮一点，像奶节图标里那种干净的黑底上一团光
            return [Glow(x: 0.14, y: 0.86, r: 0.40, color: NaiwaPalette.naitiao, alpha: 0.34),
                    Glow(x: 0.94, y: 0.40, r: 0.34, color: NaiwaPalette.orange, alpha: 0.24),
                    Glow(x: 0.46, y: -0.10, r: 0.40, color: NaiwaPalette.sprout, alpha: 0.12)]
        case .cream:
            return [Glow(x: 0.16, y: 0.86, r: 0.58, color: NaiwaPalette.naitiao, alpha: 0.34),
                    Glow(x: 0.92, y: 0.44, r: 0.48, color: NaiwaPalette.orange, alpha: 0.24),
                    Glow(x: 0.44, y: -0.12, r: 0.52, color: NaiwaPalette.sprout, alpha: 0.30)]
        }
    }

    /// 按像素尺寸画一张（CG 坐标，y 向上）
    func render(pixelSize: CGSize, variant: Int = 0) -> CGImage? {
        let w = Int(pixelSize.width.rounded()), h = Int(pixelSize.height.rounded())
        guard w > 0, h > 0, let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(in: ctx, size: CGSize(width: w, height: h), variant: variant, cs: cs)
        return ctx.makeImage()
    }

    private func draw(in ctx: CGContext, size: CGSize, variant: Int, cs: CGColorSpace) {
        let W = size.width, H = size.height, M = max(W, H)
        func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
            CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: a)
        }
        var rng = SeededRandom(seed: UInt64(truncatingIfNeeded: rawValue.hashValueStable &+ variant &* 7919))

        // 底色：上亮下暗（浅色是上白下暖）
        let b = base
        let baseGradient = CGGradient(colorsSpace: cs, colors: [color(b.top), color(b.bottom)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(baseGradient, start: CGPoint(x: W * 0.4, y: H), end: CGPoint(x: W * 0.6, y: 0),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

        // 光晕
        for g in glows {
            let c = CGPoint(x: g.x * W, y: g.y * H)
            let grad = CGGradient(colorsSpace: cs, colors: [color(g.color, g.alpha), color(g.color, g.alpha * 0.35), color(g.color, 0)] as CFArray,
                                  locations: [0, 0.45, 1])!
            ctx.drawRadialGradient(grad, startCenter: c, startRadius: 0, endCenter: c, endRadius: g.r * M, options: [])
        }

        // 深海：几道从上面斜照下来的光束
        if skin == .dafeiyu {
            let rays: [(x: CGFloat, width: CGFloat)] = [(0.12, 0.05), (0.27, 0.09), (0.46, 0.04), (0.63, 0.07), (0.80, 0.035)]
            for r in rays {
                let x0 = (r.x + CGFloat(rng.next(-0.02, 0.02))) * W, bw = r.width * W, drift = 0.22 * W
                let path = CGMutablePath()
                path.move(to: CGPoint(x: x0, y: H))
                path.addLine(to: CGPoint(x: x0 + bw, y: H))
                path.addLine(to: CGPoint(x: x0 + bw * 2.2 + drift, y: H * 0.18))
                path.addLine(to: CGPoint(x: x0 + drift, y: H * 0.18))
                path.closeSubpath()
                ctx.saveGState()
                ctx.addPath(path)
                ctx.clip()
                let a: CGFloat = dark ? 0.075 : 0.30
                let beam = CGGradient(colorsSpace: cs, colors: [color(0xFFFFFF, a), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
                ctx.drawLinearGradient(beam, start: CGPoint(x: x0, y: H), end: CGPoint(x: x0 + drift, y: H * 0.18), options: [])
                ctx.restoreGState()
            }
        }

        // 气泡 / 奶泡：下面多、上面少，小的多大的少
        let count = 46
        let stroke: CGColor, fill: CGColor
        switch self {
        case .deepSea: (stroke, fill) = (color(0xCFE8FF, 0.30), color(0xCFE8FF, 0.05))
        case .mist: (stroke, fill) = (color(0x1A6FC6, 0.16), color(0xFFFFFF, 0.35))
        case .naijie: (stroke, fill) = (color(NaiwaPalette.belly, 0.24), color(NaiwaPalette.belly, 0.06))
        case .cream: (stroke, fill) = (color(NaiwaPalette.orange, 0.20), color(0xFFFFFF, 0.45))
        }
        for _ in 0..<count {
            let x = CGFloat(rng.next(0.02, 0.98)) * W
            let y = CGFloat(pow(rng.next(0, 1), 1.6)) * H * 0.92
            let r = CGFloat(0.003 + pow(rng.next(0, 1), 3) * 0.013) * M
            let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(fill)
            ctx.fillEllipse(in: rect)
            ctx.setStrokeColor(stroke)
            ctx.setLineWidth(max(1, r * 0.12))
            ctx.strokeEllipse(in: rect)
            // 左上角一点高光
            let hl = r * 0.32
            ctx.setFillColor(color(0xFFFFFF, dark ? 0.22 : 0.6))
            ctx.fillEllipse(in: CGRect(x: x - r * 0.45 - hl / 2, y: y + r * 0.45 - hl / 2, width: hl, height: hl))
        }

        // 奶节夜：右下角暗处一双绿眼睛
        if self == .naijie {
            let er = 0.011 * M, cx = W * 0.86, cy = H * 0.15
            for dx in [-1.3 * er, 1.3 * er] {
                let c = CGPoint(x: cx + dx, y: cy)
                let halo = CGGradient(colorsSpace: cs, colors: [color(NaiwaPalette.eye, 0.25), color(NaiwaPalette.eye, 0)] as CFArray, locations: [0, 1])!
                ctx.drawRadialGradient(halo, startCenter: c, startRadius: 0, endCenter: c, endRadius: er * 3, options: [])
                ctx.setFillColor(color(NaiwaPalette.eye, 0.85))
                ctx.fillEllipse(in: CGRect(x: c.x - er, y: c.y - er, width: er * 2, height: er * 2))
                ctx.setFillColor(color(NaiwaPalette.pupil))
                let pr = er * 0.48
                ctx.fillEllipse(in: CGRect(x: c.x - er * 0.25 - pr, y: c.y + er * 0.1 - pr, width: pr * 2, height: pr * 2))
            }
        }

        // 四角压暗一点，桌面图标和文字更清楚
        let vignette = CGGradient(colorsSpace: cs, colors: [color(0x000000, 0), color(0x000000, dark ? 0.38 : 0.06)] as CFArray, locations: [0.55, 1])!
        let center = CGPoint(x: W / 2, y: H / 2)
        ctx.drawRadialGradient(vignette, startCenter: center, startRadius: 0, endCenter: center, endRadius: M * 0.75, options: [.drawsAfterEndLocation])
    }
}

/// 可复现的伪随机数（同一个种子每次出一样的序列）
private struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func nextUInt() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    mutating func next(_ lo: Double, _ hi: Double) -> Double {
        lo + (hi - lo) * Double(nextUInt() % 1_000_000) / 1_000_000
    }
}

private extension String {
    /// 跨进程稳定的哈希（String.hashValue 每次启动都不同）
    var hashValueStable: Int {
        var h: UInt64 = 1469598103934665603
        for b in utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return Int(truncatingIfNeeded: h)
    }
}
