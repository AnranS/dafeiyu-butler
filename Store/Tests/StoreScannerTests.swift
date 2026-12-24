import XCTest
@testable import DafeiyuStore

final class StoreScannerTests: XCTestCase {
    private let fm = FileManager.default
    private var area: URL!
    private var root: URL!

    override func setUpWithError() throws {
        // URL.resolvingSymlinksInPath() may retain the /var alias on macOS.
        let temporary = try XCTUnwrap(Paths.realpath(fm.temporaryDirectory.path))
        area = URL(fileURLWithPath: temporary, isDirectory: true).appendingPathComponent(UUID().uuidString)
        root = area.appendingPathComponent("Selected")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let area { try fm.removeItem(at: area) }
    }

    @discardableResult
    private func write(_ name: String, _ value: String = "contents") throws -> URL {
        let file = root.appendingPathComponent(name)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: file)
        return file
    }

    private func scan() async throws -> StoreScanResult {
        try await StoreScanner.scan(root: root, minimumLargeBytes: 1, minimumDuplicateBytes: 1)
    }

    @MainActor
    func testSelectionUsesAllocatedBytesAcrossBothLists() async throws {
        let a = try write("a"), b = try write("b")
        for url in [a, b] {
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 2_000_001)
            try handle.close()
        }
        let snapshot = try await scan()
        let large = try XCTUnwrap(snapshot.largeFiles.first { $0.path == a.path })
        let duplicate = try XCTUnwrap(snapshot.duplicates.first?.files.first { $0.path == a.path })
        XCTAssertNotEqual(large.size, duplicate.size)
        let session = StoreSession()
        session.applyScan(snapshot)
        for pane in [StorePane.large, .duplicates] {
            session.pane = pane
            session.setSelected(true, path: pane == .large ? large.path : duplicate.path)
            XCTAssertEqual(session.selected, [a.path: large.size])
            XCTAssertTrue(session.mustKeep(b.path))
            session.clearSelection()
        }
        session.setSelected(true, path: root.path + "/unlisted")
        XCTAssertTrue(session.selected.isEmpty)
    }

    func testSampleRejectsDistinctEndsAndConfirmsMatchingSamplesInFull() async throws {
        let length = 2_000_000
        let contents = Data(repeating: 7, count: length)
        for (name, index) in [("head", 0), ("tail", length - 1), ("middle", length / 2)] {
            var different = contents
            different[index] = 8
            try different.write(to: root.appendingPathComponent(name))
        }
        for name in ["first", "second"] { try contents.write(to: root.appendingPathComponent(name)) }
        let updates = Locked([StoreScanProgress]())
        let result = try await StoreScanner.scan(root: root) { progress in
            if progress.fraction != nil { updates.withLock { $0.append(progress) } }
        }
        XCTAssertEqual(result.duplicates.count, 1)
        XCTAssertEqual(result.duplicates.first?.files.map(\.name), ["first", "second"])
        XCTAssertEqual(result.skippedCount, 0)
        // All five are sampled. Only the three with matching ends are read in full.
        let history = updates.value_
        XCTAssertEqual(history.last?.comparedBytes, Int64(5 * 128 * 1024 + 3 * length))
        let fractions = history.compactMap(\.fraction)
        XCTAssertEqual(fractions.first, 0)
        XCTAssertEqual(fractions.last, 1)
        XCTAssertEqual(fractions, fractions.sorted())
    }

    func testSmallFilesReadOnlyOnceAndComparisonIsCancellable() async throws {
        let contents = Data(repeating: 7, count: 128 * 1024)
        for name in ["a", "b"] { try contents.write(to: root.appendingPathComponent(name)) }
        let bytes = Locked(Int64(0))
        let result = try await StoreScanner.scan(root: root, minimumDuplicateBytes: 1) { progress in
            bytes.withLock { $0 = progress.comparedBytes }
        }
        XCTAssertEqual(result.duplicates.count, 1)
        XCTAssertEqual(bytes.value_, Int64(2 * contents.count))
        let selected = try XCTUnwrap(root)
        let job = Task {
            try await StoreScanner.scan(root: selected, minimumDuplicateBytes: 1) { progress in
                if progress.fraction == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await job.value
            XCTFail("Cancellation at comparison start should stop the scan")
        } catch is CancellationError {}
    }

    func testSinglePassResultsAndExclusions() async throws {
        let a = try write("a.txt")
        let b = try write("资料/两 份 #1.txt")
        let c = try write("different.txt", "12345678")
        try write(".hidden")
        try write("Photos.photoslibrary/items/image.dat")
        try write("App.app/Contents/Resources/data")
        try write("empty.txt", "")
        let outside = area.appendingPathComponent("other.txt")
        try Data("contents".utf8).write(to: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("pointer"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("cycle"), withDestinationURL: root)
        let result = try await scan()
        XCTAssertEqual(result.tree.fileCount, 4)
        XCTAssertEqual(result.skippedCount, 5)
        XCTAssertEqual(Set(result.largeFiles.map(\.path)), [a.path, b.path, c.path])
        XCTAssertEqual(result.duplicates.count, 1)
        XCTAssertEqual(Set(result.duplicates.first?.files.map(\.path) ?? []), [a.path, b.path])
        XCTAssertEqual(result.tree.children.map(\.size).reduce(0,+), result.tree.size)
        XCTAssertTrue(result.largeFiles.allSatisfy { $0.lastOpenedDate == nil })
        let limited = try await StoreScanner.scan(root: root)
        XCTAssertEqual(limited.tree.fileCount, 4)
        XCTAssertTrue(limited.largeFiles.isEmpty && limited.duplicates.isEmpty)
    }

    func testHardLinksAndSmallFileAggregation() async throws {
        let original = try write("hard.txt")
        try fm.linkItem(at: original, to: root.appendingPathComponent("also-hard.txt"))
        for index in 0..<80 { try write("regular-\(index).txt", "item \(index)") }
        let result = try await scan()
        XCTAssertEqual(result.tree.fileCount, 81)
        XCTAssertEqual(result.largeFiles.count, 80)
        XCTAssertTrue(result.duplicates.isEmpty)
        XCTAssertEqual(result.tree.children.first { $0.kind == .aggregate }?.fileCount, 21)
        XCTAssertEqual(result.tree.children.map(\.fileCount).reduce(0,+), 81)
    }

    func testOnlyListedRegularFilesMayBeMoved() async throws {
        let file = try write("safe name #100%.txt")
        let outside = area.appendingPathComponent("outside.txt")
        try Data("outside".utf8).write(to: outside)
        let result = try await scan()
        let forbidden: Set<String> = [root.path, outside.path, root.path + "/../outside.txt", root.path + "/new"]
        let destination = area.appendingPathComponent("mock-trash")
        let report = try StoreScanner.moveSelected(paths: forbidden.union([file.path]), in: result) { url in
            XCTAssertEqual(url.path, file.path)
            try fm.moveItem(at: url, to: destination)
        }
        XCTAssertEqual(report.trashed, [file.path])
        XCTAssertEqual(Set(report.failures.keys), forbidden)
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
        XCTAssertTrue(fm.fileExists(atPath: destination.path))
    }

    func testAlwaysLeaveAnUnchangedCopyEvenForLargeFileSelections() async throws {
        let first = try write("first")
        let second = try write("second")
        let result = try await scan()
        let all = Set(result.largeFiles.map(\.path))
        let rejected = try StoreScanner.moveSelected(paths: all, in: result) { _ in XCTFail() }
        XCTAssertEqual(Set(rejected.failures.keys), all)
        try write("first", "modified")
        let stale = try StoreScanner.moveSelected(paths: [second.path], in: result) { _ in XCTFail() }
        XCTAssertNotNil(stale.failures[second.path])
        let changed = try StoreScanner.moveSelected(paths: [first.path], in: result) { _ in XCTFail() }
        XCTAssertNotNil(changed.failures[first.path])
        try fm.removeItem(at: first)
        let missing = try StoreScanner.moveSelected(paths: [second.path], in: result) { _ in XCTFail() }
        XCTAssertNotNil(missing.failures[second.path])
    }

    func testKeeperIsRecheckedBeforeEachMove() async throws {
        let keeper = try write("keep")
        let a = try write("a")
        let b = try write("b")
        let result = try await scan()
        let report = try StoreScanner.moveSelected(paths: [a.path, b.path], in: result) { url in
            XCTAssertEqual(url.path, a.path)
            try fm.removeItem(at: keeper)
        }
        XCTAssertEqual(report.trashed, [a.path])
        XCTAssertNotNil(report.failures[b.path])
    }

    func testRejectSubstitutedLinksAndReplacedRoot() async throws {
        let file = try write("sub/file.txt")
        let nested = file.deletingLastPathComponent()
        let outside = area.appendingPathComponent("moved")
        let result = try await scan()
        try fm.moveItem(at: nested, to: outside)
        try fm.createSymbolicLink(at: nested, withDestinationURL: outside)
        // File identity and timestamps still match. Only the parent directory became a link.
        let report = try StoreScanner.moveSelected(paths: [file.path], in: result) { _ in XCTFail() }
        XCTAssertNotNil(report.failures[file.path])
        try fm.moveItem(at: root, to: area.appendingPathComponent("old"))
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        XCTAssertThrowsError(try StoreScanner.moveSelected(paths: [file.path], in: result) { _ in XCTFail() })
    }

    func testRejectedRootsAndCancellation() async throws {
        let alias = area.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: root)
        let forbidden = area.appendingPathComponent("Library").appendingPathComponent("Private")
        try fm.createDirectory(at: forbidden, withIntermediateDirectories: true)
        let traversing = URL(fileURLWithPath: root.path + "/../Selected", isDirectory: true)
        for url in [alias, forbidden, traversing, area.deletingLastPathComponent(),
                    URL(fileURLWithPath: "/"), URL(fileURLWithPath: "/System"), URL(fileURLWithPath: "/Users")] {
            do {
                _ = try await StoreScanner.scan(root: url)
                XCTFail("Unexpectedly accepted \(url)")
            } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        }
        let selected = try XCTUnwrap(root)
        let job = Task {
            try await StoreScanner.scan(root: selected) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        do {
            _ = try await job.value
            XCTFail("The scan should have been cancelled")
        } catch is CancellationError {}
    }
}
