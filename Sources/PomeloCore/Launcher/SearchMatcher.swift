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

    /// 匹配得分，越大越相关；不匹配返回 nil。`keys` 来自 `keys(for:)`。
    public static func score(_ query: String, keys: [String]) -> Int? {
        let q = normalize(query)
        guard !q.isEmpty else { return 0 }
        let compact = q.replacingOccurrences(of: " ", with: "")
        var best: Int?
        for (i, key) in keys.enumerated() {
            guard var s = score(q, compact: compact, key: key) else { continue }
            if i > 0 { s -= 15 }   // 主标题以外的键略低一点
            if best == nil || s > best! { best = s }
        }
        return best
    }

    static func score(_ q: String, compact: String, key: String) -> Int? {
        if key == q || key == compact { return 1000 }
        if key.hasPrefix(q) || key.hasPrefix(compact) {
            return 900 - min(150, key.count - q.count)
        }
        // 某个单词的开头：“code” 命中 “visual studio code”
        let words = key.split(separator: " ")
        if words.count > 1, words.dropFirst().contains(where: { $0.hasPrefix(q) || $0.hasPrefix(compact) }) {
            return 760 - min(150, key.count - q.count)
        }
        if let r = key.range(of: q) ?? key.range(of: compact) {
            return 600 - min(200, key.distance(from: key.startIndex, to: r.lowerBound) * 10)
        }
        // 按顺序出现的字符（“vscd” → “visual studio code”），间隔越大分越低
        guard compact.count >= 2, let gaps = subsequenceGaps(compact, in: key.replacingOccurrences(of: " ", with: "")) else {
            return nil
        }
        let s = 400 - gaps * 12
        return s > 120 ? s : nil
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
