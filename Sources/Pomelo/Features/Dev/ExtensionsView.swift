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
                    self?.app.devEnv.notice = L("已把 \(server.name) 加到 \(client.name)，重新打开 \(client.name) 生效")
                } catch {
                    self?.app.devEnv.notice = L("添加失败：\(error.localizedDescription)")
                }
                self?.load(.mcp)
            }
        case .mcpServers, .vscodeServers:
            tasks.ask(L("加到 \(client.name)"), message: L("会写进 \(Paths.display(client.configFile))（已有的配置保留，写之前先备份）。"), button: L("添加")) { [weak self] in
                do {
                    try MCPConfigs.add(name: server.name, server: obj, to: client)
                    self?.app.devEnv.notice = L("已把 \(server.name) 加到 \(client.name)，重新打开 \(client.name) 生效")
                } catch {
                    self?.app.devEnv.notice = L("添加失败：\(error.localizedDescription)")
                }
                self?.load(.mcp)
            }
        }
    }

    func open(_ path: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
}

struct ExtensionsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.extensions
        VStack(spacing: 0) {
            ModuleHeader(section: .extensions) {
                HStack(spacing: 10) {
                    TextField("筛选", text: $m.search).textFieldStyle(.roundedBorder).frame(width: 180)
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
            if let notice = model.devEnv.notice {
                NoticeBanner(text: notice) { model.devEnv.notice = nil }.padding(.horizontal, 24).padding(.top, 8)
            }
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

    var body: some View {
        let m = model.extensions
        if let scan = m.editors {
            if scan.editors.isEmpty {
                Text("没有找到 VS Code、Cursor 等编辑器的扩展目录。").font(.uiCallout).foregroundStyle(Theme.ink3)
            }
            HStack(spacing: 12) {
                ForEach(scan.editors) { e in
                    let list = scan.extensions.filter { $0.editor == e.id }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(e.name).font(.geist(14, .semibold))
                        Text("\(list.count) 个扩展 · \(ByteFormat.string(list.reduce(0) { $0 + ($1.size ?? 0) }))")
                            .font(.geistMono(11.5)).foregroundStyle(Theme.ink2)
                        Text(e.cli.map { "命令行：\(Paths.display($0))" } ?? "没有找到命令行工具，不能在这里安装 / 卸载")
                            .font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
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
            VStack(spacing: 0) {
                ForEach(groups, id: \.key) { id, list in
                    ExtensionRow(identifier: id, installs: list, editors: scan.editors)
                    Divider().overlay(Theme.line)
                }
            }
            .padding(.vertical, 4)
            .studioCard()
        } else {
            LoadingRow(text: L("正在读取编辑器扩展…"))
        }
    }
}

private struct ExtensionRow: View {
    @Environment(AppModel.self) private var model
    let identifier: String
    let installs: [EditorExtension]
    let editors: [EditorInfo]

    var body: some View {
        let m = model.extensions
        let first = installs[0]
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(first.displayName).font(.geist(13, .semibold)).lineLimit(1)
                Text(identifier).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1)
            }
            .frame(minWidth: 240, alignment: .leading)
            Spacer()
            ForEach(editors) { e in
                Group {
                if let inst = installs.first(where: { $0.editor == e.id }) {
                    Menu {
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: inst.path)]) }
                        if e.cli != nil { Button("从 \(e.name) 卸载", role: .destructive) { m.uninstallExtension(inst) } }
                    } label: {
                        Text("\(e.name) \(inst.version)").font(.geistMono(10.5))
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .foregroundStyle(Theme.ok)
                } else if e.cli != nil {
                    Button("装到 \(e.name)") { m.installExtension(identifier, into: e) }
                        .buttonStyle(StudioButtonStyle(kind: .quiet))
                } else {
                    Text("—").foregroundStyle(Theme.ink4)
                }
                }
                .frame(width: 168, alignment: .trailing)
            }
            Text(ByteFormat.string(installs.reduce(0) { $0 + ($1.size ?? 0) })).font(.geistMono(11)).foregroundStyle(Theme.ink3)
                .frame(width: 70, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 44)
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
            HStack(spacing: 8) {
                Text("配置了 MCP 的工具：").font(.uiCallout).foregroundStyle(Theme.ink3)
                ForEach(existing) { c in
                    Button(c.name) { m.open(c.configFile) }.buttonStyle(StudioButtonStyle(kind: .quiet)).help("打开 \(Paths.display(c.configFile))")
                }
                Spacer()
            }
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
                HStack(spacing: 6) {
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
