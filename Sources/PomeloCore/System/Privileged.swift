import Foundation

/// 通过 AppleScript `do shell script ... with administrator privileges` 执行需要管理员权限的命令。
/// 一批命令只弹一次密码框。
public enum AdminRunner {
    public struct Outcome: Sendable {
        public var cancelled: Bool
        public var failedIndexes: Set<Int>
        public var output: String
        public var succeeded: Bool { !cancelled && failedIndexes.isEmpty }
    }

    private static let failMarker = "__POMELO_FAIL__"

    public static func run(commands: [[String]], prompt: String) -> Outcome {
        guard !commands.isEmpty else { return Outcome(cancelled: false, failedIndexes: [], output: "") }
        let apple = "\(appleScript(for: commands)) with administrator privileges with prompt \(appleScriptString(prompt))"
        let r = Shell.run("/usr/bin/osascript", ["-e", apple], timeout: 1800)
        if r.status != 0 {
            let cancelled = r.stderr.contains("-128") || r.stderr.lowercased().contains("cancel")
            return Outcome(cancelled: cancelled, failedIndexes: Set(commands.indices), output: r.stderr)
        }
        return Outcome(cancelled: false, failedIndexes: failedIndexes(in: r.stdout), output: r.stdout)
    }

    /// `do shell script "…"`：每条命令单独一行，失败的打印一个带序号的标记。提权的那半句由 run 接在后面
    ///（单独拆出来，测试才能不提权地把同一段脚本原样跑一遍）
    static func appleScript(for commands: [[String]]) -> String {
        var lines: [String] = []
        for (i, cmd) in commands.enumerated() {
            let quoted = cmd.map(Shell.quote).joined(separator: " ")
            lines.append("{ \(quoted) ; } >/dev/null 2>&1 || echo \(failMarker)\(i)")
        }
        return "do shell script \(appleScriptString(lines.joined(separator: "\n")))"
    }

    /// 输出里标记为失败的命令序号
    static func failedIndexes(in output: String) -> Set<Int> {
        var failed = Set<Int>()
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix(failMarker), let i = Int(line.dropFirst(failMarker.count)) { failed.insert(i) }
        }
        return failed
    }

    /// 生成删除目标的管理员命令。无法完整表达目标规则、或者没法保证安全时返回空数组（调用方应记为失败、不删除）。
    ///
    /// - 直接删除用 `find -xdev ... -delete`：不跨设备；也不像 root 身份的 `rm -rf` 那样会清除文件的“已锁定”标记。
    /// - 移到废纸篓用 `mv -n`：目标重名时绝不覆盖。
    /// - 命令不直接写目标的完整路径，而是“先进到目标所在的目录、核对这个目录还是检查时的那一个，再操作 ./名字”（见 pin）。
    public static func commands(for target: CleanTarget, method: RemovalMethod, origin: PathSafety.Origin = .user) -> [[String]] {
        guard target.excluded.isEmpty else { return [] }
        let days = target.olderThanDays.flatMap { $0 > 0 ? $0 : nil }
        // 移动只能整体进行：不支持“只清空内容”或按时间过滤
        if method == .trash, target.mode != .item || days != nil { return [] }
        guard let pin = pin(target, origin: origin) else { return [] }
        let item = "./" + pin.name   // 加上 ./：名字以 - 开头也不会被当成选项
        let command: [String]
        switch method {
        case .trash:
            command = ["/bin/mv", "-n", item, Paths.join(Paths.home, ".Trash", reserveTrashName(for: target.path))]
        case .permanent:
            switch (target.mode, days) {
            case (.item, nil):
                command = ["/usr/bin/find", item, "-xdev", "-delete"]
            case (.contents, nil):
                command = ["/usr/bin/find", item, "-xdev", "-mindepth", "1", "-delete"]
            case (.item, let d?):
                command = ["/usr/bin/find", item, "-xdev", "-type", "f", "-mtime", "+\(d)", "-delete"]
            case (.contents, let d?):
                command = ["/usr/bin/find", item, "-xdev", "-mindepth", "1", "-type", "f", "-mtime", "+\(d)", "-delete"]
            }
        }
        return [guardPrefix + [pin.parent, pin.identity] + command]
    }

    // MARK: 钉住目标所在的目录

    /// 目标所在目录的真实路径、身份（设备号:inode），和目标在里面的名字
    struct Pin: Equatable {
        let parent: String
        let identity: String
        let name: String
    }

    /// root 那边执行的包装：进到目录里（-P：不留符号链接）、核对它的身份，对上了才执行后面真正的命令。
    /// 用法：guardPrefix + [目录, 身份, 命令…]
    static let guardPrefix = ["/bin/sh", "-c", #"cd -P -- "$1" && [ "$(/usr/bin/stat -f %d:%i .)" = "$2" ] && shift 2 && exec "$@""#, "sh"]

    /// 把目标所在的目录“钉”下来。
    ///
    /// 路径的安全检查是在我们这边（普通用户身份）做的，命令却要等用户输完密码才由 root 执行，中间可能隔很久。
    /// 如果这段时间里路径上某一级目录被换成了符号链接，root 的 find / mv 会顺着链接走到别处去删
    ///（/Library/Caches 这种谁都能往里写的目录尤其容易被做手脚）。光是“执行前再检查一遍”堵不住：密码框开着的时候照样能换。
    /// 所以记下检查通过的那个目录的身份，让 root 进到目录之后先核对身份，再用相对路径操作：
    /// 进去之后工作目录就是那个目录本身，路径上再怎么换都影响不到它。
    /// 钉不住（上级目录不存在、没权限进去、路径没通过安全检查）时返回 nil
    static func pin(_ target: CleanTarget, origin: PathSafety.Origin) -> Pin? {
        let path = PathSafety.normalize(target.path)
        guard path.hasPrefix("/"), path != "/",
              PathSafety.check(path, origin: origin, mode: target.mode).isAllowed else { return nil }
        let name = Paths.name(path)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              let parent = Paths.realpath(Paths.parent(path)) else { return nil }
        // 交给 root 的是 parent + 名字 这个写法，它自己也得通过检查（上面查的是原来的写法）
        guard PathSafety.check(Paths.join(parent, name), origin: origin, mode: target.mode).isAllowed,
              let identity = directoryIdentity(parent) else { return nil }
        return Pin(parent: parent, identity: identity, name: name)
    }

    /// 目录的身份，写法和 `/usr/bin/stat -f %d:%i` 打出来的一样。
    /// 从根目录一级一级 openat 进去，每一级都不跟随符号链接：拿到的一定是这个写法上实实在在的那个目录，
    /// 而不是“查的时候是它、打开的时候已经被换掉”的别的东西
    static func directoryIdentity(_ dir: String) -> String? {
        guard dir.hasPrefix("/") else { return nil }
        // O_SEARCH（O_EXEC | O_DIRECTORY）：只要能进这个目录就行，不要求能列出里面的内容
        let search = O_DIRECTORY | O_CLOEXEC | 0x4000_0000
        var fd = open("/", search)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        for component in dir.split(separator: "/") {
            if component == "." || component == ".." { return nil }
            let next = openat(fd, String(component), search | O_NOFOLLOW)
            guard next >= 0 else { return nil }
            close(fd)
            fd = next
        }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        // stat(1) 把设备号当成 64 位无符号数打印（负数会按符号扩展）。万一哪种文件系统上两边写法对不上，
        // 结果只是 root 那边核对不过、什么都不删
        return "\(UInt64(bitPattern: Int64(st.st_dev))):\(st.st_ino)"
    }

    /// 弹密码框之前再核对一遍：command 是之前为 target 生成的命令，那时钉住的目录现在还是不是同一个、
    /// 路径还通不通得过安全检查。不成立的命令不要再交给 root（交了也会在核对身份那一步失败，白让用户输一次密码）
    public static func stillValid(_ command: [String], for target: CleanTarget, origin: PathSafety.Origin = .user) -> Bool {
        let n = guardPrefix.count
        guard command.count > n + 2, Array(command.prefix(n)) == guardPrefix, let now = pin(target, origin: origin) else { return false }
        return command[n] == now.parent && command[n + 1] == now.identity && command.contains("./" + now.name)
    }

    private static let reservedNames = Locked(Set<String>())

    /// 为移入废纸篓的项目分配一个不会冲突的名字（同一批命令里也不会重复）。
    static func reserveTrashName(for path: String) -> String {
        let name = Paths.name(path)
        let trash = Paths.join(Paths.home, ".Trash")
        return reservedNames.withLock { reserved in
            var candidate = name
            if Paths.exists(Paths.join(trash, candidate)) || reserved.contains(candidate) {
                let ext = (name as NSString).pathExtension
                let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
                repeat {
                    let tag = UUID().uuidString.prefix(6)
                    candidate = ext.isEmpty ? "\(stem) \(tag)" : "\(stem) \(tag).\(ext)"
                } while Paths.exists(Paths.join(trash, candidate)) || reserved.contains(candidate)
            }
            reserved.insert(candidate)
            return candidate
        }
    }

    static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// 通过访达执行操作（自带权限提示、支持“放回原处”）。
public enum FinderBridge {
    @discardableResult
    public static func moveToTrash(_ paths: [String]) -> (ok: Bool, message: String) {
        guard !paths.isEmpty else { return (true, "") }
        let list = paths.map { "POSIX file \(AdminRunner.appleScriptString($0))" }.joined(separator: ", ")
        let script = """
        set theItems to {}
        repeat with f in {\(list)}
            set end of theItems to (f as alias)
        end repeat
        tell application "Finder" to delete theItems
        """
        let r = Shell.run("/usr/bin/osascript", ["-e", script], timeout: 600)
        return (r.status == 0, r.stderr)
    }

    @discardableResult
    public static func emptyTrash() -> (ok: Bool, message: String) {
        let r = Shell.run("/usr/bin/osascript", ["-e", "tell application \"Finder\" to empty trash"], timeout: 1800)
        return (r.status == 0, r.stderr)
    }
}
