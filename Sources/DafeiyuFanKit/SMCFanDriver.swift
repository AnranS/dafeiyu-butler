import Foundation

// 风扇控制的硬件层：在 SMCBus 上按芯片家族切手动、写目标转速、交还给 macOS。
//
// 各芯片的键和顺序来自 MIT 许可的两个项目记下的事实（代码为独立实现，许可证全文见 CREDITS.md）：
// - macos-smc-fan（Copyright (c) 2026 Alexander Goodkind）：Apple 芯片的模式键大小写要在运行时探测（M5 是 F%dmd，
//   M1–M4 是 F%dMd）；先直接写手动（M1、M5 可以），被固件拒绝（0x82）时写 Ftst=1、等 0.5 秒、每 0.1 秒重试切手动、
//   最多 10 秒（M3、M4）；交还时每台写模式 0、目标 0，全部交还后再把 Ftst 写回 0；F%dTg 写入偶尔回 0x87 但值已经生效。
// - Stats（Copyright (c) 2019 Serhiy Mytrovtsiy）：Intel 上用 F%dMd 和 FS! 强制位掩码，目标是 fpe2；
//   温度传感器的键：Apple 芯片 Tp*（性能核）、Te*（能效核）、Tg*（GPU），Intel TC*、TG*。
//
// 大肥鱼管家自己加的约束（参考 Fanito 公开的返工教训，没有使用它的代码）：
// - 只写整数转速，并且限制在 [最低, 最高] 之内：永远不低于最低转速；最低转速读不到或不合理时不接管；
// - 写完读回，和目标的差在 FanSafety.targetTolerance 之内才算收下（有的芯片存目标时会量化，不要求逐位相等）；
// - 先把所有风扇的目标算好、检查一遍再动硬件；中途任何一步失败都先交还给 macOS 再报错。

/// 风扇硬件：真机是 SMCFanDriver（IOKit），测试里同一个驱动跑在内存里的假 SMC 上
public protocol FanHardware: AnyObject {
    /// 风扇数量、范围、用哪种方式控制（只读，结果会缓存）
    func topology() throws -> FanTopology
    /// 每台风扇的实际 / 目标转速、范围、是不是手动（只读）
    func readFans() throws -> [FanReading]
    /// 切手动并写目标转速。返回真正写进去的整数目标（限制在范围内）。
    /// 失败时已经交还给 macOS，再抛 FanControlError。shouldAbort 返回 true 时尽快放弃（连接断了、要睡眠、要退出）
    func applyManual(_ targets: [FanTarget], shouldAbort: () -> Bool) throws -> [FanTarget]
    /// 交还给 macOS：一项失败也继续做完其余的，读回确认没有风扇还是手动，最后报第一个错误
    func restoreAuto() throws
    /// 最热的 CPU / GPU 温度（读不到时为 nil）
    func hottestTemperature() -> Double?
}

public final class SMCFanDriver: FanHardware {
    public let bus: SMCBus
    public let family: FanTopology.Family
    private let sleep: (TimeInterval) -> Void
    private let now: () -> TimeInterval
    private var cachedTopology: FanTopology?
    private var temperatureKeys: [SMCKey]?

    /// - Parameters:
    ///   - sleep / now：等待和单调时钟，测试里换成假的（解锁要等好几秒）
    public init(bus: SMCBus, family: FanTopology.Family = .current,
                sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.bus = bus
        self.family = family
        self.sleep = sleep
        self.now = now
    }

    // MARK: 只读

    public func topology() throws -> FanTopology {
        if let cachedTopology { return cachedTopology }
        guard let n = bus.number(.fanCount), n >= 1 else { throw FanControlError(.noFans) }
        var fans: [FanLimits] = []
        for i in 0..<min(Int(n), 10) {
            let type = (try? bus.read(.fan(i, "Tg")))?.type ?? ""
            fans.append(FanLimits(index: i, min: bus.number(.fan(i, "Mn")) ?? 0, max: bus.number(.fan(i, "Mx")) ?? 0, targetType: type))
        }
        var modeKey: FanTopology.ModeKey?
        switch family {
        case .appleSilicon:
            // 先试小写（M5 起），再试大写（M1–M4）
            if bus.exists(.fan(0, FanTopology.ModeKey.lower.rawValue)) {
                modeKey = .lower
            } else if bus.exists(.fan(0, FanTopology.ModeKey.upper.rawValue)) {
                modeKey = .upper
            }
        case .intel:
            if bus.exists(.fan(0, FanTopology.ModeKey.upper.rawValue)) { modeKey = .upper }
        }
        let t = FanTopology(family: family, fans: fans, modeKey: modeKey,
                            hasForceTest: family == .appleSilicon && bus.exists(.forceTest),
                            hasForceMask: family == .intel && bus.exists(.legacyForceMask))
        cachedTopology = t
        return t
    }

    public func readFans() throws -> [FanReading] {
        let t = try topology()
        return t.fans.map { f in
            FanReading(index: f.index, actual: bus.number(.fan(f.index, "Ac")) ?? 0, target: bus.number(.fan(f.index, "Tg")),
                       min: f.min, max: f.max, manual: manualState(f.index, t))
        }
    }

    /// 这台风扇是不是手动：模式键读到 1，或者（Intel）FS! 里这一位是 1。读不到时为 nil
    func manualState(_ index: Int, _ t: FanTopology) -> Bool? {
        if let mk = t.modeKey, let v = bus.number(.fan(index, mk.rawValue)) {
            if v == 1 { return true }
            if !t.hasForceMask { return false }
        }
        if t.hasForceMask, let mask = bus.number(.legacyForceMask) {
            return UInt32(mask) & (1 << UInt32(index)) != 0
        }
        return t.modeKey == nil ? nil : false
    }

    public func hottestTemperature() -> Double? {
        if temperatureKeys == nil { temperatureKeys = discoverTemperatureKeys() }
        return temperatureKeys?.compactMap { bus.number($0) }.filter(FanSafety.plausible).max()
    }

    /// 枚举一次所有键，挑出 CPU、GPU 的温度传感器（只保留现在读数合理的，最多 48 个）
    private func discoverTemperatureKeys() -> [SMCKey] {
        let prefixes = family == .appleSilicon ? ["Tp", "Te", "Tg"] : ["TC", "TG"]
        guard let count = try? bus.keyCount() else { return [] }
        var found: [SMCKey] = []
        for i in 0..<min(count, 6000) {
            guard let key = try? bus.key(at: i), prefixes.contains(String(key.name.prefix(2))) else { continue }
            if let v = bus.number(key), FanSafety.plausible(v) { found.append(key) }
            if found.count >= 48 { break }
        }
        return found
    }

    // MARK: 写

    public func applyManual(_ targets: [FanTarget], shouldAbort: () -> Bool) throws -> [FanTarget] {
        let t = try topology()
        // 先全部算好、检查一遍：有一台不对就一台都不写
        var plan: [(limits: FanLimits, rpm: Int)] = []
        for request in targets.sorted(by: { $0.fan < $1.fan }) {
            guard let f = t.limits(request.fan), !plan.contains(where: { $0.limits.index == request.fan }) else {
                throw FanControlError(.badRequest, fan: request.fan)
            }
            guard f.isUsable, let rpm = FanMath.clampTarget(Double(request.rpm), limits: f) else {
                throw FanControlError(.invalidRange, fan: f.index, detail: "\(f.min)-\(f.max)")
            }
            guard f.targetType == "flt " || f.targetType == "fpe2" else {
                throw FanControlError(.unsupportedType, fan: f.index, detail: "Tg \(f.targetType)")
            }
            plan.append((f, rpm))
        }
        guard !plan.isEmpty else { throw FanControlError(.badRequest) }
        do {
            for step in plan {
                if shouldAbort() { throw FanControlError(.aborted, fan: step.limits.index) }
                try enterManual(step.limits.index, t, shouldAbort: shouldAbort)
                try writeTarget(step.limits, step.rpm, shouldAbort: shouldAbort)
            }
        } catch {
            try? restoreAuto()
            throw FanControlError(error)
        }
        return plan.map { FanTarget(fan: $0.limits.index, rpm: $0.rpm) }
    }

    private func writeUnsigned(_ key: SMCKey, _ value: UInt32) throws {
        let current = try bus.read(key)
        do {
            try bus.write(key, SMCCodec.encodeUnsigned(value, size: current.bytes.count))
        } catch {
            throw FanControlError(error, key: key.name)
        }
    }

    private func enterManual(_ index: Int, _ t: FanTopology, shouldAbort: () -> Bool) throws {
        switch t.family {
        case .appleSilicon:
            guard let mk = t.modeKey else { throw FanControlError(.modeRejected, fan: index, detail: "no mode key") }
            let key = SMCKey.fan(index, mk.rawValue)
            if bus.number(key) == 1 { return }
            // 1. 直接切（M1、M5 上可以）
            let direct = Result { try writeUnsigned(key, 1) }
            if case .success = direct, bus.number(key) == 1 { return }
            // 2. 被拒（M3、M4 的 thermalmonitord 占着，模式读出来是 3）：写 Ftst=1，等它让出来，再反复重试
            guard t.hasForceTest else {
                if case .failure(let e) = direct { throw FanControlError(.modeRejected, fan: index, detail: FanControlError(e).detail) }
                throw FanControlError(.modeNotConfirmed, fan: index)
            }
            if bus.number(.forceTest) != 1 {
                try writeUnsigned(.forceTest, 1)
                sleep(FanSafety.unlockSettle)
            }
            let deadline = now() + FanSafety.unlockTimeout
            while true {
                if shouldAbort() { throw FanControlError(.aborted, fan: index) }
                if (try? writeUnsigned(key, 1)) != nil, bus.number(key) == 1 { return }
                if now() >= deadline { throw FanControlError(.unlockTimeout, fan: index) }
                sleep(FanSafety.unlockRetryInterval)
            }
        case .intel:
            guard t.modeKey != nil || t.hasForceMask else { throw FanControlError(.modeRejected, fan: index, detail: "no mode key") }
            if let mk = t.modeKey { try writeUnsigned(.fan(index, mk.rawValue), 1) }
            if t.hasForceMask {
                let mask = UInt32(bus.number(.legacyForceMask) ?? 0)
                let wanted = mask | (1 << UInt32(index))
                if wanted != mask { try writeUnsigned(.legacyForceMask, wanted) }
            }
            guard manualState(index, t) == true else { throw FanControlError(.modeNotConfirmed, fan: index) }
        }
    }

    private func writeTarget(_ f: FanLimits, _ rpm: Int, shouldAbort: () -> Bool) throws {
        let key = SMCKey.fan(f.index, "Tg")
        let bytes = try SMCCodec.encodeRPM(rpm, as: f.targetType, size: f.targetType == "fpe2" ? 2 : 4, key: key.name)
        do {
            try bus.write(key, bytes)
        } catch SMCError.firmware(0x87) {
            // macos-smc-fan 记下的现象：F%dTg 偶尔回“大小不符”（0x87），但值已经生效——交给下面的读回来判断
        } catch {
            throw FanControlError(error, fan: f.index, key: key.name)
        }
        // 读回：SMC 可能稍后才生效；差在容差内才算收下
        let deadline = now() + FanSafety.readbackTimeout
        var last: Double?
        while true {
            last = bus.number(key)
            if let v = last, FanMath.confirms(v, target: rpm) { return }
            if now() >= deadline || shouldAbort() { break }
            sleep(FanSafety.readbackInterval)
        }
        throw FanControlError(.targetNotConfirmed, fan: f.index, detail: "want \(rpm) read \(last.map { "\($0)" } ?? "nil")")
    }

    public func restoreAuto() throws {
        let t = try topology()
        var firstError: Error?
        func attempt(_ body: () throws -> Void) {
            do { try body() } catch { if firstError == nil { firstError = error } }
        }
        switch t.family {
        case .appleSilicon:
            // 只动现在是手动（或读不出来）的风扇：已经是 0 / 3（系统在管）的不写，写了也会被固件拒绝
            for f in t.fans where manualState(f.index, t) != false {
                if let mk = t.modeKey { attempt { try writeUnsigned(.fan(f.index, mk.rawValue), 0) } }
                if f.targetType == "flt " || f.targetType == "fpe2" {
                    attempt { try bus.write(.fan(f.index, "Tg"), SMCCodec.encodeRPM(0, as: f.targetType, size: f.targetType == "fpe2" ? 2 : 4)) }
                }
            }
            // 全部交还后才把 Ftst 写回 0，thermalmonitord 接着管（模式回到 3）
            if t.hasForceTest, bus.number(.forceTest) == 1 { attempt { try writeUnsigned(.forceTest, 0) } }
        case .intel:
            if let mk = t.modeKey {
                for f in t.fans where bus.number(.fan(f.index, mk.rawValue)) != 0 {
                    attempt { try writeUnsigned(.fan(f.index, mk.rawValue), 0) }
                }
            }
            if t.hasForceMask, let raw = bus.number(.legacyForceMask) {
                let ours = t.fans.reduce(UInt32(0)) { $0 | (1 << UInt32($1.index)) }
                let mask = UInt32(raw)
                if mask & ours != 0 { attempt { try writeUnsigned(.legacyForceMask, mask & ~ours) } }
            }
        }
        // 读回确认：不能还有风扇是手动
        for f in t.fans where manualState(f.index, t) == true {
            if firstError == nil { firstError = FanControlError(.handBackFailed, fan: f.index) }
        }
        if let firstError { throw FanControlError(firstError) }
    }
}
