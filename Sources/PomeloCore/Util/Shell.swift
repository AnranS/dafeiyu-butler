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

    /// 运行进程并收集输出；超时会被终止。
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

        let outData = Locked(Data()), errData = Locked(Data())
        let readGroup = DispatchGroup()
        func drain(_ handle: FileHandle, into store: Locked<Data>) {
            readGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                let d = handle.readDataToEndOfFile()
                store.withLock { $0.append(d) }
                readGroup.leave()
            }
        }

        // 必须在 run() 之前设置，否则进程很快退出时可能收不到回调，白白等到超时
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return ShellResult(status: -1, stdout: "", stderr: "\(error)", timedOut: false)
        }
        drain(outPipe.fileHandleForReading, into: outData)
        drain(errPipe.fileHandleForReading, into: errData)

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            _ = exited.wait(timeout: .now() + 3)
        }
        _ = readGroup.wait(timeout: .now() + 3)
        let out = String(decoding: outData.withLock { $0 }, as: UTF8.self)
        let err = String(decoding: errData.withLock { $0 }, as: UTF8.self)
        return ShellResult(status: process.isRunning ? -1 : process.terminationStatus,
                           stdout: out, stderr: err, timedOut: timedOut)
    }

    /// shell 单引号转义。
    public static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
