import AppKit
import PomeloCore
import SwiftUI

/// “开发环境”页
struct EnvironmentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.devEnv
        VStack(spacing: 0) {
            ModuleHeader(section: .environment) {
                HStack(spacing: 10) {
                    if let t = m.lastScan {
                        Text("检测于 \(DateText.relative(t))").font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                    LeafTabs(options: DevMirror.allCases.map { ($0, $0.title) },
                             selection: Binding(get: { m.mirror }, set: { m.mirror = $0 }))
                        .help("下载 Node、Go、Python、Rust 时用的源")
                    Button {
                        m.scan()
                    } label: {
                        Label(m.phase == .scanning ? "检测中…" : "重新检测", systemImage: "arrow.clockwise")
                    }
                    .disabled(m.phase == .scanning)
                }
            }
            if m.toolchains.isEmpty {
                ScanningView(title: L("正在检测开发环境…"), detail: L("读取终端的环境变量、各语言的版本和安装位置"))
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        if !m.hasDevRoot { OnboardingCard() }
                        SummaryCard()
                        DoctorCard()
                        ForEach(m.toolchains.filter(\.isInstalled)) { t in
                            ToolchainCard(toolchain: t)
                        }
                        let missing = m.toolchains.filter { !$0.isInstalled }
                        if !missing.isEmpty { MissingToolsCard(kinds: missing.map(\.kind)) }
                        CodingAgentsCard()
                        RecentTasksCard()
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
                // 提示钉在滚动区域上方（NoticeBanner 在 Components/Notices.swift）：滚到下面删版本失败时也看得到
                .pinnedNotice(m.notice, kind: m.noticeKind, spacing: 14) { m.notice = nil }
            }
        }
        .onAppear {
            m.scanIfNeeded()
            for k in [ToolKind.node, .go, .python] where m.releasesNeeded(k) { m.loadReleases(k) }
        }
    }
}

extension EnvironmentModel {
    func releasesNeeded(_ kind: ToolKind) -> Bool {
        switch kind {
        case .node: return nodeReleases == nil
        case .go: return goReleases == nil
        // 取过但是空的（那次没取到）也再取一次
        case .python: return (pythonVersions ?? []).isEmpty && env?.which("uv") != nil
        default: return false
        }
    }
}

private extension ToolKind {
    var color: Color {
        switch self {
        case .node: return Theme.green
        case .python: return Theme.blue
        case .rust: return Theme.orange
        case .go: return Theme.cyan
        case .java: return Theme.pink
        case .dotnet: return Theme.purple
        case .ruby: return Theme.danger
        case .deno: return Theme.teal
        case .bun: return Theme.amber
        case .swift: return Theme.orange
        case .android: return Theme.lime
        }
    }
}

private struct OnboardingCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            SymbolTile(symbol: "shippingbox", size: 40, color: Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text("建立开发环境目录").font(.geist(14, .semibold))
                Text("大肥鱼管家装的 Node.js、Go 等放在 \(Paths.display(DevPaths.defaultRoot))，默认版本写进其中的 env.sh，并在 shell 配置文件里 source 它。不需要管理员权限，随时可以删掉。")
                    .font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("建立") { model.devEnv.initializeDevRoot() }.buttonStyle(StudioButtonStyle(kind: .primary))
        }
        .padding(16)
        .studioCard()
    }
}

// MARK: - 概况与托管配置

private struct SummaryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.devEnv
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 24) {
                stat(L("终端"), m.env.map { L("\(Paths.name($0.shell)) · 启动 \(Int($0.startupTime * 1000)) ms") } ?? "—")
                stat(L("开发环境目录"), Paths.display(m.devRoot))
                stat("PATH", L("\(m.env?.path.count ?? 0) 个目录"))
                Spacer()
                if m.envFileExists {
                    Button("编辑 env.sh") { m.openEnvFile() }.buttonStyle(StudioButtonStyle(kind: .quiet))
                    Button { m.reveal(m.devRoot) } label: { Image(systemName: "folder") }
                        .buttonStyle(StudioButtonStyle(kind: .quiet)).help("在访达中显示")
                }
            }
            Divider().overlay(Theme.line)
            HStack(spacing: 18) {
                Eyebrow(text: L("大肥鱼管家托管"))
                toggle(L("PATH 去重"), m.managed.dedupePath) { v in m.changeManaged(v ? L("PATH 自动去重") : L("关闭 PATH 自动去重"), { $0.dedupePath = v }) }
                toggle(L("Homebrew 优先于系统命令"), m.managed.homebrewBeforeSystem) { v in
                    m.changeManaged(v ? L("把 Homebrew 挪到系统目录前面") : L("不再调整 Homebrew 顺序"), { $0.homebrewBeforeSystem = v })
                }
                Spacer()
            }
            let chips = managedChips(m.managed)
            if !chips.isEmpty {
                HStack(spacing: 8) {
                    ForEach(chips, id: \.self) { Pill(text: $0, color: Theme.accent) }
                }
            }
        }
        .padding(16)
        .studioCard()
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Eyebrow(text: title)
            Text(value).font(.geistMono(12)).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle)
        }
    }

    private func toggle(_ title: String, _ on: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: set))
            .toggleStyle(InkToggleStyle())
            .font(.uiCallout)
            .fixedSize()
    }

    private func managedChips(_ c: ManagedEnvConfig) -> [String] {
        var out: [String] = []
        if let n = c.node { out.append("Node \(n)") }
        if let g = c.go { out.append("Go \(g)") }
        if let j = c.javaHome { out.append("JAVA_HOME \(Paths.name(Paths.parent(Paths.parent(j))))") }
        if c.androidHome != nil { out.append("ANDROID_HOME") }
        return out
    }
}

// MARK: - 体检

private struct DoctorCard: View {
    @Environment(AppModel.self) private var model
    @State private var showOK = false

    var body: some View {
        let m = model.devEnv
        let issues = m.findings.filter { $0.severity != .ok }
        let ok = m.findings.filter { $0.severity == .ok }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("体检").font(.geist(15, .semibold))
                if !issues.isEmpty {
                    Pill(text: L("\(m.problems.count) 个需要处理"), color: m.problems.isEmpty ? Theme.ok : Theme.warn)
                }
                Spacer()
                Button(showOK ? "收起正常项" : "\(ok.count) 项正常") { withAnimation(Motion.ease) { showOK.toggle() } }
                    .buttonStyle(StudioButtonStyle(kind: .quiet))
            }
            if issues.isEmpty {
                Label("没有发现问题", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.ok).font(.uiCallout)
            }
            ForEach(issues) { FindingRow(finding: $0) }
            if showOK {
                ForEach(ok) { FindingRow(finding: $0) }
            }
        }
        .padding(16)
        .studioCard()
    }
}

private struct FindingRow: View {
    @Environment(AppModel.self) private var model
    let finding: DoctorFinding
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon.font(.system(size: 15)).frame(width: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(finding.title).font(.geist(13, .semibold))
                Text(finding.detail).font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !finding.items.isEmpty {
                    let shown = expanded ? finding.items : Array(finding.items.prefix(4))
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(shown, id: \.self) { Text($0).font(.geistMono(11)).foregroundStyle(Theme.ink2).lineLimit(2) }
                    }
                    .textSelection(.enabled)
                    .padding(.top, 2)
                    if finding.items.count > 4 {
                        Button(expanded ? "收起" : "还有 \(finding.items.count - 4) 项") { expanded.toggle() }
                            .buttonStyle(.plain).font(.uiCaption).foregroundStyle(Theme.accent)
                    }
                }
            }
            Spacer(minLength: 12)
            if let fix = finding.fix {
                Button(fixTitle(fix)) { model.devEnv.fix(finding) }
                    .buttonStyle(StudioButtonStyle(kind: finding.severity >= .warning ? .primary : .secondary))
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var icon: some View {
        switch finding.severity {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
        case .info: Image(systemName: "info.circle.fill").foregroundStyle(Theme.sky)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
        case .problem: Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.danger)
        }
    }

    private func fixTitle(_ fix: DoctorFinding.Fix) -> String {
        switch fix {
        case .managed: return L("修复")
        case .command(let title, _, _): return title
        case .trash(let title, _): return title
        }
    }
}

// MARK: - 工具链

private struct ToolchainCard: View {
    @Environment(AppModel.self) private var model
    let toolchain: Toolchain

    var body: some View {
        let m = model.devEnv
        let t = toolchain
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                SymbolTile(symbol: t.kind.symbol, size: 36, color: t.kind.color)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(t.kind.title).font(.geist(15, .semibold))
                        if let v = t.activeVersion { Text(v).font(.geistMono(13, .medium)).foregroundStyle(t.kind.color) }
                        if t.totalSize > 0 { Text(ByteFormat.string(t.totalSize)).font(.geistMono(11)).foregroundStyle(Theme.ink3) }
                    }
                    if let p = t.activePath {
                        HStack(spacing: 6) {
                            Text("终端里用的").font(.uiCaption).foregroundStyle(Theme.ink3)
                            CodeChip(text: Paths.display(p))
                        }
                    }
                    if let manager = t.manager { Text(manager).font(.uiCaption).foregroundStyle(Theme.ink3) }
                }
                Spacer()
                InstallMenu(kind: t.kind)
            }
            if !t.details.isEmpty {
                FlowChips(items: t.details.map { "\($0.title) \($0.value)" })
            }
            VStack(spacing: 0) {
                ForEach(t.installs) { install in
                    InstallRow(kind: t.kind, install: install, isDefault: m.isDefault(t.kind, install))
                    if install.id != t.installs.last?.id { Divider().overlay(Theme.line) }
                }
            }
            .background(Theme.overlay(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(16)
        .studioCard()
    }
}

/// 一行一个“标题 值”小标签，自动换行
private struct FlowChips: View {
    let items: [String]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(items, id: \.self) { item in
                Text(item).font(.geistMono(10.5)).foregroundStyle(Theme.ink2)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(Theme.overlay(0.06)))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct InstallRow: View {
    @Environment(AppModel.self) private var model
    let kind: ToolKind
    let install: ToolInstall
    let isDefault: Bool
    @State private var hover = false

    var body: some View {
        let m = model.devEnv
        HStack(spacing: 10) {
            Circle().fill(install.isActive ? kind.color : Theme.rail).frame(width: 7, height: 7)
            Text(install.version).font(.geistMono(12, install.isActive ? .semibold : .regular))
                .snapsFontWeight(on: install.isActive)
                .frame(minWidth: 90, alignment: .leading)
            Pill(text: install.source.title)
            if let note = install.note { Text(note).font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1) }
            if install.isActive { Pill(text: L("当前"), color: Theme.ok) }
            if isDefault { Pill(text: L("默认"), color: Theme.accent) }
            Spacer(minLength: 8)
            Text(Paths.display(install.path)).font(.geistMono(10.5)).foregroundStyle(Theme.ink4)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 300, alignment: .trailing)
            Text(install.size.map(ByteFormat.string) ?? "").font(.geistMono(11)).foregroundStyle(Theme.ink3)
                .frame(width: 70, alignment: .trailing)
            HStack(spacing: 4) {
                // Python / Rust 的“默认”就是终端里当前用的那个
                if m.canSetDefault(kind, install) && !isDefault && !(install.isActive && (kind == .python || kind == .rust)) {
                    Button("设为默认") { m.setDefault(kind, install) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                }
                if install.removable && !install.isActive {
                    Button { m.uninstall(kind, install) } label: { Image(systemName: "trash") }
                        .buttonStyle(StudioButtonStyle(kind: .quiet)).help("卸载这个版本")
                }
                Button { m.reveal(install.path) } label: { Image(systemName: "folder") }
                    .buttonStyle(StudioButtonStyle(kind: .quiet)).help("在访达中显示")
            }
            .opacity(hover ? 1 : 0.55)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

/// “安装新版本”菜单
private struct InstallMenu: View {
    @Environment(AppModel.self) private var model
    let kind: ToolKind

    var body: some View {
        let m = model.devEnv
        switch kind {
        case .node:
            Menu {
                if let list = m.nodeReleases {
                    ForEach(list) { r in
                        Menu("\(r.version)\(r.lts.map { "  LTS · \($0)" } ?? L("  当前版"))") {
                            Button("安装") { m.installNode(r, makeDefault: false) }
                            Button("安装并设为默认") { m.installNode(r, makeDefault: true) }
                        }
                    }
                } else {
                    Text(m.loadingReleases.contains(.node) ? L("正在获取版本列表…") : (m.releaseError ?? L("正在获取版本列表…")))
                    Button("重试") { m.loadReleases(.node) }
                }
            } label: { Label("安装新版本", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
        case .go:
            Menu {
                if let list = m.goReleases {
                    ForEach(list) { r in
                        Menu(r.number) {
                            Button("安装") { m.installGo(r, makeDefault: false) }
                            Button("安装并设为默认") { m.installGo(r, makeDefault: true) }
                        }
                    }
                } else {
                    Text(m.loadingReleases.contains(.go) ? L("正在获取版本列表…") : (m.releaseError ?? L("正在获取版本列表…")))
                    Button("重试") { m.loadReleases(.go) }
                }
            } label: { Label("安装新版本", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
        case .python:
            Menu {
                if let list = m.pythonVersions, !list.isEmpty {
                    ForEach(list, id: \.self) { v in
                        Menu(v) {
                            Button("安装") { m.installPython(v, makeDefault: false) }
                            Button("安装并设为默认") { m.installPython(v, makeDefault: true) }
                        }
                    }
                } else if let env = m.env, env.which("uv") == nil {
                    Text("需要先安装 uv（brew install uv）")
                } else if m.env == nil || m.loadingReleases.contains(.python) {
                    // 环境还在检测，或者正在问 uv
                    Text("正在获取版本列表…")
                } else {
                    // 以前这里只有“正在获取版本列表…”一句：没取到时菜单就一直停在那儿，也没有重试
                    Text("没有取到可以安装的版本")
                    Button("重试") { m.loadReleases(.python) }
                }
            } label: { Label("安装新版本", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
        case .rust:
            Menu {
                Button("stable") { m.installRust("stable") }
                Button("beta") { m.installRust("beta") }
                Button("nightly") { m.installRust("nightly") }
                Divider()
                Button("更新全部工具链（rustup update）") { m.updateRust() }
            } label: { Label("安装 / 更新", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
        case .java:
            Menu {
                ForEach(["openjdk", "openjdk@21", "openjdk@17", "openjdk@11"], id: \.self) { f in
                    Button("用 Homebrew 安装 \(f)") { m.installBrew(f) }
                }
            } label: { Label("安装 JDK", systemImage: "plus") }
                .menuStyle(.borderlessButton).fixedSize()
        default:
            EmptyView()
        }
    }
}

private struct MissingToolsCard: View {
    @Environment(AppModel.self) private var model
    let kinds: [ToolKind]

    var body: some View {
        let m = model.devEnv
        VStack(alignment: .leading, spacing: 10) {
            Text("没有安装").font(.geist(14, .semibold))
            HStack(spacing: 10) {
                ForEach(kinds) { k in
                    HStack(spacing: 6) {
                        Image(systemName: k.symbol).foregroundStyle(k.color)
                        Text(k.title).font(.uiCallout)
                        switch k {
                        case .node, .go, .java: InstallMenu(kind: k)
                        case .rust:
                            Button("安装") { m.installBrew("rustup") }.buttonStyle(StudioButtonStyle(kind: .quiet))
                        case .python:
                            Button("安装 uv") { m.installBrew("uv") }.buttonStyle(StudioButtonStyle(kind: .quiet))
                        case .deno, .bun, .ruby:
                            Button("brew install") { m.installBrew(k == .bun ? "oven-sh/bun/bun" : k.command) }
                                .buttonStyle(StudioButtonStyle(kind: .quiet))
                        default: EmptyView()
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Theme.overlay(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .studioCard()
    }
}

/// 编程智能体：终端里的 claude、codex……装没装、什么版本、登录了没有
struct CodingAgentsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.devEnv
        let installed = m.codingAgents.filter(\.isInstalled)
        let missing = m.codingAgents.filter { !$0.isInstalled }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("编程智能体").font(.geist(15, .semibold))
                Text("终端里能用的 AI 编程命令行：版本、登录状态").font(.uiCaption).foregroundStyle(Theme.ink3)
                Spacer()
                if m.agentsScanning {
                    ProgressView().controlSize(.small)
                } else if let env = m.env {
                    Button { m.scanCodingAgents(env: env, refreshAuth: true) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(StudioButtonStyle(kind: .quiet)).help("重新检查版本和登录状态")
                }
            }
            if m.codingAgents.isEmpty {
                Text(m.agentsScanning ? L("正在检查…") : L("还没有检查")).font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            if !installed.isEmpty {
                VStack(spacing: 0) {
                    ForEach(installed) { a in
                        CodingAgentRow(agent: a)
                        if a.id != installed.last?.id { Divider().overlay(Theme.line) }
                    }
                }
                .background(Theme.overlay(0.03), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if !missing.isEmpty {
                Eyebrow(text: L("没有安装"))
                ForEach(missing) { a in
                    HStack(spacing: 10) {
                        Text(verbatim: a.name).font(.uiCallout).frame(minWidth: 96, alignment: .leading)
                        if let cmd = a.installCommand {
                            CodeChip(text: cmd, prompt: true)
                            Button("复制") { copy(cmd) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                        } else if let note = a.installNote {
                            Text(note).font(.uiCaption).foregroundStyle(Theme.ink3)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            Text("只运行 --version 和工具自己的登录状态命令（claude auth status、codex login status、cursor-agent status），不读登录凭据，也不会开会话。")
                .font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .studioCard()
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        model.devEnv.inform(L("已复制安装命令，粘贴到终端里运行"))
    }
}

private struct CodingAgentRow: View {
    let agent: CodingAgentCLI

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(Theme.ok).frame(width: 7, height: 7)
            Text(verbatim: agent.name).font(.uiCallout.weight(.medium)).frame(minWidth: 96, alignment: .leading)
            Text(verbatim: agent.version ?? "?").font(.geistMono(12)).foregroundStyle(Theme.ink2).frame(minWidth: 90, alignment: .leading)
            authPill
            Spacer(minLength: 8)
            Text(verbatim: Paths.display(agent.path ?? "")).font(.geistMono(10.5)).foregroundStyle(Theme.ink4)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: 320, alignment: .trailing)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
    }

    @ViewBuilder private var authPill: some View {
        switch agent.auth {
        case .signedIn: Pill(text: L("已登录") + (agent.authDetail.map { " · \($0)" } ?? ""), color: Theme.ok)
        case .signedOut: Pill(text: L("未登录"), color: Theme.warn)
        case .unknown: Pill(text: L("登录状态未知"))
        case .unsupported: EmptyView()
        }
    }
}

private struct RecentTasksCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let center = model.tasks
        if !center.history.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("最近的操作").font(.geist(14, .semibold))
                ForEach(center.history.prefix(8)) { t in
                    Button {
                        center.show(t)
                    } label: {
                        HStack(spacing: 8) {
                            TaskStateIcon(state: t.state, spinner: .mini).frame(width: 16)
                            Text(t.title).font(.uiCallout)
                            Spacer()
                            Text(t.isQueued ? L("排队中") : DateText.relative(t.started)).font(.uiCaption).foregroundStyle(Theme.ink3)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("点开看这个任务的输出")
                }
            }
            .padding(16)
            .studioCard()
        }
    }
}
