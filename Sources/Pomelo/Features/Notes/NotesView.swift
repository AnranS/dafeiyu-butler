import AppKit
import PomeloCore
import SwiftUI
import UniformTypeIdentifiers

/// “笔记”页：左边页面树，右边编辑器
struct NotesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.notes
        HStack(spacing: 0) {
            NotesSidebar()
                .frame(width: 250)
            Rectangle().fill(Theme.line).frame(width: 1)
            Group {
                if let page = m.editing {
                    NotePageView(page: page)
                        .id(page.id)
                } else if m.loaded {
                    NotesEmptyState()
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay(alignment: .bottom) {
            if let busy = m.busy {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(busy).font(.uiCaption).foregroundStyle(Theme.ink2)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .studioCard(cornerRadius: 10)
                .padding(.bottom, 16)
            } else if let failure = m.saveFailure {
                HStack(spacing: 10) {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.uiCaption).foregroundStyle(Theme.warn)
                    Button(L("重试")) { m.autosave() }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .studioCard(cornerRadius: 10)
                .padding(.bottom, 16)
            } else if let message = m.message {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.uiCaption).foregroundStyle(Theme.warn)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .studioCard(cornerRadius: 10)
                    .padding(.bottom, 16)
                    .onTapGesture { m.message = nil }
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(6))
                        if m.message == message { m.message = nil }
                    }
            } else if let notice = m.notice {
                Label(notice, systemImage: "checkmark.circle.fill")
                    .font(.uiCaption).foregroundStyle(Theme.ok)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .studioCard(cornerRadius: 10)
                    .padding(.bottom, 16)
                    .onTapGesture { m.notice = nil }
                    .task(id: notice) {
                        try? await Task.sleep(for: .seconds(5))
                        if m.notice == notice { m.notice = nil }
                    }
            }
        }
        .sheet(item: Binding(get: { m.historyFor }, set: { m.historyFor = $0 })) { target in
            NoteHistorySheet(pageID: target.id)
                .background(GlassBackdrop(dim: 0.55, glows: false))
                .momentsAppearance(model.prefs.appearanceMode.colorScheme)
                .environment(model)
        }
        .whileOnScreen { m.setVisible($0) }
    }
}

// MARK: - 页面树

private struct NotesSidebar: View {
    @Environment(AppModel.self) private var model
    @State private var showTrash = false
    @AppStorage("notesShowRecent") private var showRecent = true

    var body: some View {
        @Bindable var m = model.notes
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                    TextField("搜索笔记", text: $m.search).textFieldStyle(.plain).font(.uiCallout)
                        .pageSearchField()   // ⌘F
                    if !m.search.isEmpty {
                        Button { m.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9).frame(height: 28)
                .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                Menu {
                    Button { m.newPage() } label: { Label(L("新建页面"), systemImage: "doc.badge.plus") }
                    Button { m.newPage(kind: .database) } label: { Label(L("新建数据库"), systemImage: "tablecells.badge.ellipsis") }
                    Menu {
                        TemplateMenuItems { m.newPage(from: $0) }
                        if !m.userTemplates.isEmpty {
                            Divider()
                            Menu(L("删除模板")) {
                                ForEach(m.userTemplates) { t in Button(t.name) { m.deleteTemplate(t) } }
                            }
                        }
                    } label: { Label(L("从模板新建"), systemImage: "doc.on.doc") }
                    Divider()
                    Button { m.chooseImport() } label: { Label(L("导入…"), systemImage: "square.and.arrow.down") }
                    Button { m.exportMarkdown(nil) } label: { Label(L("全部导出为 Markdown…"), systemImage: "square.and.arrow.up") }
                        .disabled(m.library.pages.isEmpty)
                } label: {
                    Image(systemName: "plus").font(.system(size: 12, weight: .semibold))
                } primaryAction: {
                    m.newPage()
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help(L("新建页面"))
            }
            .padding(.horizontal, 12)
            .padding(.top, 18)

            if !m.search.trimmingCharacters(in: .whitespaces).isEmpty {
                searchResults(m)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        let favorites = m.library.favorites
                        if !favorites.isEmpty {
                            sectionTitle(L("收藏"))
                            ForEach(favorites.map { ("fav:" + $0.id, $0) }, id: \.0) { item in
                                NoteTreeRow(page: item.1, depth: 0, showsChevron: false)
                            }
                            Spacer().frame(height: 8)
                        }
                        let recent = m.recentPages()
                        if !recent.isEmpty {
                            Button { withAnimation(Motion.ease) { showRecent.toggle() } } label: {
                                HStack(spacing: 5) {
                                    Text(L("最近")).font(.geist(10.5, .semibold))
                                    Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold))
                                        .rotationEffect(.degrees(showRecent ? 90 : 0))
                                    Spacer()
                                }
                                .foregroundStyle(Theme.ink3).padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 2)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if showRecent {
                                ForEach(recent.map { ("recent:" + $0.id, $0) }, id: \.0) { item in
                                    NoteTreeRow(page: item.1, depth: 0, showsChevron: false)
                                }
                            }
                            Spacer().frame(height: 8)
                        }
                        sectionTitle(L("页面"))
                        ForEach(flattened(m), id: \.page.id) { item in
                            NoteTreeRow(page: item.page, depth: item.depth, showsChevron: true)
                        }
                        if m.library.pages.isEmpty, m.loaded {
                            Text("还没有页面").font(.uiCaption).foregroundStyle(Theme.ink3).padding(.horizontal, 12).padding(.vertical, 6)
                        }
                        if !m.trash.isEmpty {
                            Spacer().frame(height: 10)
                            Button { withAnimation(Motion.ease) { showTrash.toggle() } } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold))
                                        .rotationEffect(.degrees(showTrash ? 90 : 0))
                                    Text("最近删除").font(.uiCaption.weight(.medium))
                                    Text(verbatim: "\(m.trash.count)").font(.geistMono(10.5))
                                    Spacer()
                                }
                                .foregroundStyle(Theme.ink3).padding(.horizontal, 12).frame(height: 24).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if showTrash { trashList(m) }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 12)
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.geist(10.5, .semibold)).foregroundStyle(Theme.ink3).padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 2)
    }

    /// 展开着的页面树拍平成一列（缩进几级）
    private func flattened(_ m: NotesModel) -> [(page: NotePage, depth: Int)] {
        var out: [(NotePage, Int)] = []
        func walk(_ pages: [NotePage], _ depth: Int) {
            for p in pages {
                out.append((p, depth))
                if m.expanded.contains(p.id), !p.isDatabase, depth < 12 { walk(m.library.children(of: p.id), depth + 1) }
            }
        }
        walk(m.library.roots, 0)
        return out
    }

    private func searchResults(_ m: NotesModel) -> some View {
        let hits = m.library.search(m.search)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if hits.isEmpty {
                    Text(L("没有找到“\(m.search)”")).font(.uiCaption).foregroundStyle(Theme.ink3).padding(12)
                }
                ForEach(hits) { hit in
                    Button { m.open(hit.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: hit.icon ?? "📄").font(.system(size: 12))
                                Text(verbatim: hit.title).font(.uiCallout.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(1)
                            }
                            if !hit.snippet.isEmpty {
                                Text(verbatim: hit.snippet).font(.uiCaption2).foregroundStyle(Theme.ink3).lineLimit(2)
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(m.selection == hit.id ? Theme.accent.opacity(0.14) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private func trashList(_ m: NotesModel) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(m.trash.filter { p in !m.trash.contains { $0.id == p.meta.parent } }) { p in
                HStack(spacing: 6) {
                    Text(verbatim: p.meta.icon ?? (p.isDatabase ? "🗂️" : "📄")).font(.system(size: 11))
                    Text(verbatim: p.displayTitle).font(.uiCallout).foregroundStyle(Theme.ink2).lineLimit(1)
                    Spacer(minLength: 4)
                    Button { m.restore(p.id) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink3).help(L("恢复"))
                    Button { confirmPurge(p, m) } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink3).help(L("彻底删除"))
                }
                .font(.system(size: 11))
                .padding(.horizontal, 12).frame(height: 26)
            }
            Button(L("清空最近删除")) { confirmEmpty(m) }
                .buttonStyle(StudioButtonStyle(kind: .quiet)).padding(.leading, 6)
        }
    }

    private func confirmPurge(_ p: NotePage, _ m: NotesModel) {
        let alert = NSAlert()
        alert.messageText = L("彻底删除“\(p.displayTitle)”？")
        alert.informativeText = L("连同它下面的页面和附件一起删掉，不能恢复。")
        alert.addButton(withTitle: L("彻底删除"))
        alert.addButton(withTitle: L("取消"))
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { m.purge(p.id) }
    }

    private func confirmEmpty(_ m: NotesModel) {
        let alert = NSAlert()
        alert.messageText = L("清空最近删除？")
        alert.informativeText = L("\(m.trash.count) 个页面和它们的附件会被彻底删掉，不能恢复。")
        alert.addButton(withTitle: L("清空"))
        alert.addButton(withTitle: L("取消"))
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { m.emptyTrash() }
    }
}

/// 页面树里的一行
private struct NoteTreeRow: View {
    @Environment(AppModel.self) private var model
    let page: NotePage
    let depth: Int
    let showsChevron: Bool
    @State private var hover = false
    @State private var dropTarget = false

    var body: some View {
        let m = model.notes
        let selected = m.selection == page.id
        let children = page.isDatabase ? [] : m.library.children(of: page.id)
        let open = m.expanded.contains(page.id)
        HStack(spacing: 4) {
            Spacer().frame(width: CGFloat(depth) * 14)
            if showsChevron {
                Button {
                    withAnimation(Motion.ease) {
                        if open { m.expanded.remove(page.id) } else { m.expanded.insert(page.id) }
                    }
                } label: {
                    Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .frame(width: 14, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.ink3)
                .opacity(children.isEmpty ? 0 : 1)
                .disabled(children.isEmpty)
            }
            NoteIcon(page: page, size: 13)
            Text(verbatim: page.displayTitle).font(.uiCallout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.ink : Theme.ink2).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 2)
            if hover {
                NotePageMenu(page: page) {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).frame(width: 18, height: 20)
                }
                if !page.isDatabase {
                    Button { m.newPage(parent: page.id) } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 18, height: 20)
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink3).help(L("在里面新建页面"))
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Theme.accent.opacity(0.14) : (hover ? Theme.overlay(0.06) : .clear)))
        .overlay(alignment: .top) {
            if dropTarget { Rectangle().fill(Theme.accent).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { m.open(page.id) }
        .contextMenu { NotePageMenuItems(page: page) }
        .draggable(page.id)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, id != page.id else { return false }
            m.reorder(id, before: page.id)
            return true
        } isTargeted: { dropTarget = $0 }
    }
}

/// 页面的图标：自己设的 emoji，没有就是文档 / 表格符号
struct NoteIcon: View {
    let page: NotePage
    var size: CGFloat = 13

    var body: some View {
        if let icon = page.meta.icon, !icon.isEmpty {
            Text(verbatim: icon).font(.system(size: size)).frame(width: size + 6)
        } else {
            Image(systemName: page.isDatabase ? "tablecells" : "doc.text")
                .font(.system(size: size - 1, weight: .regular)).foregroundStyle(Theme.ink3).frame(width: size + 6)
        }
    }
}

/// 页面的“…”菜单
private struct NotePageMenu<Label: View>: View {
    let page: NotePage
    var showsInfo = false
    @ViewBuilder var label: () -> Label

    var body: some View {
        Menu { NotePageMenuItems(page: page, showsInfo: showsInfo) } label: { label() }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(Theme.ink3)
    }
}

/// 页面菜单里的各项（右键菜单和“…”菜单共用）
struct NotePageMenuItems: View {
    @Environment(AppModel.self) private var model
    let page: NotePage
    /// 最后列出字数、建立时间（只在打开的页面右上角的“…”里列：页面树每一行的右键菜单不用每次都数一遍）
    var showsInfo = false

    var body: some View {
        let m = model.notes
        if !page.isDatabase && !m.library.isRow(page) {
            Button { m.newPage(parent: page.id) } label: { Label(L("在里面新建页面"), systemImage: "doc.badge.plus") }
            Button { m.newPage(parent: page.id, kind: .database) } label: { Label(L("在里面新建数据库"), systemImage: "tablecells") }
            Menu {
                TemplateMenuItems { m.newPage(from: $0, parent: page.id) }
            } label: { Label(L("在里面用模板新建"), systemImage: "doc.on.doc") }
            Divider()
        }
        Button { m.updateMeta(page.id) { $0.favorite.toggle() }; m.flush() } label: {
            Label(page.meta.favorite ? L("取消收藏") : L("收藏"), systemImage: page.meta.favorite ? "star.slash" : "star")
        }
        if !page.isDatabase {
            Button { m.duplicate(page.id) } label: { Label(L("复制一份"), systemImage: "plus.square.on.square") }
        }
        if !m.library.isRow(page) {
            Button { m.saveAsTemplate(page.id) } label: { Label(L("存为模板"), systemImage: "square.on.square.dashed") }
        }
        if !page.isDatabase {
            Toggle(isOn: Binding(get: { page.meta.fullWidth }, set: { on in m.updateMeta(page.id) { $0.fullWidth = on }; m.flush() })) {
                Label(L("全宽"), systemImage: "arrow.left.and.right")
            }
        }
        Menu(L("移动到")) {
            Button(L("顶层")) { m.move(page.id, to: nil) }
            Divider()
            ForEach(m.library.pages.values.filter { !$0.isDatabase && !m.library.isRow($0) && $0.id != page.id
                && !m.library.path(to: $0.id).contains { $0.id == page.id } }
                .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }) { target in
                Button(target.displayTitle) { m.move(page.id, to: target.id) }
            }
        }
        Button { copyLink(page) } label: { Label(L("复制链接"), systemImage: "link") }
        if !page.isDatabase {
            Button { m.historyFor = .init(id: page.id) } label: { Label(L("历史版本…"), systemImage: "clock.arrow.circlepath") }
        }
        Menu {
            Button { m.exportMarkdown(page.id) } label: { Text(verbatim: "Markdown…") }
            Button { m.exportPDF(page.id) } label: { Text(verbatim: "PDF…") }
            Button { m.exportHTML(page.id) } label: { Text(verbatim: "HTML…") }
        } label: { Label(L("导出"), systemImage: "square.and.arrow.up") }
        if !page.isDatabase && !m.library.isRow(page) {
            Button { m.chooseImport(parent: page.id) } label: { Label(L("导入到这一页下面…"), systemImage: "square.and.arrow.down") }
        }
        Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: m.store.path(for: page.id))]) } label: {
            Label(L("在访达中显示文件"), systemImage: "folder")
        }
        Divider()
        Button(role: .destructive) { m.trashPage(page.id) } label: { Label(L("删除"), systemImage: "trash") }
        if showsInfo {
            Divider()
            // 字数、建立时间（不能点，只是看）
            if page.isDatabase {
                Text(L("\(m.rows(of: page.id).count) 行"))
            } else {
                // 附件的文件名不算字
                let text = page.blocks.filter { $0.kind != .file }.compactMap(\.plainText).joined(separator: "\n")
                Text(L("\(NoteText.wordCount(text)) 字 · 大约 \(NoteText.readingMinutes(text)) 分钟读完"))
            }
            Text(L("建于 \(Self.dateFormatter.string(from: page.meta.created))"))
        }
    }

    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private func copyLink(_ page: NotePage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("dafeiyu://notes?id=\(page.id)", forType: .string)
    }
}

// MARK: - 没有页面的时候

private struct NotesEmptyState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.notes
        VStack(spacing: 18) {
            Image(systemName: "note.text").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.accent)
            VStack(spacing: 6) {
                Text(m.library.pages.isEmpty ? L("还没有笔记") : L("选一个页面")).font(.geist(18, .semibold))
                Text("页面可以一层层嵌套，块编辑器里输入 / 选择块类型；数据库有表格和看板两种视图。都存在本机的 Markdown 文件里。")
                    .font(.uiCallout).foregroundStyle(Theme.ink3).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
            HStack(spacing: 10) {
                Button { m.newPage() } label: { Label(L("新建页面"), systemImage: "doc.badge.plus") }
                    .buttonStyle(StudioButtonStyle(kind: .primary))
                Button { m.newPage(kind: .database) } label: { Label(L("新建数据库"), systemImage: "tablecells") }
                    .buttonStyle(StudioButtonStyle(kind: .secondary))
                Button { m.chooseImport() } label: { Label(L("导入…"), systemImage: "square.and.arrow.down") }
                    .buttonStyle(StudioButtonStyle(kind: .secondary))
                    .help(L("Notion 导出的压缩包、Markdown 文件夹或 CSV"))
            }
            VStack(spacing: 8) {
                Text("或者用模板开始").font(.uiCaption).foregroundStyle(Theme.ink3)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                    ForEach(NoteTemplates.builtIn() + m.userTemplates) { t in
                        Button { m.newPage(from: t) } label: {
                            HStack(spacing: 6) {
                                Text(verbatim: t.icon ?? "📄")
                                Text(verbatim: t.name).foregroundStyle(Theme.ink2).lineLimit(1)
                            }
                            .font(.uiCallout)
                            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 30)
                            .background(Theme.overlay(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 560)
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 页面

struct NotePageView: View {
    @Environment(AppModel.self) private var model
    let page: NotePage
    @State private var showIcons = false
    @State private var headerHover = false

    var body: some View {
        let m = model.notes
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    topBar(m)
                        .modifier(PageColumn(page: page))
                    // 封面横跨整个宽度
                    if let cover = page.meta.cover, NoteCover.isValid(cover) {
                        NoteCoverView(page: page)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        header(m)
                        if page.isDatabase {
                            DatabaseView(dbID: page.id)
                                .padding(.top, 14)
                        } else {
                            blocks(m)
                                .zIndex(1)  // 斜杠菜单、选页面的框盖在下面的模板建议和反向链接上
                            if m.isBlank(page) {
                                TemplateSuggestions(pageID: page.id)
                                    .padding(.top, 18)
                            }
                            // 页面下面的空白：点一下在最后加一块（或者去最后那块空的）
                            Color.clear.frame(height: 80).contentShape(Rectangle()).onTapGesture { m.focusEnd() }
                            BacklinksSection(pageID: page.id)
                            Color.clear.frame(height: 140).contentShape(Rectangle()).onTapGesture { m.focusEnd() }
                        }
                    }
                    .modifier(PageColumn(page: page))
                }
                .padding(.top, 22)
            }
            .onChange(of: m.focusRequest) { _, req in
                if let req { proxy.scrollTo(req.block) }
            }
            // 整块选中时 ↑↓ 换了块：滚到那一块
            .onChange(of: m.scrollTarget) { _, id in
                guard let id else { return }
                proxy.scrollTo(id)
                m.scrollTarget = nil
            }
        }
        // 整块选中时接按键的视图
        .background(SelectionKeyCatcher(model: m).frame(width: 0, height: 0))
        // 把文件拖进来：图片插成图片块，别的文件变成附件块（复制进笔记的附件文件夹）
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard !page.isDatabase else { return false }
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    guard let url, url.isFileURL else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { m.insertFiles([url], after: m.focusedBlock ?? m.editing?.blocks.last?.id) }
                    }
                }
            }
            return true
        }
    }

    // MARK: 头部

    /// 最上面一行：面包屑、修改时间、收藏、“…”菜单
    private func topBar(_ m: NotesModel) -> some View {
        HStack(spacing: 6) {
            // 面包屑：上级页面
            let path = m.library.path(to: page.id).dropLast()
            ForEach(Array(path), id: \.id) { p in
                Button { m.open(p.id) } label: {
                    HStack(spacing: 4) {
                        if let icon = p.meta.icon { Text(verbatim: icon).font(.system(size: 11)) }
                        Text(verbatim: p.displayTitle).lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                Text("/").foregroundStyle(Theme.ink4)
            }
            Text(verbatim: page.displayTitle).foregroundStyle(Theme.ink2).lineLimit(1)
            Spacer()
            Text(L("改于 \(DateText.relative(page.meta.updated))")).foregroundStyle(Theme.ink4)
            Button { m.updateMeta(page.id) { $0.favorite.toggle() }; m.flush() } label: {
                Image(systemName: page.meta.favorite ? "star.fill" : "star")
                    .foregroundStyle(page.meta.favorite ? Theme.amber : Theme.ink3)
            }
            .buttonStyle(.plain).help(page.meta.favorite ? L("取消收藏") : L("收藏"))
            NotePageMenu(page: page, showsInfo: true) {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).frame(width: 22, height: 20)
            }
        }
        .font(.uiCaption)
        .foregroundStyle(Theme.ink3)
        .padding(.bottom, 14)
    }

    private func header(_ m: NotesModel) -> some View {
        let hasCover = page.meta.cover.map(NoteCover.isValid) ?? false
        return VStack(alignment: .leading, spacing: 10) {
            if let icon = page.meta.icon, !icon.isEmpty {
                Button { showIcons = true } label: { Text(verbatim: icon).font(.system(size: 44)) }
                    .buttonStyle(.plain)
                    // 有封面时图标压在封面下沿上
                    .padding(.top, hasCover ? -34 : 0)
                    .popover(isPresented: $showIcons, arrowEdge: .bottom) { IconPicker(pageID: page.id, close: { showIcons = false }) }
            }
            // 悬停时：添加图标、添加封面
            if page.meta.icon?.isEmpty ?? true || !hasCover {
                HStack(spacing: 14) {
                    if page.meta.icon?.isEmpty ?? true {
                        Button { showIcons = true } label: {
                            Label(L("添加图标"), systemImage: "face.smiling").font(.uiCaption)
                        }
                        .popover(isPresented: $showIcons, arrowEdge: .bottom) { IconPicker(pageID: page.id, close: { showIcons = false }) }
                    }
                    if !hasCover {
                        Button { m.setCover(page.id, "gradient:\(Int.random(in: 1...NoteCover.gradientCount))") } label: {
                            Label(L("添加封面"), systemImage: "photo.on.rectangle")
                                .font(.uiCaption)
                        }
                        .help(L("先放一个渐变，悬停在封面上可以换成图片"))
                    }
                }
                .buttonStyle(.plain).foregroundStyle(Theme.ink3)
                .padding(.top, hasCover ? 14 : 0)
                .opacity(headerHover ? 1 : 0)
            }
            TextField(L("无标题"), text: Binding(get: { m.editing?.meta.title ?? "" }, set: { m.setTitle($0) }), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.geist(32, .bold))
                .foregroundStyle(Theme.ink)
                .onSubmit {
                    if let first = m.editing?.blocks.first(where: { $0.kind.isText }) {
                        m.focusRequest = NotesModel.FocusRequest(block: first.id, location: 0)
                    } else if !page.isDatabase {
                        m.insertBlock(after: nil)
                    }
                }
            if m.library.isRow(page), let db = page.meta.parent {
                RowProperties(rowID: page.id, dbID: db)
                    .padding(.top, 8)
            }
        }
        .padding(.bottom, 12)
        .contentShape(Rectangle())
        .onHover { headerHover = $0 }
    }

    // MARK: 块

    private func blocks(_ m: NotesModel) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(m.visibleBlocks) { b in
                BlockRow(block: b)
                    .id(b.id)
                    .zIndex(m.slash?.block == b.id || m.mention?.block == b.id ? 10 : 0)
            }
        }
        .padding(.leading, -40)
    }
}

/// 页面内容那一栏：普通页面居中限宽，数据库和“全宽”的页面占满
private struct PageColumn: ViewModifier {
    let page: NotePage

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: page.isDatabase || page.meta.fullWidth ? .infinity : 860, alignment: .leading)
            .padding(.horizontal, page.isDatabase ? 32 : 48)
            .frame(maxWidth: .infinity)
    }
}

// MARK: - 封面

private struct NoteCoverView: View {
    @Environment(AppModel.self) private var model
    let page: NotePage
    @State private var hover = false
    @State private var image: NSImage?

    var body: some View {
        let m = model.notes
        let cover = page.meta.cover ?? ""
        background(cover)
            .frame(maxWidth: .infinity)
            .frame(height: 200)
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 6) {
                    Menu { NoteCoverMenu(pageID: page.id) } label: {
                        Text(L("更换封面")).font(.uiCaption)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    Rectangle().fill(Theme.line2).frame(width: 1, height: 12)
                    Button(L("移除")) { m.setCover(page.id, nil) }
                        .buttonStyle(.plain).font(.uiCaption)
                }
                .foregroundStyle(Theme.ink2)
                .padding(.horizontal, 10).frame(height: 26)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .padding(12)
                .opacity(hover ? 1 : 0)
            }
            .onHover { hover = $0 }
            .task(id: cover) {
                image = nil
                guard case .image(let link) = NoteCover.kind(cover) else { return }
                // 大图缩小了再显示（封面最宽也就一个窗口那么宽）
                image = await WallpaperModel.downsampled(URL(fileURLWithPath: m.store.resolve(link)), maxPixel: 2400, priority: .userInitiated)
            }
    }

    @ViewBuilder
    private func background(_ cover: String) -> some View {
        switch NoteCover.kind(cover) {
        case .image:
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Theme.overlay(0.05)
            }
        case .gradient(let n):
            let (a, b) = NoteCover.gradient(n)
            LinearGradient(colors: [Self.color(a), Self.color(b)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .color(let c):
            Self.color(NoteCover.hex(c))
        case nil:
            Theme.overlay(0.05)
        }
    }

    static func color(_ hex: String) -> Color { Color(hex: UInt32(hex.dropFirst(), radix: 16) ?? 0x888888) }
}

/// 换封面：选图片、渐变、纯色
private struct NoteCoverMenu: View {
    @Environment(AppModel.self) private var model
    let pageID: String

    var body: some View {
        let m = model.notes
        Button { m.chooseCoverImage(pageID) } label: { Label(L("选一张图片…"), systemImage: "photo") }
        Divider()
        Section(L("渐变")) {
            ForEach(1...NoteCover.gradientCount, id: \.self) { n in
                Button { m.setCover(pageID, "gradient:\(n)") } label: {
                    Text(verbatim: [L("海蓝"), L("薄荷"), L("日落"), L("薰衣草"), L("晨光"), L("夜空")][n - 1])
                }
            }
        }
        Section(L("纯色")) {
            ForEach(NoteColor.allCases, id: \.self) { c in
                Button { m.setCover(pageID, "color:\(c.rawValue)") } label: { Text(verbatim: c.coverName) }
            }
        }
    }
}

extension NoteColor {
    /// 纯色封面菜单里的名字
    var coverName: String {
        switch self {
        case .gray: return L("灰")
        case .brown: return L("棕")
        case .orange: return L("橙")
        case .yellow: return L("黄")
        case .green: return L("绿")
        case .blue: return L("蓝")
        case .purple: return L("紫")
        case .pink: return L("粉")
        case .red: return L("红")
        }
    }
}

// MARK: - 模板

/// 模板菜单的各项：自带的页面、数据库，自己存的
struct TemplateMenuItems: View {
    @Environment(AppModel.self) private var model
    let pick: (NoteTemplate) -> Void

    var body: some View {
        let builtIn = NoteTemplates.builtIn()
        Section(L("页面")) {
            ForEach(builtIn.filter { $0.kind == .page }) { t in item(t) }
        }
        Section(L("数据库")) {
            ForEach(builtIn.filter { $0.kind == .database }) { t in item(t) }
        }
        if !model.notes.userTemplates.isEmpty {
            Section(L("我的模板")) {
                ForEach(model.notes.userTemplates) { t in item(t) }
            }
        }
    }

    private func item(_ t: NoteTemplate) -> some View {
        Button { pick(t) } label: { Text(verbatim: (t.icon.map { $0 + "  " } ?? "") + t.name) }
    }
}

/// 空页面下面：用模板开始
private struct TemplateSuggestions: View {
    @Environment(AppModel.self) private var model
    let pageID: String

    var body: some View {
        let m = model.notes
        VStack(alignment: .leading, spacing: 8) {
            Text("或者用模板开始").font(.uiCaption).foregroundStyle(Theme.ink3)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(NoteTemplates.builtIn() + m.userTemplates) { t in
                    Button { m.applyTemplate(t, to: pageID) } label: {
                        HStack(spacing: 8) {
                            Text(verbatim: t.icon ?? "📄").font(.system(size: 15))
                            Text(verbatim: t.name).font(.uiCallout).foregroundStyle(Theme.ink2).lineLimit(1)
                            Spacer(minLength: 0)
                            if t.kind == .database {
                                Image(systemName: "tablecells").font(.system(size: 10)).foregroundStyle(Theme.ink4)
                            }
                        }
                        .padding(.horizontal, 10).frame(height: 32)
                        .background(Theme.overlay(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
        }
    }
}

// MARK: - 一块

private struct BlockRow: View {
    @Environment(AppModel.self) private var model
    let block: NoteBlock
    @State private var hover = false
    @State private var dropTarget = false

    var body: some View {
        let m = model.notes
        let selected = m.selectedBlocks.contains(block.id)
        HStack(alignment: .top, spacing: 0) {
            gutter(m)
                .frame(width: 40, height: lineHeight, alignment: .trailing)
                .padding(.top, topPadding)
                .opacity(hover ? 1 : 0)
            Spacer().frame(width: CGFloat(block.indent) * 26)
            content(m)
                .background { colorBackground }
                .padding(.top, topPadding)
                .padding(.bottom, bottomPadding)
                // 整块选中：淡淡的主题色底
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.accent.opacity(0.14))
                            .padding(.horizontal, -4).padding(.vertical, -1)
                    }
                }
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .overlay(alignment: .top) {
            if dropTarget { Rectangle().fill(Theme.accent).frame(height: 2).padding(.leading, 40 + CGFloat(block.indent) * 26) }
        }
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first, id != block.id else { return false }
            // 拖的是整块选中的块之一：选中的一起挪
            if m.selectedBlocks.contains(id) { m.moveSelectedBlocks(before: block.id) } else { m.moveBlock(id, before: block.id) }
            return true
        } isTargeted: { dropTarget = $0 }
        .overlay(alignment: .topLeading) {
            if m.slash?.block == block.id {
                SlashMenu()
                    .offset(x: 40 + CGFloat(block.indent) * 26, y: topPadding + lineHeight + 6)
            }
        }
    }

    /// 块的背景色：比字稍大一圈的圆角色块（提示框自己有底色，换成这个颜色）
    @ViewBuilder
    private var colorBackground: some View {
        if let c = block.color, c.background, block.kind != .callout {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(BlockColors.color(c))
                .padding(.horizontal, -6).padding(.vertical, -2)
        }
    }

    /// 块的文字颜色（列表的圆点、编号也用它）
    private var textColor: Color? { block.color.flatMap { $0.background ? nil : BlockColors.color($0) } }

    private var lineHeight: CGFloat {
        let f = BlockTextView.baseFont(block.kind.isText ? block.kind : .paragraph)
        return NSLayoutManager().defaultLineHeight(for: f) + BlockTextView.paragraphStyle(block.kind).lineSpacing
    }

    private var topPadding: CGFloat {
        switch block.kind {
        case .heading1: return 18
        case .heading2: return 14
        case .heading3: return 10
        case .callout, .code, .table: return 4
        default: return 2
        }
    }

    private var bottomPadding: CGFloat {
        switch block.kind {
        case .heading1, .heading2, .heading3: return 4
        case .callout, .code, .table: return 4
        default: return 1
        }
    }

    /// 左边：悬停时的“+”和拖动手柄（点开是这一块的菜单）
    private func gutter(_ m: NotesModel) -> some View {
        HStack(spacing: 0) {
            Button {
                m.insertBlock(after: block.id, text: "/")
                if let new = m.editing?.blocks.first(where: { $0.text == "/" && $0.id != block.id }) {
                    m.slash = NotesModel.SlashState(block: new.id, anchor: 0, query: "")
                    m.focusRequest = NotesModel.FocusRequest(block: new.id, location: 1)
                }
            } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .medium)).frame(width: 18, height: 20)
            }
            .buttonStyle(.plain)
            .help(L("在下面加一块"))
            Image(systemName: "circle.grid.2x3.fill").font(.system(size: 8.5)).frame(width: 16, height: 20)
                .contentShape(Rectangle())
                .onTapGesture { BlockMenu.show(for: block, model: m) }
                .help(L("拖动换位置，点开看更多操作"))
                .draggable(block.id)
        }
        .foregroundStyle(Theme.ink4)
    }

    // MARK: 内容

    @ViewBuilder
    private func content(_ m: NotesModel) -> some View {
        switch block.kind {
        case .divider:
            Rectangle().fill(Theme.line2).frame(height: 1).frame(maxWidth: .infinity).padding(.vertical, 10)
                .contentShape(Rectangle())
                .onTapGesture { select(m) }
        case .image:
            ImageBlock(block: block, select: { select(m) })
        case .page:
            PageLinkBlock(block: block)
        case .table:
            TableBlock(block: block)
        case .toc:
            TocBlock(block: block)
        case .file:
            FileBlock(block: block)
        case .code:
            text(m)
            .padding(.leading, 14).padding(.trailing, 84).padding(.vertical, 12)
            .overlay(alignment: .topTrailing) {
                Menu {
                    ForEach(["", "swift", "python", "javascript", "typescript", "bash", "json", "go", "rust", "java", "sql", "html", "css",
                             "yaml", "markdown"], id: \.self) { lang in
                        Button(lang.isEmpty ? L("纯文本") : lang) { m.setExtra(block.id, lang) }
                    }
                } label: {
                    Text(verbatim: block.extra.isEmpty ? L("纯文本") : block.extra).font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize()
                .padding(.top, 8).padding(.trailing, 10)
            }
            .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        case .callout:
            HStack(alignment: .top, spacing: 10) {
                Menu(block.extra.isEmpty ? "💡" : block.extra) {
                    ForEach(["💡", "ℹ️", "⚠️", "❗", "✅", "🔥", "📌", "🛑", "🐋"], id: \.self) { e in
                        Button(e) { m.setExtra(block.id, e) }
                    }
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .frame(height: lineHeight)
                text(m)
            }
            .padding(12)
            .background(block.color.flatMap { $0.background ? BlockColors.color($0) : nil } ?? Theme.accent.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        case .quote:
            HStack(alignment: .top, spacing: 12) {
                Rectangle().fill(textColor ?? Theme.ink2).frame(width: 3)
                text(m)
            }
            .fixedSize(horizontal: false, vertical: true)
        default:
            HStack(alignment: .top, spacing: 6) {
                prefix(m).frame(height: lineHeight)
                text(m)
            }
        }
    }

    /// 点分隔线、图片：整块选中它（⇧点：从已经选中的块选到它）
    private func select(_ m: NotesModel) {
        if NSEvent.modifierFlags.contains(.shift), !m.selectedBlocks.isEmpty {
            m.extendBlockSelection(to: block.id, from: nil)
        } else {
            m.selectBlock(block.id)
        }
    }

    @ViewBuilder
    private func prefix(_ m: NotesModel) -> some View {
        switch block.kind {
        case .bullet:
            Text(verbatim: ["•", "◦", "▪"][block.indent % 3]).font(.system(size: 16)).foregroundStyle(textColor ?? Theme.ink2).frame(width: 18)
        case .numbered:
            Text(verbatim: "\(m.number(of: block.id)).").font(.geist(14.5)).monospacedDigit().foregroundStyle(textColor ?? Theme.ink2)
                .frame(minWidth: 18, alignment: .trailing)
        case .todo:
            Button { m.toggleChecked(block.id) } label: {
                Image(systemName: block.checked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15)).foregroundStyle(block.checked ? Theme.accent : textColor ?? Theme.ink3)
            }
            .buttonStyle(.plain).frame(width: 20)
        case .toggle:
            chevron(m, size: 10)
        case .heading1, .heading2, .heading3:
            // 折叠标题：前面一个能点的小箭头
            if block.toggleable { chevron(m, size: block.kind == .heading1 ? 13 : block.kind == .heading2 ? 12 : 11) }
        default:
            EmptyView()
        }
    }

    private func chevron(_ m: NotesModel, size: CGFloat) -> some View {
        Button { m.toggleCollapsed(block.id) } label: {
            Image(systemName: "chevron.right").font(.system(size: size, weight: .bold)).foregroundStyle(textColor ?? Theme.ink2)
                .rotationEffect(.degrees(block.collapsed ? 0 : 90))
                .frame(width: size + 8, height: lineHeight).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(block.collapsed ? L("展开") : L("收起"))
    }

    private func text(_ m: NotesModel) -> some View {
        BlockText(block: block, placeholder: placeholder(m))
    }

    private func placeholder(_ m: NotesModel) -> String {
        switch block.kind {
        case .heading1: return L("一级标题")
        case .heading2: return L("二级标题")
        case .heading3: return L("三级标题")
        case .bullet, .numbered: return L("列表")
        case .todo: return L("待办")
        case .toggle: return L("折叠块")
        case .quote: return L("引用")
        case .callout: return L("写点要提醒的")
        case .code: return L("代码")
        default: return L("输入 / 选择块类型，或者直接写")
        }
    }
}

// MARK: - 图片、子页面

private struct ImageBlock: View {
    @Environment(AppModel.self) private var model
    let block: NoteBlock
    /// 点图片：整块选中它
    var select: () -> Void = {}
    @State private var image: NSImage?
    @State private var missing = false

    var body: some View {
        let m = model.notes
        VStack(alignment: .leading, spacing: 4) {
            if let remote = Self.remoteURL(block.text) {
                // 网上的图片不自动下载（笔记不联网），点了用浏览器打开
                Button { NSWorkspace.shared.open(remote) } label: {
                    Label(L("网上的图片（不自动加载）：\(remote.host() ?? remote.absoluteString)"), systemImage: "globe")
                        .font(.uiCaption).foregroundStyle(Theme.ink3).padding(12)
                        .background(Theme.overlay(0.04), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(remote.absoluteString)
            } else if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: min(image.size.width, 720), maxHeight: 520, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .onTapGesture { select() }
            } else if missing {
                Label(L("图片找不到了：\(block.text)"), systemImage: "photo.badge.exclamationmark")
                    .font(.uiCaption).foregroundStyle(Theme.ink3).padding(12)
                    .background(Theme.overlay(0.04), in: RoundedRectangle(cornerRadius: 6))
            } else {
                RoundedRectangle(cornerRadius: 6).fill(Theme.overlay(0.04)).frame(height: 120)
            }
            TextField(L("添加说明"), text: Binding(get: { block.extra }, set: { m.setExtra(block.id, $0) }))
                .textFieldStyle(.plain).font(.uiCaption).foregroundStyle(Theme.ink3)
        }
        .task(id: block.text) {
            guard Self.remoteURL(block.text) == nil else { return }
            let path = m.store.resolve(block.text)
            let loaded = await Task.detached { NSImage(contentsOfFile: path) }.value
            image = loaded
            missing = loaded == nil
        }
    }
}

extension ImageBlock {
    static func remoteURL(_ link: String) -> URL? {
        let lower = link.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") else { return nil }
        return URL(string: link)
    }
}

private struct PageLinkBlock: View {
    @Environment(AppModel.self) private var model
    let block: NoteBlock
    @State private var hover = false

    var body: some View {
        let m = model.notes
        if let target = m.library[block.text] {
            Button { m.open(target.id) } label: {
                HStack(spacing: 6) {
                    NoteIcon(page: target, size: 14)
                    Text(verbatim: target.displayTitle).font(.geist(14.5, .medium)).foregroundStyle(Theme.ink)
                        .underline(hover, color: Theme.ink3)
                    if target.isDatabase {
                        Text(L("数据库 · \(m.library.rows(of: target.id).count) 行")).font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover = $0 }
        } else {
            Label(L("页面不在了"), systemImage: "doc.questionmark").font(.uiCallout).foregroundStyle(Theme.ink3).padding(.vertical, 3)
        }
    }
}

// MARK: - 斜杠菜单

private struct SlashMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.notes
        let items = m.slashItems
        let selected = m.slash?.index ?? 0
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    if items.isEmpty {
                        Text("没有这种块").font(.uiCaption).foregroundStyle(Theme.ink3).padding(10)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        Button { m.chooseSlash(item) } label: {
                            HStack(spacing: 10) {
                                SymbolTile(symbol: item.symbol, size: 26)
                                Text(verbatim: item.title).font(.uiCallout).foregroundStyle(Theme.ink)
                                Spacer()
                            }
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 7).fill(i == selected ? Theme.accent.opacity(0.16) : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(i)
                    }
                }
                .padding(6)
            }
            .frame(width: 250, height: min(320, CGFloat(max(items.count, 1)) * 35 + 12))
            .onChange(of: selected) { _, i in proxy.scrollTo(i) }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
    }
}

// MARK: - 图标

private struct IconPicker: View {
    @Environment(AppModel.self) private var model
    let pageID: String
    let close: () -> Void

    static let icons = ["📄", "📝", "📚", "📖", "🗂️", "📁", "📌", "📎", "✅", "☑️", "🗓️", "⏰", "💡", "🔥", "⭐", "🎯",
                        "🚀", "🧠", "💼", "🏠", "✈️", "🍜", "🎵", "🎬", "📷", "🎨", "🧪", "💻", "🛠️", "🐛", "📦", "🔒",
                        "💰", "📈", "🌱", "🌊", "🐋", "🐟", "🐸", "🌙", "☀️", "❤️", "😀", "🤔", "🎉", "🏃", "🧘", "📮"]

    var body: some View {
        let m = model.notes
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 4), count: 8), spacing: 4) {
                ForEach(Self.icons, id: \.self) { icon in
                    Button {
                        m.updateMeta(pageID) { $0.icon = icon }
                        close()
                    } label: {
                        Text(verbatim: icon).font(.system(size: 20)).frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack {
                Button(L("随机")) {
                    m.updateMeta(pageID) { $0.icon = Self.icons.randomElement() }
                    close()
                }
                Spacer()
                Button(L("去掉图标")) {
                    m.updateMeta(pageID) { $0.icon = nil }
                    close()
                }
            }
            .buttonStyle(StudioButtonStyle(kind: .quiet))
        }
        .padding(12)
    }
}

// MARK: - 历史版本

/// 一个页面的旧版本：左边按时间列出来，右边看内容，可以换回去
private struct NoteHistorySheet: View {
    @Environment(AppModel.self) private var model
    let pageID: String
    @State private var versions: [NotesModel.HistoryVersion] = []
    @State private var chosen: String?

    var body: some View {
        let m = model.notes
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("历史版本")).font(.geist(17, .semibold))
                    Text(L("AI 整段改写、别处改了正在编辑的页面、换回旧版本之前，都会把当时的版本留在这里（每页最多 20 份）"))
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                Spacer()
            }
            .padding([.horizontal, .top], 22).padding(.bottom, 14)
            Rectangle().fill(Theme.line).frame(height: 1)
            if versions.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 28, weight: .light)).foregroundStyle(Theme.ink3)
                    Text(L("这一页还没有历史版本")).font(.uiCallout).foregroundStyle(Theme.ink3)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(versions) { v in
                                Button { chosen = v.id } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(v.date.map { DateText.relative($0) } ?? L("未知时间")).font(.uiCallout.weight(.medium))
                                        if let d = v.date {
                                            Text(d.formatted(date: .abbreviated, time: .standard)).font(.uiCaption).foregroundStyle(Theme.ink3)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10).padding(.vertical, 7)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(chosen == v.id ? Theme.accent.opacity(0.16) : Color.clear))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(10)
                    }
                    .frame(width: 210)
                    Rectangle().fill(Theme.line).frame(width: 1)
                    ScrollView {
                        if let v = versions.first(where: { $0.id == chosen }) {
                            NoteReadOnlyView(page: v.page).padding(20)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack {
                Spacer()
                Button(L("关闭")) { m.historyFor = nil }
                    .buttonStyle(StudioButtonStyle(kind: .secondary))
                    .keyboardShortcut(.cancelAction)
                Button(L("换回这一版")) {
                    if let v = versions.first(where: { $0.id == chosen }) { m.restoreVersion(v, of: pageID) }
                    m.historyFor = nil
                }
                .buttonStyle(StudioButtonStyle(kind: .primary))
                .disabled(chosen == nil)
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
        }
        .frame(width: 760, height: 520)
        .onAppear {
            versions = m.historyVersions(of: pageID)
            chosen = versions.first?.id
        }
    }
}

/// 只读地显示一个页面的块（历史版本预览用）
struct NoteReadOnlyView: View {
    let page: NotePage

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text((page.meta.icon.map { $0 + " " } ?? "") + page.displayTitle).font(.geist(22, .bold))
                .padding(.bottom, 6)
            ForEach(Array(page.blocks.enumerated()), id: \.offset) { _, b in
                row(b).padding(.leading, CGFloat(b.indent) * 22)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func row(_ b: NoteBlock) -> some View {
        let text = NoteInline.plain(b.text)
        switch b.kind {
        case .heading1: Text(text).font(.geist(20, .bold))
        case .heading2: Text(text).font(.geist(17, .semibold))
        case .heading3: Text(text).font(.geist(15, .semibold))
        case .bullet: Label { Text(text) } icon: { Text("•") }.font(.uiBody)
        case .numbered: Label { Text(text) } icon: { Text("–") }.font(.uiBody)
        case .todo:
            Label { Text(text).strikethrough(b.checked) } icon: { Image(systemName: b.checked ? "checkmark.square.fill" : "square") }
                .font(.uiBody)
        case .toggle: Label { Text(text) } icon: { Image(systemName: "chevron.right") }.font(.uiBody)
        case .quote:
            Text(text).font(.uiBody).padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(Theme.ink3).frame(width: 2) }
        case .callout:
            Text((b.extra.isEmpty ? "" : b.extra + " ") + text).font(.uiBody)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.06)))
        case .code:
            Text(b.text).font(.geistMono(12)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.overlay(0.06)))
        case .divider: Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 6)
        case .image: Label(b.extra.isEmpty ? L("图片") : b.extra, systemImage: "photo").font(.uiCallout).foregroundStyle(Theme.ink3)
        case .page: Label(L("子页面"), systemImage: "doc.text").font(.uiCallout).foregroundStyle(Theme.ink3)
        case .paragraph: Text(text.isEmpty ? " " : text).font(.uiBody)
        case .table:
            let table = b.table
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                ForEach(Array(table.rows.enumerated()), id: \.offset) { r, cells in
                    GridRow {
                        ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                            Text(verbatim: NoteInline.plain(cell)).font(.uiBody).fontWeight(table.header && r == 0 ? .semibold : .regular)
                        }
                    }
                }
            }
        case .toc: Label(L("目录"), systemImage: "list.bullet.indent").font(.uiCallout).foregroundStyle(Theme.ink3)
        case .file: Label(b.fileName, systemImage: "paperclip").font(.uiCallout).foregroundStyle(Theme.ink3)
        }
    }
}
