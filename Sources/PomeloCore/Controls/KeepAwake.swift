import Foundation
import IOKit.pwr_mgt

// 保持唤醒：向系统登记一个“别睡”的声明（和 caffeinate 用的是同一个接口）。
// 声明跟着进程走：大肥鱼管家退出，声明自动没了，不会留下一台永远不睡的电脑。

public enum KeepAwakeMode: String, Sendable, Codable, CaseIterable {
    /// 屏幕常亮：屏幕不变暗、不关，电脑也不睡
    case display
    /// 不睡眠：电脑不睡，屏幕照常可以关
    case system

    public var title: String {
        switch self {
        case .display: return L("屏幕常亮")
        case .system: return L("不睡眠")
        }
    }

    var assertionType: String {
        switch self {
        case .display: return kIOPMAssertionTypePreventUserIdleDisplaySleep
        case .system: return kIOPMAssertionTypePreventUserIdleSystemSleep
        }
    }
}

/// 一个生效中的“别睡”声明。释放（或者这个对象没了）就失效
public final class KeepAwakeAssertion: @unchecked Sendable {
    public let mode: KeepAwakeMode
    private var id: IOPMAssertionID = 0
    private let lock = NSLock()

    /// 登记不上（极少见）时返回 nil
    public init?(mode: KeepAwakeMode, reason: String = "Dafeiyu keep awake") {
        self.mode = mode
        var assertion: IOPMAssertionID = 0
        guard IOPMAssertionCreateWithName(mode.assertionType as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                          reason as CFString, &assertion) == kIOReturnSuccess else { return nil }
        id = assertion
    }

    public var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return id != 0
    }

    public func release() {
        lock.lock()
        defer { lock.unlock() }
        guard id != 0 else { return }
        IOPMAssertionRelease(id)
        id = 0
    }

    deinit { release() }
}

public enum KeepAwake {
    /// 可以选的时长（分钟）；nil 是一直开着，直到手动关掉
    public static let durations: [Int?] = [nil, 15, 30, 60, 120, 240]

    public static func durationTitle(_ minutes: Int?) -> String {
        guard let minutes else { return L("一直开着") }
        return minutes < 60 ? L("\(minutes) 分钟") : L("\(minutes / 60) 小时")
    }

    /// 还剩多久：“1:05:09”“12:30”
    public static func remainingText(until end: Date, now: Date = Date()) -> String {
        let s = max(0, Int(end.timeIntervalSince(now).rounded(.up)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
