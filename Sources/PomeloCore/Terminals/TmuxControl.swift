import Darwin
import Foundation

// tmux 的控制模式（tmux -C attach）：一个长连着的 tmux 客户端，tmux 有变化时主动告诉我们（不用轮询），
// 我们也从它的标准输入发命令（抓画面不用每次都开一个 tmux 进程）。
//
// 试出来的几件事（tmux 3.6）：
// - %output 只报这个客户端连着的那个会话里的窗格；别的会话的窗口变化报成 %unlinked-window-*。所以每个要看画面的会话连一个客户端；
// - 刚连上时有一对 flags 为 0 的 %begin / %end（attach 本身的），我们发的命令回 flags 为 1；
// - 一行里用“;”连着的几条命令各回一对 %begin / %end；
// - 连的时候加 -f ignore-size：控制模式的客户端不参与决定窗口大小（不然窗口会被缩成 80×24）。

/// 控制模式里收到的一条消息
public enum TmuxControlEvent: Equatable, Sendable {
    /// 这个窗格有新输出（内容本身不用：要画面时再 capture-pane）
    case output(pane: String)
    /// 窗格进出复制模式之类：画面变了
    case paneChanged(pane: String)
    /// 窗口、会话增减、改名、布局变了：重新列一遍窗格
    case structure
    /// 命令的回复：%begin … %end（ok）或 %error；ours = 是我们发的命令（flags 为 1）
    case reply(ok: Bool, lines: [String], ours: Bool)
    /// 客户端要退出了（会话没了、服务器关了）
    case exit(reason: String?)
}

/// 把控制模式的输出切成消息。只管字节，不碰进程；输出可以分好几次喂进来（一行被切成两半也行）
public struct TmuxControlParser: Sendable {
    private var buffer: [UInt8] = []
    /// 正在收的回复：%begin 那一行的时间、编号、flags，和收到的行
    private var block: (time: String, number: String, flags: String, lines: [String])?

    public init() {}

    public mutating func feed(_ data: Data) -> [TmuxControlEvent] {
        buffer.append(contentsOf: data)
        var events: [TmuxControlEvent] = []
        var start = 0
        while let nl = buffer[start...].firstIndex(of: 0x0A) {
            var end = nl
            if end > start, buffer[end - 1] == 0x0D { end -= 1 }
            if let e = line(buffer[start..<end]) { events.append(e) }
            start = nl + 1
        }
        if start > 0 { buffer.removeFirst(start) }
        // 一行不该有这么长（%output 一次最多几 KB）：不像是 tmux 的输出，丢掉免得一直攒着
        if buffer.count > 8 * 1024 * 1024 { buffer.removeAll() }
        return events
    }

    private mutating func line(_ bytes: ArraySlice<UInt8>) -> TmuxControlEvent? {
        if var b = block {
            // 回复里的行原样收着，直到对得上的 %end / %error（时间和编号都一样，画面里碰巧有一行 %end 也不会认错）
            if bytes.first == 0x25 /* % */, let text = String(bytes: bytes, encoding: .utf8) {
                let f = text.split(separator: " ", omittingEmptySubsequences: false)
                if f.count >= 4, f[0] == "%end" || f[0] == "%error", f[1] == b.time, f[2] == b.number {
                    block = nil
                    return .reply(ok: f[0] == "%end", lines: b.lines, ours: b.flags != "0")
                }
            }
            b.lines.append(String(decoding: bytes, as: UTF8.self))
            block = b
            return nil
        }
        guard bytes.first == 0x25 else { return nil }
        // 只看前面的名字和第一个参数；%output 后面的数据可能很长，不解码
        let head = bytes.prefix(200)
        let text = String(decoding: head, as: UTF8.self)
        let f = text.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
        switch f[0] {
        case "%begin":
            guard f.count >= 4 else { return nil }
            block = (f[1], f[2], f[3], [])
            return nil
        case "%output":
            return f.count >= 2 && Tmux.isPaneID(f[1]) ? .output(pane: f[1]) : nil
        case "%extended-output":
            return f.count >= 2 && Tmux.isPaneID(f[1]) ? .output(pane: f[1]) : nil
        case "%pane-mode-changed":
            return f.count >= 2 && Tmux.isPaneID(f[1]) ? .paneChanged(pane: f[1]) : nil
        case "%window-add", "%window-close", "%window-renamed", "%unlinked-window-add", "%unlinked-window-close",
             "%unlinked-window-renamed", "%sessions-changed", "%session-renamed", "%layout-change", "%window-pane-changed",
             "%session-window-changed":
            return .structure
        case "%exit":
            let reason = f.count > 1 ? f[1...].joined(separator: " ") : nil
            return .exit(reason: reason?.isEmpty == true ? nil : reason)
        default:
            return nil
        }
    }
}

/// 一个控制模式的客户端进程。所有回调都在给定的队列上
public final class TmuxControlClient: @unchecked Sendable {
    public let session: String
    private let server: TmuxServer
    private let queue: DispatchQueue
    private let onEvent: (TmuxControlEvent) -> Void
    private let onExit: () -> Void
    private var process: Process?
    private var stdinFD: Int32 = -1
    private var parser = TmuxControlParser()
    /// 等回复的命令（按发出去的顺序）
    private var pending: [(Bool, [String]) -> Void] = []
    private var exited = false

    /// session：要连的会话（名字或 $id）
    public init(server: TmuxServer, session: String, queue: DispatchQueue,
                onEvent: @escaping (TmuxControlEvent) -> Void, onExit: @escaping () -> Void) {
        self.server = server
        self.session = session
        self.queue = queue
        self.onEvent = onEvent
        self.onExit = onExit
    }

    public var isRunning: Bool { process?.isRunning == true && !exited }

    /// 控制模式客户端的参数：连上会话，不参与决定窗口大小
    public static func attachArguments(session: String) -> [String] {
        ["-C", "attach-session", "-f", "ignore-size", "-t", Tmux.isSessionID(session) ? session : "=" + session]
    }

    public func start() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: server.tmux)
        p.arguments = server.arguments(Self.attachArguments(session: session))
        p.environment = server.environment
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        // 写的那头：对方没了时 write 返回 EPIPE，不要 SIGPIPE 把整个 App 带走
        let fd = input.fileHandleForWriting.fileDescriptor
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        p.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.queue.async { self.finish() }
        }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self.queue.async { self.receive(data) }
        }
        try p.run()
        process = p
        // 拿着写的那头（Pipe 对象释放时会关掉它，所以 dup 一份自己管）
        stdinFD = dup(fd)
        _ = fcntl(stdinFD, F_SETNOSIGPIPE, 1)
        _ = fcntl(stdinFD, F_SETFD, FD_CLOEXEC)
        try? input.fileHandleForWriting.close()
        try? input.fileHandleForReading.close()
    }

    /// 发一条命令（一行，不能有换行），回复到了调用 reply（ok, 输出的行）。客户端不在了立刻回 (false, [])
    public func send(_ command: String, reply: @escaping (Bool, [String]) -> Void) {
        guard !exited, stdinFD >= 0, !command.contains("\n"), !command.contains("\r") else {
            reply(false, [])
            return
        }
        let data = Array((command + "\n").utf8)
        var written = 0
        while written < data.count {
            let n = data[written...].withUnsafeBytes { write(stdinFD, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                reply(false, [])
                return
            }
            written += n
        }
        pending.append(reply)
    }

    /// 断开：关掉标准输入，tmux 客户端自己退出（会话照常在服务器上跑）；一秒后还在就结束它
    public func stop() {
        guard !exited else { return }
        if stdinFD >= 0 {
            close(stdinFD)
            stdinFD = -1
        }
        let p = process
        queue.asyncAfter(deadline: .now() + 1) { if p?.isRunning == true { p?.terminate() } }
    }

    private func receive(_ data: Data) {
        for e in parser.feed(data) {
            switch e {
            case .reply(let ok, let lines, let ours):
                guard ours, !pending.isEmpty else { continue }
                pending.removeFirst()(ok, lines)
            case .exit:
                onEvent(e)
            default:
                onEvent(e)
            }
        }
    }

    private func finish() {
        guard !exited else { return }
        exited = true
        if stdinFD >= 0 {
            close(stdinFD)
            stdinFD = -1
        }
        let waiting = pending
        pending.removeAll()
        for r in waiting { r(false, []) }
        onExit()
    }
}
