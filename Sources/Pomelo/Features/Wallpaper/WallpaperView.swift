import PomeloCore
import SwiftUI

/// “壁纸”页：上面是现在的壁纸和自动换的设置，下面按图源分页的缩略图网格，悬停出现“设为壁纸”
struct WallpaperView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.wallpaper
        VStack(spacing: 0) {
            ModuleHeader(section: .wallpaper) {
                Button { m.next() } label: { Label(L("换一张"), systemImage: "shuffle") }
                    .buttonStyle(StudioButtonStyle(kind: .primary))
                    .disabled(m.applyingID != nil)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    CurrentWallpaperCard()
                    GalleryBar()
                    WallpaperGallery()
                    FooterNote(L("必应每日一图来自必应首页（必应注明这些图只能用作壁纸），版权归各摄影师和图片社；摄影来自 Unsplash（经 Lorem Picsum 提供，Unsplash 许可），点出处可以看作者主页；维基每日图片来自维基共享资源，每张图的作者和许可证不同，出处页有完整署名。主题壁纸用两套形象主题的配色在本机画，不联网。设过的壁纸存在 ~/Library/Application Support/Dafeiyu/Wallpapers（不在收藏里的最多留 24 张），缩略图缓存在 ~/Library/Caches/Dafeiyu/Wallpapers。系统只给当前这个桌面（空间）换壁纸：切到别的桌面时，那里如果还是这里设过的壁纸，会同步成最新的一张，你在别处单独设的壁纸不会被改。只在打开这一页或开了自动换时联网，请求里不带任何个人信息。"))
                }
                .padding(24)
            }
        }
        .onAppear { m.appear() }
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
                    Eyebrow(text: L("现在的壁纸"))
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
                            Picker(L("来源"), selection: $prefs.wallpaperAutoSource) {
                                ForEach(WallpaperModel.AutoSource.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                            }
                            .labelsHidden()
                            .fixedSize()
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
                if let msg = m.message {
                    Label(msg, systemImage: "exclamationmark.triangle.fill")
                        .font(.uiCaption).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }

    private var preview: some View {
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

// MARK: - 图源分页

private struct GalleryBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.wallpaper
        HStack(spacing: 10) {
            LeafTabs(options: WallpaperModel.Tab.allCases.map { ($0, $0.title) },
                     selection: Binding(get: { m.tab }, set: { m.select($0) }))
            Spacer(minLength: 8)
            if m.screens.count > 1 {
                Picker(L("设到"), selection: $m.screenID) {
                    Text("所有显示器").tag("all")
                    ForEach(m.screens, id: \.self) { s in Text(s.localizedName).tag(WallpaperModel.screenKey(s)) }
                }
                .fixedSize()
            }
        }
    }
}

private struct WallpaperGallery: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.wallpaper
        let items = m.items(for: m.tab)
        let source = m.tab.source
        VStack(spacing: 14) {
            if items.isEmpty {
                placeholder(source: source)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(items) { WallpaperCard(item: $0) }
                }
            }
            if !items.isEmpty, m.canLoadMore(m.tab) {
                if let s = source, m.loading.contains(s) {
                    ProgressView().controlSize(.small)
                } else {
                    Button { m.load(m.tab, more: true) } label: { Label(L("加载更多"), systemImage: "arrow.down.circle") }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func placeholder(source: WallpaperSource?) -> some View {
        let m = model.wallpaper
        VStack(spacing: 10) {
            if let s = source, m.loading.contains(s) {
                ProgressView()
                Text("正在加载…").font(.uiCaption).foregroundStyle(Theme.ink3)
            } else if let s = source, let err = m.feedErrors[s] {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 24)).foregroundStyle(Theme.ink3)
                Text(err).font(.uiCaption).foregroundStyle(Theme.ink3)
                Button(L("重试")) { m.load(m.tab) }.buttonStyle(StudioButtonStyle(kind: .secondary))
            } else if m.tab == .favorites {
                Image(systemName: "heart").font(.system(size: 24)).foregroundStyle(Theme.ink3)
                Text("在缩略图上点爱心收藏，自动换可以只在收藏里轮换").font(.uiCaption).foregroundStyle(Theme.ink3)
            } else if m.tab == .history {
                Image(systemName: "clock").font(.system(size: 24)).foregroundStyle(Theme.ink3)
                Text("在这里设过的壁纸会列在这里").font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }
}

/// 一张缩略图：16:10，悬停出现“设为壁纸”；右上角爱心收藏；正在用的标“使用中”
private struct WallpaperCard: View {
    @Environment(AppModel.self) private var model
    let item: WallpaperItem
    @State private var hover = false
    @State private var image: NSImage?

    var body: some View {
        let m = model.wallpaper
        let applying = m.applyingID == item.id
        let inUse = m.currentItem?.id == item.id
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Rectangle().fill(Theme.surface)
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    ProgressView().controlSize(.small)
                }
                if hover || applying {
                    Color.black.opacity(0.28)
                    if applying {
                        ProgressView().controlSize(.regular)
                    } else {
                        HStack(spacing: 8) {
                            Button { m.apply(item) } label: { Label(L("设为壁纸"), systemImage: "checkmark.rectangle") }
                                .buttonStyle(StudioButtonStyle(kind: .primary))
                                .disabled(m.applyingID != nil)
                            if item.source == .theme {
                                Button { m.reshuffleTheme(item); image = nil } label: { Image(systemName: "shuffle") }
                                    .buttonStyle(IconCircleButtonStyle())
                                    .help(L("换一组气泡的位置"))
                            }
                        }
                    }
                }
            }
            .aspectRatio(16.0 / 10.0, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if item.source != .theme {
                    Button { m.toggleFavorite(item) } label: {
                        Image(systemName: m.isFavorite(item) ? "heart.fill" : "heart")
                            .foregroundStyle(m.isFavorite(item) ? Theme.danger : Theme.ink)
                    }
                    .buttonStyle(IconCircleButtonStyle())
                    .padding(8)
                    .opacity(hover || m.isFavorite(item) ? 1 : 0)
                    .help(m.isFavorite(item) ? L("取消收藏") : L("收藏"))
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
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.uiCallout.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            .padding(.horizontal, 4)
        }
        .padding(8)
        .studioCard(cornerRadius: 14)
        .onHover { hover = $0 }
        .contextMenu {
            Button(L("设为壁纸")) { m.apply(item) }
            if item.source != .theme {
                Button(m.isFavorite(item) ? L("取消收藏") : L("收藏")) { m.toggleFavorite(item) }
            }
            if let page = item.pageURL { Button(L("打开出处")) { NSWorkspace.shared.open(page) } }
        }
        .task(id: item.id) { image = await WallpaperModel.thumbnail(for: item) }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let d = item.date { parts.append(d.formatted(date: .abbreviated, time: .omitted)) }
        if !item.credit.isEmpty { parts.append(item.credit) }
        return parts.joined(separator: " · ")
    }
}
