import Foundation

/// 温度单位（设置 › 通用 › 外观 › 温度单位）。
/// 读数、历史、提醒的上限一律按摄氏度存；只在显示、输入的时候换算，换单位不会改变提醒的实际温度
public enum TemperatureUnit: String, CaseIterable, Sendable {
    case celsius = "c"
    case fahrenheit = "f"

    public init(stored: String?) {
        self = stored == TemperatureUnit.fahrenheit.rawValue ? .fahrenheit : .celsius
    }

    /// “°C”“°F”
    public var symbol: String { self == .celsius ? "°C" : "°F" }

    /// 摄氏度 → 这个单位
    public func value(_ celsius: Double) -> Double {
        self == .celsius ? celsius : celsius * 9 / 5 + 32
    }

    /// 这个单位 → 摄氏度（设置里输入的上限）
    public func celsius(_ value: Double) -> Double {
        self == .celsius ? value : (value - 32) * 5 / 9
    }

    /// 温差（曲线的刻度间隔）：华氏度的一度小
    public func delta(_ celsius: Double) -> Double {
        self == .celsius ? celsius : celsius * 9 / 5
    }

    /// “53°C”“127°F”：取整
    public func format(_ celsius: Double) -> String {
        "\(Int(value(celsius).rounded()))\(symbol)"
    }

    /// “53°”：地方小的时候（菜单栏、曲线的刻度）
    public func short(_ celsius: Double) -> String {
        "\(Int(value(celsius).rounded()))°"
    }
}
