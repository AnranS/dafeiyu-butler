import Foundation

/// 任务看板的文件：~/Library/Application Support/Dafeiyu/Tasks/tasks.json。
/// App、命令行、MCP 服务器是不同的进程，可能同时在改：每次改都先拿文件锁（flock，旁边的 tasks.json.lock），
/// 锁住以后重新读一遍最新的文件、在上面改、整个文件原子替换、再放锁——两边同时改也不会把对方的改动盖掉。
/// 只读的时候不用锁：写入是整个文件原子替换，读到的要么是改之前的、要么是改之后的。
/// 环境变量 DAFEIYU_TASKS_FILE 可以换一个文件（开发、试用 MCP 时别碰自己真的任务）。
public final class TaskStore: @unchecked Sendable {
    public let path: String

    public init(path: String = TaskStore.defaultPath) {
        self.path = path
    }

    public static var defaultPath: String {
        if let p = ProcessInfo.processInfo.environment["DAFEIYU_TASKS_FILE"]?.trimmingCharacters(in: .whitespaces), !p.isEmpty {
            return Paths.expand(p)
        }
        return Brand.support("Tasks/tasks.json")
    }

    public var directory: String { Paths.parent(path) }
    var lockPath: String { path + ".lock" }

    /// 读出来的看板；文件解不开时 quarantined 是留底的那份（看板从空的开始）
    public struct Snapshot: Sendable {
        public var board: TaskBoard
        public var quarantined: String?
    }

    // MARK: 读写格式

    public static func makeEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        // 排好键、缩进：人也能打开看、git 里比较起来清楚
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // 整秒的写成 2026-12-16T07:36:05Z，有零头的带上毫秒（同一秒里记的几条进展还分得出先后）
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            let t = date.timeIntervalSince1970
            try c.encode((t.rounded(.down) == t ? plain : fractional).string(from: date))
        }
        return e
    }

    public static func makeDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        // ISO8601DateFormatter 配好以后可以多线程用；建一个不便宜，每个日期都新建的话几百个任务要读好几十毫秒
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) {
                if let date = plain.date(from: s) ?? fractional.date(from: s) { return date }
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "bad date \(s)")
            }
            // 也认秒数（手改文件、别的工具写的）
            return Date(timeIntervalSince1970: try c.decode(Double.self))
        }
        return d
    }

    // MARK: 读

    public func load() -> Snapshot {
        guard let data = FileManager.default.contents(atPath: path), !data.isEmpty else { return Snapshot(board: TaskBoard()) }
        if let board = try? Self.makeDecoder().decode(TaskBoard.self, from: data) { return Snapshot(board: board) }
        // 解不开：在锁里再看一眼（可能正好碰上别人写），还是解不开才改名留底
        return (try? withLock { readLocked() }) ?? Snapshot(board: TaskBoard())
    }

    /// 已经拿着锁：读文件，解不开就改名留底、从空的开始
    private func readLocked() -> Snapshot {
        guard let data = FileManager.default.contents(atPath: path), !data.isEmpty else { return Snapshot(board: TaskBoard()) }
        if let board = try? Self.makeDecoder().decode(TaskBoard.self, from: data) { return Snapshot(board: board) }
        let moved = JSONFile.quarantine(path)
        return Snapshot(board: TaskBoard(), quarantined: moved ?? path)
    }

    // MARK: 改

    /// 加锁 → 读最新的 → body 改 → 原子写回 → 放锁。body 抛错时什么都不写。
    /// 返回 body 的结果和写进去的看板
    @discardableResult
    public func mutate<T>(_ body: (inout TaskBoard) throws -> T) throws -> (result: T, snapshot: Snapshot) {
        try withLock {
            var snap = readLocked()
            let before = snap.board
            let result = try body(&snap.board)
            // 没改就不写（不惊动别的进程）
            if snap.board != before || snap.quarantined != nil {
                let data = try write(snap.board)
                // 交回去的是文件里的样子（时间只到毫秒）：App 之后再读到这个文件时比较起来是一样的，不会白白刷新一遍
                if let written = try? Self.makeDecoder().decode(TaskBoard.self, from: data) { snap.board = written }
            }
            return (result, snap)
        }
    }

    private func write(_ board: TaskBoard) throws -> Data {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try Self.makeEncoder().encode(board)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        return data
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: lockPath]) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw CocoaError(.fileLocking, userInfo: [NSFilePathErrorKey: lockPath]) }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}

/// 盯着一个文件夹：里面有文件新建、改名、删除时回调（DispatchSource，系统通知，不轮询）。
/// 看板文件每次都是整个替换（新文件改名过来），所以盯的是文件夹而不是文件本身。
/// 一下子来好几个事件（临时文件、改名）只回调一次
public final class TaskFolderWatcher: @unchecked Sendable {
    private let directory: String
    private let queue: DispatchQueue
    private let onChange: @Sendable () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private let lock = NSLock()

    public init(directory: String, queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        self.directory = directory
        self.queue = queue
        self.onChange = onChange
    }

    deinit { stop() }

    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard source == nil else { return }
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: queue)
        s.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = s.data
            if flags.contains(.delete) || flags.contains(.rename) {
                // 整个文件夹被删 / 挪走了：重新建一个再盯
                self.restart()
                return
            }
            self.schedule()
        }
        s.setCancelHandler { close(fd) }
        source = s
        s.resume()
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        pending?.cancel()
        pending = nil
        source?.cancel()
        source = nil
    }

    private func restart() {
        stop()
        queue.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.start()
            self?.schedule()
        }
    }

    private func schedule() {
        lock.lock()
        defer { lock.unlock() }
        pending?.cancel()
        let work = DispatchWorkItem { [onChange] in onChange() }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}
