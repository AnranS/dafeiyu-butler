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

    func testNetworkParseApple() throws {
        // 苹果分配的节点：下载上传一起测，test_endpoint 记下来
        let json = """
        {"base_rtt": 250.4, "dl_throughput": 106100000, "ul_throughput": 149000000, "responsiveness": 189.0,
         "interface_name": "en0", "test_endpoint": "jptyo7-edge-fx-021.aaplimg.com", "other": {"interface-type": {"wifi": 8}}}
        """
        let r = try NetworkSpeedTest.parse(Data(json.utf8))
        XCTAssertEqual(r.serverKind, .apple)
        XCTAssertEqual(r.appleEndpoint, "jptyo7-edge-fx-021.aaplimg.com")
        XCTAssertEqual(r.appleEndpointTitle, "苹果东京节点")
        XCTAssertEqual(r.downloadServerTitle, "苹果东京节点")
        XCTAssertNil(r.fellBack)
    }

    func testNetworkParseNearby() throws {
        // 就近节点只测下载（响应能力叫 dl_responsiveness，没有 test_endpoint）；上传在苹果分配的节点上单独测
        let download = """
        {"base_rtt": 23.5, "dl_throughput": 116300000, "dl_responsiveness": 110.1, "interface_name": "en0",
         "other": {"interface-type": {"wifi": 8}}}
        """
        let upload = """
        {"base_rtt": 89.4, "ul_throughput": 149000000, "ul_responsiveness": 356.6, "interface_name": "en0",
         "test_endpoint": "jptyo7-edge-fx-021.aaplimg.com"}
        """
        let r = try NetworkSpeedTest.parseNearby(download: Data(download.utf8), upload: Data(upload.utf8))
        XCTAssertEqual(r.download, 116.3, accuracy: 1e-6)
        XCTAssertEqual(r.upload, 149, accuracy: 1e-6)
        // 延迟、响应能力取就近那一次
        XCTAssertEqual(r.idleLatency ?? 0, 23.5, accuracy: 1e-6)
        XCTAssertEqual(r.responsiveness ?? 0, 110.1, accuracy: 1e-6)
        XCTAssertEqual(r.interfaceTitle, "Wi-Fi")
        XCTAssertEqual(r.serverKind, .nearby)
        XCTAssertEqual(r.downloadServerTitle, "就近节点")
        XCTAssertEqual(r.appleEndpointTitle, "苹果东京节点")

        // 就近节点下载是 0、或者报错（比如上传被拒的 413）：算没测成
        XCTAssertThrowsError(try NetworkSpeedTest.parseNearby(download: Data(#"{"dl_throughput": 0}"#.utf8), upload: Data(upload.utf8)))
        XCTAssertThrowsError(try NetworkSpeedTest.parseNearby(
            download: Data(#"{"dl_throughput": 4782485, "error_code": 1003, "error_domain": "NetworkQualityErrorDomain"}"#.utf8),
            upload: Data(upload.utf8)))
        // 上传那一次没拿到结果
        XCTAssertThrowsError(try NetworkSpeedTest.parseNearby(download: Data(download.utf8), upload: Data(#"{"base_rtt": 80}"#.utf8)))
    }

    func testNearbyConfigHasNoPinnedEndpoint() throws {
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(NetworkSpeedTest.nearbyConfig.utf8)) as? [String: Any])
        // 不写 test_endpoint，测速域名才会按 DNS 就近解析
        XCTAssertNil(obj["test_endpoint"])
        let urls = try XCTUnwrap(obj["urls"] as? [String: String])
        XCTAssertEqual(Set(urls.keys), ["small_https_download_url", "large_https_download_url", "https_upload_url",
                                        "small_download_url", "large_download_url", "upload_url"])
        XCTAssertTrue(urls.values.allSatisfy { $0.hasPrefix("https://mensura.cdn-apple.com/") })
    }

    func testEndpointCityAndOldHistory() throws {
        XCTAssertEqual(NetworkSpeedTest.endpointCity("jptyo7-edge-fx-049.aaplimg.com"), "东京")
        XCTAssertEqual(NetworkSpeedTest.endpointCity("hkhkg1-edge-bx-001.aaplimg.com"), "香港")
        XCTAssertNil(NetworkSpeedTest.endpointCity("xxzzz1-edge.aaplimg.com"))
        XCTAssertNil(NetworkSpeedTest.endpointCity("a1.b"))
        // 以前存的测速记录没有 server / appleEndpoint：照样读得出来，按苹果分配算
        let old = #"{"date": 0, "download": 300, "upload": 40, "responsiveness": 500, "idleLatency": 90, "interface": "en0", "interfaceType": "wifi"}"#
        let r = try JSONDecoder().decode(NetworkSpeedResult.self, from: Data(old.utf8))
        XCTAssertEqual(r.serverKind, .apple)
        XCTAssertEqual(r.downloadServerTitle, "苹果分配的节点")
        XCTAssertNil(r.fellBack)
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
