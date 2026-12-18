import Foundation

// 温度和风扇的历史：最近一小时，给菜单栏面板、监控页的温度曲线用。
//
// 有界面在看、或者菜单栏上显示着温度 / 风扇时约 4 秒一个点（温度和风扇 4 秒读一次），没人看时 15 秒一个点，
// 一小时最多九百来个点。大约每分钟（有新的点时）存一次 Application Support/Dafeiyu/Monitor/thermal-history.json，
// 退出时再存一次：重开 App 以后曲线还接得上（中间没开着的那段画成断开）。
// 文件带版本号；读到看不懂的、坏掉的文件就当没有，从头记，不影响别的功能。
// 温度一律按摄氏度存，界面上显示华氏度时再换算（TemperatureUnit）。

/// 一个采样点
public struct ThermalPoint: Codable, Equatable, Sendable {
    /// 采样时间（1970 年起的秒数）
    public var t: Double
    public var cpu: Double?
    public var gpu: Double?
    public var ssd: Double?
    public var battery: Double?
    /// 每个风扇的转速（RPM）
    public var fans: [Double]
    /// 风扇在各自最低到最高转速之间的位置，几个风扇取平均（0…1）；没有风扇是 nil
    public var fanLevel: Double?

    public init(t: Double, cpu: Double? = nil, gpu: Double? = nil, ssd: Double? = nil, battery: Double? = nil,
                fans: [Double] = [], fanLevel: Double? = nil) {
        self.t = t
        self.cpu = cpu
        self.gpu = gpu
        self.ssd = ssd
        self.battery = battery
        self.fans = fans
        self.fanLevel = fanLevel
    }

    /// 从一次传感器读数生成一个点。温度留一位小数、转速取整：文件小一半，曲线上看不出差别
    public init(t: Double, sensors: SensorStat) {
        func r(_ v: Double?) -> Double? { v.map { ($0 * 10).rounded() / 10 } }
        let levels = sensors.fans.filter { $0.maxRPM > $0.minRPM }.map(\.level)
        self.init(t: t, cpu: r(sensors.cpu), gpu: r(sensors.gpu), ssd: r(sensors.ssd), battery: r(sensors.battery),
                  fans: sensors.fans.map { $0.rpm.rounded() },
                  fanLevel: levels.isEmpty ? nil : ((levels.reduce(0, +) / Double(levels.count)) * 1000).rounded() / 1000)
    }

    private enum CodingKeys: String, CodingKey { case t, cpu, gpu, ssd, battery, fans, fanLevel }

    /// 除了时间，每一项都可以没有（老版本没记、或者以后不记了的项）；数值不像样的当没有
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        t = try c.decode(Double.self, forKey: .t)
        func temp(_ key: CodingKeys) -> Double? {
            guard let v = try? c.decodeIfPresent(Double.self, forKey: key), v.isFinite, v > -50, v < 200 else { return nil }
            return v
        }
        cpu = temp(.cpu)
        gpu = temp(.gpu)
        ssd = temp(.ssd)
        battery = temp(.battery)
        fans = ((try? c.decodeIfPresent([Double].self, forKey: .fans)) ?? []).map { $0.isFinite ? max(0, $0) : 0 }
        fanLevel = (try? c.decodeIfPresent(Double.self, forKey: .fanLevel)).flatMap { $0 }.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(t, forKey: .t)
        try c.encodeIfPresent(cpu, forKey: .cpu)
        try c.encodeIfPresent(gpu, forKey: .gpu)
        try c.encodeIfPresent(ssd, forKey: .ssd)
        try c.encodeIfPresent(battery, forKey: .battery)
        if !fans.isEmpty { try c.encode(fans, forKey: .fans) }
        try c.encodeIfPresent(fanLevel, forKey: .fanLevel)
    }

    /// 这个点上最热的温度
    public var hottest: Double? { [cpu, gpu, ssd, battery].compactMap { $0 }.max() }
}

/// 最近一小时的温度和风扇记录（按时间排好）
public struct ThermalHistory: Equatable, Sendable {
    /// 留多长时间（秒）
    public static let window: Double = 3600
    /// 文件格式的版本。以后改格式时加一，读的时候认得的老版本照样读
    public static let fileVersion = 1

    public private(set) var points: [ThermalPoint] = []

    public init(points: [ThermalPoint] = []) {
        self.points = points.filter { $0.t.isFinite }.sorted { $0.t < $1.t }
    }

    public var isEmpty: Bool { points.isEmpty }

    /// 记一个点。和上一个点挨得太近（不到 minSpacing 秒）就替换掉上一个；
    /// 时间比上一个还早（系统时间往回调了）就把“未来”的那些点丢掉，接着记
    public mutating func append(_ p: ThermalPoint, minSpacing: Double = 1) {
        guard p.t.isFinite else { return }
        if let last = points.last, p.t < last.t {
            points.removeAll { $0.t >= p.t }
        }
        if let last = points.last, p.t - last.t < minSpacing {
            points[points.count - 1] = p
        } else {
            points.append(p)
        }
    }

    /// 丢掉一小时以前的点（也丢掉比现在晚一分钟以上的：时间往回调过）
    public mutating func trim(now: Double) {
        let from = now - Self.window
        if let first = points.first, first.t < from {
            points.removeFirst(points.firstIndex { $0.t >= from } ?? points.count)
        }
        if let last = points.last, last.t > now + 60 {
            points.removeAll { $0.t > now + 60 }
        }
    }

    /// 把从文件里读出来的旧记录接在前面（只要比现在最早的点还早的那部分）
    public mutating func prepend(_ older: ThermalHistory) {
        let cut = points.first?.t ?? .infinity
        points = older.points.filter { $0.t < cut } + points
    }

    /// 最近 seconds 秒里的点
    public func recent(_ seconds: Double, now: Double) -> ArraySlice<ThermalPoint> {
        let from = now - seconds
        let start = points.firstIndex { $0.t >= from } ?? points.count
        return points[start...]
    }

    /// 一段时间里的平均值（画图、悬停时看的读数）
    public struct Bucket: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var cpu: Double?
        public var gpu: Double?
        public var ssd: Double?
        public var battery: Double?
        /// 每个风扇的平均转速
        public var fans: [Double]
        public var fanLevel: Double?
        /// 这一段里有几个点
        public var count: Int

        public var middle: Double { (start + end) / 2 }
        public var hottest: Double? { [cpu, gpu, ssd, battery].compactMap { $0 }.max() }
    }

    /// 把最近 seconds 秒（到 now 为止）等分成 count 段，每段里的点取平均。没有点的段是 nil（画的时候在那里断开）
    public func buckets(_ seconds: Double, count: Int, now: Double) -> [Bucket?] {
        guard count > 0, seconds > 0 else { return [] }
        let from = now - seconds
        let width = seconds / Double(count)
        struct Sum {
            var cpu = (0.0, 0), gpu = (0.0, 0), ssd = (0.0, 0), battery = (0.0, 0), level = (0.0, 0)
            var fans: [Double] = [], fanCounts: [Int] = []
            var count = 0
        }
        func add(_ v: Double?, _ slot: inout (Double, Int)) {
            if let v { slot.0 += v; slot.1 += 1 }
        }
        var sums = [Sum](repeating: Sum(), count: count)
        for p in recent(seconds, now: now) where p.t <= now {
            let i = min(count - 1, max(0, Int((p.t - from) / width)))
            var s = sums[i]
            add(p.cpu, &s.cpu)
            add(p.gpu, &s.gpu)
            add(p.ssd, &s.ssd)
            add(p.battery, &s.battery)
            add(p.fanLevel, &s.level)
            for (k, rpm) in p.fans.enumerated() {
                if s.fans.count <= k {
                    s.fans.append(0)
                    s.fanCounts.append(0)
                }
                s.fans[k] += rpm
                s.fanCounts[k] += 1
            }
            s.count += 1
            sums[i] = s
        }
        func avg(_ slot: (Double, Int)) -> Double? { slot.1 > 0 ? slot.0 / Double(slot.1) : nil }
        return sums.enumerated().map { i, s in
            guard s.count > 0 else { return nil }
            return Bucket(start: from + Double(i) * width, end: from + Double(i + 1) * width,
                          cpu: avg(s.cpu), gpu: avg(s.gpu), ssd: avg(s.ssd), battery: avg(s.battery),
                          fans: zip(s.fans, s.fanCounts).map { $1 > 0 ? $0 / Double($1) : 0 },
                          fanLevel: avg(s.level), count: s.count)
        }
    }

    /// 最近 seconds 秒里最高的温度（几个传感器里最热的那个）
    public func peak(_ seconds: Double, now: Double) -> Double? {
        recent(seconds, now: now).compactMap(\.hottest).max()
    }

    // MARK: 存取

    /// 存到文件里的样子
    struct File: Codable {
        var version: Int
        var savedAt: Double
        var points: [Lossy<ThermalPoint>]
    }

    /// 解不开的那一个点跳过，不连累整个文件
    struct Lossy<T: Codable>: Codable {
        var value: T?
        init(_ value: T?) { self.value = value }
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
        func encode(to encoder: Encoder) throws { try value?.encode(to: encoder) }
    }

    /// 存文件用的数据（只存最近一小时的）
    public func fileData(now: Double) -> Data {
        var copy = self
        copy.trim(now: now)
        let file = File(version: Self.fileVersion, savedAt: now, points: copy.points.map { Lossy($0) })
        return (try? JSONEncoder().encode(file)) ?? Data()
    }

    /// 从文件内容读回来：没有文件、文件坏了、版本看不懂，都当没有记录（空的），不报错。
    /// 也认没有外壳、直接是一串点的写法；比自己新的版本只要还能读出点就照用（多出来的字段不管）
    public static func load(from data: Data?, now: Double) -> ThermalHistory {
        guard let data, !data.isEmpty else { return ThermalHistory() }
        let decoder = JSONDecoder()
        var points: [ThermalPoint] = []
        if let file = try? decoder.decode(File.self, from: data), file.version >= 1 {
            points = file.points.compactMap(\.value)
        } else if let list = try? decoder.decode([Lossy<ThermalPoint>].self, from: data) {
            points = list.compactMap(\.value)
        } else {
            return ThermalHistory()
        }
        var h = ThermalHistory(points: points)
        h.trim(now: now)
        return h
    }

    /// 从文件读（没有文件、读不了都是空的）
    public static func load(path: String, now: Double) -> ThermalHistory {
        load(from: FileManager.default.contents(atPath: path), now: now)
    }

    /// 写到文件（先写临时文件再换过去，写到一半退出也不会留下半个文件）
    @discardableResult
    public func save(path: String, now: Double) -> Bool {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let data = fileData(now: now)
        guard !data.isEmpty else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }

    /// 默认的文件位置
    public static var defaultPath: String { Brand.support("Monitor/thermal-history.json") }
}
