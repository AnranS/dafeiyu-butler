import AppKit
import SwiftUI

// 液态玻璃（Liquid Glass）：
//   · 窗口底：透出桌面（behind-window 模糊）+ 深色压暗 + 几团柔和的彩色光晕（海蓝、海雾、海藻，大肥鱼的海蓝色系），给玻璃“可折射的东西”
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

/// 整个窗口 / 面板的底：桌面模糊 + 压暗 + 彩色光晕（静态，不耗 CPU）
struct GlassBackdrop: View {
    /// 压暗（浅色下是提亮）程度：越大越不透（文字越清楚）
    var dim: Double = 0.62
    var glows = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            VisualEffectBackground()
            Theme.page.opacity(scheme == .dark ? dim : dim * 0.85)
            if glows {
                GeometryReader { g in
                    let w = g.size.width, h = g.size.height
                    ZStack {
                        // 大肥鱼的海蓝色系：主题色（默认海蓝）、鲸鱼发夹的海雾、海藻
                        glow(Theme.accent, size: max(w, h) * 0.55).position(x: w * 0.18, y: h * 0.12)
                        glow(Theme.mist, size: max(w, h) * 0.45).position(x: w * 0.92, y: h * 0.30)
                        glow(Theme.seaweed, size: max(w, h) * 0.50, strength: 0.6).position(x: w * 0.55, y: h * 1.02)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }

    private func glow(_ color: Color, size: CGFloat, strength: Double = 1) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color.opacity((scheme == .dark ? 0.30 : 0.20) * strength), color.opacity(0)], center: .center,
                                 startRadius: 0, endRadius: size / 2))
            .frame(width: size, height: size)
    }
}

// MARK: - 玻璃面板

/// 玻璃表面：macOS 26+ 用系统 Liquid Glass，更早的系统用毛玻璃材质；都会加一圈上亮下暗的高光描边
struct GlassSurface<S: InsettableShape>: ViewModifier {
    var shape: S
    var tint: Color? = nil
    var interactive = false
    var edge = true

    func body(content: Content) -> some View {
        Group {
            if #available(macOS 26.0, *) {
                content.glassEffect(glass, in: shape)
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .background(shape.fill((tint ?? Theme.page2).opacity(tint == nil ? 0.35 : 0.55)))
            }
        }
        .overlay {
            if edge { shape.strokeBorder(GlassEdge.gradient, lineWidth: 1).allowsHitTesting(false) }
        }
    }

    @available(macOS 26.0, *)
    private var glass: Glass {
        var g = Glass.regular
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
    /// 圆角矩形玻璃面板
    func glassPanel(cornerRadius: CGFloat = 16, tint: Color? = nil, interactive: Bool = false, edge: Bool = true) -> some View {
        modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                              tint: tint, interactive: interactive, edge: edge))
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
