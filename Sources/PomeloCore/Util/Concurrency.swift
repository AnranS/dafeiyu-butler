import Foundation

/// 简单的加锁容器。
public final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()

    public init(_ value: Value) { self.value = value }

    @discardableResult
    public func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    public var value_: Value { withLock { $0 } }
}

/// 可在任意线程检查的取消标记。
public final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }
}

/// 线程安全的计数器（用于进度上报）。
public final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Int64 = 0
    public init() {}
    public func add(_ v: Int64) { lock.lock(); _value &+= v; lock.unlock() }
    public var value: Int64 { lock.lock(); defer { lock.unlock() }; return _value }
}

/// 多线程工作队列：push 任务、worker 阻塞 pop，所有任务完成后 pop 返回 nil。
final class WorkQueue<T>: @unchecked Sendable {
    private let cond = NSCondition()
    private var items: [T] = []
    private var pending = 0      // 已入队但尚未 done 的任务数
    private var stopped = false

    func push(_ item: T) {
        cond.lock()
        items.append(item)
        pending += 1
        cond.signal()
        cond.unlock()
    }

    func push(contentsOf newItems: [T]) {
        guard !newItems.isEmpty else { return }
        cond.lock()
        items.append(contentsOf: newItems)
        pending += newItems.count
        cond.broadcast()
        cond.unlock()
    }

    /// 阻塞直到拿到任务；队列彻底结束时返回 nil。
    func pop() -> T? {
        cond.lock()
        defer { cond.unlock() }
        while items.isEmpty {
            if pending == 0 || stopped { return nil }
            cond.wait()
        }
        if stopped { return nil }
        return items.removeLast()   // LIFO：深度优先，内存占用更小
    }

    func done() {
        cond.lock()
        pending -= 1
        if pending == 0 { cond.broadcast() }
        cond.unlock()
    }

    func stop() {
        cond.lock()
        stopped = true
        cond.broadcast()
        cond.unlock()
    }
}

/// 遍历目录用几个线程。实测（258 万个文件的主目录，30 核）：1 线程 86 秒，4 线程 26 秒，8 线程 20.6 秒，
/// 16 线程 19.1 秒，32 线程 20.1 秒——8 个以后墙上时间不再变短，内核里的锁争用却让 CPU 时间从 91 秒涨到 219 秒。
/// 所以上限定在 8：一样快，少烧一多半 CPU，扫描时机器不卡、风扇不转
public enum WalkTuning {
    public static let workers = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))
}

/// 用固定数量的线程跑 worker，直到 queue 结束。
func runWorkers(count: Int, name: String, _ body: @escaping @Sendable (Int) -> Void) {
    let group = DispatchGroup()
    for i in 0..<max(1, count) {
        group.enter()
        let t = Thread {
            body(i)
            group.leave()
        }
        t.name = "\(name)-\(i)"
        t.stackSize = 1 << 20
        t.qualityOfService = .userInitiated
        t.start()
    }
    group.wait()
}

/// 节流器：限制进度回调频率。
public final class Throttle: @unchecked Sendable {
    private let interval: TimeInterval
    private var last: TimeInterval = 0
    private let lock = NSLock()
    public init(interval: TimeInterval) { self.interval = interval }
    public func shouldFire() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock(); defer { lock.unlock() }
        if now - last >= interval { last = now; return true }
        return false
    }
}
