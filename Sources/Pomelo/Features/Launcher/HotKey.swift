import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os
import SwiftUI
import PomeloCore

/// 一个快捷键组合（保存在 UserDefaults 里）
struct KeyCombo: Codable, Equatable, Hashable {
    var keyCode: UInt32
    /// Carbon 修饰键位（cmdKey / optionKey / controlKey / shiftKey）
    var modifiers: UInt32
    /// 按键本身的显示文字（“空格”“V”）
    var key: String

    static let optionSpace = KeyCombo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey), key: "空格")  // l10n:keep 存下来的按键名，显示时 KeyNames.localized

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + KeyNames.localized(key)
    }

    init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// 从按键事件生成；必须带 ⌘ / ⌥ / ⌃ 之一（F1–F20 除外），否则返回 nil
    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        let code = Int(event.keyCode)
        let isFunctionKey = KeyCombo.functionKeys[code] != nil
        guard isFunctionKey || flags.contains(.command) || flags.contains(.option) || flags.contains(.control) else { return nil }
        let name = KeyCombo.specialKeys[code] ?? KeyCombo.functionKeys[code]
            ?? (event.charactersIgnoringModifiers ?? "").uppercased()
        guard !name.isEmpty else { return nil }
        self.init(keyCode: UInt32(code), modifiers: m, key: name)
    }

    static let specialKeys: [Int: String] = [
        kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",  // l10n:keep 存下来的按键名，显示时 KeyNames.localized
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
    ]
    static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    // UserDefaults 存取（JSON）
    static func load(_ key: String, default value: KeyCombo?) -> KeyCombo? {
        let d = UserDefaults.standard
        guard d.object(forKey: key) != nil else { return value }
        guard let data = d.data(forKey: key) else { return nil }   // 存的是“未设置”
        return try? JSONDecoder().decode(KeyCombo.self, from: data)
    }

    static func save(_ combo: KeyCombo?, _ key: String) {
        let d = UserDefaults.standard
        if let combo, let data = try? JSONEncoder().encode(combo) { d.set(data, forKey: key) } else { d.set("none", forKey: key) }
    }
}

/// 全局快捷键：用 Carbon 的 RegisterEventHotKey，不需要辅助功能权限，按下时 App 不需要在前台。
///
/// 开着“快捷键优先”、又有辅助功能权限时，另外在键盘事件刚进入系统的地方拦一道（HotKeyTap）：
/// 和别的应用（豆包、输入法、Raycast……）用了同一个快捷键时，先给大肥鱼管家，别的应用收不到。
/// RegisterEventHotKey 照样注册着，拦截没开起来（没权限、在密码框里）时还是它在管。拦截吞掉了的按键不会再走到它那里，不会触发两次
@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var combos: [UInt32: KeyCombo] = [:]
    private var handlers: [UInt32: () -> Void] = [:]
    private var installed = false
    private var paused = false

    /// 快捷键优先（设置 › 启动器）
    var priority = false {
        didSet { if priority != oldValue { syncTap() } }
    }
    /// 优先拦截现在是不是在工作（没有辅助功能权限时开不起来）
    private(set) var tapActive = false
    private var tap: HotKeyTap?
    private var activeObserver: NSObjectProtocol?
    private var trustObserver: NSObjectProtocol?

    /// 注册（会替换同一 id 之前的快捷键）。被其他应用占用等原因失败时返回 false；
    /// 优先拦截开着的时候，别的应用占着也不要紧（按下时先到我们这里），返回 true
    @discardableResult
    func register(id: UInt32, combo: KeyCombo?, handler: @escaping () -> Void) -> Bool {
        unregister(id: id)
        guard let combo else { return true }
        combos[id] = combo
        handlers[id] = handler
        guard !paused else { return true }
        let ok = activate(id)
        syncTap()
        return ok || tapActive
    }

    func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
        let had = combos.removeValue(forKey: id) != nil
        handlers[id] = nil
        if had { syncTap() }
    }

    /// 录制新快捷键时暂停全部（否则按下旧快捷键会直接触发）
    func pause() {
        paused = true
        for (_, ref) in refs { UnregisterEventHotKey(ref) }
        refs.removeAll()
        syncTap()
    }

    func resume() {
        paused = false
        for id in combos.keys { _ = activate(id) }
        syncTap()
    }

    /// 开 / 关优先拦截，把现在的组合交给它。没有权限时开不起来；回到前台时再试一次（可能刚在系统设置里允许了）
    func syncTap() {
        let wanted = priority && !combos.isEmpty
        if wanted, tap == nil || tap?.isRunning == false {
            let t = tap ?? HotKeyTap { id in
                DispatchQueue.main.async { MainActor.assumeIsolated { HotKeyCenter.shared.fire(id) } }
            }
            tap = t
            if AXIsProcessTrusted() { t.start() }
        } else if !wanted, let t = tap, t.isRunning {
            t.stop()
        }
        let was = tapActive
        tapActive = tap?.isRunning == true
        if was != tapActive || (wanted && !tapActive) {
            Self.log.notice("hotkey priority: wanted=\(wanted, privacy: .public) active=\(self.tapActive, privacy: .public) trusted=\(AXIsProcessTrusted(), privacy: .public) location=\(self.tap?.location.map { $0 == .cghidEventTap ? "hid" : "session" } ?? "none", privacy: .public)")
        }
        var map: [HotKeyTap.Combo: UInt32] = [:]
        if !paused {
            for (id, c) in combos { map[HotKeyTap.Combo(keyCode: UInt16(truncatingIfNeeded: c.keyCode), modifiers: c.modifiers)] = id }
        }
        tap?.update(map)
        if wanted, !tapActive, activeObserver == nil {
            // 在系统设置里允许了以后马上生效：系统改辅助功能名单时会发一个全局通知（稍等一下再查，名单生效有一点延迟）；
            // 回到大肥鱼管家时也再试一次
            activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                    queue: .main) { _ in
                MainActor.assumeIsolated { HotKeyCenter.shared.syncTap() }
            }
            trustObserver = DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.accessibility.api"),
                                                                                object: nil, queue: .main) { _ in
                // 名单改了以后要过一会儿才对本进程生效，隔几下多查几次
                for delay in [0.6, 2.0, 5.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                        MainActor.assumeIsolated { if !HotKeyCenter.shared.tapActive { HotKeyCenter.shared.syncTap() } }
                    }
                }
            }
        } else if (tapActive || !wanted), let o = activeObserver {
            NotificationCenter.default.removeObserver(o)
            activeObserver = nil
            if let t = trustObserver { DistributedNotificationCenter.default().removeObserver(t) }
            trustObserver = nil
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private static let log = Logger(subsystem: "app.dafeiyu", category: "hotkey")

    /// 优先拦截开了 / 关了（设置页据此刷新状态）
    static let didChange = Notification.Name("DafeiyuHotKeyCenterDidChange")

    private func activate(_ id: UInt32) -> Bool {
        guard let combo = combos[id] else { return false }
        installHandlerIfNeeded()
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x504D_4C4F), id: id)   // 'PMLO'
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        return true
    }

    fileprivate func fire(_ id: UInt32) { handlers[id]?() }

    private func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            guard status == noErr else { return status }
            let id = hk.id
            // Carbon 事件在主线程分发
            MainActor.assumeIsolated { HotKeyCenter.shared.fire(id) }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

/// 快捷键录制按钮：点一下，然后按下新的组合键；Esc 取消，⌫ 清除
struct HotKeyRecorder: View {
    @Binding var combo: KeyCombo?
    var allowsClear = true
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 6) {
            Button {
                recording ? stop() : start()
            } label: {
                Text(recording ? L("请按下快捷键…") : (combo?.display ?? L("未设置")))
                    .font(.geistMono(12.5))
                    .foregroundStyle(recording ? Theme.accent : (combo == nil ? Theme.ink3 : Theme.ink))
                    .frame(minWidth: 108)
            }
            .help(recording ? "按 Esc 取消，⌫ 清除" : "点击后按下新的快捷键")
            if allowsClear, combo != nil, !recording {
                Button {
                    combo = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.ink3)
                }
                .buttonStyle(.plain)
                .help("清除快捷键")
            }
        }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        HotKeyCenter.shared.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let bare = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            if bare && Int(event.keyCode) == kVK_Escape {
                stop()
            } else if bare && (Int(event.keyCode) == kVK_Delete || Int(event.keyCode) == kVK_ForwardDelete) {
                if allowsClear { combo = nil }
                stop()
            } else if let c = KeyCombo(event: event) {
                combo = c
                stop()
            } else {
                NSSound.beep()   // 至少要带 ⌘ / ⌥ / ⌃
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { HotKeyCenter.shared.resume() }
        recording = false
    }
}
