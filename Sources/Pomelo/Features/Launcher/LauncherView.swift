import AppKit
import PomeloCore
import SwiftUI

struct LauncherView: View {
    @Environment(LauncherController.self) private var launcher
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            GlassBackdrop(dim: 0.6)
            VStack(spacing: 0) {
                LauncherSearchBar()
                Rectangle().fill(Theme.line).frame(height: 1)
                if launcher.mode == .clipboard {
                    HStack(spacing: 0) {
                        LauncherList().frame(width: 330)
                        Rectangle().fill(Theme.line).frame(width: 1)
                        ClipPreview(entry: launcher.selectedItem?.clip, history: launcher.clipboard)
                    }
                } else {
                    LauncherList()
                }
                Rectangle().fill(Theme.line).frame(height: 1)
                LauncherFooter()
            }
            if launcher.showingActions, let item = launcher.selectedItem {
                ActionPanelView(item: item)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, 12).padding(.bottom, 46)
            }
            if let c = launcher.confirming {
                ConfirmOverlay(pending: c)
            }
        }
        .frame(width: LauncherController.size.width, height: LauncherController.size.height)
        .clipped()
        .ignoresSafeArea()
        .id(model.prefs.themeID)
        .momentsAppearance(model.prefs.appearanceMode.colorScheme)
    }
}

// MARK: - 搜索栏

private struct LauncherSearchBar: View {
    @Environment(LauncherController.self) private var launcher

    var body: some View {
        @Bindable var launcher = launcher
        HStack(spacing: 12) {
            if launcher.mode == .root {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Theme.ink3)
            } else {
                Button { launcher.back() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text(launcher.mode.title).font(.uiCallout)
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Theme.accentSoft))
                }
                .buttonStyle(.plain)
                .help("返回（Esc）")
            }
            LauncherSearchField(text: $launcher.query, placeholder: launcher.mode.placeholder, focusToken: launcher.focusToken,
                                onFocus: { [weak launcher] window in launcher?.searchFieldFocused(in: window) })
                .fixedSize(horizontal: false, vertical: true)
                .overlay(alignment: .leading) {
                    // 占位文字用 SwiftUI 画：NSTextField 自带的占位文字在编辑状态下会比输入的文字偏高。
                    // 拼音还没上屏时 query 仍是空的，要靠 isComposing 把占位文字藏起来
                    if launcher.query.isEmpty && !launcher.isComposing {
                        Text(launcher.mode.placeholder)
                            .font(.geist(19))
                            .foregroundStyle(Theme.ink4)
                            .lineLimit(1)
                            .padding(.leading, 2)
                            .allowsHitTesting(false)
                    }
                }
            if launcher.isSearchingFiles {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
    }
}

/// 搜索框用 AppKit 的 NSTextField：输入法（拼音）和焦点更可靠
struct LauncherSearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var focusToken: Int
    /// 拿到焦点后调用（切换输入法）
    var onFocus: ((NSWindow?) -> Void)? = nil

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.isBezeled = false
        f.font = Self.font
        f.textColor = .labelColor
        f.cell?.usesSingleLineMode = true
        f.cell?.wraps = false
        f.cell?.isScrollable = true
        f.delegate = context.coordinator
        f.setAccessibilityPlaceholderValue(placeholder)
        return f
    }

    private static let font = NSFont(name: "Geist-Regular", size: 19) ?? .systemFont(ofSize: 19)

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.parent = self
        let editor = f.currentEditor() as? NSTextView
        let composing = editor?.hasMarkedText() ?? false
        if !composing && f.stringValue != text {
            // 程序改的文字（Esc 清空、快捷链接填好关键词）：光标放到最后，接着打字不会覆盖
            f.stringValue = text
            editor?.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        if f.accessibilityPlaceholderValue() != placeholder { f.setAccessibilityPlaceholderValue(placeholder) }
        if context.coordinator.focusToken != focusToken {
            context.coordinator.focusToken = focusToken
            let onFocus = onFocus
            DispatchQueue.main.async {
                f.window?.makeFirstResponder(f)
                f.currentEditor()?.selectAll(nil)
                onFocus?(f.window)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: LauncherSearchField
        var focusToken = -1
        init(parent: LauncherSearchField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let f = note.object as? NSTextField else { return }
            // 拼音还没上屏时不搜索
            if (f.currentEditor() as? NSTextView)?.hasMarkedText() == true { return }
            parent.text = f.stringValue
        }
    }
}

// MARK: - 列表

private struct LauncherList: View {
    @Environment(LauncherController.self) private var launcher

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(launcher.sections) { section in
                        if !section.title.isEmpty {
                            Text(section.title)
                                .font(.uiCaption)
                                .foregroundStyle(Theme.ink3)
                                .padding(.horizontal, 10)
                                .padding(.top, 10)
                                .padding(.bottom, 3)
                        }
                        ForEach(section.items) { item in
                            LauncherRow(item: item, selected: item.id == launcher.selectedID, compact: launcher.mode == .clipboard)
                                .id(item.id)
                                .onTapGesture { launcher.click(item) }
                        }
                    }
                }
                .padding(8)
            }
            .scrollIndicators(.never)
            .onChange(of: launcher.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
            .overlay {
                if launcher.sections.isEmpty { emptyState }
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        let q = launcher.query.trimmingCharacters(in: .whitespaces)
        VStack(spacing: 8) {
            Image(systemName: emptySymbol).font(.system(size: 28, weight: .light)).foregroundStyle(Theme.ink4)
            Text(emptyTitle(q)).font(.uiBody).foregroundStyle(Theme.ink3)
            if let hint = emptyHint { Text(hint).font(.uiCaption).foregroundStyle(Theme.ink4) }
        }
        .multilineTextAlignment(.center)
        .padding(24)
    }

    private var emptySymbol: String {
        switch launcher.mode {
        case .clipboard: return "doc.on.clipboard"
        case .files: return "doc.text.magnifyingglass"
        default: return "magnifyingglass"
        }
    }

    private func emptyTitle(_ q: String) -> String {
        switch launcher.mode {
        case .clipboard: return q.isEmpty ? L("还没有剪贴板记录") : L("没有匹配“\(q)”的记录")
        case .files:
            guard FileSearchRule.shouldSearch(q) else {
                return L("输入至少 \(FileSearchRule.minimumOther) 个字符或 \(FileSearchRule.minimumCJK) 个汉字搜索文件")
            }
            return launcher.isSearchingFiles ? L("正在搜索…") : L("没有找到“\(q)”")
        case .runningApps: return L("没有可以退出的应用")
        case .root: return launcher.isSearchingFiles ? L("正在搜索…") : L("没有找到“\(q)”")
        }
    }

    private var emptyHint: String? {
        switch launcher.mode {
        case .clipboard: return L("复制的文字、图片和文件会出现在这里，只保存在本机")
        case .files: return L("使用 Spotlight 索引，搜索主目录中的文件")
        default: return nil
        }
    }
}

private struct LauncherRow: View {
    let item: LauncherItem
    let selected: Bool
    var compact = false

    var body: some View {
        HStack(spacing: 10) {
            LauncherIconView(icon: item.icon, size: 22)
            Text(item.title)
                .font(.uiBody)
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
                .layoutPriority(1)
            if let s = item.subtitle, !compact {
                Text(s)
                    .font(.uiCallout)
                    .foregroundStyle(Theme.ink3)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let b = item.badge {
                Circle().fill(b).frame(width: 6, height: 6).help("正在运行")
            }
            if let a = item.accessory {
                Text(a).font(.uiCaption).foregroundStyle(Theme.ink4).lineLimit(1).fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Theme.accentSoft : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(selected ? Theme.accent.opacity(0.35) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}

struct LauncherIconView: View {
    let icon: LauncherIcon
    var size: CGFloat = 22

    var body: some View {
        switch icon {
        case .file(let path):
            // 在后台画好对应尺寸的位图，主线程不取大图标、不缩放
            AsyncFileIcon(path: path, size: size)
        case .image(let img):
            Image(nsImage: img).resizable().scaledToFit().frame(width: size, height: size)
        case .emoji(let e):
            Text(e).font(.system(size: size * 0.78)).frame(width: size, height: size)
        case .symbol(let name, let color):
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(color.opacity(0.18))
                Image(systemName: name)
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(color)
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: - 底栏

private struct LauncherFooter: View {
    @Environment(LauncherController.self) private var launcher

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 18, height: 18)
            if let toast = launcher.toast {
                Text(toast).font(.uiCaption).foregroundStyle(Theme.accent).lineLimit(1)
            } else {
                Text(context).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let primary = launcher.selectedItem?.actions.first {
                Text(primary.title).font(.uiCaption).foregroundStyle(Theme.ink2).lineLimit(1)
                Keycap(text: "↩")
                Rectangle().fill(Theme.line).frame(width: 1, height: 14).padding(.horizontal, 2)
            }
            Text("操作").font(.uiCaption).foregroundStyle(Theme.ink2)
            Keycap(text: "⌘K")
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
    }

    private var context: String {
        switch launcher.mode {
        case .root: return ThemeSkin.current.appName
        case .clipboard: return L("\(launcher.clipboard.entries.count) 条 · 只保存在本机")
        case .files: return L("Spotlight 索引 · 主目录")
        case .runningApps: return L("安全软件、VPN 等不会出现在这里")
        }
    }
}

struct Keycap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.geistMono(10.5))
            .foregroundStyle(Theme.ink2)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.soft))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

// MARK: - ⌘K 操作面板

private struct ActionPanelView: View {
    @Environment(LauncherController.self) private var launcher
    let item: LauncherItem

    var body: some View {
        let actions = launcher.visibleActions
        VStack(alignment: .leading, spacing: 2) {
            Text(item.title)
                .font(.uiCaption)
                .foregroundStyle(Theme.ink3)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 4)
            ForEach(Array(actions.enumerated()), id: \.element.id) { i, a in
                HStack(spacing: 8) {
                    Image(systemName: a.symbol)
                        .frame(width: 18)
                        .foregroundStyle(a.destructive ? Theme.danger : Theme.ink2)
                    Text(a.title)
                        .font(.uiBody)
                        .foregroundStyle(a.destructive ? Theme.danger : Theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let s = shortcut(a) { Keycap(text: s) }
                }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(i == launcher.actionIndex ? Theme.accentSoft : Color.clear)
                )
                .contentShape(Rectangle())
                .onTapGesture { launcher.runAction(at: i) }
            }
            if actions.isEmpty {
                Text("没有匹配的操作")
                    .font(.uiCallout)
                    .foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .frame(height: 32)
            }
            Rectangle().fill(Theme.line).frame(height: 1).padding(.top, 4)
            // 打开 ⌘K 后直接打字筛选操作
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.ink3)
                if launcher.actionQuery.isEmpty {
                    Text("搜索操作…").font(.uiCallout).foregroundStyle(Theme.ink4)
                } else {
                    Text(launcher.actionQuery).font(.uiCallout).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.head)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
        }
        .padding(6)
        .frame(width: 310)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.page2))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(GlassEdge.gradient, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }

    /// 快捷键提示按操作在完整列表里的位置算（筛选后顺序会变）：第一个 ↩，第二个 ⌘↩
    private func shortcut(_ a: LauncherAction) -> String? {
        if let s = a.shortcut { return s.display }
        switch item.actions.firstIndex(where: { $0.id == a.id }) {
        case 0: return "↩"
        case 1: return "⌘↩"
        default: return nil
        }
    }
}

// MARK: - 确认

private struct ConfirmOverlay: View {
    @Environment(LauncherController.self) private var launcher
    let pending: LauncherController.PendingConfirm

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .onTapGesture { launcher.confirming = nil }
            VStack(spacing: 12) {
                Image(systemName: pending.confirm.destructive ? "exclamationmark.triangle.fill" : "questionmark.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(pending.confirm.destructive ? Theme.warn : Theme.accent)
                Text(pending.confirm.title).font(.uiTitle3).foregroundStyle(Theme.ink)
                Text(pending.confirm.message)
                    .font(.uiCallout)
                    .foregroundStyle(Theme.ink3)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button {
                        launcher.confirming = nil
                    } label: {
                        HStack(spacing: 6) { Text("取消"); Keycap(text: "esc") }.frame(maxWidth: .infinity)
                    }
                    Button {
                        let p = pending
                        launcher.confirming = nil
                        launcher.confirmPending(p)
                    } label: {
                        HStack(spacing: 6) {
                            Text(pending.confirm.button).foregroundStyle(pending.confirm.destructive ? Theme.danger : Theme.ink)
                            Keycap(text: "↩")
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.top, 4)
            }
            .padding(22)
            .frame(width: 340)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.page2.opacity(0.97)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(GlassEdge.gradient, lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 24, y: 10)
        }
    }
}

// MARK: - 剪贴板预览

private struct ClipPreview: View {
    let entry: ClipboardHistory.Entry?
    let history: ClipboardHistory

    var body: some View {
        if let e = entry {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    content(e)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(14)
                }
                Rectangle().fill(Theme.line).frame(height: 1)
                VStack(alignment: .leading, spacing: 6) {
                    meta(L("来源"), e.sourceName ?? L("未知"))
                    meta(L("复制于"), DateText.full(e.date))
                    meta(L("内容"), detail(e))
                }
                .padding(14)
            }
        } else {
            Text("选择一条记录查看内容")
                .font(.uiCallout)
                .foregroundStyle(Theme.ink3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func content(_ e: ClipboardHistory.Entry) -> some View {
        switch e.kind {
        case .text:
            Text(String((e.text ?? "").prefix(6000)))
                .font(.geistMono(12))
                .foregroundStyle(Theme.ink2)
                .textSelection(.enabled)
        case .image:
            ClipImagePreview(entry: e, history: history)
        case .files:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(e.files ?? [], id: \.self) { p in
                    HStack(spacing: 8) {
                        LauncherIconView(icon: .file(p), size: 18)
                        Text(Paths.display(p)).font(.uiCallout).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
        }
    }

    private func meta(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(.uiCaption).foregroundStyle(Theme.ink3)
            Spacer()
            Text(value).font(.uiCaption).foregroundStyle(Theme.ink2).lineLimit(1)
        }
    }

    private func detail(_ e: ClipboardHistory.Entry) -> String {
        switch e.kind {
        case .text:
            let t = e.text ?? ""
            let lines = t.split(whereSeparator: \.isNewline).count
            return L("\(t.count) 个字符 · \(max(1, lines)) 行")
        case .image:
            if let w = e.imageWidth, let h = e.imageHeight { return L("图片 \(w)×\(h)") }
            return L("图片")
        case .files:
            return L("\(e.files?.count ?? 0) 个文件")
        }
    }
}

/// 剪贴板图片的预览：用后台生成的缩略图（最长边 900 像素），不在界面刷新时解码原图
private struct ClipImagePreview: View {
    let entry: ClipboardHistory.Entry
    let history: ClipboardHistory
    @State private var loaded: (id: UUID, image: NSImage?)?

    var body: some View {
        let image = history.cachedThumbnail(entry) ?? (loaded?.id == entry.id ? loaded?.image : nil)
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if loaded?.id == entry.id {
                Text("图片文件已不存在").foregroundStyle(Theme.ink3)
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.soft)
                    .frame(maxWidth: .infinity)
                    .frame(height: 160)
            }
        }
        .task(id: entry.id) {
            guard history.cachedThumbnail(entry) == nil else { return }
            let image = await history.thumbnail(for: entry)
            loaded = (entry.id, image)
        }
    }
}
