import XCTest
@testable import PomeloCore

/// 删除前的核对：扫描结果放久了，文件变过、换过、没了的都不能再照着删
final class StaleCheckTests: XCTestCase {
    private func tempDir() throws -> String {
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        let dir = Paths.join(base, "dfy-stale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }

    @discardableResult
    private func write(_ dir: String, _ name: String, _ content: String) throws -> String {
        let path = Paths.join(dir, name)
        try FileManager.default.createDirectory(atPath: Paths.parent(path), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    /// 把修改时间往后拨（内容和大小都不变）：模拟“原地改过”
    private func touch(_ path: String, by seconds: TimeInterval = 5) throws {
        let now = (try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? Date()
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(seconds)], ofItemAtPath: path)
    }

    private func entry(_ path: String) throws -> StaleCheck.Entry {
        StaleCheck.Entry(path: path, stamp: try XCTUnwrap(FileStamp.current(path)))
    }

    // MARK: 指纹

    func testStampTellsUnchangedChangedAndMissing() throws {
        let dir = try tempDir()
        let path = try write(dir, "a.bin", "hello")
        let stamp = try XCTUnwrap(FileStamp.current(path))
        XCTAssertFalse(stamp.isDirectory)
        XCTAssertEqual(stamp.size, 5)
        XCTAssertEqual(StaleCheck.verdict(path, expected: stamp), .unchanged)

        // 只改了修改时间（内容、大小不变）
        try touch(path)
        XCTAssertEqual(StaleCheck.verdict(path, expected: stamp), .changed)

        // 大小变了
        let grown = try write(dir, "b.bin", "hello")
        let before = try XCTUnwrap(FileStamp.current(grown))
        try Data("hello, world".utf8).write(to: URL(fileURLWithPath: grown))
        XCTAssertEqual(StaleCheck.verdict(grown, expected: before), .changed)

        try FileManager.default.removeItem(atPath: path)
        XCTAssertEqual(StaleCheck.verdict(path, expected: stamp), .missing)
        XCTAssertNil(FileStamp.current(path))
    }

    func testReplacedFileIsChangedEvenWithSameSizeAndTime() throws {
        let dir = try tempDir()
        let path = try write(dir, "a.bin", "12345")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
        let stamp = try XCTUnwrap(FileStamp.current(path))

        // 另一个文件挪到同一个位置：大小、修改时间都一样，但已经不是原来那个文件
        let other = try write(dir, "other.bin", "abcde")
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: other)
        try FileManager.default.removeItem(atPath: path)
        try FileManager.default.moveItem(atPath: other, toPath: path)

        let now = try XCTUnwrap(FileStamp.current(path))
        XCTAssertEqual(now.size, stamp.size)
        XCTAssertEqual(now.modifiedSeconds, stamp.modifiedSeconds)
        XCTAssertNotEqual(now.fileID, stamp.fileID)
        XCTAssertEqual(StaleCheck.verdict(path, expected: stamp), .changed)
    }

    func testDirectoryStampIgnoresSizeAndDoesNotFollowSymlinks() throws {
        let dir = try tempDir()
        let pkg = Paths.join(dir, "Thing.app")
        try FileManager.default.createDirectory(atPath: pkg, withIntermediateDirectories: true)
        let stamp = try XCTUnwrap(FileStamp.current(pkg))
        XCTAssertTrue(stamp.isDirectory)
        XCTAssertEqual(stamp.size, -1)

        // 指向目录的符号链接：看的是链接本身，不是它指向的目录
        let link = Paths.join(dir, "link")
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: pkg)
        let linkStamp = try XCTUnwrap(FileStamp.current(link))
        XCTAssertFalse(linkStamp.isDirectory)
        XCTAssertNotEqual(linkStamp.fileID, stamp.fileID)
    }

    // MARK: 单个条目（大文件）

    func testPlanSkipsChangedAndMissingEntries() throws {
        let dir = try tempDir()
        let same = try entry(try write(dir, "same.bin", "1"))
        let edited = try entry(try write(dir, "edited.bin", "2"))
        let gone = try entry(try write(dir, "gone.bin", "3"))
        try touch(edited.path)
        try FileManager.default.removeItem(atPath: gone.path)

        let plan = StaleCheck.plan([same, edited, gone])
        XCTAssertEqual(plan.removable, [same.path])
        XCTAssertEqual(plan.staleCount, 1, "只有“变了”的算过期；不在了的单独报")
        XCTAssertEqual(plan.invalid, [edited.path, gone.path])
        XCTAssertEqual(Set(plan.skipped.map(\.path)), [edited.path, gone.path])
        XCTAssertEqual(plan.skipped.first { $0.path == edited.path }?.reason, StaleCheck.changedReason)
        XCTAssertEqual(plan.skipped.first { $0.path == gone.path }?.reason, StaleCheck.missingReason)
    }

    // MARK: 成组的条目（重复文件、相似照片）

    func testGroupPlanRemovesWhenAKeptCopyIsIntact() throws {
        let dir = try tempDir()
        let keep = try entry(try write(dir, "keep.jpg", "same"))
        let drop1 = try entry(try write(dir, "copy1.jpg", "same"))
        let drop2 = try entry(try write(dir, "copy2.jpg", "same"))

        let plan = StaleCheck.plan(groups: [.init(remove: [drop1, drop2], keep: [keep])])
        XCTAssertEqual(plan.removable, [drop1.path, drop2.path])
        XCTAssertTrue(plan.skipped.isEmpty)
        XCTAssertTrue(plan.invalid.isEmpty)
        XCTAssertEqual(plan.staleCount, 0)
    }

    /// 两份重复文件里打算留下的那份后来被改了：剩下的这份是唯一的原件，不能删
    func testGroupPlanKeepsLastCopyWhenKeptFileWasEdited() throws {
        let dir = try tempDir()
        let keep = try entry(try write(dir, "keep.jpg", "same"))
        let drop = try entry(try write(dir, "copy.jpg", "same"))
        try Data("edited later".utf8).write(to: URL(fileURLWithPath: keep.path))

        let plan = StaleCheck.plan(groups: [.init(remove: [drop], keep: [keep])])
        XCTAssertTrue(plan.removable.isEmpty)
        XCTAssertEqual(plan.skipped.map(\.path), [drop.path])
        XCTAssertEqual(plan.skipped.first?.reason, StaleCheck.noSurvivorReason)
        XCTAssertEqual(plan.staleCount, 1)
        XCTAssertEqual(plan.invalid, [keep.path], "被改过的那份不再是这一组的成员；没变的那份还在")
    }

    func testGroupPlanKeepsLastCopyWhenKeptFileWasDeleted() throws {
        let dir = try tempDir()
        let keep = try entry(try write(dir, "keep.jpg", "same"))
        let drop = try entry(try write(dir, "copy.jpg", "same"))
        try FileManager.default.removeItem(atPath: keep.path)

        let plan = StaleCheck.plan(groups: [.init(remove: [drop], keep: [keep])])
        XCTAssertTrue(plan.removable.isEmpty)
        XCTAssertEqual(plan.skipped.first?.reason, StaleCheck.noSurvivorReason)
        XCTAssertTrue(FileManager.default.fileExists(atPath: drop.path))
    }

    func testGroupPlanNeedsOnlyOneIntactKeptCopy() throws {
        let dir = try tempDir()
        let keepGone = try entry(try write(dir, "keep1.jpg", "same"))
        let keepOK = try entry(try write(dir, "keep2.jpg", "same"))
        let drop = try entry(try write(dir, "copy.jpg", "same"))
        try FileManager.default.removeItem(atPath: keepGone.path)

        let plan = StaleCheck.plan(groups: [.init(remove: [drop], keep: [keepGone, keepOK])])
        XCTAssertEqual(plan.removable, [drop.path])
        XCTAssertEqual(plan.invalid, [keepGone.path])
        XCTAssertTrue(plan.skipped.isEmpty)
    }

    func testGroupPlanSkipsEditedCopyAndGroupsWithNothingKept() throws {
        let dir = try tempDir()
        let keep = try entry(try write(dir, "keep.jpg", "same"))
        let edited = try entry(try write(dir, "copy.jpg", "same"))
        let fine = try entry(try write(dir, "copy2.jpg", "same"))
        try touch(edited.path)
        // 另一组：全都勾上了，没有要留的
        let a = try entry(try write(dir, "x1.jpg", "other"))
        let b = try entry(try write(dir, "x2.jpg", "other"))

        let plan = StaleCheck.plan(groups: [.init(remove: [edited, fine], keep: [keep]), .init(remove: [a, b], keep: [])])
        XCTAssertEqual(plan.removable, [fine.path])
        XCTAssertEqual(plan.skipped.first { $0.path == edited.path }?.reason, StaleCheck.changedReason)
        XCTAssertEqual(plan.skipped.first { $0.path == a.path }?.reason, StaleCheck.noSurvivorReason)
        XCTAssertEqual(plan.skipped.first { $0.path == b.path }?.reason, StaleCheck.noSurvivorReason)
        XCTAssertEqual(plan.staleCount, 3)
        XCTAssertEqual(plan.invalid, [edited.path])
    }

    /// 删除是一组一组来的：每一组轮到时才核对，前面几组删的那会儿后面的文件又变了也能发现
    func testPlansMadeGroupByGroupSeeChangesInBetweenAndMerge() throws {
        let dir = try tempDir()
        let keep1 = try entry(try write(dir, "a/keep.jpg", "one"))
        let drop1 = try entry(try write(dir, "a/copy.jpg", "one"))
        let keep2 = try entry(try write(dir, "b/keep.jpg", "two"))
        let drop2 = try entry(try write(dir, "b/copy.jpg", "two"))
        let gone3 = try entry(try write(dir, "c/copy.jpg", "three"))

        var plan = StaleCheck.plan(groups: [.init(remove: [drop1], keep: [keep1])])
        XCTAssertEqual(plan.removable, [drop1.path])
        // 第一组处理完之后、轮到第二组之前：第二组打算留下的那份被改了，第三个文件被拿走了
        try touch(keep2.path)
        try FileManager.default.removeItem(atPath: gone3.path)
        plan.merge(StaleCheck.plan(groups: [.init(remove: [drop2], keep: [keep2])]))
        plan.merge(StaleCheck.plan([gone3]))

        XCTAssertEqual(plan.removable, [drop1.path])
        XCTAssertEqual(plan.skipped.map(\.path), [drop2.path, gone3.path])
        XCTAssertEqual(plan.skipped.map(\.reason), [StaleCheck.noSurvivorReason, StaleCheck.missingReason])
        XCTAssertEqual(plan.staleCount, 1)
        XCTAssertEqual(plan.invalid, [keep2.path, gone3.path])
    }

    // MARK: 核对一步、删一步（真的删，全在临时目录里）

    func testRunChecksEachGroupRightBeforeRemovingIt() throws {
        let dir = try tempDir()
        let keep1 = try entry(try write(dir, "a/keep.jpg", "one"))
        let drop1 = try entry(try write(dir, "a/copy.jpg", "one"))
        let keep2 = try entry(try write(dir, "b/keep.jpg", "two"))
        let drop2 = try entry(try write(dir, "b/copy.jpg", "two"))
        let progress = Locked([Int]())

        let outcome = StaleCheck.run([
            { StaleCheck.plan(groups: [.init(remove: [drop1], keep: [keep1])]) },
            {
                // 第一组已经删完、轮到第二组的这一刻：第二组打算留下的那份刚被改了
                try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(90)], ofItemAtPath: keep2.path)
                return StaleCheck.plan(groups: [.init(remove: [drop2], keep: [keep2])])
            },
        ], method: .permanent, cancel: CancelToken()) { n in progress.withLock { $0.append(n) } }

        XCTAssertFalse(Paths.exists(drop1.path), "第一组照常删")
        XCTAssertTrue(Paths.exists(drop2.path), "留下的那份变了，这一份就是可能的最后一份，不能删")
        XCTAssertTrue(Paths.exists(keep1.path))
        XCTAssertTrue(Paths.exists(keep2.path))
        XCTAssertEqual(outcome.gone, [drop1.path])
        XCTAssertEqual(outcome.report.removedCount, 1)
        XCTAssertEqual(outcome.report.failures.map(\.path), [drop2.path])
        XCTAssertEqual(outcome.report.failures.first?.reason, StaleCheck.noSurvivorReason)
        XCTAssertEqual(outcome.plan.staleCount, 1)
        XCTAssertEqual(outcome.plan.invalid, [keep2.path])
        XCTAssertFalse(outcome.stopped)
        XCTAssertEqual(outcome.handled, 2)
        XCTAssertEqual(progress.withLock { $0 }, [1, 2])
    }

    func testRunSkipsChangedAndMissingFilesAndReportsThem() throws {
        let dir = try tempDir()
        let fine = try entry(try write(dir, "fine.bin", "aaaa"))
        let edited = try entry(try write(dir, "edited.bin", "bbbb"))
        let vanished = try entry(try write(dir, "vanished.bin", "cccc"))
        try Data("bbbb-and-more".utf8).write(to: URL(fileURLWithPath: edited.path))
        try FileManager.default.removeItem(atPath: vanished.path)

        let outcome = StaleCheck.run([fine, edited, vanished].map { e in { StaleCheck.plan([e]) } },
                                     method: .permanent, cancel: CancelToken())

        XCTAssertFalse(Paths.exists(fine.path))
        XCTAssertTrue(Paths.exists(edited.path), "扫描后改过的文件不删")
        XCTAssertEqual(try String(contentsOfFile: edited.path, encoding: .utf8), "bbbb-and-more")
        XCTAssertEqual(outcome.gone, [fine.path, vanished.path])
        XCTAssertEqual(outcome.plan.invalid, [edited.path, vanished.path])
        XCTAssertEqual(outcome.plan.staleCount, 1)
        XCTAssertEqual(Set(outcome.report.failures.map(\.reason)), [StaleCheck.changedReason, StaleCheck.missingReason])
        XCTAssertEqual(outcome.handled, 3)
        XCTAssertFalse(outcome.stopped)
    }

    func testRunStopsBeforeTheNextFileWhenCancelled() throws {
        let dir = try tempDir()
        let first = try entry(try write(dir, "1.bin", "1111"))
        let second = try entry(try write(dir, "2.bin", "2222"))
        let third = try entry(try write(dir, "3.bin", "3333"))
        let cancel = CancelToken()

        let outcome = StaleCheck.run([
            { StaleCheck.plan([first]) },
            {
                // 第二个文件核对完、还没删的时候点了“停止”
                let plan = StaleCheck.plan([second])
                cancel.cancel()
                return plan
            },
            { StaleCheck.plan([third]) },
        ], method: .permanent, cancel: cancel)

        XCTAssertFalse(Paths.exists(first.path))
        XCTAssertTrue(Paths.exists(second.path), "核对过但还没删的，停止后也不删")
        XCTAssertTrue(Paths.exists(third.path))
        XCTAssertTrue(outcome.stopped)
        XCTAssertEqual(outcome.handled, 1)
        XCTAssertEqual(outcome.gone, [first.path])
        XCTAssertTrue(outcome.report.failures.isEmpty)

        // 全部做完之后才点停止：不算“中途停了”
        let late = CancelToken()
        let done = StaleCheck.run([{ StaleCheck.plan([second]) }], method: .permanent, cancel: late)
        late.cancel()
        XCTAssertFalse(done.stopped)
        XCTAssertFalse(Paths.exists(second.path))
    }

    /// 移到废纸篓的那条路也走一遍（换成假的“废纸篓”，不动真实的废纸篓）
    func testRunMovesToTrashThroughTheRemover() throws {
        let dir = try tempDir()
        let keep = try entry(try write(dir, "keep.mov", "same-content"))
        let drop = try entry(try write(dir, "copy.mov", "same-content"))
        let bin = Paths.join(dir, "fake-trash")
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        let remover = Remover(trashHandler: { path in
            try FileManager.default.moveItem(atPath: path, toPath: Paths.join(bin, Paths.name(path)))
        })

        let outcome = StaleCheck.run([{ StaleCheck.plan(groups: [.init(remove: [drop], keep: [keep])]) }],
                                     method: .trash, cancel: CancelToken(), remover: remover)

        XCTAssertFalse(Paths.exists(drop.path))
        XCTAssertTrue(Paths.exists(Paths.join(bin, "copy.mov")))
        XCTAssertTrue(Paths.exists(keep.path))
        XCTAssertEqual(outcome.gone, [drop.path])
        XCTAssertGreaterThan(outcome.report.trashedBytes, 0)
        XCTAssertTrue(outcome.report.failures.isEmpty)
    }

    // MARK: 各个扫描器都带上了指纹

    func testDuplicateFinderStampsMatchTheHashedFiles() throws {
        let dir = try tempDir()
        let payload = String(repeating: "duplicate-content-", count: 200)
        let a = try write(dir, "one/photo.jpg", payload)
        let b = try write(dir, "two/photo copy.jpg", payload)
        try write(dir, "three/different.jpg", String(repeating: "x", count: payload.count))

        let groups = DuplicateFinder.find(roots: [dir], minSize: 1000, cancel: CancelToken(), progress: { _ in })
        XCTAssertEqual(groups.count, 1)
        let files = try XCTUnwrap(groups.first?.files)
        XCTAssertEqual(Set(files.map(\.path)), [a, b])
        for f in files {
            XCTAssertEqual(f.stamp, FileStamp.current(f.path))
            XCTAssertEqual(f.stamp.size, Int64(payload.utf8.count))
        }

        // 扫描之后把“打算留下”的那份改掉：另一份不能再当重复文件删
        let keep = try XCTUnwrap(files.first { $0.path == a })
        let drop = try XCTUnwrap(files.first { $0.path == b })
        try Data("totally different now".utf8).write(to: URL(fileURLWithPath: keep.path))
        let plan = StaleCheck.plan(groups: [.init(remove: [.init(path: drop.path, stamp: drop.stamp)],
                                                  keep: [.init(path: keep.path, stamp: keep.stamp)])])
        XCTAssertTrue(plan.removable.isEmpty)
        XCTAssertEqual(plan.skipped.first?.reason, StaleCheck.noSurvivorReason)
    }

    func testFullHashReturnsTheStampOfWhatItRead() throws {
        let dir = try tempDir()
        let path = try write(dir, "a.bin", String(repeating: "z", count: 5000))
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 20, alignment: 16)
        defer { buffer.deallocate() }
        let hashed = try XCTUnwrap(DuplicateFinder.fullHash(path, buffer: buffer, cancel: CancelToken()))
        XCTAssertEqual(hashed.hash.count, 64)
        XCTAssertEqual(hashed.stamp, FileStamp.current(path))
        // 目录、不存在的路径都算不出哈希
        XCTAssertNil(DuplicateFinder.fullHash(dir, buffer: buffer, cancel: CancelToken()))
        XCTAssertNil(DuplicateFinder.fullHash(Paths.join(dir, "nope"), buffer: buffer, cancel: CancelToken()))
    }

    func testLargeFileFinderStampsAndRefresh() throws {
        let dir = try tempDir()
        let path = try write(dir, "big.bin", String(repeating: "b", count: 300_000))
        let found = LargeFileFinder.find(roots: [dir], minSize: 100_000, cancel: CancelToken())
        let file = try XCTUnwrap(found.first { $0.path == path })
        XCTAssertEqual(file.stamp, FileStamp.current(path))
        XCTAssertEqual(StaleCheck.plan([.init(path: file.path, stamp: file.stamp)]).removable, [path])

        // 扫描之后文件被改写：这次不删，列表里这一行换成新的样子
        try Data(String(repeating: "c", count: 400_000).utf8).write(to: URL(fileURLWithPath: path))
        let plan = StaleCheck.plan([.init(path: file.path, stamp: file.stamp)])
        XCTAssertTrue(plan.removable.isEmpty)
        XCTAssertEqual(plan.invalid, [path])
        let fresh = try XCTUnwrap(file.refreshed())
        XCTAssertEqual(fresh.stamp, FileStamp.current(path))
        XCTAssertNotEqual(fresh.stamp, file.stamp)
        XCTAssertGreaterThanOrEqual(fresh.size, 400_000)
        XCTAssertEqual(StaleCheck.plan([.init(path: fresh.path, stamp: fresh.stamp)]).removable, [path])

        // 文件没了，或者同一个位置换成了文件夹：这一行不再成立
        try FileManager.default.removeItem(atPath: path)
        XCTAssertNil(file.refreshed())
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        XCTAssertNil(file.refreshed())
    }

    // MARK: 项目产物

    func testProjectArtifactMustStillQualifyBeforeDeletion() throws {
        let dir = try tempDir()
        try write(dir, "app/package.json", "{}")
        try write(dir, "app/node_modules/left-pad/index.js", String(repeating: "x", count: 4096))
        try write(dir, "svc/Cargo.toml", "[package]")
        try write(dir, "svc/target/debug/out.bin", String(repeating: "y", count: 4096))

        let projects = ProjectArtifactFinder.find(roots: [dir], cancel: CancelToken(), progress: { _ in })
        let artifacts = projects.flatMap(\.artifacts)
        let modules = try XCTUnwrap(artifacts.first { $0.name == "node_modules" })
        let target = try XCTUnwrap(artifacts.first { $0.name == "target" })
        XCTAssertTrue(ProjectArtifactFinder.stillQualifies(modules))
        XCTAssertTrue(ProjectArtifactFinder.stillQualifies(target))

        // 里面的内容变了（重新装过依赖、重新编译过）不影响：还是可以重新生成的产物
        try write(dir, "app/node_modules/new-dep/index.js", "module.exports = 1")
        XCTAssertTrue(ProjectArtifactFinder.stillQualifies(modules))

        // 项目文件没了：target/ 里现在放的是什么就不好说了
        try FileManager.default.removeItem(atPath: Paths.join(dir, "svc/Cargo.toml"))
        XCTAssertFalse(ProjectArtifactFinder.stillQualifies(target))
        // 换了一种项目（同名目录、另一条规则）也不算扫描时的那个产物
        try write(dir, "svc/pom.xml", "<project/>")
        XCTAssertFalse(ProjectArtifactFinder.stillQualifies(target))

        let plan = ProjectArtifactFinder.recheck([modules, target])
        XCTAssertEqual(plan.removable, [modules.path])
        XCTAssertEqual(plan.skipped.map(\.path), [target.path])
        XCTAssertEqual(plan.skipped.first?.reason, ProjectArtifactFinder.noLongerArtifactReason)
        XCTAssertEqual(plan.staleCount, 1)

        // 目录换成了符号链接：不跟着链接去删别处的东西
        let elsewhere = Paths.join(dir, "elsewhere")
        try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.removeItem(atPath: modules.path)
        try FileManager.default.createSymbolicLink(atPath: modules.path, withDestinationPath: elsewhere)
        XCTAssertFalse(ProjectArtifactFinder.stillQualifies(modules))

        // 整个不见了：单独报“不存在”，不算过期
        try FileManager.default.removeItem(atPath: modules.path)
        let gone = ProjectArtifactFinder.recheck([modules])
        XCTAssertTrue(gone.removable.isEmpty)
        XCTAssertEqual(gone.skipped.first?.reason, StaleCheck.missingReason)
        XCTAssertEqual(gone.staleCount, 0)
    }
}
