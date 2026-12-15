import Foundation

// 托管的 env.sh：大肥鱼管家只改自己那一段（用标记包起来），其余内容原样保留；每次写入前先备份。
// 这一段可以重复 source（登录 shell 会在 .zprofile 和 .zshrc 里各 source 一次）。

public struct ManagedEnvConfig: Codable, Equatable, Sendable {
    /// zsh：PATH 自动去重（typeset -U path）
    public var dedupePath = false
    /// 把 Homebrew 挪到系统目录前面
    public var homebrewBeforeSystem = false
    /// 默认的 Node.js（开发环境目录 node/ 下的目录名，例如 v24.11.1）
    public var node: String?
    /// 默认的 Go（开发环境目录 go/ 下的目录名）
    public var go: String?
    /// JAVA_HOME
    public var javaHome: String?
    /// ANDROID_HOME
    public var androidHome: String?

    public init() {}

    public var isEmpty: Bool { self == ManagedEnvConfig() }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dedupePath = c.lenient(.dedupePath, false)
        homebrewBeforeSystem = c.lenient(.homebrewBeforeSystem, false)
        node = try? c.decodeIfPresent(String.self, forKey: .node)
        go = try? c.decodeIfPresent(String.self, forKey: .go)
        javaHome = try? c.decodeIfPresent(String.self, forKey: .javaHome)
        androidHome = try? c.decodeIfPresent(String.self, forKey: .androidHome)
    }

    private enum CodingKeys: String, CodingKey { case dedupePath, homebrewBeforeSystem, node, go, javaHome, androidHome }
}

public enum ManagedEnv {
    public static let begin = "# >>> dafeiyu managed >>>"
    public static let end = "# <<< dafeiyu managed <<<"
    static let configPrefix = "# dafeiyu-config: "
    /// 改名前（Pomelo）写的标记：读的时候也认，下次写入时换成新标记
    static let legacyMarkers = [("# >>> Pomelo 托管 >>>", "# <<< Pomelo 托管 <<<")]  // l10n:keep 旧版的标记
    static let legacyConfigPrefix = "# pomelo-config: "

    public enum Failure: Error, LocalizedError {
        case missingFile(String)
        case unreadable(String)
        /// 文件在，但不是 UTF-8 编码（比如里面有一段 GBK 的注释）：不改它
        case notUTF8(String)
        /// 托管段的开头、结尾标记不成对（比如手动删掉了其中一行）
        case brokenBlock(String)

        public var errorDescription: String? {
            switch self {
            case .missingFile(let p): return L("找不到 \(Paths.display(p))")
            case .unreadable(let p): return L("读不了 \(Paths.display(p))")
            case .notUTF8(let p): return L("\(Paths.display(p)) 不是 UTF-8 编码，为了不弄坏它没有改动")
            case .brokenBlock(let p): return L("\(Paths.display(p)) 里大肥鱼管家那一段的开头、结尾标记不成对，请先手动修好（或把那一段整个删掉）再试")
            }
        }
    }

    // MARK: 读取

    /// 读出托管段里的配置；没有托管段时返回空配置
    public static func read(_ file: String) -> ManagedEnvConfig {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return ManagedEnvConfig() }
        return parse(text)
    }

    public static func parse(_ text: String) -> ManagedEnvConfig {
        guard let block = blockRange(in: text) else { return ManagedEnvConfig() }
        for line in text[block].split(separator: "\n") {
            guard let prefix = [configPrefix, legacyConfigPrefix].first(where: { line.hasPrefix($0) }) else { continue }
            let json = line.dropFirst(prefix.count)
            if let c = try? JSONDecoder().decode(ManagedEnvConfig.self, from: Data(json.utf8)) { return c }
        }
        return ManagedEnvConfig()
    }

    public static func hasBlock(_ file: String) -> Bool {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return false }
        return blockRange(in: text) != nil
    }

    static func blockRange(in text: String) -> Range<String.Index>? {
        for (open, close) in [(begin, end)] + legacyMarkers {
            if let b = text.range(of: open), let e = text.range(of: close, range: b.upperBound..<text.endIndex) {
                return b.lowerBound..<e.upperBound
            }
        }
        return nil
    }

    /// 开头、结尾标记是不是成对的。不成对时不能自动改：
    /// - 只有开头没有结尾：以前会当成“没有托管段”再追加一段，下次写入时从孤零零的那个开头一直替换到新段的结尾，
    ///   中间用户自己写的内容就没了；
    /// - 一个结尾前面有两个开头：同样会把两个开头之间的内容一起换掉
    static func markersAreSound(_ text: String) -> Bool {
        for (open, close) in [(begin, end)] + legacyMarkers {
            guard let b = text.range(of: open) else { continue }
            guard let e = text.range(of: close, range: b.upperBound..<text.endIndex) else { return false }
            if text.range(of: open, range: b.upperBound..<e.lowerBound) != nil { return false }
        }
        return true
    }

    // MARK: 生成

    /// 生成托管段（不含前后的换行）
    public static func render(_ c: ManagedEnvConfig, root: String, homebrewPrefix: String = "/opt/homebrew") -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = (try? encoder.encode(c)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        var lines = [
            begin,
            "# " + L("由大肥鱼管家的“开发环境”页生成，请在大肥鱼管家里修改（手动改动会被覆盖）；删掉这一整段即可停用。"),
            configPrefix + json,
            "dafeiyu_path_ensure() {",
            L("  # 把目录放到 PATH 里第一个系统目录（/usr/local/bin、/usr/bin…）前面；已经在它前面就不动，重复的去掉"),
            "  [ -d \"$1\" ] || return 0",
            "  dafeiyu_rest=\"$PATH:\"; dafeiyu_out=\"\"; dafeiyu_done=0",
            "  while [ -n \"$dafeiyu_rest\" ]; do",
            "    dafeiyu_e=\"${dafeiyu_rest%%:*}\"; dafeiyu_rest=\"${dafeiyu_rest#*:}\"",
            "    [ -z \"$dafeiyu_e\" ] && continue",
            "    if [ \"$dafeiyu_e\" = \"$1\" ]; then",
            "      [ \"$dafeiyu_done\" = 1 ] && continue",
            "      dafeiyu_done=1",
            "    else",
            "      case \"$dafeiyu_e\" in",
            "        /usr/local/bin|/usr/bin|/bin|/usr/sbin|/sbin|/System/*|/Library/Apple/*|/var/run/*)",
            "          if [ \"$dafeiyu_done\" = 0 ]; then dafeiyu_out=\"${dafeiyu_out:+$dafeiyu_out:}$1\"; dafeiyu_done=1; fi ;;",
            "      esac",
            "    fi",
            "    dafeiyu_out=\"${dafeiyu_out:+$dafeiyu_out:}$dafeiyu_e\"",
            "  done",
            "  [ \"$dafeiyu_done\" = 0 ] && dafeiyu_out=\"${dafeiyu_out:+$dafeiyu_out:}$1\"",
            "  PATH=\"$dafeiyu_out\"",
            "  unset dafeiyu_rest dafeiyu_out dafeiyu_done dafeiyu_e",
            "}",
        ]
        if c.dedupePath { lines.append("[ -n \"${ZSH_VERSION:-}\" ] && typeset -U path PATH") }
        // 先放的排在前面：大肥鱼管家管理的 Node / Go / JDK 优先于 Homebrew 里的同名命令
        if let node = c.node { lines.append("dafeiyu_path_ensure \(Shell.quote(Paths.join(root, "node", node, "bin")))") }
        if let go = c.go { lines.append("dafeiyu_path_ensure \(Shell.quote(Paths.join(root, "go", go, "bin")))") }
        if let jh = c.javaHome {
            lines.append("export JAVA_HOME=\(Shell.quote(jh))")
            lines.append("dafeiyu_path_ensure \"$JAVA_HOME/bin\"")
        }
        if let ah = c.androidHome {
            lines.append("export ANDROID_HOME=\(Shell.quote(ah))")
            lines.append("dafeiyu_path_ensure \"$ANDROID_HOME/platform-tools\"")
        }
        if c.homebrewBeforeSystem {
            lines.append("dafeiyu_path_ensure \(Shell.quote(Paths.join(homebrewPrefix, "bin")))")
            lines.append("dafeiyu_path_ensure \(Shell.quote(Paths.join(homebrewPrefix, "sbin")))")
        }
        lines.append("export PATH")
        lines.append("unset -f dafeiyu_path_ensure")
        lines.append(end)
        return lines.joined(separator: "\n")
    }

    /// 把托管段写进文本：有就替换，没有就追加到末尾；配置为空时删掉托管段
    public static func merged(_ text: String, config: ManagedEnvConfig, root: String) -> String {
        var t = text
        if let r = blockRange(in: t) {
            if config.isEmpty {
                // 连同前面的一个空行一起删掉
                var lower = r.lowerBound
                if lower > t.startIndex, t[t.index(before: lower)] == "\n" {
                    let before = t.index(before: lower)
                    if before > t.startIndex, t[t.index(before: before)] == "\n" { lower = before }
                }
                var upper = r.upperBound
                if upper < t.endIndex, t[upper] == "\n" { upper = t.index(after: upper) }
                t.removeSubrange(lower..<upper)
            } else {
                t.replaceSubrange(r, with: render(config, root: root))
            }
            return t
        }
        guard !config.isEmpty else { return t }
        if !t.isEmpty && !t.hasSuffix("\n") { t += "\n" }
        if !t.isEmpty { t += "\n" }
        return t + render(config, root: root) + "\n"
    }

    // MARK: 写入

    public static var backupDirectory: String { Brand.support("Backups") }

    /// 备份一个文件（每个文件保留最近 30 份），返回备份路径。
    /// 备份名里带着完整路径的短哈希：Cursor 和 VS Code 的配置都叫 mcp.json，不带的话两边的备份混在一起分不清，
    /// 还互相挤占那 30 份的名额。（以前不带哈希的旧备份原样留着）
    @discardableResult
    public static func backup(_ file: String) throws -> String {
        let dir = backupDirectory
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let prefix = backupPrefix(for: file)
        let dest = Paths.join(dir, prefix + f.string(from: Date()))
        try? FileManager.default.removeItem(atPath: dest)
        // 文件是符号链接时备份它指向的内容：copyItem 对着链接只会再复制出一个链接，
        // 等链接指向的文件被改掉，这份“备份”也跟着变了
        try FileManager.default.copyItem(atPath: writeDestination(file), toPath: dest)
        let old = Paths.children(dir).filter { $0.hasPrefix(prefix) }.sorted()
        for extra in old.dropLast(30) { try? FileManager.default.removeItem(atPath: Paths.join(dir, extra)) }
        return dest
    }

    /// 备份文件名的前缀：文件名.路径哈希.（后面接时间）
    static func backupPrefix(for file: String) -> String {
        let name = Paths.name(file).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        // FNV-1a：只是用来区分不同目录下的同名文件，不需要密码学强度；同一个路径每次算出来都一样
        var hash: UInt32 = 2_166_136_261
        for byte in file.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return "\(name).\(String(format: "%08x", hash))."
    }

    /// 读一个配置文件的文本。读不了、或者不是 UTF-8 都报错——绝不能当成空文件处理，否则写回去时原来的内容就没了
    static func readText(_ file: String) throws -> String {
        guard let data = FileManager.default.contents(atPath: file) else { throw Failure.unreadable(file) }
        guard let text = String(data: data, encoding: .utf8) else { throw Failure.notUTF8(file) }
        return text
    }

    /// 写回配置文件。文件是符号链接时（很多人把点文件链接到自己的 dotfiles 仓库）写进它指向的那个文件：
    /// 原子写入是“写临时文件再改名”，直接对着链接写会把链接本身换成普通文件，仓库里那一份就不再更新了
    static func writeText(_ text: String, to file: String) throws {
        try text.write(toFile: writeDestination(file), atomically: true, encoding: .utf8)
    }

    static func writeDestination(_ file: String) -> String {
        Paths.isSymlink(file) ? (Paths.realpath(file) ?? file) : file
    }

    /// 应用配置：先备份，再替换托管段。返回备份路径
    @discardableResult
    public static func apply(_ config: ManagedEnvConfig, file: String, root: String) throws -> String {
        guard Paths.exists(file) else { throw Failure.missingFile(file) }
        let text = try readText(file)
        guard markersAreSound(text) else { throw Failure.brokenBlock(file) }
        let backupPath = try backup(file)
        try writeText(merged(text, config: config, root: root), to: file)
        return backupPath
    }

    // MARK: 初始化

    /// 登录 shell 会读的配置文件。
    /// bash 的登录 shell 只读 ~/.bash_profile、~/.bash_login、~/.profile 里**第一个存在的**：
    /// 用户只有 ~/.profile 时如果去新建 ~/.bash_profile，~/.profile 就再也不会被读到了。所以已有哪个就用哪个，都没有才用 .bash_profile
    public static func shellRCFiles(shell: String, home: String = Paths.home) -> [String] {
        if shell.hasSuffix("bash") {
            let candidates = [".bash_profile", ".bash_login", ".profile"].map { Paths.join(home, $0) }
            return [candidates.first(where: Paths.exists) ?? candidates[0], Paths.join(home, ".bashrc")]
        }
        return [Paths.join(home, ".zprofile"), Paths.join(home, ".zshrc")]
    }

    /// 新建开发环境目录和 env.sh，并在 shell 配置文件里加一行 source（已经有了就不加）。返回改动过的文件
    @discardableResult
    public static func initialize(root: String, shell: String, home: String = Paths.home) throws -> [String] {
        let fm = FileManager.default
        // 先把要改的配置文件都读一遍：有一个读不了就整个停下，不留下改了一半的状态。
        // 文件在但读不出来（不是 UTF-8、没有权限、悬空的链接）时绝不能当成空文件：那样写回去就只剩我们加的那一行了
        let rcFiles = shellRCFiles(shell: shell, home: home)
        var existing: [String: String] = [:]
        for rc in rcFiles where Paths.exists(rc) { existing[rc] = try readText(rc) }

        try fm.createDirectory(atPath: Paths.join(root, "bin"), withIntermediateDirectories: true)
        var changed: [String] = []
        let envFile = Paths.join(root, "env.sh")
        if !Paths.exists(envFile) {
            let text = """
            # \(L("开发环境（由大肥鱼管家创建）。可以重复 source。"))
            export DEVTOOLS_HOME=\(Shell.quote(root))
            case ":$PATH:" in
              *":$DEVTOOLS_HOME/bin:"*) ;;
              *) PATH="$DEVTOOLS_HOME/bin:$PATH" ;;
            esac
            export PATH

            """
            try text.write(toFile: envFile, atomically: true, encoding: .utf8)
            changed.append(envFile)
        }
        let line = "source \(Shell.quote(envFile))"
        for rc in rcFiles {
            var text = existing[rc] ?? ""
            if text.contains(envFile) { continue }
            if existing[rc] != nil { try backup(rc) }
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            text += "\n# \(L("大肥鱼管家开发环境（工具链、默认版本）"))\n\(line)\n"
            try writeText(text, to: rc)
            changed.append(rc)
        }
        return changed
    }
}
