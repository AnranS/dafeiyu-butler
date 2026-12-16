// 官网 / README 截图的后期：给离屏渲染的整窗截图加上窗口圆角和红绿灯，缩小到 1800 像素宽。
//   1. 渲染（调试版，不影响正在运行的大肥鱼管家）：
//        .build/debug/DafeiyuApp -PomeloBackgroundTest -PomeloRenderPages <目录> site
//      得到 <目录>/clean-dark.png、clean-light.png、monitor-dark.png、monitor-light.png（1240×930 pt @2x）
//      英文版：用带 en.lproj 的 App 包运行，并加 -AppleLanguages '(en)'
//   2. swift scripts/site_screenshots.swift <目录> docs/assets [后缀，如 -en]
//   官网“界面”一节换主题色的那一组（-PomeloRenderPages <目录> site-accents 渲染出来的）：
//        SITE_JPEG_WIDTH=1200 swift scripts/site_screenshots.swift <目录> docs/assets/looks [后缀]
//      处理目录里所有 PNG，缩到给定宽度、存成 JPEG（几十张，PNG 太大）；圆角外面按深浅填上页面底色
import AppKit

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("用法：swift scripts/site_screenshots.swift <渲染目录> <输出目录> [文件名后缀]")
    exit(2)
}
let (inDir, outDir) = (args[1], args[2])
let suffix = args.count > 3 ? args[3] : ""

let jpegWidth = ProcessInfo.processInfo.environment["SITE_JPEG_WIDTH"].flatMap { Int($0) }
let names: [String] = jpegWidth == nil ? ["clean-dark", "clean-light", "monitor-dark", "monitor-light"]
    : ((try? FileManager.default.contentsOfDirectory(atPath: inDir)) ?? []).filter { $0.hasSuffix(".png") }
        .map { String($0.dropLast(4)) }.sorted()

for name in names {
    let input = URL(fileURLWithPath: inDir).appendingPathComponent(name + ".png")
    guard let src = NSImage(contentsOf: input)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("跳过 \(name)：读不了 \(input.path)")
        continue
    }
    let w = CGFloat(src.width), h = CGFloat(src.height)
    let s = w / 1240                       // 每 pt 的像素数（@2x 渲染时为 2）
    let outWidth = CGFloat(jpegWidth ?? 1800)
    let outSize = CGSize(width: outWidth, height: (outWidth * h / w).rounded())
    guard let ctx = CGContext(data: nil, width: src.width, height: src.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
    // JPEG 没有透明：圆角外面先填上官网页面的底色（深色页面 / 浅色页面）
    if jpegWidth != nil {
        let light = name.hasSuffix("-light")
        ctx.setFillColor(light ? CGColor(srgbRed: 0.93, green: 0.95, blue: 0.97, alpha: 1) : CGColor(srgbRed: 0.04, green: 0.04, blue: 0.05, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    }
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
    guard let result = small.makeImage() else { exit(1) }
    let rep = NSBitmapImageRep(cgImage: result)
    let data = jpegWidth != nil ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82])
                                : rep.representation(using: .png, properties: [:])
    guard let data else { exit(1) }
    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    let out = URL(fileURLWithPath: outDir).appendingPathComponent(name + suffix + (jpegWidth != nil ? ".jpg" : ".png"))
    try data.write(to: out)
    print("✅ \(out.path)")
}
