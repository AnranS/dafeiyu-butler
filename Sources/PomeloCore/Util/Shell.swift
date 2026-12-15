import Foundation

public struct ShellResult: Sendable {
    public let status: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
    public var ok: Bool { status == 0 && !timedOut }
}

public enum Shell {
    /// GUI App 启动时 PATH 很短，这里补上常见的开发工具目录。
    public static let searchPaths: [String] = [
        "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/sbin",
        Paths.join(Paths.home, ".docker/bin"), Paths.join(Paths.home, ".orbstack/bin"),
        Paths.join(Paths.home, ".local/bin"), Paths.join(Paths.home, ".bun/bin"),
        Paths.join(Paths.home, ".cargo/bin"), Paths.join(Paths.home, "go/bin"),
        "/Applications/Docker.app/Contents/Resources/bin",
        "/usr/bin", "/bin", "/usr/sbin", "/sbin",
    ]

    public static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let existing = env["PATH"]?.split(separator: ":").map(String.init) ?? []
        var merged: [String] = []
        for p in searchPaths + existing where !merged.contains(p) { merged.append(p) }
        env["PATH"] = merged.joined(separator: ":")
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["HOMEBREW_NO_AUTOREMOVE"] = "1"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        return env
    }

    public static func which(_ name: String) -> String? {
        for dir in searchPaths {
            let p = Paths.join(dir, name)
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// 运行进程并收集输出；超时会被终止（先 SIGTERM，3 秒后还没退出就 SIGKILL）。
    /// - environment: 子进程的环境变量（默认用补全过 PATH 的 `Shell.environment`）
    /// - cwd: 工作目录
    @discardableResult
    public static func run(_ launchPath: String, _ args: [String], timeout: TimeInterval = 60,
                           environment env: [String: String]? = nil, cwd: String? = nil) -> ShellResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = args
        process.environment = env ?? environment
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let outPipe = Pipe(), errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        process.standardInput = FileHandle.nullDevice

        // 必须在 run() 之前设置，否则进程很快退出时可能收不到回调，白白等到超时
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return ShellResult(status: -1, stdout: "", stderr: "\(error)", timedOut: false)
        }
        let out = PipeCollector(outPipe), err = PipeCollector(errPipe)

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 3) == .timedOut {
                // 不理 SIGTERM 的进程：直接杀掉，免得“超时”之后它还一直在后台跑
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
        }
        // 进程退出后输出一般马上就读完；读不完（它留下的后台进程还攥着管道）最多再等 3 秒，用已经读到的
        let deadline = DispatchTime.now() + 3
        let outData = out.collect(until: deadline), errData = err.collect(until: deadline)
        return ShellResult(status: process.isRunning ? -1 : process.terminationStatus,
                           stdout: String(decoding: outData, as: UTF8.self),
                           stderr: String(decoding: errData, as: UTF8.self), timedOut: timedOut)
    }

    /// shell 单引号转义。
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// 边读边攒一条管道的输出。
///
/// 子进程退出后管道通常立刻读到头；但它启动的后台进程如果还攥着管道的写端，EOF 就一直不来。
/// 以前用 readDataToEndOfFile 一次读完：等不到 EOF 时连已经输出的内容也拿不到（登录 shell 的环境变量明明打印出来了，
/// 却被当成“解析失败”），读的那个线程还永远卡在 read 里。
/// 现在读到多少算多少；不等了以后改成“只读不存”，直到真的读到头——管道不提前关，免得还在往里写的后台进程收到 SIGPIPE
final class PipeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    /// 不再收集：已经读到头，或者不等了
    private var closed = false
    private let finished = DispatchSemaphore(value: 0)

    init(_ pipe: Pipe) {
        // 闭包里留着 pipe：不等了以后还要接着读（读了丢掉），管道得一直开着；读到头把 handler 清掉，这个引用环就解开了
        pipe.fileHandleForReading.readabilityHandler = { [self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                _ = pipe
                stop()
            } else {
                lock.withLock { if !closed { data.append(chunk) } }
            }
        }
    }

    private func stop() {
        let first = lock.withLock { () -> Bool in
            if closed { return false }
            closed = true
            return true
        }
        if first { finished.signal() }
    }

    /// 等到读完；到 deadline 还没读到头就不等了，返回已经读到的
    func collect(until deadline: DispatchTime) -> Data {
        if finished.wait(timeout: deadline) == .timedOut { stop() }
        return lock.withLock { data }
    }
}
