import AppKit
import Observation
import PomeloCore
import SwiftUI

/// 设置 › 开发 › AI 工具接入：把 Pomelo 的 MCP 服务器（pomelo-cli mcp）加到 Claude Code、Cursor、Codex 等工具
@MainActor
@Observable
final class MCPIntegrationModel {
    struct ClientState: Identifiable {
        let client: MCPClient
        /// 已经配置了 Pomelo（用户级）
        let connected: Bool
        /// 配置里写的命令（和现在的路径不同时提示）
        let configuredCommand: String?
        var id: String { client.id }
    }

    private(set) var clients: [ClientState] = []
    private(set) var loaded = false
    private(set) var testing = false
    private(set) var testResult: (ok: Bool, text: String)?
    var message: String?

    @ObservationIgnored unowned let app: AppModel
    var tasks: DevTaskCenter { app.tasks }

    init(app: AppModel) { self.app = app }

    nonisolated static let serverName = "pomelo"

    /// pomelo-cli 和 App 的可执行文件放在一起（App 里是 Contents/MacOS，开发时是 .build/debug）
    nonisolated static var cliPath: String {
        (Bundle.main.executableURL?.deletingLastPathComponent() ?? Bundle.main.bundleURL).appendingPathComponent("pomelo-cli").path
    }

    nonisolated static var serverConfig: [String: Any] { ["command": cliPath, "args": ["mcp"]] }

    nonisolated static var configJSON: String {
        let obj: [String: Any] = ["mcpServers": [serverName: serverConfig]]
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// 不能写进其他工具配置的情况（开发版、没拷进“应用程序”被系统隔离运行）
    var installBlocker: String? {
        let bundle = Bundle.main.bundleURL.path
        if Bundle.main.bundleURL.pathExtension != "app" { return "开发版不能接入：请用安装到“应用程序”里的 Pomelo。" }
        if bundle.contains("/AppTranslocation/") { return "Pomelo 现在在隔离的临时位置运行，请先把它拖进“应用程序”文件夹再接入。" }
        if !FileManager.default.isExecutableFile(atPath: Self.cliPath) { return "找不到 \(Self.cliPath)。" }
        return nil
    }

    // MARK: 读取

    func refresh() {
        Task.detached(priority: .userInitiated) {
            let entries = MCPConfigs.scan()
            let states = MCPConfigs.clients().filter(Self.isInstalled).map { c -> ClientState in
                let mine = entries.first { e in
                    e.client == c.id && e.scope == "用户" && (e.name == Self.serverName || (e.command ?? "").hasSuffix("/pomelo-cli"))
                }
                return ClientState(client: c, connected: mine != nil, configuredCommand: mine?.command)
            }
            await MainActor.run {
                self.clients = states
                self.loaded = true
            }
        }
    }

    /// 装了这个工具（有它的配置目录）
    nonisolated static func isInstalled(_ c: MCPClient) -> Bool {
        if Paths.exists(c.configFile) { return true }
        if c.id == "claude-code" { return Paths.isDirectory(Paths.join(Paths.home, ".claude")) }
        return Paths.isDirectory(Paths.parent(c.configFile))
    }

    // MARK: 接入

    func add(_ client: MCPClient) {
        if let installBlocker {
            message = installBlocker
            return
        }
        let raw = String(decoding: (try? JSONSerialization.data(withJSONObject: Self.serverConfig)) ?? Data(), as: UTF8.self)
        guard let server = MCPConfigs.convert(rawJSON: raw, to: client.format) else { return }
        switch client.format {
        case .claudeCode:
            guard let argv = MCPConfigs.claudeCodeAddCommand(name: Self.serverName, server: server) else { return }
            let env = app.devEnv.env ?? LoginEnvironment.current()
            guard env.which("claude") != nil else {
                message = "终端里找不到 claude 命令。也可以在终端里运行：claude mcp add-json --scope user pomelo '\(raw)'"
                return
            }
            tasks.ask("接入 Claude Code", message: "用 Claude Code 自己的命令把 Pomelo 加到用户级配置，所有项目都能用。",
                      detail: argv.map(Shell.quote).joined(separator: " "), button: "接入") { [weak self] in
                guard let self else { return }
                self.tasks.run("把 Pomelo 接入 Claude Code", argv: argv, env: env) { ok in
                    self.message = ok ? "已接入 Claude Code，新开的会话里可以用（/mcp 查看）" : "接入失败，详情见任务输出"
                    self.refresh()
                }
            }
        case .codexTOML:
            tasks.ask("接入 \(client.name)", message: "会在 \(Paths.display(client.configFile)) 末尾追加 [mcp_servers.\(Self.serverName)]（先备份）。",
                      button: "接入") { [weak self] in
                do {
                    try MCPConfigs.addToCodex(name: Self.serverName, server: server, file: client.configFile)
                    self?.message = "已接入 \(client.name)，重新打开 \(client.name) 后生效"
                } catch {
                    self?.message = "接入失败：\(error.localizedDescription)"
                }
                self?.refresh()
            }
        case .mcpServers, .vscodeServers:
            tasks.ask("接入 \(client.name)", message: "会写进 \(Paths.display(client.configFile))（已有的配置都保留，写之前先备份）。",
                      button: "接入") { [weak self] in
                do {
                    try MCPConfigs.add(name: Self.serverName, server: server, to: client)
                    self?.message = "已接入 \(client.name)，重新打开 \(client.name) 后生效"
                } catch {
                    self?.message = "接入失败：\(error.localizedDescription)"
                }
                self?.refresh()
            }
        }
    }

    func copyJSON() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.configJSON, forType: .string)
        message = "已复制 JSON 配置，粘贴到其他工具的 MCP 设置里即可"
    }

    func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(Shell.quote(Self.cliPath)) mcp", forType: .string)
        message = "已复制命令"
    }

    // MARK: 测试

    /// 真的启动一次 pomelo-cli mcp，握手并列出工具
    func test() {
        testing = true
        testResult = nil
        let cli = Self.cliPath
        Task.detached(priority: .userInitiated) {
            let result = MCPSelfTest.run(cli: cli)
            await MainActor.run {
                self.testing = false
                self.testResult = result
            }
        }
    }
}

enum MCPSelfTest {
    static func run(cli: String) -> (ok: Bool, text: String) {
        guard FileManager.default.isExecutableFile(atPath: cli) else { return (false, "找不到 \(cli)") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["mcp"]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (false, "启动失败：\(error.localizedDescription)") }
        let messages = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"pomelo-self-test","version":"1"}}}"#,
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#,
        ]
        try? input.fileHandleForWriting.write(contentsOf: Data((messages.joined(separator: "\n") + "\n").utf8))
        try? input.fileHandleForWriting.close()   // 输入结束：服务器回完就退出
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if process.isRunning { process.terminate() } }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        var version: String?, tools: [String] = []
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let result = obj["result"] as? [String: Any] else { continue }
            if let v = result["protocolVersion"] as? String { version = v }
            if let list = result["tools"] as? [[String: Any]] { tools = list.compactMap { $0["name"] as? String } }
        }
        guard let version, !tools.isEmpty else { return (false, "没有收到正确的回复（退出码 \(process.terminationStatus)）") }
        return (true, "连接正常：\(tools.count) 个工具，协议 \(version)")
    }
}

/// 设置页里的一节
struct MCPIntegrationSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.mcpIntegration
        Section {
            Text("让 Claude Code、Cursor、Codex 等 AI 工具通过 MCP 查询这台 Mac：开发环境与体检、项目、端口、服务与容器、扩展与包、磁盘和系统状态。共 9 个工具，全部只读，命令行和配置里的密钥会打码。")
                .font(.uiCallout).foregroundStyle(Theme.ink2)
                .fixedSize(horizontal: false, vertical: true)
            LabeledContent("命令") {
                HStack(spacing: 10) {
                    Text("\(MCPIntegrationModel.cliPath) mcp").font(.geistMono(11.5)).foregroundStyle(Theme.ink3)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Button("复制") { m.copyCommand() }
                }
            }
            ForEach(m.clients) { c in
                HStack(spacing: 10) {
                    Text(c.client.name)
                    Text(Paths.display(c.client.configFile)).font(.geistMono(10.5)).foregroundStyle(Theme.ink3).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if c.connected {
                        Label("已接入", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.ok)
                            .help(c.configuredCommand.map { "配置的命令：\($0)" } ?? "")
                        if let cmd = c.configuredCommand, cmd != MCPIntegrationModel.cliPath, m.installBlocker == nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
                                .help("配置里的路径和现在的不同：\(cmd)")
                        }
                    } else {
                        Button("接入") { m.add(c.client) }.disabled(m.installBlocker != nil)
                    }
                }
            }
            if m.loaded && m.clients.isEmpty {
                Text("没有找到 Claude Code、Cursor、Codex 等工具的配置；其他支持 MCP 的工具可以复制下面的 JSON 配置。")
                    .font(.uiCallout).foregroundStyle(Theme.ink3)
            }
            HStack(spacing: 10) {
                if let r = m.testResult {
                    Label(r.text, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(r.ok ? Theme.ok : Theme.danger).font(.uiCallout)
                }
                Spacer()
                Button("复制 JSON 配置") { m.copyJSON() }
                Button(m.testing ? "测试中…" : "测试") { m.test() }.disabled(m.testing)
            }
            if let note = m.installBlocker {
                Label(note, systemImage: "info.circle").font(.uiCaption).foregroundStyle(Theme.warn)
            }
            if let msg = m.message {
                Text(msg).font(.uiCaption).foregroundStyle(Theme.ink2).textSelection(.enabled)
            }
        } header: {
            Text("AI 工具接入（MCP）")
        } footer: {
            FooterNote("Claude Code 用它自己的 claude mcp add-json 命令添加；其他工具直接写它们的配置文件，写之前先备份到 ~/Library/Application Support/Pomelo/Backups。需要改动东西（安装版本、修 PATH、清理、结束进程）时，AI 只会建议命令或让你在 Pomelo 里操作。")
        }
        .onAppear { m.refresh() }
    }
}
