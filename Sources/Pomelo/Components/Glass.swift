import AppKit
import SwiftUI

// 液态玻璃（Liquid Glass）：
//   · 窗口底：透出桌面（behind-window 模糊）+ 压暗 + 当前形象主题的背景氛围（大肥鱼是深海：漂移的光晕、斜照的光线、上浮的气泡；奶蛙是奶节氛围：奶黄 / 奶橙 / 嫩绿的光晕、上浮的奶泡、暗处的绿眼睛），给玻璃“可折射的东西”
//   · 侧边栏、卡片、底部操作栏、菜单栏面板：玻璃面板
//   · 主按钮、扫描球：可交互的彩色玻璃
// macOS 26+ 用系统的 glassEffect；更早的系统退回到毛玻璃材质 + 高光描边，外观接近。

// MARK: - 窗口背景

/// AppKit 的毛玻璃视图（透出窗口后面的桌面）
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blending
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.blendingMode = blending
    }
}

/// 整个窗口 / 面板的底：桌面模糊 + 压暗 + 背景氛围（深海或奶节氛围，见 Vivid.swift / Naiwa.swift）。
/// 动画交给 Core Animation、帧率压低；“减弱动态效果”时、窗口不在屏幕上时静止。
struct GlassBackdrop: View {
    /// 压暗（浅色下是提亮）程度：越大越不透（文字越清楚）
    var dim: Double = 0.62
    var glows = true
    /// 星空背景里画不画星座（主窗口画；菜单栏面板、启动器只要星空）
    var constellation = false
    /// 读背景的设置（有的窗口没放 AppModel，那就按默认的星空）
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowOnScreen) private var onScreen

    var body: some View {
        ZStack {
            VisualEffectBackground()
            Theme.page.opacity(ThemeSkin.current.backdropDim(scheme == .dark ? dim : dim * 0.85))
            if glows {
                // 光晕颜色跟着形象主题走（ThemeSkin.glows）；窗口不在屏幕上时停下来
                AmbientLayer(dark: scheme == .dark, animated: !reduceMotion && onScreen,
                             style: model?.prefs.backgroundStyle ?? "stars", showsConstellation: constellation,
                             constellationMode: model?.prefs.constellationMode ?? "rotate")
                    .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - 玻璃面板

/// 玻璃表面：macOS 26+ 用系统 Liquid Glass，更早的系统用毛玻璃材质；都会加一圈上亮下暗的高光描边。
/// clear：通透的玻璃（卡片、侧边栏这种大面板用）——背景的星空、星座要能透过来；标准玻璃磨砂太重，细线和小星星一糊就没了
struct GlassSurface<S: InsettableShape>: ViewModifier {
    var shape: S
    var tint: Color? = nil
    var interactive = false
    var edge = true
    var clear = false

    func body(content: Content) -> some View {
        Group {
            if #available(macOS 26.0, *) {
                content.glassEffect(glass, in: shape)
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .background(shape.fill((tint ?? Theme.page2).opacity(tint == nil ? (clear ? 0.18 : 0.35) : 0.55)))
            }
        }
        .overlay {
            if edge { shape.strokeBorder(GlassEdge.gradient, lineWidth: 1).allowsHitTesting(false) }
        }
    }

    @available(macOS 26.0, *)
    private var glass: Glass {
        var g = clear && tint == nil ? Glass.clear : Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}

/// 玻璃边缘的高光：顶部亮、底部暗，像光从上方照下来
enum GlassEdge {
    static var gradient: LinearGradient { LinearGradient(
        colors: [Theme.dyn(0xFFFFFF, 0xFFFFFF, darkAlpha: 0.26, lightAlpha: 0.95), Theme.overlay(0.08),
                 Theme.overlay(0.04), Theme.overlay(0.12)],
        startPoint: .top, endPoint: .bottom) }
}

extension View {
    /// 圆角矩形玻璃面板（卡片、侧边栏）：通透的玻璃，背景透得过来
    func glassPanel(cornerRadius: CGFloat = 16, tint: Color? = nil, interactive: Bool = false, edge: Bool = true) -> some View {
        modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                              tint: tint, interactive: interactive, edge: edge, clear: true))
    }

    /// 胶囊形玻璃
    func glassCapsule(tint: Color? = nil, interactive: Bool = false, edge: Bool = true) -> some View {
        modifier(GlassSurface(shape: Capsule(), tint: tint, interactive: interactive, edge: edge))
    }

    /// 圆形玻璃
    func glassCircle(tint: Color? = nil, interactive: Bool = false, edge: Bool = true) -> some View {
        modifier(GlassSurface(shape: Circle(), tint: tint, interactive: interactive, edge: edge))
    }
}

/// 把一组玻璃元素放在同一个容器里（macOS 26+ 会合并渲染、相邻时互相融合；更早的系统原样显示）
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}
