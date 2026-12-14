import SwiftUI
import PomeloCore

// 主题切换：侧边栏顶部的两个小按钮 + 设置页的“外观”分区（形象主题、深浅色、主题色）

/// 月亮 / 太阳：一键在深色和浅色之间切换
struct ThemeToggleButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {
            withAnimation(Motion.ease) {
                model.prefs.appearanceMode = scheme == .dark ? .light : .dark
            }
        } label: {
            Image(systemName: scheme == .dark ? "moon.stars.fill" : "sun.max.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(scheme == .dark ? Theme.accent : Theme.amber)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(IconCircleButtonStyle())
        .help(scheme == .dark ? "切换到浅色" : "切换到深色")
    }
}

/// 调色盘：弹出形象主题、外观和主题色选择
struct ThemePaletteButton: View {
    @Environment(AppModel.self) private var model
    @State private var show = false

    var body: some View {
        Button { show.toggle() } label: {
            Image(systemName: "paintpalette.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
        }
        .buttonStyle(IconCircleButtonStyle())
        .help("主题")
        .popover(isPresented: $show, arrowEdge: .bottom) {
            ThemePicker()
                .environment(model)
                .padding(16)
                .frame(width: 280)
                .momentsAppearance(model.prefs.appearanceMode.colorScheme)
        }
    }
}

/// 形象主题 + 外观 + 主题色选择（弹出框内容）
struct ThemePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let prefs = model.prefs
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(text: L("形象主题"))
            SkinPicker(selection: Binding(get: { prefs.themeSkin }, set: { prefs.themeSkin = $0 }))
            Eyebrow(text: L("外观"))
            LeafTabs(options: AppearanceMode.allCases.map { ($0, $0.title) },
                     selection: Binding(get: { prefs.appearanceMode }, set: { prefs.appearanceMode = $0 }),
                     itemWidth: 76)
            Eyebrow(text: L("主题色"))
            AccentSwatches(skin: prefs.themeSkin,
                           selection: Binding(get: { prefs.themeAccent }, set: { prefs.themeAccent = $0 }))
        }
    }
}

/// 形象主题：每个主题一张小卡片（头像 + 名字），选中的描一圈主题色
struct SkinPicker: View {
    @Binding var selection: ThemeSkin

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ThemeSkin.allCases) { skin in
                let selected = skin == selection
                Button { selection = skin } label: {
                    HStack(spacing: 7) {
                        SkinAvatar(skin: skin, size: 22)
                        Text(skin.title)
                            .font(.uiBody.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(minWidth: 96, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Theme.accentSoft : Theme.overlay(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Theme.accent : Theme.line, lineWidth: selected ? 1.5 : 1))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// 主题色色块：选中的外面一圈描边 + 对勾（只列当前形象主题的那一组）
struct AccentSwatches: View {
    var skin: ThemeSkin = ThemeSkin.current
    @Binding var selection: ThemeAccent

    var body: some View {
        HStack(spacing: 10) {
            ForEach(skin.accents) { a in
                let selected = a == selection
                Button { withAnimation(Motion.spring(0.4)) { selection = a } } label: {
                    ZStack {
                        Circle().fill(a.color).frame(width: 22, height: 22)
                        if selected {
                            CheckStroke()
                                .stroke(Theme.onAccent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                                .frame(width: 12, height: 12)
                        }
                    }
                    .padding(3)
                    .overlay(Circle().strokeBorder(selected ? a.color : .clear, lineWidth: 1.5))
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(a.title)
            }
        }
    }
}

/// 26pt 圆形小图标按钮（半透明底 + 玻璃高光描边）
struct IconCircleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IconBody(configuration: configuration)
    }

    private struct IconBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false

        var body: some View {
            surface(configuration.label.frame(width: 26, height: 26))
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .animation(configuration.isPressed ? Motion.press : Motion.release, value: configuration.isPressed)
                .animation(Motion.ease, value: hover)
                .contentShape(Circle())
                .onHover { hover = $0 }
        }

        /// macOS 26+ 是可交互的液态玻璃圆钮（放进 GlassGroup 时相邻的会融在一起）；更早的系统是半透明圆底 + 高光描边
        @ViewBuilder private func surface(_ v: some View) -> some View {
            if #available(macOS 26.0, *) {
                v.glassEffect(.regular.interactive(), in: Circle())
            } else {
                v.background(Circle().fill(Theme.overlay(hover ? 0.14 : 0.07)))
                    .overlay(Circle().strokeBorder(GlassEdge.gradient, lineWidth: 1))
            }
        }
    }
}
