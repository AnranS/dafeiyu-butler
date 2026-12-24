import XCTest
@testable import PomeloCore

final class FileSystemTests: XCTestCase {
    var root: String!

    override func setUpWithError() throws {
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        root = Paths.join(base, "pomelo-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        // 测试里可能留下只读目录，先恢复权限再删除
        _ = Shell.run("/bin/chmod", ["-R", "u+rwx", root])
        try? FileManager.default.removeItem(atPath: root)
    }

    @discardableResult
    func makeFile(_ rel: String, bytes: Int = 10_000, daysOld: Double = 0) -> String {
        let p = Paths.join(root, rel)
        try? FileManager.default.createDirectory(atPath: Paths.parent(p), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: Data(repeating: 0x5A, count: bytes))
        if daysOld > 0 {
            let d = Date().addingTimeInterval(-daysOld * 86400)
            try? FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: p)
        }
        return p
    }

    func testBulkReaderMatchesFileManager() throws {
        makeFile("a.bin", bytes: 50_000)
        makeFile("b.txt", bytes: 3)
        makeFile("sub/c.bin", bytes: 1_000)
        try FileManager.default.createSymbolicLink(atPath: Paths.join(root, "link"), withDestinationPath: "a.bin")
        var seen: [String: BulkEntry.Kind] = [:]
        let err = BulkDirectoryReader().forEach(root) { seen[$0.name] = $0.kind }
        XCTAssertEqual(err, 0)
        XCTAssertEqual(seen["a.bin"], .file)
        XCTAssertEqual(seen["sub"], .directory)
        XCTAssertEqual(seen["link"], .symlink)
        XCTAssertEqual(Set(seen.keys), Set(try FileManager.default.contentsOfDirectory(atPath: root)))
    }

    func testSizeCountsHardLinksOnce() throws {
        let a = makeFile("a.bin", bytes: 100_000)
        try FileManager.default.linkItem(atPath: a, toPath: Paths.join(root, "a-hardlink.bin"))
        let r = SizeCalculator().size(of: root)
        XCTAssertEqual(r.files, 1)
        XCTAssertGreaterThanOrEqual(r.bytes, 100_000)
        XCTAssertLessThan(r.bytes, 200_000)
        let p = ParallelSizer.sizes([SizeRequest(path: root)])[0]
        XCTAssertEqual(p.bytes, r.bytes)
    }

    func testSizeHonorsExclusionsAndAge() {
        makeFile("keep/new.bin", bytes: 40_000)
        makeFile("keep/old.bin", bytes: 40_000, daysOld: 10)
        makeFile("skip/x.bin", bytes: 400_000)
        let all = SizeCalculator().size(of: root).bytes
        let excluded = SizeCalculator().size(of: root, excluded: [Paths.join(root, "skip")]).bytes
        XCTAssertLessThan(excluded, all)
        let old = SizeCalculator().size(of: root, olderThan: Date().addingTimeInterval(-3 * 86400))
        XCTAssertEqual(old.files, 1)
        let parallel = ParallelSizer.sizes([SizeRequest(path: root, excluded: [Paths.join(root, "skip")],
                                                         cutoff: Date().addingTimeInterval(-3 * 86400).timeIntervalSince1970)])[0]
        XCTAssertEqual(parallel.files, 1)
    }

    func testRemoveContentsKeepsRootAndExclusions() {
        makeFile("cache/a.bin")
        makeFile("cache/deep/b.bin")
        let keep = makeFile("cache/keep/c.bin")
        let target = CleanTarget(path: Paths.join(root, "cache"), mode: .contents,
                                 excluded: [Paths.join(root, "cache/keep")])
        let r = Remover().remove(target, method: .permanent, origin: .user)
        XCTAssertTrue(r.failures.isEmpty, "\(r.failures)")
        XCTAssertTrue(Paths.isDirectory(Paths.join(root, "cache")))
        XCTAssertFalse(Paths.exists(Paths.join(root, "cache/a.bin")))
        XCTAssertFalse(Paths.exists(Paths.join(root, "cache/deep")))
        XCTAssertTrue(Paths.exists(keep))
        XCTAssertGreaterThan(r.freedBytes, 0)
    }

    func testRemoveOlderThanOnlyDeletesOldFiles() {
        let old = makeFile("logs/old.log", daysOld: 5)
        let fresh = makeFile("logs/new.log")
        let target = CleanTarget(path: Paths.join(root, "logs"), mode: .contents, olderThanDays: 1)
        _ = Remover().remove(target, method: .permanent, origin: .user)
        XCTAssertFalse(Paths.exists(old))
        XCTAssertTrue(Paths.exists(fresh))
    }

    func testRemoveReadOnlyTree() throws {
        // 模拟 Go module cache：目录是只读的
        makeFile("mod/pkg@v1/file.go")
        _ = Shell.run("/bin/chmod", ["-R", "a-w", Paths.join(root, "mod")])
        let r = Remover().remove(CleanTarget(path: Paths.join(root, "mod")), method: .permanent, origin: .user)
        XCTAssertTrue(r.failures.isEmpty, "\(r.failures)")
        XCTAssertFalse(Paths.exists(Paths.join(root, "mod")))
    }

    func testRemoveDoesNotFollowSymlinks() throws {
        let outside = makeFile("outside/important.txt")
        makeFile("target/x.bin")
        try FileManager.default.createSymbolicLink(atPath: Paths.join(root, "target/link-to-outside"),
                                                   withDestinationPath: Paths.join(root, "outside"))
        let r = Remover().remove(CleanTarget(path: Paths.join(root, "target")), method: .permanent, origin: .user)
        XCTAssertTrue(r.failures.isEmpty)
        XCTAssertFalse(Paths.exists(Paths.join(root, "target")))
        XCTAssertTrue(Paths.exists(outside), "符号链接指向的内容不能被删除")
    }

    func testProtectedPathsAreRefused() {
        for p in ["/", Paths.home, Paths.lib(""), Paths.join(Paths.home, "Library"), Paths.join(Paths.home, "Documents"),
                  "/System/Library", "/Applications", Paths.lib("Caches"), "/usr/bin/ls"] {
            let v = PathSafety.check(p, origin: .user)
            XCTAssertFalse(v.isAllowed, "应拒绝 \(p)")
        }
        XCTAssertFalse(PathSafety.check(Paths.lib("Mobile Documents/com~apple~CloudDocs/x"), origin: .rule).isAllowed)
        XCTAssertFalse(PathSafety.check(Paths.join(Paths.home, "Library/Caches/../Documents"), origin: .rule).isAllowed)
        XCTAssertTrue(PathSafety.check(Paths.lib("Caches/com.example.app"), origin: .rule).isAllowed)
        XCTAssertFalse(PathSafety.check("/etc/hosts", origin: .rule).isAllowed)
        // 清空内容 vs 删除目录本身
        let trash = Paths.join(Paths.home, ".Trash")
        XCTAssertTrue(PathSafety.check(trash, origin: .rule, mode: .contents).isAllowed, "允许清空废纸篓")
        XCTAssertFalse(PathSafety.check(trash, origin: .rule, mode: .item).isAllowed, "不允许删除废纸篓目录本身")
        XCTAssertTrue(PathSafety.check("/Library/Logs", origin: .rule, mode: .contents).isAllowed)
        XCTAssertFalse(PathSafety.check(Paths.lib("Caches"), origin: .rule, mode: .contents).isAllowed, "不允许整体清空 Caches")
        XCTAssertFalse(PathSafety.check(Paths.home, origin: .user, mode: .contents).isAllowed)
        XCTAssertFalse(PathSafety.check(Paths.lib("Application Support"), origin: .rule, mode: .contents).isAllowed)
        XCTAssertTrue(PathSafety.check(Paths.lib("Caches/com.example.app"), origin: .rule, mode: .contents).isAllowed)
        // 注意：这里只验证判定函数本身，绝不把真实的主目录交给 Remover 去“试试看”。
    }

    /// 走一遍界面“清理”按钮背后的完整流程（只在临时目录内）
    func testJunkCleanerEndToEnd() throws {
        makeFile("cache/a.bin", bytes: 50_000)
        makeFile("cache/sub/b.bin", bytes: 50_000)
        let claimed = makeFile("cache/claimed/keep.bin", bytes: 50_000)   // 被另一条（未勾选的）规则认领
        let oldLog = makeFile("logs/old.log", bytes: 20_000, daysOld: 5)
        let newLog = makeFile("logs/today.log", bytes: 20_000)
        let generic = JunkItem(id: "g", category: .appCache, title: "g", icon: .symbol("x"),
                               targets: [CleanTarget(path: Paths.join(root, "cache"), mode: .contents)], safety: .safe)
        let specific = JunkItem(id: "s", category: .browser, title: "s", icon: .symbol("x"),
                                targets: [CleanTarget(path: Paths.join(root, "cache/claimed"), mode: .contents)], safety: .safe)
        let logs = JunkItem(id: "l", category: .logs, title: "l", icon: .symbol("x"),
                            targets: [CleanTarget(path: Paths.join(root, "logs"), mode: .contents, olderThanDays: 1)], safety: .safe)
        // 与扫描器一致：先认领，具体规则优先
        let resolved = JunkScanner.resolveClaims([specific, generic, logs], ignored: [])
        // 用户只勾选了通用缓存和日志，没有勾选“specific”
        let selected = resolved.filter { $0.id != "s" }
        let report = JunkCleaner().clean(items: selected, trashUserData: true, allowAdmin: false,
                                         progress: { _ in }, cancel: CancelToken())
        XCTAssertTrue(report.failures.isEmpty, "\(report.failures)")
        XCTAssertFalse(Paths.exists(Paths.join(root, "cache/a.bin")))
        XCTAssertFalse(Paths.exists(Paths.join(root, "cache/sub")))
        XCTAssertTrue(Paths.exists(claimed), "未勾选规则认领的路径不能被通用规则顺带删除")
        XCTAssertTrue(Paths.isDirectory(Paths.join(root, "cache")), "清空内容时保留目录本身")
        XCTAssertFalse(Paths.exists(oldLog))
        XCTAssertTrue(Paths.exists(newLog), "1 天内的日志保留")
        XCTAssertGreaterThan(report.freedBytes, 100_000)
    }

    /// 移到废纸篓模式也必须遵守排除路径与时间过滤（注入假的“废纸篓”，不会动到真实废纸篓）
    func testTrashModeHonorsExclusionsAndAge() {
        makeFile("chat/2024-05/a.doc")
        let keep = makeFile("chat/2024-05/合同/b.doc")
        makeFile("chat/2024-06/c.doc")
        makeFile("logs/old.log", daysOld: 9)
        makeFile("logs/new.log")
        var trashed: [String] = []
        let remover = Remover(trashHandler: { trashed.append($0) })
        let t1 = CleanTarget(path: Paths.join(root, "chat"), mode: .contents,
                             excluded: [Paths.join(root, "chat/2024-05/合同")])
        _ = remover.remove(t1, method: .trash, origin: .rule)
        XCTAssertTrue(trashed.contains(Paths.join(root, "chat/2024-05/a.doc")))
        XCTAssertTrue(trashed.contains(Paths.join(root, "chat/2024-06")), "没有排除项的子目录整体移动")
        XCTAssertFalse(trashed.contains { Paths.isSameOrDescendant(keep, of: $0) }, "被排除的路径及其祖先不能被整体移走")
        trashed = []
        _ = remover.remove(CleanTarget(path: Paths.join(root, "logs"), mode: .contents, olderThanDays: 3), method: .trash, origin: .rule)
        XCTAssertEqual(trashed, [Paths.join(root, "logs/old.log")])
    }

    /// 用户明确删除的项目没删干净时必须报告失败（例如里面有正在使用的管道文件）
    func testUserDeleteReportsLeftovers() {
        makeFile("box/a.bin")
        _ = Shell.run("/usr/bin/mkfifo", [Paths.join(root, "box/pipe")])
        let r = Remover().remove(CleanTarget(path: Paths.join(root, "box")), method: .permanent, origin: .user)
        XCTAssertTrue(Paths.exists(Paths.join(root, "box/pipe")), "特殊文件不删")
        XCTAssertFalse(r.failures.isEmpty, "目录还在，必须报告没删干净")
        let missing = Remover().remove(CleanTarget(path: Paths.join(root, "nope")), method: .permanent, origin: .user)
        XCTAssertFalse(missing.failures.isEmpty, "用户选的文件不存在要报告")
    }

    func testDuplicateFinder() throws {
        let content = Data((0..<300_000).map { UInt8($0 % 251) })
        FileManager.default.createFile(atPath: Paths.join(root, "a.dat"), contents: content)
        FileManager.default.createFile(atPath: Paths.join(root, "copy.dat"), contents: content)
        var other = content
        other[150_000] = 0
        FileManager.default.createFile(atPath: Paths.join(root, "different.dat"), contents: other)
        try FileManager.default.linkItem(atPath: Paths.join(root, "a.dat"), toPath: Paths.join(root, "hardlink.dat"))
        _ = Shell.run("/bin/cp", ["-c", Paths.join(root, "a.dat"), Paths.join(root, "clone.dat")])

        let groups = DuplicateFinder.find(roots: [root], minSize: 1000, cancel: CancelToken(), progress: { _ in })
        XCTAssertEqual(groups.count, 1)
        let names = Set(groups[0].files.map(\.name))
        XCTAssertTrue(names.contains("copy.dat"))
        XCTAssertTrue(names.contains("clone.dat"))
        XCTAssertFalse(names.contains("different.dat"))
        XCTAssertFalse(names.contains("a.dat") && names.contains("hardlink.dat"), "硬链接不算重复")
        let clone = groups[0].files.first { $0.name == "clone.dat" }
        XCTAssertEqual(clone?.isClone, true, "APFS 克隆应被识别")
        let toRemove = KeepStrategy.oldest.filesToRemove(in: groups[0])
        XCTAssertEqual(toRemove.count, groups[0].files.count - 1)
    }

    func testAutomaticSelectionRequiresOneAllowedExtensionAcrossEveryCopy() throws {
        makeFile("cover.JPG")
        makeFile("backup.jpg")
        makeFile("store.dat")
        makeFile("document.pdf")
        let groups = DuplicateFinder.find(roots: [root], minSize: 1000, cancel: CancelToken()) { _ in }
        var group = try XCTUnwrap(groups.first)
        XCTAssertEqual(group.files.count, 4)
        let copies = Dictionary(uniqueKeysWithValues: group.files.map { ($0.name, $0) })
        for other in ["store.dat", "document.pdf"] {
            group.files = try ["cover.JPG", other].map { try XCTUnwrap(copies[$0]) }
            XCTAssertFalse(group.isUserContent)
            group.files.reverse()
            XCTAssertFalse(group.isUserContent)
        }
        group.files = try ["cover.JPG", "backup.jpg"].map { try XCTUnwrap(copies[$0]) }
        XCTAssertTrue(group.isUserContent)
        XCTAssertEqual(KeepStrategy.oldest.filesToRemove(in: group).count, 1)
    }

    func testProjectArtifacts() throws {
        makeFile("proj/package.json", bytes: 10)
        makeFile("proj/node_modules/lib/index.js", bytes: 200_000)
        makeFile("notaproject/node_modules/x.js", bytes: 200_000)
        makeFile("py/.venv/pyvenv.cfg", bytes: 10)
        makeFile("py/.venv/lib/site.py", bytes: 200_000)
        makeFile("rust/Cargo.toml", bytes: 10)
        makeFile("rust/target/debug/app", bytes: 200_000)
        let projects = ProjectArtifactFinder.find(roots: [root], cancel: CancelToken(), progress: { _ in })
        let paths = Set(projects.flatMap { $0.artifacts.map(\.path) })
        XCTAssertTrue(paths.contains(Paths.join(root, "proj/node_modules")))
        XCTAssertTrue(paths.contains(Paths.join(root, "py/.venv")))
        XCTAssertTrue(paths.contains(Paths.join(root, "rust/target")))
        XCTAssertFalse(paths.contains(Paths.join(root, "notaproject/node_modules")), "没有 package.json 的不算")
    }
}

final class RuleEngineTests: XCTestCase {
    func item(_ id: String, _ paths: [String], group: String? = nil) -> JunkItem {
        JunkItem(id: id, category: .appCache, title: id, icon: .symbol("x"),
                 targets: paths.map { CleanTarget(path: $0, mode: .contents) }, safety: .safe, groupKey: group)
    }

    func testClaimsExcludeAndDrop() {
        let specific = item("chrome", ["/Users/u/Library/Caches/Google/Chrome"])
        let generic = item("google", ["/Users/u/Library/Caches/Google"])
        let inner = item("inner", ["/Users/u/Library/Caches/Google/Chrome/Default"])
        let out = JunkScanner.resolveClaims([specific, generic, inner], ignored: [])
        XCTAssertEqual(out.count, 2)
        let g = out.first { $0.id == "google" }!
        XCTAssertEqual(g.targets[0].target.excluded, ["/Users/u/Library/Caches/Google/Chrome"])
        XCTAssertNil(out.first { $0.id == "inner" }, "已被认领路径内部的目标应丢弃")
    }

    func testIgnoredPathsAndMerging() {
        let a = item("a", ["/Users/u/Library/Caches/A"], group: "app.x")
        let b = item("b", ["/Users/u/Library/Application Support/X/Cache"], group: "app.x")
        let c = item("c", ["/Users/u/Library/Caches/Ignored"])
        let out = JunkScanner.resolveClaims([a, b, c], ignored: ["/Users/u/Library/Caches/Ignored"])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].targets.count, 2)
    }

    func testSizeParsers() {
        XCTAssertEqual(DevRules.parseHumanSize("Would remove: /opt/homebrew/Cellar/x/1.0 (12 files, 1.5MB)"), Int64(1.5 * 1024 * 1024))
        XCTAssertEqual(DevRules.parseDockerSize("1.234GB (45%)"), 1_234_000_000)
        XCTAssertEqual(DevRules.parseDockerSize("0B (0%)"), 0)
    }

    func testBundleIDHeuristics() {
        XCTAssertTrue(Paths.looksLikeBundleID("com.tencent.xinWeChat"))
        XCTAssertTrue(Paths.looksLikeBundleID("com.todesktop.230313mzl4w4u92"))
        XCTAssertFalse(Paths.looksLikeBundleID("1.2.3"))
        XCTAssertFalse(Paths.looksLikeBundleID("Google"))
        XCTAssertEqual(OrphanFinder.appKey("tv.danmaku.bilianime.helper"), "tv.danmaku.bilianime")
        XCTAssertTrue(AppRules.looksProtected(".jojo_artifacts_DO_NOT_DELETE"))
        XCTAssertFalse(AppRules.looksProtected("com.example.app"))
    }

    func testAdminCommandsKeepTargetRules() {
        // 命令先进到目标所在的目录、核对目录的身份，再用相对路径操作（见 AdminRunner.pin），所以只比后半截
        let item = AdminRunner.commands(for: CleanTarget(path: "/Library/Logs/x"), method: .permanent)
        XCTAssertEqual(item.count, 1)
        XCTAssertEqual(item.first.map { Array($0.suffix(6)) },
                       ["/Library/Logs", AdminRunner.directoryIdentity("/Library/Logs") ?? "?", "/usr/bin/find", "./x", "-xdev", "-delete"])
        let contents = AdminRunner.commands(for: CleanTarget(path: "/Library/Logs", mode: .contents), method: .permanent)
        XCTAssertEqual(contents.first?.contains("-mindepth"), true, "清空内容不能删除目录本身")
        XCTAssertEqual(contents.first?.contains("./Logs"), true)
        let aged = AdminRunner.commands(for: CleanTarget(path: "/private/var/log", mode: .contents, olderThanDays: 7), method: .permanent)
        XCTAssertEqual(aged.first?.contains("+7"), true)
        XCTAssertTrue(AdminRunner.commands(for: CleanTarget(path: "/a", excluded: ["/a/b"]), method: .permanent).isEmpty,
                      "有排除路径时不生成管理员命令")
        XCTAssertTrue(AdminRunner.commands(for: CleanTarget(path: "/a", mode: .contents), method: .trash).isEmpty,
                      "“清空内容”不能用整体移动来实现")
        XCTAssertTrue(AdminRunner.commands(for: CleanTarget(path: "/no-such-dir-\(UUID().uuidString)/x"), method: .permanent).isEmpty,
                      "所在的目录不存在（钉不住）时不生成命令")
        // 同名项目要放在真实存在的目录里（不存在的目录钉不住）
        let base = Paths.realpath(NSTemporaryDirectory()) ?? NSTemporaryDirectory()
        let root = Paths.join(base, "pomelo-admin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: root) }
        for name in ["one", "two"] {
            try? FileManager.default.createDirectory(atPath: Paths.join(root, name), withIntermediateDirectories: true)
        }
        let m1 = AdminRunner.commands(for: CleanTarget(path: Paths.join(root, "one/Same Name")), method: .trash)
        let m2 = AdminRunner.commands(for: CleanTarget(path: Paths.join(root, "two/Same Name")), method: .trash)
        // 移到废纸篓现在走两头都钉住的那段脚本（AdminRunner.trashScript）：目标所在的目录、身份、./名字、废纸篓、身份、中转文件夹、uid、新名字
        XCTAssertEqual(m1.first.map { Array($0.prefix(4)) }, AdminRunner.trashPrefix)
        XCTAssertEqual(m1.first?[6], "./Same Name")
        XCTAssertNotNil(m2.first)
        XCTAssertNotEqual(m1.first?.last, m2.first?.last, "同一批里的同名项目不能落到同一个位置")
    }

    func testPathNormalizationAndCase() {
        let h = Paths.home
        XCTAssertFalse(PathSafety.check(h.lowercased(), origin: .user).isAllowed)
        XCTAssertFalse(PathSafety.check(h + "//Library", origin: .user).isAllowed)
        XCTAssertFalse(PathSafety.check(h + "/library/", origin: .user).isAllowed)
        XCTAssertFalse(PathSafety.check("/SYSTEM/Library/foo", origin: .user).isAllowed)
        XCTAssertEqual(Paths.canonical("/System/Volumes/Data/Users/x/a"), "/Users/x/a")
        XCTAssertEqual(Paths.canonical("/System/Volumes/Data/macOS Install Data"), "/System/Volumes/Data/macOS Install Data",
                       "没有 firmlink 的数据卷路径保持原样")
    }

    func testMergeKeepsSafetyApart() {
        let safe = JunkItem(id: "a", category: .appCache, title: "A", icon: .symbol("x"),
                            targets: [CleanTarget(path: "/Users/u/Library/Caches/A", mode: .contents)], safety: .safe, groupKey: "app.x")
        let caution = JunkItem(id: "b", category: .appCache, title: "B", icon: .symbol("x"),
                               targets: [CleanTarget(path: "/Users/u/Library/Containers/B/Data/Library/Caches", mode: .contents)],
                               safety: .caution, groupKey: "app.x")
        let out = JunkScanner.resolveClaims([safe, caution], ignored: [])
        XCTAssertEqual(out.count, 2, "谨慎的内容不能并入默认勾选的条目")
        XCTAssertEqual(Set(out.map(\.id)).count, 2)
    }

    func testTrashCategoryRunsFirst() {
        let chat = JunkItem(id: "c", category: .chat, title: "c", icon: .symbol("x"), safety: .risky)
        let trash = JunkItem(id: "t", category: .trash, title: "t", icon: .symbol("x"), safety: .safe)
        XCTAssertEqual(JunkCleaner.executionOrder([chat, trash]).map(\.id), ["t", "c"])
    }

    func testDeniedPathCollapse() {
        let root = "/tmp/x"
        let c = Remover.collapse(["/tmp/x/a", "/tmp/x/a/b/c", "/tmp/x/d/e"], within: root)
        XCTAssertEqual(c, ["/tmp/x/a", "/tmp/x/d/e"])
        let many = (0..<400).map { "/tmp/x/dir\($0 % 4)/f\($0)" }
        let collapsed = Remover.collapse(many, within: root)
        XCTAssertEqual(Set(collapsed), Set((0..<4).map { "/tmp/x/dir\($0)" }))
        XCTAssertTrue(collapsed.allSatisfy { Paths.isDescendant($0, of: root) })
    }

    func testTreemapCoversArea() {
        let values: [Double] = [50, 25, 12, 8, 3, 2]
        let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
        let rects = Treemap.layout(values: values, in: rect)
        let area = rects.reduce(0.0) { $0 + Double($1.width * $1.height) }
        XCTAssertEqual(area, 400 * 300, accuracy: 1)
        for (i, r) in rects.enumerated() {
            XCTAssertTrue(rect.insetBy(dx: -0.5, dy: -0.5).contains(r), "rect \(i) 越界")
            XCTAssertEqual(Double(r.width * r.height) / (400 * 300), values[i] / 100, accuracy: 0.001)
        }
    }
}

final class MonitorTests: XCTestCase {
    func testSpeedFormat() {
        XCTAssertEqual(SpeedFormat.compact(0), "0B/s")
        XCTAssertEqual(SpeedFormat.compact(12_345), "12K/s")
        XCTAssertEqual(SpeedFormat.compact(1_500_000), "1.5M/s")
    }

    func testPhysicalInterfaceFilter() {
        XCTAssertTrue(SystemSampler.isPhysicalInterface("en0"))
        XCTAssertTrue(SystemSampler.isPhysicalInterface("pdp_ip0"))
        XCTAssertFalse(SystemSampler.isPhysicalInterface("utun3"), "VPN 隧道不重复计算")
        XCTAssertFalse(SystemSampler.isPhysicalInterface("lo0"))
        XCTAssertFalse(SystemSampler.isPhysicalInterface("bridge0"))
    }

    func testSamplerProducesSaneValues() {
        let sampler = SystemSampler()
        _ = sampler.sample(includeProcesses: true)
        Thread.sleep(forTimeInterval: 0.5)
        let s = sampler.sample(includeProcesses: true)
        XCTAssertFalse(s.cpu.perCore.isEmpty)
        XCTAssert((0...1).contains(s.cpu.total))
        XCTAssertGreaterThan(s.memory.total, 0)
        XCTAssert(s.memory.used > 0 && s.memory.used <= s.memory.total)
        XCTAssertGreaterThan(s.disk.total, 0)
        XCTAssertFalse(s.processes.isEmpty, "至少能看到当前用户的进程")
        XCTAssertGreaterThan(s.cpuInfo.logicalCores, 0)
        if let g = s.gpu { XCTAssert((0...1).contains(g.utilization)) }
        for f in s.sensors.fans { XCTAssertGreaterThanOrEqual(f.rpm, 0) }
        if let t = s.sensors.cpu { XCTAssert((5...130).contains(t)) }
    }
}
