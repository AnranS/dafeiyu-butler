import AppKit
import CoreGraphics

// 鼠标增强发出的事件：平滑滚动、缩放手势、前进后退、系统快捷功能、媒体键……

// MARK: - 事件标记

/// 给 Pomelo 自己发出的事件打标记：事件拦截器看到它们直接放行，不会重复处理
public enum MouseEventMarker {
    public static let value: Int64 = 0x504D_4C4F_4D53   // "PMLOMS"

    public static func mark(_ e: CGEvent) { e.setIntegerValueField(.eventSourceUserData, value: value) }
    public static func isOurs(_ e: CGEvent) -> Bool { e.getIntegerValueField(.eventSourceUserData) == value }

    /// 复制一个事件并打上标记（用于把吞掉的按键原样补发）
    public static func markedCopy(_ e: CGEvent) -> CGEvent? {
        guard let c = e.copy() else { return nil }
        mark(c)
        return c
    }
}

// MARK: - 发送

/// 事件出口（测试时换成记录器）
public protocol MouseEventSink: AnyObject {
    func post(_ event: CGEvent, tap: CGEventTapLocation)
}

public final class SystemEventSink: MouseEventSink {
    public init() {}
    public func post(_ event: CGEvent, tap: CGEventTapLocation) { event.post(tap: tap) }
}

// MARK: - 合成事件

/// 手势事件用到的 CGEvent 字段没有公开定义，数值来自社区对系统事件的分析（Calftrail TouchSynthesis、Mac Mouse Fix 等）
enum GestureField {
    static let eventType = CGEventField(rawValue: 55)!     // NSEvent 类型
    static let hidType = CGEventField(rawValue: 110)!      // IOHIDEventType
    static let zoomValue = CGEventField(rawValue: 113)!    // 缩放量
    static let swipeDirection = CGEventField(rawValue: 115)!
    static let phase = CGEventField(rawValue: 132)!        // IOHIDEventPhaseBits

    static let typeGesture: Int64 = 29                       // NSEventTypeGesture
    static let hidZoom: Int64 = 8                            // kIOHIDEventTypeZoom
    static let hidNavigationSwipe: Int64 = 16                // kIOHIDEventTypeNavigationSwipe
    static let hidZoomToggle: Int64 = 22                     // kIOHIDEventTypeZoomToggle
    static let swipeLeft: Int64 = 1 << 2                     // kIOHIDSwipeLeft → 后退
    static let swipeRight: Int64 = 1 << 3                    // kIOHIDSwipeRight → 前进
}

public enum SyntheticEvents {
    /// 像素级的连续滚动事件（和触控板一样）。dy > 0 内容向下移（往上滚），dx > 0 内容向右移
    public static func scroll(dx: Int32, dy: Int32, phase: ScrollFrame.Phase, momentum: ScrollFrame.Momentum,
                              flags: CGEventFlags) -> CGEvent? {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else {
            return nil
        }
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum.rawValue)
        e.flags = flags
        MouseEventMarker.mark(e)
        return e
    }

    /// 缩放手势（和触控板双指捏合一样）。value > 0 放大
    public static func magnify(_ value: Double, phase: ScrollFrame.Phase, flags: CGEventFlags = []) -> CGEvent? {
        guard let e = CGEvent(source: nil) else { return nil }
        e.type = CGEventType(rawValue: UInt32(GestureField.typeGesture))!
        e.setIntegerValueField(GestureField.hidType, value: GestureField.hidZoom)
        e.setIntegerValueField(GestureField.phase, value: phase.rawValue)
        e.setDoubleValueField(GestureField.zoomValue, value: value)
        e.flags = flags
        MouseEventMarker.mark(e)
        return e
    }

    /// 三指轻扫翻页（Safari、访达等用它前进后退）
    public static func navigationSwipe(back: Bool) -> [CGEvent] {
        guard let a = CGEvent(source: nil), let b = CGEvent(source: nil) else { return [] }
        for (e, phase, dir) in [(a, Int64(1), back ? GestureField.swipeLeft : GestureField.swipeRight), (b, Int64(4), Int64(0))] {
            e.setIntegerValueField(GestureField.eventType, value: GestureField.typeGesture)
            e.setIntegerValueField(GestureField.hidType, value: GestureField.hidNavigationSwipe)
            e.setIntegerValueField(GestureField.phase, value: phase)
            e.setIntegerValueField(GestureField.swipeDirection, value: dir)
            MouseEventMarker.mark(e)
        }
        return [a, b]
    }

    /// 智能缩放（触控板双指轻点两下）
    public static func smartZoom() -> CGEvent? {
        guard let e = CGEvent(source: nil) else { return nil }
        e.setIntegerValueField(GestureField.eventType, value: GestureField.typeGesture)
        e.setIntegerValueField(GestureField.hidType, value: GestureField.hidZoomToggle)
        MouseEventMarker.mark(e)
        return e
    }

    /// 按一下键（按下 + 松开）
    public static func keyPress(_ keyCode: CGKeyCode, flags: CGEventFlags) -> [CGEvent] {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else { return [] }
        down.flags = flags
        up.flags = flags
        MouseEventMarker.mark(down)
        MouseEventMarker.mark(up)
        return [down, up]
    }

    /// 媒体键（音量、亮度、播放）：NX_KEYTYPE_*
    public static func mediaKey(_ keyType: Int) -> [CGEvent] {
        [true, false].compactMap { down in
            let state = down ? 0xA : 0xB
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                       modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                                       timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                                       data1: (keyType << 16) | (state << 8), data2: -1)?.cgEvent
            if let e { MouseEventMarker.mark(e) }
            return e
        }
    }

    /// 在指针当前位置点一下某个鼠标按键（编号从 1 开始：3 中键、4 / 5 侧键）
    public static func mouseClick(button: Int, at location: CGPoint? = nil) -> [CGEvent] {
        let pos = location ?? CGEvent(source: nil)?.location ?? .zero
        guard button >= 1, let b = CGMouseButton(rawValue: UInt32(button - 1)) else { return [] }
        let (downType, upType): (CGEventType, CGEventType) = switch button {
        case 1: (.leftMouseDown, .leftMouseUp)
        case 2: (.rightMouseDown, .rightMouseUp)
        default: (.otherMouseDown, .otherMouseUp)
        }
        guard let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: pos, mouseButton: b),
              let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: pos, mouseButton: b) else { return [] }
        for e in [down, up] {
            e.setIntegerValueField(.mouseEventClickState, value: 1)
            MouseEventMarker.mark(e)
        }
        return [down, up]
    }
}

// MARK: - 系统快捷功能（Symbolic Hot Keys）

/// 调度中心、切换桌面等系统功能都绑定在“系统快捷键”上。读取当前绑定的按键并模拟按下，
/// 效果和自己按 ⌃↑、⌃← 一样；快捷键被关掉或没设置时，临时绑定到一个键盘上按不到的键，触发后再还原。
/// 用到 CoreGraphics 的私有函数（运行时查找，找不到时这些动作不可用，不会崩溃）。
public enum SymbolicHotKey {
    public static let missionControl = 32
    public static let appWindows = 33
    public static let showDesktop = 36
    public static let spotlight = 64
    public static let lookUp = 70
    public static let spaceLeft = 79
    public static let spaceRight = 81
    public static let launchpad = 160
    public static let notificationCenter = 163
    public static let screenshot = 184

    public static func id(for kind: MouseAction.Kind) -> Int? {
        switch kind {
        case .missionControl: return missionControl
        case .appWindows: return appWindows
        case .showDesktop: return showDesktop
        case .spotlight: return spotlight
        case .lookUp: return lookUp
        case .spaceLeft: return spaceLeft
        case .spaceRight: return spaceRight
        case .launchpad: return launchpad
        case .notificationCenter: return notificationCenter
        case .screenshot: return screenshot
        default: return nil
        }
    }

    public static func kind(for id: Int) -> MouseAction.Kind? {
        [missionControl: .missionControl, appWindows: .appWindows, showDesktop: .showDesktop, spotlight: .spotlight,
         lookUp: .lookUp, spaceLeft: .spaceLeft, spaceRight: .spaceRight, launchpad: .launchpad,
         notificationCenter: .notificationCenter, screenshot: .screenshot][id]
    }

    private typealias GetValueFn = @convention(c) (Int32, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt16>, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias IsEnabledFn = @convention(c) (Int32) -> Bool
    private typealias SetEnabledFn = @convention(c) (Int32, Bool) -> Int32
    private typealias SetValueFn = @convention(c) (Int32, UInt16, UInt16, UInt32) -> Int32

    private struct API {
        let get: GetValueFn
        let isEnabled: IsEnabledFn
        let setEnabled: SetEnabledFn
        let setValue: SetValueFn
    }

    private static let api: API? = {
        guard let h = dlopen(nil, RTLD_NOW),
              let g = dlsym(h, "CGSGetSymbolicHotKeyValue"), let i = dlsym(h, "CGSIsSymbolicHotKeyEnabled"),
              let se = dlsym(h, "CGSSetSymbolicHotKeyEnabled"), let sv = dlsym(h, "CGSSetSymbolicHotKeyValue") else { return nil }
        return API(get: unsafeBitCast(g, to: GetValueFn.self), isEnabled: unsafeBitCast(i, to: IsEnabledFn.self),
                   setEnabled: unsafeBitCast(se, to: SetEnabledFn.self), setValue: unsafeBitCast(sv, to: SetValueFn.self))
    }()

    public static var isAvailable: Bool { api != nil }

    public struct Binding: Equatable, Sendable {
        public var keyEquivalent: UInt16
        public var keyCode: UInt16
        public var modifiers: UInt32
        public var enabled: Bool
        /// 能直接用：开着且绑了键
        public var usable: Bool { enabled && keyCode != 0xFFFF }
    }

    public static func binding(_ id: Int) -> Binding? {
        guard let api else { return nil }
        var keq: UInt16 = 0, vkc: UInt16 = 0, mods: UInt32 = 0
        guard api.get(Int32(id), &keq, &vkc, &mods) == 0 else { return nil }
        return Binding(keyEquivalent: keq, keyCode: vkc, modifiers: mods, enabled: api.isEnabled(Int32(id)))
    }

    /// 临时绑定还没还原的快捷功能 → 原来的绑定
    nonisolated(unsafe) private static var pendingRestores: [Int: (Binding, DispatchWorkItem)] = [:]

    /// 触发一个系统快捷功能（在主线程调用）。返回 false 表示系统不支持
    @discardableResult
    public static func post(_ id: Int, sink: MouseEventSink) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let api, var current = binding(id) else { return false }
        if let (original, work) = pendingRestores[id] {
            // 上一次的临时绑定还在：继续用，推迟还原
            work.cancel()
            current = original
        }
        if current.usable && pendingRestores[id] == nil {
            sink.post(contentsOf: SyntheticEvents.keyPress(current.keyCode, flags: CGEventFlags(rawValue: UInt64(current.modifiers))),
                      tap: .cghidEventTap)
            return true
        }
        // 键盘上按不到的键码 + 小键盘 / Fn 标记，不会和任何真实按键冲突
        let tempKey = UInt16(400 + id)
        let tempMods: UInt32 = (1 << 21) | (1 << 23)
        _ = api.setEnabled(Int32(id), true)
        _ = api.setValue(Int32(id), 0xFFFF, tempKey, tempMods)
        sink.post(contentsOf: SyntheticEvents.keyPress(tempKey, flags: CGEventFlags(rawValue: UInt64(tempMods))), tap: .cghidEventTap)
        let original = current
        let work = DispatchWorkItem {
            _ = api.setValue(Int32(id), original.keyEquivalent, original.keyCode, original.modifiers)
            _ = api.setEnabled(Int32(id), original.enabled)
            pendingRestores[id] = nil
        }
        pendingRestores[id] = (original, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        return true
    }
}

extension MouseEventSink {
    func post(contentsOf events: [CGEvent], tap: CGEventTapLocation) {
        for e in events { post(e, tap: tap) }
    }
}

// MARK: - 通用的后退 / 前进

/// 不同应用“后退”的方式不一样：苹果自家应用认三指轻扫，Chrome / VS Code 认鼠标侧键，系统设置、App Store 认 ⌘[。
/// 应用列表参考了 Mac Mouse Fix 对各应用兼容性的调查（Universal Back and Forward）。
public enum BackForward {
    public enum Method: Equatable, Sendable { case navigationSwipe, mouseButton, commandBracket, optionCommandBracket, commandArrow }

    public static func method(for bundleID: String?) -> Method {
        guard let id = bundleID, !id.isEmpty else { return .mouseButton }
        func has(_ prefix: String) -> Bool { id.hasPrefix(prefix) }
        if has("com.operasoftware.Opera") || has("com.binarynights.ForkLift") { return .navigationSwipe }
        if has("org.zotero.zotero") || has("com.apple.systempreferences") || has("com.apple.AppStore")
            || has("dev.warp.Warp") || has("com.apple.Music") || has("com.apple.AddressBook") || has("com.apple.TV")
            || has("com.apple.iBooksX") || has("com.apple.Preview") { return .commandBracket }
        if has("com.apple.Notes") || has("com.apple.freeform") { return .optionCommandBracket }
        if has("com.apple.iCal") || has("com.adobe.Acrobat") { return .commandArrow }
        if has("com.apple.") { return .navigationSwipe }
        return .mouseButton
    }

    static func events(back: Bool, method: Method) -> [(CGEvent, CGEventTapLocation)] {
        let arrowFlags: CGEventFlags = [.maskCommand, .maskSecondaryFn, .maskNumericPad]
        switch method {
        case .navigationSwipe:
            return SyntheticEvents.navigationSwipe(back: back).map { ($0, .cgSessionEventTap) }
        case .mouseButton:
            return SyntheticEvents.mouseClick(button: back ? 4 : 5).map { ($0, .cgSessionEventTap) }
        case .commandBracket:
            return SyntheticEvents.keyPress(back ? 33 : 30, flags: .maskCommand).map { ($0, .cghidEventTap) }
        case .optionCommandBracket:
            return SyntheticEvents.keyPress(back ? 33 : 30, flags: [.maskCommand, .maskAlternate]).map { ($0, .cghidEventTap) }
        case .commandArrow:
            return SyntheticEvents.keyPress(back ? 123 : 124, flags: arrowFlags).map { ($0, .cghidEventTap) }
        }
    }
}

// MARK: - 执行动作

public protocol MouseActionPerforming: AnyObject {
    /// 执行一个单次动作（在事件线程调用；需要主线程的部分自己切过去）
    func perform(_ action: MouseAction)
}

/// 真正执行动作
public final class SystemActionPerformer: MouseActionPerforming {
    private let sink: MouseEventSink
    /// 当前最前面的应用（决定后退 / 前进用哪种方式）
    public var frontmostBundleID: () -> String? = { nil }
    /// Pomelo 自己的动作（启动器、剪贴板历史），在主线程调用
    public var pomeloAction: (MouseAction.Kind) -> Void = { _ in }
    /// 调亮度：返回 true 表示已处理（外接显示器走 DDC），否则发送系统亮度键
    public var brightnessHook: (@Sendable (_ up: Bool) -> Bool)?

    public init(sink: MouseEventSink) { self.sink = sink }

    public func perform(_ action: MouseAction) {
        switch action.kind {
        case .none, .dragSpaces, .dragScroll, .scrollZoom, .scrollHorizontal, .scrollPrecise, .scrollFast,
             .scrollSpaces, .scrollVolume, .scrollLaunchpadDesktop:
            return
        case .back, .forward:
            let method = BackForward.method(for: frontmostBundleID())
            for (e, tap) in BackForward.events(back: action.kind == .back, method: method) { sink.post(e, tap: tap) }
        case .smartZoom:
            if let e = SyntheticEvents.smartZoom() { sink.post(e, tap: .cgSessionEventTap) }
        case .middleClick:
            sink.post(contentsOf: SyntheticEvents.mouseClick(button: MouseButtons.middle), tap: .cgSessionEventTap)
        case .shortcut:
            guard let code = action.keyCode else { return }
            sink.post(contentsOf: SyntheticEvents.keyPress(code, flags: CGEventFlags(rawValue: action.keyFlags ?? 0)),
                      tap: .cghidEventTap)
        case .playPause: media(16)
        case .nextTrack: media(17)
        case .previousTrack: media(18)
        case .volumeUp: media(0)
        case .volumeDown: media(1)
        case .mute: media(7)
        case .brightnessUp: if brightnessHook?(true) != true { media(2) }
        case .brightnessDown: if brightnessHook?(false) != true { media(3) }
        case .launcher, .clipboard:
            let kind = action.kind
            DispatchQueue.main.async { [pomeloAction] in pomeloAction(kind) }
        case .launchpad:
            // macOS 26 起“启动台”换成了“应用程序”（Apps.app），直接打开它
            let apps = URL(fileURLWithPath: "/System/Applications/Apps.app")
            if FileManager.default.fileExists(atPath: apps.path) {
                DispatchQueue.main.async { NSWorkspace.shared.openApplication(at: apps, configuration: .init()) }
            } else {
                hotKey(SymbolicHotKey.launchpad)
            }
        case .missionControl, .appWindows, .showDesktop, .spaceLeft, .spaceRight, .notificationCenter, .lookUp,
             .spotlight, .screenshot:
            if let id = SymbolicHotKey.id(for: action.kind) { hotKey(id) }
        case .symbolicHotKey:
            if let id = action.hotKeyID { hotKey(id) }
        }
    }

    private func hotKey(_ id: Int) {
        DispatchQueue.main.async { [sink] in SymbolicHotKey.post(id, sink: sink) }
    }

    private func media(_ keyType: Int) {
        DispatchQueue.main.async { [sink] in
            sink.post(contentsOf: SyntheticEvents.mediaKey(keyType), tap: .cghidEventTap)
        }
    }
}
