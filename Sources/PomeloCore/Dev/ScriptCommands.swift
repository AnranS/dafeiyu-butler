import Foundation

/// 脚本命令：放在 ~/Library/Application Support/Dafeiyu/Scripts 里的可执行脚本，自动出现在启动器里。
/// 在脚本开头的注释里写元数据（任何注释符号都行）：
///   # @dafeiyu.title 重启本地数据库
///   # @dafeiyu.subtitle docker compose restart postgres
///   # @dafeiyu.icon arrow.clockwise          SF Symbols 名字
///   # @dafeiyu.mode output                   silent（只提示结果）/ output（显示输出）/ terminal（在终端里运行）
///   # @dafeiyu.argument 分支名                需要一个参数：在启动器里输入“标题 参数”
///   # @dafeiyu.confirm 确定要重启吗？         运行前先确认
///   # @dafeiyu.cwd ~/Desktop/open-lark       工作目录
///   # @dafeiyu.keywords db postgres 数据库    额外的搜索词
public struct ScriptCommand: Codable, Sendable, Identifiable, Hashable {
    public enum Mode: String, Codable, Sendable { case silent, output, terminal }

    public var id: String { path }
    public var path: String
    public var title: String
    public var subtitle: String?
    public var icon: String?
    public var mode: Mode = .output
    public var argument: String?
    public var confirm: String?
    public var cwd: String?
    public var keywords: [String] = []
}

public enum ScriptCommands {
    public static var directory: String { Brand.support("Scripts") }

    /// 读出全部脚本（没有写 title 的用文件名）
    public static func load(from dir: String = directory) -> [ScriptCommand] {
        Paths.children(dir).filter { !$0.hasPrefix(".") && !$0.hasSuffix(".md") }.compactMap { name in
            let path = Paths.join(dir, name)
            guard !Paths.isDirectory(path), let data = FileManager.default.contents(atPath: path) else { return nil }
            return parse(String(decoding: data.prefix(8192), as: UTF8.self), path: path)
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    static func parse(_ text: String, path: String) -> ScriptCommand {
        var name = Paths.name(path)
        if let dot = name.lastIndex(of: "."), dot != name.startIndex { name = String(name[..<dot]) }
        var cmd = ScriptCommand(path: path, title: name)
        var seen = Set<Substring>()
        for line in text.split(separator: "\n").prefix(60) {
            // 只认“注释符号 + @dafeiyu.键 值”开头的行（说明文字里顺带提到的不算）；改名前的 @pomelo. 也认
            let body = line.drop { $0.isWhitespace || "#/-;\"*".contains($0) }
            guard let tag = ["@dafeiyu.", "@pomelo."].first(where: { body.hasPrefix($0) }) else { continue }
            let rest = body.dropFirst(tag.count)
            let key = rest.prefix { !$0.isWhitespace }
            let value = rest.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
            // 同一个键以第一次出现的为准
            guard !value.isEmpty, seen.insert(key).inserted else { continue }
            switch key {
            case "title": cmd.title = value
            case "subtitle", "description": cmd.subtitle = value
            case "icon": cmd.icon = value
            case "mode": cmd.mode = ScriptCommand.Mode(rawValue: value.lowercased()) ?? .output
            case "argument", "argument1": cmd.argument = value
            case "confirm": cmd.confirm = value
            case "cwd", "currentDirectoryPath": cmd.cwd = Paths.expand(value)
            case "keywords": cmd.keywords = value.split(separator: " ").map(String.init)
            default: break
            }
        }
        return cmd
    }

    /// 运行命令行：有 shebang 就直接执行（补上可执行权限），否则用 /bin/sh
    public static func argv(_ s: ScriptCommand, argument: String?) -> [String] {
        let head = (FileManager.default.contents(atPath: s.path).map { String(decoding: $0.prefix(2), as: UTF8.self) }) ?? ""
        var argv: [String]
        if head == "#!" {
            ensureExecutable(s.path)
            argv = [s.path]
        } else {
            argv = ["/bin/sh", s.path]
        }
        if let argument, !argument.isEmpty { argv.append(argument) }
        return argv
    }

    public static func ensureExecutable(_ path: String) {
        guard !FileManager.default.isExecutableFile(atPath: path) else { return }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let mode = (attrs?[.posixPermissions] as? NSNumber)?.int16Value ?? 0o644
        try? FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode | 0o100)], ofItemAtPath: path)
    }

    /// 新建示例脚本，返回路径
    @discardableResult
    public static func createExample(in dir: String = directory) throws -> String {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = Paths.join(dir, L("示例-开发环境.sh"))
        let text = L("""
        #!/bin/zsh
        # @dafeiyu.title 示例：看看开发环境
        # @dafeiyu.subtitle 打印 Node、Python、Go 的版本（改成你自己的脚本）
        # @dafeiyu.icon terminal
        # @dafeiyu.mode output
        # @dafeiyu.keywords example 示例 版本

        # 这个文件夹里的脚本都会出现在大肥鱼管家的启动器里，开头的注释写元数据（键名前加 @dafeiyu.）：
        #   title / subtitle / icon（SF Symbols 名字）/ keywords（额外的搜索词）
        #   mode：silent 只提示结果、output 显示输出、terminal 在终端里运行
        #   argument：需要一个参数时写参数说明，在启动器里输入“标题 参数”
        #   confirm：运行前先确认的提示；cwd：工作目录
        echo "Node   $(node --version 2>/dev/null || echo 没有安装)"
        echo "Python $(python3 --version 2>/dev/null || echo 没有安装)"
        echo "Go     $(go version 2>/dev/null || echo 没有安装)"

        """)
        if !Paths.exists(path) {
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            ensureExecutable(path)
        }
        return path
    }

    /// 写一个临时的 .command 文件：用终端打开它就会在新窗口里运行这些命令（不需要“自动化”权限）
    public static func terminalCommandFile(cwd: String?, command: String, keepOpen: Bool = true) throws -> String {
        let dir = Brand.cache("Terminal")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // 清掉一天前的旧文件
        for name in Paths.children(dir) {
            let p = Paths.join(dir, name)
            if let d = Paths.modificationDate(p), Date().timeIntervalSince(d) > 86_400 { try? FileManager.default.removeItem(atPath: p) }
        }
        let path = Paths.join(dir, "dafeiyu-\(UUID().uuidString.prefix(8)).command")
        var lines = ["#!/bin/zsh -l"]
        if let cwd { lines.append("cd \(Shell.quote(cwd)) || exit 1") }
        lines.append("clear")
        lines.append(command)
        if keepOpen { lines.append("exec \"${SHELL:-/bin/zsh}\" -l") }
        try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o700))], ofItemAtPath: path)
        return path
    }
}
