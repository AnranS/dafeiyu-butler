import Foundation

/// 背景里的星座：每个星座的主要恒星（赤经、赤纬、星等）和连线。
/// 位置是真实的星表坐标（取到 0.1′ 左右，装饰够用），所以画出来就是天上的样子；连线照常见的星座图。
public struct Constellation: Identifiable, Sendable, Equatable {
    public struct Star: Sendable, Equatable {
        /// 赤经（小时）
        public var ra: Double
        /// 赤纬（度）
        public var dec: Double
        /// 视星等：越小越亮
        public var mag: Double
    }

    /// 稳定的英文 id（存在设置里），例如 leo
    public var id: String
    /// 中文名（存的是 LKey，显示时查英文）
    public var name: String
    /// 拉丁名，例如 Leo
    public var latin: String
    public var stars: [Star]
    /// 连线：stars 里的下标。按顺序画，所以连线是一笔一笔“描”出来的
    public var lines: [(Int, Int)]
    /// 黄道星座对应的日期（月、日）：从 start 起到下一个星座的 start 之前。不是黄道星座的为 nil
    public var start: (month: Int, day: Int)?

    public static func == (a: Constellation, b: Constellation) -> Bool { a.id == b.id }

    /// 显示用的名字：中文名（英文界面里是英文名）
    public var title: String { L10n.lookup(name) }

    /// 日期范围，例如 “11月22日 – 12月21日”（非黄道星座为 nil）
    public var dateRange: String? {
        guard let s = start, let i = Constellations.zodiac.firstIndex(of: self) else { return nil }
        let next = Constellations.zodiac[(i + 1) % Constellations.zodiac.count].start!
        // 结束日 = 下一个星座开始的前一天
        var c = DateComponents()
        c.year = 2001
        c.month = next.month
        c.day = next.day - 1
        let cal = Calendar(identifier: .gregorian)
        guard let end = cal.date(from: c), let begin = cal.date(from: DateComponents(year: 2001, month: s.month, day: s.day)) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: L10n.isEnglish ? "en_US" : "zh_CN")
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return "\(f.string(from: begin)) – \(f.string(from: end))"
    }

    /// 投影到平面：以星座中心为准，东在左、北在上（和抬头看天一样），按 cos(赤纬) 压缩赤经。
    /// 返回 0…1 的坐标（左上为原点、y 向下），长宽比不变，较长的一边铺满
    public func projected() -> [(x: Double, y: Double, mag: Double)] {
        guard let first = stars.first else { return [] }
        // 赤经跨过 0 时（双鱼座）先接成连续的
        let ras = stars.map { s -> Double in
            var r = s.ra
            if r - first.ra > 12 { r -= 24 }
            if first.ra - r > 12 { r += 24 }
            return r
        }
        let ra0 = (ras.min()! + ras.max()!) / 2
        let decs = stars.map(\.dec)
        let dec0 = (decs.min()! + decs.max()!) / 2
        let k = cos(dec0 * .pi / 180)
        let pts = zip(ras, decs).map { (r, d) in (x: -(r - ra0) * 15 * k, y: -(d - dec0)) }
        let minX = pts.map(\.x).min()!, maxX = pts.map(\.x).max()!
        let minY = pts.map(\.y).min()!, maxY = pts.map(\.y).max()!
        let span = max(maxX - minX, maxY - minY, 0.0001)
        let offX = (span - (maxX - minX)) / 2, offY = (span - (maxY - minY)) / 2
        return zip(pts, stars).map { p, s in ((p.x - minX + offX) / span, (p.y - minY + offY) / span, s.mag) }
    }
}

public enum Constellations {
    private static func s(_ h: Double, _ m: Double, _ dec: Double, _ mag: Double) -> Constellation.Star {
        Constellation.Star(ra: h + m / 60, dec: dec, mag: mag)
    }

    /// 黄道十二星座（从白羊座开始）
    public static let zodiac: [Constellation] = [
        Constellation(id: "aries", name: LKey("白羊座"), latin: "Aries",
                      stars: [s(1, 53.5, 19.29, 3.9), s(1, 54.6, 20.81, 2.6), s(2, 7.2, 23.46, 2.0), s(2, 50.0, 27.26, 3.6)],
                      lines: [(0, 1), (1, 2), (2, 3)], start: (3, 21)),
        Constellation(id: "taurus", name: LKey("金牛座"), latin: "Taurus",
                      stars: [s(4, 35.9, 16.51, 0.85), s(5, 26.3, 28.61, 1.65), s(5, 37.6, 21.14, 3.0), s(4, 28.7, 15.87, 3.4),
                              s(4, 19.8, 15.63, 3.65), s(4, 22.9, 17.54, 3.8), s(4, 28.6, 19.18, 3.5), s(4, 0.7, 12.49, 3.4),
                              s(3, 27.2, 9.73, 3.7), s(3, 24.8, 9.03, 3.6), s(3, 47.5, 24.11, 2.85)],
                      lines: [(2, 0), (0, 3), (3, 4), (4, 5), (5, 6), (6, 1), (4, 7), (7, 8), (8, 9)], start: (4, 20)),
        Constellation(id: "gemini", name: LKey("双子座"), latin: "Gemini",
                      stars: [s(7, 34.6, 31.89, 1.6), s(7, 45.3, 28.03, 1.15), s(7, 11.1, 30.25, 4.4), s(6, 43.9, 25.13, 3.0),
                              s(6, 23.0, 22.51, 2.9), s(6, 14.9, 22.51, 3.3), s(7, 20.1, 21.98, 3.5), s(7, 4.1, 20.57, 3.9),
                              s(6, 37.7, 16.40, 1.9), s(6, 45.3, 12.90, 3.4)],
                      lines: [(0, 1), (0, 2), (2, 3), (3, 4), (4, 5), (1, 6), (6, 7), (7, 8), (6, 9)], start: (5, 21)),
        Constellation(id: "cancer", name: LKey("巨蟹座"), latin: "Cancer",
                      stars: [s(8, 16.5, 9.19, 3.5), s(8, 44.7, 18.15, 3.9), s(8, 58.5, 11.86, 4.25), s(8, 43.3, 21.47, 4.65),
                              s(8, 46.7, 28.76, 4.0)],
                      lines: [(0, 1), (1, 2), (1, 3), (3, 4)], start: (6, 22)),
        Constellation(id: "leo", name: LKey("狮子座"), latin: "Leo",
                      stars: [s(10, 8.4, 11.97, 1.35), s(10, 7.3, 16.76, 3.5), s(10, 20.0, 19.84, 2.0), s(10, 16.7, 23.42, 3.4),
                              s(9, 52.8, 26.01, 3.9), s(9, 45.9, 23.77, 3.0), s(11, 14.1, 20.52, 2.55), s(11, 49.1, 14.57, 2.1),
                              s(11, 14.2, 15.43, 3.3)],
                      lines: [(0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (2, 6), (6, 7), (7, 8), (8, 0), (6, 8)], start: (7, 23)),
        Constellation(id: "virgo", name: LKey("处女座"), latin: "Virgo",
                      stars: [s(11, 50.7, 1.76, 3.6), s(12, 19.9, -0.67, 3.9), s(12, 41.7, -1.45, 2.75), s(12, 55.6, 3.40, 3.4),
                              s(13, 2.2, 10.96, 2.85), s(13, 25.2, -11.16, 0.97), s(13, 34.7, -0.60, 3.4), s(14, 16.0, -6.0, 4.1),
                              s(14, 43.1, -5.66, 3.9)],
                      lines: [(0, 1), (1, 2), (2, 3), (3, 4), (2, 5), (3, 6), (6, 5), (6, 7), (7, 8)], start: (8, 23)),
        Constellation(id: "libra", name: LKey("天秤座"), latin: "Libra",
                      stars: [s(15, 4.1, -25.28, 3.3), s(14, 50.9, -16.04, 2.75), s(15, 17.0, -9.38, 2.6), s(15, 35.5, -14.79, 3.9),
                              s(15, 37.0, -28.13, 3.6), s(15, 38.7, -29.78, 3.65)],
                      lines: [(0, 1), (1, 2), (2, 3), (3, 1), (3, 4), (4, 5)], start: (9, 23)),
        Constellation(id: "scorpius", name: LKey("天蝎座"), latin: "Scorpius",
                      stars: [s(16, 5.4, -19.81, 2.6), s(16, 0.3, -22.62, 2.3), s(15, 58.9, -26.11, 2.9), s(16, 21.2, -25.59, 2.9),
                              s(16, 29.4, -26.43, 1.05), s(16, 35.9, -28.22, 2.8), s(16, 50.2, -34.29, 2.3), s(16, 51.9, -38.05, 3.0),
                              s(16, 54.6, -42.36, 3.6), s(17, 12.2, -43.24, 3.3), s(17, 37.3, -43.0, 1.85), s(17, 47.6, -40.13, 3.0),
                              s(17, 42.5, -39.03, 2.4), s(17, 33.6, -37.10, 1.6), s(17, 30.8, -37.30, 2.7)],
                      lines: [(0, 1), (1, 2), (1, 3), (3, 4), (4, 5), (5, 6), (6, 7), (7, 8), (8, 9), (9, 10), (10, 11), (11, 12),
                              (12, 13), (13, 14)], start: (10, 24)),
        Constellation(id: "sagittarius", name: LKey("射手座"), latin: "Sagittarius",
                      stars: [s(18, 5.8, -30.42, 3.0), s(18, 24.2, -34.38, 1.85), s(18, 21.0, -29.83, 2.7), s(18, 28.0, -25.42, 2.8),
                              s(18, 45.7, -26.99, 3.15), s(18, 55.3, -26.30, 2.05), s(19, 6.9, -27.67, 3.3), s(19, 2.6, -29.88, 2.6)],
                      lines: [(0, 1), (0, 2), (2, 1), (2, 3), (3, 4), (4, 5), (5, 6), (6, 7), (7, 4), (7, 1)], start: (11, 22)),
        Constellation(id: "capricornus", name: LKey("摩羯座"), latin: "Capricornus",
                      stars: [s(20, 18.0, -12.54, 3.6), s(20, 21.0, -14.78, 3.05), s(20, 46.1, -25.27, 4.1), s(20, 51.8, -26.92, 4.1),
                              s(21, 26.7, -22.41, 3.75), s(21, 47.0, -16.13, 2.85), s(21, 40.1, -16.66, 3.7), s(21, 6.0, -17.23, 4.1)],
                      lines: [(0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (5, 6), (6, 7), (7, 0)], start: (12, 22)),
        Constellation(id: "aquarius", name: LKey("水瓶座"), latin: "Aquarius",
                      stars: [s(20, 47.7, -9.50, 3.75), s(21, 31.6, -5.57, 2.9), s(22, 5.8, -0.32, 2.95), s(22, 21.6, -1.39, 3.85),
                              s(22, 28.8, -0.02, 3.65), s(22, 35.4, -0.12, 4.0), s(22, 25.3, 1.38, 4.6), s(22, 16.8, -7.78, 4.15),
                              s(22, 52.6, -7.58, 3.7), s(23, 14.0, -6.05, 4.2), s(22, 49.6, -13.59, 4.0), s(22, 54.6, -15.82, 3.25),
                              s(23, 9.4, -21.17, 3.65)],
                      lines: [(0, 1), (1, 2), (2, 3), (3, 4), (4, 5), (3, 6), (1, 7), (7, 8), (8, 9), (8, 10), (10, 11), (11, 12)],
                      start: (1, 20)),
        Constellation(id: "pisces", name: LKey("双鱼座"), latin: "Pisces",
                      stars: [s(23, 17.2, 3.28, 3.7), s(23, 28.0, 6.38, 4.3), s(23, 40.0, 5.63, 4.1), s(23, 42.0, 1.78, 4.5),
                              s(23, 27.0, 1.26, 4.9), s(23, 59.3, 6.86, 4.0), s(0, 48.7, 7.59, 4.4), s(1, 2.9, 7.89, 4.3),
                              s(1, 41.4, 5.49, 4.45), s(2, 2.0, 2.76, 3.8), s(1, 45.4, 9.16, 4.25), s(1, 31.5, 15.35, 3.6),
                              s(1, 13.7, 24.58, 4.65), s(1, 19.5, 27.26, 4.75), s(1, 11.7, 30.09, 4.5)],
                      lines: [(0, 1), (1, 2), (2, 3), (3, 4), (4, 0), (2, 5), (5, 6), (6, 7), (7, 8), (8, 9), (9, 10), (10, 11),
                              (11, 12), (12, 13), (13, 14), (14, 12)], start: (2, 19)),
    ]

    /// 另外两个人人认得的：猎户座、北斗七星
    public static let extras: [Constellation] = [
        Constellation(id: "orion", name: LKey("猎户座"), latin: "Orion",
                      stars: [s(5, 35.1, 9.93, 3.4), s(5, 55.2, 7.41, 0.5), s(5, 25.1, 6.35, 1.65), s(5, 32.0, -0.30, 2.25),
                              s(5, 36.2, -1.20, 1.7), s(5, 40.8, -1.94, 1.75), s(5, 47.8, -9.67, 2.05), s(5, 14.5, -8.20, 0.15)],
                      lines: [(0, 1), (0, 2), (1, 2), (1, 5), (2, 3), (3, 4), (4, 5), (5, 6), (3, 7)], start: nil),
        Constellation(id: "dipper", name: LKey("北斗七星"), latin: "Big Dipper",
                      stars: [s(11, 3.7, 61.75, 1.8), s(11, 1.8, 56.38, 2.35), s(11, 53.8, 53.69, 2.4), s(12, 15.4, 57.03, 3.3),
                              s(12, 54.0, 55.96, 1.75), s(13, 23.9, 54.93, 2.25), s(13, 47.5, 49.31, 1.85)],
                      lines: [(0, 1), (1, 2), (2, 3), (3, 0), (3, 4), (4, 5), (5, 6)], start: nil),
    ]

    public static let all: [Constellation] = zodiac + extras

    public static func named(_ id: String) -> Constellation? { all.first { $0.id == id } }

    /// 这一天在哪个黄道星座的日子里（按常见的星座日期）
    public static func season(for date: Date, calendar: Calendar = .current) -> Constellation {
        let c = calendar.dateComponents([.month, .day], from: date)
        let key = (c.month ?? 1) * 100 + (c.day ?? 1)
        // 按开始日期排好，找最后一个开始日不晚于今天的；都晚于（1 月 1–19 日）就是摩羯座
        let sorted = zodiac.sorted { ($0.start!.month * 100 + $0.start!.day) < ($1.start!.month * 100 + $1.start!.day) }
        return sorted.last { $0.start!.month * 100 + $0.start!.day <= key } ?? sorted.last!
    }

    /// 自动轮换的下一个（按 all 的顺序循环）
    public static func next(after id: String) -> Constellation {
        let i = all.firstIndex { $0.id == id } ?? -1
        return all[(i + 1) % all.count]
    }
}

/// 背景用哪个星座
public enum ConstellationMode: Equatable, Sendable {
    /// 隔一段时间换下一个
    case rotate
    /// 跟着日期：今天在哪个星座的日子里就是哪个
    case season
    /// 固定一个
    case fixed(String)

    /// 存在设置里的写法：rotate / season / 星座 id
    public init(raw: String) {
        switch raw {
        case "rotate", "": self = .rotate
        case "season": self = .season
        default: self = Constellations.named(raw) != nil ? .fixed(raw) : .rotate
        }
    }

    public var raw: String {
        switch self {
        case .rotate: return "rotate"
        case .season: return "season"
        case .fixed(let id): return id
        }
    }
}
