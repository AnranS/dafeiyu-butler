import DafeiyuFanKit
import Foundation
import PomeloCore
import ServiceManagement

/// 风扇控制服务的登记状态（SMAppService）和这个 App 能不能用它
enum FanServiceState: String, Equatable {
    /// App 包里没有服务（直接跑 .build 里的可执行文件、调试截图用的预览包）
    case missingFromBundle
    /// 临时签名（ad-hoc）：没有团队 ID，macOS 不让它登记守护进程，服务也不接受没有团队签名的连接
    case adHocBuild
    /// 还没装
    case notInstalled
    /// 登记了，等你在“系统设置 › 通用 › 登录项与扩展”里允许
    case requiresApproval
    /// 可以用
    case enabled
}

/// SMAppService 的薄封装。签名只在启动时读一次
@MainActor
enum FanServiceManager {
    static let appSigning = CodeSigningInfo.current()

    static var service: SMAppService { SMAppService.daemon(plistName: FanService.plistName) }

    /// App 包里有没有 plist 和服务的可执行文件
    static var bundleHasHelper: Bool {
        let base = Bundle.main.bundleURL
        let fm = FileManager.default
        return fm.fileExists(atPath: base.appendingPathComponent("Contents/Library/LaunchDaemons/\(FanService.plistName)").path)
            && fm.isExecutableFile(atPath: base.appendingPathComponent(FanService.bundleProgram).path)
    }

    static func state() -> FanServiceState {
        guard bundleHasHelper else { return .missingFromBundle }
        guard helperRequirement != nil else { return .adHocBuild }
        switch service.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .notInstalled
        @unknown default: return .notInstalled
        }
    }

    /// 登记。需要用户批准时打开系统设置的登录项页面
    static func register() throws {
        let helper = Bundle.main.bundleURL.appendingPathComponent(FanService.bundleProgram)
        guard bundleHasHelper, FanCodeRequirement.validatesHelper(at: helper, forClient: appSigning) else {
            throw CocoaError(.executableNotLoadable)
        }
        try service.register()
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    static func unregister() async throws {
        guard helperRequirement != nil else { throw CocoaError(.executableNotLoadable) }
        try await service.unregister()
    }

    static func openApproval() { SMAppService.openSystemSettingsLoginItems() }

    /// 检查服务的签名要求：同一个团队签名的风扇控制服务
    static let helperRequirement = FanCodeRequirement.helper(forClient: appSigning)
}

/// 和风扇控制服务的 XPC 连接。每个请求带超时；连接一失效下一次请求就重新连。
/// “被拒”和“断了”分开：这个连接一次回复都没收到过就失败，说明服务不认我们（升级后旧服务还活着、签名对不上），
/// 由 FanControlModel 决定要不要重新登记一次服务
final class FanHelperClient: @unchecked Sendable {
    enum Failure: Error, Equatable {
        /// 连接还没收到过回复就失败了
        case rejected
        /// 收到过回复，后来断了（服务退出、崩溃）
        case interrupted
        case timeout
        case invalidReply
    }

    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var replied = false
    private let requirement: String?

    init(requirement: String?) {
        self.requirement = requirement
    }

    private func current() -> (NSXPCConnection, Bool)? {
        // 即便上层跳过了服务状态检查，没有有效要求也绝不建立未验证的特权连接。
        guard let requirement, !requirement.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let connection { return (connection, replied) }
        let c = NSXPCConnection(machServiceName: FanService.machServiceName, options: .privileged)
        c.remoteObjectInterface = NSXPCInterface(with: FanHelperXPC.self)
        // 只和同一个团队签名的服务说话
        c.setCodeSigningRequirement(requirement)
        c.invalidationHandler = { [weak self, weak c] in self?.dropIfCurrent(c) }
        connection = c
        replied = false
        c.resume()
        return (c, false)
    }

    private func dropIfCurrent(_ c: NSXPCConnection?) {
        lock.lock()
        defer { lock.unlock() }
        if let c, connection === c { connection = nil }
    }

    private func markReplied(_ c: NSXPCConnection) {
        lock.lock()
        if connection === c { replied = true }
        lock.unlock()
    }

    func invalidate() {
        lock.lock()
        let c = connection
        connection = nil
        lock.unlock()
        c?.invalidate()
    }

    private func call(timeout: TimeInterval, _ body: @escaping (FanHelperXPC, @escaping (Data) -> Void) -> Void) async -> Result<FanHelperStatus, Failure> {
        guard let (c, hadReply) = current() else { return .failure(.rejected) }
        return await withCheckedContinuation { continuation in
            let once = OnceGate()
            let finish: (Result<FanHelperStatus, Failure>) -> Void = { r in
                if once.claim() { continuation.resume(returning: r) }
            }
            let proxy = c.remoteObjectProxyWithErrorHandler { _ in
                finish(.failure(hadReply ? .interrupted : .rejected))
            } as? FanHelperXPC
            guard let proxy else { return finish(.failure(.rejected)) }
            nonisolated(unsafe) let sent = c
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard once.isOpen else { return }
                // 超时只拆掉发这个请求的那个连接（期间已经换了新连接就不动它）
                self?.dropIfCurrent(sent)
                sent.invalidate()
                finish(.failure(.timeout))
            }
            body(proxy) { [weak self] data in
                guard let status = FanHelperStatus.decode(data) else { return finish(.failure(.invalidReply)) }
                self?.markReplied(c)
                finish(.success(status))
            }
        }
    }

    func status() async -> Result<FanHelperStatus, Failure> {
        await call(timeout: 5) { $0.status(reply: $1) }
    }

    /// 写目标：Apple 芯片第一次切手动可能要等 thermalmonitord 让出来（最多 10 秒），超时给足
    func setTargets(_ targets: [FanTarget]) async -> Result<FanHelperStatus, Failure> {
        let request = FanTargetsRequest(targets: targets).encoded()
        return await call(timeout: FanSafety.unlockTimeout + 8) { $0.setTargets(request, reply: $1) }
    }

    func heartbeat() async -> Result<FanHelperStatus, Failure> {
        await call(timeout: 5) { $0.heartbeat(reply: $1) }
    }

    func restoreAuto(_ reason: FanHandBackReason) async -> Result<FanHelperStatus, Failure> {
        await call(timeout: 5) { $0.restoreAuto(reason.rawValue, reply: $1) }
    }

    /// 退出时用：同步等交还（最多 timeout 秒；等不到也没关系，连接一断服务自己会交还）
    func restoreAutoBlocking(_ reason: FanHandBackReason, timeout: TimeInterval) {
        lock.lock()
        let c = connection
        lock.unlock()
        guard let c else { return }
        let done = DispatchSemaphore(value: 0)
        let proxy = c.remoteObjectProxyWithErrorHandler { _ in done.signal() } as? FanHelperXPC
        guard let proxy else { return }
        proxy.restoreAuto(reason.rawValue) { _ in done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }
}

/// 只放行一次（回复、出错、超时谁先到算谁）
private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true

    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return open }

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard open else { return false }
        open = false
        return true
    }
}
