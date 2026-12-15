import Foundation

/// 删除前的最后一道防线：无论规则怎么写错，都不允许删除这些位置。
///
/// 所有比较都在“规范化 + 小写”后进行（APFS 默认不区分大小写，`/users/x` 与 `/Users/x` 是同一个目录）。
public enum PathSafety {
    public enum Origin: Sendable {
        /// 自动规则（垃圾清理、开发者清理等）——限制最严格
        case rule
        /// 用户在列表中明确勾选的文件（大文件、重复文件、空间透镜、卸载）
        case user
    }

    public enum Verdict: Equatable, Sendable {
        case allowed
        case refused(String)
        public var isAllowed: Bool { self == .allowed }
    }

    static let home = Paths.home

    /// 这些路径本身永远不能被删除（但其中的内容可以按规则删除）。
    static let protectedExact: Set<String> = {
        var s: Set<String> = [
            "/", "/System", "/Library", "/Applications", "/Users", "/Users/Shared", "/Volumes",
            "/private", "/private/var", "/private/tmp", "/private/etc", "/var", "/tmp", "/etc",
            "/usr", "/usr/local", "/bin", "/sbin", "/opt", "/opt/homebrew", "/cores", "/dev",
            "/System/Volumes/Data", "/Library/Caches", "/Library/Logs", "/Library/Application Support",
            "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/Preferences",
            "/Library/PrivilegedHelperTools", "/Library/Developer", "/private/var/log", "/private/var/folders",
            "/opt/homebrew/Cellar", "/usr/local/Cellar",
        ]
        let userDirs = [
            "", "Library", "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Public",
            "Applications", "Developer", ".Trash", ".ssh", ".gnupg", ".config", ".local", ".cache", ".aws",
            "Library/Caches", "Library/Logs", "Library/Application Support", "Library/Containers",
            "Library/Group Containers", "Library/Preferences", "Library/Developer", "Library/Developer/Xcode",
            "Library/Developer/CoreSimulator", "Library/Mail", "Library/Messages", "Library/Safari",
            "Library/Keychains", "Library/Mobile Documents", "Library/CloudStorage", "Library/Fonts",
            "Library/LaunchAgents", "Library/Saved Application State", "Library/HTTPStorages",
            "Library/WebKit", "Library/Cookies", "Library/Application Scripts", "Library/Accounts",
            "Library/Calendars", "Library/Photos",
        ]
        for d in userDirs { s.insert(d.isEmpty ? home : Paths.join(home, d)) }
        return Set(s.map { $0.lowercased() })
    }()

    /// 这些目录树中的任何内容都不允许被删除。
    static let forbiddenTrees: [String] = [
        "/System", "/bin", "/sbin", "/usr/bin", "/usr/sbin", "/usr/lib", "/usr/libexec", "/usr/share",
        "/private/var/db", "/private/var/root", "/private/etc", "/Library/Apple",
        "/Library/Keychains", "/Library/Security", "/Library/SystemExtensions", "/Library/Extensions",
        Paths.join(home, "Library/Keychains"), Paths.join(home, "Library/Accounts"),
    ].map { $0.lowercased() }

    /// 自动规则不允许进入的目录树（云盘、iCloud、隐私数据——删除会同步删除云端数据）。
    static let ruleForbiddenTrees: [String] = [
        Paths.join(home, "Library/Mobile Documents"),
        Paths.join(home, "Library/CloudStorage"),
        Paths.join(home, "Library/Messages"),
        Paths.join(home, "Library/Photos"),
        Paths.join(home, "Library/Keychains"),
        Paths.join(home, "Library/Application Support/CloudDocs"),
        Paths.join(home, "Library/Caches/CloudKit"),
        Paths.join(home, ".ssh"),
        Paths.join(home, ".gnupg"),
        Paths.join(home, ".aws"),
    ].map { $0.lowercased() }

    /// 自动规则允许操作的根目录。
    static let ruleAllowedRoots: [String] = [
        home,
        "/Library/Caches", "/Library/Logs", "/private/var/log", "/private/var/folders",
        "/Applications", "/Library/Application Support", "/Library/LaunchAgents",
        "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools", "/Library/Preferences",
        "/Library/Developer", "/Volumes", "/opt/homebrew/Cellar", "/usr/local/Cellar",
    ].map { $0.lowercased() }

    /// 这些目录本身受保护，但允许“清空其中的内容”
    static let contentsAllowed: Set<String> = [
        Paths.join(home, ".Trash"), "/Library/Logs", "/private/var/log",
    ].reduce(into: Set<String>()) { $0.insert($1.lowercased()) }

    /// 合并重复的斜杠、去掉末尾斜杠。
    static func normalize(_ p: String) -> String {
        var out = ""
        out.reserveCapacity(p.count)
        var lastSlash = false
        for ch in p {
            if ch == "/" {
                if lastSlash { continue }
                lastSlash = true
            } else {
                lastSlash = false
            }
            out.append(ch)
        }
        if out.count > 1 && out.hasSuffix("/") { out.removeLast() }
        return out
    }

    /// - Parameter mode: `.contents` 表示只删除目录内的内容、保留目录本身
    public static func check(_ rawPath: String, origin: Origin, mode: CleanTarget.Mode = .item) -> Verdict {
        let path = normalize(Paths.canonical(rawPath))
        guard path.hasPrefix("/") else { return .refused(L("不是绝对路径")) }
        let comps = path.split(separator: "/", omittingEmptySubsequences: false)
        if comps.contains("..") || comps.contains(".") { return .refused(L("路径包含 . 或 ..")) }
        let written = checkLocation(path, origin: origin, mode: mode)
        guard written.isAllowed else { return written }
        // 上面查的是路径的“写法”。上级目录里有符号链接时，真正被删掉的东西在别处：
        // ~/link/Library（link 指向主目录）写法上不在保护名单里，删的却是 ~/Library；/etc/hosts 其实是 /private/etc/hosts。
        // 所以把上级目录解析成真实位置，再查一遍
        guard let real = resolvedLocation(path), comparisonKey(real) != comparisonKey(path) else { return .allowed }
        // 自动规则干脆不经过符号链接干活：规则的路径是我们自己拼的，中间冒出符号链接说明有别的东西动过这里
        if origin == .rule { return .refused(L("路径经过符号链接")) }
        return checkLocation(real, origin: origin, mode: mode)
    }

    /// 路径真正落在哪儿：上级目录里的符号链接全部解析掉，最后一段保持原样
    ///（删一个符号链接只是删掉链接本身，不会动它指向的东西，所以最后一段不解析）。上级目录不存在时返回 nil
    static func resolvedLocation(_ path: String) -> String? {
        guard path != "/", let parent = Paths.realpath(Paths.parent(path)) else { return nil }
        let real = normalize(Paths.canonical(Paths.join(parent, Paths.name(path))))
        // 主目录本身就经过符号链接的机器（主目录放在别的卷上）：换回平时的写法，保护名单才对得上
        if let realHome, Paths.isSameOrDescendant(real, of: realHome) { return home + real.dropFirst(realHome.count) }
        return real
    }

    /// 主目录解析掉符号链接之后的写法；和平时的写法一样时为 nil
    static let realHome: String? = {
        guard let r = Paths.realpath(home).map({ normalize(Paths.canonical($0)) }), r != home else { return nil }
        return r
    }()

    /// 比较两个写法是不是同一个位置：不分大小写、不分 Unicode 的合成 / 分解写法
    static func comparisonKey(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// 按位置判断（纯字符串比较，path 已经规范化过）
    static func checkLocation(_ path: String, origin: Origin, mode: CleanTarget.Mode) -> Verdict {
        let lower = path.lowercased()

        for t in forbiddenTrees where Paths.isSameOrDescendant(lower, of: t) {
            return .refused(L("系统目录"))
        }
        if mode == .contents && contentsAllowed.contains(lower) {
            return checkTreeRules(path, lower: lower, origin: origin, allowSameAsRoot: true)
        }
        if protectedExact.contains(lower) { return .refused(L("受保护的系统或用户目录")) }
        // /Volumes/<卷名> 本身不可删除
        if lower.hasPrefix("/volumes/") && lower.split(separator: "/").count <= 2 {
            return .refused(L("卷的根目录"))
        }
        return checkTreeRules(path, lower: lower, origin: origin, allowSameAsRoot: false)
    }

    static func checkTreeRules(_ path: String, lower: String, origin: Origin, allowSameAsRoot: Bool) -> Verdict {
        switch origin {
        case .user:
            return .allowed
        case .rule:
            for t in ruleForbiddenTrees where Paths.isSameOrDescendant(lower, of: t) {
                return .refused(L("云盘或隐私数据目录，自动规则不处理"))
            }
            let inRoot = ruleAllowedRoots.contains {
                allowSameAsRoot ? Paths.isSameOrDescendant(lower, of: $0) : Paths.isDescendant(lower, of: $0)
            }
            guard inRoot else { return .refused(L("不在允许清理的范围内")) }
            if Paths.isDescendant(path, of: home) && Paths.hasSymlinkAncestor(path) {
                return .refused(L("路径经过符号链接"))
            }
            return .allowed
        }
    }
}
