import XCTest
@testable import PomeloCore

final class SpeedTestTests: XCTestCase {
    private func tempDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dfy-speed-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }

    func testDiskRunMeasuresAndCleansUp() throws {
        let dir = try tempDir()
        // 上次中途退出留下的测试文件会被清掉；别的文件不动
        FileManager.default.createFile(atPath: dir + "/.dafeiyu-speedtest-old.tmp", contents: Data([1]))
        FileManager.default.createFile(atPath: dir + "/keep.txt", contents: Data([1]))
        var phases: [DiskSpeedTest.Phase] = []
        var last = 0.0
        let r = try DiskSpeedTest.run(directory: dir, volumeName: "Test", size: 16 << 20, available: 1 << 40, total: 1 << 30,
                                      randomSeconds: 0.2, minimumSeconds: 0.05, progress: { p in
            if p.phaseDone { phases.append(p.phase) }
            XCTAssertGreaterThanOrEqual(p.fraction, last - 1e-9)
            last = p.fraction
        })
        XCTAssertEqual(phases, DiskSpeedTest.Phase.allCases)
        XCTAssertEqual(last, 1, accuracy: 1e-9)
        for v in [r.seqWrite, r.seqRead, r.randomWrite, r.randomRead] { XCTAssertGreaterThan(v, 0) }
        XCTAssertEqual(r.sizeBytes, 16 << 20)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), ["keep.txt"])
    }

    func testDiskRefusesWhenSpaceIsShort() throws {
        let dir = try tempDir()
        XCTAssertThrowsError(try DiskSpeedTest.run(directory: dir, volumeName: "Test", size: 1 << 30, available: 2 << 30, total: 100 << 30)) {
            XCTAssertEqual($0 as? DiskSpeedError, .notEnoughSpace(need: DiskSpeedTest.requiredSpace(size: 1 << 30, total: 100 << 30), free: 2 << 30))
        }
        XCTAssertEqual(DiskSpeedTest.requiredSpace(size: 1 << 30, total: 20 << 30), 3 << 30)
        XCTAssertEqual(DiskSpeedTest.requiredSpace(size: 1 << 30, total: 1000 << 30), (1 << 30) + (1000 << 30) / 20)
    }

    func testDiskStopDeletesTestFile() throws {
        let dir = try tempDir()
        XCTAssertThrowsError(try DiskSpeedTest.run(directory: dir, volumeName: "Test", size: 64 << 20, available: 1 << 40, total: 1 << 30,
                                                   isCancelled: { true })) {
            XCTAssertEqual($0 as? DiskSpeedError, .cancelled)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), [])
    }

    func testDiskUnwritableDirectory() {
        XCTAssertThrowsError(try DiskSpeedTest.run(directory: "/nonexistent-\(UUID().uuidString)", volumeName: "X", size: 16 << 20,
                                                   available: 1 << 40, total: 1 << 30)) {
            guard case .cannotCreate = $0 as? DiskSpeedError else { return XCTFail("\($0)") }
        }
    }

    func testNetworkParse() throws {
        let json = """
        {"base_rtt": 91.05, "dl_throughput": 407538368, "ul_throughput": 62233900, "responsiveness": 396.94,
         "interface_name": "en1", "dl_flows": 10, "il_h2_req_resp": [82.6, 84.5],
         "other": {"interface-type": {"wifi": 181}, "protocols_seen": {"h2": 181}}}
        """
        let r = try NetworkSpeedTest.parse(Data(json.utf8))
        XCTAssertEqual(r.download, 407.538368, accuracy: 1e-6)
        XCTAssertEqual(r.upload, 62.2339, accuracy: 1e-6)
        XCTAssertEqual(r.responsiveness ?? 0, 396.94, accuracy: 1e-6)
        XCTAssertEqual(r.idleLatency ?? 0, 91.05, accuracy: 1e-6)
        XCTAssertEqual(r.loadedLatency ?? 0, 60_000 / 396.94, accuracy: 1e-6)
        XCTAssertEqual(r.interface, "en1")
        XCTAssertEqual(r.interfaceType, "wifi")
        XCTAssertEqual(r.interfaceTitle, "Wi-Fi")
        XCTAssertEqual(NetworkSpeedTest.Grade(rpm: 396.94), .medium)
        XCTAssertEqual(NetworkSpeedTest.Grade(rpm: 1000), .high)
        XCTAssertEqual(NetworkSpeedTest.Grade(rpm: 120), .low)
    }

    func testNetworkParseErrors() {
        XCTAssertThrowsError(try NetworkSpeedTest.parse(Data(#"{"error_code": -1009, "error_domain": "NSURLErrorDomain"}"#.utf8))) {
            XCTAssertEqual($0 as? NetworkSpeedError, .failed("NSURLErrorDomain -1009"))
        }
        XCTAssertThrowsError(try NetworkSpeedTest.parse(Data("not json".utf8)))
        XCTAssertThrowsError(try NetworkSpeedTest.parse(Data(#"{"base_rtt": 10}"#.utf8)))
    }

    func testSpeedText() {
        XCTAssertEqual(SpeedText.disk(29.5), "29.5 MB/s")
        XCTAssertEqual(SpeedText.disk(10673), "10.7 GB/s")
        XCTAssertEqual(SpeedText.network(96.8), "96.8 Mbps")
        XCTAssertEqual(SpeedText.network(512.4), "512 Mbps")
        XCTAssertEqual(SpeedText.network(1250), "1.25 Gbps")
        XCTAssertEqual(SpeedText.size(256 << 20), "256 MB")
        XCTAssertEqual(SpeedText.size(4 << 30), "4 GB")
    }
}
