// 生成 App 图标：大肥鱼干饭图（Resources/Icon/dafeiyu.png）放进 macOS 的超椭圆底板。
// 小尺寸（≤64 px）放大到脸部，保证眼睛和米饭还看得清。
// 用法：swift scripts/make_icon.swift Resources/AppIcon.icns [docs/assets]
//   第二个参数给出时，同时输出 docs/assets 里的 icon.png（1024）、icon-256.png、favicon.png（64）
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let output = args.count > 1 ? args[1] : "Resources/AppIcon.icns"
let assets = args.count > 2 ? args[2] : nil
let artPath = "Resources/Icon/dafeiyu.png"

let cs = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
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

guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: artPath) as CFURL, nil),
      let art = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
    fatalError("读不到 \(artPath)")
}

/// zoom：1 = 整张图铺满底板；focus：放大时对准的位置（0…1，原图坐标，y 向下）
func drawIcon(size: Int, zoom: CGFloat = 1, focus: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> CGImage {
    let s = CGFloat(size)
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s / 1024, y: s / 1024)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let bgRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let bg = squircle(bgRect)

    // 底板 + 投影
    ctx.saveGState()
    // 投影参数不受 CTM 缩放影响，要按尺寸手动换算
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * s / 1024), blur: 30 * s / 1024, color: color(0x000000, 0.32))
    ctx.addPath(bg)
    ctx.setFillColor(color(0xFAF6EC))
    ctx.fillPath()
    ctx.restoreGState()

    // 插画：略微出血铺满底板
    ctx.saveGState()
    ctx.addPath(bg)
    ctx.clip()
    let side = 840 * zoom
    let fx = focus.x, fy = 1 - focus.y      // 换成 y 向上
    let origin = CGPoint(x: 512 - side * fx, y: 512 - side * fy)
    // 放大后不能露出插画外面的空白
    let ox = min(max(origin.x, 92 + 840 - side), 92), oy = min(max(origin.y, 92 + 840 - side), 92)
    ctx.draw(art, in: CGRect(x: ox, y: oy, width: side, height: side))
    // 顶部一点玻璃反光
    let sheen = CGGradient(colorsSpace: cs, colors: [color(0xFFFFFF, 0.14), color(0xFFFFFF, 0)] as CFArray, locations: nil)!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 700), options: [])
    ctx.restoreGState()

    // 玻璃边缘：细白描边
    ctx.saveGState()
    ctx.addPath(squircle(bgRect.insetBy(dx: 2.5, dy: 2.5)))
    ctx.setLineWidth(5)
    ctx.setStrokeColor(color(0xFFFFFF, 0.7))
    ctx.strokePath()
    ctx.restoreGState()
    return ctx.makeImage()!
}

func icon(px: Int) -> CGImage {
    px <= 64 ? drawIcon(size: px, zoom: 1.32, focus: CGPoint(x: 0.44, y: 0.55)) : drawIcon(size: px)
}

func png(_ image: CGImage) -> Data {
    NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
}

let fm = FileManager.default
let iconset = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Dafeiyu-\(UUID().uuidString).iconset")
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = base * scale
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try png(icon(px: px)).write(to: iconset.appendingPathComponent(name))
    }
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", output]
try p.run()
p.waitUntilExit()
try? fm.removeItem(at: iconset)
if let assets {
    try png(icon(px: 1024)).write(to: URL(fileURLWithPath: assets).appendingPathComponent("icon.png"))
    try png(icon(px: 256)).write(to: URL(fileURLWithPath: assets).appendingPathComponent("icon-256.png"))
    try png(icon(px: 64)).write(to: URL(fileURLWithPath: assets).appendingPathComponent("favicon.png"))
}
print("✅ 图标：\(output)")
