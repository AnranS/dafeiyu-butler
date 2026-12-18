import AppKit
import PomeloCore
import SwiftUI

// 智能体状态提醒的几处界面：“AI 用量”页最上面的会话列表、菜单栏面板里的一张卡片、设置 › 开发里的开关

extension AgentKind {
    var color: Color { self == .claude ? Theme.peach : Theme.whale }
    var symbol: String { self == .claude ? "sparkle" : "chevron.left.forwardslash.chevron.right" }
}

extension AgentStatus {
    var color: Color {
        switch self {
        case .needsApproval, .needsInput: return Theme.warn
        case .working: return Theme.accent
        case .failed: return Theme.danger
        case .done: return Theme.ok
        case .idle, .ended: return .secondary
        }
    }
}

/// 一行会话：智能体、项目（和它所在的 App）、状态、时间，下面一行预览
struct AgentSessionRow: View {
    @Environment(AppModel.self) private var model
    let session: AgentSession
    /// 菜单栏面板里用的窄版：小一号，预览只有一行
    var compact = false

    var body: some View {
        let m = model.agentSessions
        let s = session
        Button { m.reveal(s) } label: {
            HStack(alignment: .top, spacing: compact ? 8 : 12) {
                SymbolTile(symbol: s.agent.symbol, size: compact ? 22 : 30, color: s.agent.color)
                VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                    HStack(spacing: 6) {
                        Text(verbatim: m.project(s)).font(compact ? .uiCallout.weight(.semibold) : .geist(13.5, .semibold)).lineLimit(1)
                        if !compact, model.terminals.ownsPane(s) != nil {
                            Text("· 大肥鱼管家的终端").font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                        } else if !compact, let app = s.appName {
                            Text(verbatim: "· \(app)").font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Pill(text: s.status.title, color: s.status.color)
                        Text(DateText.relative(s.updated)).font(.uiCaption2).foregroundStyle(Theme.ink3).lineLimit(1).fixedSize()
                    }
                    if let p = s.preview {
                        Text(verbatim: p).font(compact ? .uiCaption : .uiCallout).foregroundStyle(Theme.ink2)
                            .lineLimit(compact ? 1 : 2).frame(maxWidth: .infinity, alignment: .leading)
                    } else if !compact {
                        Text(verbatim: s.agent.title).font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.terminals.ownsPane(s) != nil ? L("在“终端”页里打开") : (s.appName.map { L("切到 \($0)") } ?? L("打开“AI 用量”")))
        .accessibilityElement(children: .combine)
    }
}

/// “AI 用量”页最上面：智能体会话
struct AgentSessionsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.agentSessions
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("智能体会话").font(.geist(15, .semibold))
                Text("Claude Code、Codex 现在在做什么；在等你、做完了会发通知").font(.uiCaption).foregroundStyle(Theme.ink3).lineLimit(1)
                Spacer()
                if m.waitingCount > 0 {
                    Pill(text: L("\(m.waitingCount) 个在等你"), color: Theme.warn)
                }
            }
            VStack(spacing: 0) {
                if m.sessions.isEmpty {
                    Text("没有进行中的会话。新开的 Claude Code / Codex 会话会出现在这里。")
                        .font(.uiCallout).foregroundStyle(Theme.ink3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                }
                ForEach(m.sessions) { s in
                    AgentSessionRow(session: s).padding(.vertical, 8)
                    if s.id != m.sessions.last?.id { Divider().overlay(Theme.line) }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioCard()
        }
        .onAppear { m.loadRepos() }
    }
}

/// 还没打开任何钩子时，“AI 用量”页底部的一张说明卡片（开关和设置 › 开发里是同一组）
struct AgentHooksSetupCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                SymbolTile(symbol: "bell.badge", size: 34, color: Theme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text("智能体状态提醒").font(.geist(14, .semibold))
                    Text("Claude Code、Codex 在等你批准、等你回答，或者做完了一轮时发通知，菜单栏上显示有几个在等你。要在它们的配置里加几条钩子，默认不加。")
                        .font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                }
            }
            AgentHookRows(inForm: false)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard()
    }
}

/// 每个智能体一行：配置文件、状态、开关
struct AgentHookRows: View {
    @Environment(AppModel.self) private var model
    /// 在设置的 Form 里（用系统开关）还是在页面卡片里（用墨水开关）
    var inForm = true

    var body: some View {
        let m = model.agentSessions
        VStack(alignment: .leading, spacing: inForm ? 6 : 10) {
            if !m.hooksLoaded {
                Text("正在读取 Claude Code、Codex 的配置…").font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            ForEach(AgentKind.allCases, id: \.self) { agent in
                if let h = m.hooks[agent], h.present { row(agent, h) }
            }
            if m.hooksLoaded && !m.hooks.values.contains(where: \.present) {
                Text("没有找到 Claude Code（~/.claude）或 Codex（~/.codex）。").font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            if let note = m.installBlocker {
                Label(note, systemImage: "info.circle").font(.uiCaption).foregroundStyle(Theme.warn)
            }
            if let msg = m.notice {
                Text(msg).font(.uiCaption).foregroundStyle(Theme.ink2).textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private func row(_ agent: AgentKind, _ h: AgentSessionsModel.HookState) -> some View {
        let m = model.agentSessions
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: agent.symbol).foregroundStyle(agent.color).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(verbatim: agent.title)
                        if let v = h.version { Text(verbatim: v).font(.geistMono(10.5)).foregroundStyle(Theme.ink3) }
                    }
                    Text(verbatim: Paths.display(h.file)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                stateLabel(h)
                if h.state == .outdated, m.installBlocker == nil {
                    Button("更新") { m.setHook(agent, enabled: true) }
                }
                let toggle = Toggle("", isOn: Binding(get: { h.installed }, set: { m.setHook(agent, enabled: $0) }))
                    .labelsHidden()
                    .disabled(h.state == .unreadable || (h.unsupported && !h.installed) || (m.installBlocker != nil && !h.installed))
                    .accessibilityLabel(Text(L("\(agent.title) 的状态提醒")))
                if inForm { toggle } else { toggle.toggleStyle(InkToggleStyle()) }
            }
            if h.disabledByUser {
                Label(agent == .claude ? L("Claude Code 的设置里关掉了所有钩子（disableAllHooks），提醒不会生效")
                                       : L("Codex 的钩子功能关着：在 ~/.codex/config.toml 的 [features] 里写 hooks = true"),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.uiCaption).foregroundStyle(Theme.warn)
            }
            if h.unsupported {
                // 旧版 Codex 没有钩子：只能手动配 notify（会替换原来的 notify，所以不替用户写）
                VStack(alignment: .leading, spacing: 4) {
                    Text("这个版本的 Codex 还没有钩子功能，升级后再打开；或者在 ~/.codex/config.toml 里手动写下面这行（只能提醒“做完了”，会替换原来的 notify）：")
                        .font(.uiCaption).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        CodeChip(text: m.codexNotifyLine)
                        Button("复制") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(m.codexNotifyLine, forType: .string)
                            m.notice = L("已复制，粘贴到 ~/.codex/config.toml 的最上面（不要放在任何 [段] 下面）")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func stateLabel(_ h: AgentSessionsModel.HookState) -> some View {
        switch h.state {
        case .installed: Pill(text: L("已打开"), color: Theme.ok)
        case .outdated: Pill(text: L("需要更新"), color: Theme.warn)
        case .unreadable: Pill(text: L("读不懂这个文件"), color: Theme.danger)
        case .notInstalled: EmptyView()
        }
    }
}

/// 设置 › 开发 里的一节
struct AgentHooksSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            Text("Claude Code、Codex 在等你批准、等你回答，或者做完了一轮时，大肥鱼管家发通知（带上最后一句回复），菜单栏上显示有几个在等你，“AI 用量”页列出每个会话在做什么。打开后会在它们的配置里加几条钩子：钩子只把会话、事件、目录记到本机的一个文件里，不联网，也不会拦下或拖慢智能体。")
                .font(.uiCallout).foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            AgentHookRows(inForm: true)
        } header: {
            Text("智能体状态提醒")
        } footer: {
            FooterNote(L("关掉时只拿掉大肥鱼管家自己加的那几条（命令末尾带着 # dafeiyu-agent-hook），你自己的钩子、状态栏和其他设置一个字都不动；每次写之前先备份到 ~/Library/Application Support/Dafeiyu/Backups。文件里有注释等不是标准 JSON 的写法时不改，请手动编辑。通知的开关在 设置 › 通用 › 通知。"))
        }
        .onAppear { model.agentSessions.refreshHooks() }
    }
}

/// 菜单栏面板里的一张卡片：最要紧的几个会话
struct AgentSessionsCard: View {
    @Environment(AppModel.self) private var model
    var open: () -> Void

    var body: some View {
        let m = model.agentSessions
        VStack(alignment: .leading, spacing: 8) {
            Button(action: open) {
                HStack {
                    Label("智能体", systemImage: "bell.badge").font(.uiCallout.weight(.semibold))
                    Spacer()
                    if m.waitingCount > 0 {
                        Text(L("\(m.waitingCount) 个在等你")).font(.uiCaption.weight(.semibold)).foregroundStyle(Theme.warn)
                    } else {
                        Text(L("\(m.sessions.count) 个会话")).font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开“AI 用量”")
            ForEach(m.sessions.prefix(4)) { AgentSessionRow(session: $0, compact: true) }
            if m.sessions.count > 4 {
                Text(L("还有 \(m.sessions.count - 4) 个")).font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioCard(cornerRadius: 12)
    }
}
