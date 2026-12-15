import XCTest
@testable import PomeloCore

/// 外置硬盘（卷列表）、JSON 文件留底、后台采样的网卡计数
final class VolumeAndStoreTests: XCTestCase {
    private func tempDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dfy-store-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }

    // MARK: 卷

    func testVolumeClassification() {
        typealias Facts = Volumes.DeviceFacts
        XCTAssertEqual(Volumes.classify(isRoot: true, isLocal: true, facts: Facts()), .startup)
        XCTAssertEqual(Volumes.classify(isRoot: false, isLocal: false, facts: Facts()), .network, "不是本地文件系统就是网络共享")
        // 外置 NVMe 硬盘盒：不是内置、不可拔介质
        XCTAssertEqual(Volumes.classify(isRoot: false, isLocal: true,
                                        facts: Facts(isInternal: false, deviceProtocol: "PCI-Express")), .external)
        XCTAssertEqual(Volumes.classify(isRoot: false, isLocal: true,
                                        facts: Facts(isInternal: false, isRemovable: true, isEjectable: true, deviceProtocol: "USB")), .external)
        // 内置的第二个分区
        XCTAssertEqual(Volumes.classify(isRoot: false, isLocal: true,
                                        facts: Facts(isInternal: true, deviceProtocol: "Apple Fabric")), .internalDisk)
        // 机身 SD 卡槽：设备是内置的，但卡能拔，当外置盘看
        XCTAssertEqual(Volumes.classify(isRoot: false, isLocal: true,
                                        facts: Facts(isInternal: true, isRemovable: true, isEjectable: true, deviceProtocol: "Secure Digital")), .external)
        // 挂载的 .dmg
        XCTAssertEqual(Volumes.classify(isRoot: false, isLocal: true,
                                        facts: Facts(isRemovable: true, isEjectable: true, deviceProtocol: "Virtual Interface", model: "Disk Image")), .diskImage)
        XCTAssertEqual(Volumes.classify(isRoot: false, isLocal: true, facts: Facts(model: "Disk Image ")), .diskImage)
        // 查不到设备信息：/Volumes 下面的本地卷按外置算
        XCTAssertEqual(Volumes.classify(isRoot: false, isLocal: true, facts: Facts()), .external)
    }

    func testVolumeNumbersAndNames() {
        var v = VolumeInfo(name: "T7", mountPath: "/Volumes/T7", total: 2_000_000_000_000, free: 860_000_000_000,
                           kind: .external, fileSystem: "exfat", connection: "USB")
        XCTAssertEqual(v.used, 1_140_000_000_000)
        XCTAssertEqual(v.freePercent, 43)
        XCTAssertEqual(v.usedFraction, 0.57, accuracy: 0.001)
        XCTAssertFalse(v.isLow)
        XCTAssertEqual(v.fileSystemName, "ExFAT")
        XCTAssertTrue(v.summary.contains("ExFAT") && v.summary.contains("USB"))

        v.free = 15_000_000_000
        XCTAssertTrue(v.isLow, "大盘剩余不到 20 GB 算空间不足")
        // 小盘按 10% 算：32 GB 的 U 盘剩 5 GB 不算不足，剩 2 GB 才算
        var small = VolumeInfo(name: "U", mountPath: "/Volumes/U", total: 32_000_000_000, free: 5_000_000_000, kind: .external, fileSystem: "msdos")
        XCTAssertFalse(small.isLow)
        small.free = 2_000_000_000
        XCTAssertTrue(small.isLow)
        // 容量为 0 的不会除零
        let empty = VolumeInfo(name: "x", mountPath: "/Volumes/x", total: 0, free: 0, kind: .network, fileSystem: "smbfs")
        XCTAssertEqual(empty.usedFraction, 0)
        XCTAssertEqual(empty.freePercent, 0)
        XCTAssertFalse(empty.isLow)

        XCTAssertEqual(Volumes.fileSystemName("apfs"), "APFS")
        XCTAssertEqual(Volumes.fileSystemName("hfs"), "HFS+")
        XCTAssertEqual(Volumes.fileSystemName("msdos"), "FAT")
        XCTAssertEqual(Volumes.fileSystemName("smbfs"), "SMB")
        XCTAssertEqual(Volumes.fileSystemName("zfs"), "ZFS", "不认识的类型原样大写")
        XCTAssertNil(Volumes.connectionName("Apple Fabric"), "内部总线不显示")
        XCTAssertNil(Volumes.connectionName(nil))
        XCTAssertEqual(Volumes.connectionName("Thunderbolt"), "Thunderbolt")
    }

    func testMountedVolumesAlwaysListTheStartupDiskFirst() {
        let list = Volumes.mounted()
        XCTAssertEqual(list.first?.kind, .startup)
        XCTAssertEqual(list.first?.mountPath, "/")
        XCTAssertGreaterThan(list.first?.total ?? 0, 0)
        XCTAssertEqual(list.filter { $0.kind == .startup }.count, 1)
        XCTAssertFalse(list.contains { $0.kind == .diskImage }, "默认不列挂载的磁盘映像")
        for v in list {
            XCTAssertGreaterThan(v.total, 0)
            XCTAssertLessThanOrEqual(v.free, v.total)
            XCTAssertTrue(v.mountPath == "/" || v.mountPath.hasPrefix("/Volumes/"))
        }
    }

    func testVolumeContainingPath() {
        let a = VolumeInfo(name: "A", mountPath: "/Volumes/A", total: 10, free: 5, kind: .external, fileSystem: "apfs")
        let ab = VolumeInfo(name: "AB", mountPath: "/Volumes/AB", total: 10, free: 5, kind: .external, fileSystem: "apfs")
        XCTAssertEqual(Volumes.volume(containing: "/Volumes/A/photos/x.jpg", in: [a, ab])?.name, "A")
        XCTAssertEqual(Volumes.volume(containing: "/Volumes/AB", in: [a, ab])?.name, "AB", "前缀相同的另一个卷不能认错")
        XCTAssertNil(Volumes.volume(containing: "/Users/someone/file", in: [a, ab]))
    }

    /// 外置盘上常见的文件系统不报“占用空间”时，按文件长度算，不能整盘都是 0
    func testTreeScanCountsFileSizes() throws {
        let dir = try tempDir()
        try Data(count: 300_000).write(to: URL(fileURLWithPath: dir + "/a.bin"))
        try FileManager.default.createDirectory(atPath: dir + "/sub", withIntermediateDirectories: true)
        try Data(count: 120_000).write(to: URL(fileURLWithPath: dir + "/sub/b.bin"))
        let root = TreeScanner.scan(root: dir, cancel: CancelToken(), progress: { _ in })
        XCTAssertEqual(root.fileCount, 2)
        XCTAssertGreaterThanOrEqual(root.size, 420_000)
    }

    // MARK: JSON 文件留底

    private struct Item: Codable, Equatable { var name: String; var count: Int }

    func testJSONFileLoadsValidFile() throws {
        let path = try tempDir() + "/items.json"
        try JSONEncoder().encode([Item(name: "a", count: 1)]).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(JSONFile.load([Item].self, from: path), [Item(name: "a", count: 1)])
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "读得出来的文件不动它")
    }

    func testJSONFileMissingOrEmptyIsJustNil() throws {
        let dir = try tempDir()
        XCTAssertNil(JSONFile.load([Item].self, from: dir + "/nothing.json"))
        let empty = dir + "/empty.json"
        FileManager.default.createFile(atPath: empty, contents: Data())
        XCTAssertNil(JSONFile.load([Item].self, from: empty))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir).sorted(), ["empty.json"], "空文件不用留底")
    }

    func testJSONFileKeepsUndecodableFile() throws {
        let dir = try tempDir()
        let path = dir + "/library.json"
        let broken = Data(#"{"favorites": [{"id": "x""#.utf8)   // 写到一半
        try broken.write(to: URL(fileURLWithPath: path))
        XCTAssertNil(JSONFile.load([Item].self, from: path))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir)
        XCTAssertEqual(names.count, 1)
        XCTAssertTrue(names[0].hasPrefix("library.json.corrupt-"), "解不开的文件要改名留着，不能等下一次保存把它盖掉")
        XCTAssertEqual(FileManager.default.contents(atPath: dir + "/" + names[0]), broken)
    }

    func testJSONFileKeepsOnlyAFewCorruptCopies() throws {
        let dir = try tempDir()
        let path = dir + "/history.json"
        for i in 0..<6 {
            try Data("broken \(i)".utf8).write(to: URL(fileURLWithPath: path))
            let kept = JSONFile.quarantine(path, now: Date(timeIntervalSince1970: 1_700_000_000 + Double(i)))
            XCTAssertNotNil(kept)
            // 让修改时间有先后
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(i))],
                                                  ofItemAtPath: kept!)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir).sorted()
        XCTAssertEqual(names.count, JSONFile.keptCopies)
        XCTAssertTrue(names.contains("history.json.corrupt-1700000005"), "最新的一份一定留着")
    }

    func testWallpaperLibraryIsNotOverwrittenWhenUndecodable() throws {
        let dir = try tempDir()
        let path = dir + "/library.json"
        try Data("not json at all".utf8).write(to: URL(fileURLWithPath: path))
        let lib = WallpaperLibrary.load(from: path)
        XCTAssertTrue(lib.favorites.isEmpty)
        lib.save(to: path)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir).sorted()
        XCTAssertEqual(names.count, 2, "新的空文件 + 留底的旧文件")
        XCTAssertTrue(names.contains { $0.hasPrefix("library.json.corrupt-") })
    }

    // MARK: 网卡计数

    func testInterfaceCountersUseCachedPhysicalIndexes() {
        let a = SystemSampler.physicalInterfaceIndexes(now: 100)
        let b = SystemSampler.physicalInterfaceIndexes(now: 105)
        XCTAssertEqual(a, b, "10 秒内用缓存")
        _ = SystemSampler.physicalInterfaceIndexes(now: 200)
        let first = SystemSampler.interfaceCounters()
        let second = SystemSampler.interfaceCounters()
        XCTAssertGreaterThanOrEqual(second.down, first.down)
        XCTAssertGreaterThanOrEqual(second.up, first.up)
    }

    func testSensorIntervalSlowsBackgroundReads() {
        let sampler = SystemSampler()
        let first = sampler.sample(includeProcesses: false, sensorInterval: 3600)
        let second = sampler.sample(includeProcesses: false, sensorInterval: 3600)
        XCTAssertEqual(first.sensors.cpu, second.sensors.cpu, "间隔没到，直接用上一次的读数")
    }
}
