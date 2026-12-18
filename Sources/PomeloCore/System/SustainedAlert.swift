import Foundation

/// “读数连续 hold 秒达到或超过上限才提醒”的状态机（CPU、温度、内存、磁盘的提醒，过热降频提醒都用它）。
///
/// - 越过上限开始计时，一直没掉下来、满 hold 秒才提醒一次；中途掉下来就重新计时
/// - 提醒过以后：repeatInterval 不是 nil 时，还高着就每隔这么久再提醒一次；是 nil 就不再提醒
/// - 要再提醒（重新布防），读数得回落到“上限 - margin”以下并保持 rearmAfter 秒：在上限附近来回跳时不会一会儿提醒一次
/// - 读不到（nil）时不算高也不算回落，计时清零
public struct SustainedAlert: Equatable, Sendable {
    public var hold: Double
    public var repeatInterval: Double?
    public var margin: Double
    public var rearmAfter: Double

    /// 从什么时候开始一直在上限以上
    public private(set) var aboveSince: Double?
    /// 提醒过之后，从什么时候开始一直回落在“上限 - margin”以下
    public private(set) var belowSince: Double?
    /// 上一次提醒的时间（nil = 布防中，下次越线会提醒）
    public private(set) var lastFired: Double?

    public init(hold: Double = 30, repeatInterval: Double? = nil, margin: Double = 0, rearmAfter: Double = 30) {
        self.hold = hold
        self.repeatInterval = repeatInterval
        self.margin = margin
        self.rearmAfter = rearmAfter
    }

    /// 喂一个读数，返回这一次要不要提醒
    public mutating func update(_ value: Double?, limit: Double, now: Double) -> Bool {
        guard let value, value.isFinite else {
            aboveSince = nil
            belowSince = nil
            return false
        }
        if value >= limit {
            belowSince = nil
            // 系统时间往回调了：从现在重新算
            if aboveSince == nil || now < aboveSince! { aboveSince = now }
            guard now - aboveSince! >= hold else { return false }
            if let last = lastFired, now >= last {
                guard let every = repeatInterval, now - last >= every else { return false }
            }
            lastFired = now
            return true
        }
        aboveSince = nil
        guard lastFired != nil else { return false }
        if value < limit - margin {
            if belowSince == nil || now < belowSince! { belowSince = now }
            if now - belowSince! >= rearmAfter {
                lastFired = nil
                belowSince = nil
            }
        } else {
            belowSince = nil
        }
        return false
    }

    /// 改了上限、关掉又打开时从头来
    public mutating func reset() {
        aboveSince = nil
        belowSince = nil
        lastFired = nil
    }
}

/// 设置 › 通用 › 通知 里“系统负载提醒”的几项
public enum LoadAlertKind: String, CaseIterable, Sendable {
    case cpu, temperature, memory, disk

    /// 默认上限（温度是摄氏度，其余是百分比）
    public var defaultLimit: Double {
        switch self {
        case .cpu: return 85
        case .temperature: return 90
        case .memory: return 90
        case .disk: return 90
        }
    }

    /// 回落多少才重新布防（温度是度，其余是百分点）
    public var margin: Double { 2 }

    /// 设置里能填的范围（温度是摄氏度）
    public var range: ClosedRange<Double> {
        switch self {
        case .temperature: return 50...110
        default: return 10...100
        }
    }
}
