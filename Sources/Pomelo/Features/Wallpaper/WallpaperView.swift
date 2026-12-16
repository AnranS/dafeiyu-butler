import PomeloCore
import SwiftUI

/// “壁纸”页：上面是现在的壁纸和自动换的设置，下面按图源分页、按分类和横竖屏筛的缩略图网格。
/// 缩略图上的“设为壁纸”等操作：鼠标悬停、键盘走到（Tab）、右键菜单、读屏的“操作”都能用到
struct WallpaperView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.wallpaper
        VStack(spacing: 0) {
            ModuleHeader(section: .wallpaper) {
                Button { m.previous() } label: { Label(L("上一张"), systemImage: "arrow.uturn.backward") }
                    .buttonStyle(StudioButtonStyle(kind: .secondary))
                    .disabled(m.applyingID != nil || !m.canGoBack)
                    .help(L("换回上一次设的那张（两块屏幕一起换的就一起换回）"))
                Button { m.nextOnPage() } label: { Label(L("换一张"), systemImage: "shuffle") }
                    .buttonStyle(StudioButtonStyle(kind: .primary))
                    .disabled(m.applyingID != nil)
                    .help(L("从下面正在看的这一页里挑一张换上"))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    CurrentWallpaperCard()
                    GalleryBar()
                    WallpaperGallery()
                    FooterNote(L("只要至少 4K 的图（横屏 3840×2160 以上，竖屏 2160×3840 以上）。二次元来自 Danbooru，只要全年龄（rating:g）的图，再滤掉漫画、设定图和不适合放在桌面上的；版权归各画师，只供个人当壁纸用，每张都能点出处看原帖。必应每日一图：最近两周来自必应，更早的按 GitHub 上 niumoo/bing-wallpaper 每天记下的列表从必应下载，必应注明这些图只能用作壁纸，版权归各摄影师和图片社；分类按标题里的词归，难免有分错的。维基精选来自维基共享资源的精选图片（Featured pictures），按分类随机挑，每张图的作者和许可证不同，卡片上写着，出处页有完整署名。主题壁纸用两套形象主题的配色在本机画，不联网。设过的壁纸存在 ~/Library/Application Support/Dafeiyu/Wallpapers（不在收藏里的最多留 24 张），缩略图缓存在 ~/Library/Caches/Dafeiyu/Wallpapers，放大预览时下载的原图缓存在 ~/Library/Caches/Dafeiyu/WallpaperPreviews（最多留 8 张，设为壁纸时直接拿来用）。系统只给当前这个桌面（空间）换壁纸：切到别的桌面时，那里如果还是这里设过的壁纸，会同步成最新的一张，你在别处单独设的壁纸不会被改。只在打开这一页或开了自动换时联网，请求里不带任何个人信息。"))
                }
                .padding(24)
            }
            // 没设上、没存下来这类提示钉在滚动区域上方：以前写在最上面“现在的壁纸”卡片里，
            // 网格翻到下面点“设为壁纸”失败时看不到，像是点了没反应。失败的那张卡片上也会标出来
            .pinnedNotice(m.message, kind: m.messageKind) { m.message = nil }
        }
        .onAppear { m.appear() }
        // 切到别的页面时关掉放大预览（预览盖在整个窗口上，见 WallpaperPreviewOverlay）
        .onDisappear { m.closePreview() }
    }
}

// MARK: - 现在的壁纸

private struct CurrentWallpaperCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.wallpaper
        @Bindable var prefs = model.prefs
        HStack(alignment: .top, spacing: 20) {
            preview
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Eyebrow(text: eyebrow)
                    Text(title).font(.geist(17, .semibold)).lineLimit(2)
                    if let credit { Text(credit).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(2) }
                }
                HStack(spacing: 8) {
                    if let item = m.currentItem, item.source != .theme {
                        Button { m.toggleFavorite(item) } label: {
                            Label(m.isFavorite(item) ? L("已收藏") : L("收藏"), systemImage: m.isFavorite(item) ? "heart.fill" : "heart")
                        }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                    }
                    Button { m.saveCurrentToPictures() } label: { Label(L("保存到“图片”"), systemImage: "square.and.arrow.down") }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                        .disabled(m.currentFile == nil)
                    Button { m.revealCurrent() } label: { Label(L("在访达中显示"), systemImage: "folder") }
                        .buttonStyle(StudioButtonStyle(kind: .quiet))
                        .disabled(m.currentFile == nil)
                    if let page = m.currentItem?.pageURL {
                        Button { NSWorkspace.shared.open(page) } label: { Label(L("出处"), systemImage: "arrow.up.right.square") }
                            .buttonStyle(StudioButtonStyle(kind: .quiet))
                    }
                }
                Divider().opacity(0.5)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text("自动换").font(.uiCallout).foregroundStyle(Theme.ink2)
                        LeafTabs(options: WallpaperModel.AutoInterval.allCases.map { ($0.rawValue, $0.title) },
                                 selection: Binding(get: { prefs.wallpaperAuto }, set: {
                                     prefs.wallpaperAuto = $0
                                     m.startAuto()
                                 }), itemWidth: 76)
                        if prefs.wallpaperAuto != "off" {
                            Picker(L("来源"), selection: Binding(
                                get: { WallpaperModel.AutoSource(rawValue: prefs.wallpaperAutoSource)?.rawValue ?? WallpaperModel.AutoSource.anime.rawValue },
                                set: { prefs.wallpaperAutoSource = $0 })) {
                                ForEach(WallpaperModel.AutoSource.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            .help(L("二次元、必应和维基按下面选的分类挑，横竖跟着要设的显示器"))
                        }
                    }
                    Toggle(isOn: $prefs.wallpaperFollowSkin) {
                        Text("换形象主题或深浅外观时，跟着换上对应的主题壁纸")
                    }
                    .toggleStyle(.checkbox)
                    .onChange(of: prefs.wallpaperFollowSkin) { _, on in if on { m.themeChanged() } }
                    if m.screens.contains(where: { $0.safeAreaInsets.top > 0 }) {
                        Toggle(isOn: $prefs.wallpaperHideNotch) {
                            Text("隐藏刘海：刘海屏顶部画一条黑边，刘海藏进菜单栏（下次换壁纸时生效）")
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .font(.uiCallout)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }

    @ViewBuilder private var preview: some View {
        if model.wallpaper.desktops.count > 1 {
            DisplayArrangement()
        } else {
            singlePreview
        }
    }

    private var singlePreview: some View {
        let m = model.wallpaper
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface)
            if let img = m.currentPreview {
                Image(nsImage: img).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").font(.system(size: 28)).foregroundStyle(Theme.ink3)
            }
            if m.applyingID != nil {
                Color.black.opacity(0.35)
                ProgressView().controlSize(.regular)
            }
        }
        .frame(width: 320, height: 200)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.ink.opacity(0.08)))
        // 是这里设过的壁纸：点一下放大看
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { if let item = m.currentItem { m.openPreview(item, in: [item]) } }
        .help(m.currentItem != nil ? L("点一下放大预览") : "")
    }

    /// 好几块屏幕时说清楚是哪块（“设到”选了某一块就是它，否则是主屏；下面的按钮也是对它）
    private var eyebrow: String {
        let m = model.wallpaper
        guard m.desktops.count > 1, let d = m.currentDesktop else { return L("现在的壁纸") }
        return L("现在的壁纸 · \(m.roleTitle(d.display))")
    }

    private var title: String {
        let m = model.wallpaper
        if let item = m.currentItem { return item.title }
        if let f = m.currentFile { return (f.lastPathComponent as NSString).deletingPathExtension }
        return L("系统壁纸")
    }

    private var credit: String? {
        guard let item = model.wallpaper.currentItem else { return nil }
        let parts = [item.credit, item.license ?? ""].filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// 好几块屏幕时，“现在的壁纸”画成屏幕的真实排布：每块铺着它现在的壁纸，左下角标主屏 / 副屏，
/// “设到”选中的那块描主题色边。点一块放大看它的壁纸（是这里设过的才行），右键可以只设到这块
private struct DisplayArrangement: View {
    @Environment(AppModel.self) private var model
    private let size = CGSize(width: 320, height: 200)

    var body: some View {
        let m = model.wallpaper
        let desktops = m.desktops
        let rects = WallpaperDisplays.layout(desktops.map(\.display), in: size, padding: 6)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.surface)
            ForEach(Array(zip(desktops, rects)), id: \.0.id) { desktop, rect in
                // 真实排布里屏幕是挨着的，各缩一点留出缝
                tile(desktop, size: CGSize(width: max(1, rect.width - 4), height: max(1, rect.height - 4)),
                     selected: m.screenID == desktop.id)
                    .offset(x: rect.minX + 2, y: rect.minY + 2)
            }
            if m.applyingID != nil {
                Color.black.opacity(0.35)
                ProgressView().controlSize(.regular).frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.ink.opacity(0.08)))
    }

    private func tile(_ d: WallpaperModel.Desktop, size: CGSize, selected: Bool) -> some View {
        let m = model.wallpaper
        let role = m.roleTitle(d.display)
        // 先按屏幕的比例定好框，图放在上面一层再裁掉：直接把铺满的图放进 ZStack，
        // 竖屏上铺着横图时（以前“所有显示器”设的）方框会被撑成横的，盖住旁边的主屏
        return Rectangle().fill(Theme.ink.opacity(0.08))
            .frame(width: size.width, height: size.height)
            .overlay {
                if let img = d.preview {
                    Image(nsImage: img).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").font(.system(size: 18)).foregroundStyle(Theme.ink3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            Text(role)
                .font(.uiCaption.weight(.semibold))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(selected ? Theme.accent : Color.black.opacity(0.55)))
                .foregroundStyle(selected && ThemeAccent.current.prefersDarkText ? Theme.onAccent : .white)
                .padding(5)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(selected ? Theme.accent : Color.white.opacity(0.18), lineWidth: selected ? 2 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture { if let item = d.item { m.openPreview(item, in: [item]) } }
        .contextMenu {
            if let item = d.item { Button(L("放大预览")) { m.openPreview(item, in: [item]) } }
            if !selected { Button(L("只设到这块屏幕")) { m.selectScreen(d.id) } }
            if m.screenID != WallpaperDisplays.all { Button(L("设到所有显示器")) { m.selectScreen(WallpaperDisplays.all) } }
        }
        .help(tileHelp(d, role: role))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("\(role)（\(d.display.name)）"))
        .accessibilityValue(d.item?.title ?? d.file.map { ($0.lastPathComponent as NSString).deletingPathExtension } ?? L("系统壁纸"))
    }

    private func tileHelp(_ d: WallpaperModel.Desktop, role: String) -> String {
        let name = d.item?.title ?? d.file.map { ($0.lastPathComponent as NSString).deletingPathExtension } ?? L("系统壁纸")
        var lines = ["\(role) · \(d.display.name)", name]
        if d.item != nil { lines.append(L("点一下放大预览")) }
        lines.append(L("右键可以只设到这块屏幕"))
        return lines.joined(separator: "\n")
    }
}

// MARK: - 图源、横竖屏、分类

private struct GalleryBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.wallpaper
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                LeafTabs(options: WallpaperModel.Tab.allCases.map { ($0, $0.title) },
                         selection: Binding(get: { m.tab }, set: { m.select($0) }))
                Spacer(minLength: 8)
                LeafTabs(options: [(WallpaperOrientation.landscape, L("横屏")), (.portrait, L("竖屏"))],
                         selection: Binding(get: { m.orientation }, set: { m.setOrientation($0) }), itemWidth: L10n.isEnglish ? 84 : 52)
                if m.displays.count > 1 {
                    Picker(L("设到"), selection: Binding(get: { m.screenID }, set: { m.selectScreen($0) })) {
                        Text("所有显示器").tag(WallpaperDisplays.all)
                        ForEach(m.displays, id: \.key) { d in Text(m.displayTitle(d)).tag(d.key) }
                    }
                    .fixedSize()
                    Button { m.identifyDisplays() } label: { Label(L("识别"), systemImage: "rectangle.on.rectangle") }
                        .buttonStyle(StudioButtonStyle(kind: .quiet))
                        .help(L("在每块屏幕正中显示它是主屏还是副屏"))
                }
            }
            if !m.tab.topics.isEmpty {
                HStack(spacing: 10) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(m.tab.topics, id: \.self) { t in
                                // 二次元在搜标签时，分类都不亮（点哪个都回到按分类看）
                                let searching = m.tab == .anime && !m.animeTag.isEmpty
                                TopicChip(title: t.title, selected: !searching && m.topic(for: m.tab) == t) { m.selectTopic(t) }
                            }
                        }
                        .padding(.vertical, 1)
                    }
                    if m.tab == .bing {
                        if m.orientation == .landscape, !m.bingItems.isEmpty {
                            Text(L("\(m.bingFiltered.count) 张")).font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize()
                        }
                        TextField("搜索标题", text: $m.bingQuery).textFieldStyle(.roundedBorder).frame(width: 160)
                            .pageSearchField()   // ⌘F
                    }
                    if m.tab == .anime {
                        if !m.animeTag.isEmpty {
                            Label(m.animeTag, systemImage: "tag").font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1).fixedSize()
                        }
                        TextField("搜索角色或作品，比如 初音未来", text: $m.animeQuery)
                            .textFieldStyle(.roundedBorder).frame(width: 240)
                            .pageSearchField()   // ⌘F
                            .onSubmit { m.searchAnime() }
                            .help(L("按 Danbooru 的标签搜，中文、日文名会先查成标签；回车搜，清空后回车回到分类"))
                    }
                }
            }
            if let hint = m.splitHint {
                Label(hint, systemImage: "rectangle.split.2x1")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            if let hint = m.orientationHint {
                Label(hint, systemImage: "rectangle.portrait")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        }
    }
}

/// 分类小胶囊：选中的用主题色的浅底
private struct TopicChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.geist(12, selected ? .semibold : .medium))
                .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                .snapsFontWeight(on: selected)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(selected ? Theme.accentSoft : Theme.overlay(0.06)))
                .overlay(Capsule().strokeBorder(selected ? Theme.accent.opacity(0.45) : .clear, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 网格

private struct WallpaperGallery: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.wallpaper
        let items = m.visibleItems
        let portrait = m.orientation == .portrait
        VStack(spacing: 14) {
            if items.isEmpty {
                placeholder
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: portrait ? 150 : 230), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(items) { WallpaperCard(item: $0) }
                }
            }
            if !items.isEmpty, m.canLoadMore {
                if m.isLoadingCurrent {
                    ProgressView().controlSize(.small)
                } else {
                    Button { m.load(more: true) } label: { Label(L("加载更多"), systemImage: "arrow.down.circle") }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var placeholder: some View {
        let m = model.wallpaper
        VStack(spacing: 10) {
            if m.isLoadingCurrent {
                ProgressView()
                Text("正在加载…").font(.uiCaption).foregroundStyle(Theme.ink3)
            } else if let err = m.currentError {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 24)).foregroundStyle(Theme.ink3)
                Text(err).font(.uiCaption).foregroundStyle(Theme.ink3)
                Button(L("重试")) { m.retry() }.buttonStyle(StudioButtonStyle(kind: .secondary))
            } else if m.tab == .bing, m.orientation == .portrait {
                Image(systemName: "rectangle.portrait").font(.system(size: 24)).foregroundStyle(Theme.ink3)
                Text("必应只有横屏的 4K 图，竖屏壁纸在“二次元”“维基精选”和“主题壁纸”里").font(.uiCaption).foregroundStyle(Theme.ink3)
                Button(L("看二次元")) { m.select(.anime) }.buttonStyle(StudioButtonStyle(kind: .secondary))
            } else if m.tab == .bing, !m.bingItems.isEmpty {
                Image(systemName: "magnifyingglass").font(.system(size: 24)).foregroundStyle(Theme.ink3)
                Text("这个分类里没有找到").font(.uiCaption).foregroundStyle(Theme.ink3)
            } else if m.tab == .favorites || m.tab == .history {
                Image(systemName: m.tab == .favorites ? "heart" : "clock").font(.system(size: 24)).foregroundStyle(Theme.ink3)
                if m.otherOrientationCount > 0 {
                    Text(m.orientation == .landscape ? L("这里的 \(m.otherOrientationCount) 张都是竖屏的，切到“竖屏”看")
                                                     : L("这里的 \(m.otherOrientationCount) 张都是横屏的，切到“横屏”看"))
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                } else if m.tab == .favorites {
                    Text("在缩略图上点爱心收藏，自动换可以只在收藏里轮换").font(.uiCaption).foregroundStyle(Theme.ink3)
                } else {
                    Text("在这里设过的壁纸会列在这里").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}

/// 一张缩略图：横图 16:10、竖图 10:16，点一下放大预览；右上角爱心收藏；正在用的标“使用中”，刚才没设上 / 没存下来的标在左下角。
///
/// “设为壁纸”“放大预览”“保存到图片”这些操作以前只在鼠标悬停时出现，不用鼠标就够不着。现在四条路都通：
/// - 鼠标悬停：和以前一样；
/// - 键盘（系统开了“键盘导航”时）：Tab 走到卡片上，操作就显示出来，空格 / 回车设为壁纸，再按 Tab 走到里面的按钮；
/// - 右键菜单：全部操作；
/// - 读屏：一张卡片是一个元素（名字 + 使用中 / 已收藏 / 没设上…），默认动作是设为壁纸，其余在“操作”里。
private struct WallpaperCard: View {
    @Environment(AppModel.self) private var model
    let item: WallpaperItem
    @State private var hover = false
    @State private var image: NSImage?
    @FocusState private var focus: Part?

    /// 键盘焦点在卡片的哪一部分
    private enum Part { case card, apply, preview, save, shuffle, favorite }

    var body: some View {
        let m = model.wallpaper
        let busy = m.applyingID == item.id || m.savingID == item.id
        let inUse = m.isInUse(item)
        let favorite = m.isFavorite(item)
        let failure = m.failure(for: item)
        // 鼠标在上面，或者键盘焦点在这张卡片（或它里面的按钮）上：显示操作
        let active = hover || focus != nil
        VStack(alignment: .leading, spacing: 8) {
            // 先按比例定好框，图放在上面一层再裁掉：直接把铺满的图放进 ZStack，比例和框不一样时（必应缩略图是 16:9）会撑出框外
            Rectangle().fill(Theme.surface)
                .aspectRatio(item.orientation == .portrait ? 10.0 / 16.0 : 16.0 / 10.0, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill().accessibilityHidden(true)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .overlay {
                    if active || busy {
                        Color.black.opacity(0.28)
                        if busy {
                            ProgressView().controlSize(.regular)
                        } else {
                            HStack(spacing: 8) {
                                Button { m.apply(item) } label: { Label(L("设为壁纸"), systemImage: "checkmark.rectangle") }
                                    .buttonStyle(StudioButtonStyle(kind: .primary))
                                    .disabled(m.applyingID != nil)
                                    .help(m.applyHelp(item))
                                    .focused($focus, equals: .apply)
                                Button { m.openPreview(item) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                                    .buttonStyle(IconCircleButtonStyle())
                                    .help(L("放大预览（点图片也可以）"))
                                    .accessibilityLabel(L("放大预览"))
                                    .focused($focus, equals: .preview)
                                Button { m.saveToPictures(item) } label: { Image(systemName: "square.and.arrow.down") }
                                    .buttonStyle(IconCircleButtonStyle())
                                    .disabled(m.savingID != nil)
                                    .help(L("保存到“图片”"))
                                    .accessibilityLabel(L("保存到“图片”"))
                                    .focused($focus, equals: .save)
                                if item.source == .theme {
                                    Button { reshuffle() } label: { Image(systemName: "shuffle") }
                                        .buttonStyle(IconCircleButtonStyle())
                                        .help(L("换一组气泡的位置"))
                                        .accessibilityLabel(L("换一组气泡的位置"))
                                        .focused($focus, equals: .shuffle)
                                }
                            }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                // 点图片空白处放大预览（上面的按钮各管各的）
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onTapGesture { m.openPreview(item) }
                .overlay(alignment: .topTrailing) {
                    if item.source != .theme {
                        Button { m.toggleFavorite(item) } label: {
                            Image(systemName: favorite ? "heart.fill" : "heart")
                                .foregroundStyle(favorite ? Theme.danger : Theme.ink)
                        }
                        .buttonStyle(IconCircleButtonStyle())
                        .padding(8)
                        .opacity(active || favorite ? 1 : 0)
                        .help(favorite ? L("取消收藏") : L("收藏"))
                        .accessibilityLabel(favorite ? L("取消收藏") : L("收藏"))
                        .focused($focus, equals: .favorite)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if inUse {
                        Label(L("使用中"), systemImage: "checkmark.circle.fill")
                            .font(.uiCaption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(Theme.accent))
                            .foregroundStyle(ThemeAccent.current.prefersDarkText ? Theme.onAccent : .white)
                            .padding(8)
                            .accessibilityHidden(true)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    // 刚才没设上 / 没存下来的就是这一张（整句原因在页面上方的提示和悬停说明里）
                    if let failure {
                        Label(failure.badge, systemImage: "exclamationmark.triangle.fill")
                            .font(.uiCaption.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(Theme.warn))
                            .foregroundStyle(Color.black.opacity(0.85))
                            .padding(8)
                            .help(failure.message)
                            .accessibilityHidden(true)
                    }
                }
            let subtitle = item.gallerySubtitle
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.uiCallout.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            .padding(.horizontal, 4)
            .help(subtitle.isEmpty ? item.title : item.title + "\n" + subtitle)
            .accessibilityHidden(true)
        }
        .padding(8)
        .studioCard(cornerRadius: 14)
        .background { focusTarget(inUse: inUse, favorite: favorite, failure: failure) }
        .onHover { hover = $0 }
        .contextMenu {
            Button(L("放大预览")) { m.openPreview(item) }
            Button(L("设为壁纸")) { m.apply(item) }
            Button(L("保存到“图片”")) { m.saveToPictures(item) }
            if item.source != .theme {
                Button(favorite ? L("取消收藏") : L("收藏")) { m.toggleFavorite(item) }
            } else {
                Button(L("换一组气泡的位置")) { reshuffle() }
            }
            if let page = item.pageURL { Button(L("打开出处")) { NSWorkspace.shared.open(page) } }
        }
        .task(id: item.id) { image = await WallpaperModel.thumbnail(for: item) }
    }

    /// 键盘焦点和读屏落脚的一层：和卡片一样大，垫在卡片后面。
    /// 它是卡片里那些按钮的“兄弟”而不是“上一级”，所以按钮照样能用 Tab 走到；焦点环按卡片的圆角画
    private func focusTarget(inUse: Bool, favorite: Bool, failure: WallpaperModel.ItemFailure?) -> some View {
        let m = model.wallpaper
        var state: [String] = []
        if inUse { state.append(L("使用中")) }
        if favorite { state.append(L("已收藏")) }
        if let failure { state.append(failure.message) }
        let subtitle = item.gallerySubtitle
        if !subtitle.isEmpty { state.append(subtitle) }
        return Color.clear
            .contentShape(.focusEffect, RoundedRectangle(cornerRadius: 14, style: .continuous))
            .focusable(interactions: .activate)
            .focused($focus, equals: .card)
            // 只管焦点在卡片本身时的空格 / 回车；焦点在里面的按钮上时不插手（不然按“保存”会变成设为壁纸）
            .onKeyPress(keys: [.space, .return], phases: .down) { _ in
                guard focus == .card, m.applyingID == nil else { return .ignored }
                m.apply(item)
                return .handled
            }
            .accessibilityElement()
            .accessibilityLabel(item.title)
            .accessibilityValue(state.joined(separator: L("，")))
            .accessibilityHint(L("设为壁纸"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { m.apply(item) }
            .accessibilityActions {
                Button(L("放大预览")) { m.openPreview(item) }
                Button(L("保存到“图片”")) { m.saveToPictures(item) }
                if item.source != .theme {
                    Button(favorite ? L("取消收藏") : L("收藏")) { m.toggleFavorite(item) }
                } else {
                    Button(L("换一组气泡的位置")) { reshuffle() }
                }
                if let page = item.pageURL { Button(L("打开出处")) { NSWorkspace.shared.open(page) } }
            }
    }

    /// 主题壁纸换一组气泡的位置（缩略图跟着重画）
    private func reshuffle() {
        model.wallpaper.reshuffleTheme(item)
        image = nil
    }
}

extension WallpaperItem {
    /// 缩略图、放大预览下面那一行：日期 · 作者 · 许可证 · 尺寸
    var gallerySubtitle: String {
        var parts: [String] = []
        if let d = date { parts.append(d.formatted(date: .abbreviated, time: .omitted)) }
        if !credit.isEmpty { parts.append(credit) }
        // 维基每张图的许可证不同，署名时要一起写上
        if let license, !license.isEmpty { parts.append(license) }
        // 维基、Danbooru 给的是原图真实尺寸（必应的 UHD 常常比 3840×2160 还大，不写）
        if let width, let height, source == .commons || source == .danbooru { parts.append("\(width)×\(height)") }
        return parts.joined(separator: " · ")
    }
}
