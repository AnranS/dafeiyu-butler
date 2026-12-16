import AudioToolbox
import CoreAudio
import Foundation

// 音频设备：有哪些输出 / 输入设备、哪个是默认的、音量和静音。
// 用的是 CoreAudio 的公开接口；只读写系统自己的设置（和菜单栏的“声音”一样），不碰音频数据。

/// 一个音频设备
public struct AudioDevice: Identifiable, Sendable, Equatable {
    /// 怎么连上的
    public enum Transport: String, Sendable, Codable {
        case builtIn, usb, bluetooth, hdmi, displayPort, airPlay, thunderbolt, virtual, aggregate, continuity, other

        /// CoreAudio 的 transport type（四个字符的代码）
        public init(code: UInt32) {
            switch code {
            case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
            case kAudioDeviceTransportTypeUSB: self = .usb
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: self = .bluetooth
            case kAudioDeviceTransportTypeHDMI: self = .hdmi
            case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
            case kAudioDeviceTransportTypeAirPlay: self = .airPlay
            case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
            case kAudioDeviceTransportTypeVirtual: self = .virtual
            case kAudioDeviceTransportTypeAggregate: self = .aggregate
            case kAudioDeviceTransportTypeContinuityCaptureWired, kAudioDeviceTransportTypeContinuityCaptureWireless: self = .continuity
            default: self = .other
            }
        }

        public var title: String {
            switch self {
            case .builtIn: return L("内建")
            case .usb: return "USB"
            case .bluetooth: return L("蓝牙")
            case .hdmi: return "HDMI"
            case .displayPort: return "DisplayPort"
            case .airPlay: return L("隔空播放")
            case .thunderbolt: return L("雷雳")
            case .virtual: return L("虚拟设备")
            case .aggregate: return L("聚合设备")
            case .continuity: return L("连续互通")
            case .other: return ""
            }
        }
    }

    public let id: UInt32
    /// 设备的固定标识（重启后不变，id 会变）
    public var uid: String
    public var name: String
    public var transport: Transport
    public var outputChannels: Int
    public var inputChannels: Int
    public var isDefaultOutput: Bool
    public var isDefaultInput: Bool

    public init(id: UInt32, uid: String, name: String, transport: Transport = .other, outputChannels: Int = 0, inputChannels: Int = 0,
                isDefaultOutput: Bool = false, isDefaultInput: Bool = false) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transport = transport
        self.outputChannels = outputChannels
        self.inputChannels = inputChannels
        self.isDefaultOutput = isDefaultOutput
        self.isDefaultInput = isDefaultInput
    }

    public var hasOutput: Bool { outputChannels > 0 }
    public var hasInput: Bool { inputChannels > 0 }

    /// 列表里的图标：看名字和连接方式猜是什么设备
    public func symbol(input: Bool) -> String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("homepod") { return "homepod" }
        if n.contains("iphone") { return "iphone" }
        if n.contains("headphone") || n.contains("耳机") || n.contains("headset") { return "headphones" }
        switch transport {
        case .bluetooth: return input ? "mic" : "headphones"
        case .hdmi, .displayPort: return "display"
        case .airPlay: return "airplayaudio"
        case .usb, .thunderbolt: return input ? "mic" : "hifispeaker"
        case .virtual, .aggregate: return "waveform"
        case .continuity: return "iphone"
        case .builtIn, .other: return input ? "mic" : (n.contains("display") ? "display" : "speaker.wave.2")
        }
    }
}

public enum AudioDevices {
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func scope(input: Bool) -> AudioObjectPropertyScope {
        input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var addr = address(selector, scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(object, &addr),
              AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// 这个方向上有几个声道（0 就是没有这个方向）
    private static func channels(_ device: AudioObjectID, input: Bool) -> Int {
        var addr = address(kAudioDevicePropertyStreamConfiguration, scope(input: input))
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &addr, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    public static func defaultDevice(input: Bool) -> AudioObjectID? {
        guard let id = uint32(system, input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice),
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// 所有能用的设备（没有声道的、藏起来的不算）
    public static func all() -> [AudioDevice] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        let counts = ids.map { (id: $0, out: channels($0, input: false), inp: channels($0, input: true)) }
        // 一个那个方向的设备都没有时不去问“默认设备是谁”：问了系统会记一行错误日志（没有麦克风的台式机上每次都记）
        let output = counts.contains { $0.out > 0 } ? defaultDevice(input: false) : nil
        let input = counts.contains { $0.inp > 0 } ? defaultDevice(input: true) : nil
        return counts.compactMap { entry in
            let id = entry.id, out = entry.out, inp = entry.inp
            guard out > 0 || inp > 0 else { return nil }
            // 系统自己藏起来的设备（聚合设备的子设备之类）不列
            if uint32(id, kAudioDevicePropertyIsHidden) == 1 { return nil }
            let name = string(id, kAudioObjectPropertyName) ?? ""
            guard !name.isEmpty else { return nil }
            return AudioDevice(id: id, uid: string(id, kAudioDevicePropertyDeviceUID) ?? "\(id)", name: name,
                               transport: .init(code: uint32(id, kAudioDevicePropertyTransportType) ?? 0),
                               outputChannels: out, inputChannels: inp, isDefaultOutput: id == output, isDefaultInput: id == input)
        }
    }

    /// 设成默认的输出 / 输入设备。输出设备同时设成“提示音”用的那个，和在菜单栏里选是一样的
    @discardableResult
    public static func setDefault(_ id: AudioObjectID, input: Bool) -> Bool {
        var device = id
        let size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = address(input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectSetPropertyData(system, &addr, 0, nil, size, &device) == noErr else { return false }
        if !input {
            var alerts = address(kAudioHardwarePropertyDefaultSystemOutputDevice)
            _ = AudioObjectSetPropertyData(system, &alerts, 0, nil, size, &device)
        }
        return true
    }

    private static func settable(_ device: AudioObjectID, _ addr: inout AudioObjectPropertyAddress) -> Bool {
        var can: DarwinBoolean = false
        return AudioObjectHasProperty(device, &addr) && AudioObjectIsPropertySettable(device, &addr, &can) == noErr && can.boolValue
    }

    /// 音量 0…1；设备没有音量控制（比如 HDMI 显示器）时是 nil
    public static func volume(_ device: AudioObjectID, input: Bool) -> Float? {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope(input: input))
        guard AudioObjectHasProperty(device, &addr) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    @discardableResult
    public static func setVolume(_ value: Float, device: AudioObjectID, input: Bool) -> Bool {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope(input: input))
        guard settable(device, &addr) else { return false }
        var v = Float32(max(0, min(1, value)))
        return AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    /// 是不是静音；设备不支持静音时是 nil
    public static func isMuted(_ device: AudioObjectID, input: Bool) -> Bool? {
        uint32(device, kAudioDevicePropertyMute, scope(input: input)).map { $0 != 0 }
    }

    @discardableResult
    public static func setMuted(_ muted: Bool, device: AudioObjectID, input: Bool) -> Bool {
        var addr = address(kAudioDevicePropertyMute, scope(input: input))
        guard settable(device, &addr) else { return false }
        var v: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    /// “60”设为 60%，“+10”“-10”相对调节；返回 0…1。写得不对返回 nil
    public static func targetVolume(_ text: String, current: Float) -> Float? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
        guard let number = Double(t), number.isFinite else { return nil }
        let relative = t.hasPrefix("+") || t.hasPrefix("-")
        let percent = relative ? Double(current) * 100 + number : number
        return Float(min(100, max(0, percent)) / 100)
    }

    /// 按名字找设备：先找完全一样的，再找开头一样的，最后找包含的（不分大小写）。有歧义（好几个都算）时返回 nil
    public static func match(_ query: String, in devices: [AudioDevice]) -> AudioDevice? {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return nil }
        if let id = UInt32(q), let d = devices.first(where: { $0.id == id }) { return d }
        for test in [{ (n: String) in n == q }, { $0.hasPrefix(q) }, { $0.contains(q) }] as [(String) -> Bool] {
            let hits = devices.filter { test($0.name.lowercased()) || test($0.uid.lowercased()) }
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { return nil }
        }
        return nil
    }
}

/// 现在的音频状态：设备列表 + 默认设备的音量和静音
public struct AudioState: Sendable, Equatable {
    public var devices: [AudioDevice] = []
    /// 默认输出 / 输入设备的音量（0…1）；设备没有音量控制时是 nil
    public var outputVolume: Float?
    public var inputVolume: Float?
    public var outputMuted: Bool?
    public var inputMuted: Bool?

    public init(devices: [AudioDevice] = [], outputVolume: Float? = nil, inputVolume: Float? = nil,
                outputMuted: Bool? = nil, inputMuted: Bool? = nil) {
        self.devices = devices
        self.outputVolume = outputVolume
        self.inputVolume = inputVolume
        self.outputMuted = outputMuted
        self.inputMuted = inputMuted
    }

    public var outputs: [AudioDevice] { devices.filter(\.hasOutput) }
    public var inputs: [AudioDevice] { devices.filter(\.hasInput) }
    public var defaultOutput: AudioDevice? { devices.first(where: \.isDefaultOutput) }
    public var defaultInput: AudioDevice? { devices.first(where: \.isDefaultInput) }

    public static func read() -> AudioState {
        var state = AudioState(devices: AudioDevices.all())
        if let out = state.defaultOutput?.id {
            state.outputVolume = AudioDevices.volume(out, input: false)
            state.outputMuted = AudioDevices.isMuted(out, input: false)
        }
        if let inp = state.defaultInput?.id {
            state.inputVolume = AudioDevices.volume(inp, input: true)
            state.inputMuted = AudioDevices.isMuted(inp, input: true)
        }
        return state
    }
}
