import XCTest
@testable import PomeloCore

final class ConstellationTests: XCTestCase {
    func testDataIsConsistent() {
        XCTAssertEqual(Constellations.zodiac.count, 12)
        XCTAssertEqual(Set(Constellations.all.map(\.id)).count, Constellations.all.count, "id 不能重复")
        for c in Constellations.all {
            XCTAssertGreaterThanOrEqual(c.stars.count, 4, c.id)
            XCTAssertFalse(c.lines.isEmpty, c.id)
            for (a, b) in c.lines {
                XCTAssertTrue(c.stars.indices.contains(a) && c.stars.indices.contains(b), "\(c.id) 连线下标越界")
                XCTAssertNotEqual(a, b, c.id)
            }
            // 每颗星都至少连着一根线（昴星团这种单独的亮点除外）
            let linked = Set(c.lines.flatMap { [$0.0, $0.1] })
            XCTAssertGreaterThanOrEqual(linked.count, c.stars.count - 1, c.id)
        }
        XCTAssertTrue(Constellations.zodiac.allSatisfy { $0.start != nil })
        XCTAssertTrue(Constellations.extras.allSatisfy { $0.start == nil && $0.dateRange == nil })
    }

    func testProjectionFitsAndKeepsShape() {
        for c in Constellations.all {
            let p = c.projected()
            XCTAssertEqual(p.count, c.stars.count)
            let xs = p.map(\.x), ys = p.map(\.y)
            XCTAssertTrue((xs + ys).allSatisfy { $0 >= -1e-9 && $0 <= 1 + 1e-9 }, c.id)
            // 较长的一边铺满 0…1
            XCTAssertEqual(max(xs.max()! - xs.min()!, ys.max()! - ys.min()!), 1, accuracy: 1e-9, c.id)
        }
        // 北在上：猎户座的参宿四（北边）在参宿七（南边）上面；东在左：参宿四（赤经大）在参宿七左边
        let orion = Constellations.named("orion")!.projected()
        XCTAssertLessThan(orion[1].y, orion[7].y)
        XCTAssertLessThan(orion[1].x, orion[7].x)
        // 双鱼座的赤经跨过 0 时：两条鱼挨在一起，不会被甩到画面两头
        let pisces = Constellations.named("pisces")!
        let ras = pisces.stars.map { $0.ra > 12 ? $0.ra - 24 : $0.ra }
        XCTAssertLessThan(ras.max()! - ras.min()!, 4)
        let pp = pisces.projected()
        XCTAssertGreaterThan(pp[11].x, -0.01)   // 不越界就说明接上了
    }

    func testSeasonByDate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        func on(_ m: Int, _ d: Int) -> String {
            Constellations.season(for: cal.date(from: DateComponents(year: 2026, month: m, day: d, hour: 12))!, calendar: cal).id
        }
        XCTAssertEqual(on(12, 16), "sagittarius")
        XCTAssertEqual(on(12, 21), "sagittarius")
        XCTAssertEqual(on(12, 22), "capricornus")
        XCTAssertEqual(on(1, 1), "capricornus")
        XCTAssertEqual(on(1, 19), "capricornus")
        XCTAssertEqual(on(1, 20), "aquarius")
        XCTAssertEqual(on(3, 20), "pisces")
        XCTAssertEqual(on(3, 21), "aries")
        XCTAssertEqual(on(7, 23), "leo")
        XCTAssertEqual(on(10, 23), "libra")
        XCTAssertEqual(on(10, 24), "scorpius")
    }

    func testModeAndRotation() {
        XCTAssertEqual(ConstellationMode(raw: "rotate"), .rotate)
        XCTAssertEqual(ConstellationMode(raw: ""), .rotate)
        XCTAssertEqual(ConstellationMode(raw: "season"), .season)
        XCTAssertEqual(ConstellationMode(raw: "leo"), .fixed("leo"))
        // 不认识的（以后删掉的星座）按轮换
        XCTAssertEqual(ConstellationMode(raw: "unicorn"), .rotate)
        XCTAssertEqual(ConstellationMode(raw: "orion").raw, "orion")
        // 轮换按顺序走一圈回到开头
        var id = Constellations.all[0].id
        for _ in 0..<Constellations.all.count { id = Constellations.next(after: id).id }
        XCTAssertEqual(id, Constellations.all[0].id)
        XCTAssertEqual(Constellations.next(after: "nope").id, Constellations.all[0].id)
    }
}
