import Darwin
import Foundation
import PomeloCore

/// `dafeiyu hook <claude|codex>`：Claude Code / Codex 的钩子命令（设置 › 开发 › 智能体状态提醒 打开后才会被挂上）。
/// 从标准输入读钩子的 JSON（旧版 Codex 的 notify 是最后一个参数），往 Agents/events.jsonl 追加一行就退出。
/// 必须快、不能卡住智能体、不联网：什么都不打印，出了任何问题都退出 0（退出码 2 会被当成“拦下这一步”）
enum HookCommand {
    static func run(_ args: [String]) -> Never {
        // 保险：万一哪里卡住（比如文件锁），2 秒后自己退出，智能体照常往下走
        signal(SIGALRM) { _ in _exit(0) }
        alarm(2)
        let agentName = args.count > 2 ? args[2].lowercased() : ""
        guard let agent = AgentKind(rawValue: agentName) else { exit(0) }
        let extra = Array(args.dropFirst(3))
        // notify 的 JSON 在参数里时不读标准输入（这时标准输入可能是终端，读了会一直等）
        let input = extra.contains(where: { $0.hasPrefix("{") }) ? Data() : readInput(limit: 32 * 1024 * 1024)
        guard var event = AgentHookInput.parse(agent: agent, stdin: input, arguments: extra) else { exit(0) }
        let found = AgentProcess.lookup()
        event.pid = found.agent
        event.pidStart = found.agentStart
        event.app = found.app
        event.appName = found.appName
        // 在 tmux 里：记下窗格和服务器的 socket（“终端”页靠它把状态标到窗格上）
        let env = ProcessInfo.processInfo.environment
        if let pane = env["TMUX_PANE"], Tmux.isPaneID(pane), let socket = Tmux.socketPath(fromTMUX: env["TMUX"]) {
            event.tmuxPane = pane
            event.tmuxSocket = socket
        }
        AgentEventSpool().append(event)
        exit(0)
    }

    /// 读完标准输入（不读完的话智能体那边写的时候可能收到 SIGPIPE）；超过 limit 的部分读了丢掉
    static func readInput(limit: Int) -> Data {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            let n = read(STDIN_FILENO, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { break }
            if out.count < limit { out.append(contentsOf: buffer[0..<n]) }
        }
        return out
    }
}
