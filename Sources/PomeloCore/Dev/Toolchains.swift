import Foundation

// 开发工具链检测：每种语言当前用的是哪个（和终端里一致）、装了哪些版本、从哪来、占多大、能不能由大肥鱼管家管理。
// 只读：检测时只运行 `--version` 之类的命令。

public enum ToolKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case node, python, rust, go, java, dotnet, ruby, deno, bun, swift, android

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .node: return "Node.js"
        case .python: return "Python"
        case .rust: return "Rust"
        case .go: return "Go"
        case .java: return "Java"
        case .dotnet: return ".NET"
        case .ruby: return "Ruby"
        case .deno: return "Deno"
        case .bun: return "Bun"
        case .swift: return "Swift / Xcode"
        case .android: return "Android SDK"
        }
    }

    public var symbol: String {
        switch self {
        case .node: return "hexagon"
        case .python: return "chevron.left.forwardslash.chevron.right"
        case .rust: return "gearshape.2"
        case .go: return "hare"
        case .java: return "cup.and.saucer"
        case .dotnet: return "number"
        case .ruby: return "diamond"
        case .deno: return "tortoise"
        case .bun: return "takeoutbag.and.cup.and.straw"
        case .swift: return "swift"
        case .android: return "iphone.gen3"
        }
    }

    /// 终端里用来判断“当前版本”的命令
    public var command: String {
        switch self {
        case .node: return "node"
        case .python: return "python3"
        case .rust: return "rustc"
        case .go: return "go"
        case .java: return "java"
        case .dotnet: return "dotnet"
        case .ruby: return "ruby"
        case .deno: return "deno"
        case .bun: return "bun"
        case .swift: return "swift"
        case .android: return "adb"
        }
    }
}

public enum ToolSource: String, Codable, Sendable {
    /// 大肥鱼管家自己装的
    case dafeiyu
    case devEnvironment, uv, rustup, homebrew, system, xcode, installer
    case nvm, fnm, volta, mise, asdf, pyenv, rbenv, sdkman, jetbrains, androidSDK, other

    /// 改名前写作 "pomelo"；不认识的来源算 other（不让整个结果解码失败）
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = raw == "pomelo" ? .dafeiyu : (ToolSource(rawValue: raw) ?? .other)
    }

    public var title: String {
        switch self {
        case .dafeiyu: return L("大肥鱼管家")
        case .devEnvironment: return L("开发环境目录")
        case .uv: return "uv"
        case .rustup: return "rustup"
        case .homebrew: return "Homebrew"
        case .system: return L("系统")
        case .xcode: return "Xcode"
        case .installer: return L("安装包")
        case .nvm: return "nvm"
        case .fnm: return "fnm"
        case .volta: return "Volta"
        case .mise: return "mise"
        case .asdf: return "asdf"
        case .pyenv: return "pyenv"
        case .rbenv: return "rbenv"
        case .sdkman: return "SDKMAN"
        case .jetbrains: return "JetBrains"
        case .androidSDK: return "Android SDK"
        case .other: return L("其他")
        }
    }
}

public struct ToolInstall: Codable, Hashable, Sendable, Identifiable {
    public var id: String { path }
    public var version: String
    /// 安装目录
    public var path: String
    /// 主命令
    public var executable: String?
    public var source: ToolSource
    /// 终端里实际用到的那个
    public var isActive = false
    /// 管理器里的默认版本（rustup default）
    public var isDefault = false
    public var size: Int64?
    /// 能卸载（uv、rustup、大肥鱼管家自己装的、Homebrew、Android SDK 组件）
    public var removable = false
    public var note: String?
    /// 管理器里的标识：uv 的 key、rustup 工具链名、Homebrew 包名、大肥鱼管家的目录名
    public var key: String?

    public init(version: String, path: String, executable: String? = nil, source: ToolSource, removable: Bool = false,
                note: String? = nil, key: String? = nil) {
        self.version = version
        self.path = path
        self.executable = executable
        self.source = source
        self.removable = removable
        self.note = note
        self.key = key
    }
}

public struct Toolchain: Codable, Sendable, Identifiable {
    public struct Detail: Codable, Hashable, Sendable {
        public var title: String
        public var value: String
        public init(_ title: String, _ value: String) {
            self.title = title
            self.value = value
        }
    }

    public var kind: ToolKind
    public var id: String { kind.rawValue }
    /// 终端里 `which <命令>` 的结果
    public var activePath: String?
    public var activeVersion: String?
    public var installs: [ToolInstall] = []
    public var details: [Detail] = []
    /// 版本由谁管理（说明文字）
    public var manager: String?

    public init(kind: ToolKind) { self.kind = kind }

    public var isInstalled: Bool { activePath != nil || !installs.isEmpty }
    public var totalSize: Int64 { installs.reduce(0) { $0 + ($1.size ?? 0) } }
}

/// 大肥鱼管家管理的开发环境目录（和用户自建的 DEVTOOLS_HOME 约定一致）
public enum DevPaths {
    public static var defaultRoot: String { Paths.lib("Developer/dev-environment") }
    public static func root(_ env: LoginEnvironment) -> String { env.devtoolsHome ?? defaultRoot }
    public static func nodeRoot(_ env: LoginEnvironment) -> String { Paths.join(root(env), "node") }
    public static func goRoot(_ env: LoginEnvironment) -> String { Paths.join(root(env), "go") }
    public static func envFile(_ env: LoginEnvironment) -> String { Paths.join(root(env), "env.sh") }
    public static var brewPrefixes: [String] { ["/opt/homebrew", "/usr/local"] }
}

public struct ToolchainScanner: Sendable {
    public let env: LoginEnvironment
    let home: String
    let hasDeveloperTools: Bool

    public init(env: LoginEnvironment) {
        self.env = env
        home = env.home
        hasDeveloperTools = Self.developerDirectory() != nil
    }

    /// xcode-select 选中的开发者目录（没有装命令行工具时为 nil；这时 /usr/bin/git 等会弹安装框，不能运行）
    public static func developerDirectory() -> String? {
        let r = Shell.run("/usr/bin/xcode-select", ["-p"], timeout: 5)
        let p = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.ok && Paths.isDirectory(p) ? p : nil
    }

    /// 检测所有语言（并行，每个命令有超时）；sizes 为 true 时再统计每个版本的占用
    public func scan(kinds: [ToolKind] = ToolKind.allCases, sizes: Bool = true) -> [Toolchain] {
        let results = Locked([ToolKind: Toolchain]())
        DispatchQueue.concurrentPerform(iterations: kinds.count) { i in
            let kind = kinds[i]
            let t = detect(kind)
            results.withLock { $0[kind] = t }
        }
        var list = kinds.compactMap { results.withLock { $0 }[$0] }
        if sizes {
            let requests = list.flatMap { $0.installs.filter { $0.size == nil }.map { SizeRequest(path: $0.path) } }
            let measured = ParallelSizer.sizes(requests)
            var bySize: [String: Int64] = [:]
            for (r, s) in zip(requests, measured) { bySize[r.path] = s.bytes }
            for i in list.indices {
                for j in list[i].installs.indices where list[i].installs[j].size == nil {
                    list[i].installs[j].size = bySize[list[i].installs[j].path]
                }
            }
        }
        return list
    }

    public func detect(_ kind: ToolKind) -> Toolchain {
        var t: Toolchain
        switch kind {
        case .node: t = node()
        case .python: t = python()
        case .rust: t = rust()
        case .go: t = go()
        case .java: t = java()
        case .dotnet: t = dotnet()
        case .ruby: t = ruby()
        case .deno, .bun: t = simple(kind)
        case .swift: t = swift()
        case .android: t = android()
        }
        // 标出终端里实际用到的那个
        if let active = t.activePath.map(Paths.resolvedPath) {
            for i in t.installs.indices {
                let root = Paths.resolvedPath(t.installs[i].path)
                let exe = t.installs[i].executable.map(Paths.resolvedPath)
                if exe == active || active.hasPrefix(root + "/") { t.installs[i].isActive = true }
            }
        }
        // 当前用的排最前，其余按版本从新到旧
        t.installs.sort { a, b in
            if a.isActive != b.isActive { return a.isActive }
            if a.version != b.version { return compareVersions(a.version, b.version) }
            return a.path < b.path
        }
        return t
    }

    // MARK: - 通用

    /// 系统里一碰就弹“安装命令行开发者工具”的占位命令
    static let developerShims: Set<String> = ["git", "python3", "pip3", "swift", "swiftc", "clang", "cc", "gcc", "make",
                                              "xcodebuild", "xcrun", "ld", "lldb", "svn", "java", "javac"]

    func canRun(_ exe: String) -> Bool {
        let name = Paths.name(exe)
        if exe.hasPrefix("/usr/bin/") && Self.developerShims.contains(name) {
            // /usr/bin/java 没有 JDK 时会弹窗；其他占位命令没有命令行工具时会弹窗
            if name == "java" || name == "javac" { return Self.javaHomeExists() }
            return hasDeveloperTools
        }
        return true
    }

    static func javaHomeExists() -> Bool {
        Shell.run("/usr/libexec/java_home", [], timeout: 5).ok
    }

    /// 运行 `<命令> --version` 之类，取出版本号
    func version(_ exe: String?, _ args: [String] = ["--version"], timeout: TimeInterval = 6) -> String? {
        guard let exe, canRun(exe) else { return nil }
        let r = Shell.run(exe, args, timeout: timeout, environment: env.processEnvironment)
        return Self.extractVersion(r.stdout + "\n" + r.stderr)
    }

    /// 从输出里取第一个版本号（1.2 / 1.2.3 / 1.2.3-beta）
    static func extractVersion(_ text: String) -> String? {
        guard let r = text.range(of: #"\d+(\.\d+)+([-+][0-9A-Za-z.]+)?"#, options: .regularExpression) else { return nil }
        return String(text[r])
    }

    func children(_ dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    func source(for path: String) -> ToolSource {
        let p = path
        if let dt = env.devtoolsHome, p.hasPrefix(dt + "/") {
            if p.hasPrefix(dt + "/node/") || p.hasPrefix(dt + "/go/") { return .dafeiyu }
            if p.hasPrefix(dt + "/python") { return .uv }
            if p.hasPrefix(dt + "/rust") { return .rustup }
            return .devEnvironment
        }
        if p.hasPrefix(Paths.join(DevPaths.defaultRoot, "node") + "/") || p.hasPrefix(Paths.join(DevPaths.defaultRoot, "go") + "/") {
            return .dafeiyu
        }
        let rules: [(String, ToolSource)] = [
            ("/opt/homebrew/", .homebrew), ("/usr/local/Cellar/", .homebrew), ("/usr/local/opt/", .homebrew),
            (home + "/.nvm/", .nvm), (home + "/.local/share/fnm/", .fnm), (home + "/Library/Application Support/fnm/", .fnm),
            (home + "/.volta/", .volta), (home + "/.local/share/mise/", .mise), (home + "/.asdf/", .asdf),
            (home + "/.pyenv/", .pyenv), (home + "/.rbenv/", .rbenv), (home + "/.sdkman/", .sdkman),
            (home + "/.rustup/", .rustup), (home + "/.cargo/", .rustup), (home + "/.local/share/uv/", .uv),
            (home + "/Library/Java/JavaVirtualMachines/", .jetbrains), ("/Applications/Android Studio", .androidSDK),
            ("/Applications/Xcode", .xcode), ("/usr/bin/", .system), ("/bin/", .system), ("/System/", .system),
            ("/Library/Developer/CommandLineTools/", .system), ("/Library/Frameworks/Python.framework/", .installer),
            ("/Library/Java/JavaVirtualMachines/", .installer), ("/usr/local/", .installer),
        ]
        for (prefix, s) in rules where p.hasPrefix(prefix) { return s }
        return .other
    }

    var brewCellars: [String] { DevPaths.brewPrefixes.map { Paths.join($0, "Cellar") }.filter(Paths.isDirectory) }

    /// Homebrew 里某些包的所有已装版本：(包名, 版本, 目录)
    func brewVersions(_ match: (String) -> Bool) -> [(String, String, String)] {
        var out: [(String, String, String)] = []
        for cellar in brewCellars {
            for formula in children(cellar) where match(formula) {
                for v in children(Paths.join(cellar, formula)) { out.append((formula, v, Paths.join(cellar, formula, v))) }
            }
        }
        return out
    }

    // MARK: - Node.js

    func node() -> Toolchain {
        var t = Toolchain(kind: .node)
        t.activePath = env.which("node")
        t.activeVersion = version(t.activePath)
        t.manager = L("大肥鱼管家安装官方发行包到开发环境目录，默认版本写进托管的 env.sh")
        let ownRoot = DevPaths.nodeRoot(env)
        for name in children(ownRoot) where name.hasPrefix("v") {
            let exe = Paths.join(ownRoot, name, "bin/node")
            guard Paths.exists(exe) else { continue }
            t.installs.append(ToolInstall(version: String(name.dropFirst()), path: Paths.join(ownRoot, name), executable: exe,
                                          source: .dafeiyu, removable: true, key: name))
        }
        for (formula, v, dir) in brewVersions({ $0 == "node" || $0.hasPrefix("node@") }) {
            t.installs.append(ToolInstall(version: v, path: dir, executable: Paths.join(dir, "bin/node"), source: .homebrew,
                                          removable: true, key: formula))
        }
        // 官方 .pkg 安装包：/usr/local/bin/node 是真文件（不是指向 Homebrew 的链接）
        let pkgNode = "/usr/local/bin/node"
        if Paths.exists(pkgNode), !Paths.resolvedPath(pkgNode).contains("/Cellar/") {
            let v = Paths.resolvedPath(t.activePath ?? "") == Paths.resolvedPath(pkgNode) ? t.activeVersion : version(pkgNode)
            t.installs.append(ToolInstall(version: v ?? "?", path: "/usr/local/lib/node_modules", executable: pkgNode,
                                          source: .installer, note: L("官方 .pkg 安装包（/usr/local）")))
        }
        let managers: [(String, ToolSource, (String) -> String)] = [
            (Paths.join(home, ".nvm/versions/node"), .nvm, { Paths.join($0, "bin/node") }),
            (Paths.join(home, ".local/share/fnm/node-versions"), .fnm, { Paths.join($0, "installation/bin/node") }),
            (Paths.join(home, "Library/Application Support/fnm/node-versions"), .fnm, { Paths.join($0, "installation/bin/node") }),
            (Paths.join(home, ".volta/tools/image/node"), .volta, { Paths.join($0, "bin/node") }),
            (Paths.join(home, ".local/share/mise/installs/node"), .mise, { Paths.join($0, "bin/node") }),
            (Paths.join(home, ".asdf/installs/nodejs"), .asdf, { Paths.join($0, "bin/node") }),
        ]
        for (dir, src, exeOf) in managers {
            for v in children(dir) {
                let root = Paths.join(dir, v)
                guard Paths.exists(exeOf(root)) else { continue }
                t.installs.append(ToolInstall(version: v.hasPrefix("v") ? String(v.dropFirst()) : v, path: root, executable: exeOf(root), source: src))
            }
        }
        if let npm = env.which("npm"), let v = version(npm) { t.details.append(.init("npm", v)) }
        if let corepack = env.which("pnpm"), let v = version(corepack) { t.details.append(.init("pnpm", v)) }
        if let yarn = env.which("yarn"), let v = version(yarn) { t.details.append(.init("yarn", v)) }
        return t
    }

    // MARK: - Python

    struct UVPython: Decodable {
        let key: String
        let version: String
        let path: String?
        let variant: String?
        let implementation: String?
    }

    func python() -> Toolchain {
        var t = Toolchain(kind: .python)
        t.activePath = env.which("python3")
        t.activeVersion = version(t.activePath)
        t.manager = L("uv 管理（安装目录：\(Paths.display(env["UV_PYTHON_INSTALL_DIR"] ?? Paths.join(home, ".local/share/uv/python")))）")
        var seen = Set<String>()
        let uvDir = env["UV_PYTHON_INSTALL_DIR"] ?? Paths.join(home, ".local/share/uv/python")
        if env.which("uv") != nil {
            let r = env.run("uv", ["python", "list", "--only-installed", "--output-format", "json"], timeout: 15)
            let list = (try? JSONDecoder().decode([UVPython].self, from: Data(r.stdout.utf8))) ?? []
            let uvReal = Paths.resolvedPath(uvDir)
            for p in list {
                guard let exe = p.path else { continue }
                let real = Paths.resolvedPath(exe)
                // /usr/bin/python3 是命令行工具的转发命令，下面单独处理
                if real.hasPrefix("/usr/bin/") { continue }
                guard seen.insert(real).inserted else { continue }
                let managed = real.hasPrefix(uvReal + "/")
                // uv 管理的：安装目录是 uv 目录下的第一级；其他的：解释器的上两级
                var root = Paths.parent(Paths.parent(real))
                if managed, let first = real.dropFirst(uvReal.count + 1).split(separator: "/").first {
                    root = Paths.join(uvReal, String(first))
                }
                var install = ToolInstall(version: p.version, path: root, executable: real, source: managed ? .uv : source(for: real),
                                          removable: managed, key: p.key)
                if p.variant == "freethreaded" { install.note = L("自由线程版") }
                if p.implementation != nil && p.implementation != "cpython" { install.note = p.implementation }
                t.installs.append(install)
            }
            if let v = version(env.which("uv")) { t.details.append(.init("uv", v)) }
        } else {
            for dir in ["/Library/Frameworks/Python.framework/Versions"] {
                for v in children(dir) where v != "Current" {
                    let exe = Paths.join(dir, v, "bin/python3")
                    if Paths.exists(exe), seen.insert(Paths.resolvedPath(exe)).inserted {
                        t.installs.append(ToolInstall(version: version(exe) ?? v, path: Paths.join(dir, v), executable: exe, source: .installer))
                    }
                }
            }
            for (formula, v, dir) in brewVersions({ $0.hasPrefix("python@") }) {
                t.installs.append(ToolInstall(version: v, path: dir, executable: nil, source: .homebrew, removable: true, key: formula))
            }
            for v in children(Paths.join(home, ".pyenv/versions")) {
                t.installs.append(ToolInstall(version: v, path: Paths.join(home, ".pyenv/versions", v), source: .pyenv))
            }
        }
        // 系统自带的（命令行工具 / Xcode 里的 python3）
        if hasDeveloperTools, Paths.exists("/usr/bin/python3"), let framework = developerPythonFramework() {
            t.installs.append(ToolInstall(version: version("/usr/bin/python3") ?? "?", path: framework,
                                          executable: "/usr/bin/python3", source: .system, note: L("命令行工具自带")))
        }
        return t
    }

    /// /usr/bin/python3 实际用的 Python3.framework 版本目录（命令行工具 / Xcode 里的）
    func developerPythonFramework() -> String? {
        guard let dev = Self.developerDirectory() else { return nil }
        let current = Paths.join(dev, "Library/Frameworks/Python3.framework/Versions/Current")
        return Paths.exists(current) ? Paths.resolvedPath(current) : nil
    }

    // MARK: - Rust

    func rust() -> Toolchain {
        var t = Toolchain(kind: .rust)
        t.activePath = env.which("rustc")
        t.activeVersion = version(t.activePath)
        t.manager = "rustup"
        let rustupHome = env["RUSTUP_HOME"] ?? Paths.join(home, ".rustup")
        if env.which("rustup") != nil {
            let r = env.run("rustup", ["toolchain", "list"], timeout: 10)
            for line in r.stdout.split(separator: "\n") {
                let parts = line.split(separator: " ", maxSplits: 1)
                guard let name = parts.first.map(String.init), !name.isEmpty else { continue }
                let flags = parts.count > 1 ? String(parts[1]) : ""
                let dir = Paths.join(rustupHome, "toolchains", name)
                var install = ToolInstall(version: version(Paths.join(dir, "bin/rustc")) ?? name, path: dir,
                                          executable: Paths.join(dir, "bin/rustc"), source: .rustup, removable: true, key: name)
                install.isDefault = flags.contains("default")
                install.isActive = flags.contains("active")
                install.note = name.hasPrefix("stable") ? "stable" : name.hasPrefix("beta") ? "beta" : name.hasPrefix("nightly") ? "nightly" : nil
                t.installs.append(install)
            }
            if let v = version(env.which("rustup")) { t.details.append(.init("rustup", v)) }
        }
        for (formula, v, dir) in brewVersions({ $0 == "rust" }) {
            t.installs.append(ToolInstall(version: v, path: dir, executable: Paths.join(dir, "bin/rustc"), source: .homebrew,
                                          removable: true, key: formula))
        }
        if let cargo = env.which("cargo"), let v = version(cargo) { t.details.append(.init("cargo", v)) }
        t.details.append(.init("RUSTUP_HOME", Paths.display(rustupHome)))
        if let c = env["CARGO_HOME"] { t.details.append(.init("CARGO_HOME", Paths.display(c))) }
        return t
    }

    // MARK: - Go

    func go() -> Toolchain {
        var t = Toolchain(kind: .go)
        t.activePath = env.which("go")
        t.activeVersion = version(t.activePath, ["version"])
        t.manager = L("大肥鱼管家安装官方发行包到开发环境目录，默认版本写进托管的 env.sh")
        func goVersion(_ root: String) -> String? {
            let text = (try? String(contentsOfFile: Paths.join(root, "VERSION"), encoding: .utf8)) ?? ""
            let first = text.split(separator: "\n").first.map(String.init) ?? ""
            return first.hasPrefix("go") ? String(first.dropFirst(2)) : nil
        }
        let ownRoot = DevPaths.goRoot(env)
        for v in children(ownRoot) where Paths.exists(Paths.join(ownRoot, v, "bin/go")) {
            t.installs.append(ToolInstall(version: goVersion(Paths.join(ownRoot, v)) ?? v, path: Paths.join(ownRoot, v),
                                          executable: Paths.join(ownRoot, v, "bin/go"), source: .dafeiyu, removable: true, key: v))
        }
        for (formula, v, dir) in brewVersions({ $0 == "go" || $0.hasPrefix("go@") }) {
            let root = Paths.join(dir, "libexec")
            t.installs.append(ToolInstall(version: goVersion(root) ?? v, path: dir, executable: Paths.join(root, "bin/go"),
                                          source: .homebrew, removable: true, key: formula))
        }
        if Paths.exists("/usr/local/go/bin/go") {
            t.installs.append(ToolInstall(version: goVersion("/usr/local/go") ?? "?", path: "/usr/local/go",
                                          executable: "/usr/local/go/bin/go", source: .installer, note: L("官方 .pkg 安装包")))
        }
        for v in children(Paths.join(home, "sdk")) where v.hasPrefix("go") {
            let root = Paths.join(home, "sdk", v)
            t.installs.append(ToolInstall(version: goVersion(root) ?? String(v.dropFirst(2)), path: root,
                                          executable: Paths.join(root, "bin/go"), source: .other, note: "golang.org/dl"))
        }
        if t.activePath != nil {
            let r = env.run("go", ["env", "GOPATH", "GOBIN", "GOMODCACHE"], timeout: 8)
            let lines = r.stdout.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if lines.count >= 3 {
                if !lines[0].isEmpty { t.details.append(.init("GOPATH", Paths.display(lines[0]))) }
                if !lines[1].isEmpty { t.details.append(.init("GOBIN", Paths.display(lines[1]))) }
                if !lines[2].isEmpty { t.details.append(.init(L("模块缓存"), Paths.display(lines[2]))) }
            }
        }
        return t
    }

    // MARK: - Java

    func java() -> Toolchain {
        var t = Toolchain(kind: .java)
        t.activePath = env.which("java")
        if let a = t.activePath, canRun(a) {
            let r = Shell.run(a, ["-version"], timeout: 6, environment: env.processEnvironment)
            t.activeVersion = Self.extractVersion(r.stderr + r.stdout)
        }
        t.manager = L("选择 JAVA_HOME（写进托管的 env.sh）")
        var homes: [(String, ToolSource, String?)] = []
        for base in ["/Library/Java/JavaVirtualMachines", Paths.join(home, "Library/Java/JavaVirtualMachines")] {
            for jdk in children(base) { homes.append((Paths.join(base, jdk, "Contents/Home"), source(for: Paths.join(base, jdk)), nil)) }
        }
        for prefix in DevPaths.brewPrefixes {
            for name in children(Paths.join(prefix, "opt")) where name.hasPrefix("openjdk") {
                homes.append((Paths.join(prefix, "opt", name, "libexec/openjdk.jdk/Contents/Home"), .homebrew, name))
            }
        }
        for v in children(Paths.join(home, ".sdkman/candidates/java")) where v != "current" {
            homes.append((Paths.join(home, ".sdkman/candidates/java", v), .sdkman, nil))
        }
        homes.append(("/Applications/Android Studio.app/Contents/jbr/Contents/Home", .androidSDK, nil))
        var seen = Set<String>()
        for (h, src, formula) in homes where Paths.exists(Paths.join(h, "bin/java")) {
            let real = Paths.resolvedPath(h)
            guard seen.insert(real).inserted else { continue }
            let release = Self.readRelease(Paths.join(h, "release"))
            var install = ToolInstall(version: release["JAVA_VERSION"] ?? "?", path: h, executable: Paths.join(h, "bin/java"),
                                      source: src, removable: src == .homebrew, key: formula)
            install.note = release["IMPLEMENTOR"]
            if src == .androidSDK { install.note = L("Android Studio 自带") }
            t.installs.append(install)
        }
        if let jh = env["JAVA_HOME"] { t.details.append(.init("JAVA_HOME", Paths.display(jh))) }
        let jhTool = Shell.run("/usr/libexec/java_home", [], timeout: 5)
        t.details.append(.init("java_home", jhTool.ok ? Paths.display(jhTool.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) : L("找不到 JDK")))
        // /usr/bin/java 是系统的转发命令，实际用的是 JAVA_HOME / java_home 选中的那个
        if t.activePath == "/usr/bin/java", let jh = env["JAVA_HOME"] { t.activePath = Paths.join(jh, "bin/java") }
        return t
    }

    static func readRelease(_ path: String) -> [String: String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            out[String(line[..<eq])] = line[line.index(after: eq)...].trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        }
        return out
    }

    // MARK: - .NET

    func dotnet() -> Toolchain {
        var t = Toolchain(kind: .dotnet)
        t.activePath = env.which("dotnet")
        guard let exe = t.activePath else { return t }
        let sdks = Shell.run(exe, ["--list-sdks"], timeout: 10, environment: env.processEnvironment)
        for line in sdks.stdout.split(separator: "\n") {
            // 10.0.403 [/path/sdk]
            guard let open = line.firstIndex(of: "["), let close = line.lastIndex(of: "]") else { continue }
            let v = line[..<open].trimmingCharacters(in: .whitespaces)
            let dir = Paths.join(String(line[line.index(after: open)..<close]), v)
            t.installs.append(ToolInstall(version: v, path: dir, source: source(for: dir), note: "SDK"))
        }
        t.installs.sort { compareVersions($0.version, $1.version) }
        if !t.installs.isEmpty { t.installs[0].isActive = true }   // 没有 global.json 时用最新的 SDK
        t.activeVersion = t.installs.first?.version ?? version(exe)
        let runtimes = Shell.run(exe, ["--list-runtimes"], timeout: 10, environment: env.processEnvironment)
        let count = runtimes.stdout.split(separator: "\n").count
        if count > 0 { t.details.append(.init(L("运行时"), L("\(count) 个"))) }
        if let root = env["DOTNET_ROOT"] { t.details.append(.init("DOTNET_ROOT", Paths.display(root))) }
        return t
    }

    // MARK: - Ruby

    func ruby() -> Toolchain {
        var t = Toolchain(kind: .ruby)
        t.activePath = env.which("ruby")
        t.activeVersion = version(t.activePath)
        for (formula, v, dir) in brewVersions({ $0 == "ruby" || $0.hasPrefix("ruby@") }) {
            t.installs.append(ToolInstall(version: v, path: dir, executable: Paths.join(dir, "bin/ruby"), source: .homebrew,
                                          removable: true, key: formula))
        }
        for v in children(Paths.join(home, ".rbenv/versions")) {
            t.installs.append(ToolInstall(version: v, path: Paths.join(home, ".rbenv/versions", v), source: .rbenv))
        }
        if Paths.exists("/usr/bin/ruby") {
            t.installs.append(ToolInstall(version: version("/usr/bin/ruby") ?? "?", path: "/System/Library/Frameworks/Ruby.framework",
                                          executable: "/usr/bin/ruby", source: .system, note: L("系统自带（已过时）")))
        }
        return t
    }

    // MARK: - Deno / Bun

    func simple(_ kind: ToolKind) -> Toolchain {
        var t = Toolchain(kind: kind)
        t.activePath = env.which(kind.command) ?? (kind == .bun && Paths.exists(Paths.join(home, ".bun/bin/bun")) ? Paths.join(home, ".bun/bin/bun") : nil)
        t.activeVersion = version(t.activePath)
        if let a = t.activePath {
            let real = Paths.resolvedPath(a)
            t.installs.append(ToolInstall(version: t.activeVersion ?? "?", path: Paths.parent(real), executable: a, source: source(for: real)))
        }
        return t
    }

    // MARK: - Swift / Xcode

    func swift() -> Toolchain {
        var t = Toolchain(kind: .swift)
        let dev = Self.developerDirectory()
        if dev != nil {
            t.activePath = env.which("swift")
            t.activeVersion = version(t.activePath, ["--version"], timeout: 10)
        }
        for app in children("/Applications") where app.hasPrefix("Xcode") && app.hasSuffix(".app") {
            let path = Paths.join("/Applications", app)
            let info = NSDictionary(contentsOfFile: Paths.join(path, "Contents/Info.plist"))
            let v = info?["CFBundleShortVersionString"] as? String ?? "?"
            t.installs.append(ToolInstall(version: v, path: path, executable: Paths.join(path, "Contents/Developer/usr/bin/xcodebuild"),
                                          source: .xcode, note: app == "Xcode.app" ? nil : app.replacingOccurrences(of: ".app", with: "")))
        }
        let clt = "/Library/Developer/CommandLineTools"
        if Paths.isDirectory(clt) {
            t.installs.append(ToolInstall(version: L("命令行工具"), path: clt, executable: Paths.join(clt, "usr/bin/swift"), source: .system))
        }
        if let dev { t.details.append(.init("xcode-select", Paths.display(dev))) } else {
            t.details.append(.init("xcode-select", L("没有安装命令行工具")))
        }
        // 标出 xcode-select 选中的
        if let dev {
            for i in t.installs.indices where dev.hasPrefix(t.installs[i].path) { t.installs[i].isDefault = true }
        }
        return t
    }

    // MARK: - Android SDK

    public var androidSDKRoot: String? {
        for p in [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"], Paths.join(home, "Library/Android/sdk")].compactMap({ $0 })
        where Paths.isDirectory(p) { return p }
        return nil
    }

    func android() -> Toolchain {
        var t = Toolchain(kind: .android)
        t.activePath = env.which("adb")
        t.activeVersion = version(t.activePath, ["version"])
        guard let root = androidSDKRoot else { return t }
        t.manager = L("Android SDK 组件（可删除不用的旧版本）")
        t.details.append(.init("SDK", Paths.display(root)))
        let groups: [(String, String)] = [("platforms", L("平台")), ("build-tools", L("构建工具")), ("ndk", "NDK"), ("cmdline-tools", L("命令行工具"))]
        for (dir, title) in groups {
            for v in children(Paths.join(root, dir)) {
                t.installs.append(ToolInstall(version: v, path: Paths.join(root, dir, v), source: .androidSDK, removable: true,
                                              note: title, key: "\(dir)/\(v)"))
            }
        }
        // 系统镜像：system-images/android-35/google_apis/arm64-v8a
        let images = Paths.join(root, "system-images")
        for api in children(images) {
            for tag in children(Paths.join(images, api)) {
                for abi in children(Paths.join(images, api, tag)) {
                    t.installs.append(ToolInstall(version: "\(api) · \(tag) · \(abi)", path: Paths.join(images, api, tag, abi),
                                                  source: .androidSDK, removable: true, note: L("系统镜像"), key: "system-images/\(api)/\(tag)/\(abi)"))
                }
            }
        }
        let avd = Paths.join(home, ".android/avd")
        let avds = children(avd).filter { $0.hasSuffix(".avd") }
        if !avds.isEmpty { t.details.append(.init(L("模拟器"), L("\(avds.count) 个（\(Paths.display(avd))）"))) }
        return t
    }
}

extension Paths {
    /// 解析符号链接后的真实路径（解析不了就原样返回）
    public static func resolvedPath(_ p: String) -> String { realpath(p) ?? p }
}

/// 版本号比较：a > b 时返回 true（按数字逐段比较，1.10 > 1.9）
public func compareVersions(_ a: String, _ b: String) -> Bool {
    func parts(_ s: String) -> [Int] {
        s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
    }
    let x = parts(a), y = parts(b)
    for i in 0..<max(x.count, y.count) {
        let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
        if p != q { return p > q }
    }
    return false
}
