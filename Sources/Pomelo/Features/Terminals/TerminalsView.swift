import AppKit
import PomeloCore
import SwiftUI

// “终端”页：左边 项目 → worktree → 终端（⌘B 收起），右边一面墙的实时缩略画面；点一块打开大画面，直接在里面打字。

struct TerminalsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.terminals
        VStack(spacing: 0) {
            ModuleHeader(section: .terminals, subtitle: subtitle) {
                HStack(spacing: 10) {
                    if m.availability == .ready {
                        NewTerminalMenu()
                        Button { m.refresh() } label: { Image(systemName: "arrow.clockwise") }
                            .help(L("重新读一遍终端列表"))
                        Button { withAnimation(Motion.ease) { model.prefs.terminalsListHidden.toggle() } } label: {
                            Image(systemName: "sidebar.left")
                        }
                        .keyboardShortcut("b", modifiers: .command)
                        .help(model.prefs.terminalsListHidden ? L("显示终端列表（⌘B）") : L("收起终端列表（⌘B）"))
                        .accessibilityLabel(model.prefs.terminalsListHidden ? L("显示终端列表") : L("收起终端列表"))
                    }
                }
            }
            content
        }
        .pinnedNotice(m.notice, kind: m.noticeIsFailure ? .failure : .info) { m.notice = nil }
        .onAppear { m.appear() }
        .onDisappear { m.disappear() }
        .onChange(of: model.mainWindowOnScreen) { _, on in m.windowOnScreenChanged(on) }
        .confirmationDialog(m.closeRequest.map { L("关掉“\($0.displayTitle)”？") } ?? "",
                            isPresented: Binding(get: { m.closeRequest != nil }, set: { if !$0 { m.closeRequest = nil } }),
                            titleVisibility: .visible, presenting: m.closeRequest) { p in
            Button(L("关闭"), role: .destructive) { m.close(p) }
            Button(L("取消"), role: .cancel) { m.closeRequest = nil }
        } message: { p in
            Text(L("里面还在运行 \(p.command)，关掉会结束它（tmux kill-pane）。"))
        }
        .alert(L("给终端改名"), isPresented: Binding(get: { m.renameRequest != nil }, set: { if !$0 { m.renameRequest = nil } })) {
            TextField(L("名字"), text: Binding(get: { m.renameRequest?.name ?? "" }, set: { m.renameRequest?.name = $0 }))
            Button(L("改名")) { if let r = m.renameRequest { m.rename(r) } }
            Button(L("取消"), role: .cancel) { m.renameRequest = nil }
        } message: {
            Text("改的是 tmux 的窗口名，在 iTerm 里接上时也看得到")
        }
    }

    private var subtitle: String {
        let m = model.terminals
        guard m.availability == .ready, m.loaded else { return AppSection.terminals.subtitle }
        return m.panes.isEmpty ? L("在大肥鱼管家自己的 tmux 里（tmux -L dafeiyu），不碰你自己的 tmux")
            : L("\(m.panes.count) 个终端，在大肥鱼管家自己的 tmux 里（tmux -L dafeiyu）")
    }

    @ViewBuilder private var content: some View {
        let m = model.terminals
        switch m.availability {
        case .unknown:
            ScanningView(title: L("正在找 tmux…"), detail: L("在登录 shell 的 PATH 里找"))
        case .missing:
            TmuxMissingView()
        case .ready:
            HStack(alignment: .top, spacing: 16) {
                if !model.prefs.terminalsListHidden {
                    TerminalsSidebarList()
                        .frame(width: 236)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Group {
                    if let pane = m.focusedPane {
                        TerminalFocusView(pane: pane)
                    } else {
                        TerminalWall()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
    }
}

// MARK: - 状态

extension TerminalsModel {
    /// 终端上那个小标签：智能体的状态（钩子报的）> 已退出 > 在跑的命令；空闲的 shell 没有
    func status(_ p: TmuxPane) -> (text: String, color: Color)? {
        if let a = agent(for: p) { return (a.status.title, a.status.color) }
        if p.dead { return (p.deadStatus.map { L("已退出（\($0)）") } ?? L("已退出"), Theme.ink3) }
        if !p.isIdleShell { return (p.command, Theme.accent) }
        return nil
    }

    func dotColor(_ p: TmuxPane) -> Color {
        if let a = agent(for: p) { return a.status.color }
        if p.dead { return Theme.danger.opacity(0.7) }
        return p.isIdleShell ? Theme.ink4 : Theme.accent
    }

    /// 一组窗格里最要紧的状态的颜色（工作区那一行的点）
    func dotColor(panes ids: [String]) -> Color {
        let list = ids.compactMap { id in panes.first { $0.paneID == id } }
        if let s = list.compactMap({ agent(for: $0) }).min(by: { $0.status.rank < $1.status.rank }) { return s.status.color }
        return list.contains { !$0.isIdleShell && !$0.dead } ? Theme.accent : Theme.ink4
    }

    /// 窗格在工作区里的哪个子目录（在工作区根目录就不写）
    func relativePath(_ p: TmuxPane) -> String {
        guard let ws = workspace(of: p)?.workspace else { return Paths.display(p.path) }
        if p.path == ws.path { return ws.title }
        if Paths.isDescendant(p.path, of: ws.path) { return ws.title + "/" + String(p.path.dropFirst(ws.path.count + 1)) }
        return Paths.display(p.path)
    }
}

extension ReposModel {
    /// 打开 .command 文件用的终端（只认 终端 和 iTerm，其余交给系统的“终端”）
    var commandRunnerName: String {
        terminals.first { $0.id == preferredTerminal && $0.id == "com.googlecode.iterm2" }?.name ?? L("终端")
    }
}

private struct StatusDot: View {
    let color: Color
    var size: CGFloat = 7

    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
    }
}

// MARK: - 新终端

private struct NewTerminalMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.terminals
        let here = m.selectedWorkspace ?? m.focusedPane.flatMap { m.workspace(of: $0)?.workspace }
        let recent = model.repos.repos.filter { !$0.isWorktree }
            .sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }.prefix(10)
        // 直接点“新终端”：不用选文件夹，在 ~ 里开一个 shell；点旁边的箭头才展开菜单（在哪开、开什么）。
        // 不用带 primaryAction 的系统菜单按钮：那个是 AppKit 画的，字是灰的、染不成主题色
        HStack(spacing: 2) {
            Button { m.newTerminal(in: Paths.home) } label: {
                Label(m.creating ? L("正在开…") : L("新终端"), systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .help(L("点一下在 ~ 里开一个终端；点旁边的箭头选在哪个项目、文件夹里开，或者开 Claude Code、Codex"))
            Menu {
                Section(L("在 ~ 里")) { kinds(Paths.home) }
                if let here {
                    Section(L("在 \(here.title) 里")) { kinds(here.path) }
                }
                Section(L("项目")) {
                    ForEach(Array(recent)) { repo in
                        Menu(repo.name) { kinds(repo.path) }
                    }
                }
                Button(L("选择文件夹…")) { pickFolder() }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(L("在哪开新终端"))
        }
        .foregroundStyle(Theme.accent)
        .tint(Theme.accent)
        .disabled(m.creating)
        .onAppear { if model.repos.repos.isEmpty { model.repos.scanIfNeeded() } }
    }

    @ViewBuilder private func kinds(_ path: String) -> some View {
        let m = model.terminals
        Button(L("Shell")) { m.newTerminal(in: path) }
        ForEach(CodingAgent.allCases) { a in
            if m.agentPaths[a] != nil {
                Button(a.title) { m.newTerminal(in: path, kind: .agent(a)) }
            }
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = L("在哪个文件夹里开终端")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.terminals.newTerminal(in: url.path)
    }
}

// MARK: - 没有 tmux

private struct TmuxMissingView: View {
    @Environment(AppModel.self) private var model
    @State private var copied = false

    var body: some View {
        VStack(spacing: 14) {
            HeroIcon(symbol: "terminal")
            Text("需要 tmux").font(.geist(17, .semibold))
            Text("“终端”页用 tmux 跑终端，只开大肥鱼管家自己的 tmux 服务器，不碰你自己的 tmux 和会话。终端里找不到 tmux 命令：装好以后点“重新检测”。")
                .font(.uiCallout).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
                .frame(maxWidth: 480)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                CodeChip(text: "brew install tmux", prompt: true, size: 12)
                Button(copied ? L("已复制") : L("复制")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("brew install tmux", forType: .string)
                    copied = true
                }
                Button("重新检测") { model.terminals.recheck() }
                    .buttonStyle(StudioButtonStyle(kind: .primary))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - 左边一栏

private struct TerminalsSidebarList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.terminals
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                row(selected: m.filter == .all && m.focused == nil, indent: 0) {
                    Image(systemName: "square.grid.2x2").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.ink3).frame(width: 14)
                    Text("全部终端").font(.geist(12.5, .semibold))
                    Spacer(minLength: 4)
                    Text(verbatim: "\(m.panes.count)").font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                } action: {
                    m.focused = nil
                    m.filter = .all
                }
                if m.loaded && m.panes.isEmpty {
                    Text("还没有终端。点右上角的“新终端”，或者在“项目”页的仓库、worktree 菜单里选“在终端页里打开”。")
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8).padding(.top, 8)
                }
                ForEach(m.projects) { project in
                    HStack(spacing: 6) {
                        Text(verbatim: project.name).font(.geist(11, .semibold)).foregroundStyle(Theme.ink3).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 12)
                    .padding(.bottom, 2)
                    ForEach(project.workspaces) { ws in
                        workspaceRow(ws, project: project)
                        ForEach(ws.panes, id: \.self) { id in
                            if let p = m.panes.first(where: { $0.paneID == id }) { paneRow(p) }
                        }
                    }
                }
            }
            .padding(8)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .studioCard(cornerRadius: 14)
    }

    private func workspaceRow(_ ws: TerminalWorkspace, project: TerminalProject) -> some View {
        let m = model.terminals
        return row(selected: m.filter == .workspace(ws.path) && m.focused == nil, indent: 0) {
            Image(systemName: project.isOther ? "folder" : (ws.isWorktree ? "arrow.triangle.branch" : "shippingbox"))
                .font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.ink3).frame(width: 14)
            Text(verbatim: ws.title).font(.geistMono(11.5, .medium)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            StatusDot(color: m.dotColor(panes: ws.panes), size: 6)
            Text(verbatim: "\(ws.panes.count)").font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
        } action: {
            m.focused = nil
            m.filter = .workspace(ws.path)
        }
        .help(Paths.display(ws.path))
    }

    private func paneRow(_ p: TmuxPane) -> some View {
        let m = model.terminals
        return row(selected: m.focused == p.paneID, indent: 16) {
            StatusDot(color: m.dotColor(p))
                .frame(width: 14)
            Text(verbatim: p.displayTitle).font(.geist(12)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        } action: {
            m.focused = p.paneID
        }
        .contextMenu { TerminalPaneMenu(pane: p) }
    }

    private func row(selected: Bool, indent: CGFloat, @ViewBuilder label: () -> some View, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) { label() }
                .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                .padding(.leading, 8 + indent)
                .padding(.trailing, 8)
                .frame(height: 27)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.overlay(0.09))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 终端的右键菜单 / “…”菜单
private struct TerminalPaneMenu: View {
    @Environment(AppModel.self) private var model
    let pane: TmuxPane

    var body: some View {
        let m = model.terminals
        Button(L("打开")) { m.focused = pane.paneID }
        Button(L("在 \(model.repos.commandRunnerName) 里接上")) { m.attachInTerminal(pane) }
        Button(L("改名…")) { m.renameRequest = TerminalsModel.RenameRequest(pane: pane, name: pane.displayTitle) }
        Button(L("复制目录")) { model.repos.copyPath(pane.path) }
        Divider()
        Button(L("关闭…"), role: .destructive) { m.requestClose(pane) }
    }
}

// MARK: - 墙

private struct TerminalWall: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.terminals
        let list = m.wallPanes
        if !m.loaded {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if list.isEmpty {
            VStack(spacing: 12) {
                HeroIcon(symbol: "terminal")
                Text(m.panes.isEmpty ? L("还没有终端") : L("这里没有终端")).font(.geist(17, .semibold))
                Text("每个项目、每个 worktree 有自己的一组终端：Claude Code、Codex 在里面跑，这里一眼看到它们在做什么、在不在等你。")
                    .font(.uiCallout).foregroundStyle(Theme.ink3).multilineTextAlignment(.center).frame(maxWidth: 420)
                    .fixedSize(horizontal: false, vertical: true)
                if let ws = m.selectedWorkspace {
                    Button(L("在 \(ws.title) 里开一个")) { m.newTerminal(in: ws.path) }
                        .buttonStyle(StudioButtonStyle(kind: .primary))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 560), spacing: 14, alignment: .top)], spacing: 14) {
                    ForEach(list) { p in TerminalTile(pane: p) }
                }
                .padding(.bottom, 8)
            }
        }
    }
}

private struct TerminalTile: View {
    @Environment(AppModel.self) private var model
    let pane: TmuxPane

    var body: some View {
        let m = model.terminals
        let p = pane
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                StatusDot(color: m.dotColor(p))
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: p.displayTitle).font(.geist(12.5, .semibold)).lineLimit(1)
                    Text(verbatim: m.relativePath(p)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 6)
                if let s = m.status(p) { Pill(text: s.text, color: s.color) }
                Menu { TerminalPaneMenu(pane: p) } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            // 在等你：等的是什么（批准框里的命令、问的问题）写在画面上面一行，不挡住画面里的选项
            if let a = m.agent(for: p), a.status.isWaiting, let text = a.preview {
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill").font(.system(size: 9.5))
                    Text(verbatim: text).font(.geist(11, .medium)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Theme.warn)
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(Theme.warn.opacity(0.1))
            }
            TileScreen(box: m.box(p.paneID))
                .frame(height: 188)
                .background(TerminalPalette.background)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .studioCard(cornerRadius: 14)
        .contentShape(Rectangle())
        .onTapGesture { m.focused = p.paneID }
        .contextMenu { TerminalPaneMenu(pane: p) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .help(L("点开看大画面、打字"))
    }
}

/// 缩略图里的那一屏：单独一个视图，画面一变只有它重画
private struct TileScreen: View {
    @Environment(AppModel.self) private var model
    let box: TerminalScreenBox

    var body: some View {
        TerminalLinesView(screen: box.screen, fontName: model.prefs.terminalFont)
    }
}

// MARK: - 大画面

private struct TerminalFocusView: View {
    @Environment(AppModel.self) private var model
    let pane: TmuxPane

    var body: some View {
        let m = model.terminals
        let p = pane
        VStack(alignment: .leading, spacing: 10) {
            // 整行放得下就带文字；放不下（窗口窄、英文长）时按钮只留图标
            ViewThatFits(in: .horizontal) {
                header(p, labels: true)
                header(p, labels: false)
            }
            if let a = m.agent(for: p), a.status.isWaiting {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Theme.warn)
                    Text(verbatim: a.preview ?? a.status.title).font(.uiCallout).foregroundStyle(Theme.ink2).lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.warn.opacity(0.1)))
            }
            FocusTerminal(pane: p)
        }
    }

    private func header(_ p: TmuxPane, labels: Bool) -> some View {
        let m = model.terminals
        return HStack(spacing: 10) {
            Button { m.focused = nil } label: { Label("全部终端", systemImage: "chevron.left") }
                .buttonStyle(StudioButtonStyle(kind: .quiet))
                .fixedSize()
            if model.prefs.terminalsListHidden { PaneSwitcher(current: p) }
            StatusDot(color: m.dotColor(p))
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: p.displayTitle).font(.geist(14, .semibold)).lineLimit(1)
                Text(verbatim: m.relativePath(p) + " · " + p.session).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1)
                    .truncationMode(.middle)
            }
            // 理想宽度给得小一点：标题、目录长的时候先截短它们，按钮上的字留着
            .frame(minWidth: 60, idealWidth: 150, maxWidth: 360, alignment: .leading)
            if let s = m.status(p) { Pill(text: s.text, color: s.color).fixedSize() }
            Spacer(minLength: 8)
            FontSizeControl()
            actions(p, labels: labels)
            Menu {
                Button(L("改名…")) { m.renameRequest = TerminalsModel.RenameRequest(pane: p, name: p.displayTitle) }
                Button(L("复制目录")) { model.repos.copyPath(p.path) }
                Divider()
                Button(L("字号恢复默认")) { model.prefs.adjustTerminalFont(0) }
                Button(L("终端设置…")) {
                    model.settingsTab = .dev
                    model.section = .settings
                }
                Divider()
                Button(L("关闭…"), role: .destructive) { m.requestClose(p) }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    private func actions(_ p: TmuxPane, labels: Bool) -> some View {
        let m = model.terminals
        let attach = L("在 \(model.repos.commandRunnerName) 里接上")
        return Button { m.attachInTerminal(p) } label: {
            if labels { Label(attach, systemImage: "arrow.up.forward.app") } else { Image(systemName: "arrow.up.forward.app") }
        }
        .help(L("在新窗口里 tmux attach 到这个会话；关掉那个窗口只是断开，终端照常在跑"))
        .accessibilityLabel(attach)
        .fixedSize()
    }
}

/// 字号：小 A、13、大 A（⌘- / ⌘=；⌘0 已经是“前往 › 显示器”，恢复默认放在“…”菜单里）
private struct FontSizeControl: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let prefs = model.prefs
        HStack(spacing: 0) {
            Button { prefs.adjustTerminalFont(-1) } label: {
                Text(verbatim: "A").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 20).contentShape(Rectangle())
            }
            .keyboardShortcut("-", modifiers: .command)
            .help(L("字小一点（⌘-）"))
            .disabled(prefs.terminalFontSize <= Preferences.terminalFontSizes.lowerBound)
            Text(verbatim: "\(Int(prefs.terminalFontSize))").font(.geistMono(11, .medium)).foregroundStyle(Theme.ink2)
                .frame(minWidth: 22)
                .help(L("终端字号（pt）"))
            Button { prefs.adjustTerminalFont(1) } label: {
                Text(verbatim: "A").font(.system(size: 14, weight: .semibold)).frame(width: 22, height: 20).contentShape(Rectangle())
            }
            .keyboardShortcut("=", modifiers: .command)
            .help(L("字大一点（⌘=）"))
            .disabled(prefs.terminalFontSize >= Preferences.terminalFontSizes.upperBound)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 4)
        .background(Capsule().fill(Theme.overlay(0.06)))
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
        .fixedSize()
    }
}

/// 列表收起时换终端：一个下拉菜单，按 项目 / 文件夹 分组
private struct PaneSwitcher: View {
    @Environment(AppModel.self) private var model
    let current: TmuxPane

    var body: some View {
        let m = model.terminals
        Menu {
            ForEach(m.projects) { project in
                Section(project.name) {
                    ForEach(project.workspaces) { ws in
                        ForEach(ws.panes, id: \.self) { id in
                            if let p = m.panes.first(where: { $0.paneID == id }) {
                                Button {
                                    m.focused = p.paneID
                                } label: {
                                    Text(verbatim: (p.paneID == current.paneID ? "✓ " : "") + p.displayTitle + "  ·  " + ws.title)
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "rectangle.stack")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(L("换一个终端"))
        .accessibilityLabel(L("换一个终端"))
    }
}

/// 大画面里的终端：单独一个视图，画面一变只有它重画（上面的标题不跟着算）
private struct FocusTerminal: View {
    @Environment(AppModel.self) private var model
    let pane: TmuxPane
    @State private var typing = false

    var body: some View {
        let m = model.terminals
        let prefs = model.prefs
        let box = m.box(pane.paneID)
        TerminalCanvasView(pane: pane, screen: box.screen, model: m, fontName: prefs.terminalFont, fontSize: CGFloat(prefs.terminalFontSize),
                           lineHeight: CGFloat(prefs.terminalLineHeight), optionAsMeta: prefs.terminalOptionAsMeta,
                           accent: NSColor(Theme.accent)) { typing = $0 }
            .background(TerminalPalette.background)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(typing ? Theme.accent.opacity(0.55) : Theme.line, lineWidth: typing ? 1.5 : 1))
            .overlay(alignment: .bottomTrailing) {
                // 没在打字时提示一下：点一下就能打字
                if !typing && !pane.dead {
                    Label("点一下开始打字", systemImage: "keyboard")
                        .font(.geist(11, .medium))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                        .padding(14)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(Motion.ease, value: typing)
            .environment(\.colorScheme, .dark)
    }
}
