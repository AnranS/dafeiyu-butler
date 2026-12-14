import AppKit
import DafeiyuWidgetUI

// 跟着形象主题换的两个图标：
//   · SkinMenuBarAvatar 菜单栏数字左边的小头像：大肥鱼是线条画（单色模板图，系统按菜单栏深浅着色，深色菜单栏上是白线条），
//                       奶蛙是彩色头像图（圆角方形，和侧边栏一样）
//   · SkinAppIcon       程序坞图标：奶蛙主题运行时换成奶节风格的图标（奶节黑底板、奶条黄光、托腮的奶蛙）；
//                       大肥鱼主题用 App 包自带的图标。访达、启动台里的图标来自 App 包，改了会破坏签名，所以不动

// MARK: - 菜单栏头像

@MainActor
enum SkinMenuBarAvatar {
    /// 边长（pt），和菜单栏图标一样高
    static let size: CGFloat = 18
    private static var cache: [ThemeSkin: NSImage] = [:]

    /// isTemplate 为 true 的（大肥鱼线条画）和数字一起当模板图；false 的（奶蛙彩色头像）整张图自己定字的颜色
    static func image(_ skin: ThemeSkin) -> NSImage {
        if let hit = cache[skin] { return hit }
        if skin == .dafeiyu {
            let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
                guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
                drawDafeiyuLines(ctx)
                return true
            }
            img.isTemplate = true
            cache[skin] = img
            return img
        }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: size * 0.26, yRadius: size * 0.26)
            NSGraphicsContext.current?.imageInterpolation = .high
            shape.addClip()
            switch skin {
            case .dafeiyu:
                DafeiyuArt.image("dafeiyu-avatar")?.draw(in: rect)
            case .naiwa:
                // 和 NaiwaArt 一样：深色底板上放托腮的奶蛙
                NSGradient(starting: NSColor(rgb: NaiwaPalette.tile.dark), ending: NSColor(rgb: NaiwaPalette.tileDeep.dark))?.draw(in: rect, angle: -90)
                DafeiyuArt.image("naiwa-avatar")?.draw(in: rect)
            }
            // 一圈很淡的描边，深色菜单栏上也看得出轮廓
            NSColor.white.withAlphaComponent(0.18).setStroke()
            shape.lineWidth = 1
            shape.stroke()
            return true
        }
        img.isTemplate = false
        cache[skin] = img
        return img
    }

    /// 大肥鱼的线条画（y 向下的 18×18）：圆顶长发垂到下巴下面、头顶一撮呆毛、几缕分开的刘海、
    /// 宽圆的 Q 版下巴、半睁着往旁边瞟的眼睛、腮帮里塞着一团饭
    private static func drawDafeiyuLines(_ c: CGContext) {
        c.setStrokeColor(NSColor.black.cgColor)
        c.setFillColor(NSColor.black.cgColor)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        // 头发外轮廓
        c.setLineWidth(1.2)
        let hair = CGMutablePath()
        hair.move(to: CGPoint(x: 2.7, y: 16.4))
        hair.addCurve(to: CGPoint(x: 3.0, y: 8.4), control1: CGPoint(x: 3.4, y: 14.2), control2: CGPoint(x: 2.6, y: 10.6))
        hair.addCurve(to: CGPoint(x: 9, y: 2.9), control1: CGPoint(x: 3.4, y: 5.0), control2: CGPoint(x: 6.0, y: 2.9))
        hair.addCurve(to: CGPoint(x: 15.0, y: 8.4), control1: CGPoint(x: 12.0, y: 2.9), control2: CGPoint(x: 14.6, y: 5.0))
        hair.addCurve(to: CGPoint(x: 15.3, y: 16.4), control1: CGPoint(x: 15.4, y: 10.6), control2: CGPoint(x: 14.6, y: 14.2))
        c.addPath(hair)
        c.strokePath()
        // 呆毛
        c.setLineWidth(1.0)
        let ahoge = CGMutablePath()
        ahoge.move(to: CGPoint(x: 8.8, y: 3.0))
        ahoge.addCurve(to: CGPoint(x: 10.8, y: 0.8), control1: CGPoint(x: 8.7, y: 1.6), control2: CGPoint(x: 9.7, y: 0.8))
        ahoge.addCurve(to: CGPoint(x: 10.5, y: 2.3), control1: CGPoint(x: 11.8, y: 0.8), control2: CGPoint(x: 11.6, y: 2.1))
        c.addPath(ahoge)
        c.strokePath()
        // 刘海
        let bangs = CGMutablePath()
        bangs.move(to: CGPoint(x: 4.3, y: 10.2))
        bangs.addQuadCurve(to: CGPoint(x: 7.4, y: 6.0), control: CGPoint(x: 5.0, y: 7.0))
        bangs.addQuadCurve(to: CGPoint(x: 8.2, y: 9.6), control: CGPoint(x: 7.4, y: 8.2))
        bangs.addQuadCurve(to: CGPoint(x: 10.4, y: 5.8), control: CGPoint(x: 9.0, y: 7.0))
        bangs.addQuadCurve(to: CGPoint(x: 11.0, y: 9.4), control: CGPoint(x: 10.6, y: 8.0))
        bangs.addQuadCurve(to: CGPoint(x: 13.7, y: 10.2), control: CGPoint(x: 12.8, y: 7.6))
        c.addPath(bangs)
        c.strokePath()
        // 脸
        let face = CGMutablePath()
        face.move(to: CGPoint(x: 4.4, y: 10.6))
        face.addCurve(to: CGPoint(x: 13.6, y: 10.6), control1: CGPoint(x: 4.4, y: 16.4), control2: CGPoint(x: 13.6, y: 16.4))
        c.addPath(face)
        c.strokePath()
        // 半睁的眼睛：上眼皮一道，眼珠露下半个、往右瞟
        for ex in [6.6, 11.4] {
            c.move(to: CGPoint(x: ex - 1.3, y: 11.4))
            c.addLine(to: CGPoint(x: ex + 1.3, y: 11.4))
            c.strokePath()
            c.addArc(center: CGPoint(x: ex + 0.35, y: 11.5), radius: 0.95, startAngle: 0, endAngle: .pi, clockwise: false)
            c.fillPath()
        }
        // 腮帮里的一团饭和嘴
        c.setLineWidth(0.8)
        c.strokeEllipse(in: CGRect(x: 6.9, y: 13.3, width: 1.7, height: 1.5))
        c.move(to: CGPoint(x: 9.2, y: 14.1))
        c.addQuadCurve(to: CGPoint(x: 10.6, y: 14.0), control: CGPoint(x: 9.9, y: 14.6))
        c.strokePath()
    }
}

private extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

// MARK: - 程序坞图标

@MainActor
enum SkinAppIcon {
    /// 换成当前形象主题的程序坞图标。程序坞图标从隐藏变成显示（切换激活策略）后也要再调一次
    static func apply(_ skin: ThemeSkin = ThemeSkin.current) {
        switch skin {
        case .dafeiyu: NSApp.applicationIconImage = nil   // nil = 还原成 App 包自带的图标
        case .naiwa: NSApp.applicationIconImage = naiwa
        }
    }

    /// 显示程序坞图标，并换上形象主题的图标
    static func showInDock() {
        NSApp.setActivationPolicy(.regular)
        apply()
    }

    /// 奶蛙的程序坞图标：用绘制回调，程序坞要多大就按多大画，底板边缘一直是清楚的
    static let naiwa: NSImage = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { rect in
        guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
        drawNaiwa(in: ctx, side: rect.width)
        return true
    }

    /// 按 macOS 图标网格画（1024 画布里 824 的超椭圆底板，和 scripts/make_icon.swift 的大肥鱼图标一致），y 向上
    nonisolated static func drawNaiwa(in ctx: CGContext, side: CGFloat) {
        let s = side / 1024
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
            CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: a)
        }
        ctx.saveGState()
        ctx.scaleBy(x: s, y: s)
        ctx.interpolationQuality = .high
        let bgRect = CGRect(x: 100, y: 100, width: 824, height: 824)
        let bg = squircle(bgRect)

        // 底板 + 投影（投影参数不受缩放影响，按尺寸换算）
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14 * s), blur: 30 * s, color: color(0x000000, 0.32))
        ctx.addPath(bg)
        ctx.setFillColor(color(0x0B0B0A))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(bg)
        ctx.clip()
        // 奶节黑：上面略亮
        let dark = CGGradient(colorsSpace: cs, colors: [color(0x26241F), color(0x0B0B0A)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(dark, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 300), options: [.drawsAfterEndLocation])
        // 奶蛙身后一团奶条黄的光
        let glow = CGGradient(colorsSpace: cs, colors: [color(NaiwaPalette.naitiao, 0.55), color(NaiwaPalette.orange, 0.18), color(NaiwaPalette.orange, 0)] as CFArray,
                              locations: [0, 0.55, 1])!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 590, y: 470), startRadius: 0,
                               endCenter: CGPoint(x: 590, y: 470), endRadius: 470, options: [])
        // 托腮的奶蛙从右下角探出来：头像图的右边和底边是裁过的（身子还往外延伸），
        // 贴着右下角放，裁口正好藏在底板外面；左边和上面留出奶节黑
        if let art = DafeiyuArt.image("naiwa-avatar")?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let w: CGFloat = 690
            ctx.draw(art, in: CGRect(x: 934 - w, y: 92, width: w, height: w))
        }
        // 顶部一点玻璃反光
        let sheen = CGGradient(colorsSpace: cs, colors: [color(0xFFFFFF, 0.12), color(0xFFFFFF, 0)] as CFArray, locations: nil)!
        ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 720), options: [])
        ctx.restoreGState()

        // 边缘一圈细细的亮边
        ctx.addPath(squircle(bgRect.insetBy(dx: 2.5, dy: 2.5)))
        ctx.setLineWidth(5)
        ctx.setStrokeColor(color(0xFFFFFF, 0.16))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 超椭圆（squircle），比普通圆角矩形更接近 macOS 图标外形
    nonisolated private static func squircle(_ rect: CGRect, n: CGFloat = 5) -> CGPath {
        let path = CGMutablePath()
        let a = rect.width / 2, b = rect.height / 2, c = CGPoint(x: rect.midX, y: rect.midY)
        let steps = 360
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
}
