import AppKit
import Observation
import PomeloCore
import SwiftUI

/// “服务与端口”：正在监听的端口、容器、Homebrew 服务、后台任务
@MainActor
@Observable
final class ServicesModel {
    private(set) var ports: [ListeningPort] = []
    private(set) var containers: ContainersScan?
    private(set) var brewServices: [BrewService]?
    private(set) var agents: [LaunchAgent] = []
    private(set) var loaded = false
    private(set) var refreshing = false
    var showSystemPorts = false
    /// 操作后的一句说明（“已复制…”“没能结束：…”），钉在列表上方
    var notice: String?
    /// 这句说的是“没成”时记下原话，页面用警示的样子显示
    @ObservationIgnored private var failedNotice: String?
    var noticeKind: NoticeKind { notice != nil && notice == failedNotice ? .failure : .info }

    private func inform(_ text: String) {
        failedNotice = nil
        notice = text
    }

    private func fail(_ text: String) {
        failedNotice = text
        notice = text
    }

    @ObservationIgnored unowned let app: AppModel
    @ObservationIgnored private var timer: Timer?
    var tasks: DevTaskCenter { app.tasks }
    private var env: LoginEnvironment { app.devEnv.env ?? LoginEnvironment.current() }

    init(app: AppModel) { self.app = app }

    /// 页面看得见时每 5 秒刷新端口（每次要跑两遍 lsof 加一遍 ps；窗口关到后台、被挡住时停掉）
    func appear() {
        refresh(all: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(all: false) }
        }
    }

    func disappear() {
        timer?.invalidate()
        timer = nil
    }

    func refresh(all: Bool = true) {
        guard !refreshing else { return }
        refreshing = true
        Task.detached(priority: .userInitiated) {
            let env = await self.app.loginEnvironment()
            var ports = Ports.listening()
            let containers: ContainersScan?
            if all { containers = Containers.scan(env: env) } else { containers = await MainActor.run { self.containers } }
            for c in containers?.containers ?? [] {
                for port in c.hostPorts { for i in ports.indices where ports[i].port == port { ports[i].container = c.name } }
            }
            let brew = all ? BrewServices.list(env: env) : nil
            let agents = all ? LaunchAgents.scan() : nil
            let found = ports
            await MainActor.run {
                self.ports = found
                if all {
                    self.containers = containers
                    self.brewServices = brew
                    self.agents = agents ?? []
                }
                self.loaded = true
                self.refreshing = false
            }
        }
    }

    var visiblePorts: [ListeningPort] { showSystemPorts ? ports : ports.filter { !$0.isProtected } }

    // MARK: 端口

    func open(_ p: ListeningPort) {
        if let url = URL(string: "http://localhost:\(p.port)") { NSWorkspace.shared.open(url) }
    }

    func copyAddress(_ p: ListeningPort) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("http://localhost:\(p.port)", forType: .string)
        inform(L("已复制 http://localhost:\(p.port)"))
    }

    func terminate(_ p: ListeningPort, force: Bool) {
        let what = L("\(p.process)（pid \(p.pid)，端口 \(p.port)）")
        tasks.ask(force ? L("强制结束 \(p.process)") : L("结束 \(p.process)"),
                  message: force ? L("立即结束 \(what)，进程来不及保存数据。") : L("向 \(what) 发送结束信号，让它自己退出。"),
                  detail: p.command, button: force ? L("强制结束") : L("结束"), destructive: true) { [weak self] in
            // 按列表里的这一项结束：确认框可能开了很久，进程号被别的进程接手的话不发信号
            if let error = Ports.terminate(p, force: force) { self?.fail(L("没能结束：\(error)")) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated { self?.refresh(all: false) } }
        }
    }

    // MARK: 容器

    func container(_ action: String, _ c: ContainerInfo) {
        let argv = Containers.command(action, c.id)
        let title: String = switch action {
        case "start": L("启动 \(c.name)")
        case "stop": L("停止 \(c.name)")
        case "restart": L("重启 \(c.name)")
        case "rm": L("删除容器 \(c.name)")
        default: L("\(c.name) 的日志")
        }
        let run = { [weak self] in
            guard let self else { return }
            self.tasks.run(title, argv: argv, env: self.env) { _ in self.refresh() }
        }
        if action == "rm" || action == "stop" {
            tasks.ask(title, message: action == "rm" ? L("删除容器（数据卷保留）。") : L("停止容器。"), detail: argv.joined(separator: " "),
                      button: action == "rm" ? L("删除") : L("停止"), destructive: true) { run() }
        } else {
            run()
        }
    }

    func engine(start: Bool, _ e: ContainerEngine) {
        if e.name.hasPrefix("colima") {
            // 非默认实例要带上 --profile，否则会启停默认实例
            let argv = ["colima", start ? "start" : "stop"] + (e.profile.map { ["--profile", $0] } ?? [])
            let run = { [weak self] in
                guard let self else { return }
                self.tasks.run(start ? L("启动 \(e.name)") : L("停止 \(e.name)"), argv: argv, env: self.env) { [weak self] _ in self?.refresh() }
            }
            if start {
                run()
            } else {
                tasks.ask(L("停止 \(e.name)？"), message: L("里面正在运行的容器都会停止。"), detail: argv.joined(separator: " "),
                          button: L("停止"), destructive: true) { run() }
            }
        } else if start {
            let app = e.name == "OrbStack" ? "/Applications/OrbStack.app" : "/Applications/Docker.app"
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: .init())
        }
    }

    // MARK: Homebrew 服务 / 后台任务

    func brew(_ action: String, _ s: BrewService) {
        tasks.run("\(action == "start" ? L("启动") : action == "stop" ? L("停止") : L("重启")) \(s.name)", argv: BrewServices.command(action, s.name), env: env) { [weak self] _ in
            self?.refresh()
        }
    }

    func agent(_ action: String, _ a: LaunchAgent) {
        let argv: [String] = switch action {
        case "stop": LaunchAgents.stopCommand(a)
        case "start": LaunchAgents.startCommand(a)
        default: LaunchAgents.restartCommand(a)
        }
        let run = { [weak self] in
            guard let self else { return }
            self.tasks.run("\(action == "stop" ? L("停用") : action == "start" ? L("启用") : L("重启")) \(a.label)", argv: argv, env: self.env) { _ in self.refresh() }
        }
        if action == "stop" {
            tasks.ask(L("停用 \(a.label)"), message: L("从 launchd 卸载这个后台任务（到下次登录前有效；文件保留）。"), detail: argv.joined(separator: " "),
                      button: L("停用"), destructive: true) { run() }
        } else {
            run()
        }
    }
}

struct ServicesView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model.services
        VStack(spacing: 0) {
            ModuleHeader(section: .services) {
                HStack(spacing: 10) {
                    Toggle("显示系统端口", isOn: $m.showSystemPorts).toggleStyle(InkToggleStyle()).font(.uiCallout).fixedSize()
                    Button { m.refresh() } label: { Label(m.refreshing ? "刷新中…" : "刷新", systemImage: "arrow.clockwise") }
                        .disabled(m.refreshing)
                }
            }
            if !m.loaded {
                ScanningView(title: L("正在读取端口和服务…"), detail: L("lsof、docker、launchctl"))
            } else {
                ScrollView {
                    VStack(spacing: 14) {
                        PortsCard()
                        ContainersCard()
                        BrewServicesCard()
                        AgentsCard()
                    }
                    .padding(24)
                }
                // 提示钉在列表上方：滚到下面点“结束”没成时，提示也在眼前
                .pinnedNotice(m.notice, kind: m.noticeKind) { m.notice = nil }
            }
        }
        .whileOnScreen { visible in
            if visible { m.appear() } else { m.disappear() }
        }
    }
}

private struct CardHeader: View {
    let title: String
    let detail: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.geist(15, .semibold))
            if let detail { Text(detail).font(.uiCaption).foregroundStyle(Theme.ink3) }
            Spacer()
        }
    }
}

private struct PortsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.services
        let list = m.visiblePorts
        // 同一个进程监听多个端口时合成一行
        let groups = Dictionary(grouping: list, by: \.pid).values.map { $0.sorted { $0.port < $1.port } }
            .sorted { ($0.first?.port ?? 0) < ($1.first?.port ?? 0) }
        VStack(alignment: .leading, spacing: 8) {
            CardHeader(title: L("端口"), detail: L("\(list.count) 个正在监听 · \(groups.count) 个进程 · 每 5 秒刷新"))
            if list.isEmpty { Text("没有正在监听的端口。").font(.uiCallout).foregroundStyle(Theme.ink3) }
            ForEach(groups, id: \.first!.pid) { ports in
                PortRow(ports: ports)
                Divider().overlay(Theme.line)
            }
        }
        .padding(16)
        .studioCard()
    }
}

private struct PortRow: View {
    @Environment(AppModel.self) private var model
    let ports: [ListeningPort]

    var body: some View {
        let m = model.services
        let p = ports[0]
        HStack(alignment: .top, spacing: 12) {
            Text(ports.map { String($0.port) }.joined(separator: "\n"))
                .font(.geistMono(15, .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(p.process).font(.geist(13, .semibold))
                    Text("pid " + String(p.pid)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                    let local = ports.allSatisfy(\.isLocalOnly)
                    Pill(text: local ? L("仅本机") : L("局域网可访问"), color: local ? Theme.ok : Theme.warn)
                    if let c = p.container { Pill(text: L("容器 \(c)"), color: Theme.cyan) }
                    if p.isProtected { Pill(text: L("系统")) }
                }
                if let cmd = p.command {
                    Text(cmd).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                if let cwd = p.cwd, p.container == nil {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)]) } label: {
                        Label(Paths.display(cwd), systemImage: "folder").font(.uiCaption)
                    }
                    .buttonStyle(.plain).foregroundStyle(Theme.ink2)
                }
            }
            Spacer()
            Button("打开") { m.open(p) }.buttonStyle(StudioButtonStyle(kind: .quiet)).help("在浏览器打开 http://localhost:\(p.port)")
            Menu {
                ForEach(ports) { port in
                    if ports.count > 1 { Button("打开 :\(port.port)") { m.open(port) } }
                    Button("复制 http://localhost:\(port.port)") { m.copyAddress(port) }
                }
                if !p.isProtected {
                    Divider()
                    Button("结束进程") { m.terminate(p, force: false) }
                    Button("强制结束", role: .destructive) { m.terminate(p, force: true) }
                }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.vertical, 6)
    }
}

private struct ContainersCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.services
        if let scan = m.containers, scan.dockerAvailable || !scan.engines.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                CardHeader(title: L("容器"), detail: L("\(scan.containers.filter(\.isRunning).count) 个运行中 / 共 \(scan.containers.count) 个"))
                ForEach(scan.engines, id: \.name) { e in
                    HStack(spacing: 8) {
                        Circle().fill(e.running ? Theme.ok : Theme.rail).frame(width: 7, height: 7)
                        Text(e.name).font(.geist(13, .semibold))
                        Text(e.running ? "运行中" : "已停止").font(.uiCaption).foregroundStyle(Theme.ink3)
                        if let d = e.detail, !d.isEmpty { Text(d).font(.geistMono(10.5)).foregroundStyle(Theme.ink3) }
                        Spacer()
                        if e.name.hasPrefix("colima") || !e.running {
                            Button(e.running ? "停止" : "启动") { m.engine(start: !e.running, e) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                        }
                    }
                }
                if let err = scan.error { Text(err).font(.uiCaption).foregroundStyle(Theme.warn) }
                let groups = Dictionary(grouping: scan.containers, by: { $0.project ?? "" })
                ForEach(groups.keys.sorted(), id: \.self) { project in
                    VStack(alignment: .leading, spacing: 4) {
                        if !project.isEmpty {
                            HStack(spacing: 6) {
                                Eyebrow(text: project)
                                if let dir = groups[project]?.first?.projectDir { Text(Paths.display(dir)).font(.geistMono(10)).foregroundStyle(Theme.ink4) }
                            }
                            .padding(.top, 6)
                        }
                        ForEach(groups[project] ?? []) { c in
                            HStack(spacing: 10) {
                                Circle().fill(c.isRunning ? Theme.ok : Theme.rail).frame(width: 7, height: 7)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(c.name).font(.geist(12.5, .semibold)).lineLimit(1)
                                    Text("\(c.image) · \(c.status)").font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1)
                                }
                                Spacer()
                                if !c.ports.isEmpty { Text(c.ports).font(.geistMono(10.5)).foregroundStyle(Theme.ink2).lineLimit(1) }
                                Button(c.isRunning ? "停止" : "启动") { m.container(c.isRunning ? "stop" : "start", c) }
                                    .buttonStyle(StudioButtonStyle(kind: .quiet))
                                Menu {
                                    Button("重启") { m.container("restart", c) }
                                    Button("查看最近的日志") { m.container("logs", c) }
                                    if !c.isRunning { Divider(); Button("删除容器", role: .destructive) { m.container("rm", c) } }
                                } label: { Image(systemName: "ellipsis") }
                                    .menuStyle(.borderlessButton).fixedSize()
                            }
                        }
                    }
                }
            }
            .padding(16)
            .studioCard()
        }
    }
}

private struct BrewServicesCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.services
        if let list = m.brewServices, !list.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: L("Homebrew 服务"), detail: "brew services")
                ForEach(list) { s in
                    HStack(spacing: 10) {
                        Circle().fill(s.isRunning ? Theme.ok : (s.status == "error" ? Theme.danger : Theme.rail)).frame(width: 7, height: 7)
                        Text(s.name).font(.geist(13, .semibold))
                        Text(s.status).font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                        Spacer()
                        if s.isRunning {
                            Button("重启") { m.brew("restart", s) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                            Button("停止") { m.brew("stop", s) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                        } else {
                            Button("启动") { m.brew("start", s) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                        }
                    }
                }
            }
            .padding(16)
            .studioCard()
        }
    }
}

private struct AgentsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.services
        if !m.agents.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                CardHeader(title: L("后台任务"), detail: L("~/Library/LaunchAgents（开机或登录时自动运行的程序）"))
                ForEach(m.agents) { a in
                    HStack(spacing: 10) {
                        Circle().fill(a.pid != nil ? Theme.ok : (a.loaded ? Theme.amber : Theme.rail)).frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(a.label).font(.geist(12.5, .semibold)).lineLimit(1)
                                if a.isProtected { Pill(text: L("受保护")) }
                                if a.keepAlive { Pill(text: L("常驻")) }
                            }
                            Text(a.program ?? "").font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text(a.pid.map { "运行中 · pid \($0)" } ?? (a.loaded ? "已加载" : "未加载")).font(.uiCaption).foregroundStyle(Theme.ink3)
                        if !a.isProtected {
                            if a.loaded {
                                Button("停用") { m.agent("stop", a) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                            } else {
                                Button("启用") { m.agent("start", a) }.buttonStyle(StudioButtonStyle(kind: .quiet))
                            }
                        }
                        Menu {
                            if a.loaded && !a.isProtected { Button("重启") { m.agent("restart", a) } }
                            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a.plist)]) }
                        } label: { Image(systemName: "ellipsis") }
                            .menuStyle(.borderlessButton).fixedSize()
                    }
                }
            }
            .padding(16)
            .studioCard()
        }
    }
}
