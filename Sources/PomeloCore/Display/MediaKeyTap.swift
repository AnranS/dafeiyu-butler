import AppKit
import CoreGraphics

/// 监听键盘上的媒体键（亮度、音量、播放……）。在独立线程上用 CGEventTap，需要“辅助功能”权限。
/// handler 在事件线程上同步调用，返回 true 表示这次按键已处理（不再传给系统）——必须很快返回，耗时的事情自己派发出去。
public final class MediaKeyTap: @unchecked Sendable {
    /// 媒体键编号（NX_KEYTYPE_*）
    public enum Key {
        public static let soundUp = 0
        public static let soundDown = 1
        public static let brightnessUp = 2
        public static let brightnessDown = 3
        public static let mute = 7
    }

    public struct Press: Sendable {
        public var key: Int
        public var isDown: Bool
        public var isRepeat: Bool
        public var flags: CGEventFlags
    }

    public typealias Handler = @Sendable (Press) -> Bool

    private let handler: Handler
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?

    public init(handler: @escaping Handler) { self.handler = handler }

    public var isRunning: Bool { thread != nil }

    /// 启动；没有权限时返回 false
    @discardableResult
    public func start() -> Bool {
        guard thread == nil else { return true }
        final class Result: @unchecked Sendable { var ok = false }
        let result = Result()
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            let rl = CFRunLoopGetCurrent()!
            let mask = CGEventMask(1) << 14   // NX_SYSDEFINED
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: mask, callback: mediaKeyCallback,
                                              userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
                ready.signal()
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            self.tap = tap
            self.runLoop = rl
            result.ok = true
            ready.signal()
            CFRunLoopRun()
            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(rl, source, .commonModes)
            CFMachPortInvalidate(tap)
        }
        t.name = "Dafeiyu Media Keys"
        t.qualityOfService = .userInteractive
        t.start()
        ready.wait()
        guard result.ok else { return false }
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
    }

    /// 解析媒体键事件（data1：高 16 位是键，低 16 位里 0xA/0xB 表示按下 / 松开，最低位表示连发）
    public static func parse(_ event: CGEvent) -> Press? {
        guard let ns = NSEvent(cgEvent: event), ns.type == .systemDefined, ns.subtype.rawValue == 8 else { return nil }
        let data = ns.data1
        let key = (data & 0xFFFF_0000) >> 16
        let flags = data & 0xFFFF
        let state = (flags & 0xFF00) >> 8
        guard state == 0xA || state == 0xB else { return nil }
        return Press(key: key, isDown: state == 0xA, isRepeat: flags & 0x1 != 0, flags: event.flags)
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        // 自己发出的媒体键（例如鼠标按键映射）原样放行
        guard !MouseEventMarker.isOurs(event), let press = Self.parse(event) else { return Unmanaged.passUnretained(event) }
        return handler(press) ? nil : Unmanaged.passUnretained(event)
    }
}

private func mediaKeyCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<MediaKeyTap>.fromOpaque(refcon).takeUnretainedValue().handle(type: type, event: event)
}
