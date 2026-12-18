import Foundation

// App 这边的控制逻辑（纯计算，不碰硬件，单元测试直接跑）：
// 模式、温度曲线、快升慢降和滞后、过热保护、手动的定时交还、读不到温度时交还。
// 百分比都是“在最低到最高转速之间的位置”：0% = 最低转速（不会更低），100% = 最高转速。

/// 风扇模式
public enum FanMode: String, Codable, CaseIterable, Sendable {
    /// macOS 自己管（不接管，不跑任何定时器）
    case auto
    /// 曲线预设
    case quiet, balanced, performance
    /// 自定义曲线
    case custom
    /// 手动：每台风扇一个固定的百分比
    case manual

    /// 跟着温度曲线走的模式
    public var isCurve: Bool { self == .quiet || self == .balanced || self == .performance || self == .custom }

    /// 预设的曲线（自定义、手动、自动没有）
    public var presetCurve: FanCurve? {
        switch self {
        case .quiet: return FanPresets.quiet
        case .balanced: return FanPresets.balanced
        case .performance: return FanPresets.performance
        default: return nil
        }
    }
}

/// 曲线上的一个点：温度（°C）→ 百分比
public struct FanCurvePoint: Codable, Equatable, Hashable, Sendable {
    public var celsius: Double
    public var percent: Double

    public init(_ celsius: Double, _ percent: Double) {
        self.celsius = celsius
        self.percent = percent
    }
}

/// 温度曲线：最热的 CPU / GPU 温度 → 风扇百分比，点和点之间按直线插值；低于第一个点按第一个点，高于最后一个点按最后一个点
public struct FanCurve: Codable, Equatable, Sendable {
    public static let minCelsius = 30.0
    public static let maxCelsius = 105.0
    /// 相邻两个点至少隔这么多度
    public static let minGap = 2.0
    public static let maxPoints = 8

    public private(set) var points: [FanCurvePoint]

    /// 整理：温度限制在 30–105 °C、取整到 1 °C，百分比限制在 0–100、取整到 1%，按温度排序，
    /// 挨得太近的只留后一个，最多 8 个点；整理完不到 2 个点时用均衡预设
    public init(_ points: [FanCurvePoint]) {
        var out: [FanCurvePoint] = []
        for p in points where p.celsius.isFinite && p.percent.isFinite {
            let c = min(Self.maxCelsius, max(Self.minCelsius, p.celsius.rounded()))
            let v = min(100, max(0, p.percent.rounded()))
            out.removeAll { abs($0.celsius - c) < Self.minGap }
            out.append(FanCurvePoint(c, v))
        }
        out.sort { $0.celsius < $1.celsius }
        if out.count > Self.maxPoints { out = Array(out.prefix(Self.maxPoints)) }
        self.points = out.count >= 2 ? out : FanPresets.balanced.points
    }

    /// 不整理，直接用（预设用）
    init(unchecked points: [FanCurvePoint]) { self.points = points }

    public func percent(at celsius: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 100 }
        if celsius <= first.celsius { return first.percent }
        if celsius >= last.celsius { return last.percent }
        for (a, b) in zip(points, points.dropFirst()) where celsius <= b.celsius {
            let f = (celsius - a.celsius) / (b.celsius - a.celsius)
            return a.percent + (b.percent - a.percent) * f
        }
        return last.percent
    }

    // MARK: 编辑（曲线编辑器用）

    /// 把第 index 个点挪到 point：温度夹在左右两个点之间（保持顺序、至少隔 minGap），百分比 0–100
    public func moving(_ index: Int, to point: FanCurvePoint) -> FanCurve {
        guard points.indices.contains(index) else { return self }
        let lo = index > 0 ? points[index - 1].celsius + Self.minGap : Self.minCelsius
        let hi = index < points.count - 1 ? points[index + 1].celsius - Self.minGap : Self.maxCelsius
        guard lo <= hi else { return self }
        var copy = points
        copy[index] = FanCurvePoint(min(hi, max(lo, point.celsius.rounded())), min(100, max(0, point.percent.rounded())))
        return FanCurve(unchecked: copy)
    }

    /// 加一个点；返回新曲线和新点的位置。满了、或者离已有的点太近时不加（返回 nil）
    public func adding(_ point: FanCurvePoint) -> (curve: FanCurve, index: Int)? {
        guard points.count < Self.maxPoints else { return nil }
        let c = min(Self.maxCelsius, max(Self.minCelsius, point.celsius.rounded()))
        guard !points.contains(where: { abs($0.celsius - c) < Self.minGap }) else { return nil }
        var copy = points
        let p = FanCurvePoint(c, min(100, max(0, point.percent.rounded())))
        let index = copy.firstIndex { $0.celsius > c } ?? copy.count
        copy.insert(p, at: index)
        return (FanCurve(unchecked: copy), index)
    }

    /// 删掉一个点（至少留 2 个）
    public func removing(_ index: Int) -> FanCurve {
        guard points.count > 2, points.indices.contains(index) else { return self }
        var copy = points
        copy.remove(at: index)
        return FanCurve(unchecked: copy)
    }

    public func encoded() -> Data? { try? JSONEncoder().encode(points) }

    public static func decode(_ data: Data?) -> FanCurve? {
        guard let data, let points = try? JSONDecoder().decode([FanCurvePoint].self, from: data) else { return nil }
        return FanCurve(points)
    }
}

/// 三个预设：静音（60 °C 以前贴着最低转速）、均衡、强力散热（一开始就转得比较快，72 °C 拉满）
public enum FanPresets {
    public static let quiet = FanCurve(unchecked: [
        FanCurvePoint(45, 0), FanCurvePoint(60, 8), FanCurvePoint(72, 30), FanCurvePoint(82, 60), FanCurvePoint(90, 100),
    ])
    public static let balanced = FanCurve(unchecked: [
        FanCurvePoint(40, 0), FanCurvePoint(55, 20), FanCurvePoint(68, 45), FanCurvePoint(78, 75), FanCurvePoint(86, 100),
    ])
    public static let performance = FanCurve(unchecked: [
        FanCurvePoint(35, 25), FanCurvePoint(50, 50), FanCurvePoint(62, 75), FanCurvePoint(72, 100),
    ])
}

/// 跟着曲线走，但不来回抖：
/// - 温度快升慢降：升温立刻用新读数，降温时只按 30% 的比例慢慢跟；
/// - 升得快、降得慢：每一步最多升 25%、降 5%（第一次直接到位）；
/// - 降温有 3 °C 的滞后：只有降到“比现在的转速对应的温度再低 3 °C”才开始降；
/// - 小于 1.5% 的变化不改（到 0% 和 100% 例外，死区不妨碍到达上下限）
public struct CurveFollower: Equatable, Sendable {
    public static let hysteresis = 3.0
    public static let maxRise = 25.0
    public static let maxFall = 5.0
    public static let deadband = 1.5
    public static let coolingFactor = 0.3

    /// 平滑后的温度
    public private(set) var temperature: Double?
    /// 上一次给出的百分比
    public private(set) var percent: Double?

    public init() {}

    public mutating func reset() {
        temperature = nil
        percent = nil
    }

    public mutating func next(_ celsius: Double, curve: FanCurve) -> Double {
        let t: Double
        if let prev = temperature, celsius < prev {
            t = prev + (celsius - prev) * Self.coolingFactor
        } else {
            t = celsius
        }
        temperature = t
        guard let last = percent else {
            let first = curve.percent(at: t)
            percent = first
            return first
        }
        let up = curve.percent(at: t)
        let down = curve.percent(at: t + Self.hysteresis)
        var goal = last
        if up > last {
            goal = min(up, last + Self.maxRise)
        } else if down < last {
            goal = max(down, last - Self.maxFall)
        }
        if abs(goal - last) < Self.deadband && goal > 0 && goal < 100 { goal = last }
        percent = goal
        return goal
    }
}

/// 过热保护：最热的温度到 95 °C 时拉满，降到 85 °C 以下、并且拉满了至少 30 秒才放开
public struct ThermalGuard: Equatable, Sendable {
    public private(set) var active = false
    private var since: TimeInterval = 0

    public init() {}

    /// 返回 true 表示这一次刚触发（只在这时发通知）
    public mutating func update(hottest: Double?, now: TimeInterval) -> Bool {
        guard let t = hottest, FanSafety.plausible(t) else { return false }
        if !active, t >= FanSafety.overrideCelsius {
            active = true
            since = now
            return true
        }
        if active, t <= FanSafety.overrideReleaseCelsius, now - since >= FanSafety.overrideHold { active = false }
        return false
    }
}

/// 手动模式多久后自动交还给 macOS
public enum FanHandBackDelay: Int, CaseIterable, Codable, Sendable {
    case quarter = 15, half = 30, hour = 60, never = 0

    public var seconds: TimeInterval? { self == .never ? nil : TimeInterval(rawValue * 60) }
}

public enum FanMath {
    /// 百分比 → 转速（0% = 最低，100% = 最高）
    public static func rpm(percent: Double, limits: FanLimits) -> Double {
        let p = min(100, max(0, percent.isFinite ? percent : 100))
        return limits.min + (limits.max - limits.min) * p / 100
    }

    /// 转速 → 百分比（超出范围的按 0 / 100 算）
    public static func percent(rpm: Double, limits: FanLimits) -> Double {
        guard limits.max > limits.min, rpm.isFinite else { return 0 }
        return min(100, max(0, (rpm - limits.min) / (limits.max - limits.min) * 100))
    }

    /// 要写进 SMC 的目标：四舍五入成整数，限制在 [最低向上取整, 最高向下取整]；范围不合理时为 nil
    public static func clampTarget(_ rpm: Double, limits: FanLimits) -> Int? {
        guard limits.isUsable else { return nil }
        let lo = Int(limits.min.rounded(.up)), hi = Int(limits.max.rounded(.down))
        guard lo <= hi else { return nil }
        let r = rpm.isFinite ? Int(rpm.rounded()) : hi
        return min(hi, max(lo, r))
    }

    /// 读回来的目标算不算收下了
    public static func confirms(_ readBack: Double, target: Int) -> Bool {
        readBack.isFinite && abs(readBack - Double(target)) <= FanSafety.targetTolerance
    }

    /// 手动滑杆：联动时所有风扇一起变成同一个百分比，否则只改这一台
    public static func settingManual(_ percent: Double, fan: Int, in current: [Int: Double], linked: Bool, fans: [Int]) -> [Int: Double] {
        let p = min(100, max(0, percent.rounded()))
        guard linked else { return current.merging([fan: p]) { _, new in new } }
        return Dictionary(uniqueKeysWithValues: fans.map { ($0, p) })
    }
}

/// 控制回路的一步：每 2 秒（只在非自动模式下）算一次该写什么目标，或者该交还给 macOS
public struct FanControlLoop: Sendable {
    public enum Decision: Equatable, Sendable {
        /// 写这些目标（过热保护在拉满时 overriding 为 true）
        case apply([FanTarget], overriding: Bool)
        /// 还没有温度读数，先不写
        case wait
        /// 交还给 macOS
        case handBack(FanHandBackReason)
    }

    public var mode: FanMode
    /// 曲线模式用的曲线
    public var curve: FanCurve
    /// 手动模式每台风扇的百分比
    public var manualPercents: [Int: Double]
    public var handBackDelay: FanHandBackDelay
    public private(set) var follower = CurveFollower()
    public private(set) var thermalGuard = ThermalGuard()
    /// 这一轮控制从什么时候开始（手动的定时交还从这里算）
    public private(set) var startedAt: TimeInterval?
    private var lastTemperatureAt: TimeInterval?
    /// 上一步是不是刚触发了过热保护（App 据此发一次通知）
    public private(set) var justOverheated = false

    public init(mode: FanMode, curve: FanCurve, manualPercents: [Int: Double] = [:], handBackDelay: FanHandBackDelay = .half) {
        self.mode = mode
        self.curve = curve
        self.manualPercents = manualPercents
        self.handBackDelay = handBackDelay
    }

    /// 开始（或者换了模式、重新开始）：定时交还和缺温计时从现在算，曲线从当前温度直接到位
    public mutating func start(now: TimeInterval) {
        startedAt = now
        lastTemperatureAt = now
        follower.reset()
    }

    /// 睡醒后接着控制：定时交还照旧从原来的起点算（单调时钟，睡眠的时间不算），缺温计时和曲线的平滑从现在重新开始
    public mutating func resume(now: TimeInterval) {
        if startedAt == nil { startedAt = now }
        lastTemperatureAt = now
        follower.reset()
    }

    /// 手动模式还有多久交还（不是手动、或者不自动交还时为 nil）
    public func remaining(now: TimeInterval) -> TimeInterval? {
        guard mode == .manual, let d = handBackDelay.seconds, let s = startedAt else { return nil }
        return max(0, d - (now - s))
    }

    public mutating func step(now: TimeInterval, hottest: Double?, fans: [FanLimits]) -> Decision {
        justOverheated = false
        guard mode != .auto else { return .handBack(.requested) }
        if startedAt == nil { start(now: now) }
        let temperature = hottest.flatMap { FanSafety.plausible($0) ? $0 : nil }
        if temperature != nil {
            lastTemperatureAt = now
        } else if now - (lastTemperatureAt ?? now) >= FanSafety.missingTemperatureTimeout {
            return .handBack(.missingTemperature)
        }
        if let left = remaining(now: now), left <= 0 { return .handBack(.timer) }
        justOverheated = thermalGuard.update(hottest: temperature, now: now)
        let usable = fans.filter(\.isUsable)
        guard !usable.isEmpty else { return .handBack(.error) }

        var curvePercent: Double?
        if mode.isCurve {
            if let t = temperature {
                curvePercent = follower.next(t, curve: curve)
            } else if let held = follower.percent {
                curvePercent = held   // 短暂读不到：保持上一次的
            } else if !thermalGuard.active {
                return .wait
            }
        }
        var targets: [FanTarget] = []
        for f in usable {
            let p: Double
            if thermalGuard.active {
                p = 100
            } else if mode == .manual {
                p = manualPercents[f.index] ?? manualPercents.sorted { $0.key < $1.key }.first?.value ?? 50
            } else {
                p = curvePercent ?? 100
            }
            guard let rpm = FanMath.clampTarget(FanMath.rpm(percent: p, limits: f), limits: f) else { continue }
            targets.append(FanTarget(fan: f.index, rpm: rpm))
        }
        return .apply(targets, overriding: thermalGuard.active)
    }
}
