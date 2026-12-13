// 官网 / README 截图的后期：给离屏渲染的整窗截图加上窗口圆角和红绿灯，缩小到 1800 像素宽。
//   1. 渲染（调试版，不影响正在运行的大肥鱼管家）：
//        .build/debug/DafeiyuApp -PomeloBackgroundTest -PomeloRenderPages <目录> site
//      得到 <目录>/clean-dark.png、clean-light.png、monitor-dark.png、monitor-light.png（1240×930 pt @2x）
//      英文版：用带 en.lproj 的 App 包运行，并加 -AppleLanguages '(en)'
//   2. swift scripts/site_screenshots.swift <目录> docs/assets [后缀，如 -en]
import AppKit

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("用法：swift scripts/site_screenshots.swift <渲染目录> <输出目录> [文件名后缀]")
    exit(2)
}
let (inDir, outDir) = (args[1], args[2])
let suffix = args.count > 3 ? args[3] : ""

for name in ["clean-dark", "clean-light", "monitor-dark", "monitor-light"] {
    let input = URL(fileURLWithPath: inDir).appendingPathComponent(name + ".png")
    guard let src = NSImage(contentsOf: input)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("跳过 \(name)：读不了 \(input.path)")
        continue
    }
    let w = CGFloat(src.width), h = CGFloat(src.height)
    let s = w / 1240                       // 每 pt 的像素数（@2x 渲染时为 2）
    let outSize = CGSize(width: 1800, height: (1800 * h / w).rounded())
    guard let ctx = CGContext(data: nil, width: src.width, height: src.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
    // 窗口圆角
    let radius = 20 * s
    ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.clip()
    ctx.draw(src, in: CGRect(x: 0, y: 0, width: w, height: h))
    // 红绿灯（隐藏标题栏的窗口：直径 12 pt，圆心距左边 16 / 36 / 56 pt，距顶部 14 pt）
    let colors: [(CGFloat, CGFloat, CGFloat)] = [(1.0, 0.373, 0.341), (0.996, 0.737, 0.180), (0.157, 0.784, 0.251)]
    for (i, c) in colors.enumerated() {
        let center = CGPoint(x: (16 + 20 * CGFloat(i)) * s, y: h - 14 * s)
        let d = 12 * s
        let rect = CGRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d)
        ctx.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1))
        ctx.fillEllipse(in: rect)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.12))
        ctx.setLineWidth(0.5 * s)
        ctx.strokeEllipse(in: rect.insetBy(dx: 0.25 * s, dy: 0.25 * s))
    }
    guard let framed = ctx.makeImage() else { exit(1) }
    // 缩小到官网用的尺寸
    guard let small = CGContext(data: nil, width: Int(outSize.width), height: Int(outSize.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
    small.interpolationQuality = .high
    small.draw(framed, in: CGRect(origin: .zero, size: outSize))
    guard let result = small.makeImage(),
          let png = NSBitmapImageRep(cgImage: result).representation(using: .png, properties: [:]) else { exit(1) }
    let out = URL(fileURLWithPath: outDir).appendingPathComponent(name + suffix + ".png")
    try png.write(to: out)
    print("✅ \(out.path)")
}
