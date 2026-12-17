import PomeloCore
import SwiftUI

/// “开机自启”页：开机 / 登录时会自己跑起来的东西，分四组列出来
struct StartupView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.startup
        VStack(spacing: 0) {
            ModuleHeader(section: .startup) {
                HStack(spacing: 10) {
                    if m.loading { ProgressView().controlSize(.small) }
                    TextField("筛选", text: $m.search).textFieldStyle(.roundedBorder).frame(width: 170)
                        .pageSearchField()   // ⌘F
                    Button { m.openSystemSettings() } label: { Label(L("系统设置"), systemImage: "gearshape") }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                        .help(L("打开系统设置 › 通用 › 登录项与扩展：应用自己登记的后台项目、要管理员权限的那些在那里关"))
                    Button { m.reload() } label: { Label(L("刷新"), systemImage: "arrow.clockwise") }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                        .disabled(m.loading)
                }
                .fixedSize()
            }
            if m.loaded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        summary(m)
                        if let message = m.message {
                            Label(message, systemImage: "exclamationmark.triangle.fill").font(.uiCaption).foregroundStyle(Theme.warn)
                                .textSelection(.enabled)
                        }
                        LoginItemsCard()
                        ForEach([StartupItem.Kind.userAgent, .globalAgent, .globalDaemon], id: \.self) { kind in
                            let items = m.items(kind)
                            if !items.isEmpty { StartupGroupCard(kind: kind, items: items) }
                        }
                        FooterNote(L("停用一个后台项目，是让系统记下“不许加载它”（launchctl disable），重启后仍然有效，再点一下就恢复；文件不会被删。所有用户的后台项目和系统服务要管理员权限才能改，这里只列出来，到系统设置里关。安全软件、VPN、输入法、同步盘的项目不提供停用。新版应用通过系统登记的后台项目不在这些文件夹里，也在系统设置里。"))
                    }
                    .padding(24)
                }
            } else {
                ScanningView(title: L("正在读取开机自启项…"), detail: L("LaunchAgents、LaunchDaemons、launchctl"))
            }
        }
        .whileOnScreen { m.setVisible($0) }
    }

    private func summary(_ m: StartupModel) -> some View {
        @Bindable var m = m
        return HStack(spacing: 14) {
            stat("\(m.automaticCount)", L("会自己运行"), Theme.accent)
            stat("\(m.total)", L("登记在册"), Theme.ink2)
            stat("\(m.disabledCount)", L("已停用"), m.disabledCount > 0 ? Theme.warn : Theme.ink2)
            Spacer(minLength: 0)
            Toggle(L("只看会自己运行的"), isOn: $m.automaticOnly).toggleStyle(.switch).controlSize(.small)
                .help(L("“需要时才运行”的项目只是登记在那儿，平时不占资源"))
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .studioCard()
    }

    private func stat(_ value: String, _ title: String, _ color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(value).font(.geist(22, .semibold)).foregroundStyle(color).monospacedDigit()
            Text(title).font(.uiCaption).foregroundStyle(Theme.ink3)
        }
        .padding(.trailing, 10)
    }
}

// MARK: - 登录项

private struct LoginItemsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.startup
        let items = m.items(.loginItem)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SymbolTile(symbol: "person.crop.circle.badge.checkmark", size: 30, color: Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(StartupItem.Kind.loginItem.title).font(.geist(15, .semibold))
                    Text("登录后系统自动打开这些应用").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
                Spacer(minLength: 0)
                if m.loginState == .loading { ProgressView().controlSize(.small) }
                if m.loginState == .loaded {
                    Button { m.addLoginItem() } label: { Label(L("添加应用"), systemImage: "plus") }
                        .buttonStyle(StudioButtonStyle(kind: .secondary))
                }
            }
            switch m.loginState {
            case .notAsked:
                prompt(L("登录项要通过“系统事件”读取。点“读取”时系统会问一次：是否允许大肥鱼管家控制“系统事件”。"), button: L("读取登录项"))
            case .denied(let detail):
                prompt(L("没有读到登录项：需要在“系统设置 › 隐私与安全性 › 自动化”里允许大肥鱼管家控制“系统事件”。") + (detail.isEmpty ? "" : "\n" + detail),
                       button: L("再试一次"))
            case .loading where items.isEmpty:
                Text("正在读取…").font(.uiCaption).foregroundStyle(Theme.ink3).padding(.vertical, 6)
            case .loading, .loaded:
                if items.isEmpty {
                    Text(m.loginItems.isEmpty ? L("没有登录时打开的应用") : L("没有符合筛选条件的"))
                        .font(.uiCaption).foregroundStyle(Theme.ink3).padding(.vertical, 6)
                } else {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            StartupRow(item: item)
                            if item.id != items.last?.id { Divider().opacity(0.5) }
                        }
                    }
                }
            }
        }
        .padding(18)
        .studioCard()
    }

    private func prompt(_ text: String, button: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(text).font(.uiCaption).foregroundStyle(Theme.ink3)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
            Button(button) { model.startup.loadLoginItems() }.buttonStyle(StudioButtonStyle(kind: .primary))
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 后台项目

private struct StartupGroupCard: View {
    let kind: StartupItem.Kind
    let items: [StartupItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SymbolTile(symbol: symbol, size: 30, color: color)
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.title).font(.geist(15, .semibold))
                    if let location = kind.location {
                        Text(verbatim: location).font(.geistMono(11)).foregroundStyle(Theme.ink3)
                    }
                }
                Spacer(minLength: 0)
                Pill(text: "\(items.count)")
                if !kind.isEditable {
                    Label(L("要管理员权限，只能看"), systemImage: "lock.fill").font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
            VStack(spacing: 0) {
                ForEach(items) { item in
                    StartupRow(item: item)
                    if item.id != items.last?.id { Divider().opacity(0.5) }
                }
            }
        }
        .padding(18)
        .studioCard()
    }

    private var symbol: String {
        switch kind {
        case .loginItem: return "person.crop.circle.badge.checkmark"
        case .userAgent: return "gearshape.2"
        case .globalAgent: return "person.2"
        case .globalDaemon: return "server.rack"
        }
    }

    private var color: Color {
        switch kind {
        case .loginItem: return Theme.accent
        case .userAgent: return Theme.cyan
        case .globalAgent: return Theme.purple
        case .globalDaemon: return Theme.amber
        }
    }
}

private struct StartupRow: View {
    @Environment(AppModel.self) private var model
    let item: StartupItem
    @State private var hover = false

    var body: some View {
        let m = model.startup
        let working = m.busy.contains(item.id)
        HStack(spacing: 12) {
            if let app = item.appPath, FileManager.default.fileExists(atPath: app) {
                FileIcon(path: app, size: 26)
            } else {
                SymbolTile(symbol: item.kind == .loginItem ? "app" : "terminal", size: 26)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: item.name).font(.uiCallout.weight(.medium)).foregroundStyle(item.enabled ? Theme.ink : Theme.ink3)
                        .lineLimit(1).truncationMode(.middle)
                    Pill(text: item.trigger, color: item.startsAutomatically && item.enabled ? Theme.accent : .secondary)
                    if item.running == true { Pill(text: L("运行中"), color: Theme.ok) }
                    if !item.enabled { Pill(text: L("已停用"), color: Theme.warn) }
                    if item.isProtected { Pill(text: L("受保护")) .help(L("安全软件、VPN、输入法、同步盘的项目不提供停用")) }
                }
                HStack(spacing: 6) {
                    Text(verbatim: item.kind == .loginItem ? item.path : item.label)
                        .font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                        .layoutPriority(1)
                    if item.kind != .loginItem, let program = item.program { CodeChip(text: program, size: 10.5) }
                }
                .help(detail)
            }
            Spacer(minLength: 8)
            if working { ProgressView().controlSize(.small) }
            switch item.kind {
            case .userAgent:
                Toggle("", isOn: Binding(get: { item.enabled }, set: { m.setEnabled(item, $0) }))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .disabled(working || (item.isProtected && item.enabled))
                    .help(item.enabled ? L("停用：以后开机 / 登录时不再加载（文件不动）") : L("启用"))
                    .accessibilityLabel(Text(verbatim: item.name))
            case .loginItem:
                Button(L("移除")) { m.removeLoginItem(item) }.buttonStyle(StudioButtonStyle(kind: .quiet)).disabled(working)
            case .globalAgent, .globalDaemon:
                Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                    .help(L("要管理员权限才能改，请到系统设置 › 通用 › 登录项与扩展里关"))
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 8)
        // 悬停整行轻轻亮一下：看得清这一行的开关对的是哪一项
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hover ? Theme.overlay(0.05) : .clear))
        .padding(.horizontal, -8)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.12), value: hover)
        .contextMenu {
            if !item.path.isEmpty { Button(L("在访达中显示")) { m.reveal(item) } }
            Button(item.kind == .loginItem ? L("复制路径") : L("复制标签")) { m.copyLabel(item) }
        }
    }

    private var detail: String {
        if item.kind == .loginItem { return item.path }
        return [item.label, item.program].compactMap { $0 }.joined(separator: "  ·  ")
    }
}
