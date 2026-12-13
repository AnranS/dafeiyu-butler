import Foundation

/// 运行耗时的命令（安装、升级、卸载……），实时逐行回调输出
public enum DevRunner {
    /// 在 PATH 里找可执行文件
    public static func resolve(_ command: String, path: String?) -> String? {
        if command.contains("/") { return FileManager.default.isExecutableFile(atPath: command) ? command : nil }
        for dir in (path ?? "").split(separator: ":") {
            let p = Paths.join(String(dir), command)
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    /// 运行命令，stdout 和 stderr 合在一起逐行回调（进度条用的 \r 也当作换行），返回退出码。
    /// 取消后先发 SIGTERM，3 秒后还没退出就 SIGKILL。找不到命令返回 127。
    public static func stream(_ argv: [String], environment: [String: String], cwd: String? = nil,
                              cancel: CancelToken, output: @escaping @Sendable (String) -> Void) async -> Int32 {
        guard let first = argv.first, let exe = resolve(first, path: environment["PATH"]) else {
            output(L("找不到命令：\(argv.first ?? "")"))
            return 127
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = Array(argv.dropFirst())
        process.environment = environment
        if let cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        let splitter = LineSplitter(output: output)
        let done = DispatchGroup()
        done.enter()   // 读完输出
        done.enter()   // 进程退出
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                splitter.finish()
                done.leave()
            } else {
                splitter.feed(data)
            }
        }
        process.terminationHandler = { _ in done.leave() }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            output(L("无法运行 \(exe)：\(error.localizedDescription)"))
            return 126
        }
        // 取消：轮询标记
        let watcher = Task.detached {
            while process.isRunning {
                if cancel.isCancelled {
                    process.terminate()
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    return
                }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            done.notify(queue: .global()) { c.resume() }
        }
        watcher.cancel()
        return process.terminationStatus
    }

    /// 把字节流切成行（处理被拆开的 UTF-8 字符）
    final class LineSplitter: @unchecked Sendable {
        private let lock = NSLock()
        private var buffer = Data()
        private let output: @Sendable (String) -> Void

        init(output: @escaping @Sendable (String) -> Void) { self.output = output }

        func feed(_ data: Data) {
            var lines: [String] = []
            lock.withLock {
                buffer.append(data)
                while let i = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                    let line = buffer[buffer.startIndex..<i]
                    buffer = Data(buffer[buffer.index(after: i)...])
                    lines.append(String(decoding: line, as: UTF8.self))
                }
            }
            for l in lines where !l.isEmpty { output(l) }
        }

        func finish() {
            let rest: String = lock.withLock {
                defer { buffer = Data() }
                return String(decoding: buffer, as: UTF8.self)
            }
            if !rest.isEmpty { output(rest) }
        }
    }
}
