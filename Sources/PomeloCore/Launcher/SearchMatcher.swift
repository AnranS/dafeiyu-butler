import Foundation

/// 启动器的搜索匹配：中文名、英文名、拼音全拼、拼音 / 单词首字母都能命中，
/// 例如 “wx”“weixin”“微信”“WeChat” 都能找到微信，“vsc” 能找到 Visual Studio Code。
public enum SearchMatcher {
    /// 为一组名称生成搜索键（全部小写）。第一个名称是主标题，匹配时权重最高。
    public static func keys(for names: [String]) -> [String] {
        var out: [String] = []
        func add(_ s: String) {
            let k = normalize(s)
            if !k.isEmpty && !out.contains(k) { out.append(k) }
        }
        for name in names { add(name) }
        for name in names {
            if containsHan(name) {
                let tokens = pinyinTokens(name)
                let latin = tokens.map(\.text).joined(separator: " ")
                add(latin)                                            // “wei xin”“qq yin le”
                add(latin.replacingOccurrences(of: " ", with: ""))    // “weixin”“qqyinle”
                add(tokens.map { $0.isHan ? String($0.text.prefix(1)) : $0.text }.joined())   // “wx”“qqyl”
                if tokens.count >= 2 { add(tokens.compactMap(\.text.first).map(String.init).joined()) }   // “qyl”
            } else {
                let words = splitWords(name)
                if words.count >= 2 { add(words.compactMap(\.first).map(String.init).joined()) }   // “vsc”
            }
        }
        return out
    }

    /// 处理好的查询（打字时每个条目都要比一次，归一化只做一次）
    public struct Query: Sendable, Equatable {
        /// 归一化后的查询（小写、合并空白）
        public let text: String
        /// 去掉空格
        public let compact: String
        public var isEmpty: Bool { text.isEmpty }
        // 下面几项给按字节比的那条路用（见 Keys）
        let textBytes: ContiguousArray<UInt8>
        let compactBytes: ContiguousArray<UInt8>
        /// 字符数（String.count）
        let textCount: Int
        let compactCount: Int
        /// 只含“一个码位就是一个字符”的字符（见 isPlain）
        let plain: Bool

        public init(_ raw: String) {
            text = SearchMatcher.normalize(raw)
            compact = text.replacingOccurrences(of: " ", with: "")
            textBytes = ContiguousArray(text.utf8)
            compactBytes = ContiguousArray(compact.utf8)
            textCount = text.count
            compactCount = compact.count
            plain = text.unicodeScalars.allSatisfy { SearchMatcher.isPlain($0.value) }
        }
    }

    // MARK: - 建索引时处理好的搜索键

    /// 一组搜索键，建索引时处理好：所有键的 UTF-8 接在一起，另外记下每个键的字符数、第一个以外各个单词的起点。
    ///
    /// 打字时每个条目的每个键都要比一遍（几千个键）。按字符串比（`match(_:keys: [String])`）每比一个键都要拆一次单词、
    /// 去一次空格，各分配一次内存；这里直接在字节上比，一次内存都不分配。
    /// 结果和按字符串比完全一样：只有“一个码位就是一个字符”的键和查询（ASCII、汉字、假名、常见的拉丁字母和标点，见 `isPlain`）
    /// 才在字节上比，其余的（带组合符号的、表情、韩文、泰文……）仍旧按字符串比。
    public struct Keys: Sendable, Equatable {
        public let strings: [String]
        let bytes: ContiguousArray<UInt8>
        let entries: ContiguousArray<Entry>
        /// 各个键里第二个及以后的单词的起点（相对这个键的开头，字节）
        let wordStarts: ContiguousArray<Int32>

        struct Entry: Sendable {
            /// 这个键在 bytes 里的起点和长度（不能按字节比的键不存字节，都是 0）
            var offset: Int32
            var length: Int32
            /// 字符数（String.count；只在 plain 时用，这时等于码位数）
            var count: Int32
            var firstWord: Int32
            var wordCount: Int32
            var plain: Bool
            var ascii: Bool
        }

        public static let empty = Keys([])

        public init(_ strings: [String]) {
            self.strings = strings
            var bytes = ContiguousArray<UInt8>()
            var entries = ContiguousArray<Entry>()
            var words = ContiguousArray<Int32>()
            entries.reserveCapacity(strings.count)
            for s in strings {
                var plain = true, ascii = true
                var count = 0
                for u in s.unicodeScalars {
                    if !SearchMatcher.isPlain(u.value) { plain = false; break }
                    if u.value >= 0x80 { ascii = false }
                    count += 1
                }
                guard plain else {
                    entries.append(Entry(offset: 0, length: 0, count: 0, firstWord: 0, wordCount: 0, plain: false, ascii: false))
                    continue
                }
                let start = bytes.count
                let firstWord = words.count
                // 单词：空格隔开的每一段（和 split(separator: " ") 一样，连续的空格不产生空单词）；第一个单词不记
                var inWord = false, seenFirst = false
                for b in s.utf8 {
                    if b == 0x20 {
                        inWord = false
                    } else if !inWord {
                        inWord = true
                        if seenFirst { words.append(Int32(bytes.count - start)) } else { seenFirst = true }
                    }
                    bytes.append(b)
                }
                entries.append(Entry(offset: Int32(start), length: Int32(bytes.count - start), count: Int32(count),
                                     firstWord: Int32(firstWord), wordCount: Int32(words.count - firstWord), plain: true, ascii: ascii))
            }
            self.bytes = bytes
            self.entries = entries
            self.wordStarts = words
        }

        public var isEmpty: Bool { strings.isEmpty }

        public static func == (a: Keys, b: Keys) -> Bool { a.strings == b.strings }

        /// 接在一起（脚本带参数时把整句也算作一个键）
        public static func + (a: Keys, b: Keys) -> Keys { Keys(a.strings + b.strings) }
    }

    /// `keys(for:)` 的结果直接处理成按字节比的形式
    public static func indexedKeys(for names: [String]) -> Keys { Keys(keys(for: names)) }

    /// 一个码位就是一个字符、和别的码位既不会合成也不等价的那些字符：ASCII 的可见字符和空格、拉丁字母补充和扩展 A / B、
    /// 常见的破折号和引号、中日文标点、平假名、片假名、汉字。只由它们组成的字符串，按字节比和按字符比
    /// （String 的 ==、hasPrefix、count、range(of:)）结果一样——没有组合符号、零宽连接符、表情修饰符、韩文字母这些
    /// 会把几个码位并成一个字符的东西，也没有哪两个不同的码位序列是规范等价的。
    @inline(__always)
    static func isPlain(_ v: UInt32) -> Bool {
        switch v {
        case 0x20...0x7E: return true
        case 0xA1...0xAC, 0xAE...0x24F: return true        // 不含不换行空格（U+00A0）和软连字符（U+00AD）
        case 0x2010...0x2027: return true                  // ‐ – — ‘ ’ “ ” • …
        case 0x3001...0x3003, 0x3008...0x3011: return true // 、。〃〈〉《》「」『』【】
        case 0x3041...0x3096: return true                  // 平假名（不含单独的浊点 U+3099 / U+309A）
        case 0x30A1...0x30FA, 0x30FC: return true          // 片假名、长音符
        case 0x3400...0x4DBF, 0x4E00...0x9FFF: return true // 汉字（和 containsHan 同一范围）
        default: return false
        }
    }

    /// 匹配结果。quality：5 完全一致、4 开头一致、3 某个单词的开头、2 包含、1 按顺序出现的字符；空查询为 0
    public struct Match: Sendable, Equatable {
        public let score: Int
        public let quality: Int
    }

    /// 匹配得分，越大越相关；不匹配返回 nil。`keys` 来自 `keys(for:)`。
    public static func score(_ query: String, keys: [String]) -> Int? {
        match(Query(query), keys: keys)?.score
    }

    /// 和 score 一样，另外给出匹配程度；多个键都命中时取匹配程度最高、其次得分最高的那个
    public static func match(_ q: Query, keys: [String]) -> Match? {
        guard !q.isEmpty else { return Match(score: 0, quality: 0) }
        var best: Match?
        for (i, key) in keys.enumerated() {
            guard let m = match(q.text, compact: q.compact, key: key) else { continue }
            let s = i > 0 ? m.score - 15 : m.score   // 主标题以外的键略低一点
            if best == nil || m.quality > best!.quality || (m.quality == best!.quality && s > best!.score) {
                best = Match(score: s, quality: m.quality)
            }
        }
        return best
    }

    /// 和上面一样，键是建索引时处理好的（见 Keys）：能按字节比的直接在字节上比，不分配内存；结果和按字符串比一样
    public static func match(_ q: Query, keys: Keys) -> Match? {
        guard !q.isEmpty else { return Match(score: 0, quality: 0) }
        var best: Match?
        @inline(__always) func take(_ m: Match, _ i: Int) {
            let s = i > 0 ? m.score - 15 : m.score   // 主标题以外的键略低一点
            if best == nil || m.quality > best!.quality || (m.quality == best!.quality && s > best!.score) {
                best = Match(score: s, quality: m.quality)
            }
        }
        guard q.plain else {
            for (i, key) in keys.strings.enumerated() {
                if let m = match(q.text, compact: q.compact, key: key) { take(m, i) }
            }
            return best
        }
        keys.bytes.withUnsafeBufferPointer { kb in
            keys.wordStarts.withUnsafeBufferPointer { wb in
                q.textBytes.withUnsafeBufferPointer { tb in
                    q.compactBytes.withUnsafeBufferPointer { cb in
                        guard let t = tb.baseAddress, let c = cb.baseAddress else { return }
                        for i in 0..<keys.entries.count {
                            let e = keys.entries[i]
                            let m: Match?
                            if e.plain, let base = kb.baseAddress {
                                m = plainMatch(key: base + Int(e.offset), length: Int(e.length), count: Int(e.count), ascii: e.ascii,
                                               words: wb.baseAddress.map { $0 + Int(e.firstWord) }, wordCount: Int(e.wordCount),
                                               text: t, textLength: tb.count, textCount: q.textCount,
                                               compact: c, compactLength: cb.count, compactCount: q.compactCount)
                            } else if e.plain {
                                m = nil   // 空的键（长度 0）：非空的查询不可能命中
                            } else {
                                m = match(q.text, compact: q.compact, key: keys.strings[i])
                            }
                            if let m { take(m, i) }
                        }
                    }
                }
            }
        }
        return best
    }

    /// 在字节上比一个键。每一步都对应 match(_:compact:key:) 里的同一步，只对“一个码位就是一个字符”的键和查询成立
    static func plainMatch(key k: UnsafePointer<UInt8>, length kLen: Int, count kCount: Int, ascii: Bool,
                           words: UnsafePointer<Int32>?, wordCount: Int,
                           text t: UnsafePointer<UInt8>, textLength tLen: Int, textCount tCount: Int,
                           compact c: UnsafePointer<UInt8>, compactLength cLen: Int, compactCount cCount: Int) -> Match? {
        // 查询里没有空格时两份是一样的，只比一份
        let same = tLen == cLen
        // 完全一致
        if (kLen == tLen && memcmp(k, t, tLen) == 0) || (!same && kLen == cLen && memcmp(k, c, cLen) == 0) {
            return Match(score: 1000, quality: 5)
        }
        // 开头一致
        if (kLen > tLen && memcmp(k, t, tLen) == 0) || (!same && kLen > cLen && memcmp(k, c, cLen) == 0) {
            return Match(score: 900 - min(150, kCount - tCount), quality: 4)
        }
        // 某个单词的开头。单词里没有空格，查询带空格时不可能以它开头，所以只用去掉空格的那份比
        // （比上了就说明这几个字节里没有空格，没有越过单词的边界）
        if wordCount > 0, let words {
            for w in 0..<wordCount {
                let start = Int(words[w])
                if start + cLen <= kLen, memcmp(k + start, c, cLen) == 0 {
                    return Match(score: 760 - min(150, kCount - tCount), quality: 3)
                }
            }
        }
        // 包含：先找原样的，找不到再找去掉空格的
        var found = memmem(k, kLen, t, tLen)
        if found == nil, !same { found = memmem(k, kLen, c, cLen) }
        if let found {
            let offset = UnsafeRawPointer(k).distance(to: UnsafeRawPointer(found))
            var characters = offset
            if !ascii {
                // 前面有几个字符：不算 UTF-8 的后续字节
                characters = 0
                for i in 0..<offset where k[i] & 0xC0 != 0x80 { characters += 1 }
            }
            return Match(score: 600 - min(200, characters * 10), quality: 2)
        }
        // 按顺序出现的字符（键里的空格不算），间隔越大分越低；间隔到 24 个时分数已经不够了，不用再找
        guard cCount >= 2 else { return nil }
        var gaps = 0
        var started = false
        var i = 0
        var j = 0
        while j < cLen {
            let ql = scalarLength(c[j])
            var hit = false
            while i < kLen {
                let b = k[i]
                if b == 0x20 { i += 1; continue }
                let kl = scalarLength(b)
                if kl == ql, i + kl <= kLen, memcmp(k + i, c + j, ql) == 0 {
                    i += kl
                    hit = true
                    started = true
                    break
                }
                if started {
                    gaps += 1
                    if gaps >= 24 { return nil }
                }
                i += kl
            }
            if !hit { return nil }
            j += ql
        }
        let s = 400 - gaps * 12
        return s > 120 ? Match(score: s, quality: 1) : nil
    }

    /// UTF-8 首字节 → 这个码位占几个字节
    @inline(__always)
    static func scalarLength(_ lead: UInt8) -> Int {
        lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4
    }

    static func score(_ q: String, compact: String, key: String) -> Int? {
        match(q, compact: compact, key: key)?.score
    }

    static func match(_ q: String, compact: String, key: String) -> Match? {
        if key == q || key == compact { return Match(score: 1000, quality: 5) }
        if key.hasPrefix(q) || key.hasPrefix(compact) {
            return Match(score: 900 - min(150, key.count - q.count), quality: 4)
        }
        // 某个单词的开头：“code” 命中 “visual studio code”
        let words = key.split(separator: " ")
        if words.count > 1, words.dropFirst().contains(where: { $0.hasPrefix(q) || $0.hasPrefix(compact) }) {
            return Match(score: 760 - min(150, key.count - q.count), quality: 3)
        }
        if let r = key.range(of: q) ?? key.range(of: compact) {
            return Match(score: 600 - min(200, key.distance(from: key.startIndex, to: r.lowerBound) * 10), quality: 2)
        }
        // 按顺序出现的字符（“vscd” → “visual studio code”），间隔越大分越低
        guard compact.count >= 2, let gaps = subsequenceGaps(compact, in: key.replacingOccurrences(of: " ", with: "")) else {
            return nil
        }
        let s = 400 - gaps * 12
        return s > 120 ? Match(score: s, quality: 1) : nil
    }

    /// q 的每个字符是否按顺序出现在 s 中；返回跳过的字符数
    static func subsequenceGaps(_ q: String, in s: String) -> Int? {
        var gaps = 0
        var it = s.makeIterator()
        var started = false
        for qc in q {
            var found = false
            while let c = it.next() {
                if c == qc { found = true; started = true; break }
                if started { gaps += 1 }
            }
            if !found { return nil }
        }
        return gaps
    }

    // MARK: - 文本处理

    /// 小写、去掉首尾空白、合并连续空白、去掉变音符号（é → e）
    public static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return folded.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public static func containsHan(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
    }

    /// 汉字转拼音（不带声调，字与字之间用空格分开）：“QQ音乐” → “qq yin le”
    public static func pinyin(_ s: String) -> String? {
        let m = NSMutableString(string: s)
        guard CFStringTransform(m, nil, kCFStringTransformToLatin, false),
              CFStringTransform(m, nil, kCFStringTransformStripDiacritics, false) else { return nil }
        let out = normalize(m as String)
        return out.isEmpty ? nil : out
    }

    /// 逐字转拼音：汉字一个字一个词，连续的字母数字保留为一个词（“QQ音乐” → qq / yin / le）
    static func pinyinTokens(_ s: String) -> [(text: String, isHan: Bool)] {
        var tokens: [(text: String, isHan: Bool)] = []
        var run = ""
        func flush() {
            if !run.isEmpty { tokens.append((run.lowercased(), false)); run = "" }
        }
        for ch in s {
            if containsHan(String(ch)) {
                flush()
                if let p = pinyin(String(ch)) { tokens.append((p, true)) }
            } else if ch.isLetter || ch.isNumber {
                run.append(ch)
            } else {
                flush()
            }
        }
        flush()
        return tokens.map { (normalize($0.text), $0.isHan) }.filter { !$0.text.isEmpty }
    }

    /// 英文名拆成单词：空格、连字符、点、驼峰（“VisualStudioCode”“visual-studio code”）
    static func splitWords(_ s: String) -> [String] {
        var words: [String] = []
        var cur = ""
        var prevLower = false
        for ch in s {
            if !(ch.isLetter || ch.isNumber) {
                if !cur.isEmpty { words.append(cur); cur = "" }
                prevLower = false
                continue
            }
            if ch.isUppercase && prevLower && !cur.isEmpty { words.append(cur); cur = "" }
            cur.append(ch)
            prevLower = ch.isLowercase
        }
        if !cur.isEmpty { words.append(cur) }
        return words.map { $0.lowercased() }
    }
}
