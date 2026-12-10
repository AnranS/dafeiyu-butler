import Foundation

public enum Paths {
    /// 真实用户主目录（App 非沙盒运行）。
    public static let home: String = {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }()

    public static let dataVolumePrefix = "/System/Volumes/Data"

    public static func expand(_ p: String) -> String {
        if p == "~" { return home }
        if p.hasPrefix("~/") { return home + p.dropFirst(1) }
        return p
    }

    public static func join(_ a: String, _ b: String) -> String {
        if a.hasSuffix("/") { return a + b }
        return a + "/" + b
    }

    public static func join(_ a: String, _ parts: String...) -> String {
        parts.reduce(a) { join($0, $1) }
    }

    public static func lib(_ sub: String) -> String { join(home, "Library", sub) }

    public static func parent(_ p: String) -> String {
        (p as NSString).deletingLastPathComponent
    }

    public static func name(_ p: String) -> String {
        (p as NSString).lastPathComponent
    }

    /// p 是否等于 root 或位于 root 之下。
    public static func isSameOrDescendant(_ p: String, of root: String) -> Bool {
        if p == root { return true }
        let r = root.hasSuffix("/") ? root : root + "/"
        return p.hasPrefix(r)
    }

    public static func isDescendant(_ p: String, of root: String) -> Bool {
        p != root && isSameOrDescendant(p, of: root)
    }

    /// 解析符号链接后的真实路径；不存在时返回 nil。
    public static func realpath(_ p: String) -> String? {
        guard let r = Darwin.realpath(p, nil) else { return nil }
        defer { free(r) }
        return String(cString: r)
    }

    /// 用于显示：主目录替换为 ~，去掉数据卷前缀。
    public static func display(_ p: String) -> String {
        let s = canonical(p)
        if s == home { return "~" }
        if s.hasPrefix(home + "/") { return "~" + s.dropFirst(home.count) }
        return s
    }

    /// 系统卷上的 firmlink：数据卷相对路径 → 根目录下的路径（来自 /usr/share/firmlinks，如 “Users” → “/Users”）
    static let firmlinks: [(dataRelative: String, rootPath: String)] = {
        guard let text = try? String(contentsOfFile: "/usr/share/firmlinks", encoding: .utf8) else {
            return [("Users", "/Users"), ("Applications", "/Applications"), ("Library", "/Library"),
                    ("private", "/private"), ("usr/local", "/usr/local"), ("opt", "/opt"), ("Volumes", "/Volumes"),
                    ("cores", "/cores")]
        }
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[0].hasPrefix("/") else { return nil }
            return (parts[1], parts[0])
        }
    }()

    /// /System/Volumes/Data 下经 firmlink 暴露到根目录的路径换成根目录下的写法（两者是同一个文件）；
    /// 没有 firmlink 的（如 /System/Volumes/Data/macOS Install Data）保持原样。
    public static func canonical(_ p: String) -> String {
        guard p.hasPrefix(dataVolumePrefix + "/") else { return p }
        let rel = String(p.dropFirst(dataVolumePrefix.count + 1))
        for (dataRel, rootPath) in firmlinks where rel == dataRel || rel.hasPrefix(dataRel + "/") {
            return rootPath + rel.dropFirst(dataRel.count)
        }
        return p
    }

    public static func exists(_ p: String) -> Bool {
        var st = stat()
        return lstat(p, &st) == 0
    }

    public static func isDirectory(_ p: String) -> Bool {
        var st = stat()
        guard lstat(p, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    public static func isSymlink(_ p: String) -> Bool {
        var st = stat()
        guard lstat(p, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    public static func modificationDate(_ p: String) -> Date? {
        var st = stat()
        guard lstat(p, &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec))
    }

    /// 列出目录下的直接子项名称（不跟随符号链接）。
    public static func children(_ dir: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    }

    /// 简单 glob，支持 * ? [] 与 {a,b}；不会返回路径中途经过符号链接的结果。
    public static func glob(_ pattern: String) -> [String] {
        let expanded = expand(pattern)
        var gt = glob_t()
        defer { globfree(&gt) }
        let flags = GLOB_BRACE | GLOB_NOSORT
        guard Darwin.glob(expanded, flags, nil, &gt) == 0 else { return [] }
        var results: [String] = []
        for i in 0..<Int(gt.gl_matchc) {
            if let c = gt.gl_pathv[i] {
                let p = String(cString: c)
                if !hasSymlinkAncestor(p) { results.append(p) }
            }
        }
        return results.sorted()
    }

    /// 路径的祖先中（不含自身）是否有符号链接。只检查主目录之下的部分。
    public static func hasSymlinkAncestor(_ p: String) -> Bool {
        let base: String
        if isDescendant(p, of: home) { base = home } else { base = "/" }
        var cur = parent(p)
        while cur.count > base.count && cur != "/" {
            if isSymlink(cur) { return true }
            cur = parent(cur)
        }
        return false
    }

    /// 文件夹名像 bundle id（如 com.foo.bar）。
    public static func looksLikeBundleID(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, s.count <= 120 else { return false }
        for part in parts {
            if part.isEmpty { return false }
            for ch in part.unicodeScalars {
                let ok = CharacterSet.alphanumerics.contains(ch) || ch == "-" || ch == "_"
                if !ok { return false }
            }
        }
        let first = parts[0].lowercased()
        // 排除像 1.2.3 这类版本号
        if first.allSatisfy({ $0.isNumber }) { return false }
        return true
    }
}
