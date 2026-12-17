import CoreGraphics
import Foundation

/// 让大肥鱼管家的全局快捷键排在其他应用前面。
///
/// 平时的全局快捷键（RegisterEventHotKey）和别的应用撞了时，谁先注册谁拿到——豆包、输入法、Raycast 这些开机比我们早，
/// 常常是它们赢。这里在键盘事件刚进入系统的地方（HID 层的事件拦截，比任何应用的快捷键都早）先看一眼：
/// 是我们的快捷键就自己处理、把这次按键吞掉，后面的应用就收不到了；不是就原样放行。
///
/// 需要“辅助功能”权限（和鼠标增强、亮度键一样）。在独立线程上跑，回调只做一次字典查找，不会拖慢打字。
public final class HotKeyTap: @unchecked Sendable {
    /// 一个组合：按键码 + 修饰键（Carbon 的修饰键位，和 RegisterEventHotKey 一样）
    public struct Combo: Hashable, Sendable {
        public var keyCode: UInt16
        public var modifiers: UInt32

        public init(keyCode: UInt16, modifiers: UInt32) {
            self.keyCode = keyCode
            self.modifiers = modifiers
        }
    }

    /// Carbon 的修饰键位（Carbon.HIToolbox 的 cmdKey / shiftKey / optionKey / controlKey）
    public enum Modifier {
        public static let command: UInt32 = 1 << 8
        public static let shift: UInt32 = 1 << 9
        public static let option: UInt32 = 1 << 11
        public static let control: UInt32 = 1 << 12
    }

    /// 事件的修饰键换成 Carbon 的写法。只看 ⌘ ⇧ ⌥ ⌃：大写锁定、fn（方向键、F 键上系统自己会带）不算
    public static func modifiers(_ flags: CGEventFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.maskCommand) { m |= Modifier.command }
        if flags.contains(.maskShift) { m |= Modifier.shift }
        if flags.contains(.maskAlternate) { m |= Modifier.option }
        if flags.contains(.maskControl) { m |= Modifier.control }
        return m
    }

    /// 一次按键该怎么处理
    public enum Decision: Equatable {
        /// 不是我们的：放行
        case pass
        /// 是我们的：吞掉，并且触发这个 id
        case fire(UInt32)
        /// 是我们的，但不用再触发（按住不放的连发、我们吞掉的那次按下对应的松开）：只吞掉
        case swallow
    }

    /// 纯函数：给定现在登记的组合、之前吞掉过按下的按键，决定这次按键怎么办（顺便返回更新后的“吞掉过按下的按键”）
    public static func decide(isDown: Bool, keyCode: UInt16, flags: CGEventFlags, isRepeat: Bool,
                              combos: [Combo: UInt32], swallowed: Set<UInt16>) -> (Decision, Set<UInt16>) {
        var swallowed = swallowed
        guard isDown else {
            // 松开：按下时吞掉了的，松开也吞掉（不然前台应用会收到一个没头没尾的松开）
            if swallowed.remove(keyCode) != nil { return (.swallow, swallowed) }
            return (.pass, swallowed)
        }
        guard let id = combos[Combo(keyCode: keyCode, modifiers: modifiers(flags))] else {
            // 修饰键松了一半又按别的：之前吞掉的那个键要是又被按下、但已经不是组合了，就别再管它
            swallowed.remove(keyCode)
            return (.pass, swallowed)
        }
        swallowed.insert(keyCode)
        return (isRepeat ? .swallow : .fire(id), swallowed)
    }

    private let lock = NSLock()
    private var combos: [Combo: UInt32] = [:]
    private var swallowed: Set<UInt16> = []
    private let onFire: @Sendable (UInt32) -> Void
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?
    /// 实际拦在哪一层（HID 层建不起来时退到会话层）
    public private(set) var location: CGEventTapLocation?

    /// onFire 在事件线程上调用：自己派发到主线程，马上返回
    public init(onFire: @escaping @Sendable (UInt32) -> Void) { self.onFire = onFire }

    public var isRunning: Bool { thread != nil }

    /// 换一批要拦的组合（空的就什么都不拦，但拦截还开着）
    public func update(_ combos: [Combo: UInt32]) {
        lock.lock()
        self.combos = combos
        swallowed = []
        lock.unlock()
    }

    /// 启动；没有辅助功能权限（建不起拦截）时返回 false
    @discardableResult
    public func start() -> Bool {
        guard thread == nil else { return true }
        final class Result: @unchecked Sendable { var location: CGEventTapLocation? }
        let result = Result()
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            let rl = CFRunLoopGetCurrent()!
            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
            var made: (CFMachPort, CGEventTapLocation)?
            for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
                if let tap = CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                                               eventsOfInterest: mask, callback: hotKeyTapCallback,
                                               userInfo: Unmanaged.passUnretained(self).toOpaque()) {
                    made = (tap, location)
                    break
                }
            }
            guard let (tap, location) = made else {
                ready.signal()
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            self.tap = tap
            self.runLoop = rl
            result.location = location
            ready.signal()
            CFRunLoopRun()
            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(rl, source, .commonModes)
            CFMachPortInvalidate(tap)
        }
        t.name = "Dafeiyu Hot Keys"
        t.qualityOfService = .userInteractive
        t.start()
        ready.wait()
        guard let location = result.location else { return false }
        self.location = location
        thread = t
        return true
    }

    public func stop() {
        guard thread != nil, let rl = runLoop else { return }
        CFRunLoopStop(rl)
        CFRunLoopWakeUp(rl)
        thread = nil
        runLoop = nil
        tap = nil
        location = nil
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown || type == .keyUp else { return Unmanaged.passUnretained(event) }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        lock.lock()
        let (decision, next) = Self.decide(isDown: type == .keyDown, keyCode: keyCode, flags: event.flags, isRepeat: isRepeat,
                                           combos: combos, swallowed: swallowed)
        swallowed = next
        lock.unlock()
        switch decision {
        case .pass:
            return Unmanaged.passUnretained(event)
        case .swallow:
            return nil
        case .fire(let id):
            onFire(id)
            return nil
        }
    }
}

private func hotKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<HotKeyTap>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
}
