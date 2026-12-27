/// 只控制菜单栏的 CPU 温度读数，不改变温度历史、负载提醒或风扇曲线。
public enum MenuBarTemperatureMode: String, Sendable {
    case average = "avg"
    case hottest = "max"

    public init(stored: String?) {
        self = stored.flatMap(Self.init(rawValue:)) ?? .average
    }

    /// 同一组 CPU 传感器的平均值和最高值，单位为摄氏度。
    public func value(in sensors: SensorStat) -> Double? {
        switch self {
        case .average: return sensors.cpu
        case .hottest: return sensors.cpuMax ?? sensors.cpu
        }
    }
}
