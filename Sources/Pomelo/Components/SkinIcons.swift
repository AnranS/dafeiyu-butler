import AppKit
import DafeiyuWidgetUI

// 跟着形象主题换的两个图标：
//   · SkinMenuBarAvatar 菜单栏数字左边的小头像（和侧边栏一样的圆角方形头像图，彩色）：大肥鱼 / 奶蛙
//   · SkinAppIcon       程序坞图标：奶蛙主题运行时换成奶节风格的图标（奶节黑底板、奶条黄光、托腮的奶蛙）；
//                       大肥鱼主题用 App 包自带的图标。访达、启动台里的图标来自 App 包，改了会破坏签名，所以不动

// MARK: - 菜单栏头像

@MainActor
enum SkinMenuBarAvatar {
    /// 边长（pt），和菜单栏图标一样高
    static let size: CGFloat = 18
    private static var cache: [ThemeSkin: NSImage] = [:]

    /// 彩色头像（不是模板图，系统不会给它着色），和数字画在同一张图里，字的颜色按菜单栏深浅自己选
    static func image(_ skin: ThemeSkin) -> NSImage {
        if let hit = cache[skin] { return hit }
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
