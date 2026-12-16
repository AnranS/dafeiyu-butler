import XCTest
@testable import PomeloCore

/// 第三轮：启动器按字节匹配（结果要和按字符串匹配完全一样）、token 账本的去重表改成只追加 / 用到才读 / 账本留在内存里。
/// 会话记录都是临时目录里生成的假数据。
final class LauncherAIRound3Tests: XCTestCase {
    // MARK: 启动器匹配

    /// 固定种子的随机数，每次跑的语料一样
    struct LCG {
        var state: UInt64
        mutating func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 33)
        }
        mutating func pick<T>(_ xs: [T]) -> T { xs[next() % xs.count] }
    }

    func testIndexedKeysMatchExactlyLikeStringKeys() {
        var rng = LCG(state: 42)
        let ascii = ["Safari", "Visual Studio Code", "visual-studio code", "Xcode", "System Settings", "QQ", "iTerm2",
                     "Activity Monitor", "a b  c", "TextEdit", "Final Cut Pro", "GitHub Desktop", "node_modules", "C++ Tools"]
        let cjk = ["微信", "QQ音乐", "系统设置", "清空废纸篓", "网易云音乐", "计算器", "活动监视器", "腾讯会议", "大肥鱼管家", "カタカナ ひらがな"]
        let odd = ["Café Münchën", "한국어 앱", "emoji 😀 app", "e\u{301}cole", "Ｆｕｌｌ　Ｗｉｄｔｈ", "naïve — test", "ไทย", "Ελληνικά"]
        var items: [[String]] = []
        for _ in 0..<400 {
            var names = [rng.pick(ascii + cjk + odd)]
            if rng.next() % 3 == 0 { names.append(rng.pick(ascii + cjk)) }
            if rng.next() % 5 == 0 { names[0] += " \(rng.next() % 50)" }
            items.append(names)
        }
        let strings = items.map { SearchMatcher.keys(for: $0) }
        let indexed = items.map { SearchMatcher.indexedKeys(for: $0) }
        var queries = ["", " ", "s", "sa", "saf", "SAFARI", "vsc", "vs code", "visual studio", "code", "wx", "weixin", "wei xin", "微信",
                       "qqyl", "qq yin le", "xtsz", "系统", "设置", "qingkong", "fei zhi lou", "jsq", "cafe", "café", "munchen",
                       "한국", "😀", "e\u{301}", "ｆｕｌｌ", "a b c", "ab c", "abc", "c++", "—", "ไท", "ελλ", "x", "zzzz", "カタ", "ひら", "pro 1"]
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz 微信系统设置qQ音乐é")
        for _ in 0..<300 {
            queries.append(String((0..<(1 + rng.next() % 5)).map { _ in rng.pick(alphabet) }))
        }
        var compared = 0, hits = 0
        for raw in queries {
            let q = SearchMatcher.Query(raw)
            for i in items.indices {
                let a = SearchMatcher.match(q, keys: strings[i])
                let b = SearchMatcher.match(q, keys: indexed[i])
                XCTAssertEqual(a, b, "query “\(raw)” keys \(strings[i])")
                compared += 1
                if a != nil { hits += 1 }
            }
        }
        XCTAssertGreaterThan(compared, 100_000)
        XCTAssertGreaterThan(hits, 1_000)
        XCTAssertEqual(SearchMatcher.indexedKeys(for: ["微信"]).strings, SearchMatcher.keys(for: ["微信"]))
    }

    // MARK: token 账本

    var tmp = ""

    override func setUp() {
        tmp = Paths.join(NSTemporaryDirectory(), "dfy-round3-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(atPath: Paths.join(tmp, "claude/p"), withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: tmp) }

    func ledger(_ dir: String = "ledger") -> AITokenLedger {
        AITokenLedger(directory: Paths.join(tmp, dir), roots: .init(claude: [Paths.join(tmp, "claude")], codex: []))
    }

    let now = Date()

    /// 一行 Claude Code 的助手消息（只有用量，没有内容）
    func line(_ id: String, output: Int) -> String {
        let f = ISO8601DateFormatter()
        let ts = f.string(from: now.addingTimeInterval(-3600))
        return #"{"type":"assistant","timestamp":"\#(ts)","requestId":"r-\#(id)","message":{"id":"m-\#(id)","model":"claude-test","usage":{"input_tokens":10,"output_tokens":\#(output),"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}"# + "\n"
    }

    func append(_ name: String, _ text: String) {
        let path = Paths.join(tmp, "claude/p/" + name)
        if let fh = FileHandle(forWritingAtPath: path) {
            fh.seekToEndOfFile()
            fh.write(Data(text.utf8))
            try? fh.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: Data(text.utf8))
        }
    }

    /// 改之前读去重表的写法：不是 12 的整数倍就当成空表
    func oldLoadOwners(_ path: String) -> [UInt64: UInt32]? {
        guard let data = FileManager.default.contents(atPath: path), data.count % 12 == 0 else { return nil }
        var out: [UInt64: UInt32] = [:]
        data.withUnsafeBytes { raw in
            var i = 0
            while i + 12 <= raw.count {
                out[UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: i, as: UInt64.self))] =
                    UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i + 8, as: UInt32.self))
                i += 12
            }
        }
        return out
    }

    func size(_ path: String) -> Int { (FileManager.default.contents(atPath: path) ?? Data()).count }

    func total(_ s: AITokenSummary) -> Int64 { s.month.claude.total }

    func testOwnersAreAppendedAndStillReadableTheOldWay() {
        let l = ledger()
        append("a.jsonl", line("1", output: 5) + line("2", output: 7))
        XCTAssertEqual(total(l.refresh(now: now)), 32)
        XCTAssertEqual(size(l.ownersPath), 24)
        append("a.jsonl", line("3", output: 1))
        XCTAssertEqual(total(l.refresh(now: now)), 43)
        XCTAssertEqual(size(l.ownersPath), 36)
        let d = l.diagnostics
        XCTAssertEqual(d.ownerAppends, 2)
        XCTAssertEqual(d.ownerRewrites, 0)
        XCTAssertEqual(d.ownerLoads, 1, "去重表只读一次，之后留在内存里")
        XCTAssertEqual(d.stateLoads, 1, "账本只解码一次")
        XCTAssertEqual(oldLoadOwners(l.ownersPath)?.count, 3)
    }

    func testNothingNewMeansOwnersAreNeverRead() {
        append("a.jsonl", line("1", output: 5))
        XCTAssertEqual(total(ledger().refresh(now: now)), 15)
        let l = ledger()
        XCTAssertEqual(total(l.refresh(now: now)), 15)
        XCTAssertEqual(total(l.refresh(now: now)), 15)
        let d = l.diagnostics
        XCTAssertFalse(d.ownersLoaded)
        XCTAssertEqual(d.ownerLoads, 0)
        XCTAssertEqual(d.stateLoads, 1)
        XCTAssertEqual(total(l.cachedSummary(now: now)!), 15)
        l.trimMemory()
        XCTAssertFalse(l.diagnostics.stateCached)
        XCTAssertEqual(total(l.refresh(now: now)), 15)
    }

    /// App 和命令行各有一个账本对象、用同一个文件夹：轮流更新，结果和从头读一遍一样；续聊复制过来的旧消息不重复算
    func testTwoLedgersOnOneFolder() {
        let app = ledger(), cli = ledger()
        append("a.jsonl", line("1", output: 5))
        XCTAssertEqual(total(app.refresh(now: now)), 15)
        append("a.jsonl", line("2", output: 5))
        XCTAssertEqual(total(cli.refresh(now: now)), 30)
        append("b.jsonl", line("1", output: 5) + line("2", output: 5) + line("3", output: 9))   // 复制了 1、2，新增 3
        XCTAssertEqual(total(app.refresh(now: now)), 49)
        append("a.jsonl", line("4", output: 1))
        XCTAssertEqual(total(cli.refresh(now: now)), 60)
        XCTAssertEqual(total(app.refresh(now: now)), 60)
        XCTAssertEqual(total(ledger("fresh").refresh(now: now)), 60)
        XCTAssertEqual(oldLoadOwners(app.ownersPath)?.count, 4)
        XCTAssertEqual(app.diagnostics.ownerRewrites + cli.diagnostics.ownerRewrites, 0)
    }

    func testTornTailIsCutOffAndDedupeSurvives() {
        let l = ledger()
        append("a.jsonl", line("1", output: 5) + line("2", output: 5))
        XCTAssertEqual(total(l.refresh(now: now)), 30)
        let fh = FileHandle(forWritingAtPath: l.ownersPath)!
        fh.seekToEndOfFile()
        fh.write(Data([1, 2, 3, 4, 5]))
        try? fh.close()
        XCTAssertNil(oldLoadOwners(l.ownersPath), "老写法读到半项会把整张表当成空的")
        append("b.jsonl", line("2", output: 5) + line("9", output: 1))
        XCTAssertEqual(total(ledger().refresh(now: now)), 41, "消息 2 是复制的，不再算")
        XCTAssertEqual(size(l.ownersPath) % 12, 0)
        XCTAssertEqual(oldLoadOwners(l.ownersPath)?.count, 3)
    }

    /// 文件变短了（被截断 / 换了内容）：它认领过的消息去掉、从头重读，去重表整个重写一次
    func testTruncatedFileIsRereadAndOwnersRewritten() {
        let l = ledger()
        append("a.jsonl", line("1", output: 5) + line("2", output: 5) + line("3", output: 5))
        append("b.jsonl", line("7", output: 2))
        XCTAssertEqual(total(l.refresh(now: now)), 57)
        FileManager.default.createFile(atPath: Paths.join(tmp, "claude/p/a.jsonl"), contents: Data(line("8", output: 1).utf8))
        XCTAssertEqual(total(l.refresh(now: now)), 23)
        XCTAssertEqual(l.diagnostics.ownerRewrites, 1)
        XCTAssertEqual(oldLoadOwners(l.ownersPath)?.count, 2)
        XCTAssertEqual(total(ledger("fresh").refresh(now: now)), 23)
    }

    /// 改之前写去重表的写法（整个重写，顺序随意）写出来的文件，新写法接着用
    func testFileRewrittenTheOldWayIsPickedUp() {
        let l = ledger()
        append("a.jsonl", line("1", output: 5))
        XCTAssertEqual(total(l.refresh(now: now)), 15)
        append("a.jsonl", line("2", output: 5))
        XCTAssertEqual(total(l.refresh(now: now)), 30)
        // 另一个进程（老版本）整个重写了去重表
        var data = Data()
        for (k, v) in oldLoadOwners(l.ownersPath)!.sorted(by: { $0.key > $1.key }) {
            withUnsafeBytes(of: k.littleEndian) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) }
        }
        FileManager.default.createFile(atPath: l.ownersPath + ".tmp", contents: data)
        XCTAssertEqual(rename(l.ownersPath + ".tmp", l.ownersPath), 0)
        append("b.jsonl", line("2", output: 5) + line("3", output: 4))
        XCTAssertEqual(total(l.refresh(now: now)), 44)
        XCTAssertEqual(l.diagnostics.ownerLoads, 2, "文件换过了，重新读")
        XCTAssertEqual(oldLoadOwners(l.ownersPath)?.count, 3)
    }

    /// 批量列目录的结果和以前 FileManager 枚举的一样（隐藏的不要、不跟符号链接、路径是解开符号链接以后的）
    func testListingMatchesFileManagerEnumerator() throws {
        let fm = FileManager.default
        let root = Paths.join(tmp, "tree")
        for d in ["a/b", ".hid", "other/deep", "dir.jsonl"] { try fm.createDirectory(atPath: Paths.join(root, d), withIntermediateDirectories: true) }
        for f in ["top.jsonl", "a/one.jsonl", "a/b/two.jsonl", "a/skip.txt", ".hid/h.jsonl", ".dot.jsonl", "dir.jsonl/in.jsonl", "other/deep/o.jsonl"] {
            fm.createFile(atPath: Paths.join(root, f), contents: Data("x\n".utf8))
        }
        try fm.createSymbolicLink(atPath: Paths.join(root, "a/linkdir"), withDestinationPath: Paths.join(root, "other"))
        try fm.createSymbolicLink(atPath: Paths.join(root, "a/link.jsonl"), withDestinationPath: Paths.join(root, "top.jsonl"))
        try fm.createSymbolicLink(atPath: Paths.join(tmp, "rootlink"), withDestinationPath: root)
        func old(_ dir: String) -> [String] {
            guard let e = fm.enumerator(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: [.isRegularFileKey],
                                        options: [.skipsHiddenFiles]) else { return [] }
            var out: [String] = []
            for case let url as URL in e where url.lastPathComponent.hasSuffix(".jsonl") {
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { out.append(url.path) }
            }
            return out.sorted()
        }
        for dir in [root, root + "/", Paths.join(tmp, "rootlink"), Paths.join(tmp, "missing"), Paths.join(root, "top.jsonl")] {
            XCTAssertEqual(AISessionListing().files(under: dir).map(\.path).sorted(), old(dir), dir.replacingOccurrences(of: tmp, with: ""))
        }
        XCTAssertEqual(old(root).count, 5)
    }
}
