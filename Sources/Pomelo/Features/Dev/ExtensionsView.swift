import AppKit
import Observation
import PomeloCore
import SwiftUI

/// “扩展与包”：编辑器扩展、Homebrew、全局包、MCP 服务器
@MainActor
@Observable
final class ExtensionsModel {
    enum Tab: String, CaseIterable { case editors, brew, packages, mcp }

    var tab: Tab = .editors
    var search = ""
    var brewFilter = 0   // 0 全部 1 可升级 2 自己装的 3 依赖

    private(set) var editors: EditorExtensionsScan?
    private(set) var brew: BrewScan?
    private(set) var packages: [GlobalPackage]?
    private(set) var mcp: [MCPServerEntry]?
    private(set) var mcpClients: [MCPClient] = []
    private(set) var loading: Set<Tab> = []

    @ObservationIgnored unowned let app: AppModel
    var tasks: DevTaskCenter { app.tasks }

    init(app: AppModel) { self.app = app }

    private var env: LoginEnvironment { app.devEnv.env ?? LoginEnvironment.current() }

    func loadIfNeeded() {
        if editors == nil { load(.editors) }
        if brew == nil { load(.brew) }
        if packages == nil { load(.packages) }
        if mcp == nil { load(.mcp) }
    }

    func reloadAll() { for t in Tab.allCases { load(t) } }

    func load(_ tab: Tab) {
        guard !loading.contains(tab) else { return }
        loading.insert(tab)
        Task.detached(priority: .userInitiated) {
            let env = await self.app.loginEnvironment()
            switch tab {
            case .editors:
                let r = EditorExtensions.scan(env: env)
                await MainActor.run { self.editors = r }
            case .brew:
                let r = Homebrew.scan(env: env)
                await MainActor.run { self.brew = r }
            case .packages:
                let r = GlobalPackages.scan(env: env)
                await MainActor.run { self.packages = r }
            case .mcp:
                let r = MCPConfigs.scan()
                let clients = MCPConfigs.clients()
                await MainActor.run {
                    self.mcp = r
                    self.mcpClients = clients
                }
            }
            await MainActor.run { _ = self.loading.remove(tab) }
        }
    }

    // MARK: 编辑器

    func editorName(_ id: String) -> String { editors?.editors.first { $0.id == id }?.name ?? id }

    func installExtension(_ identifier: String, into editor: EditorInfo) {
        guard let cli = editor.cli else { return }
        tasks.run(L("把 \(identifier) 装到 \(editor.name)"), argv: EditorExtensions.installCommand(identifier, cli: cli), env: env) { [weak self] _ in
            self?.load(.editors)
        }
    }

    func uninstallExtension(_ e: EditorExtension) {
        guard let editor = editors?.editors.first(where: { $0.id == e.editor }), let cli = editor.cli else { return }
        let argv = EditorExtensions.uninstallCommand(e, cli: cli)
        tasks.ask(L("从 \(editor.name) 卸载 \(e.displayName)"), message: L("会执行："), detail: argv.map(Shell.quote).joined(separator: " "),
                  button: L("卸载"), destructive: true) { [weak self] in
            guard let self else { return }
            self.tasks.run(L("从 \(editor.name) 卸载 \(e.displayName)"), argv: argv, env: self.env) { _ in self.load(.editors) }
        }
    }

    func cleanLeftovers() {
        guard let leftovers = editors?.leftovers, !leftovers.isEmpty else { return }
        let total = leftovers.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        tasks.ask(L("清理旧版本扩展"), message: L("编辑器升级扩展后留下的 \(leftovers.count) 个旧版本目录（\(ByteFormat.string(total))）会移到废纸篓，可以恢复。建议先退出编辑器。"),
                  detail: leftovers.prefix(12).map { L("\(self.editorName($0.editor))：\($0.name)") }.joined(separator: "\n"),
                  button: L("移到废纸篓"), destructive: true) { [weak self] in
            for l in leftovers { try? FileManager.default.trashItem(at: URL(fileURLWithPath: l.path), resultingItemURL: nil) }
            self?.load(.editors)
        }
    }

    // MARK: Homebrew

    func brewRun(_ title: String, _ argv: [String], confirm: String? = nil, destructive: Bool = false) {
        let run = { [weak self] in
            guard let self else { return }
            self.tasks.run(title, argv: argv, env: self.env) { _ in
                self.load(.brew)
                self.app.devEnv.scan(refreshEnv: false)
            }
        }
        if let confirm {
            tasks.ask(title, message: confirm, detail: argv.map(Shell.quote).joined(separator: " "), button: L("执行"), destructive: destructive) { run() }
        } else {
            run()
        }
    }

    // MARK: 全局包

    func uninstallPackage(_ p: GlobalPackage) {
        if let argv = GlobalPackages.uninstallCommand(p) {
            tasks.ask(L("卸载 \(p.name)"), message: L("会执行："), detail: argv.map(Shell.quote).joined(separator: " "), button: L("卸载"), destructive: true) { [weak self] in
                guard let self else { return }
                self.tasks.run(L("卸载 \(p.name)"), argv: argv, env: self.env) { _ in self.load(.packages) }
            }
        } else if let path = p.path {
            tasks.ask(L("删除 \(p.name)"), message: L("会把这个程序移到废纸篓："), detail: Paths.display(path), button: L("移到废纸篓"), destructive: true) { [weak self] in
                try? FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                self?.load(.packages)
            }
        }
    }

    func upgradePackage(_ p: GlobalPackage) {
        guard let argv = GlobalPackages.upgradeCommand(p) else { return }
        tasks.run(L("升级 \(p.name)"), argv: argv, env: env) { [weak self] _ in self?.load(.packages) }
    }

    // MARK: MCP

    /// 把一个服务器复制到另一个工具
    func copy(_ server: MCPServerEntry, to client: MCPClient) {
        guard let raw = server.rawJSON, let obj = MCPConfigs.convert(rawJSON: raw, to: client.format) else { return }
        switch client.format {
        case .claudeCode:
            guard let argv = MCPConfigs.claudeCodeAddCommand(name: server.name, server: obj) else { return }
            tasks.ask(L("加到 Claude Code"), message: L("用 Claude Code 自己的命令添加到用户级配置（命令里含原始配置，可能有密钥，所以这里不显示）。"),
                      button: L("添加")) { [weak self] in
                guard let self else { return }
                // 最后一个参数是整份配置（env 里可能有密钥）：控制台和操作记录里只显示不带它的写法
                let shown = (argv.dropLast().map(Shell.quote) + [L("（配置内容不显示）")]).joined(separator: " ")
                self.tasks.run(L("把 \(server.name) 加到 Claude Code"), argv: argv, display: shown, env: self.env) { _ in self.load(.mcp) }
            }
        case .codexTOML:
            tasks.ask(L("加到 \(client.name)"), message: L("会把 [mcp_servers.\(server.name)] 写进 \(Paths.display(client.configFile))：已有这一段就原地更新，没有就加在末尾（先备份）。"), button: L("添加")) { [weak self] in
                do {
                    try MCPConfigs.addToCodex(name: server.name, server: obj, file: client.configFile)
                    self?.app.devEnv.inform(L("已把 \(server.name) 加到 \(client.name)，重新打开 \(client.name) 生效"))
                } catch {
                    self?.app.devEnv.fail(L("添加失败：\(error.localizedDescription)"))
                }
                self?.load(.mcp)
            }
        case .mcpServers, .vscodeServers:
            tasks.ask(L("加到 \(client.name)"), message: L("会写进 \(Paths.display(client.configFile))（已有的配置保留，写之前先备份）。"), button: L("添加")) { [weak self] in
                do {
                    try MCPConfigs.add(name: server.name, server: obj, to: client)
                    self?.app.devEnv.inform(L("已把 \(server.name) 加到 \(client.name)，重新打开 \(client.name) 生效"))
                } catch {
                    self?.app.devEnv.fail(L("添加失败：\(error.localizedDescription)"))
                }
                self?.load(.mcp)
            }
        }
    }

    func open(_ path: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }

    #if DEBUG
    /// 调试截图：换上 count 个示例编辑器和几条示例扩展（不读本机数据），看编辑器多、窗口窄时列表排不排得下
    func loadSample(editorCount count: Int) {
        let names = ["VS Code", "VS Code Insiders", "Cursor", "Windsurf", "VSCodium", "Antigravity", "Trae", "Kiro"]
        let chosen = Array(names.prefix(max(1, min(count, names.count))))
        let editors: [[String: Any]] = chosen.enumerated().map { i, name in
            // 最后一个故意不带命令行工具（显示成“—”）
            var e: [String: Any] = ["id": "sample\(i)", "name": name, "extensionsDir": "/sample/\(i)"]
            if i == 0 || i < chosen.count - 1 { e["cli"] = "/usr/local/bin/sample\(i)" }
            return e
        }
        let catalog: [(String, String, String)] = [
            ("ms-python.python", "Python", "2026.18.0"), ("ms-python.vscode-pylance", "Pylance", "2026.12.1"),
            ("rust-lang.rust-analyzer", "rust-analyzer", "0.3.2711"), ("esbenp.prettier-vscode", "Prettier - Code formatter", "11.0.2"),
            ("dbaeumer.vscode-eslint", "ESLint", "3.0.20"), ("sswg.swift-lang", "Swift", "2.14.1"),
            ("ms-vscode-remote.remote-containers", "Dev Containers", "0.431.0-pre-release"),
            ("tamasfe.even-better-toml", "Even Better TOML", "0.21.2"),
        ]
        var extensions: [[String: Any]] = []
        for (n, item) in catalog.enumerated() {
            for i in chosen.indices where (n + i) % 3 != 2 {
                extensions.append(["identifier": item.0, "editor": "sample\(i)", "version": item.2, "displayName": item.1,
                                   "publisher": String(item.0.split(separator: ".")[0]), "path": "/sample/\(i)/\(item.0)",
                                   "size": 1_200_000 * (n + 1)])
            }
        }
        var scan = EditorExtensionsScan()
        let decoder = JSONDecoder()
        if let data = try? JSONSerialization.data(withJSONObject: editors), let list = try? decoder.decode([EditorInfo].self, from: data) {
            scan.editors = list
        }
        if let data = try? JSONSerialization.data(withJSONObject: extensions), let list = try? decoder.decode([EditorExtension].self, from: data) {
            scan.extensions = list
        }
        self.editors = scan
        tab = .editors
    }
    #endif
}

/// 扩展列表的列怎么排：表头写编辑器的名字，每个编辑器一列，格子里只写版本号（或“安装”）。
/// 名字那一列至少留 `nameMin`；窗口窄、编辑器多、排不下时，把排在后面的编辑器收进最后一列的“其他”菜单。
/// 所有行用同一套列，上下对得齐，任何宽度下都不会横向撑出窗口。
/// 以前名字固定至少 240pt、每个编辑器固定 168pt，装了三个编辑器、窗口在最小宽度时就撑出去了
struct EditorColumns: Equatable {
    /// 各占一列的编辑器
    var inline: [EditorInfo]
    /// 收进“其他”菜单的编辑器
    var overflow: [EditorInfo]
    /// 每个编辑器那一列的宽度
    var cell: CGFloat

    static let nameMin: CGFloat = 180
    static let sizeWidth: CGFloat = 70
    static let spacing: CGFloat = 12
    static let padding: CGFloat = 16
    /// 一列最窄 96pt（放得下常见的版本号和“安装”按钮），最宽 124pt（放得下“VS Code Insiders”这样的表头）；
    /// 多出来的地方都留给名字那一列
    static let cellMin: CGFloat = 96
    static let cellMax: CGFloat = 124
    static let overflowWidth: CGFloat = 44
    /// 窗口最小（1080pt）时列表的宽度：1080 − 侧边栏 234 − 两侧留白 48。量到实际宽度之前先按它排
    static let narrowestList: CGFloat = 798

    /// - Parameter width: 整行（含左右留白）的宽度
    static func fit(_ editors: [EditorInfo], width: CGFloat) -> EditorColumns {
        var count = editors.count
        while count > 0 {
            let hasOverflow = count < editors.count
            // 名字 | 各编辑器 |（更多）| 大小：相邻两项之间一个间距
            let gaps = CGFloat(count + 1 + (hasOverflow ? 1 : 0))
            let room = width - padding * 2 - nameMin - sizeWidth - spacing * gaps - (hasOverflow ? overflowWidth : 0)
            let cell = (room / CGFloat(count)).rounded(.down)
            if cell >= cellMin {
                return EditorColumns(inline: Array(editors.prefix(count)), overflow: Array(editors.dropFirst(count)), cell: min(cell, cellMax))
            }
            count -= 1
        }
        return EditorColumns(inline: [], overflow: editors, cell: 0)
    }
}

struct ExtensionsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.extensions
        VStack(spacing: 0) {
            ModuleHeader(section: .extensions) {
                HStack(spacing: 10) {
                    TextField("筛选", text: $m.search).textFieldStyle(.roundedBorder).frame(width: 180)
                        .pageSearchField()   // ⌘F
                    Button {
                        m.reloadAll()
                    } label: {
                        Label(m.loading.isEmpty ? "刷新" : "读取中…", systemImage: "arrow.clockwise")
                    }
                    .disabled(!m.loading.isEmpty)
                }
            }
            HStack {
                CategoryTabs(options: [
                    (ExtensionsModel.Tab.editors, L("编辑器扩展"), m.editors?.extensions.count),
                    (.brew, "Homebrew", m.brew?.packages.count),
                    (.packages, L("全局包"), m.packages?.count),
                    (.mcp, L("MCP 服务器"), m.mcp?.count),
                ], selection: $m.tab)
                Spacer()
            }
            .padding(.horizontal, 28)
            ScrollView {
                VStack(spacing: 14) {
                    switch m.tab {
                    case .editors: EditorsTab()
                    case .brew: BrewTab()
                    case .packages: PackagesTab()
                    case .mcp: MCPTab()
                    }
                }
                .padding(24)
            }
            // 提示钉在列表上方（和“开发环境”页共用一句）
            .pinnedNotice(model.devEnv.notice, kind: model.devEnv.noticeKind) { model.devEnv.notice = nil }
            .padding(.top, model.devEnv.notice == nil ? 0 : 8)
        }
        .onAppear { m.loadIfNeeded() }
    }
}

private func matches(_ q: String, _ fields: String?...) -> Bool {
    let q = q.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return true }
    return fields.contains { ($0 ?? "").lowercased().contains(q) }
}

private struct LoadingRow: View {
    let text: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(text).font(.uiCallout).foregroundStyle(Theme.ink3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .studioCard()
    }
}

// MARK: - 编辑器扩展

private struct EditorsTab: View {
    @Environment(AppModel.self) private var model
    /// 扩展列表的宽度。量到之前先按最小窗口（1080）时的宽度算，保证第一帧也不会撑出去
    @State private var listWidth: CGFloat = EditorColumns.narrowestList

    var body: some View {
        let m = model.extensions
        if let scan = m.editors {
            if scan.editors.isEmpty {
                Text("没有找到 VS Code、Cursor 等编辑器的扩展目录。").font(.uiCallout).foregroundStyle(Theme.ink3)
            }
            // 编辑器多的时候自动换行（每张卡片至少 200pt 宽），不会挤成一条条细柱子
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12, alignment: .top)], spacing: 12) {
                ForEach(scan.editors) { e in
                    let list = scan.extensions.filter { $0.editor == e.id }
                    let cli = e.cli.map { L("命令行：\(Paths.display($0))") } ?? L("没有找到命令行工具，不能在这里安装 / 卸载")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(e.name).font(.geist(14, .semibold)).lineLimit(1)
                        Text("\(list.count) 个扩展 · \(ByteFormat.string(list.reduce(0) { $0 + ($1.size ?? 0) }))")
                            .font(.geistMono(11.5)).foregroundStyle(Theme.ink2).lineLimit(1)
                        Text(cli).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                            .help(cli)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .studioCard(cornerRadius: 14)
                }
            }
            if !scan.leftovers.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "archivebox").foregroundStyle(Theme.warn)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("旧版本残留 \(scan.leftovers.count) 个 · \(ByteFormat.string(scan.leftovers.reduce(0) { $0 + ($1.size ?? 0) }))").font(.geist(13, .semibold))
                        Text("编辑器升级扩展后没删掉的旧目录，可以放心清理。").font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                    Button("清理") { m.cleanLeftovers() }.buttonStyle(StudioButtonStyle(kind: .primary))
                }
                .padding(14)
                .studioCard(cornerRadius: 14)
            }
            let groups = scan.byIdentifier.filter { _, list in matches(m.search, list[0].displayName, list[0].identifier) }
                .sorted { $0.value[0].displayName.localizedCaseInsensitiveCompare($1.value[0].displayName) == .orderedAscending }
            // 列怎么排按列表的实际宽度算（见 EditorColumns）。行里没有比这个宽度更“硬”的东西
            // （名字那一列可以一直让），所以量到的就是页面给的宽度，不会越量越宽
            let columns = EditorColumns.fit(scan.editors, width: listWidth)
            VStack(spacing: 0) {
                if !groups.isEmpty {
                    ExtensionHeaderRow(columns: columns)
                    Divider().overlay(Theme.line)
                }
                ForEach(groups, id: \.key) { id, list in
                    ExtensionRow(identifier: id, installs: list, columns: columns)
                    Divider().overlay(Theme.line)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .studioCard()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if width > 300 { listWidth = width }
            }
        } else {
            LoadingRow(text: L("正在读取编辑器扩展…"))
        }
    }
}

/// 表头：名字 | 每个编辑器一列 |（其他）| 大小。和下面每一行用同一套列宽
private struct ExtensionHeaderRow: View {
    let columns: EditorColumns

    var body: some View {
        HStack(spacing: EditorColumns.spacing) {
            Text("扩展").frame(maxWidth: .infinity, alignment: .leading)
            ForEach(columns.inline) { e in
                Text(e.name).lineLimit(1).truncationMode(.middle)
                    .frame(width: columns.cell, alignment: .trailing)
                    .help(e.name)
            }
            if !columns.overflow.isEmpty {
                Text("其他").lineLimit(1)
                    .frame(width: EditorColumns.overflowWidth, alignment: .trailing)
                    .help(columns.overflow.map(\.name).joined(separator: L("、")))
            }
            Text("大小").frame(width: EditorColumns.sizeWidth, alignment: .trailing)
        }
        .font(.geist(10.5, .medium))
        .foregroundStyle(Theme.ink3)
        .padding(.horizontal, EditorColumns.padding)
        .frame(height: 30)
    }
}

private struct ExtensionRow: View {
    @Environment(AppModel.self) private var model
    let identifier: String
    let installs: [EditorExtension]
    let columns: EditorColumns

    var body: some View {
        let first = installs[0]
        HStack(spacing: EditorColumns.spacing) {
            // 名字这一列没有最小宽度：列宽是按“名字至少 nameMin”算好的，这里只管占满剩下的地方
            VStack(alignment: .leading, spacing: 2) {
                Text(first.displayName).font(.geist(13, .semibold)).lineLimit(1)
                Text(identifier).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(first.displayName + "\n" + identifier)
            ForEach(columns.inline) { e in
                cell(e).frame(width: columns.cell, alignment: .trailing)
            }
            if !columns.overflow.isEmpty {
                overflowMenu.frame(width: EditorColumns.overflowWidth, alignment: .trailing)
            }
            Text(ByteFormat.string(installs.reduce(0) { $0 + ($1.size ?? 0) })).font(.geistMono(11)).foregroundStyle(Theme.ink3)
                .lineLimit(1)
                .frame(width: EditorColumns.sizeWidth, alignment: .trailing)
        }
        .padding(.horizontal, EditorColumns.padding)
        .frame(minHeight: 44)
    }

    /// 一个编辑器那一格（编辑器的名字在表头）：装了就是版本号的菜单（在访达中显示 / 卸载），
    /// 没装就是“安装”按钮，没有命令行工具装不了的画一条横线。完整的说法在悬停提示和读屏标签里
    @ViewBuilder
    private func cell(_ e: EditorInfo) -> some View {
        let m = model.extensions
        if let inst = installs.first(where: { $0.editor == e.id }) {
            let full = "\(e.name) \(inst.version)"
            Menu {
                installedActions(inst, in: e)
            } label: {
                // 菜单按钮的标题不会自己截短，特别长的版本号（如 0.431.0-pre-release）按格子宽度从中间截
                Text(Self.middleTruncated(inst.version, maxCharacters: Self.versionCharacters(in: columns.cell)))
                    .font(.geistMono(10.5))
            }
            .menuStyle(.borderlessButton).fixedSize()
            .foregroundStyle(Theme.ok)
            .help(full)
            .accessibilityLabel(full)
        } else if e.cli != nil {
            let title = L("装到 \(e.name)")
            Button("安装") { m.installExtension(identifier, into: e) }
                .buttonStyle(StudioButtonStyle(kind: .quiet))
                .help(title)
                .accessibilityLabel(title)
        } else {
            let why = L("没有找到 \(e.name) 的命令行工具，不能在这里安装")
            Text("—").foregroundStyle(Theme.ink4)
                .help(why)
                .accessibilityLabel(why)
        }
    }

    @ViewBuilder
    private func installedActions(_ inst: EditorExtension, in e: EditorInfo) -> some View {
        let m = model.extensions
        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: inst.path)]) }
        if e.cli != nil { Button("从 \(e.name) 卸载", role: .destructive) { m.uninstallExtension(inst) } }
    }

    /// 排不下的编辑器收在这里：按编辑器分段，装了的可以显示 / 卸载，没装的可以装。
    /// 标签写这些编辑器里有几个装了这个扩展（一个都没装就是“…”）
    private var overflowMenu: some View {
        let m = model.extensions
        let installed = columns.overflow.filter { e in installs.contains { $0.editor == e.id } }
        let names = columns.overflow.map(\.name).joined(separator: L("、"))
        let summary = installed.isEmpty ? L("其他编辑器：\(names)")
                                        : L("还装在 \(installed.map(\.name).joined(separator: L("、"))) 里")
        return Menu {
            ForEach(columns.overflow) { e in
                if let inst = installs.first(where: { $0.editor == e.id }) {
                    Section("\(e.name) \(inst.version)") { installedActions(inst, in: e) }
                } else if e.cli != nil {
                    Button("装到 \(e.name)") { m.installExtension(identifier, into: e) }
                }
            }
        } label: {
            if installed.isEmpty {
                Image(systemName: "ellipsis")
            } else {
                Text("+\(installed.count)").font(.geistMono(10.5))
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .foregroundStyle(installed.isEmpty ? Theme.ink3 : Theme.ok)
        .help(summary)
        .accessibilityLabel(summary)
    }

    /// 一格里放得下几个 10.5pt 的等宽字符：Geist Mono 每个字符 0.6 em ≈ 6.3pt，再留出菜单箭头的 22pt
    private static func versionCharacters(in cell: CGFloat) -> Int {
        max(6, Int((cell - 22) / 6.4))
    }

    /// 超过 `maxCharacters` 个字符时保留头尾、中间换成“…”
    private static func middleTruncated(_ s: String, maxCharacters: Int) -> String {
        guard s.count > maxCharacters, maxCharacters >= 3 else { return s }
        let keep = maxCharacters - 1
        return s.prefix((keep + 1) / 2) + "…" + s.suffix(keep / 2)
    }
}

// MARK: - Homebrew

private struct BrewTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.extensions
        if let scan = m.brew {
            if !scan.available {
                Text("没有安装 Homebrew。").font(.uiCallout).foregroundStyle(Theme.ink3)
            } else {
                HStack(spacing: 10) {
                    Text("\(scan.packages.count) 个包，\(scan.outdatedCount) 个可以升级").font(.geist(14, .semibold))
                    Spacer()
                    LeafTabs(options: [(0, L("全部")), (1, L("可升级")), (2, L("自己装的")), (3, L("作为依赖"))], selection: $m.brewFilter)
                    if scan.outdatedCount > 0 {
                        Button("全部升级") { m.brewRun(L("升级全部 Homebrew 包"), Homebrew.upgradeAll, confirm: L("会升级 \(scan.outdatedCount) 个包，可能需要几分钟。")) }
                            .buttonStyle(StudioButtonStyle(kind: .primary))
                    }
                    Menu {
                        Button("清理旧版本和下载缓存（brew cleanup）") {
                            m.brewRun("brew cleanup", Homebrew.cleanup, confirm: L("删除旧版本和下载缓存，不影响已安装的包。"))
                        }
                        Button("移除不再需要的依赖（brew autoremove）") {
                            m.brewRun("brew autoremove", Homebrew.autoremove, confirm: L("卸载当初作为依赖装进来、现在没有包需要的依赖。"), destructive: true)
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).fixedSize()
                        .help("更多操作")
                }
                if let e = scan.error { Text(e).font(.uiCaption).foregroundStyle(Theme.warn) }
                let list = scan.packages.filter { p in
                    let ok = switch m.brewFilter {
                    case 1: p.outdated
                    case 2: p.onRequest && p.dependents.isEmpty
                    case 3: !p.onRequest || !p.dependents.isEmpty
                    default: true
                    }
                    return ok && matches(m.search, p.name, p.desc)
                }
                VStack(spacing: 0) {
                    ForEach(list) { p in
                        BrewRow(package: p)
                        Divider().overlay(Theme.line)
                    }
                }
                .padding(.vertical, 4)
                .studioCard()
            }
        } else {
            LoadingRow(text: L("正在读取 Homebrew…"))
        }
    }
}

private struct BrewRow: View {
    @Environment(AppModel.self) private var model
    let package: BrewPackage

    var body: some View {
        let m = model.extensions
        let p = package
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.name).font(.geist(13, .semibold))
                    if p.isCask { Pill(text: L("应用")) }
                    if !p.onRequest { Pill(text: L("依赖")) }
                    if p.pinned { Pill(text: L("已固定")) }
                }
                if let d = p.desc { Text(d).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1) }
                if !p.dependents.isEmpty {
                    Text("被 \(p.dependents.prefix(4).joined(separator: L("、")))\(p.dependents.count > 4 ? L(" 等 \(p.dependents.count) 个") : "") 依赖")
                        .font(.uiCaption).foregroundStyle(Theme.ink4).lineLimit(1)
                }
            }
            Spacer()
            HStack(spacing: 4) {
                Text(p.version).font(.geistMono(11.5))
                if p.outdated {
                    Image(systemName: "arrow.right").font(.system(size: 9))
                    Text(p.latest ?? L("新版本")).font(.geistMono(11.5, .semibold)).foregroundStyle(Theme.ok)
                }
            }
            Text(p.size.map(ByteFormat.string) ?? "").font(.geistMono(11)).foregroundStyle(Theme.ink3).frame(width: 70, alignment: .trailing)
            if p.outdated {
                Button("升级") { m.brewRun(L("升级 \(p.name)"), Homebrew.upgrade(p)) }.buttonStyle(StudioButtonStyle(kind: .quiet))
            }
            Menu {
                if let h = p.homepage, let url = URL(string: h) { Button("打开主页") { NSWorkspace.shared.open(url) } }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)]) }
                Divider()
                Button("卸载", role: .destructive) {
                    m.brewRun(L("卸载 \(p.name)"), Homebrew.uninstall(p),
                              confirm: p.dependents.isEmpty ? L("会卸载 \(p.name)。") : L("\(p.dependents.joined(separator: L("、"))) 依赖它，Homebrew 会拒绝卸载（除非先卸载它们）。"),
                              destructive: true)
                }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).fixedSize()
                .help("更多操作")
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 46)
    }
}

// MARK: - 全局包

private struct PackagesTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.extensions
        if let list = m.packages {
            if list.isEmpty {
                Text("没有用 npm、pnpm、bun、uv、pipx、cargo、go、dotnet 全局安装的包。").font(.uiCallout).foregroundStyle(Theme.ink3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            let groups = Dictionary(grouping: list.filter { matches(m.search, $0.name, $0.binaries.joined(separator: " ")) }, by: \.manager)
            ForEach(groups.keys.sorted(), id: \.self) { manager in
                VStack(alignment: .leading, spacing: 0) {
                    Text(GlobalPackages.managerTitles[manager] ?? manager).font(.geist(14, .semibold)).padding(.horizontal, 16).padding(.vertical, 10)
                    ForEach(groups[manager] ?? []) { p in
                        Divider().overlay(Theme.line)
                        HStack(spacing: 12) {
                            Text(p.name).font(.geist(13, .semibold)).frame(minWidth: 200, alignment: .leading)
                            Text(p.version ?? "").font(.geistMono(11.5)).foregroundStyle(Theme.ink2)
                            if !p.binaries.isEmpty {
                                Text(p.binaries.joined(separator: " ")).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1)
                            }
                            Spacer()
                            if GlobalPackages.upgradeCommand(p) != nil {
                                Button("升级") { m.upgradePackage(p) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                            }
                            Button { m.uninstallPackage(p) } label: { Image(systemName: "trash") }
                                .buttonStyle(StudioButtonStyle(kind: .quiet)).help("卸载")
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 40)
                    }
                }
                .studioCard()
            }
        } else {
            LoadingRow(text: L("正在读取全局包…"))
        }
    }
}

// MARK: - MCP

private struct MCPTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.extensions
        if let servers = m.mcp {
            let existing = m.mcpClients.filter(\.exists)
            // 装的工具多的时候换行，不把这一行撑出窗口
            FlowLayout(spacing: 8, lineSpacing: 6) {
                Text("配置了 MCP 的工具：").font(.uiCallout).foregroundStyle(Theme.ink3)
                ForEach(existing) { c in
                    Button(c.name) { m.open(c.configFile) }.buttonStyle(StudioButtonStyle(kind: .quiet)).help("打开 \(Paths.display(c.configFile))")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if servers.isEmpty {
                Text("还没有配置任何 MCP 服务器。").font(.uiCallout).foregroundStyle(Theme.ink3).frame(maxWidth: .infinity, alignment: .leading)
            }
            let byName = Dictionary(grouping: servers.filter { matches(m.search, $0.name, $0.summary) }, by: \.name)
            VStack(spacing: 0) {
                ForEach(byName.keys.sorted(), id: \.self) { name in
                    let list = byName[name] ?? []
                    MCPRow(name: name, entries: list, clients: m.mcpClients)
                    Divider().overlay(Theme.line)
                }
            }
            .padding(.vertical, 4)
            .studioCard()
            Text("环境变量和请求头的值不会显示（常常是密钥）；复制到别的工具时会原样带过去。写入前会先备份目标文件。")
                .font(.uiCaption).foregroundStyle(Theme.ink3).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            LoadingRow(text: L("正在读取 MCP 配置…"))
        }
    }
}

private struct MCPRow: View {
    @Environment(AppModel.self) private var model
    let name: String
    let entries: [MCPServerEntry]
    let clients: [MCPClient]

    var body: some View {
        let m = model.extensions
        let first = entries[0]
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(name).font(.geist(13, .semibold))
                    Pill(text: first.transport)
                }
                Text(first.summary).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(2).textSelection(.enabled)
                if !first.envKeys.isEmpty {
                    Text("环境变量：\(first.envKeys.joined(separator: L("、")))").font(.uiCaption).foregroundStyle(Theme.ink4).lineLimit(1)
                }
                FlowLayout(spacing: 6, lineSpacing: 4) {
                    ForEach(entries) { e in
                        let client = clients.first { $0.id == e.client }?.name ?? e.client
                        Pill(text: e.scope == "用户" ? client : "\(client) · \(Paths.name(e.scope))", color: Theme.ok)
                    }
                }
            }
            Spacer()
            let targets = clients.filter { c in !entries.contains { $0.client == c.id && $0.scope == "用户" } }
            if first.rawJSON != nil && !targets.isEmpty {
                Menu {
                    ForEach(targets) { c in
                        Button(c.exists ? c.name : L("\(c.name)（新建配置）")) { m.copy(first, to: c) }
                    }
                } label: { Label("复制到…", systemImage: "plus.square.on.square") }
                    .menuStyle(.borderlessButton).fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
