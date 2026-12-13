import Foundation

// 开发环境体检：PATH、Homebrew 顺序、被挡住的命令、JDK、Android、命令行工具、坏掉的链接……
// 只读；能修的给出修复方式（写进托管的 env.sh / 运行一条命令 / 移到废纸篓），由用户点了才执行。

public struct DoctorFinding: Codable, Identifiable, Sendable, Hashable {
    public enum Severity: Int, Codable, Comparable, Sendable {
        case ok = 0, info = 1, warning = 2, problem = 3
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
        public var title: String {
            switch self {
            case .ok: return L("正常")
            case .info: return L("提示")
            case .warning: return L("注意")
            case .problem: return L("问题")
            }
        }
    }

    public enum Fix: Codable, Sendable, Hashable {
        /// 写进托管的 env.sh
        case managed(ManagedEnvOption)
        /// 运行命令（admin 为 true 时通过系统密码框）
        case command(title: String, commands: [[String]], admin: Bool)
        /// 把这些文件移到废纸篓
        case trash(title: String, paths: [String])
    }

    public var id: String
    public var severity: Severity
    public var title: String
    public var detail: String
    public var items: [String] = []
    public var fix: Fix?

    public init(id: String, severity: Severity, title: String, detail: String, items: [String] = [], fix: Fix? = nil) {
        self.id = id
        self.severity = severity
        self.title = title
        self.detail = detail
        self.items = items
        self.fix = fix
    }
}

/// 托管 env.sh 里能打开的开关（体检的“修复”会用到）
public enum ManagedEnvOption: String, Codable, Sendable, Hashable {
    case dedupePath, homebrewBeforeSystem, androidHome
}

public enum Doctor {
    /// 系统目录（Homebrew 应该排在它们前面）
    static let systemDirs: Set<String> = ["/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/System/Cryptexes/App/usr/bin"]

    /// 各项检查；toolchains 可以传入已经检测好的结果
    public static func run(env: LoginEnvironment, toolchains: [Toolchain]) -> [DoctorFinding] {
        var out: [DoctorFinding] = []
        out.append(shellStartup(env))
        out += path(env)
        out += homebrew(env)
        out += shadowed(env)
        out += pairs(env)
        out += java(env, toolchains: toolchains)
        out += android(env, toolchains: toolchains)
        out += developerTools()
        out += brokenLinks(env)
        out += git(env)
        return out.sorted { ($0.severity, $1.id) > ($1.severity, $0.id) }
    }

    // MARK: shell

    static func shellStartup(_ env: LoginEnvironment) -> DoctorFinding {
        if let e = env.error {
            return DoctorFinding(id: "shell", severity: .problem, title: L("读不到终端的环境"), detail: L("\(e)。下面的检测按常见目录推测，可能不准。"))
        }
        let ms = Int(env.startupTime * 1000)
        let name = Paths.name(env.shell)
        if env.startupTime > 1.5 {
            return DoctorFinding(id: "shell", severity: .problem, title: L("终端启动很慢（\(ms) ms）"),
                                 detail: L("每次打开终端都要等这么久。常见原因：~/.\(name)rc 里加载了 nvm、conda、oh-my-zsh 插件等。可以用 `\(name) -i -c exit` 配合 zprof 找出慢的那一行。"))
        }
        if env.startupTime > 0.5 {
            return DoctorFinding(id: "shell", severity: .warning, title: L("终端启动偏慢（\(ms) ms）"),
                                 detail: L("超过 0.5 秒能感觉到。常见原因：nvm、conda 的初始化脚本，或 oh-my-zsh 插件太多。"))
        }
        return DoctorFinding(id: "shell", severity: .ok, title: L("终端启动 \(ms) ms"), detail: L("\(name) 登录环境加载正常。"))
    }

    // MARK: PATH

    /// /etc/paths 和 /etc/paths.d 里配置的目录（系统或安装器加的）
    static func systemPathEntries() -> Set<String> {
        var out = Set<String>()
        let files = ["/etc/paths"] + Paths.children("/etc/paths.d").map { Paths.join("/etc/paths.d", $0) }
        for f in files {
            let text = (try? String(contentsOfFile: f, encoding: .utf8)) ?? ""
            for line in text.split(separator: "\n") {
                let p = line.trimmingCharacters(in: .whitespaces)
                if !p.isEmpty && !p.hasPrefix("#") { out.insert(p) }
            }
        }
        return out
    }

    static func path(_ env: LoginEnvironment) -> [DoctorFinding] {
        var out: [DoctorFinding] = []
        let entries = env.path
        var seen = Set<String>(), dups: [String] = []
        for e in entries where !seen.insert(e).inserted && !dups.contains(e) { dups.append(e) }
        let zsh = env.shell.hasSuffix("zsh")
        if dups.isEmpty {
            out.append(DoctorFinding(id: "path-dup", severity: .ok, title: L("PATH 没有重复的目录"), detail: L("\(entries.count) 个目录。")))
        } else {
            out.append(DoctorFinding(
                id: "path-dup", severity: .warning, title: L("PATH 里有 \(dups.count) 个目录重复"),
                detail: L10n.sentences(L("同一个目录被加了多次（通常是好几个安装脚本都往配置文件里写了同一行）。不影响使用，但 PATH 变长、排查问题更难。"),
                                       zsh ? L("可以让大肥鱼管家在托管配置里打开 zsh 的自动去重。") : ""),
                items: dups.map { d in "\(Paths.display(d))  ×\(entries.filter { $0 == d }.count)" },
                fix: zsh ? .managed(.dedupePath) : nil))
        }
        let system = systemPathEntries()
        let missing = entries.filter { !$0.isEmpty && !Paths.isDirectory($0) }
        var seenMissing = Set<String>()
        let userMissing = missing.filter { !system.contains($0) && seenMissing.insert($0).inserted }
        if !userMissing.isEmpty {
            out.append(DoctorFinding(id: "path-missing", severity: .info, title: L("PATH 里有 \(userMissing.count) 个目录不存在"),
                                     detail: L("通常是卸载了某个工具但配置文件里的那一行还在，或者目录要等装了东西才会出现。不影响使用。"),
                                     items: userMissing.map(Paths.display)))
        }
        return out
    }

    // MARK: Homebrew

    static func homebrew(_ env: LoginEnvironment) -> [DoctorFinding] {
        guard let prefix = DevPaths.brewPrefixes.first(where: { Paths.exists(Paths.join($0, "bin/brew")) }) else { return [] }
        let brewBin = Paths.join(prefix, "bin")
        let entries = env.path
        guard prefix == "/opt/homebrew" else { return [] }   // Intel 的 /usr/local/bin 本身就是系统目录之一，不存在顺序问题
        let fix = DoctorFinding.Fix.managed(.homebrewBeforeSystem)
        guard let brewIndex = entries.firstIndex(of: brewBin) else {
            return [DoctorFinding(id: "brew-order", severity: .problem, title: L("Homebrew 不在 PATH 里"),
                                  detail: L("装了 Homebrew，但终端里找不到它装的命令。可以让大肥鱼管家在托管配置里把 \(brewBin) 加到系统目录前面。"),
                                  fix: fix)]
        }
        guard let systemIndex = entries.firstIndex(where: { systemDirs.contains($0) }), brewIndex > systemIndex else {
            return [DoctorFinding(id: "brew-order", severity: .ok, title: L("Homebrew 排在系统目录前面"), detail: L("Homebrew 装的命令优先于系统自带的。"))]
        }
        // 哪些命令被系统自带的挡住了
        let brewNames = Set(Paths.children(brewBin))
        var shadowed: [String] = []
        for name in brewNames.sorted() {
            // 只算被系统目录挡住的（用户自己放在更前面的目录，例如开发环境目录，是有意为之）
            if let first = env.which(name), first != Paths.join(brewBin, name), systemDirs.contains(Paths.parent(first)) {
                shadowed.append(L("\(name)：现在用 \(Paths.display(first))"))
            }
        }
        return [DoctorFinding(
            id: "brew-order", severity: shadowed.isEmpty ? .warning : .problem, title: L("Homebrew 排在系统目录后面"),
            detail: L10n.sentences(L("\(brewBin) 在 PATH 里排在 /usr/bin 等系统目录之后（通常是通过 /etc/paths.d 加的，而不是 `brew shellenv`），"),
                                   L("所以同名命令会先用到系统自带的旧版本。可以让大肥鱼管家在托管配置里把它挪到系统目录前面（只调整顺序，不改其他目录）。")),
            items: shadowed, fix: fix)]
    }

    // MARK: 被挡住的命令

    static let watchedCommands = ["node", "npm", "npx", "pnpm", "yarn", "python3", "pip3", "uv", "java", "javac", "go", "ruby", "gem",
                                  "cargo", "rustc", "git", "docker", "kubectl", "cmake", "make", "clang", "swift", "deno", "bun", "code", "cursor"]

    static func shadowed(_ env: LoginEnvironment) -> [DoctorFinding] {
        var items: [String] = []
        for cmd in watchedCommands {
            let all = env.whichAll(cmd)
            guard all.count > 1 else { continue }
            // 指向同一个文件的不算
            let distinct = all.reduce(into: [String]()) { acc, p in
                if !acc.contains(where: { Paths.resolvedPath($0) == Paths.resolvedPath(p) }) { acc.append(p) }
            }
            guard distinct.count > 1 else { continue }
            items.append(L("\(cmd)：用 \(Paths.display(distinct[0]))，被挡住的 \(distinct.dropFirst().map(Paths.display).joined(separator: L("、")))"))
        }
        guard !items.isEmpty else {
            return [DoctorFinding(id: "shadowed", severity: .ok, title: L("常用命令没有重名冲突"), detail: L("每个常用命令在 PATH 里只有一个。"))]
        }
        return [DoctorFinding(id: "shadowed", severity: .info, title: L("\(items.count) 个命令装了不止一份"),
                              detail: L("终端会用 PATH 里排在前面的那个。如果版本不是你想要的，可以在下面切换默认版本，或卸载不用的那份。"),
                              items: items)]
    }

    // MARK: 配对的命令

    static func pairs(_ env: LoginEnvironment) -> [DoctorFinding] {
        var items: [String] = []
        for (a, b) in [("node", "npm"), ("python3", "pip3"), ("ruby", "gem")] {
            guard let pa = env.which(a), let pb = env.which(b) else { continue }
            let da = Paths.parent(Paths.resolvedPath(pa)), db = Paths.parent(Paths.resolvedPath(pb))
            // npm 在 lib/node_modules 里，比较安装前缀：bin 目录的上一级
            func prefix(_ p: String) -> String {
                if let r = p.range(of: "/lib/node_modules/") { return String(p[..<r.lowerBound]) }
                return Paths.parent(p)
            }
            if prefix(da) != prefix(db) && Paths.parent(pa) != Paths.parent(pb) {
                items.append(L("\(a) 来自 \(Paths.display(pa))，\(b) 来自 \(Paths.display(pb))"))
            }
        }
        guard !items.isEmpty else { return [] }
        let pip = items.contains { $0.hasPrefix("python3") }
        return [DoctorFinding(id: "pairs", severity: .warning, title: L("配套的命令来自不同的安装"),
                              detail: L10n.sentences(L("例如 pip3 装的包进不了当前 python3 的环境、npm 用的不是当前 node 自带的那个。"),
                                                     pip ? L("装 Python 包时用 `python3 -m pip` 或 `uv pip`，就一定装进当前的 python3。") : ""),
                              items: items)]
    }

    // MARK: Java

    static func java(_ env: LoginEnvironment, toolchains: [Toolchain]) -> [DoctorFinding] {
        guard let t = toolchains.first(where: { $0.kind == .java }), !t.installs.isEmpty else { return [] }
        var out: [DoctorFinding] = []
        if let jh = env["JAVA_HOME"] {
            if !Paths.exists(Paths.join(jh, "bin/java")) {
                out.append(DoctorFinding(id: "java-home", severity: .problem, title: L("JAVA_HOME 指向的目录里没有 JDK"),
                                         detail: L("JAVA_HOME=\(Paths.display(jh))。Gradle、Maven 等会直接报错。在下面的 Java 里重新选一个。")))
            } else if let active = env.which("java"), active != "/usr/bin/java",
                      !Paths.resolvedPath(active).hasPrefix(Paths.resolvedPath(jh)) {
                out.append(DoctorFinding(id: "java-home", severity: .warning, title: L("JAVA_HOME 和 PATH 里的 java 不是同一个"),
                                         detail: L("命令行 `java` 用 \(Paths.display(active))，构建工具按 JAVA_HOME 用 \(Paths.display(jh))，两边版本可能不一样。")))
            }
        }
        // /usr/libexec/java_home 找不到（Homebrew 的 openjdk 没有链接到 /Library/Java/JavaVirtualMachines）
        if !Shell.run("/usr/libexec/java_home", [], timeout: 5).ok {
            let brewJDKs = t.installs.filter { $0.source == .homebrew }
            var commands: [[String]] = []
            for jdk in brewJDKs {
                // .../libexec/openjdk.jdk/Contents/Home → .../libexec/openjdk.jdk
                let bundle = Paths.parent(Paths.parent(jdk.path))
                let major = jdk.version.split(separator: ".").first.map(String.init) ?? "jdk"
                commands.append(["/bin/ln", "-sfn", bundle, "/Library/Java/JavaVirtualMachines/openjdk-\(major).jdk"])
            }
            if !commands.isEmpty { commands.insert(["/bin/mkdir", "-p", "/Library/Java/JavaVirtualMachines"], at: 0) }
            out.append(DoctorFinding(
                id: "java-home-tool", severity: .warning, title: L("系统找不到已安装的 JDK"),
                detail: L10n.sentences(L("/usr/libexec/java_home 报“Unable to locate a Java Runtime”：Homebrew 的 openjdk 默认不注册到系统，"),
                                       L("所以 /usr/bin/java、Android Studio、部分 IDE 和脚本会找不到 Java。"),
                                       commands.isEmpty ? "" : L("可以把它链接到 /Library/Java/JavaVirtualMachines（需要管理员密码，Homebrew 的安装说明里也是这么做的）。")),
                items: brewJDKs.map { L("\($0.key ?? "openjdk")：\(Paths.display($0.path))") },
                fix: commands.isEmpty ? nil : .command(title: L("链接到系统"), commands: commands, admin: true)))
        }
        if out.isEmpty {
            out.append(DoctorFinding(id: "java-home", severity: .ok, title: L("Java 配置正常"), detail: L("JAVA_HOME 和系统的 java_home 都能找到 JDK。")))
        }
        return out
    }

    // MARK: Android

    static func android(_ env: LoginEnvironment, toolchains: [Toolchain]) -> [DoctorFinding] {
        guard let sdk = ToolchainScanner(env: env).androidSDKRoot else { return [] }
        if env["ANDROID_HOME"] == nil && env["ANDROID_SDK_ROOT"] == nil {
            return [DoctorFinding(id: "android-home", severity: .warning, title: L("没有设置 ANDROID_HOME"),
                                  detail: L("Android SDK 在 \(Paths.display(sdk))，但终端里没有 ANDROID_HOME，React Native、Flutter、Gradle 命令行构建会找不到它。"),
                                  fix: .managed(.androidHome))]
        }
        if env.which("adb") == nil {
            return [DoctorFinding(id: "android-home", severity: .info, title: L("终端里找不到 adb"),
                                  detail: L("可以把 \(Paths.display(Paths.join(sdk, "platform-tools"))) 加进 PATH。"))]
        }
        return [DoctorFinding(id: "android-home", severity: .ok, title: L("Android SDK 配置正常"), detail: L("ANDROID_HOME 和 adb 都能找到。"))]
    }

    // MARK: 命令行工具

    static func developerTools() -> [DoctorFinding] {
        if ToolchainScanner.developerDirectory() == nil {
            return [DoctorFinding(id: "xcode-select", severity: .problem, title: L("没有安装命令行开发者工具"),
                                  detail: L("git、clang、make 等都用不了，很多工具（Homebrew、Python 原生扩展）也装不上。"),
                                  fix: .command(title: L("安装命令行工具"), commands: [["/usr/bin/xcode-select", "--install"]], admin: false))]
        }
        return []
    }

    // MARK: 坏掉的链接

    static func brokenLinks(_ env: LoginEnvironment) -> [DoctorFinding] {
        var dirs = ["/opt/homebrew/bin", "/usr/local/bin", Paths.join(env.home, ".local/bin"), Paths.join(env.home, "bin")]
        if let dt = env.devtoolsHome { dirs.append(Paths.join(dt, "bin")) }
        var broken: [String] = []
        for dir in dirs where Paths.isDirectory(dir) {
            for name in Paths.children(dir) {
                let p = Paths.join(dir, name)
                guard Paths.isSymlink(p) else { continue }
                if !FileManager.default.fileExists(atPath: p) { broken.append(p) }   // fileExists 会跟随链接
            }
        }
        guard !broken.isEmpty else { return [] }
        // 只有用户自己能写的位置才提供“移到废纸篓”
        let removable = broken.filter { FileManager.default.isWritableFile(atPath: Paths.parent($0)) }
        return [DoctorFinding(id: "broken-links", severity: .warning, title: L("\(broken.count) 个命令链接已经失效"),
                              detail: L("链接指向的程序已经被删除了（通常是卸载时没清理干净）。在终端里运行它们会报 “no such file”。"),
                              items: broken.map(Paths.display),
                              fix: removable.isEmpty ? nil : .trash(title: L("移到废纸篓"), paths: removable))]
    }

    // MARK: git

    static func git(_ env: LoginEnvironment) -> [DoctorFinding] {
        guard let git = env.which("git"), git != "/usr/bin/git" || ToolchainScanner.developerDirectory() != nil else { return [] }
        let name = Shell.run(git, ["config", "--global", "user.name"], timeout: 5, environment: env.processEnvironment).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let email = Shell.run(git, ["config", "--global", "user.email"], timeout: 5, environment: env.processEnvironment).stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || email.isEmpty {
            return [DoctorFinding(id: "git-identity", severity: .info, title: L("git 没有设置全局的用户名和邮箱"),
                                  detail: L("提交时会用电脑名拼出来的身份。运行 `git config --global user.name \"你的名字\"` 和 `git config --global user.email 邮箱` 设置。"))]
        }
        return [DoctorFinding(id: "git-identity", severity: .ok, title: L("git 身份：\(name)"), detail: email)]
    }
}
