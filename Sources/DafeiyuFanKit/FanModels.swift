import Foundation

/// 一台风扇的范围（风扇的固定参数：只在服务启动后读一次）
public struct FanLimits: Codable, Equatable, Sendable {
    public var index: Int
    /// 最低 / 最高转速（F{n}Mn / F{n}Mx）。手动目标永远不低于最低转速
    public var min: Double
    public var max: Double
    /// 目标转速键的类型："flt "（Apple 芯片）或 "fpe2"（Intel）
    public var targetType: String

    public init(index: Int, min: Double, max: Double, targetType: String = "flt ") {
        self.index = index
        self.min = min
        self.max = max
        self.targetType = targetType
    }

    /// 范围像不像真的：最低转速大于 0（读到 0 说明这台机器没告诉我们安全的下限，不接管）、最高比最低高、不离谱
    public var isUsable: Bool {
        min.isFinite && max.isFinite && min >= 1 && max > min && max <= 20_000
    }
}

/// 这台机器的风扇怎么控制（服务启动后探测一次）
public struct FanTopology: Codable, Equatable, Sendable {
    public enum Family: String, Codable, Sendable {
        /// Apple 芯片：模式键 F{n}md（M5）或 F{n}Md（M1–M4），目标是 flt；M1–M4 可能要先写 Ftst=1 才能切手动
        case appleSilicon
        /// Intel：目标是 fpe2，F{n}Md 和 FS! 强制位掩码
        case intel

        /// 本机：服务是本机架构的二进制，按编译时的架构判断
        public static var current: Family {
            #if arch(arm64)
            return .appleSilicon
            #else
            return .intel
            #endif
        }
    }

    public enum ModeKey: String, Codable, Sendable {
        /// F%dmd（M5 起是小写）
        case lower = "md"
        /// F%dMd（M1–M4、Intel）
        case upper = "Md"
    }

    public var family: Family
    public var fans: [FanLimits]
    /// 模式键的大小写；没有模式键时为 nil（老 Intel 只有 FS!）
    public var modeKey: ModeKey?
    /// 有没有 Ftst（M1–M4 的诊断开关；M5 没有）
    public var hasForceTest: Bool
    /// 有没有 FS!（Intel 的强制位掩码）
    public var hasForceMask: Bool

    public init(family: Family, fans: [FanLimits], modeKey: ModeKey?, hasForceTest: Bool, hasForceMask: Bool) {
        self.family = family
        self.fans = fans
        self.modeKey = modeKey
        self.hasForceTest = hasForceTest
        self.hasForceMask = hasForceMask
    }

    public func limits(_ index: Int) -> FanLimits? { fans.first { $0.index == index } }
}

/// 读到的一台风扇
public struct FanReading: Codable, Equatable, Sendable, Identifiable {
    public var id: Int { index }
    public var index: Int
    /// 实际转速（F{n}Ac）
    public var actual: Double
    /// 目标转速（F{n}Tg；自动模式下由系统决定）
    public var target: Double?
    public var min: Double
    public var max: Double
    /// 这台风扇现在是不是手动（读不到模式时为 nil）
    public var manual: Bool?

    public init(index: Int, actual: Double, target: Double? = nil, min: Double, max: Double, manual: Bool? = nil) {
        self.index = index
        self.actual = actual
        self.target = target
        self.min = min
        self.max = max
        self.manual = manual
    }

    public var limits: FanLimits { FanLimits(index: index, min: min, max: max) }
}

/// 一台风扇的目标转速（整数）
public struct FanTarget: Codable, Equatable, Sendable {
    public var fan: Int
    public var rpm: Int

    public init(fan: Int, rpm: Int) {
        self.fan = fan
        self.rpm = rpm
    }
}

/// 为什么交还给了 macOS
public enum FanHandBackReason: String, Codable, Sendable, CaseIterable {
    /// App 要求的（选了“自动”、点了交还）
    case requested
    /// App 退出了
    case appQuit
    /// 和 App 的连接断了
    case clientGone
    /// 太久没收到心跳（App 卡住或被强制结束）
    case heartbeatTimeout
    /// 系统要睡眠
    case sleep
    /// 服务被结束（SIGTERM：卸载、关机）
    case terminated
    /// 写入或读回出错
    case error
    /// 服务自己读到温度过高
    case overheat
    /// 手动模式到了设定的时间
    case timer
    /// 连续读不到温度
    case missingTemperature
    /// 服务重启后发现上次异常退出时还在控制
    case recovered
}

public struct FanHandBack: Codable, Equatable, Sendable {
    public var reason: FanHandBackReason
    /// 服务的单调时钟（秒）；App 只用来判断是不是新发生的
    public var at: TimeInterval

    public init(reason: FanHandBackReason, at: TimeInterval) {
        self.reason = reason
        self.at = at
    }
}

/// 服务报给 App 的错误：只带代码和数字，给用户看的文字由 App 按代码翻译
public struct FanControlError: Codable, Equatable, Sendable, Error {
    public enum Code: String, Codable, Sendable {
        /// 打不开 AppleSMC
        case smcUnavailable
        /// 服务不是 root（不该发生）
        case notPrivileged
        /// 这台机器没有风扇
        case noFans
        /// 风扇的最低 / 最高转速读不到或不合理，不接管
        case invalidRange
        /// 固件拒绝切到手动（没有 Ftst 可以解锁）
        case modeRejected
        /// 写了 Ftst=1，10 秒内还是切不到手动
        case unlockTimeout
        /// 写了手动，读回来不是手动
        case modeNotConfirmed
        /// 写了目标转速，读回来对不上
        case targetNotConfirmed
        /// 写某个键失败
        case writeFailed
        /// 不认识的数据类型
        case unsupportedType
        /// 系统正在睡眠
        case sleeping
        /// 请求不对（风扇编号不存在、数字不合法、协议版本不对）
        case badRequest
        /// 交还给 macOS 后读回来还是手动
        case handBackFailed
        /// 中途取消（连接断了、要睡眠、服务要退出）
        case aborted
    }

    public var code: Code
    public var fan: Int?
    /// 调试用的细节（键名、错误码、读回的值），不直接给用户看
    public var detail: String?

    public init(_ code: Code, fan: Int? = nil, detail: String? = nil) {
        self.code = code
        self.fan = fan
        self.detail = detail
    }

    /// 从 SMC 的底层错误换算
    public init(_ error: Error, fan: Int? = nil, key: String? = nil) {
        if let e = error as? FanControlError {
            self = e
            return
        }
        let k = key.map { $0 + " " } ?? ""
        switch error as? SMCError {
        case .unavailable?: self.init(.smcUnavailable)
        case .notPrivileged?: self.init(.notPrivileged, fan: fan)
        case .unsupportedType(let key, let type)?: self.init(.unsupportedType, fan: fan, detail: "\(key) \(type)")
        case .firmware(let code)?: self.init(.writeFailed, fan: fan, detail: k + String(format: "0x%02x", code))
        case .ioKit(let kr)?: self.init(.writeFailed, fan: fan, detail: k + String(format: "0x%08x", UInt32(bitPattern: kr)))
        case .keyNotFound(let name)?: self.init(.writeFailed, fan: fan, detail: "\(name) not found")
        case .sizeMismatch(let name)?: self.init(.writeFailed, fan: fan, detail: "\(name) size")
        case nil: self.init(.writeFailed, fan: fan, detail: k + String(describing: error))
        }
    }
}

/// 服务的状态（每次 XPC 调用都回这一份）
public struct FanHelperStatus: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    /// 风扇读数（读不到时为空）
    public var fans: [FanReading]
    /// 现在是不是有 App 在控制风扇
    public var controlling: Bool
    /// 控制风扇的是不是这个连接
    public var ownedByCaller: Bool
    /// 服务确认过、正在用的目标转速
    public var targets: [FanTarget]
    /// 系统在睡眠（睡眠期间不接管）
    public var sleeping: Bool
    /// 上一次交还给 macOS 的原因和时间
    public var lastHandBack: FanHandBack?
    /// 交还失败了，服务在每秒重试
    public var handBackPending: Bool
    /// 服务读到的最热的 CPU / GPU 温度
    public var hottest: Double?
    /// 这次请求的错误（成功时为 nil）
    public var error: FanControlError?
    /// 服务的单调时钟（和 lastHandBack.at 同一个钟）
    public var now: TimeInterval

    public init(protocolVersion: Int = FanService.protocolVersion, fans: [FanReading] = [], controlling: Bool = false,
                ownedByCaller: Bool = false, targets: [FanTarget] = [], sleeping: Bool = false, lastHandBack: FanHandBack? = nil,
                handBackPending: Bool = false, hottest: Double? = nil, error: FanControlError? = nil, now: TimeInterval = 0) {
        self.protocolVersion = protocolVersion
        self.fans = fans
        self.controlling = controlling
        self.ownedByCaller = ownedByCaller
        self.targets = targets
        self.sleeping = sleeping
        self.lastHandBack = lastHandBack
        self.handBackPending = handBackPending
        self.hottest = hottest
        self.error = error
        self.now = now
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    public static func decode(_ data: Data) -> FanHelperStatus? { try? JSONDecoder().decode(FanHelperStatus.self, from: data) }
}

/// App 发给服务的目标转速请求
public struct FanTargetsRequest: Codable, Equatable, Sendable {
    public var protocolVersion: Int
    public var targets: [FanTarget]

    public init(targets: [FanTarget], protocolVersion: Int = FanService.protocolVersion) {
        self.protocolVersion = protocolVersion
        self.targets = targets
    }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }
    public static func decode(_ data: Data) -> FanTargetsRequest? { try? JSONDecoder().decode(FanTargetsRequest.self, from: data) }
}
