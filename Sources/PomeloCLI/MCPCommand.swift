import Foundation
import PomeloCore

/// `dafeiyu mcp`：stdio 上的 MCP 服务器，给 Claude Code、Cursor、Codex 等 AI 工具查询本机的开发环境（只读）
enum MCPCommand {
    static func run(version: String) -> Never {
        // 协议消息只走原来的 stdout；之后任何其他输出（包括子进程）都改到 stderr，免得弄乱消息流
        let protocolOut = dup(STDOUT_FILENO)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        // 子进程不能读到发给我们的消息：stdin 换成 /dev/null，消息从复制出来的描述符读
        let protocolIn = dup(STDIN_FILENO)
        let devNull = open("/dev/null", O_RDONLY)
        if devNull >= 0 {
            dup2(devNull, STDIN_FILENO)
            close(devNull)
        }
        signal(SIGPIPE, SIG_IGN)
        guard protocolOut >= 0, protocolIn >= 0, let input = fdopen(protocolIn, "r") else {
            FileHandle.standardError.write(L("dafeiyu mcp：无法打开标准输入输出\n").data(using: .utf8)!)
            exit(1)
        }

        let server = PomeloMCP.server(version: version) { settings() }
        let output = FileHandle(fileDescriptor: protocolOut, closeOnDealloc: false)
        let writeLock = NSLock()
        @Sendable func send(_ line: String) {
            writeLock.lock()
            defer { writeLock.unlock() }
            do {
                try output.write(contentsOf: Data((line + "\n").utf8))
            } catch {
                exit(0)   // 客户端已经关掉了
            }
        }

        let inFlight = DispatchGroup()
        var buffer: UnsafeMutablePointer<CChar>?
        var capacity = 0
        while getline(&buffer, &capacity, input) >= 0 {
            guard let buffer else { continue }
            let line = String(cString: buffer)
            if MCPServer.isToolCall(line) {
                // 工具可能要跑几秒：放到后台，别的请求（ping、tools/list、其他工具）不用排队
                DispatchQueue.global(qos: .userInitiated).async(group: inFlight) {
                    if let reply = server.handle(line: line) { send(reply) }
                }
            } else if let reply = server.handle(line: line) {
                send(reply)
            }
        }
        // 输入关闭 = 客户端要我们退出；还在跑的工具先把结果发完（最多等 2 分钟）
        _ = inFlight.wait(timeout: .now() + 120)
        exit(0)
    }

    /// App 的设置（项目目录、忽略列表）
    static func settings() -> PomeloMCPSettings {
        let d = UserDefaults(suiteName: Brand.bundleID)
        return PomeloMCPSettings(projectRoots: d?.stringArray(forKey: "projectRoots") ?? [Paths.home],
                                 ignoredPaths: d?.stringArray(forKey: "ignoredPaths") ?? [],
                                 worktreeRoot: (d?.string(forKey: "worktreeRoot")).flatMap { $0.isEmpty ? nil : Paths.expand($0) }
                                     ?? Worktrees.defaultRoot)
    }
}
