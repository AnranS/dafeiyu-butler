import XCTest
@testable import PomeloCore

final class MenuBarTemperatureTests: XCTestCase {
    func testStoredPreferenceDefaultsToAverage() {
        XCTAssertEqual(MenuBarTemperatureMode(stored: nil), .average)
        XCTAssertEqual(MenuBarTemperatureMode(stored: "invalid"), .average)
        XCTAssertEqual(MenuBarTemperatureMode(stored: "avg"), .average)
        XCTAssertEqual(MenuBarTemperatureMode(stored: "max"), .hottest)
    }

    func testHottestUsesCPUMaxEvenWhenOtherSensorsAreHotter() {
        var sensors = SensorStat()
        sensors.cpu = 45
        sensors.cpuMax = 56
        sensors.efficiencyCores = 60
        sensors.gpu = 75

        XCTAssertEqual(MenuBarTemperatureMode.average.value(in: sensors), 45)
        XCTAssertEqual(MenuBarTemperatureMode.hottest.value(in: sensors), 56)
    }

    func testMissingCPUMaxFallsBackToAverageOnly() {
        var sensors = SensorStat()
        sensors.gpu = 75
        XCTAssertNil(MenuBarTemperatureMode.average.value(in: sensors))
        XCTAssertNil(MenuBarTemperatureMode.hottest.value(in: sensors))

        sensors.cpu = 48.5
        XCTAssertEqual(MenuBarTemperatureMode.hottest.value(in: sensors), 48.5)
    }
}
