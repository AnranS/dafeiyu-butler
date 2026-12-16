import AppKit
import CoreText
import SwiftUI
import PomeloCore
import DafeiyuWidgetUI

// 版式和控件取自 UI Moments（https://github.com/guanmo-ai/ui-moments，MIT）：
// 卡片“舞台 + 标题条”、Geist / Geist Mono 字体、cubic-bezier(.16,1,.3,1) 缓动。
// 深色 / 浅色两套令牌，底色和文字跟着形象主题（Skins.swift）：大肥鱼是海蓝色系（DafeiyuPalette，深海 / 海雾白），
//   奶蛙取自奶家人的奶节生态设计（NaiwaPalette，奶节黑 / 奶油白）。
//   · 主题色（每个形象主题一组，可切换）：主按钮、开关、勾选、进度、选中态
//   · 指标色：CPU / GPU / 内存 / 磁盘 / 网络 / 温度 / 电池各有固定颜色，所有页面一致
//   · 语义色：安全绿、注意黄、危险红

// MARK: - 外观与主题色

/// 外观：跟随系统 / 深色 / 浅色
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, dark, light
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return L("跟随系统")
        case .dark: return L("深色")
        case .light: return L("浅色")
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .dark: return .dark
        case .light: return .light
        }
    }
}

/// 主题色（强调色），每种有深色 / 浅色两档，保证对比度。每个形象主题有自己的一组（ThemeSkin.accents）：
/// 大肥鱼取自大肥鱼形象（海蓝……海藻），奶蛙取自奶家人的奶节生态设计和表情包“模式”（奶条黄、蛙眼绿、奶橙、粉奶、平静蓝、愤怒红）
enum ThemeAccent: String, CaseIterable, Identifiable {
    case whale, deepSea, mist, peach, caramel, seaweed
    case naiYellow, frog, naiOrange, naiPink, calm, angry
    var id: String { rawValue }
    var title: String {
        switch self {
        case .whale: return L("海蓝")
        case .deepSea: return L("深海")
        case .mist: return L("海雾")
        case .peach: return L("珊瑚")
        case .caramel: return L("沙滩")
        case .seaweed: return L("海藻")
        case .naiYellow: return L("奶条黄")
        case .frog: return L("蛙眼绿")
        case .naiOrange: return L("奶橙")
        case .naiPink: return L("粉奶")
        case .calm: return L("平静蓝")
        case .angry: return L("愤怒红")
        }
    }
    var pair: DafeiyuPalette.Pair {
        switch self {
        case .whale: return DafeiyuPalette.whale
        case .deepSea: return DafeiyuPalette.deepSea
        case .mist: return DafeiyuPalette.mistBlue
        case .peach: return DafeiyuPalette.peachy
        case .caramel: return DafeiyuPalette.caramelPair
        case .seaweed: return DafeiyuPalette.seaweed
        case .naiYellow: return NaiwaPalette.yellow
        case .frog: return NaiwaPalette.frog
        case .naiOrange: return NaiwaPalette.orangePair
        case .naiPink: return NaiwaPalette.pink
        case .calm: return NaiwaPalette.calm
        case .angry: return NaiwaPalette.angry
        }
    }

    /// 主题色上用深色字（奶蛙的几种颜色都很亮：实色底 + 深色字，像奶节生态黑底黄蛙的图标）；
    /// 大肥鱼的主题色在浅色外观里够深，用白字
    var prefersDarkText: Bool {
        switch self {
        case .naiYellow, .frog, .naiOrange, .naiPink, .calm, .angry: return true
        default: return false
        }
    }
    private static let onColors: [ThemeAccent: Color] = Dictionary(uniqueKeysWithValues: allCases.map {
        ($0, $0.prefersDarkText ? Theme.dyn(NaiwaPalette.onAccent) : Theme.dyn(0x0B0B0D, 0xFFFFFF))
    })
    /// 放在主题色上的字和图标
    var onColor: Color { Self.onColors[self] ?? Theme.dyn(0x0B0B0D, 0xFFFFFF) }
    /// 每种颜色只建一次（同一个颜色对象，SwiftUI 比较时不会当成变了）
    private static let colors: [ThemeAccent: Color] = Dictionary(uniqueKeysWithValues: allCases.map { ($0, Theme.dyn($0.pair)) })
    var color: Color { Self.colors[self] ?? Theme.dyn(pair) }

    /// 读偏好里保存的值：2.0 之前的主题色（靛蓝、柚子粉、橙、青绿、紫、蓝）换成最接近的新颜色
    init(stored: String) {
        if let a = ThemeAccent(rawValue: stored) {
            self = a
            return
        }
        switch stored {
        case "pomelo": self = .peach
        case "orange": self = .caramel
        case "teal": self = .seaweed
        case "purple": self = .deepSea
        default: self = .whale   // indigo（原来的默认）、blue
        }
    }

    /// 当前主题色（启动时从偏好读取，切换后整棵视图会刷新）
    nonisolated(unsafe) static var current: ThemeAccent = .whale
}

// MARK: - 颜色令牌（深色 / 浅色各一套，随外观自动切换）

enum Theme {
    /// 随外观变化的颜色：深色用 dark，浅色用 light
    static func dyn(_ pair: DafeiyuPalette.Pair, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> Color {
        dyn(pair.dark, pair.light, darkAlpha: darkAlpha, lightAlpha: lightAlpha)
    }

    static func dyn(_ dark: UInt32, _ light: UInt32, darkAlpha: CGFloat = 1, lightAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }

    /// 前景叠加色：深色下是白色、浅色下是黑色（用于半透明填充、描边）
    static func overlay(_ alpha: CGFloat) -> Color {
        dyn(0xFFFFFF, 0x000000, darkAlpha: alpha, lightAlpha: alpha * 0.8)
    }

    /// 投影色：浅色下自动变淡（大肥鱼带一点海蓝，奶蛙带一点暖棕）
    static func shade(_ alpha: CGFloat) -> Color {
        dyn(ThemeSkin.current.palette.shadow, darkAlpha: alpha, lightAlpha: alpha * 0.32)
    }

    /// 当前形象主题的底色和文字（换主题时整棵视图按新的 id 重建，重新取这里的值）
    private static var skin: SkinTokens { ThemeSkin.current.tokens }

    // 页面与表面：大肥鱼是深海 / 海雾白，奶蛙是奶节黑 / 奶油白
    static var page: Color { skin.page }
    static var page2: Color { skin.page2 }          // 卡片底色
    static var surface: Color { skin.surface }      // 卡片“舞台”区
    static var surface2: Color { skin.surface2 }    // 按钮悬停
    static var raised: Color { skin.raised }        // 按钮 / 旋钮
    static var hover: Color { skin.hover }

    // 文字：浅色外观用深海蓝墨色 / 深棕黑
    static var ink: Color { skin.ink }
    static var ink2: Color { skin.ink2 }
    static var ink3: Color { skin.ink3 }
    static var ink4: Color { skin.ink4 }
    static var onInk: Color { skin.page }

    // 线与轨道
    static let line = overlay(0.11)
    static let line2 = overlay(0.24)
    static let rail = overlay(0.14)
    static let soft = overlay(0.10)
    static let glow = overlay(0.06)

    // 强调色（用户可在主题里切换）
    static var accent: Color { ThemeAccent.current.color }
    static var accentSoft: Color { accent.opacity(0.22) }
    static var onAccent: Color { ThemeAccent.current.onColor }

    // 语义色
    static let ok = dyn(0x4ADE80, 0x16A34A)
    static let warn = dyn(0xFBBF24, 0xD97706)
    static let danger = dyn(0xF87171, 0xDC2626)

    // 大肥鱼的颜色：海蓝、海雾、海藻（页面光晕）、珊瑚（AI 用量里的 Claude）
    static let whale = dyn(DafeiyuPalette.whale)
    static let mist = dyn(DafeiyuPalette.mistBlue)
    static let seaweed = dyn(DafeiyuPalette.seaweed)
    static let peach = dyn(DafeiyuPalette.peachy)

    // 调色板（深色用 400 档、浅色用 600 档；蓝色换成海蓝）
    static let blue = whale
    static let sky = dyn(0x38BDF8, 0x0284C7)
    static let cyan = dyn(0x22D3EE, 0x0891B2)
    static let teal = dyn(0x2DD4BF, 0x0D9488)
    static let green = dyn(0x4ADE80, 0x16A34A)
    static let lime = dyn(0xA3E635, 0x65A30D)
    static let amber = dyn(0xFBBF24, 0xD97706)
    static let orange = dyn(0xFB923C, 0xEA580C)
    static let pink = dyn(0xF472B6, 0xDB2777)
    static let purple = dyn(0xC084FC, 0x9333EA)

    // 指标色：同一指标在概览、曲线、菜单栏面板里用同一种颜色
    static let cpu = blue
    static let cpuEfficiency = cyan
    /// 每组核心的颜色：最快的一组（0）蓝色，其余青色
    static func cpuTier(_ tier: Int) -> Color { tier == 0 ? cpu : cpuEfficiency }
    static let gpu = purple
    static let gpuTiler = pink
    static let memory = green
    static let disk = teal
    static let diskWrite = pink
    static let download = sky
    static let upload = orange
    static let temperature = orange
    static let battery = lime
    static let fan = sky

    // 旧名字（保持现有页面代码可用）
    static var raisedHover: Color { surface2 }
    static let hairline = line
    static var textPrimary: Color { ink }
    static var textSecondary: Color { ink3 }
    static var textTertiary: Color { ink4 }

    /// 多系列图表 / 占比条的颜色
    static let series: [Color] = [green, amber, pink, blue]
    /// 树图等分类着色（避开红色，红色只表示危险）
    static var categorical: [Color] { [blue, purple, teal, amber, pink, green, orange, sky, lime, accent] }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

// MARK: - 动效（ui-moments 的缓动曲线）

enum Motion {
    /// --ease: cubic-bezier(.16,1,.3,1)，0.2s
    static let ease = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.2)
    /// 较慢的同款缓动（0.7s），用于数值、进度
    static let easeSlow = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.7)
    /// --spring: cubic-bezier(.3,1.45,.5,1)，带一点回弹
    static func spring(_ duration: Double = 0.45) -> Animation { .timingCurve(0.3, 1.45, 0.5, 1, duration: duration) }
    /// 按下：45ms，cubic-bezier(.2,.8,.2,1)
    static let press = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.045)
    /// 松开回弹：cubic-bezier(.2,.9,.34,1.16)
    static let release = Animation.timingCurve(0.2, 0.9, 0.34, 1.16, duration: 0.3)
    /// 换页：新页面淡入上移（同 --ease 的曲线，稍长一点）
    static let pageIn = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.34)
    /// 侧边栏选中的底色滑到新的一项：带一点点回弹
    static let slide = Animation.timingCurve(0.3, 1.18, 0.5, 1, duration: 0.36)
}

// MARK: - 字体：Geist / Geist Mono（OFL 1.1，随 App 打包在 Resources/Fonts）

enum PomeloFonts {
    private(set) static var available = false

    /// 启动时调用一次：从 App 包（或开发时的仓库目录）注册字体，仅对本进程生效
    static func register() {
        guard !available else { return }
        var dirs: [URL] = []
        if let res = Bundle.main.resourceURL { dirs.append(res.appendingPathComponent("Fonts")) }
        #if DEBUG
        // swift run 时没有 App 包，回退到仓库里的 Resources/Fonts（仅调试构建，避免把本机路径编进发布包）
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        dirs.append(repo.appendingPathComponent("Resources/Fonts"))
        #endif
        for dir in dirs {
            let files = ["Geist-latin-wght.woff2", "GeistMono-latin-wght.woff2"].map { dir.appendingPathComponent($0) }
            guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { continue }
            for f in files { _ = CTFontManagerRegisterFontsForURL(f as CFURL, .process, nil) }
            // 注册失败（或已注册）时以“能否按名字取到字体”为准
            available = NSFont(name: "Geist-Regular", size: 12) != nil && NSFont(name: "GeistMono-Regular", size: 12) != nil
            if available { return }
        }
    }
}

extension Font {
    /// 正文字体：Geist（中文自动回退到苹方）
    static func geist(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        PomeloFonts.available ? .custom("Geist", fixedSize: size).weight(weight) : .system(size: size, weight: weight)
    }

    /// 等宽字体：Geist Mono（数字、编号、速率）
    static func geistMono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        PomeloFonts.available ? .custom("Geist Mono", fixedSize: size).weight(weight) : .system(size: size, weight: weight, design: .monospaced)
    }

    // 统一字号阶梯（替代系统的 caption / callout / headline…，避免字体混杂）
    static var uiCaption2: Font { geist(10.5) }
    static var uiCaption: Font { geist(11.5) }
    static var uiCallout: Font { geist(12.5) }
    static var uiBody: Font { geist(13) }
    static var uiHeadline: Font { geist(14, .semibold) }
    static var uiTitle3: Font { geist(16, .semibold) }
    static var uiTitle2: Font { geist(19, .semibold) }
}

// MARK: - 按钮：ui-moments 的 .pill

/// 胶囊按钮。secondary = 深色胶囊 + 1px 描边；primary = 靛蓝胶囊 + 黑字。
/// 按下：缩到 0.95、透明度 0.78（45ms），松开带回弹。
struct StudioButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet }
    var kind: Kind = .secondary
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, kind: kind, large: large)
    }

    private struct PillBody: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        let large: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.colorScheme) private var scheme
        @State private var hover = false

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .font(.geist(large ? 14 : 12.5, kind == .primary ? .semibold : .medium))
                .lineLimit(1)
                .padding(.horizontal, large ? 20 : (kind == .quiet ? 10 : 14))
                .frame(height: large ? 40 : 28)
                .foregroundStyle(foreground)
                .background { Capsule().fill(background) }
                .modifier(PrimaryGlass(on: glassy, light: solidPrimary))
                .modifier(SecondaryGlass(on: secondaryGlassy))
                .overlay {
                    if kind == .secondary {
                        Capsule().strokeBorder(hover && enabled ? AnyShapeStyle(Theme.line2) : AnyShapeStyle(GlassEdge.gradient), lineWidth: 1)
                    }
                }
                .shadow(color: kind == .primary && enabled ? Theme.accent.opacity(hover ? 0.45 : 0.3) : Theme.shade(kind == .quiet ? 0 : 0.25),
                        radius: kind == .primary ? 10 : 1, y: kind == .primary ? 3 : 1)
                .opacity(pressed ? 0.78 : (hover && enabled ? 0.96 : 1))
                .scaleEffect(pressed ? 0.95 : 1)
                .animation(pressed ? Motion.press : Motion.release, value: pressed)
                .animation(Motion.ease, value: hover)
                .contentShape(Capsule())
                .onHover { hover = $0 }
        }

        /// 主按钮在 macOS 26+ 用彩色液态玻璃
        private var glassy: Bool {
            guard kind == .primary, enabled else { return false }
            if #available(macOS 26.0, *) { return true }
            return false
        }

        /// 次要按钮在 macOS 26+ 用可交互的透明玻璃（按下时有系统的玻璃反馈）
        private var secondaryGlassy: Bool {
            guard kind == .secondary, enabled else { return false }
            if #available(macOS 26.0, *) { return true }
            return false
        }

        /// 主按钮用接近实色的底：浅色外观（半透明会被冲淡），以及奶蛙这类很亮的主题色（配深色字）
        private var solidPrimary: Bool { scheme == .light || ThemeAccent.current.prefersDarkText }

        private var foreground: Color {
            switch kind {
            case .primary:
                if glassy { return ThemeAccent.current.prefersDarkText ? Theme.onAccent : .white }
                return Theme.onAccent.opacity(enabled ? 1 : 0.5)
            case .secondary, .quiet: return (hover ? Theme.ink : Theme.ink2).opacity(enabled ? 1 : 0.4)
            }
        }

        private var background: Color {
            switch kind {
            case .primary:
                // 浅色模式下半透明的蓝色会被浅色背景冲淡、白字看不清，所以用实色
                guard glassy else { return enabled ? Theme.accent : Theme.ink4 }
                return solidPrimary ? Theme.accent.opacity(hover ? 1 : 0.92) : Theme.accent.opacity(hover ? 0.5 : 0.38)
            case .secondary:
                // 玻璃本身已经有底色，叠一层很淡的就够了
                if secondaryGlassy { return Theme.overlay(hover ? 0.08 : 0.02) }
                return Theme.overlay(hover && enabled ? 0.13 : 0.075)
            case .quiet: return hover && enabled ? Theme.glow : .clear
            }
        }
    }
}

/// 主按钮的彩色玻璃（macOS 26+）
private struct PrimaryGlass: ViewModifier {
    var on: Bool
    var light = false
    func body(content: Content) -> some View {
        if on, #available(macOS 26.0, *) {
            content.glassEffect(.regular.tint(Theme.accent.opacity(light ? 0.95 : 0.75)).interactive(), in: Capsule())
        } else {
            content
        }
    }
}

/// 次要按钮的透明玻璃（macOS 26+）
private struct SecondaryGlass: ViewModifier {
    var on: Bool
    func body(content: Content) -> some View {
        if on, #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content
        }
    }
}

/// 空状态 / 引导页的大图标：ui-moments 卡片舞台里的圆形底座
struct HeroIcon: View {
    let symbol: String
    var body: some View {
        ZStack {
            Circle().fill(Theme.accent.opacity(0.12))
            Circle().strokeBorder(Theme.accent.opacity(0.3), lineWidth: 1)
            Image(systemName: symbol.replacingOccurrences(of: ".fill", with: ""))
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(Theme.accent)
        }
        .frame(width: 96, height: 96)
        .shadow(color: Theme.shade(0.5), radius: 1, y: 1)
        .shadow(color: Theme.shade(0.35), radius: 12, y: 8)
    }
}
