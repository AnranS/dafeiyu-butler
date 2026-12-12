import Foundation

// 平滑滚动的物理模型与动画（纯计算，不碰系统事件，便于单测）。

// MARK: - 摩擦减速

/// 摩擦减速：dv/dt = -c · v^k。k = 1 是指数衰减；k < 1 时减速前期更慢、收尾更干脆（更像触控板的惯性）。
/// 时间、距离、初速度都有解析解，不需要逐帧积分。速度单位：像素 / 秒。
public struct Friction: Equatable, Sendable {
    public var coefficient: Double
    public var exponent: Double
    /// 低于这个速度就停下
    public var stopSpeed: Double

    public init(coefficient: Double, exponent: Double, stopSpeed: Double) {
        self.coefficient = coefficient
        self.exponent = exponent
        self.stopSpeed = stopSpeed
    }

    private var k: Double { exponent }
    private var c: Double { coefficient }
    private var isExponential: Bool { abs(k - 1) < 1e-9 }

    /// 从 v0 减速到 stopSpeed 所需时间
    public func duration(from v0: Double) -> Double {
        guard v0 > stopSpeed else { return 0 }
        if isExponential { return log(v0 / stopSpeed) / c }
        return (pow(v0, 1 - k) - pow(stopSpeed, 1 - k)) / (c * (1 - k))
    }

    /// 从 v0 减速到 stopSpeed 走过的距离
    public func distance(from v0: Double) -> Double {
        guard v0 > stopSpeed else { return 0 }
        if isExponential { return (v0 - stopSpeed) / c }
        return (pow(v0, 2 - k) - pow(stopSpeed, 2 - k)) / (c * (2 - k))
    }

    /// 要恰好走完 d（减速到 stopSpeed 时）需要的初速度
    public func initialSpeed(forDistance d: Double) -> Double {
        guard d > 0 else { return stopSpeed }
        if isExponential { return d * c + stopSpeed }
        return pow(d * c * (2 - k) + pow(stopSpeed, 2 - k), 1 / (2 - k))
    }

    /// 从 v0 开始减速 t 秒后的速度
    public func speed(from v0: Double, after t: Double) -> Double {
        guard v0 > stopSpeed else { return 0 }
        if t >= duration(from: v0) { return stopSpeed }
        if isExponential { return v0 * exp(-c * t) }
        return pow(max(0, pow(v0, 1 - k) - c * (1 - k) * t), 1 / (1 - k))
    }

    /// 从 v0 开始减速 t 秒后走过的距离（超过总时长时返回总距离）
    public func distance(from v0: Double, after t: Double) -> Double {
        guard v0 > stopSpeed, t > 0 else { return 0 }
        let total = duration(from: v0)
        if t >= total { return distance(from: v0) }
        let v = speed(from: v0, after: t)
        if isExponential { return (v0 - v) / c }
        return (pow(v0, 2 - k) - pow(v, 2 - k)) / (c * (2 - k))
    }
}

// MARK: - 一段滚动动画

/// 一段一维的滚动动画：先匀速（相当于手指还在触控板上），再按摩擦减速到停（惯性）。
/// 总距离严格等于要求的距离——滚轮滚了几格就滚多远，惯性只决定“怎么停下来”。
public struct ScrollCurve: Sendable {
    public let distance: Double
    /// 匀速段
    public let linearSpeed: Double
    public let linearDuration: Double
    /// 惯性段
    public let friction: Friction?
    public let frictionStartSpeed: Double
    public let totalDuration: Double

    private var linearDistance: Double { linearSpeed * linearDuration }

    /// - distance: 要走的距离（> 0）
    /// - baseDuration: 不考虑惯性时走完这段距离的时间
    public init(distance: Double, baseDuration: Double, friction: Friction?) {
        let d = max(0, distance)
        self.distance = d
        let base = max(0.001, baseDuration)
        let v = d / base
        guard let f = friction, v > f.stopSpeed, d > 0 else {
            linearSpeed = v
            linearDuration = d > 0 ? base : 0
            self.friction = nil
            frictionStartSpeed = 0
            totalDuration = linearDuration
            return
        }
        let tail = f.distance(from: v)
        if tail >= d {
            // 惯性本身就够走完：全程减速
            let v0 = f.initialSpeed(forDistance: d)
            linearSpeed = v0
            linearDuration = 0
            frictionStartSpeed = v0
        } else {
            linearSpeed = v
            linearDuration = (d - tail) / v
            frictionStartSpeed = v
        }
        self.friction = f
        totalDuration = linearDuration + f.duration(from: frictionStartSpeed)
    }

    /// 只有惯性：从速度 v0 开始减速（拖动滚动松手后）
    public init(momentumFrom v0: Double, friction: Friction) {
        let d = friction.distance(from: v0)
        distance = d
        linearSpeed = v0
        linearDuration = 0
        self.friction = d > 0 ? friction : nil
        frictionStartSpeed = d > 0 ? v0 : 0
        totalDuration = d > 0 ? friction.duration(from: v0) : 0
    }

    /// t 秒时走过的距离（0…distance）
    public func position(at t: Double) -> Double {
        guard t > 0 else { return 0 }
        if t >= totalDuration { return distance }
        if t <= linearDuration { return min(distance, linearSpeed * t) }
        guard let friction else { return distance }
        return min(distance, linearDistance + friction.distance(from: frictionStartSpeed, after: t - linearDuration))
    }

    /// t 秒时是否已进入惯性段
    public func isCoasting(at t: Double) -> Bool { friction != nil && t > linearDuration }
}

// MARK: - 动画参数

/// 一次滚动动画的参数：不考虑惯性时的时长 + 惯性（nil 表示没有惯性）
public struct ScrollMotion: Equatable, Sendable {
    public var baseDuration: Double
    public var friction: Friction?

    public init(baseDuration: Double, friction: Friction?) {
        self.baseDuration = baseDuration
        self.friction = friction
    }
}

/// 滚动方式：普通 / 精确（按住修饰键慢慢挪）/ 快速（一格接近一屏）
public enum ScrollInputMode: Sendable { case normal, precise, fast }

/// 速度与动画的调校数值
public enum ScrollTuning {
    /// 两格之间超过这个间隔就不算“连续滚动”（不加速）
    public static let consecutiveInterval = 0.16
    /// 两格间隔小于这个值时加速到顶（再快就按斜率继续外推，最多到 2 倍）
    public static let fastestInterval = 0.015

    /// 滚动的快慢 0…2：0 = 慢慢一格一格滚，1 = 很快地连续滚
    public static func tickSpeed(interval: Double?) -> Double {
        guard let interval, interval < consecutiveInterval else { return 0 }
        let tps = 1 / max(interval, 0.001)
        let lo = 1 / consecutiveInterval, hi = 1 / fastestInterval
        return min(2, max(0, (tps - lo) / (hi - lo)))
    }

    /// 每一格滚多少像素
    /// - x: tickSpeed（0…2）
    /// - screenHeight: 快速滚动时按屏幕高度计算
    public static func pixelsPerTick(_ s: ScrollSettings, mode: ScrollInputMode, x: Double, screenHeight: Double) -> Double {
        let lo: Double, hi: Double
        var shape = 1.0
        switch mode {
        case .precise:
            (lo, hi) = (2, 26)
            shape = 2   // 慢滚时一直保持很小的步长
        case .fast:
            let h = max(400, screenHeight) * 0.85
            (lo, hi) = (h * 0.5, h * 1.4)
        case .normal:
            let table: [ScrollSettings.Speed: (Double, Double)]
            switch s.smoothness {
            case .off: table = [.low: (20, 48), .medium: (30, 64), .high: (40, 90)]
            case .low: table = [.low: (32, 90), .medium: (54, 120), .high: (90, 170)]
            case .regular: table = [.low: (36, 96), .medium: (60, 130), .high: (110, 190)]
            case .high: table = [.low: (60, 130), .medium: (90, 180), .high: (140, 250)]
            }
            var pair = table[s.speed] ?? table[.medium]!
            if s.precise {
                pair.0 = 12
                shape = 1.6
            }
            (lo, hi) = pair
        }
        let t = x <= 1 ? pow(max(0, x), shape) : 1 + (x - 1)   // 超过最快档后线性外推
        return lo + (hi - lo) * t
    }

    /// 动画参数；nil 表示不做动画（每格立即滚完）
    public static func motion(_ s: ScrollSettings, mode: ScrollInputMode, x: Double) -> ScrollMotion? {
        switch mode {
        case .fast:
            // 一格接近一屏，必须有动画，否则会看丢位置
            return ScrollMotion(baseDuration: 0.30, friction: Friction(coefficient: 30, exponent: 0.7, stopSpeed: 10))
        case .precise:
            guard s.smoothness != .off else { return nil }
            return ScrollMotion(baseDuration: 0.14, friction: Friction(coefficient: 24, exponent: 1, stopSpeed: 40))
        case .normal:
            switch s.smoothness {
            case .off:
                return nil
            case .low:
                return ScrollMotion(baseDuration: 0.10, friction: Friction(coefficient: 30, exponent: 1, stopSpeed: 40))
            case .regular:
                // 滚得越快，单格动画越短（跟手）
                let base = 0.16 - 0.05 * min(1, x)
                return ScrollMotion(baseDuration: base, friction: Friction(coefficient: 23, exponent: 1, stopSpeed: 30))
            case .high:
                return ScrollMotion(baseDuration: 0.22, friction: Friction(coefficient: 40, exponent: 0.7, stopSpeed: 30))
            }
        }
    }

    /// 拖动滚动松手后的惯性
    public static let dragMomentum = Friction(coefficient: 34, exponent: 0.7, stopSpeed: 30)
    /// 缩放动画（按住修饰键滚动）
    public static let zoomMotion = ScrollMotion(baseDuration: 0.16, friction: Friction(coefficient: 26, exponent: 1, stopSpeed: 0.05))
}

// MARK: - 连续滚动的节奏

/// 记录滚轮的节奏：两格之间的间隔（估算滚动快慢），以及连续“甩”了几下（连续快速甩动时逐步加速）
public struct TickTracker: Sendable {
    private var lastTime: Double?
    private var lastDirection = 0
    private var lastAxisVertical = true
    private var smoothedInterval: Double?
    /// 当前这一串连续滚动的格数
    private var burstTicks = 0
    /// 连续的快速甩动次数
    private(set) var swipes = 0
    private var lastBurstQualified = false

    public init() {}

    /// 两次甩动之间超过这个间隔就重新计数
    public static let swipeGap = 0.55
    /// 一串至少这么多格才算一次“甩动”
    public static let swipeMinTicks = 3

    /// 记录一格；返回 (tickSpeed 0…2, 连续甩动的加速倍数)
    public mutating func tick(direction: Int, vertical: Bool, now: Double) -> (speed: Double, boost: Double) {
        var interval: Double?
        if let last = lastTime, direction == lastDirection, vertical == lastAxisVertical {
            interval = now - last
        }
        let continuing = interval.map { $0 < ScrollTuning.consecutiveInterval } ?? false
        if continuing, let i = interval {
            smoothedInterval = smoothedInterval.map { $0 * 0.5 + i * 0.5 } ?? i
            burstTicks += 1
            if burstTicks == Self.swipeMinTicks && !lastBurstQualified {
                lastBurstQualified = true
                swipes += 1
            }
        } else {
            // 新的一串
            let withinSwipeGap = interval.map { $0 < Self.swipeGap } ?? false
            if !(withinSwipeGap && lastBurstQualified) { swipes = 0 }
            lastBurstQualified = false
            smoothedInterval = nil
            burstTicks = 1
        }
        lastTime = now
        lastDirection = direction
        lastAxisVertical = vertical
        let speed = ScrollTuning.tickSpeed(interval: continuing ? smoothedInterval : nil)
        // 第 3 次连续甩动开始加速，每次 ×1.35，最多 5 倍
        let boost = swipes >= 3 ? min(5, pow(1.35, Double(swipes - 2))) : 1
        return (speed, boost)
    }

    public mutating func reset() { self = TickTracker() }
}

// MARK: - 平滑滚动器

/// 一帧要发出去的滚动量和阶段
public struct ScrollFrame: Equatable, Sendable {
    /// 触控板的手势阶段（手指在板上）
    public enum Phase: Int64, Sendable { case none = 0, began = 1, changed = 2, ended = 4 }
    /// 惯性阶段（手指抬起后）
    public enum Momentum: Int64, Sendable { case none = 0, began = 1, changed = 2, ended = 3 }

    public var dx: Double
    public var dy: Double
    public var phase: Phase
    public var momentum: Momentum

    public init(dx: Double, dy: Double, phase: Phase = .none, momentum: Momentum = .none) {
        self.dx = dx
        self.dy = dy
        self.phase = phase
        self.momentum = momentum
    }
}

/// 把一格一格的滚轮输入变成逐帧的平滑滚动。两个方向各自一段动画，共用一套触控板阶段。
public final class SmoothScroller {
    /// 发送触控板阶段（开始 / 进行中 / 抬起 / 惯性）
    public var phases: Bool
    /// 允许进入惯性阶段（缩放手势没有惯性阶段）
    public var momentumPhase: Bool
    /// 最后一格之后多久算“手指抬起”
    public var liftDelay = 0.09

    private struct Axis {
        var curve: ScrollCurve
        var start: Double
        var delivered: Double
        var sign: Double
        func finished(at now: Double) -> Bool { now - start >= curve.totalDuration }
    }

    private enum State { case idle, gesture, momentum }

    private var x: Axis?
    private var y: Axis?
    private var state = State.idle
    private var pendingBegin = false
    private var pendingMomentumEnd = false
    private var momentumStarted = false
    private var lastInput = 0.0
    /// 拖动滚动：手动送出每一帧，不跑动画
    private var direct = false

    public init(phases: Bool, momentumPhase: Bool = true) {
        self.phases = phases
        self.momentumPhase = momentumPhase
    }

    /// 还有没跑完的动画或没结束的手势
    public var isActive: Bool { x != nil || y != nil || direct || state != .idle }
    public var isDirect: Bool { direct }

    /// 加一段滚动（有符号的像素）
    public func add(dx: Double, dy: Double, now: Double, motion: ScrollMotion) {
        if dx != 0 { x = extend(x, by: dx, now: now, motion: motion) }
        if dy != 0 { y = extend(y, by: dy, now: now, motion: motion) }
        lastInput = now
        beginGestureIfNeeded()
    }

    private func extend(_ axis: Axis?, by d: Double, now: Double, motion: ScrollMotion) -> Axis {
        let sign: Double = d < 0 ? -1 : 1
        var distance = abs(d)
        if let a = axis, a.sign == sign, !a.finished(at: now) {
            // 同方向：没走完的部分接着走
            distance += max(0, a.curve.distance - a.delivered)
        }
        // 反方向：直接丢掉剩下的部分（像手指按住页面后往回拨）
        let curve = ScrollCurve(distance: distance, baseDuration: motion.baseDuration, friction: motion.friction)
        return Axis(curve: curve, start: now, delivered: 0, sign: sign)
    }

    private func beginGestureIfNeeded() {
        guard phases else { return }
        switch state {
        case .idle:
            state = .gesture
            pendingBegin = true
        case .momentum:
            // 惯性中又滚了一下：先结束惯性，再开始新的手势（相当于手指重新按到触控板上）
            if momentumStarted { pendingMomentumEnd = true }
            state = .gesture
            pendingBegin = true
            momentumStarted = false
        case .gesture:
            break
        }
    }

    /// 计算这一帧要发出的事件
    public func step(now: Double) -> [ScrollFrame] {
        guard !direct else { return [] }
        var dx = 0.0, dy = 0.0
        var allDone = true
        var allCoasting = true
        advance(&x, now: now, delta: &dx, allDone: &allDone, allCoasting: &allCoasting)
        advance(&y, now: now, delta: &dy, allDone: &allDone, allCoasting: &allCoasting)
        let moved = dx != 0 || dy != 0

        guard phases else {
            return moved ? [ScrollFrame(dx: dx, dy: dy)] : []
        }

        var frames: [ScrollFrame] = []
        if pendingMomentumEnd {
            frames.append(ScrollFrame(dx: 0, dy: 0, momentum: .ended))
            pendingMomentumEnd = false
        }
        switch state {
        case .idle:
            if moved { frames.append(ScrollFrame(dx: dx, dy: dy)) }
        case .gesture:
            let phase: ScrollFrame.Phase = pendingBegin ? .began : .changed
            if moved || pendingBegin { frames.append(ScrollFrame(dx: dx, dy: dy, phase: phase)) }
            pendingBegin = false
            if allDone {
                frames.append(ScrollFrame(dx: 0, dy: 0, phase: .ended))
                state = .idle
            } else if momentumPhase && allCoasting && now - lastInput >= liftDelay {
                // 手指抬起，剩下的部分作为惯性送出
                frames.append(ScrollFrame(dx: 0, dy: 0, phase: .ended))
                state = .momentum
                momentumStarted = false
            }
        case .momentum:
            if moved {
                frames.append(ScrollFrame(dx: dx, dy: dy, momentum: momentumStarted ? .changed : .began))
                momentumStarted = true
            }
            if allDone {
                if momentumStarted { frames.append(ScrollFrame(dx: 0, dy: 0, momentum: .ended)) }
                state = .idle
                momentumStarted = false
            }
        }
        return frames
    }

    private func advance(_ axis: inout Axis?, now: Double, delta: inout Double, allDone: inout Bool, allCoasting: inout Bool) {
        guard var a = axis else { return }
        let t = now - a.start
        let pos = a.curve.position(at: t)
        let d = pos - a.delivered
        a.delivered = pos
        delta += a.sign * d
        if t < a.curve.totalDuration {
            allDone = false
            if !a.curve.isCoasting(at: t) { allCoasting = false }
            axis = a
        } else {
            axis = nil
        }
    }

    // MARK: 拖动滚动（逐次送出，松手后可带惯性）

    /// 开始拖动：结束正在进行的动画或惯性
    public func beginDirect(now: Double) -> [ScrollFrame] {
        let frames = stop(now: now)
        direct = true
        if phases {
            state = .gesture
            pendingBegin = true
        }
        return frames
    }

    public func directDelta(dx: Double, dy: Double) -> [ScrollFrame] {
        guard direct else { return [] }
        guard phases else { return dx == 0 && dy == 0 ? [] : [ScrollFrame(dx: dx, dy: dy)] }
        let phase: ScrollFrame.Phase = pendingBegin ? .began : .changed
        guard dx != 0 || dy != 0 || pendingBegin else { return [] }
        pendingBegin = false
        return [ScrollFrame(dx: dx, dy: dy, phase: phase)]
    }

    /// 松手：速度足够时进入惯性（由之后的 step 送出），否则直接结束
    public func endDirect(vx: Double, vy: Double, now: Double, friction: Friction?) -> [ScrollFrame] {
        guard direct else { return [] }
        direct = false
        var frames: [ScrollFrame] = []
        if phases {
            if pendingBegin {
                // 没有动过：不用发任何事件
                pendingBegin = false
                state = .idle
                return []
            }
            frames.append(ScrollFrame(dx: 0, dy: 0, phase: .ended))
        }
        if let friction {
            if abs(vx) > friction.stopSpeed * 4 {
                x = Axis(curve: ScrollCurve(momentumFrom: abs(vx), friction: friction), start: now, delivered: 0, sign: vx < 0 ? -1 : 1)
            }
            if abs(vy) > friction.stopSpeed * 4 {
                y = Axis(curve: ScrollCurve(momentumFrom: abs(vy), friction: friction), start: now, delivered: 0, sign: vy < 0 ? -1 : 1)
            }
        }
        if phases {
            if x != nil || y != nil {
                state = .momentum
                momentumStarted = false
            } else {
                state = .idle
            }
        }
        return frames
    }

    /// 立刻停下：结束手势 / 惯性（换成别的滚动方式、关闭功能时调用）
    public func stop(now: Double) -> [ScrollFrame] {
        x = nil
        y = nil
        direct = false
        var frames: [ScrollFrame] = []
        if phases {
            if pendingMomentumEnd { frames.append(ScrollFrame(dx: 0, dy: 0, momentum: .ended)) }
            switch state {
            case .gesture where !pendingBegin: frames.append(ScrollFrame(dx: 0, dy: 0, phase: .ended))
            case .momentum where momentumStarted: frames.append(ScrollFrame(dx: 0, dy: 0, momentum: .ended))
            default: break
            }
        }
        state = .idle
        pendingBegin = false
        pendingMomentumEnd = false
        momentumStarted = false
        return frames
    }
}
