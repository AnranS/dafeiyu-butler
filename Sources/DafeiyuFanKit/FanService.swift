import Foundation

// 风扇控制的名字、位置和安全常数。App、风扇控制服务（helper）、命令行共用这一份，改一处就够。
//
// 为什么要一个单独的服务：读 SMC（温度、转速）谁都可以，写 SMC（切手动、改目标转速）必须是 root。
// 所以 App 通过 SMAppService 登记一个 launchd 守护进程，它只做调风扇这一件事，App 用 XPC 和它说话。

public enum FanService {
    /// launchd 标签，也是 Mach 服务名
    public static let label = "app.pomelo.cleaner.fanhelper"
    public static var machServiceName: String { label }
    /// App 包里 Contents/Library/LaunchDaemons/ 下的 plist 文件名（SMAppService.daemon(plistName:) 用）
    public static var plistName: String { label + ".plist" }
    /// 服务可执行文件在 App 包里的相对位置（plist 里的 BundleProgram）
    public static let bundleProgram = "Contents/Library/HelperTools/DafeiyuFanHelper"
    /// App 的 bundle id：服务只接受这个签名标识、并且和服务自己同一个开发团队签名的客户端
    public static let clientIdentifier = "app.pomelo.cleaner"
    /// 服务自己的签名标识（scripts/build_app.sh 用 --identifier 指定）
    public static let helperIdentifier = label
    /// 版本 2 要求服务具备崩溃恢复和交还确认。旧服务仍在运行时，App 会重新登记。
    public static let protocolVersion = 2
    /// 服务正在控制风扇时留的记号。/var/run 开机时会被清空：
    /// 服务异常退出后被重新拉起，看到记号就先把风扇交还给 macOS（不认上一次开机留下的）
    public static let ownershipMarker = "/var/run/app.pomelo.cleaner.fanhelper.active"
}

/// 只在服务的串行控制队列使用。IOKit 连接失效时保留驱动和已发现的模式键，
/// 让下一次访问重新打开 AppleSMC。原操作的错误必须上报，尤其不能自动重放写操作。
public final class RecoveringSMCBus: SMCBus {
    private let open: () throws -> SMCBus
    private let now: () -> TimeInterval
    private var connection: SMCBus?
    private var retryAfter: TimeInterval = 0

    public init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                open: @escaping () throws -> SMCBus) {
        self.now = now
        self.open = open
    }

    private func access<Value>(_ operation: (SMCBus) throws -> Value) throws -> Value {
        if connection == nil {
            // 枚举温度键时可能连续读几千次，不能每次都去打开失效的设备。
            let time = now()
            guard time >= retryAfter else { throw SMCError.unavailable }
            retryAfter = time + 0.5
            connection = try open()
        }
        guard let connection else { throw SMCError.unavailable }
        do {
            return try operation(connection)
        } catch let error as SMCError {
            switch error {
            case .ioKit, .unavailable: self.connection = nil
            default: break  // 缺键或固件拒绝某个操作不代表连接失效
            }
            throw error
        }
    }

    public func read(_ key: SMCKey) throws -> SMCValue { try access { try $0.read(key) } }
    public func write(_ key: SMCKey, _ bytes: [UInt8]) throws { try access { try $0.write(key, bytes) } }
    public func keyCount() throws -> Int { try access { try $0.keyCount() } }
    public func key(at index: Int) throws -> SMCKey { try access { try $0.key(at: index) } }
}

public enum FanSafety {
    /// 控制回路多久算一次（只在非自动模式下跑）。每算一次都会给服务发一次心跳
    public static let controlInterval: TimeInterval = 2
    /// 服务超过这么久没收到 App 的心跳，就自己把风扇交还给 macOS（App 卡死、被强制结束时）
    public static let heartbeatTimeout: TimeInterval = 10
    /// 写目标转速后读回来比较的容差（转/分）。只写整数转速，但有的芯片存的时候会量化，
    /// 读回不一定逐位相等；“收下了没有”在各处判断时都用这一个容差
    public static let targetTolerance: Double = 1.0
    /// 写目标后最多等这么久让 SMC 生效、读回确认
    public static let readbackTimeout: TimeInterval = 1.0
    public static let readbackInterval: TimeInterval = 0.1
    /// Apple 芯片的解锁：写 Ftst=1 后先等 0.5 秒，然后每 0.1 秒重试切手动，最多 10 秒（macos-smc-fan 实测的时序）
    public static let unlockSettle: TimeInterval = 0.5
    public static let unlockRetryInterval: TimeInterval = 0.1
    public static let unlockTimeout: TimeInterval = 10
    /// App 侧的过热保护：最热的 CPU / GPU 温度到 95 °C，不管什么模式都把风扇拉满并发通知
    public static let overrideCelsius: Double = 95
    /// 拉满至少这么久、并且降到 85 °C 以下，才回到原来的曲线或手动转速
    public static let overrideReleaseCelsius: Double = 85
    public static let overrideHold: TimeInterval = 30
    /// 服务侧的兜底：自己读温度，连续 3 次（约 3 秒）≥ 100 °C 就交还给 macOS
    public static let helperHandBackCelsius: Double = 100
    public static let helperHandBackSamples = 3
    /// 非自动模式下连续这么久读不到有效温度就交还给 macOS（看不到温度，曲线和过热保护都没法做）
    public static let missingTemperatureTimeout: TimeInterval = 30
    /// 读到的温度像不像真的
    public static func plausible(_ celsius: Double) -> Bool { celsius.isFinite && celsius > 5 && celsius < 130 }
}
