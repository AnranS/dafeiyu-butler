import AppKit
import Observation
import PomeloCore
import SwiftUI

/// 开发工具页共用：运行命令（实时输出）、执行前确认、最近的操作记录
@MainActor
@Observable
final class DevTaskCenter {
    @MainActor
    @Observable
    final class TaskRun: Identifiable {
        enum State: Equatable { case running, succeeded, failed(Int32), cancelled }

        let id = UUID()
        let title: String
        /// 给用户看的命令。一般就是实际执行的那条；命令里带着密钥时是不含密钥的写法（见 sensitive）
        let commandLine: String?
        /// 实际执行的命令里带着密钥（比如 MCP 服务器配置里的 env）：真实的命令行不显示、不留在这里，
        /// “复制输出”时按敏感内容放进剪贴板
        let sensitive: Bool
        private(set) var lines: [String] = []
        var state: State = .running
        let started = Date()
        var finished: Date?
        @ObservationIgnored let cancel = CancelToken()

        init(title: String, commandLine: String?, sensitive: Bool = false) {
            self.title = title
            self.commandLine = commandLine
            self.sensitive = sensitive
        }

        func append(_ line: String) {
            lines.append(line)
            if lines.count > 4000 { lines.removeFirst(lines.count - 4000) }
        }

        var isRunning: Bool { state == .running }
        var output: String { lines.joined(separator: "\n") }
    }

    /// 执行前确认
    struct Confirm: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        /// 会执行的命令 / 会修改的文件
        var detail: String?
        var button: String
        var destructive = false
        var action: @MainActor () -> Void
    }

    var current: TaskRun?
    var showConsole = false
    private(set) var history: [TaskRun] = []
    var confirm: Confirm?

    // MARK: 运行

    /// 运行一条命令（在登录环境里），结束后回调是否成功。
    /// - Parameter display: 控制台里显示的命令。命令行里带着密钥时（比如把别的工具的 MCP 服务器配置原样交给 claude mcp add-json，
    ///   配置的 env 里可能有 token）传一个不含密钥的写法：真实的 argv 只交给进程，不显示、不留在最近的操作记录里，
    ///   “复制输出”也不会把它带出去。不传就显示完整的命令
    func run(_ title: String, argv: [String], display: String? = nil, env: LoginEnvironment, extraEnv: [String: String] = [:],
             cwd: String? = nil, then: (@MainActor (Bool) -> Void)? = nil) {
        let task = begin(title, commandLine: display ?? argv.map(Shell.quote).joined(separator: " "), sensitive: display != nil)
        var environment = env.processEnvironment
        environment.merge(extraEnv) { _, new in new }
        let cancel = task.cancel
        Task.detached {
            let status = await DevRunner.stream(argv, environment: environment, cwd: cwd, cancel: cancel) { line in
                Task { @MainActor in task.append(line) }
            }
            await MainActor.run {
                self.finish(task, ok: status == 0, code: status)
                then?(status == 0)
            }
        }
    }

    /// 运行一段 Swift 代码（下载安装之类），log 会显示在控制台
    func run(_ title: String, detail: String? = nil,
             work: @escaping @Sendable (_ log: @escaping @Sendable (String) -> Void, _ cancel: CancelToken) async throws -> Void,
             then: (@MainActor (Bool) -> Void)? = nil) {
        let task = begin(title, commandLine: detail)
        let cancel = task.cancel
        Task.detached {
            let log: @Sendable (String) -> Void = { line in Task { @MainActor in task.append(line) } }
            let ok: Bool
            do {
                try await work(log, cancel)
                ok = true
            } catch {
                ok = false
                log(L("失败：\(error.localizedDescription)"))
            }
            // 等前面的输出排进队列
            try? await Task.sleep(nanoseconds: 50_000_000)
            await MainActor.run {
                self.finish(task, ok: ok, code: ok ? 0 : 1)
                then?(ok)
            }
        }
    }

    /// 用管理员权限运行几条命令（系统密码框，一次授权）
    func runAdmin(_ title: String, commands: [[String]], prompt: String, then: (@MainActor (Bool) -> Void)? = nil) {
        let task = begin(title, commandLine: commands.map { $0.map(Shell.quote).joined(separator: " ") }.joined(separator: "\n"))
        Task.detached {
            let outcome = AdminRunner.run(commands: commands, prompt: prompt)
            await MainActor.run {
                if outcome.cancelled { task.append(L("已取消（没有输入密码）")) }
                else if !outcome.failedIndexes.isEmpty { task.append(L("有 \(outcome.failedIndexes.count) 条命令失败")) }
                if !outcome.output.isEmpty { task.append(outcome.output) }
                self.finish(task, ok: outcome.succeeded, code: outcome.succeeded ? 0 : 1)
                then?(outcome.succeeded)
            }
        }
    }

    private func begin(_ title: String, commandLine: String?, sensitive: Bool = false) -> TaskRun {
        let task = TaskRun(title: title, commandLine: commandLine, sensitive: sensitive)
        current = task
        showConsole = true
        history.insert(task, at: 0)
        if history.count > 30 { history.removeLast(history.count - 30) }
        return task
    }

    private func finish(_ task: TaskRun, ok: Bool, code: Int32) {
        task.finished = Date()
        if task.cancel.isCancelled { task.state = .cancelled }
        else { task.state = ok ? .succeeded : .failed(code) }
    }

    /// 先确认再执行
    func ask(_ title: String, message: String, detail: String? = nil, button: String, destructive: Bool = false,
             action: @escaping @MainActor () -> Void) {
        confirm = Confirm(title: title, message: message, detail: detail, button: button, destructive: destructive, action: action)
    }
}

// MARK: - 控制台

struct TaskConsoleView: View {
    @Environment(AppModel.self) private var model

    /// 剪贴板里“这是敏感内容，别记下来”的标记（ClipboardHistory.skippedTypes 里也认这个）
    static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

    var body: some View {
        let center = model.tasks
        VStack(alignment: .leading, spacing: 12) {
            if let task = center.current {
                HStack(spacing: 10) {
                    statusIcon(task.state)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.title).font(.geist(15, .semibold))
                        Text(statusText(task)).font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                }
                if let cmd = task.commandLine {
                    Text(cmd)
                        .font(.geistMono(11.5))
                        .foregroundStyle(Theme.ink2)
                        .textSelection(.enabled)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.overlay(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(Array(task.lines.enumerated()), id: \.offset) { i, line in
                                Text(line).font(.geistMono(11)).foregroundStyle(Theme.ink2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(i)
                            }
                            if task.lines.isEmpty {
                                Text(task.isRunning ? "等待输出…" : "没有输出").font(.geistMono(11)).foregroundStyle(Theme.ink3)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(10)
                    }
                    .frame(minHeight: 240, maxHeight: 360)
                    .background(Theme.overlay(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onChange(of: task.lines.count) { _, n in
                        if n > 0 { proxy.scrollTo(n - 1, anchor: .bottom) }
                    }
                }
                HStack {
                    Button("复制输出") {
                        let item = NSPasteboardItem()
                        item.setString((task.commandLine.map { "$ " + $0 + "\n" } ?? "") + task.output, forType: .string)
                        // 带密钥的命令，输出里也可能回显配置：标成敏感内容（nspasteboard.org 的约定），
                        // 剪贴板历史（我们自己的和别的工具的）就不会把它记下来
                        if task.sensitive { item.setString("", forType: TaskConsoleView.concealedType) }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.writeObjects([item])
                    }
                    Spacer()
                    if task.isRunning {
                        Button("取消") { task.cancel.cancel() }
                    }
                    Button(task.isRunning ? "在后台继续" : "关闭") { center.showConsole = false }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 640)
        .momentsAppearance(model.prefs.appearanceMode.colorScheme)
    }

    private func statusIcon(_ s: DevTaskCenter.TaskRun.State) -> some View {
        Group {
            switch s {
            case .running: ProgressView().controlSize(.small)
            case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok)
            case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(Theme.danger)
            case .cancelled: Image(systemName: "stop.circle.fill").foregroundStyle(Theme.ink3)
            }
        }
        .font(.system(size: 20))
        .frame(width: 24)
    }

    private func statusText(_ t: DevTaskCenter.TaskRun) -> String {
        switch t.state {
        case .running: return L("正在执行…")
        case .succeeded: return L("完成 · 用时 \(duration(t))")
        case .failed(let code): return L("失败（退出码 \(code)）· 用时 \(duration(t))")
        case .cancelled: return L("已取消")
        }
    }

    private func duration(_ t: DevTaskCenter.TaskRun) -> String {
        let s = (t.finished ?? Date()).timeIntervalSince(t.started)
        return s < 60 ? String(format: L("%.1f 秒"), s) : L("\(Int(s) / 60) 分 \(Int(s) % 60) 秒")
    }
}

/// 挂在主窗口上：控制台和确认框
struct DevTaskOverlays: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        @Bindable var center = model.tasks
        content
            .sheet(isPresented: $center.showConsole) { TaskConsoleView().environment(model) }
            .alert(center.confirm?.title ?? "", isPresented: Binding(get: { center.confirm != nil }, set: { if !$0 { center.confirm = nil } }),
                   presenting: center.confirm) { c in
                Button(c.button, role: c.destructive ? .destructive : nil) { c.action() }
                Button("取消", role: .cancel) {}
            } message: { c in
                Text(c.message + (c.detail.map { "\n\n" + $0 } ?? ""))
            }
    }
}
