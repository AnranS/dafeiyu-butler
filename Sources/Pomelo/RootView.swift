import PomeloCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.hidesConstellation) private var hidesConstellation

    var body: some View {
        @Bindable var model = model
        let hidden = model.prefs.sidebarHidden
        HStack(spacing: 0) {
            // 悬浮的玻璃侧边栏（红绿灯落在面板内）；可以收起（⌃⌘S），给终端、笔记这些页面腾地方
            if !hidden {
                SidebarView(selection: $model.section)
                    .frame(width: 224)
                    .glassPanel(cornerRadius: 22)
                    .shadow(color: Theme.shade(0.3), radius: 14, y: 6)
                    .overlay(alignment: .topTrailing) { SidebarToggleButton().padding(.top, 7).padding(.trailing, 10) }
                    .padding([.leading, .vertical], 10)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // 换页时新页面淡入上移（Entrance.swift）
                .pageEntrance(model.section)
                // 侧边栏收起时红绿灯落在页面上：留出那一条
                .padding(.top, hidden ? 30 : 0)
        }
        .overlay(alignment: .topLeading) {
            if hidden { SidebarToggleButton().padding(.leading, 80).padding(.top, 4) }
        }
        .background(GlassBackdrop(constellation: !hidesConstellation))
        // 壁纸的放大预览盖在整个窗口上（侧边栏也压暗）
        .overlay { WallpaperPreviewOverlay() }
        // 统一风格（UI Moments）：固定深色、Geist 字体、胶囊按钮、墨滴开关
        .momentsAppearance(model.prefs.appearanceMode.colorScheme)
        .modifier(DevTaskOverlays())
        .navigationTitle(model.section.title)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.section {
        case .junk: JunkView(vm: model.junk)
        case .spaceLens: SpaceLensView(vm: model.spaceLens)
        case .largeFiles: LargeFilesView(vm: model.largeFiles)
        case .duplicates: DuplicatesView(vm: model.duplicates)
        case .similarPhotos: SimilarView(vm: model.similar)
        case .uninstaller: UninstallerView(vm: model.uninstaller)
        case .projects: ProjectsView(vm: model.projects)
        case .monitor: MonitorPage()
        case .systemInfo: SystemInfoView()
        case .controls: ControlsView()
        case .startup: StartupView()
        case .notes: NotesView()
        case .tasks: TasksView()
        case .mouse: MouseView()
        case .display: DisplayView()
        case .speedTest: SpeedTestView()
        case .wallpaper: WallpaperView()
        case .environment: EnvironmentView()
        case .repos: ReposView()
        case .terminals: TerminalsView()
        case .extensions: ExtensionsView()
        case .services: ServicesView()
        case .aiUsage: AIUsageView()
        case .settings: SettingsView()
        }
    }
}

/// 收起 / 展开侧边栏的按钮：展开时在侧边栏右上角，收起时在红绿灯右边
struct SidebarToggleButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let hidden = model.prefs.sidebarHidden
        Button {
            withAnimation(Motion.ease) { model.prefs.sidebarHidden.toggle() }
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.ink3)
                .frame(width: 28, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hidden ? L("显示侧边栏（⌃⌘S）") : L("收起侧边栏（⌃⌘S）"))
        .accessibilityLabel(hidden ? L("显示侧边栏") : L("收起侧边栏"))
    }
}

/// 自绘侧边栏：与画布同色，分组标题用字距拉开的等宽小字
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: AppSection

    static let groups: [(String, [AppSection])] = [
        ("Clean", [.junk]),
        ("Analyze", [.spaceLens, .largeFiles, .duplicates, .similarPhotos]),
        ("Apps", [.uninstaller, .startup]),
        ("Develop", [.environment, .repos, .terminals, .extensions, .services, .aiUsage, .projects]),
        ("Tools", [.notes, .tasks, .controls, .mouse, .display, .speedTest, .wallpaper]),
        ("Monitor", [.monitor, .systemInfo]),
    ]

    /// 分组标题：英文界面是 CLEAN、ANALYZE……，中文界面用中文。分组的 id（记收起状态用）不变
    static func groupTitle(_ id: String) -> String {
        guard !L10n.isEnglish else { return id }
        switch id {
        case "Clean": return "清理"       // l10n:keep 只在中文界面用
        case "Analyze": return "分析"     // l10n:keep
        case "Apps": return "应用"        // l10n:keep
        case "Develop": return "开发"     // l10n:keep
        case "Tools": return "工具"       // l10n:keep
        case "Monitor": return "监控"     // l10n:keep
        default: return id
        }
    }

    /// 收起的分组（记在偏好设置里）
    @AppStorage("sidebarCollapsedGroups") private var collapsedRaw = ""

    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }

    /// 选中的那块底色在各行之间滑过去（matchedGeometryEffect），不是这一行淡出、那一行淡入
    @Namespace private var selectionNS
    /// 这次换页是在侧边栏里点出来的（那就不用滚动侧边栏）
    @State private var pickedHere = false
    /// 鼠标停在哪一行：悬停的底色画在那一行，换行时滑过去
    @State private var hovered: AppSection?

    /// 进出某一行。离开时稍等一下再清掉：鼠标从一行挪到下一行时，“离开上一行”常常比“进入下一行”先到，
    /// 直接清掉的话底色会先消失再出现，滑不过去
    private func hoverChanged(_ s: AppSection, _ inside: Bool) {
        if inside {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) { hovered = s }
        } else if hovered == s {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                if hovered == s { withAnimation(.easeOut(duration: 0.15)) { hovered = nil } }
            }
        }
    }

    private func toggle(_ group: String) {
        var set = collapsed
        if set.contains(group) { set.remove(group) } else { set.insert(group) }
        collapsedRaw = set.sorted().joined(separator: ",")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                SidebarMascot()
                VStack(alignment: .leading, spacing: 1) {
                    // App 名字跟着形象主题（大肥鱼管家 / 奶蛙管家）：只占一行，放不下时略微缩小，不换行
                    Text(verbatim: ThemeSkin.current.appName).font(.geist(15, .semibold)).tracking(-0.4).foregroundStyle(Theme.ink)
                        .lineLimit(1).minimumScaleFactor(0.75)
                    Text(verbatim: ThemeSkin.current.appOtherName).font(.geist(11)).foregroundStyle(Theme.ink3).lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 2)
                // 主题切换：月亮 / 太阳一键切深浅色，调色盘选主题色（macOS 26+ 两个玻璃圆钮会融在一起）
                GlassGroup(spacing: 6) {
                    HStack(spacing: 6) {
                        ThemeToggleButton()
                        ThemePaletteButton()
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 32)   // 给窗口左上角的红绿灯留位置
            .padding(.bottom, 18)

            // 模块越来越多：分组可以收起，放不下时滚动；切到哪一页就把那一行滚进来（快捷键、链接、启动器跳过来时侧边栏跟着走）
            ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Self.groups, id: \.0) { group in
                        let isCollapsed = collapsed.contains(group.0)
                        VStack(alignment: .leading, spacing: 1) {
                            Button {
                                withAnimation(Motion.ease) { toggle(group.0) }
                            } label: {
                                HStack(spacing: 6) {
                                    TrackedLabel(text: Self.groupTitle(group.0))
                                    Spacer()
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 8.5, weight: .semibold))
                                        .foregroundStyle(Theme.ink4)
                                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                                }
                                .padding(.horizontal, 12)
                                .padding(.bottom, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(isCollapsed ? "展开" : "收起")
                            // 收起时仍显示当前所在的页面
                            ForEach(group.1.filter { !isCollapsed || $0 == selection }) { s in
                                SidebarRow(section: s, selected: selection == s, badge: badge(for: s), ns: selectionNS,
                                           hovered: hovered, onHover: hoverChanged) {
                                    pickedHere = true
                                    selection = s
                                }
                                .id(s)
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
            // 底下淡出一小段：一眼看得出下面还有，能往下滚
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: selection) { _, new in
                // 在侧边栏里点的那一行本来就看得见，不动；从别处跳过来的（快捷键、链接、启动器）把那一行滚到中间
                if pickedHere {
                    pickedHere = false
                } else {
                    withAnimation(Motion.ease) { proxy.scrollTo(new, anchor: .center) }
                }
            }
            }

            VStack(alignment: .leading, spacing: 10) {
                // 转到后台的开发任务：在哪一页都看得到，点一下回到控制台
                RunningTasksChip()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(model.disk.volumeName).font(.geist(11, .semibold)).foregroundStyle(Theme.textPrimary)
                        Spacer()
                        Text("\(Int((model.disk.usedFraction * 100).rounded()))%")
                            .font(.geistMono(11)).foregroundStyle(Theme.textSecondary)
                    }
                    DiskUsageBar(disk: model.disk, height: 5)
                    Text("可用 \(ByteFormat.string(model.disk.free)) / \(ByteFormat.string(model.disk.total))")
                        .font(.geist(10.5)).foregroundStyle(Theme.textSecondary)
                    // 外置硬盘、U 盘、网络共享：最多列 3 个，点一下去空间透镜里分析
                    ForEach(model.volumes.prefix(3)) { v in
                        Divider().overlay(Theme.line)
                        Button {
                            selection = .spaceLens
                        } label: {
                            VolumeMiniRow(volume: v).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if model.volumes.count > 3 {
                        Text("还有 \(model.volumes.count - 3) 个磁盘").font(.geist(10.5)).foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(12)
                .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                SidebarRow(section: .settings, selected: selection == .settings, badge: nil, ns: selectionNS,
                           hovered: hovered, onHover: hoverChanged) { selection = .settings }
            }
            .padding(10)
        }
    }

    private func badge(for s: AppSection) -> String? {
        switch s {
        case .junk:
            let size = model.junk.selectedSize
            return model.junk.phase == .results && size > 0 ? ByteFormat.string(size) : nil
        default:
            return nil
        }
    }
}

/// 侧边栏顶部的大肥鱼。单独成一个视图：状态变了只重绘它，不牵动整个侧边栏
private struct SidebarMascot: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        MascotView(size: 26, mood: mood, celebrate: model.history.entries.first?.id)
    }

    private var mood: MascotView.Mood {
        if model.junk.phase == .scanning || model.junk.phase == .cleaning { return .eating }
        if model.monitor.isHot { return .hot }
        return .idle
    }
}

struct SidebarRow: View {
    let section: AppSection
    let selected: Bool
    let badge: String?
    /// 侧边栏共用的命名空间：选中的底色、悬停的底色都在各行之间滑动
    let ns: Namespace.ID
    /// 鼠标现在停在哪一行（侧边栏统一记着，悬停的底色只画在那一行，换行时滑过去）
    var hovered: AppSection? = nil
    var onHover: ((AppSection, Bool) -> Void)? = nil
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            // ui-moments 导航：灰字，悬停变白 + 极淡底；选中 = 白字加粗 + 卡片色胶囊 + 1px 描边
            HStack(spacing: 10) {
                Image(systemName: section.symbol)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.accent : (hover ? Theme.ink : Theme.ink3))
                    .frame(width: 18)
                Text(section.title).font(.geist(13, selected ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.85)
                Spacer()
                if let badge {
                    Text(badge).font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                }
            }
            .foregroundStyle(selected || hover ? Theme.ink : Theme.ink2)
            // 选中时字变粗：字重直接换，不跟着下面的过渡走（过渡字重每切一次页面要多占三四百 MB，见 snapsFontWeight）
            .snapsFontWeight(on: selected)
            .padding(.horizontal, 12)
            .frame(height: 29)
            .background {
                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                ZStack {
                    // 悬停的淡底：只有一块，鼠标换到哪一行它就滑到哪一行（选中的那一行也照样垫在下面，滑过去不断）
                    if hovered == section {
                        shape.fill(Theme.glow).matchedGeometryEffect(id: "sidebar-hover", in: ns)
                    }
                    if selected {
                        shape.fill(Theme.overlay(0.10))
                            .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
                            .matchedGeometryEffect(id: "sidebar-selection", in: ns)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hover = inside
            onHover?(section, inside)
        }
        .animation(Motion.ease, value: hover)
        .animation(Motion.slide, value: selected)
    }
}
