import AppKit
import DafeiyuWidgetUI

// 跟着形象主题换的两个图标：
//   · SkinGlyph   菜单栏左边的小图标（单色模板图，系统按菜单栏深浅自动着色）：大肥鱼是一条圆滚滚的胖鱼，
//                 奶蛙是头窄身子胖的梨形、顶着两只往左上瞟的凸眼、半透明的肚皮
//   · SkinAppIcon 程序坞图标：奶蛙主题运行时换成奶节风格的图标（奶节黑底板、奶条黄光、托腮的奶蛙）；
//                 大肥鱼主题用 App 包自带的图标。访达、启动台里的图标来自 App 包，改了会破坏签名，所以不动

// MARK: - 菜单栏图标

enum SkinGlyph {
    /// 图标占的宽度（pt），高度同宽
    static let size: CGFloat = 18

    /// 在 y 向下、原点在左上角的 18×18 区域里画（只有透明度有意义，颜色交给模板图着色）
    static func draw(_ skin: ThemeSkin, in ctx: CGContext) {
        ctx.saveGState()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.setStrokeColor(NSColor.black.cgColor)
        switch skin {
        case .dafeiyu: fish(ctx)
        case .naiwa: frog(ctx)
        }
        ctx.restoreGState()
    }

    private static func frog(_ ctx: CGContext) {
        // 梨形身体：头窄、下面胖
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 9, y: 3.6))
        body.addCurve(to: CGPoint(x: 16.8, y: 14.4), control1: CGPoint(x: 13.4, y: 3.6), control2: CGPoint(x: 16.8, y: 9.4))
        body.addCurve(to: CGPoint(x: 14.0, y: 17.4), control1: CGPoint(x: 16.8, y: 16.4), control2: CGPoint(x: 15.8, y: 17.4))
        body.addLine(to: CGPoint(x: 4.0, y: 17.4))
        body.addCurve(to: CGPoint(x: 1.2, y: 14.4), control1: CGPoint(x: 2.2, y: 17.4), control2: CGPoint(x: 1.2, y: 16.4))
        body.addCurve(to: CGPoint(x: 9, y: 3.6), control1: CGPoint(x: 1.2, y: 9.4), control2: CGPoint(x: 4.6, y: 3.6))
        body.closeSubpath()
        ctx.addPath(body)
        ctx.fillPath()
        // 两只凸眼顶在头上：先画实心圆，再挖出眼白
        let r: CGFloat = 3.3, white = r - 1.05
        let eyes = [CGPoint(x: 5.3, y: 4.4), CGPoint(x: 12.7, y: 4.4)]
        for e in eyes { ctx.fillEllipse(in: CGRect(x: e.x - r, y: e.y - r, width: r * 2, height: r * 2)) }
        ctx.setBlendMode(.clear)
        for e in eyes { ctx.fillEllipse(in: CGRect(x: e.x - white, y: e.y - white, width: white * 2, height: white * 2)) }
        // 嘴：又宽又平的一道（发呆的样子）
        ctx.setLineWidth(0.9)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 5.6, y: 10.1))
        ctx.addQuadCurve(to: CGPoint(x: 12.6, y: 9.7), control: CGPoint(x: 9.2, y: 10.9))
        ctx.strokePath()
        ctx.setBlendMode(.normal)
        // 瞳孔一起往左上瞟
        let p: CGFloat = 1.15
        for e in eyes { ctx.fillEllipse(in: CGRect(x: e.x - 0.75 - p, y: e.y - 0.35 - p, width: p * 2, height: p * 2)) }
        // 肚皮：挖掉一半透明度
        ctx.setBlendMode(.destinationOut)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.5).cgColor)
        ctx.fillEllipse(in: CGRect(x: 4.6, y: 12.0, width: 8.8, height: 6.6))
    }

    private static func fish(_ ctx: CGContext) {
        // 圆滚滚的身体，头朝左
        let body = CGMutablePath()
        body.move(to: CGPoint(x: 1.6, y: 11.0))
        body.addCurve(to: CGPoint(x: 8.2, y: 4.4), control1: CGPoint(x: 1.6, y: 7.2), control2: CGPoint(x: 4.6, y: 4.4))
        body.addCurve(to: CGPoint(x: 14.0, y: 11.0), control1: CGPoint(x: 11.8, y: 4.4), control2: CGPoint(x: 14.0, y: 7.4))
        body.addCurve(to: CGPoint(x: 8.2, y: 17.4), control1: CGPoint(x: 14.0, y: 14.6), control2: CGPoint(x: 11.6, y: 17.4))
        body.addCurve(to: CGPoint(x: 1.6, y: 11.0), control1: CGPoint(x: 4.6, y: 17.4), control2: CGPoint(x: 1.6, y: 14.8))
        body.closeSubpath()
        ctx.addPath(body)
        ctx.fillPath()
        // 带凹口的尾巴
        let tail = CGMutablePath()
        tail.move(to: CGPoint(x: 12.4, y: 11.0))
        tail.addCurve(to: CGPoint(x: 17.4, y: 6.8), control1: CGPoint(x: 14.0, y: 9.2), control2: CGPoint(x: 15.6, y: 7.4))
        tail.addQuadCurve(to: CGPoint(x: 17.4, y: 15.2), control: CGPoint(x: 15.6, y: 11.0))
        tail.addCurve(to: CGPoint(x: 12.4, y: 11.0), control1: CGPoint(x: 15.6, y: 14.6), control2: CGPoint(x: 14.0, y: 12.8))
        tail.closeSubpath()
        ctx.addPath(tail)
        ctx.fillPath()
        // 背鳍
        let fin = CGMutablePath()
        fin.move(to: CGPoint(x: 6.4, y: 4.9))
        fin.addQuadCurve(to: CGPoint(x: 11.4, y: 5.2), control: CGPoint(x: 10.2, y: 1.9))
        fin.closeSubpath()
        ctx.addPath(fin)
        ctx.fillPath()
        // 嘴前面吐的两个泡泡
        ctx.setLineWidth(0.9)
        ctx.strokeEllipse(in: CGRect(x: 1.0, y: 1.6, width: 2.6, height: 2.6))
        ctx.fillEllipse(in: CGRect(x: 3.5, y: 4.6, width: 1.4, height: 1.4))
        // 挖出眼睛和笑嘴
        ctx.setBlendMode(.clear)
        ctx.fillEllipse(in: CGRect(x: 3.6, y: 7.6, width: 3.8, height: 3.8))
        ctx.setLineWidth(1.0)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: 4.4, y: 13.4))
        ctx.addQuadCurve(to: CGPoint(x: 8.0, y: 13.0), control: CGPoint(x: 6.3, y: 14.8))
        ctx.strokePath()
        ctx.setBlendMode(.normal)
        ctx.fillEllipse(in: CGRect(x: 4.4, y: 8.6, width: 1.9, height: 1.9))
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
