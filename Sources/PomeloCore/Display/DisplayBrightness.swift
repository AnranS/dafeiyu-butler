import CoreGraphics
import Foundation
import IOKit

// 显示器亮度：
// - MacBook 内建屏、Studio Display 等苹果显示器：系统的 DisplayServices 接口（和亮度键同一条路）
// - 外接显示器：DDC/CI（显示器自带的控制协议；Apple 芯片上通过 IOAVService 收发 I2C）
// - 两者都不行：软件调暗（按比例压低 gamma 曲线，只能调暗不能调亮）
// 私有接口都在运行时查找，找不到就退回下一种方式，不会崩溃。
// DDC 的报文格式和时序参考了 MonitorControl（MIT）的 Arm64DDC 实现，代码为独立编写。

public enum BrightnessMethod: String, Codable, Sendable {
    /// 系统接口（内建屏 / 苹果显示器）
    case system
    /// 显示器硬件亮度（DDC/CI）
    case ddc
    /// 软件调暗
    case software

    public var title: String {
        switch self {
        case .system: return L("系统")
        case .ddc: return L("硬件（DDC）")
        case .software: return L("软件调暗")
        }
    }
}

public struct DisplayDevice: Identifiable, Hashable, Codable, Sendable {
    public var id: CGDirectDisplayID
    public var name: String
    public var isBuiltin: Bool
    public var isMain: Bool
    public var vendor: UInt32
    public var model: UInt32
    public var serial: UInt32
    /// 像素尺寸（旋转后的方向）
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refreshRate: Double
    public var rotation: Double
    public var method: BrightnessMethod
    /// 支持调对比度（DDC）
    public var supportsContrast: Bool

    public var resolutionText: String {
        var s = "\(pixelWidth) × \(pixelHeight)"
        if refreshRate > 0 { s += " · \(Int(refreshRate.rounded())) Hz" }
        if rotation != 0 { s += L(" · 旋转 \(Int(rotation))°") }
        return s
    }
}

// MARK: - DDC 报文（纯计算，便于单测）

public enum DDCPacket {
    /// 显示器的 I2C 地址（7 位）和数据地址
    public static let chipAddress: UInt32 = 0x37
    public static let dataAddress: UInt32 = 0x51

    // 常用 VCP 编号
    public static let brightness: UInt8 = 0x10
    public static let contrast: UInt8 = 0x12
    public static let volume: UInt8 = 0x62

    static func checksum(_ seed: UInt8, _ bytes: ArraySlice<UInt8>) -> UInt8 { bytes.reduce(seed, ^) }

    /// 读取某项设置（Get VCP Feature）：[0x82, 0x01, code, 校验]
    public static func get(_ code: UInt8) -> [UInt8] {
        var p: [UInt8] = [0x82, 0x01, code, 0]
        p[3] = checksum(0x6E, p[0..<3])
        return p
    }

    /// 修改某项设置（Set VCP Feature）：[0x84, 0x03, code, 高位, 低位, 校验]
    public static func set(_ code: UInt8, _ value: UInt16) -> [UInt8] {
        var p: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF), 0]
        p[5] = checksum(0x6E ^ 0x51, p[0..<5])
        return p
    }

    /// 解析读取的回复（11 字节）；校验不过、不支持或不是这一项时返回 nil
    public static func parse(_ reply: [UInt8], code: UInt8) -> (current: Int, max: Int)? {
        guard reply.count == 11, checksum(0x50, reply[0..<10]) == reply[10],
              reply[2] == 0x02, reply[3] == 0x00, reply[4] == code else { return nil }
        let max = Int(reply[6]) << 8 | Int(reply[7])
        let current = Int(reply[8]) << 8 | Int(reply[9])
        guard max > 0 else { return nil }
        return (min(current, max), max)
    }
}

// MARK: - 私有接口

private enum PrivateAPI {
    typealias AVCreate = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    typealias AVReadI2C = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    typealias AVWriteI2C = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    typealias InfoDictionary = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
    typealias DSGet = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias DSSet = @convention(c) (CGDirectDisplayID, Float) -> Int32
    typealias DSCan = @convention(c) (CGDirectDisplayID) -> Bool

    static let iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
    static let coreDisplay = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_NOW)
    static let displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)

    static func sym<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, _ type: T.Type) -> T? {
        guard let handle, let p = dlsym(handle, name) else { return nil }
        return unsafeBitCast(p, to: type)
    }

    static let avCreate = sym(iokit, "IOAVServiceCreateWithService", AVCreate.self)
    static let avRead = sym(iokit, "IOAVServiceReadI2C", AVReadI2C.self)
    static let avWrite = sym(iokit, "IOAVServiceWriteI2C", AVWriteI2C.self)
    static let infoDictionary = sym(coreDisplay, "CoreDisplay_DisplayCreateInfoDictionary", InfoDictionary.self)
    static let dsGet = sym(displayServices, "DisplayServicesGetBrightness", DSGet.self)
    static let dsSet = sym(displayServices, "DisplayServicesSetBrightness", DSSet.self)
    static let dsCan = sym(displayServices, "DisplayServicesCanChangeBrightness", DSCan.self)

    static func info(_ id: CGDirectDisplayID) -> [String: Any] {
        (infoDictionary?(id)?.takeRetainedValue() as? [String: Any]) ?? [:]
    }
}

// MARK: - DDC 通道

/// 一台外接显示器的 DDC 通道。I2C 收发很慢（每次几十毫秒），所有操作都在自己的串行队列上做。
final class DDCChannel: @unchecked Sendable {
    let service: CFTypeRef
    let queue: DispatchQueue
    /// 各 VCP 的最大值（读一次后缓存；任何线程都可以读，不用等 DDC 队列）
    private let lock = NSLock()
    private var maxValues: [UInt8: Int] = [:]

    init(service: CFTypeRef, label: String) {
        self.service = service
        queue = DispatchQueue(label: "pomelo.ddc.\(label)", qos: .userInitiated)
    }

    /// 读取（在 queue 上调用）
    func read(_ code: UInt8) -> (current: Int, max: Int)? {
        guard let write = PrivateAPI.avWrite, let readI2C = PrivateAPI.avRead else { return nil }
        var send = DDCPacket.get(code)
        for attempt in 0..<5 {
            if attempt > 0 { usleep(20_000) }
            var wrote = false
            for _ in 0..<2 {
                usleep(10_000)
                if write(service, DDCPacket.chipAddress, DDCPacket.dataAddress, &send, UInt32(send.count)) == kIOReturnSuccess { wrote = true }
            }
            guard wrote else { continue }
            usleep(50_000)
            var reply = [UInt8](repeating: 0, count: 11)
            guard readI2C(service, DDCPacket.chipAddress, 0, &reply, UInt32(reply.count)) == kIOReturnSuccess else { continue }
            if let r = DDCPacket.parse(reply, code: code) {
                lock.withLock { maxValues[code] = r.max }
                return r
            }
        }
        return nil
    }

    /// 写入（在 queue 上调用）；不等回复
    @discardableResult
    func write(_ code: UInt8, _ value: Int) -> Bool {
        guard let write = PrivateAPI.avWrite else { return false }
        var send = DDCPacket.set(code, UInt16(clamping: value))
        var ok = false
        for _ in 0..<2 {
            usleep(10_000)
            if write(service, DDCPacket.chipAddress, DDCPacket.dataAddress, &send, UInt32(send.count)) == kIOReturnSuccess { ok = true }
        }
        return ok
    }

    func cachedMax(_ code: UInt8) -> Int? { lock.withLock { maxValues[code] } }
}

// MARK: - 软件调暗

/// 按比例压低 gamma 曲线来调暗（不改硬件，退出大肥鱼管家后系统会自动恢复）
enum GammaDimmer {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var baselines: [CGDirectDisplayID: ([CGGammaValue], [CGGammaValue], [CGGammaValue])] = [:]
    nonisolated(unsafe) private static var levels: [CGDirectDisplayID: Double] = [:]

    static func level(_ id: CGDirectDisplayID) -> Double { lock.withLock { levels[id] ?? 1 } }

    /// level：1 = 原样，越小越暗（最低 0.1）
    static func apply(_ id: CGDirectDisplayID, level: Double) {
        let level = min(1, max(0.1, level))
        lock.lock()
        defer { lock.unlock() }
        if level >= 0.999 {
            levels[id] = nil
            baselines[id] = nil
            if levels.isEmpty { CGDisplayRestoreColorSyncSettings() } else { restoreOne(id) }
            return
        }
        if baselines[id] == nil {
            let capacity = Int(CGDisplayGammaTableCapacity(id))
            guard capacity > 0 else { return }
            var r = [CGGammaValue](repeating: 0, count: capacity), g = r, b = r
            var count: UInt32 = 0
            guard CGGetDisplayTransferByTable(id, UInt32(capacity), &r, &g, &b, &count) == .success, count > 0 else { return }
            baselines[id] = (Array(r.prefix(Int(count))), Array(g.prefix(Int(count))), Array(b.prefix(Int(count))))
        }
        guard let (r, g, b) = baselines[id] else { return }
        let scale = CGGammaValue(level)
        let sr = r.map { $0 * scale }, sg = g.map { $0 * scale }, sb = b.map { $0 * scale }
        CGSetDisplayTransferByTable(id, UInt32(sr.count), sr, sg, sb)
        levels[id] = level
    }

    private static func restoreOne(_ id: CGDirectDisplayID) {
        // 只恢复这一台：系统没有单独恢复的接口，先全部恢复，再把其他显示器的调暗重新应用
        CGDisplayRestoreColorSyncSettings()
        for (other, l) in levels where other != id {
            if let (r, g, b) = baselines[other] {
                let s = CGGammaValue(l)
                CGSetDisplayTransferByTable(other, UInt32(r.count), r.map { $0 * s }, g.map { $0 * s }, b.map { $0 * s })
            }
        }
    }

    static func restoreAll() {
        lock.withLock {
            levels.removeAll()
            baselines.removeAll()
        }
        CGDisplayRestoreColorSyncSettings()
    }
}

// MARK: - 亮度服务

/// 列出显示器、读取和设置亮度。线程安全；DDC 的读写在每台显示器自己的队列上进行。
public final class DisplayBrightnessService: @unchecked Sendable {
    public static let shared = DisplayBrightnessService()

    private let lock = NSLock()
    private var channels: [CGDirectDisplayID: DDCChannel] = [:]
    private var devices: [DisplayDevice] = []
    /// 拖动滑块时只发最新的值
    private var pending: [CGDirectDisplayID: Int] = [:]
    private var writing: Set<CGDirectDisplayID> = []

    public init() {}

    /// DDC / 系统接口是否可用（Intel Mac 上没有 IOAVService，外接显示器只能软件调暗）
    public static var ddcAvailable: Bool { PrivateAPI.avCreate != nil && PrivateAPI.avWrite != nil && PrivateAPI.avRead != nil }

    // MARK: 列出显示器

    /// 重新列出显示器并匹配 DDC 通道（插拔显示器后调用）。会对外接显示器各读一次亮度确认 DDC 能用（约 0.1–0.3 秒）
    @discardableResult
    public func refresh() -> [DisplayDevice] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(32, &ids, &count)
        let online = ids.prefix(Int(count)).filter { id in
            // 镜像显示时只保留主屏
            CGDisplayIsInMirrorSet(id) == 0 || CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay
        }
        let services = Self.ddcAvailable ? Self.discoverAVServices() : []
        let candidates = online.map { id -> DisplayMatchCandidate in
            let info = PrivateAPI.info(id)
            return DisplayMatchCandidate(id: id, location: info["IODisplayLocation"] as? String,
                                         vendor: Int(CGDisplayVendorNumber(id)), model: Int(CGDisplayModelNumber(id)),
                                         serial: Int(CGDisplaySerialNumber(id)), name: Self.productName(info))
        }
        let matches = DisplayMatching.match(displays: candidates, services: services.map(\.key))

        var newChannels: [CGDirectDisplayID: DDCChannel] = [:]
        var result: [DisplayDevice] = []
        for c in candidates {
            let id = c.id
            let builtin = CGDisplayIsBuiltin(id) != 0
            var method = BrightnessMethod.software
            var contrast = false
            if let can = PrivateAPI.dsCan, PrivateAPI.dsGet != nil, can(id) {
                method = .system
            } else if !builtin, let index = matches[id] {
                // 用这次新发现的服务建通道（插拔后旧的会失效），并确认真的能读到亮度
                let channel = DDCChannel(service: services[index].service, label: "\(id)")
                let probe = channel.queue.sync { channel.read(DDCPacket.brightness) }
                if probe != nil {
                    method = .ddc
                    newChannels[id] = channel
                    contrast = channel.queue.sync { channel.read(DDCPacket.contrast) } != nil
                }
            }
            let mode = CGDisplayCopyDisplayMode(id)
            let rotation = CGDisplayRotation(id)
            // 显示模式给出的尺寸已经是旋转后的方向
            let w = mode?.pixelWidth ?? Int(CGDisplayPixelsWide(id)), h = mode?.pixelHeight ?? Int(CGDisplayPixelsHigh(id))
            result.append(DisplayDevice(
                id: id, name: c.name ?? (builtin ? L("内建显示器") : L("显示器 \(id)")), isBuiltin: builtin,
                isMain: CGDisplayIsMain(id) != 0, vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id),
                serial: CGDisplaySerialNumber(id), pixelWidth: w, pixelHeight: h, refreshRate: mode?.refreshRate ?? 0,
                rotation: rotation, method: method, supportsContrast: contrast))
        }
        result.sort { ($0.isMain ? 0 : 1, $0.id) < ($1.isMain ? 0 : 1, $1.id) }
        lock.withLock {
            channels = newChannels
            devices = result
        }
        return result
    }

    public var currentDevices: [DisplayDevice] { lock.withLock { devices } }

    // MARK: 亮度

    /// 当前亮度 0…1（DDC 会真的去读显示器，可能要 0.1 秒以上；不要在主线程调用）
    public func brightness(of id: CGDirectDisplayID) -> Double? {
        guard let device = device(id) else { return nil }
        switch device.method {
        case .system:
            var v: Float = 0
            guard let get = PrivateAPI.dsGet, get(id, &v) == 0 else { return nil }
            return Double(v)
        case .ddc:
            guard let ch = channel(id) else { return nil }
            return ch.queue.sync { ch.read(DDCPacket.brightness) }.map { Double($0.current) / Double($0.max) }
        case .software:
            return (GammaDimmer.level(id) - 0.1) / 0.9
        }
    }

    /// 设置亮度 0…1。DDC 是异步的：连续调用时只把最新的值写给显示器
    public func setBrightness(_ value: Double, of id: CGDirectDisplayID) {
        let value = min(1, max(0, value))
        guard let device = device(id) else { return }
        switch device.method {
        case .system:
            _ = PrivateAPI.dsSet?(id, Float(value))
        case .software:
            GammaDimmer.apply(id, level: 0.1 + 0.9 * value)
        case .ddc:
            guard let ch = channel(id) else { return }
            let target = Int((value * Double(ch.cachedMax(DDCPacket.brightness) ?? 100)).rounded())
            enqueueWrite(target, channel: ch, id: id)
        }
    }

    /// 同步设置并读回确认（命令行用）
    public func setBrightnessAndWait(_ value: Double, of id: CGDirectDisplayID) -> Double? {
        setBrightness(value, of: id)
        if let ch = channel(id) {
            ch.queue.sync {}   // 等排队的写入完成
            usleep(80_000)
        }
        return brightness(of: id)
    }

    // MARK: 对比度（DDC）

    public func contrast(of id: CGDirectDisplayID) -> Double? {
        guard let ch = channel(id) else { return nil }
        return ch.queue.sync { ch.read(DDCPacket.contrast) }.map { Double($0.current) / Double($0.max) }
    }

    public func setContrast(_ value: Double, of id: CGDirectDisplayID) {
        guard let ch = channel(id) else { return }
        let max = ch.cachedMax(DDCPacket.contrast) ?? 100
        let v = Int((min(1, Swift.max(0, value)) * Double(max)).rounded())
        ch.queue.async { ch.write(DDCPacket.contrast, v) }
    }

    /// 退出时把软件调暗恢复原样
    public func restoreSoftwareDimming() { GammaDimmer.restoreAll() }

    /// 指针所在的显示器
    public static func displayUnderCursor() -> CGDirectDisplayID? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(location, 1, &id, &count) == .success, count > 0 else { return nil }
        return id
    }

    // MARK: 内部

    private func device(_ id: CGDirectDisplayID) -> DisplayDevice? { lock.withLock { devices.first { $0.id == id } } }
    private func channel(_ id: CGDirectDisplayID) -> DDCChannel? { lock.withLock { channels[id] } }

    private func enqueueWrite(_ value: Int, channel: DDCChannel, id: CGDirectDisplayID) {
        let start: Bool = lock.withLock {
            pending[id] = value
            return writing.insert(id).inserted
        }
        guard start else { return }
        channel.queue.async { [weak self] in
            guard let self else { return }
            while true {
                let next: Int? = self.lock.withLock {
                    if let v = self.pending.removeValue(forKey: id) { return v }
                    self.writing.remove(id)
                    return nil
                }
                guard let v = next else { break }
                channel.write(DDCPacket.brightness, v)
            }
        }
    }

    /// 显示器的名字（“Studio Display”）；读不到返回 nil。本机信息页也用
    public static func productName(of id: CGDirectDisplayID) -> String? { productName(PrivateAPI.info(id)) }

    private static func productName(_ info: [String: Any]) -> String? {
        if let names = info["DisplayProductName"] as? [String: String] {
            return names["zh_CN"] ?? names["en_US"] ?? names.values.first
        }
        return nil
    }

    struct AVServiceEntry {
        let key: DisplayMatchService
        let service: CFTypeRef
    }

    /// 在 IORegistry 里按顺序找：每条显示管线（IOMobileFramebufferShim / AppleCLCD2）后面跟着它的外接 AV 服务
    static func discoverAVServices() -> [AVServiceEntry] {
        guard let create = PrivateAPI.avCreate else { return [] }
        var result: [AVServiceEntry] = []
        var iterator = io_iterator_t()
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var last: DisplayMatchService?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var nameBuf = [CChar](repeating: 0, count: 128)
            IORegistryEntryGetName(entry, &nameBuf)
            let name = String(cString: nameBuf)
            if name.contains("AppleCLCD2") || name.contains("IOMobileFramebufferShim") {
                var pathBuf = [CChar](repeating: 0, count: 1024)
                IORegistryEntryGetPath(entry, kIOServicePlane, &pathBuf)
                let attrs = IORegistryEntryCreateCFProperty(entry, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any]
                let product = attrs?["ProductAttributes"] as? [String: Any]
                last = DisplayMatchService(location: String(cString: pathBuf),
                                           vendor: product?["LegacyManufacturerID"] as? Int,
                                           model: product?["ProductID"] as? Int,
                                           serial: product?["SerialNumber"] as? Int,
                                           name: product?["ProductName"] as? String)
            } else if name == "DCPAVServiceProxy" {
                let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String
                if location == "External", let key = last, let service = create(kCFAllocatorDefault, entry)?.takeRetainedValue() {
                    result.append(AVServiceEntry(key: key, service: service))
                    last = nil
                }
            }
        }
        return result
    }
}

// MARK: - 显示器与 DDC 通道配对（纯计算，便于单测）

public struct DisplayMatchCandidate: Sendable {
    public var id: CGDirectDisplayID
    public var location: String?
    public var vendor: Int
    public var model: Int
    public var serial: Int
    public var name: String?
}

public struct DisplayMatchService: Sendable {
    public var location: String
    public var vendor: Int?
    public var model: Int?
    public var serial: Int?
    public var name: String?
}

public enum DisplayMatching {
    /// 返回 显示器 → 服务下标。优先按 IORegistry 路径精确匹配，其次型号 + 序列号，最后型号 / 名字（都要唯一）
    public static func match(displays: [DisplayMatchCandidate], services: [DisplayMatchService]) -> [CGDirectDisplayID: Int] {
        var result: [CGDirectDisplayID: Int] = [:]
        var used = Set<Int>()
        func assign(_ rule: (DisplayMatchCandidate, DisplayMatchService) -> Bool) {
            for d in displays where result[d.id] == nil {
                let hits = services.indices.filter { !used.contains($0) && rule(d, services[$0]) }
                if hits.count == 1 {
                    result[d.id] = hits[0]
                    used.insert(hits[0])
                }
            }
        }
        assign { d, s in d.location != nil && d.location == s.location }
        assign { d, s in s.vendor == d.vendor && s.model == d.model && s.serial == d.serial }
        assign { d, s in s.vendor == d.vendor && s.model == d.model }
        assign { d, s in d.name != nil && s.name?.caseInsensitiveCompare(d.name!) == .orderedSame }
        return result
    }
}
