import Darwin
import XCTest
@testable import PomeloCore

/// 第三轮：空间分析的树瘦身、垃圾扫描的规则拆分、几个线程一起清理、应用没退掉 / 中途停下的说法、管理员移到废纸篓。
/// 删除相关的全部在临时目录里做，“废纸篓”也是临时目录里的一个文件夹，绝不碰真实的废纸篓。
final class JunkTreeRound3Tests: XCTestCase {
    var root: String!

    override func setUpWithError() throws {
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        root = Paths.join(base, "dafeiyu-round3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        _ = Shell.run("/bin/chmod", ["-R", "u+rwx", root], timeout: 30)
        try? FileManager.default.removeItem(atPath: root)
    }

    private func path(_ rel: String) -> String { Paths.join(root, rel) }

    private func write(_ rel: String, _ text: String = "x", daysOld: Int = 0) {
        let p = path(rel)
        try? FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
        try? text.write(toFile: p, atomically: false, encoding: .utf8)
        if daysOld > 0 {
            let t = Date().addingTimeInterval(-Double(daysOld) * 86400)
            try? FileManager.default.setAttributes([.modificationDate: t], ofItemAtPath: p)
        }
    }

    private func mkdir(_ rel: String) {
        try? FileManager.default.createDirectory(atPath: path(rel), withIntermediateDirectories: true)
    }

    private func read(_ rel: String) -> String { (try? String(contentsOfFile: path(rel), encoding: .utf8)) ?? "" }
    private func exists(_ rel: String) -> Bool { Paths.exists(path(rel)) }

    /// 目录下还剩哪些东西（相对路径，排好序）
    private func remaining(_ rel: String) -> [String] {
        let base = path(rel)
        return (FileManager.default.enumerator(atPath: base)?.allObjects as? [String] ?? []).sorted()
    }

    /// 一棵头几层很窄、下面很宽的树（npm 缓存那种形状），带一个要留下的目录、一个只读目录、一个指向外面的链接
    private func makeTree(_ name: String) {
        for a in 0..<3 {
            for b in 0..<6 {
                for f in 0..<20 { write("\(name)/top/only/d\(a)/e\(b)/f\(f).bin", String(repeating: "y", count: 2000)) }
            }
        }
        for f in 0..<10 { write("\(name)/top/keep/k\(f)") }
        for f in 0..<5 { write("\(name)/top/only/readonly/r\(f)") }
        chmod(path("\(name)/top/only/readonly"), 0o555)
        write("\(name)/loose.txt")
        try? FileManager.default.createSymbolicLink(atPath: path("\(name)/top/only/link-out"), withDestinationPath: path("outside"))
    }

    // MARK: - P8：几个线程一起删

    func testFanOutDeletesExactlyWhatOneThreadDeletes() {
        write("outside/precious.txt", "precious")
        makeTree("one")
        makeTree("four")
        let r1 = Remover().remove(CleanTarget(path: path("one"), mode: .contents, excluded: [path("one/top/keep")]),
                                  method: .permanent, origin: .user, fanOut: 1)
        let r4 = Remover().remove(CleanTarget(path: path("four"), mode: .contents, excluded: [path("four/top/keep")]),
                                  method: .permanent, origin: .user, fanOut: 4)
        XCTAssertTrue(r1.failures.isEmpty, "\(r1.failures)")
        XCTAssertTrue(r4.failures.isEmpty, "\(r4.failures)")
        XCTAssertEqual(r4.removedCount, r1.removedCount)
        XCTAssertEqual(r4.removedCount, 3 * 6 * 20 + 5 + 1 + 1, "文件 + 只读目录里的 + 散的一个 + 链接本身")
        XCTAssertEqual(r4.freedBytes, r1.freedBytes)
        XCTAssertEqual(remaining("four"), remaining("one"))
        XCTAssertEqual(remaining("four").count, 2 + 10, "只剩被排除的目录和它的上一级")
        XCTAssertTrue(Paths.isDirectory(path("four")), "只清内容：目录本身留着")
        XCTAssertEqual(read("outside/precious.txt"), "precious", "链接只删链接本身，不跟过去")
    }

    func testFanOutSkipsFilesChangedSinceTheCutoff() {
        for d in 0..<4 {
            for f in 0..<30 { write("logs/a/b/d\(d)/old\(f).log", daysOld: 9) }
            write("logs/a/b/d\(d)/fresh.log")   // 扫描之后又写过的：不删
        }
        let r = Remover().remove(CleanTarget(path: path("logs"), mode: .contents, olderThanDays: 3),
                                 method: .permanent, origin: .user, fanOut: 4)
        XCTAssertTrue(r.failures.isEmpty, "\(r.failures)")
        XCTAssertEqual(r.removedCount, 120)
        XCTAssertEqual(remaining("logs").filter { $0.hasSuffix(".log") }.count, 4)
        for d in 0..<4 { XCTAssertTrue(exists("logs/a/b/d\(d)/fresh.log")) }
    }

    func testLanesKeepRelatedTargetsInOneLane() {
        let lanes = JunkCleaner.lanes(paths: ["/x/a", "/x/b", "/x/a/inner", "/x/c", "/X/A/deep/er", "/x/ab", "/x/b/"],
                                      trash: [false, false, false, true, false, true, false])
        XCTAssertEqual(lanes, [[0, 2, 4], [1, 6], [3, 5]], "上下级（大小写不同也算）和同一个路径排一条队；移到废纸篓的排一条队；/x/ab 不是 /x/a 的下级")
        XCTAssertEqual(JunkCleaner.lanes(paths: [], trash: []), [])
    }

    private func cleanItems(_ name: String) -> [JunkItem] {
        for f in 0..<40 { write("\(name)/cache/c\(f).bin", String(repeating: "c", count: 3000)) }
        for f in 0..<10 { write("\(name)/cache/inner/i\(f).bin") }
        for d in 0..<5 { for f in 0..<30 { write("\(name)/big/x/d\(d)/f\(f)") } }
        for f in 0..<6 { write("\(name)/logs/old\(f).log", daysOld: 8) }
        write("\(name)/logs/today.log")
        write("\(name)/docs/a.txt", "personal")
        write("\(name)/trashbin/t1")
        write("\(name)/trashbin/t2/deep")
        func item(_ id: String, _ category: JunkCategory, _ targets: [CleanTarget], safety: Safety = .safe) -> JunkItem {
            JunkItem(id: id, category: category, title: id, icon: .symbol("x"), targets: targets, safety: safety)
        }
        var big = item("big", .developer, [CleanTarget(path: path("\(name)/big"), mode: .contents)])
        big.targets[0].files = 50_000   // 扫描时数到很多文件：走“一个目录内部分线程”那条路
        let resolved = JunkScanner.resolveClaims([
            item("inner", .browser, [CleanTarget(path: path("\(name)/cache/inner"))]),
            item("cache", .appCache, [CleanTarget(path: path("\(name)/cache"), mode: .contents)]),
            big,
            item("logs", .logs, [CleanTarget(path: path("\(name)/logs"), mode: .contents, olderThanDays: 3)]),
            item("docs", .chat, [CleanTarget(path: path("\(name)/docs/a.txt"))], safety: .risky),
            item("trash", .trash, [CleanTarget(path: path("\(name)/trashbin/t1")), CleanTarget(path: path("\(name)/trashbin/t2"))]),
        ], ignored: [])
        return resolved.filter { $0.id != "inner" }   // 更具体的那一条没勾选：它认领的目录不能被顺带删掉
    }

    func testParallelCleanGivesTheSameReportAsOneThread() {
        mkdir("FakeTrash")
        let fakeTrash = path("FakeTrash")
        let handler: @Sendable (String) throws -> Void = { p in
            try FileManager.default.moveItem(atPath: p, toPath: Paths.join(fakeTrash, UUID().uuidString + "-" + Paths.name(p)))
        }
        struct Seen { var fractions: [Double] = []; var freed: [Int64] = []; var items = 0 }
        func run(_ name: String, workers: Int) -> (RemovalReport, Seen) {
            let seen = Locked(Seen())
            let r = JunkCleaner(workers: workers, trashHandler: handler)
                .clean(items: cleanItems(name), trashUserData: true, allowAdmin: false, progress: { p in
                    seen.withLock { $0.fractions.append(p.fraction); $0.freed.append(p.freedBytes); $0.items = max($0.items, p.itemsStarted) }
                }, cancel: CancelToken())
            return (r, seen.withLock { $0 })
        }
        let (r1, _) = run("w1", workers: 1)
        let (r4, seen) = run("w4", workers: 4)
        XCTAssertTrue(r1.failures.isEmpty, "\(r1.failures)")
        XCTAssertTrue(r4.failures.isEmpty, "\(r4.failures)")
        XCTAssertEqual(r4.removedCount, r1.removedCount)
        XCTAssertEqual(r4.freedBytes, r1.freedBytes)
        XCTAssertEqual(r4.trashedBytes, r1.trashedBytes)
        XCTAssertGreaterThan(r4.trashedBytes, 0, "个人数据走的是（假的）废纸篓")
        XCTAssertEqual(remaining("w4"), remaining("w1"))
        XCTAssertEqual(remaining("w4/cache/inner").count, 10, "没勾选的规则认领的目录原样留着")
        XCTAssertTrue(exists("w4/logs/today.log"), "扫描之后又写过的文件不删")
        XCTAssertFalse(exists("w4/logs/old0.log"))
        XCTAssertFalse(exists("w4/trashbin/t2"))
        XCTAssertTrue(Paths.isDirectory(path("w4/big")))
        XCTAssertEqual(remaining("w4/big"), [])
        XCTAssertEqual(seen.fractions, seen.fractions.sorted(), "进度只增不减")
        XCTAssertEqual(seen.freed, seen.freed.sorted())
        XCTAssertEqual(seen.fractions.last, 1)
        XCTAssertEqual(seen.items, 5)
    }

    func testCancelMidwayStopsAndReportsOnlyWhatWasDone() {
        var items: [JunkItem] = []
        for i in 0..<60 {
            for f in 0..<20 { write("many/t\(i)/f\(f)") }
            items.append(JunkItem(id: "t\(i)", category: .appCache, title: "t\(i)", icon: .symbol("x"),
                                  targets: [CleanTarget(path: path("many/t\(i)"))], safety: .safe))
        }
        let token = CancelToken()
        let r = JunkCleaner(workers: 4).clean(items: items, trashUserData: true, allowAdmin: false, progress: { p in
            if p.itemsStarted >= 20 { token.cancel() }   // 做到三分之一的时候叫停
        }, cancel: token)
        let left = Paths.children(path("many")).count
        XCTAssertGreaterThan(left, 0, "叫停之后没轮到的不再动")
        XCTAssertLessThan(left, 60)
        XCTAssertTrue(r.failures.isEmpty, "\(r.failures)")
        XCTAssertGreaterThan(r.removedCount, 0)
    }

    // MARK: - M1 / M2

    func testItemsOfAppsThatWouldNotQuitAreHeldBack() {
        func item(_ id: String, _ apps: [String], size: Int64) -> JunkItem {
            var i = JunkItem(id: id, category: .chat, title: id, icon: .symbol("x"), safety: .safe, bundleIDs: apps)
            i.size = size
            return i
        }
        let items = [item("a", ["com.a"], size: 100), item("b", ["com.b", "com.a"], size: 20), item("c", [], size: 3), item("d", ["com.d"], size: 4)]
        let held = JunkCleaner.holdBack(items, stillRunning: ["com.a"], names: ["com.a": "甲"])
        XCTAssertEqual(held.clean.map(\.id), ["c", "d"])
        XCTAssertEqual(held.skipped.map(\.id), ["a", "b"])
        XCTAssertEqual(held.report.skippedForRunningApps, [.init(bundleID: "com.a", items: 2, bytes: 120)])
        XCTAssertEqual(held.report.failures.map(\.path), ["a", "b"])
        XCTAssertTrue(held.report.failures.allSatisfy { $0.reason.contains("甲") })
        let none = JunkCleaner.holdBack(items, stillRunning: [])
        XCTAssertEqual(none.clean.count, 4)
        XCTAssertTrue(none.report.failures.isEmpty)
    }

    func testStoppedDeleteSaysStoppedNotFailed() {
        for f in 0..<50 { write("picked/sub/f\(f)") }
        let token = CancelToken()
        token.cancel()
        let r = Remover().remove(CleanTarget(path: path("picked")), method: .permanent, origin: .user, cancel: token)
        XCTAssertEqual(r.failures.map(\.reason), [Remover.stoppedReason], "是用户叫停的，不是“未能完全删除”")
        XCTAssertEqual(r.stoppedPaths, [path("picked")])
        XCTAssertTrue(r.realFailures.isEmpty)
        XCTAssertTrue(exists("picked/sub/f0"))
        let done = Remover().remove(CleanTarget(path: path("picked")), method: .permanent, origin: .user, cancel: CancelToken())
        XCTAssertTrue(done.failures.isEmpty)
        XCTAssertFalse(exists("picked"))
    }

    // MARK: - M3：管理员移到废纸篓

    /// 和 AdminRunner.run 走同一段 AppleScript，只是不提权：以当前用户的身份、对着临时目录执行，绝不弹密码框
    private func runAsAdminWould(_ command: [String]) -> Bool {
        let r = Shell.run("/usr/bin/osascript", ["-e", AdminRunner.appleScript(for: [command])], timeout: 60)
        return r.ok && AdminRunner.failedIndexes(in: r.stdout).isEmpty
    }

    private func trashCommand(_ target: CleanTarget, trash: String) -> [String]? {
        AdminRunner.commands(for: target, method: .trash, origin: .user, trashDirectory: path(trash)).first
    }

    func testAdminTrashMovesIntoThePinnedTrash() throws {
        mkdir("Trash")
        write("src/-odd 'name'.app/Contents/file", "x")
        write("other/-odd 'name'.app/file", "y")
        let target = CleanTarget(path: path("src/-odd 'name'.app"))
        let command = try XCTUnwrap(trashCommand(target, trash: "Trash"))
        XCTAssertEqual(Array(command.prefix(4)), AdminRunner.trashPrefix)
        XCTAssertFalse(command.contains(target.path), "命令里不写完整路径")
        XCTAssertTrue(AdminRunner.stillValid(command, for: target))
        let second = try XCTUnwrap(trashCommand(CleanTarget(path: path("other/-odd 'name'.app")), trash: "Trash"))
        XCTAssertNotEqual(second.last, command.last, "同一批里的同名项目各有各的名字")
        XCTAssertTrue(runAsAdminWould(command))
        XCTAssertTrue(runAsAdminWould(second))
        XCTAssertFalse(exists("src/-odd 'name'.app"))
        XCTAssertEqual(Paths.children(path("Trash")).sorted(), [command.last!, second.last!].sorted(), "中转用的文件夹没留下")
        XCTAssertEqual(read("Trash/\(command.last!)/Contents/file"), "x")
        XCTAssertEqual(read("Trash/\(second.last!)/file"), "y")
    }

    func testAdminTrashRefusesALinkedOrSwappedTrash() throws {
        mkdir("elsewhere")
        write("src/a.txt", "a")
        write("src/b.txt", "b")
        try FileManager.default.createSymbolicLink(atPath: path("LinkTrash"), withDestinationPath: path("elsewhere"))
        XCTAssertNil(trashCommand(CleanTarget(path: path("src/a.txt")), trash: "LinkTrash"), "废纸篓是个符号链接：不生成命令")
        // 生成命令之后（比如密码框开着的时候）废纸篓才被换成链接
        mkdir("Trash")
        let target = CleanTarget(path: path("src/b.txt"))
        let command = try XCTUnwrap(trashCommand(target, trash: "Trash"))
        try FileManager.default.moveItem(atPath: path("Trash"), toPath: path("Trash-old"))
        try FileManager.default.createSymbolicLink(atPath: path("Trash"), withDestinationPath: path("elsewhere"))
        XCTAssertFalse(AdminRunner.stillValid(command, for: target), "弹密码框之前能发现")
        XCTAssertFalse(runAsAdminWould(command), "root 那边核对废纸篓的身份时失败")
        XCTAssertEqual(read("src/b.txt"), "b", "东西留在原处")
        XCTAssertEqual(Paths.children(path("elsewhere")), [], "以前 root 的 mv 会把东西送到这里")
    }

    func testAdminTrashDoesNotFollowALinkPlantedAtTheNewName() throws {
        mkdir("Trash")
        mkdir("elsewhere")
        write("src/doc.txt", "doc")
        let command = try XCTUnwrap(trashCommand(CleanTarget(path: path("src/doc.txt")), trash: "Trash"))
        let final = try XCTUnwrap(command.last)
        let folder = command[command.count - 3]
        // 生成之后，有人用那个名字在废纸篓里放了一个指向别的目录的链接
        try FileManager.default.createSymbolicLink(atPath: path("Trash/\(final)"), withDestinationPath: path("elsewhere"))
        XCTAssertTrue(runAsAdminWould(command))
        XCTAssertEqual(Paths.children(path("elsewhere")), [], "mv 会跟着目录链接把东西送进去；现在不会")
        XCTAssertFalse(exists("src/doc.txt"))
        XCTAssertEqual(read("Trash/\(folder)/doc.txt"), "doc", "名字被占了：留在废纸篓里的中转文件夹里")
    }

    // MARK: - P4：规则拆分

    func testDevRulesAreRegisteredOneByOneInTheSameOrder() {
        XCTAssertEqual(JunkScanner.rules.count, 7 + DevRules.parts.count + 8)
        XCTAssertEqual(DevRules.parts.map(\.commandOnly), [false, true, true, false, false, true, false, false])
        XCTAssertEqual(JunkScanner.rules[7..<(7 + DevRules.parts.count)].map(\.commandOnly), DevRules.parts.map(\.commandOnly))
        XCTAssertEqual(JunkScanner.rules.prefix(7).filter(\.commandOnly).count + JunkScanner.rules.suffix(8).filter(\.commandOnly).count, 0)
    }

    func testSlowCommandRulesDoNotChangeClaimsOrSizes() {
        write("claims/app/specific/s.bin", String(repeating: "s", count: 300_000))
        write("claims/app/other.bin", String(repeating: "o", count: 400_000))
        let specific = path("claims/app/specific"), app = path("claims/app")
        @Sendable func item(_ id: String, targets: [CleanTarget] = [], commands: [CommandSpec] = [], size: Int64? = nil) -> JunkItem {
            JunkItem(id: id, category: .developer, title: id, icon: .symbol("x"), targets: targets, commands: commands,
                     commandSize: size, safety: .safe)
        }
        let rules = [
            // 排在前面、但回来得晚的规则：既有命令又（不该有地）带了一个路径目标，它的认领照样优先
            JunkScanner.Rule(name: "slow", commandOnly: true) { _ in
                Thread.sleep(forTimeInterval: 0.3)
                return [item("slow", targets: [CleanTarget(path: specific, mode: .contents)]),
                        item("cmd", commands: [CommandSpec(executable: "/usr/bin/true", arguments: [])], size: 5_000_000)]
            },
            JunkScanner.Rule(name: "fast") { _ in [item("fast", targets: [CleanTarget(path: app, mode: .contents)])] },
        ]
        let ctx = JunkContext(catalog: AppCatalog(apps: []), hasFullDiskAccess: true)
        let result = JunkScanner(context: ctx, rules: rules).scan(progress: { _ in }, cancel: CancelToken())
        XCTAssertEqual(Set(result.map(\.id)), ["slow", "cmd", "fast"])
        let fast = result.first { $0.id == "fast" }
        XCTAssertEqual(fast?.targets.first?.target.excluded, [specific], "先登记的规则认领的目录，后面的规则要让开")
        XCTAssertEqual(fast?.targets.first?.files, 1)
        XCTAssertEqual(result.first { $0.id == "slow" }?.fileCount, 1)
        XCTAssertEqual(result.first { $0.id == "cmd" }?.size, 5_000_000)
    }

    // MARK: - P3：空间分析的树

    func testTreeFoldsSmallFilesAndKeepsTotals() throws {
        try Data(count: 2_500_000).write(to: URL(fileURLWithPath: path("tree-root.bin")))
        mkdir("tree/sub")
        try Data(count: 2_200_000).write(to: URL(fileURLWithPath: path("tree/sub/big.bin")))
        for f in 0..<8 { try Data(count: 10_000 * (f + 1)).write(to: URL(fileURLWithPath: path("tree/sub/small\(f).bin"))) }
        try Data(count: 5_000).write(to: URL(fileURLWithPath: path("tree/top.txt")))
        XCTAssertLessThanOrEqual(class_getInstanceSize(FSNode.self), 64, "一个节点 64 字节以内")

        var everyFile = TreeScanner.Options()
        everyFile.fileNodeMinimumSize = 0
        let old = TreeScanner.scan(root: path("tree"), options: everyFile, cancel: CancelToken(), progress: { _ in })
        let node = TreeScanner.scan(root: path("tree"), cancel: CancelToken(), progress: { _ in })
        XCTAssertEqual(node.fileCount, 10)
        XCTAssertEqual(node.size, old.size, "不建节点的小文件照样算在总数里")
        XCTAssertEqual(node.children.map(\.name).sorted(), ["sub", "top.txt"], "根目录的文件都列出来")
        let sub = try XCTUnwrap(node.children.first { $0.name == "sub" })
        XCTAssertEqual(sub.children.map(\.name), ["big.bin"], "下面的目录只给 1 MB 以上的文件建节点")
        XCTAssertEqual(sub.fileCount, 9)
        XCTAssertEqual(sub.unlistedFileCount, 8)
        let (size, count) = (sub.size, sub.fileCount)

        let aggregate = try XCTUnwrap(sub.materializeAggregate())
        XCTAssertEqual(aggregate.aggregatedCount, 8)
        XCTAssertEqual(aggregate.size, sub.size - sub.children.first { $0.name == "big.bin" }!.size)
        let listed = try XCTUnwrap(TreeScanner.listFiles(in: path("tree/sub"), keep: 100))
        XCTAssertEqual(listed.count, 9)
        XCTAssertEqual(listed.first?.name, "big.bin", "按大小从大到小")
        XCTAssertEqual(TreeScanner.listFiles(in: path("tree/sub"), keep: 2)?.count, 2)
        XCTAssertNil(TreeScanner.listFiles(in: path("tree/missing")))

        XCTAssertTrue(sub.unfold(listed, limit: 3), "limit 是这个目录一共列出几个文件")
        XCTAssertEqual(sub.children.filter { $0.kind == .file }.map(\.name), ["big.bin", "small7.bin", "small6.bin"])
        XCTAssertEqual(sub.children.first { $0.kind == .aggregate }?.aggregatedCount, 6)
        XCTAssertEqual(sub.size, size, "摊开只是把合计拆开，总数不变")
        XCTAssertEqual(sub.fileCount, count)
        XCTAssertEqual(node.size, old.size)
        XCTAssertTrue(sub.unfold(listed, limit: 100))
        XCTAssertNil(sub.children.first { $0.kind == .aggregate }, "全部列出来以后就没有“其余”这一行了")
        XCTAssertEqual(sub.children.count, 9)
        XCTAssertEqual(sub.children.reduce(Int64(0)) { $0 + $1.size }, size)
    }
}
