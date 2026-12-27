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
    private var temperatureKeys: [SMCKey] = []
    private var nextTemperatureProbe: TimeInterval = -.infinity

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
        var probeError: Error?
        let result = try probeTopology(probeError: &probeError)
        if let probeError { throw probeError }
        return result
    }

    /// 接管要求完整探测。交还时仍要尽量释放能读写的控制键，并让服务重试未确认的部分。
    private func probeTopology(probeError: inout Error?) throws -> FanTopology {
        if let cachedTopology { return cachedTopology }
        guard let raw = bus.number(.fanCount), let n = Int(exactly: raw), (1...10).contains(n) else {
            throw FanControlError(.noFans)
        }
        var fans: [FanLimits] = []
        for i in 0..<n {
            let type = (try? bus.read(.fan(i, "Tg")))?.type ?? ""
            fans.append(FanLimits(index: i, min: bus.number(.fan(i, "Mn")) ?? 0, max: bus.number(.fan(i, "Mx")) ?? 0, targetType: type))
        }
        // 只有固件明确返回「键不存在」才允许切换到另一种控制方式。
        // I/O 暂时失败时保留错误，尤其不能误认为 Intel 只有 FS! 或没有 FS!。
        func present(_ key: SMCKey) -> Bool {
            do {
                guard try !bus.read(key).bytes.isEmpty else { throw SMCError.sizeMismatch(key.name) }
                return true
            } catch SMCError.keyNotFound { return false }
            catch {
                if probeError == nil { probeError = error }
                return false
            }
        }
        // 第一台风扇的键暂时不可读，也要能释放其余风扇。
        let candidates: [FanTopology.ModeKey] = family == .appleSilicon ? [.lower, .upper] : [.upper]
        let modeKey = candidates.first { mode in
            fans.contains { present(.fan($0.index, mode.rawValue)) }
        }
        let t = FanTopology(family: family, fans: fans, modeKey: modeKey,
                            hasForceTest: family == .appleSilicon && present(.forceTest),
                            hasForceMask: family == .intel && present(.legacyForceMask))
        if probeError == nil, modeKey != nil, fans.allSatisfy({ $0.isUsable && !$0.targetType.isEmpty }) {
            cachedTopology = t
        }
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
        var unknown = t.modeKey == nil && !t.hasForceMask
        if let mk = t.modeKey {
            switch bus.number(.fan(index, mk.rawValue)) {
            case 1: return true
            case 0: break
            case 3 where t.family == .appleSilicon: break // thermalmonitord
            default: unknown = true
            }
        }
        if t.hasForceMask {
            guard let mask = forceMask else { return nil }
            if mask & (1 << index) != 0 { return true }
        }
        return unknown ? nil : false
    }

    private var forceMask: UInt32? {
        bus.number(.legacyForceMask).flatMap { UInt32(exactly: $0) }
    }

    public func hottestTemperature() -> Double? {
        if now() >= nextTemperatureProbe { discoverTemperatureKeys() }
        let hottest = temperatureKeys.compactMap { bus.number($0) }.filter(FanSafety.plausible).max()
        if hottest == nil, nextTemperatureProbe == .infinity { nextTemperatureProbe = now() + 5 }
        return hottest
    }

    /// 只缓存键名，读数每次单独校验。部分机型仅 GPU 键就超过 48 个，CPU 键排在后面。
    /// 枚举不完整时保留已找到的键，限频重探，避免每次心跳都扫描整张表。
    private func discoverTemperatureKeys() {
        nextTemperatureProbe = now() + 5
        let prefixes = family == .appleSilicon ? ["Tp", "Te", "Tg"] : ["TC", "TG"]
        guard let count = try? bus.keyCount(), count > 0 else { return }
        var found: [SMCKey] = []
        var complete = true
        for i in 0..<min(count, 6000) {
            guard let key = try? bus.key(at: i) else { complete = false; continue }
            if prefixes.contains(String(key.name.prefix(2))) { found.append(key) }
        }
        if complete, !found.isEmpty {
            temperatureKeys = found
            nextTemperatureProbe = .infinity
        } else {
            temperatureKeys = Array(Set(temperatureKeys + found))
        }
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
                if shouldAbort() { throw FanControlError(.aborted, fan: step.limits.index) }
                try writeTarget(step.limits, step.rpm, shouldAbort: shouldAbort)
                guard manualState(step.limits.index, t) == true else {
                    throw FanControlError(.modeNotConfirmed, fan: step.limits.index, detail: "after Tg")
                }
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

    /// 写入被接受后，固件可能暂时仍返回旧值。只轮询模式，不重复写，不用目标转速推断已接管。
    private func waitForManual(_ index: Int, _ t: FanTopology, shouldAbort: () -> Bool) throws -> Bool {
        let deadline = now() + FanSafety.readbackTimeout
        let attempts = Int(ceil(FanSafety.readbackTimeout / FanSafety.readbackInterval))
        // 写入已发出。取消时也要等它生效或超时，防止把旧的自动模式误当成回滚成功。
        var cancelled = false
        for attempt in 0...attempts {
            cancelled = cancelled || shouldAbort()
            let confirmed = manualState(index, t) == true
            let remaining = deadline - now()
            if confirmed || remaining <= 0 || attempt == attempts {
                if cancelled { throw FanControlError(.aborted, fan: index) }
                return confirmed
            }
            sleep(min(FanSafety.readbackInterval, remaining))
        }
        return false
    }

    private func enterManual(_ index: Int, _ t: FanTopology, shouldAbort: () -> Bool) throws {
        switch t.family {
        case .appleSilicon:
            guard let mk = t.modeKey else { throw FanControlError(.modeRejected, fan: index, detail: "no mode key") }
            let key = SMCKey.fan(index, mk.rawValue)
            if bus.number(key) == 1 { return }
            // 1. 直接切（M1、M5 上可以）
            let direct = Result { try writeUnsigned(key, 1) }
            if case .success = direct, try waitForManual(index, t, shouldAbort: shouldAbort) { return }
            // 2. 被拒（M3、M4 的 thermalmonitord 占着，模式读出来是 3）：写 Ftst=1，等它让出来，再反复重试
            guard t.hasForceTest else {
                if case .failure(let e) = direct { throw FanControlError(.modeRejected, fan: index, detail: FanControlError(e).detail) }
                let readback = bus.number(key).map { String(describing: $0) } ?? "nil"
                throw FanControlError(.modeNotConfirmed, fan: index, detail: "\(key.name)=\(readback)")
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
                guard let mask = forceMask else { throw FanControlError(.writeFailed, fan: index, detail: "FS! read") }
                let wanted = mask | (1 << UInt32(index))
                if wanted != mask { try writeUnsigned(.legacyForceMask, wanted) }
            }
            guard try waitForManual(index, t, shouldAbort: shouldAbort) else {
                throw FanControlError(.modeNotConfirmed, fan: index)
            }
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
        var firstError: Error?
        let t = try probeTopology(probeError: &firstError)
        func attempt(_ body: () throws -> Void) {
            do { try body() } catch { if firstError == nil { firstError = error } }
        }
        switch t.family {
        case .appleSilicon:
            // 只动现在是手动（或读不出来）的风扇：已经是 0 / 3（系统在管）的不写，写了也会被固件拒绝
            for f in t.fans where manualState(f.index, t) != false {
                guard let mk = t.modeKey else { continue }
                attempt { try writeUnsigned(.fan(f.index, mk.rawValue), 0) }
                // 未确认已退出手动时，绝不把仍在生效的目标转速清零。
                guard manualState(f.index, t) == false else { continue }
                if f.targetType == "flt " || f.targetType == "fpe2" {
                    attempt { try bus.write(.fan(f.index, "Tg"), SMCCodec.encodeRPM(0, as: f.targetType, size: f.targetType == "fpe2" ? 2 : 4)) }
                }
            }
            // 全部交还后才把 Ftst 写回 0，thermalmonitord 接着管（模式回到 3）
            if t.hasForceTest, bus.number(.forceTest) != 0 {
                attempt { try writeUnsigned(.forceTest, 0) }
                if bus.number(.forceTest) != 0, firstError == nil {
                    firstError = FanControlError(.handBackFailed, detail: "Ftst")
                }
            }
        case .intel:
            if let mk = t.modeKey {
                for f in t.fans where bus.number(.fan(f.index, mk.rawValue)) != 0 {
                    attempt { try writeUnsigned(.fan(f.index, mk.rawValue), 0) }
                }
            }
            if t.hasForceMask, let mask = forceMask {
                let ours = t.fans.reduce(UInt32(0)) { $0 | (1 << UInt32($1.index)) }
                if mask & ours != 0 { attempt { try writeUnsigned(.legacyForceMask, mask & ~ours) } }
            }
        }
        // 必须每台都明确读到系统模式，未知也要保留记号、由服务重试。
        for f in t.fans where manualState(f.index, t) != false {
            if firstError == nil { firstError = FanControlError(.handBackFailed, fan: f.index) }
        }
        if let firstError { throw FanControlError(firstError) }
    }
}
