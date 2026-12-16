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
    /// - 移到废纸篓：两头都钉住（目标所在的目录、废纸篓本身），绝不覆盖重名的东西，见 trashScript。
    /// - 命令不直接写目标的完整路径，而是“先进到目标所在的目录、核对这个目录还是检查时的那一个，再操作 ./名字”（见 pin）。
    public static func commands(for target: CleanTarget, method: RemovalMethod, origin: PathSafety.Origin = .user) -> [[String]] {
        commands(for: target, method: method, origin: origin, trashDirectory: nil)
    }

    /// - Parameter trashDirectory: 废纸篓的位置；nil = 当前用户的 ~/.Trash（测试时换成临时目录里的一个文件夹）
    static func commands(for target: CleanTarget, method: RemovalMethod, origin: PathSafety.Origin,
                         trashDirectory: String?) -> [[String]] {
        guard target.excluded.isEmpty else { return [] }
        let days = target.olderThanDays.flatMap { $0 > 0 ? $0 : nil }
        // 移动只能整体进行：不支持“只清空内容”或按时间过滤
        if method == .trash, target.mode != .item || days != nil { return [] }
        guard let pin = pin(target, origin: origin) else { return [] }
        let item = "./" + pin.name   // 加上 ./：名字以 - 开头也不会被当成选项
        let command: [String]
        switch method {
        case .trash:
            // 废纸篓钉不住（~/.Trash 是个符号链接、进不去）就不生成命令：宁可这一项留着，也不让 root 把东西送到别处
            guard let trash = trashDirectory.map(pinnedTrash(at:)) ?? pinnedTrash() else { return [] }
            let names = reserveTrashNames(for: pin.name, in: trash.path)
            return [trashPrefix + [pin.parent, pin.identity, item, trash.path, trash.identity,
                                   names.folder, String(getuid()), names.final]]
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

    // MARK: 移到废纸篓

    /// root 那边“移到废纸篓”的包装。
    /// 用法：trashPrefix + [目标所在的目录, 它的身份, ./名字, 废纸篓, 它的身份, 中转文件夹的名字, 用户的 uid, 进废纸篓后的名字]
    ///（前三个参数的位置和 guardPrefix 的一样，stillValid 两种都认）
    static let trashPrefix = ["/bin/sh", "-c", trashScript, "sh"]

    /// 以前是一条 `mv -n ./名字 ~/.Trash/新名字`：目标那头钉住了，废纸篓这头没有。
    /// 废纸篓在用户自己的主目录里，密码框开着的时候谁都能动它：~/.Trash 换成指向别处的符号链接，
    /// 或者在里面用那个“新名字”放一个指向别的目录的链接，root 的 mv 就把东西送进那个目录去了（mv 会跟着目标位置上的目录链接走）。
    ///
    /// 现在分三步，每一步的目的地都是别人碰不了的：
    /// 1. 进到废纸篓（核对身份，和检查时是同一个目录），在里面新建一个只有自己能进的文件夹（700），进去，
    ///    再确认进的就是刚建的那个：属主是自己、权限 700、上一级是废纸篓、里面是空的；
    /// 2. 目标先从钉住的目录搬到 /private/tmp 下一个只有自己能进的中转目录（mktemp -d；/private/tmp 带粘滞位，别人换不掉它），
    ///    再从中转目录搬进第 1 步的文件夹。分两段是因为一个进程只有一个工作目录，没法同时钉住两头；
    ///    跨卷时 mv 会改用 cp，落点在别人进不去的文件夹里，同样带不偏；
    /// 3. 最后一步是废纸篓里面的一次改名，从那个文件夹搬到废纸篓这一层。这一步不能用 mv：目的地上要是有个目录，mv 会往里搬，
    ///    而那个目录可以在它看完之后被换成链接。这里要的是不带任何“贴心”的 rename(2)（不跟链接、不往目录里搬），
    ///    基础工具里只有 perl 能直接调（env -i：不带任何环境变量）。名字被占了、或者这台机器上没有 perl，
    ///    东西就留在第 1 步的文件夹里，把文件夹交给用户——还是在废纸篓里，只是多一层。
    /// 哪一步没成都不会丢东西：没搬走的留在原处，搬到一半的放回原处；实在放不回去（原处又有了同名的东西）就留在中转目录里，并报失败。
    /// 整段写成一行（不含换行），交给 `do shell script` 时不必考虑换行怎么转
    static let trashScript = [
        #"I() { /usr/bin/stat -f %d:%i "$1"; }"#,
        #"E() { [ -e "$1" ] || [ -L "$1" ]; }"#,
        // N 从 到：不带任何“贴心”的 rename(2)——目的地上已经有东西就不做，不跟链接、不往目录里搬
        #"N() { /usr/bin/env -i /usr/bin/perl -e 'my ($f, $t) = @ARGV; exit 1 if -l $t || -e $t; exit(rename($f, $t) ? 0 : 1)' "$1" "$2" 2>/dev/null; }"#,
        #"cd -P -- "$4" && [ "$(I .)" = "$5" ] || exit 1"#,
        #"/bin/mkdir -m 700 -- "./$6" || exit 1"#,
        #"cd -P -- "./$6" && [ "$(/usr/bin/stat -f %u:%Lp .)" = "$(/usr/bin/id -u):700" ] && [ "$(I ..)" = "$5" ] && [ -z "$(/bin/ls -A .)" ] || exit 1"#,
        #"S="$(/usr/bin/mktemp -d /private/tmp/dafeiyu-trash.XXXXXXXX)" && [ -d "$S" ] || { cd -P .. && /bin/rmdir -- "./$6"; exit 1; }"#,
        #"R=0"#,
        #"( cd -P -- "$1" && [ "$(I .)" = "$2" ] && /bin/mv -n -- "$3" "$S/item" ) || R=1"#,
        // 中转目录 → 废纸篓里的文件夹（当前目录，空的、别人进不来）。没搬成就放回原处：先用 N（原处又有了同名的东西就不放）；
        // N 不成（跨卷）而原处确实空着，才用 mv——mv 遇到同名的目录会往里搬，所以先看一眼
        #"if E "$S/item"; then /bin/mv -n -- "$S/item" "$3" || R=1; if E "$S/item"; then R=1; ( cd -P -- "$1" && [ "$(I .)" = "$2" ] && { N "$S/item" "$3" || { E "$3" || /bin/mv -n -- "$S/item" "$3"; }; } ); fi; else R=1; fi"#,
        #"/bin/rmdir -- "$S" 2>/dev/null"#,
        #"if E "$3"; then N "$3" "../$8"; if E "$3"; then /usr/sbin/chown -- "$7" . || R=1; else cd -P .. && /bin/rmdir -- "./$6"; fi; else cd -P .. && /bin/rmdir -- "./$6"; R=1; fi"#,
        #"exit "$R""#,
    ].joined(separator: "; ")

    /// 当前用户的废纸篓，连同它的身份。
    /// 主目录本身经过符号链接的机器（主目录放在别的卷上）先换成真实位置；~/.Trash 这一级不解析——它是符号链接就不认
    static func pinnedTrash() -> (path: String, identity: String)? {
        pinnedTrash(at: Paths.join(Paths.realpath(Paths.home) ?? Paths.home, ".Trash"))
    }

    /// 只认“实实在在是个目录”的废纸篓：身份是从根目录一级一级不跟符号链接地进去拿到的（见 directoryIdentity），
    /// 所以这个位置上是符号链接、或者路径上哪一级是链接，都拿不到、返回 nil。没有就建一个（新账号上可能还没有）
    static func pinnedTrash(at dir: String) -> (path: String, identity: String)? {
        if !Paths.exists(dir) { mkdir(dir, 0o700) }
        guard let identity = directoryIdentity(dir) else { return nil }
        return (dir, identity)
    }

    // MARK: 钉住目标所在的目录

    /// 目标所在目录的真实路径、身份（设备号:inode），和目标在里面的名字
    struct Pin: Equatable {
        let parent: String
        let identity: String
        let name: String
    }

    /// root 那边执行的包装：进到目录里（-P：不留符号链接）、核对它的身份，对上了才执行后面真正的命令。
    /// 用法：guardPrefix + [目录, 身份, 命令…]（移到废纸篓用的是另一段，见 trashPrefix）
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
    /// 路径还通不通得过安全检查；移到废纸篓的命令还要看废纸篓是不是当时那一个。
    /// 不成立的命令不要再交给 root（交了也会在核对身份那一步失败，白让用户输一次密码）
    public static func stillValid(_ command: [String], for target: CleanTarget, origin: PathSafety.Origin = .user) -> Bool {
        let n = guardPrefix.count   // 两种包装一样长：/bin/sh -c 脚本 sh
        guard command.count > n + 2, let now = pin(target, origin: origin) else { return false }
        let prefix = Array(command.prefix(n))
        if prefix == guardPrefix {
            return command[n] == now.parent && command[n + 1] == now.identity && command.contains("./" + now.name)
        }
        if prefix == trashPrefix {
            return command.count == n + 8 && command[n] == now.parent && command[n + 1] == now.identity
                && command[n + 2] == "./" + now.name && directoryIdentity(command[n + 3]) == command[n + 4]
        }
        return false
    }

    private static let reservedNames = Locked(Set<String>())

    /// 为移入废纸篓的项目分配名字（同一批命令里也不会重复）：
    /// final 是它在废纸篓里的名字，不和已有的东西重名；folder 是中转用的文件夹的名字（见 trashScript），
    /// 正常情况下最后会被删掉，只有 final 临时被占了才会留下来装着这个项目——所以也起个看得懂的名字，不带扩展名
    ///（带着 .app 的文件夹会被访达当成一个坏掉的应用）
    static func reserveTrashNames(for name: String, in trash: String) -> (final: String, folder: String) {
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
        var plain = stem
        while plain.hasPrefix(".") { plain.removeFirst() }   // 点开头的文件夹在访达里看不见
        if plain.isEmpty { plain = "item" }
        return reservedNames.withLock { reserved in
            func taken(_ candidate: String) -> Bool {
                Paths.exists(Paths.join(trash, candidate)) || reserved.contains(Paths.join(trash, candidate).lowercased())
            }
            func tag() -> String { String(UUID().uuidString.prefix(6)) }
            var final = name
            while taken(final) {
                final = ext.isEmpty || stem.isEmpty ? "\(name) \(tag())" : "\(stem) \(tag()).\(ext)"
            }
            reserved.insert(Paths.join(trash, final).lowercased())
            var folder = "\(plain) \(tag())"
            while taken(folder) { folder = "\(plain) \(tag())" }
            reserved.insert(Paths.join(trash, folder).lowercased())
            return (final, folder)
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
