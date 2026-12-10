// 生成 App 图标：深靛蓝玻璃底 + 柚子切面 + 闪光。
// 用法：swift scripts/make_icon.swift Resources/AppIcon.icns [docs/assets/icon.png]
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let output = args.count > 1 ? args[1] : "Resources/AppIcon.icns"
let preview = args.count > 2 ? args[2] : nil

let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

func gradient(_ stops: [(UInt32, CGFloat)], _ locations: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: stops.map { color($0.0, $0.1) } as CFArray, locations: locations)!
}

/// 超椭圆（squircle），比普通圆角矩形更接近 macOS 图标外形
func squircle(_ rect: CGRect, n: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let a = rect.width / 2, b = rect.height / 2, c = CGPoint(x: rect.midX, y: rect.midY)
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let ct = cos(t), st = sin(t)
        let x = c.x + a * (ct < 0 ? -1 : 1) * pow(abs(ct), 2 / n)
        let y = c.y + b * (st < 0 ? -1 : 1) * pow(abs(st), 2 / n)
        i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
    }
    path.closeSubpath()
    return path
}

func drawIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // ── 底板：深靛蓝 + 三团柔光（与 App 内 GlassBackdrop 同一套配色）
    let bgRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bg = squircle(bgRect)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: color(0x000000, 0.35))
    ctx.addPath(bg)
    ctx.setFillColor(color(0x121326))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(bg)
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0x2E3170, 1), (0x15162E, 1), (0x0B0C18, 1)], [0, 0.55, 1]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    func glow(_ p: CGPoint, _ r: CGFloat, _ hex: UInt32, _ a: CGFloat) {
        ctx.drawRadialGradient(gradient([(hex, a), (hex, 0)]), startCenter: p, startRadius: 0,
                               endCenter: p, endRadius: r, options: [])
    }
    glow(CGPoint(x: 230, y: 860), 520, 0x6E73FF, 0.55)   // 靛蓝
    glow(CGPoint(x: 900, y: 180), 480, 0xFF5C8A, 0.40)   // 柚子粉
    glow(CGPoint(x: 160, y: 170), 360, 0x2DD4BF, 0.18)   // 青绿
    // 顶部玻璃反光
    ctx.drawLinearGradient(gradient([(0xFFFFFF, 0.16), (0xFFFFFF, 0.0)]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 640), options: [])
    ctx.restoreGState()

    // 玻璃边缘：上亮下暗的细描边
    ctx.saveGState()
    ctx.addPath(squircle(bgRect.insetBy(dx: 2, dy: 2)))
    ctx.setLineWidth(4)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0xFFFFFF, 0.55), (0xFFFFFF, 0.08), (0xFFFFFF, 0.18)], [0, 0.6, 1]),
                           start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // ── 柚子切面
    let c = CGPoint(x: 500, y: 486)
    let rRind: CGFloat = 292, rPith: CGFloat = 262, rOut: CGFloat = 240, rIn: CGFloat = 34

    // 投影 + 粉色辉光
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 46, color: color(0xFF4F7B, 0.45))
    ctx.setFillColor(color(0xFFD08A))
    ctx.fillEllipse(in: CGRect(x: c.x - rRind, y: c.y - rRind, width: rRind * 2, height: rRind * 2))
    ctx.restoreGState()

    // 果皮：暖黄 → 橘
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - rRind, y: c.y - rRind, width: rRind * 2, height: rRind * 2))
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0xFFE9A8, 1), (0xFFB066, 1), (0xF27D52, 1)], [0, 0.55, 1]),
                           start: CGPoint(x: c.x - 220, y: c.y + 260), end: CGPoint(x: c.x + 220, y: c.y - 260), options: [])
    ctx.restoreGState()

    // 白色内皮
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - rPith, y: c.y - rPith, width: rPith * 2, height: rPith * 2))
    ctx.clip()
    ctx.drawRadialGradient(gradient([(0xFFF8F2, 1), (0xFFE9DF, 1)]), startCenter: c, startRadius: 0,
                           endCenter: c, endRadius: rPith, options: [])
    ctx.restoreGState()

    // 果瓣
    let segments = 10
    let gap: CGFloat = 0.05
    for i in 0..<segments {
        let a0 = CGFloat(i) / CGFloat(segments) * 2 * .pi + gap + 0.31
        let a1 = CGFloat(i + 1) / CGFloat(segments) * 2 * .pi - gap + 0.31
        let path = CGMutablePath()
        path.addArc(center: c, radius: rOut, startAngle: a0, endAngle: a1, clockwise: false)
        path.addArc(center: c, radius: rIn, startAngle: a1, endAngle: a0, clockwise: true)
        path.closeSubpath()
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        ctx.drawRadialGradient(gradient([(0xFFD6DA, 1), (0xFF8FA3, 1), (0xF2557A, 1)], [0, 0.55, 1]),
                               startCenter: c, startRadius: rIn, endCenter: c, endRadius: rOut, options: [])
        // 果粒纹理
        ctx.setStrokeColor(color(0xFFFFFF, 0.38))
        ctx.setLineWidth(7)
        ctx.setLineCap(.round)
        let mid = (a0 + a1) / 2
        for (k, off) in [(0, -0.09), (1, 0.09), (2, 0.0)] as [(Int, CGFloat)] {
            let r1 = rIn + 50 + CGFloat(k) * 58
            let ang = mid + off
            ctx.move(to: CGPoint(x: c.x + cos(ang) * r1, y: c.y + sin(ang) * r1))
            ctx.addLine(to: CGPoint(x: c.x + cos(ang) * (r1 + 36), y: c.y + sin(ang) * (r1 + 36)))
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    // 切面上的玻璃反光（左上半月）
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - rRind, y: c.y - rRind, width: rRind * 2, height: rRind * 2))
    ctx.clip()
    let sheen = CGMutablePath()
    sheen.addEllipse(in: CGRect(x: c.x - rRind * 1.05, y: c.y - rRind * 0.05, width: rRind * 1.7, height: rRind * 1.25))
    ctx.addPath(sheen)
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0xFFFFFF, 0.42), (0xFFFFFF, 0.0)]),
                           start: CGPoint(x: c.x - 120, y: c.y + rRind), end: CGPoint(x: c.x + 40, y: c.y + 20), options: [])
    ctx.restoreGState()

    // 果皮外缘高光
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: c.x - rRind + 3, y: c.y - rRind + 3, width: rRind * 2 - 6, height: rRind * 2 - 6))
    ctx.setLineWidth(6)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    ctx.drawLinearGradient(gradient([(0xFFFFFF, 0.75), (0xFFFFFF, 0.0)]),
                           start: CGPoint(x: c.x - 200, y: c.y + 220), end: CGPoint(x: c.x + 60, y: c.y - 40), options: [])
    ctx.restoreGState()

    // ── 闪光（“干净了”）
    func sparkle(_ p: CGPoint, _ r: CGFloat, glowAlpha: CGFloat) {
        let path = CGMutablePath()
        let w = r * 0.22
        path.move(to: CGPoint(x: p.x, y: p.y + r))
        path.addQuadCurve(to: CGPoint(x: p.x + r, y: p.y), control: CGPoint(x: p.x + w, y: p.y + w))
        path.addQuadCurve(to: CGPoint(x: p.x, y: p.y - r), control: CGPoint(x: p.x + w, y: p.y - w))
        path.addQuadCurve(to: CGPoint(x: p.x - r, y: p.y), control: CGPoint(x: p.x - w, y: p.y - w))
        path.addQuadCurve(to: CGPoint(x: p.x, y: p.y + r), control: CGPoint(x: p.x - w, y: p.y + w))
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 26, color: color(0xA9AEFF, glowAlpha))
        ctx.addPath(path)
        ctx.setFillColor(color(0xFFFFFF))
        ctx.fillPath()
        ctx.restoreGState()
    }
    sparkle(CGPoint(x: 782, y: 782), 86, glowAlpha: 0.95)
    sparkle(CGPoint(x: 858, y: 666), 38, glowAlpha: 0.8)
    sparkle(CGPoint(x: 690, y: 868), 24, glowAlpha: 0.7)
    return ctx.makeImage()!
}

func png(_ image: CGImage) -> Data {
    NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Pomelo-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try png(drawIcon(size: px)).write(to: iconset.appendingPathComponent(name))
    }
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", output]
try p.run()
p.waitUntilExit()
try? fm.removeItem(at: iconset)
print(p.terminationStatus == 0 ? "wrote \(output)" : "iconutil failed")

if let preview {
    try fm.createDirectory(at: URL(fileURLWithPath: preview).deletingLastPathComponent(), withIntermediateDirectories: true)
    try png(drawIcon(size: 1024)).write(to: URL(fileURLWithPath: preview))
    print("wrote \(preview)")
}
