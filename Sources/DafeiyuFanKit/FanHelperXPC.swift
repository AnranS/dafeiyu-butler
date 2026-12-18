import Foundation

// App 和风扇控制服务之间的 XPC 协议，以及服务端把连接接到 FanControlSession 上的那一层。
// 参数和回复都是 JSON（FanTargetsRequest / FanHelperStatus），加字段不用改协议；
// 协议真的变了时改 FanService.protocolVersion，App 发现对不上就重新登记服务。
//
// 服务端只在 helper 里用；放在这里是为了测试能在进程内用匿名 XPC 连接把整条链路跑一遍（假 SMC，不碰硬件）。

@objc public protocol FanHelperXPC {
    /// 当前状态（风扇读数、谁在控制、上一次交还的原因）
    func status(reply: @escaping (Data) -> Void)
    /// 写目标转速（JSON 的 FanTargetsRequest），同时算一次心跳
    func setTargets(_ request: Data, reply: @escaping (Data) -> Void)
    /// 心跳：控制回路每 2 秒一次，超过 10 秒没有就交还
    func heartbeat(reply: @escaping (Data) -> Void)
    /// 交还给 macOS；reason 是 FanHandBackReason 的 rawValue
    func restoreAuto(_ reason: String, reply: @escaping (Data) -> Void)
}

public final class FanHelperServer: @unchecked Sendable {
    /// 所有控制都在这一条串行队列上（同一时间只有一件事在动 SMC）
    public let queue = DispatchQueue(label: "app.pomelo.cleaner.fanhelper.control")
    let session: FanControlSession
    private let lock = NSLock()
    private var connections = 0
    /// 主人和正在写的客户端（锁保护，断开时在任意线程上判断要不要中止在途的解锁）
    private var ownerMirror: UUID?
    private var inFlight: UUID?
    private var timer: DispatchSourceTimer?
    private var idleTicks = 0

    /// 没有连接、没有在控制超过这么多次 tick 时调用（helper 据此退出，launchd 下次有连接时再拉起）
    public var onIdle: (() -> Void)?

    public init(session: FanControlSession) {
        self.session = session
    }

    /// 开始每秒一次的看门狗
    public func start(tickInterval: TimeInterval = 1, idleTicksBeforeExit: Int? = 600) {
        queue.sync { session.recoverOnLaunch() }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + tickInterval, repeating: tickInterval, leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            self.session.tick()
            self.syncOwner()
            guard let limit = idleTicksBeforeExit else { return }
            let busy = self.session.owner != nil || self.session.handBackPending || self.connectionCount > 0
            self.idleTicks = busy ? 0 : self.idleTicks + 1
            if self.idleTicks >= limit { self.onIdle?() }
        }
        timer = t
        t.resume()
    }

    public func stop() {
        timer?.cancel()
        timer = nil
    }

    var connectionCount: Int { lock.lock(); defer { lock.unlock() }; return connections }

    private func syncOwner() {
        let o = session.owner
        lock.lock()
        ownerMirror = o
        lock.unlock()
    }

    /// 接受一个已经通过签名检查的连接（检查在 helper 的 listener 里做）
    public func accept(_ connection: NSXPCConnection) {
        let client = FanHelperClientProxy(server: self)
        connection.exportedInterface = NSXPCInterface(with: FanHelperXPC.self)
        connection.exportedObject = client
        let id = client.id
        connection.invalidationHandler = { [weak self] in self?.disconnected(id) }
        lock.lock()
        connections += 1
        lock.unlock()
        connection.resume()
    }

    private func disconnected(_ id: UUID) {
        lock.lock()
        connections = max(0, connections - 1)
        let abort = ownerMirror == id || inFlight == id
        lock.unlock()
        // 正在为这个客户端解锁 / 读回：先让它停下来，排在后面的交还才能尽快执行
        if abort { session.requestAbort() }
        queue.async {
            self.session.clientDisconnected(id)
            self.syncOwner()
        }
    }

    // MARK: 系统事件（helper 在别的队列上调用，这里同步等交还做完）

    public func systemWillSleep() {
        session.requestAbort()
        queue.sync {
            session.systemWillSleep()
            syncOwner()
        }
    }

    public func systemDidWake() {
        queue.sync { session.systemDidWake() }
    }

    public func shutdown() {
        session.requestAbort()
        queue.sync {
            session.shutdown()
            syncOwner()
        }
    }

    // MARK: 请求

    func status(_ id: UUID, reply: @escaping (Data) -> Void) {
        queue.async { reply(self.session.status(for: id).encoded()) }
    }

    func setTargets(_ id: UUID, _ data: Data, reply: @escaping (Data) -> Void) {
        queue.async {
            guard let request = FanTargetsRequest.decode(data), request.protocolVersion == FanService.protocolVersion else {
                reply(self.session.status(for: id, error: FanControlError(.badRequest, detail: "protocol")).encoded())
                return
            }
            self.lock.lock()
            self.inFlight = id
            self.lock.unlock()
            let result = self.session.apply(request.targets, client: id)
            self.lock.lock()
            self.inFlight = nil
            self.lock.unlock()
            self.syncOwner()
            reply(result.encoded())
        }
    }

    func heartbeat(_ id: UUID, reply: @escaping (Data) -> Void) {
        queue.async { reply(self.session.heartbeat(client: id).encoded()) }
    }

    func restoreAuto(_ id: UUID, _ reason: String, reply: @escaping (Data) -> Void) {
        session.requestAbort()
        queue.async {
            let status = self.session.release(client: id, reason: FanHandBackReason(rawValue: reason) ?? .requested)
            self.syncOwner()
            reply(status.encoded())
        }
    }
}

/// 每个连接一个：带着自己的编号把请求转给服务端
final class FanHelperClientProxy: NSObject, FanHelperXPC {
    let id = UUID()
    private weak var server: FanHelperServer?

    init(server: FanHelperServer) {
        self.server = server
    }

    func status(reply: @escaping (Data) -> Void) {
        guard let server else { return reply(Data()) }
        server.status(id, reply: reply)
    }

    func setTargets(_ request: Data, reply: @escaping (Data) -> Void) {
        guard let server else { return reply(Data()) }
        server.setTargets(id, request, reply: reply)
    }

    func heartbeat(reply: @escaping (Data) -> Void) {
        guard let server else { return reply(Data()) }
        server.heartbeat(id, reply: reply)
    }

    func restoreAuto(_ reason: String, reply: @escaping (Data) -> Void) {
        guard let server else { return reply(Data()) }
        server.restoreAuto(id, reason, reply: reply)
    }
}
