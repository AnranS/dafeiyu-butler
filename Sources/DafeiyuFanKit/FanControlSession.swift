import Foundation

// 风扇控制服务的大脑（纯逻辑：硬件、时钟、记号文件都是注入的，测试里全用假的）。
//
// 规则：
// - 谁最后一次成功写了目标，谁就是“主人”；只有主人断开、超时才会交还；
// - 主人超过 10 秒没发心跳 → 交还（App 卡死、被强制结束）；
// - 连接断开、系统要睡眠、服务被结束（SIGTERM）、写入出错、温度连续过高 → 交还；
// - 睡眠期间拒绝接管，醒来后等 App 重新发目标（App 只在用户的模式还开着时才会发）；
// - 交还失败就每秒重试，直到读回确认；
// - 接管时在 /var/run 留个记号，交还确认后删掉：服务异常退出后被重新拉起，看到记号先交还。
//
// 所有方法都要在同一个串行队列上调用（FanHelperServer 保证），只有 requestAbort 可以在任意线程调。

/// “正在控制”的记号（真机是 /var/run 下的一个文件，测试里在内存里）
public protocol FanOwnershipJournal: AnyObject {
    var isMarked: Bool { get }
    func mark()
    func clear()
}

/// 真机用的记号文件。/var/run 开机时会被清空，所以只认这一次开机里留下的
public final class FileOwnershipJournal: FanOwnershipJournal {
    let path: String

    public init(path: String = FanService.ownershipMarker) { self.path = path }

    public var isMarked: Bool { FileManager.default.fileExists(atPath: path) }

    public func mark() {
        FileManager.default.createFile(atPath: path, contents: Data("\(getpid())\n".utf8), attributes: [.posixPermissions: 0o644])
    }

    public func clear() { try? FileManager.default.removeItem(atPath: path) }
}

/// 在任意线程上设置、在控制队列上读的取消标记
public final class FanAbortFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    public init() {}

    public func raise() { lock.lock(); raised = true; lock.unlock() }
    public func reset() { lock.lock(); raised = false; lock.unlock() }
    public var isRaised: Bool { lock.lock(); defer { lock.unlock() }; return raised }
}

public final class FanControlSession {
    public typealias ClientID = UUID

    private let hardware: FanHardware
    private let journal: FanOwnershipJournal
    private let now: () -> TimeInterval
    private let log: (String) -> Void
    public let abort = FanAbortFlag()

    public private(set) var owner: ClientID?
    public private(set) var targets: [FanTarget] = []
    public private(set) var sleeping = false
    public private(set) var lastHandBack: FanHandBack?
    public private(set) var handBackPending = false
    private var lastHeartbeat: TimeInterval = 0
    private var hotSamples = 0
    private var lastHottest: Double?
    private var shuttingDown = false

    public init(hardware: FanHardware, journal: FanOwnershipJournal, now: @escaping () -> TimeInterval,
                log: @escaping (String) -> Void = { _ in }) {
        self.hardware = hardware
        self.journal = journal
        self.now = now
        self.log = log
    }

    /// 服务刚启动：上次异常退出时还在控制（记号还在）就先交还
    public func recoverOnLaunch() {
        guard journal.isMarked else { return }
        log("leftover control marker found, handing back")
        handBack(.recovered)
    }

    public func status(for client: ClientID?, error: FanControlError? = nil) -> FanHelperStatus {
        FanHelperStatus(fans: (try? hardware.readFans()) ?? [], controlling: owner != nil,
                        ownedByCaller: client != nil && owner == client, targets: owner == nil ? [] : targets,
                        sleeping: sleeping, lastHandBack: lastHandBack, handBackPending: handBackPending,
                        hottest: lastHottest ?? hardware.hottestTemperature(), error: error, now: now())
    }

    /// 写目标转速（同时算一次心跳）。失败时已经交还
    public func apply(_ request: [FanTarget], client: ClientID) -> FanHelperStatus {
        guard !shuttingDown else { return status(for: client, error: FanControlError(.aborted)) }
        guard !sleeping else { return status(for: client, error: FanControlError(.sleeping)) }
        guard !handBackPending else { return status(for: client, error: FanControlError(.handBackFailed)) }
        guard !request.isEmpty else { return status(for: client, error: FanControlError(.badRequest)) }
        abort.reset()
        // 标记是崩溃后恢复的依据。记录失败时不能开始写硬件，已接管的则立即交还。
        if !journal.isMarked { journal.mark() }
        guard journal.isMarked else {
            if owner != nil { handBack(.error) }
            return status(for: client, error: FanControlError(.writeFailed, detail: "ownership marker"))
        }
        do {
            let written = try hardware.applyManual(request, shouldAbort: { [abort] in abort.isRaised })
            owner = client
            targets = written
            lastHeartbeat = now()
            handBackPending = false
            log("applied \(written.map { "\($0.fan)=\($0.rpm)" }.joined(separator: " "))")
            return status(for: client)
        } catch {
            // 驱动已经尽力交还过；这里再确认一遍、清掉主人和记号
            let e = FanControlError(error)
            log("apply failed: \(e.code.rawValue) \(e.detail ?? "")")
            handBack(.error)
            return status(for: client, error: e)
        }
    }

    /// 曲线停在最低转速时也要核对硬件，不能仅凭上一次写入就一直报「已接管」。
    public func heartbeat(client: ClientID) -> FanHelperStatus {
        let snapshot = status(for: client)
        guard owner == client else { return snapshot }
        lastHeartbeat = now()
        for target in targets {
            let fan = snapshot.fans.first { $0.index == target.fan }
            guard fan?.manual == true else {
                handBack(.error)
                return status(for: client, error: FanControlError(.modeNotConfirmed, fan: target.fan, detail: "heartbeat"))
            }
            guard let rpm = fan?.target, FanMath.confirms(rpm, target: target.rpm) else {
                handBack(.error)
                return status(for: client, error: FanControlError(.targetNotConfirmed, fan: target.fan))
            }
        }
        return snapshot
    }

    /// App 要求交还（选了“自动”、退出、定时到了……）。不是主人也照样交还：用户要的是 macOS 接管。
    /// 但我们根本没在控制（没有主人、没有记号）时什么都不写——风扇可能是别的工具在控制，不去动它
    public func release(client: ClientID, reason: FanHandBackReason) -> FanHelperStatus {
        if owner != nil || journal.isMarked || handBackPending { handBack(reason) }
        return status(for: client)
    }

    /// 连接断了：是主人就交还
    public func clientDisconnected(_ client: ClientID) {
        guard owner == client else { return }
        handBack(.clientGone)
    }

    /// 每秒一次：交还失败时重试；心跳超时、温度过高时交还
    public func tick() {
        if handBackPending, owner == nil {
            restore()
            return
        }
        guard owner != nil else {
            hotSamples = 0
            lastHottest = nil
            return
        }
        if now() - lastHeartbeat > FanSafety.heartbeatTimeout {
            log("heartbeat timeout")
            handBack(.heartbeatTimeout)
            return
        }
        lastHottest = hardware.hottestTemperature()
        if let t = lastHottest, t >= FanSafety.helperHandBackCelsius {
            hotSamples += 1
        } else {
            hotSamples = 0
        }
        if hotSamples >= FanSafety.helperHandBackSamples {
            log("overheat \(lastHottest ?? 0)")
            handBack(.overheat)
        }
    }

    public func systemWillSleep() {
        sleeping = true
        if owner != nil || journal.isMarked { handBack(.sleep) }
    }

    public func systemDidWake() {
        sleeping = false
    }

    /// 服务要退出（SIGTERM）
    public func shutdown() {
        shuttingDown = true
        if owner != nil || journal.isMarked || handBackPending { handBack(.terminated) }
    }

    /// 任意线程：让正在进行的解锁 / 读回尽快放弃（要断开、睡眠、退出时先调这个，再排队交还）
    public func requestAbort() { abort.raise() }

    private func handBack(_ reason: FanHandBackReason) {
        owner = nil
        targets = []
        hotSamples = 0
        lastHandBack = FanHandBack(reason: reason, at: now())
        restore()
    }

    /// 交还并读回确认；失败时记下，tick 每秒重试（不改 lastHandBack，App 不会把重试当成新的一次交还）
    private func restore() {
        do {
            try hardware.restoreAuto()
            journal.clear()
            guard !journal.isMarked else {
                throw FanControlError(.handBackFailed, detail: "ownership marker")
            }
            if handBackPending { log("hand back confirmed") }
            handBackPending = false
        } catch {
            if !handBackPending { log("hand back failed: \(FanControlError(error).code.rawValue)") }
            handBackPending = true
        }
    }
}
