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

/// 调色盘：弹出形象主题、外观和主题色选择。
/// 按钮在侧边栏里，弹出框却不挂在它身上：选一次形象主题 / 主题色，RootView 会整棵重建（.id(themeID)，各处的颜色都是
/// 直接读的静态值，重建才会重新取色），挂在按钮上的弹出框跟着被拆掉，选一个就关一次。
/// 所以按钮只把自己的位置报上去（ThemePaletteAnchorKey），弹出框由 .id 外面的 ThemePaletteHost 在同一个位置弹
struct ThemePaletteButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            // 弹出框开着时点这个按钮：点在弹出框外面，它自己已经关了，这一下不能又把它打开
            if Date().timeIntervalSince(model.themePaletteClosedAt) > 0.3 { model.themePaletteOpen.toggle() }
        } label: {
            Image(systemName: "paintpalette.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.accent)
        }
        .buttonStyle(IconCircleButtonStyle())
        .help("主题")
        .anchorPreference(key: ThemePaletteAnchorKey.self, value: .bounds) { $0 }
    }
}

/// 调色盘按钮在窗口里的位置
struct ThemePaletteAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// 调色盘弹出框的落脚点：盖在调色盘按钮上的一块看不见、点不到的区域，放在 RootView 的 .id(themeID) 外面
/// （PomeloApp 里用 overlayPreferenceValue 挂上）。换主题时 RootView 重建，这里不动，弹出框一直开着，可以连着选
struct ThemePaletteHost: View {
    @Environment(AppModel.self) private var model
    let anchor: Anchor<CGRect>?
    /// 按钮上一次报上来的位置：界面重建的那一下万一没报，弹出框也不会跳到窗口角上去
    @State private var lastRect = CGRect.zero

    var body: some View {
        // 主窗口没开着 / 界面已经拆掉时不弹（状态万一还留着 true，也不会对着一个看不见的窗口弹出来）。
        // 在 body 里读出来再交给弹出框：这几个值一变 body 就重算，弹出框跟着开关
        let open = model.themePaletteOpen && model.mainWindowVisible && model.mainContentAlive
        GeometryReader { proxy in
            let reported = anchor.map { proxy[$0] }
            let rect = reported ?? lastRect
            Color.clear
                .allowsHitTesting(false)   // 点击要落到下面的按钮上
                .frame(width: max(rect.width, 1), height: max(rect.height, 1))
                // 弹出框要挂在这一小块上（挂在 .position 后面的话，锚点就成了整个窗口）
                .popover(isPresented: Binding(get: { open }, set: { model.themePaletteOpen = $0 }), arrowEdge: .bottom) {
                    ThemePalettePopover().environment(model)
                }
                .position(x: rect.midX, y: rect.midY)
                .onChange(of: reported, initial: true) { _, new in if let new { lastRect = new } }
        }
    }
}

/// 弹出框里的内容。它不在 RootView 的 .id 底下，所以自己按 themeID 重建一次：里面的色块、描边才会换成新主题的颜色
private struct ThemePalettePopover: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ThemePicker()
            .padding(16)
            .frame(width: 280)
            .id(model.prefs.themeID)
            .momentsAppearance(model.prefs.appearanceMode.colorScheme)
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
            Eyebrow(text: L("背景"))
            BackgroundPicker()
        }
    }
}

/// 背景：星空星座 / 跟着形象主题；选了星空再选星座（自动轮换、跟着日期，或者固定一个）。
/// 调色板弹出框和设置 › 通用 › 外观共用
struct BackgroundPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let prefs = model.prefs
        VStack(alignment: .leading, spacing: 10) {
            LeafTabs(options: [("stars", L("星空星座")), ("skin", L("跟着形象主题"))],
                     selection: Binding(get: { prefs.backgroundStyle }, set: { prefs.backgroundStyle = $0 }),
                     itemWidth: L10n.isEnglish ? 120 : 108)
            if prefs.backgroundStyle == "stars" {
                Picker(L("星座"), selection: Binding(get: { prefs.constellationMode }, set: { prefs.constellationMode = $0 })) {
                    Text("自动轮换（几分钟换一个）").tag("rotate")
                    Text(L("跟着日期（现在是\(Constellations.season(for: Date()).title)）")).tag("season")
                    Divider()
                    ForEach(Constellations.all) { c in
                        Text(c.dateRange.map { L("\(c.title)　\($0)") } ?? c.title).tag(c.id)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help(L("主窗口右下方画哪个星座：可以固定一个、跟着今天的日期，或者自动轮换"))
            }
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
                            .snapsFontWeight(on: selected)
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
