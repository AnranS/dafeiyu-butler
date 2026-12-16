import AppKit
import ApplicationServices
import AudioToolbox
import Carbon.HIToolbox
import CoreAudio
import PomeloCore

// MARK: - 音量和麦克风（CoreAudio，不需要任何权限）

enum SystemAudio {
    static func defaultDevice(input: Bool) -> AudioObjectID? {
        var addr = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    private static func address(_ selector: AudioObjectPropertySelector, input: Bool) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func settable(_ device: AudioObjectID, _ addr: inout AudioObjectPropertyAddress) -> Bool {
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var ok: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &addr, &ok) == noErr && ok.boolValue
    }

    /// 音量 0…1（输出设备的总音量；麦克风是输入音量）
    static func volume(input: Bool) -> Float? {
        guard let dev = defaultDevice(input: input) else { return nil }
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, input: input)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var v: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr ? v : nil
    }

    @discardableResult
    static func setVolume(_ value: Float, input: Bool) -> Bool {
        guard let dev = defaultDevice(input: input) else { return false }
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, input: input)
        guard settable(dev, &addr) else { return false }
        var v = Float32(min(1, max(0, value)))
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    /// 是否静音；设备不支持静音时为 nil
    static func isMuted(input: Bool) -> Bool? {
        guard let dev = defaultDevice(input: input) else { return nil }
        var addr = address(kAudioDevicePropertyMute, input: input)
        guard AudioObjectHasProperty(dev, &addr) else { return nil }
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr ? v != 0 : nil
    }

    @discardableResult
    static func setMuted(_ muted: Bool, input: Bool) -> Bool {
        guard let dev = defaultDevice(input: input) else { return false }
        var addr = address(kAudioDevicePropertyMute, input: input)
        guard settable(dev, &addr) else { return false }
        var v: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(dev, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v) == noErr
    }

    /// 调一档音量（和键盘上的音量键一样是 1/16），返回调好后的百分比
    static func stepVolume(up: Bool) -> Int? {
        guard let v = volume(input: false) else { return nil }
        let steps = (v * 16).rounded() + (up ? 1 : -1)
        let target = min(16, max(0, steps)) / 16
        if target > 0, isMuted(input: false) == true { setMuted(false, input: false) }
        guard setVolume(target, input: false) else { return nil }
        return Int((target * 100).rounded())
    }

    /// 麦克风是否静音：支持静音的设备看静音开关，不支持的看输入音量是不是 0
    static var microphoneMuted: Bool? {
        if let m = isMuted(input: true) { return m }
        return volume(input: true).map { $0 <= 0.001 }
    }

    private static let micVolumeKey = "launcherMicVolumeBeforeMute"

    /// 切换麦克风静音。返回切换后的状态，失败为 nil
    static func toggleMicrophone() -> Bool? {
        guard let muted = microphoneMuted else { return nil }
        let target = !muted
        if isMuted(input: true) != nil, setMuted(target, input: true) { return target }
        // 不支持静音开关：把输入音量调到 0，取消时还原
        let d = UserDefaults.standard
        if target {
            if let v = volume(input: true), v > 0.001 { d.set(Double(v), forKey: micVolumeKey) }
            return setVolume(0, input: true) ? true : nil
        }
        let restore = d.object(forKey: micVolumeKey) as? Double ?? 0.75
        return setVolume(Float(restore), input: true) ? false : nil
    }
}

// MARK: - 启动器“系统”条目上会变的状态

/// 音量、麦克风、废纸篓里有几项、可推出的磁盘：都在后台线程读，主线程只用这里存的上一次结果。
///
/// 废纸篓和磁盘是文件系统查询（网络卷没响应时会一直卡着），CoreAudio 在进程里第一次调用要几十毫秒，
/// 都不能挡在“按下快捷键 → 面板出现”中间。某一项卡住时只占着一个后台线程，不会越开越多；别的项照常更新。
@MainActor
final class LauncherSystemState {
    enum Part: Hashable, CaseIterable, Sendable { case audio, trash, volumes }

    struct Audio: Equatable, Sendable {
        /// 输出音量 0…100；当前的输出设备不能调音量时为 nil
        var volume: Int?
        var muted: Bool
        /// 麦克风是否静音；没有输入设备时为 nil
        var microphoneMuted: Bool?

        /// 读当前的值（CoreAudio，哪个线程都能调）
        nonisolated static func read() -> Audio {
            Audio(volume: SystemAudio.volume(input: false).map { Int(($0 * 100).rounded()) },
                  muted: SystemAudio.isMuted(input: false) == true,
                  microphoneMuted: SystemAudio.microphoneMuted)
        }
    }

    /// nil：还没读到
    private(set) var audio: Audio?
    /// 废纸篓里的顶层项目数；nil：还没读到，或者没有权限读
    private(set) var trashCount: Int?
    /// nil：还没读到
    private(set) var volumes: [URL]?

    /// 每一项被要求刷新了几次、现在存的结果对应第几次要求
    private var requested: [Part: Int] = [:]
    private var landed: [Part: Int] = [:]
    private var reading: Set<Part> = []

    /// 某一项读到了。changed：和上次的结果不一样
    var onLanded: ((_ part: Part, _ changed: Bool) -> Void)?

    /// 这一项存的结果不早于最近一次刷新的要求
    func isFresh(_ part: Part) -> Bool { landed[part] != nil && landed[part] == requested[part] }
    var isFresh: Bool { Part.allCases.allSatisfy(isFresh) }

    /// 在后台线程重新读。上一次还没读完（卡住了）就不再开新的，等它回来以后再读一次
    func refresh(_ parts: [Part] = Part.allCases) {
        for part in parts {
            requested[part, default: 0] += 1
            startIfIdle(part)
        }
    }

    /// 自己刚改了音量：直接在主线程读一次（CoreAudio 已经初始化过，不到 1 毫秒），列表马上显示新的数
    func readAudioNow() {
        requested[.audio, default: 0] += 1
        audio = Audio.read()
        landed[.audio] = requested[.audio]
    }

    private enum Value: Sendable {
        case audio(Audio)
        case trash(Int?)
        case volumes([URL])
    }

    private func startIfIdle(_ part: Part) {
        guard !reading.contains(part), landed[part] != requested[part] else { return }
        reading.insert(part)
        let ticket = requested[part] ?? 0
        // 用 GCD 而不是 Swift 并发的线程池：这些调用可能卡很久，不能占着线程池里数量有限的线程
        DispatchQueue.global(qos: .userInitiated).async {
            let value: Value
            switch part {
            case .audio: value = .audio(Audio.read())
            case .trash: value = .trash(SystemCommands.trashCount)
            case .volumes: value = .volumes(SystemCommands.ejectableVolumes())
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.finish(part, ticket: ticket, value: value) }
            }
        }
    }

    private func finish(_ part: Part, ticket: Int, value: Value) {
        reading.remove(part)
        // 读的时候又有新的要求（或者主线程已经读过更新的）：这份可能是旧的，不用，再读一次
        guard requested[part] == ticket else { startIfIdle(part); return }
        var changed = false
        switch value {
        case .audio(let v): changed = audio != v; audio = v
        case .trash(let v): changed = trashCount != v || landed[.trash] == nil; trashCount = v
        case .volumes(let v): changed = volumes != v; volumes = v
        }
        landed[part] = ticket
        onLanded?(part, changed)
    }
}

// MARK: - 媒体键、显示桌面（模拟按键，需要“辅助功能”权限）

enum SystemKeys {
    static let playPause = 16
    static let next = 17
    static let previous = 18

    /// 模拟按键需要“辅助功能”权限；没有时第一次弹出系统的授权提示
    static var canPost: Bool {
        if AXIsProcessTrusted() || CGPreflightPostEventAccess() { return true }
        let d = UserDefaults.standard
        if !d.bool(forKey: "askedAccessibilityForKeys") {
            d.set(true, forKey: "askedAccessibilityForKeys")
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        return false
    }

    static func media(_ keyType: Int) {
        for e in SyntheticEvents.mediaKey(keyType) { e.post(tap: .cghidEventTap) }
    }

    @MainActor
    static func showDesktop() -> Bool {
        SymbolicHotKey.post(SymbolicHotKey.showDesktop, sink: SystemEventSink())
    }
}

// MARK: - 正在运行的应用

@MainActor
enum LauncherRunningApps {
    /// 可以被“退出所有应用”退出的应用（不含大肥鱼管家自己、访达和受保护的软件）
    static func quittable(ownBundleID: String) -> [NSRunningApplication] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter { a in
            a.activationPolicy == .regular && a.processIdentifier != me && !a.isTerminated
                && QuitPolicy.canQuit(bundleID: a.bundleIdentifier, name: a.localizedName, ownBundleID: ownBundleID)
        }
    }

    /// 隐藏除了 keep 以外的应用（大肥鱼管家自己没有窗口挡着，不用管）
    static func hideOthers(keep: NSRunningApplication?) -> Int {
        let me = ProcessInfo.processInfo.processIdentifier
        var n = 0
        for a in NSWorkspace.shared.runningApplications where a.activationPolicy == .regular && a.processIdentifier != me
            && a.processIdentifier != keep?.processIdentifier && !a.isHidden {
            if a.hide() { n += 1 }
        }
        return n
    }

    /// 退出后重新打开（等它真的退出，最多 10 秒；有未保存的内容、用户取消了退出时不会重新打开）
    static func relaunch(_ app: NSRunningApplication, url: URL, done: @escaping @MainActor (Bool) -> Void) {
        let sent = app.terminate()
        guard sent || app.isTerminated else { done(false); return }
        Task { @MainActor in
            for _ in 0..<100 where !app.isTerminated { try? await Task.sleep(nanoseconds: 100_000_000) }
            guard app.isTerminated else { done(false); return }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
                DispatchQueue.main.async { MainActor.assumeIsolated { done(error == nil) } }
            }
        }
    }
}

// MARK: - 输入法：只在启动器里切到英文

/// 打开启动器时把输入源切到英文（ABC 或设置里选的），方便直接打拼音首字母、英文名；
/// 通过搜索框的 NSTextInputContext 切换。关掉启动器时，如果当前还是我们切过去的那个，就切回原来的。
@MainActor
final class LauncherInputSource {
    struct Source: Identifiable, Hashable {
        let id: String
        let name: String
    }

    static let abcID = "com.apple.keylayout.ABC"
    /// 设置的取值：off（不切换）、abc（默认）、或者某个输入源的 id
    static let off = "off"
    static let abc = "abc"

    private var previous: TISInputSource?
    private var chosenID: String?

    /// 已启用的、能打英文的键盘输入源
    static func asciiSources() -> [Source] {
        let filter = [
            kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as String,
            kTISPropertyInputSourceIsASCIICapable as String: true,
            kTISPropertyInputSourceIsSelectCapable as String: true,
        ] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        var seen = Set<String>()
        return list.compactMap { s in
            guard let id = string(s, kTISPropertyInputSourceID), seen.insert(id).inserted else { return nil }
            return Source(id: id, name: string(s, kTISPropertyLocalizedName) ?? id)
        }
    }

    private static func string(_ s: TISInputSource, _ key: CFString) -> String? {
        guard let p = TISGetInputSourceProperty(s, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(p).takeUnretainedValue() as String
    }

    private static func source(id: String) -> TISInputSource? {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return nil }
        return list.first
    }

    private static var current: TISInputSource? { TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() }

    /// 设置对应的输入源：选了的用选了的；ABC 没启用时用当前正在用的英文键盘布局（比如“美国”）
    static func target(for setting: String) -> TISInputSource? {
        switch setting {
        case off: return nil
        case abc: return source(id: abcID) ?? TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
        default: return source(id: setting) ?? TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
        }
    }

    /// 搜索框拿到焦点后调用
    func activate(editor: NSTextView, setting: String) {
        guard let target = Self.target(for: setting), let targetID = Self.string(target, kTISPropertyInputSourceID) else { return }
        let current = Self.current
        let currentID = current.flatMap { Self.string($0, kTISPropertyInputSourceID) }
        if chosenID == nil { previous = current }
        guard currentID != targetID else { return }
        // 只改这个输入框的输入上下文；系统没跟着切时再直接选
        editor.inputContext?.selectedKeyboardInputSource = targetID
        if Self.current.flatMap({ Self.string($0, kTISPropertyInputSourceID) }) != targetID { TISSelectInputSource(target) }
        chosenID = targetID
    }

    /// 关掉启动器时调用：还停在我们切过去的输入源上就切回原来的（用户自己又切过就不动）
    func restore() {
        defer { chosenID = nil; previous = nil }
        guard let chosenID, let previous,
              Self.current.flatMap({ Self.string($0, kTISPropertyInputSourceID) }) == chosenID else { return }
        TISSelectInputSource(previous)
    }
}

// MARK: - 键盘布局

enum KeyboardLayout {
    /// 当前英文键盘布局里打出某个字符的键码（Dvorak 等布局里 V 不在 QWERTY 的位置）；查不到时用 QWERTY 的
    static func keyCode(for character: Character) -> CGKeyCode {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return CGKeyCode(KeyCodeLookup.ansiV)
        }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return CGKeyCode(KeyCodeLookup.ansiV) }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let kbdType = UInt32(LMGetKbdType())
        return CGKeyCode(KeyCodeLookup.keyCode(for: character) { code, command in
            var dead: UInt32 = 0
            var length = 0
            var chars = [UniChar](repeating: 0, count: 4)
            let mods: UInt32 = command ? UInt32((cmdKey >> 8) & 0xFF) : 0
            let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDown), mods, kbdType,
                                        OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length)
        })
    }
}
