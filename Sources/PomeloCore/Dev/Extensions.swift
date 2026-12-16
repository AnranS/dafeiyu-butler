import Foundation

// 扩展与包：编辑器扩展（VS Code 系）、Homebrew、各语言的全局包。只读检测；卸载 / 升级只返回要执行的命令，由界面确认后再跑。

// MARK: - 编辑器扩展

public struct EditorInfo: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var name: String
    public var extensionsDir: String
    /// 命令行工具（安装 / 卸载扩展用）
    public var cli: String?
}

public struct EditorExtension: Codable, Sendable, Identifiable, Hashable {
    public var id: String { "\(editor)|\(identifier)" }
    /// publisher.name（小写）
    public var identifier: String
    public var editor: String
    public var version: String
    public var displayName: String
    public var publisher: String
    public var path: String
    public var size: Int64?
    public var installedAt: Date?
}

/// 旧版本留下的目录（升级扩展后编辑器没删掉的）
public struct ExtensionLeftover: Codable, Sendable, Identifiable, Hashable {
    public var id: String { path }
    public var editor: String
    public var name: String
    public var path: String
    public var size: Int64?
}

public struct EditorExtensionsScan: Codable, Sendable {
    public var editors: [EditorInfo] = []
    public var extensions: [EditorExtension] = []
    public var leftovers: [ExtensionLeftover] = []

    public init() {}

    /// 按扩展汇总：每个扩展装在哪些编辑器里
    public var byIdentifier: [String: [EditorExtension]] { Dictionary(grouping: extensions, by: \.identifier) }
}

public enum EditorExtensions {
    /// (id, 名称, 扩展目录（相对主目录）, 命令行工具名)
    static let known: [(String, String, String, String)] = [
        ("vscode", "VS Code", ".vscode/extensions", "code"),
        ("insiders", "VS Code Insiders", ".vscode-insiders/extensions", "code-insiders"),
        ("cursor", "Cursor", ".cursor/extensions", "cursor"),
        ("windsurf", "Windsurf", ".windsurf/extensions", "windsurf"),
        ("vscodium", "VSCodium", ".vscode-oss/extensions", "codium"),
        ("antigravity", "Antigravity", ".antigravity/extensions", "antigravity"),
        ("trae", "Trae", ".trae/extensions", "trae"),
        ("kiro", "Kiro", ".kiro/extensions", "kiro"),
    ]

    /// 各编辑器的用户数据目录（~/Library/Application Support 下的名字）：
    /// 默认配置档以外的配置档（profile）装了哪些扩展，记在这里面的 User/profiles/<id>/extensions.json
    static let userDataNames: [String: String] = [
        "vscode": "Code", "insiders": "Code - Insiders", "cursor": "Cursor", "windsurf": "Windsurf",
        "vscodium": "VSCodium", "antigravity": "Antigravity", "trae": "Trae", "kiro": "Kiro",
    ]

    public static func scan(env: LoginEnvironment, sizes: Bool = true) -> EditorExtensionsScan {
        var result = EditorExtensionsScan()
        for (id, name, rel, cli) in known {
            let dir = Paths.join(env.home, rel)
            guard Paths.isDirectory(dir) else { continue }
            result.editors.append(EditorInfo(id: id, name: name, extensionsDir: dir, cli: env.which(cli)))
            let userData = userDataNames[id].map { Paths.join(env.home, "Library/Application Support", $0) }
            let (exts, leftovers) = read(editor: id, dir: dir, userData: userData)
            result.extensions += exts
            result.leftovers += leftovers
        }
        if sizes {
            let paths = result.extensions.map(\.path) + result.leftovers.map(\.path)
            let measured = ParallelSizer.sizes(paths.map { SizeRequest(path: $0) })
            var map: [String: Int64] = [:]
            for (p, s) in zip(paths, measured) { map[p] = s.bytes }
            for i in result.extensions.indices { result.extensions[i].size = map[result.extensions[i].path] }
            for i in result.leftovers.indices { result.leftovers[i].size = map[result.leftovers[i].path] }
        }
        result.extensions.sort { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        return result
    }

    struct Entry: Decodable {
        struct Identifier: Decodable { let id: String }
        struct Metadata: Decodable { let installedTimestamp: Double? }
        struct Location: Decodable { let path: String? }
        let identifier: Identifier
        let version: String
        let relativeLocation: String?
        /// 扩展目录的完整位置（没有 relativeLocation 时用它的最后一段）
        let location: Location?
        let metadata: Metadata?

        enum CodingKeys: String, CodingKey { case identifier, version, relativeLocation, location, metadata }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            identifier = try c.decode(Identifier.self, forKey: .identifier)
            version = try c.decode(String.self, forKey: .version)
            // 下面几项各个版本写法不一，读不出来不影响这一条
            relativeLocation = try? c.decodeIfPresent(String.self, forKey: .relativeLocation)
            location = try? c.decodeIfPresent(Location.self, forKey: .location)
            metadata = try? c.decodeIfPresent(Metadata.self, forKey: .metadata)
        }

        /// 这一条指向的文件夹名
        var folder: String {
            if let relativeLocation, !relativeLocation.isEmpty { return relativeLocation }
            if let path = location?.path, !path.isEmpty { return Paths.name(path) }
            return "\(identifier.id)-\(version)"
        }
    }

    /// 读 extensions.json，列出扩展和“旧版本残留”。
    ///
    /// 残留的判断要保守——界面上是一键全部移到废纸篓的：
    /// 1. 没被默认配置档引用、**也没被其他配置档引用**。VS Code 系编辑器所有配置档的扩展都装在同一个目录里，
    ///    但这个目录的 extensions.json 只列默认配置档的；其他配置档各有一份清单（userData/User/profiles/<id>/extensions.json）。
    ///    只看默认那份的话，别的配置档里装的扩展全会被当成残留；
    /// 2. 而且确实是“旧版本”：同一个扩展有更新的版本正在被引用，或者编辑器自己把它记进了 .obsolete。
    ///    来历不明的目录（手动放进去的开发中扩展、清单没读全时的漏网之鱼）不算
    static func read(editor: String, dir: String, userData: String? = nil) -> ([EditorExtension], [ExtensionLeftover]) {
        let data = FileManager.default.contents(atPath: Paths.join(dir, "extensions.json")) ?? Data()
        let entries = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        var obsolete = Set<String>()
        var markedObsolete = Set<String>()
        if let o = FileManager.default.contents(atPath: Paths.join(dir, ".obsolete")),
           let json = try? JSONSerialization.jsonObject(with: o) as? [String: Any] {
            obsolete = Set(json.keys)
            markedObsolete = Set(json.filter { ($0.value as? Bool) == true }.keys)
        }
        var referenced = Set<String>()
        /// 扩展 id（小写）→ 正在被引用的版本
        var versionsInUse: [String: [String]] = [:]
        var exts: [EditorExtension] = []
        for e in entries {
            let folder = e.folder
            let path = Paths.join(dir, folder)
            guard Paths.isDirectory(path), !obsolete.contains(folder) else { continue }
            referenced.insert(folder)
            versionsInUse[e.identifier.id.lowercased(), default: []].append(e.version)
            let (name, publisher) = displayInfo(path, fallback: e.identifier.id)
            exts.append(EditorExtension(
                identifier: e.identifier.id.lowercased(), editor: editor, version: e.version, displayName: name, publisher: publisher,
                path: path, installedAt: e.metadata?.installedTimestamp.map { Date(timeIntervalSince1970: $0 / 1000) }))
        }
        // 其他配置档引用的
        var profilesReadable = true
        if let userData {
            let profiles = Paths.join(userData, "User/profiles")
            // 普通配置档在 profiles/<id>/ 下；编辑器自带的配置档（VS Code 的 Agents 窗口）在 profiles/builtin/<id>/ 下，
            // 所以多看一层（对照 VS Code 源码 userDataProfile.ts：profilesHome、SYSTEM_PROFILES_HOME）
            var manifests: [String] = []
            for id in Paths.children(profiles) {
                let profileDir = Paths.join(profiles, id)
                manifests.append(Paths.join(profileDir, "extensions.json"))
                for sub in Paths.children(profileDir) where Paths.isDirectory(Paths.join(profileDir, sub)) {
                    manifests.append(Paths.join(profileDir, sub, "extensions.json"))
                }
            }
            for manifest in manifests {
                guard let d = FileManager.default.contents(atPath: manifest) else { continue }
                guard let list = try? JSONDecoder().decode([Entry].self, from: d) else {
                    profilesReadable = false
                    continue
                }
                for e in list {
                    referenced.insert(e.folder)
                    // 和上面一样：文件夹真的在，才算“这个版本正在用”（否则会把唯一能用的旧版本当成被替换掉的）
                    guard Paths.isDirectory(Paths.join(dir, e.folder)) else { continue }
                    versionsInUse[e.identifier.id.lowercased(), default: []].append(e.version)
                }
            }
        }
        var leftovers: [ExtensionLeftover] = []
        // 没有 extensions.json 的老版本编辑器、或者有配置档的清单读不懂：不判断残留，免得误删
        if !entries.isEmpty && profilesReadable {
            for name in Paths.children(dir) where !name.hasPrefix(".") && name != "extensions.json" {
                let p = Paths.join(dir, name)
                guard Paths.isDirectory(p), !referenced.contains(name) else { continue }
                var superseded = false
                if let (id, version) = folderIdentity(p, name: name) {
                    superseded = versionsInUse[id]?.contains { VersionCompare.isNewer($0, than: version) } == true
                }
                guard superseded || markedObsolete.contains(name) else { continue }
                leftovers.append(ExtensionLeftover(editor: editor, name: name, path: p))
            }
        }
        return (exts, leftovers)
    }

    /// 扩展目录是哪个扩展的哪个版本：先看 package.json（publisher.name、version），读不到再从文件夹名拆（publisher.name-1.2.3[-平台]）
    static func folderIdentity(_ path: String, name: String) -> (id: String, version: String)? {
        var id: String?, version: String?
        if let data = FileManager.default.contents(atPath: Paths.join(path, "package.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let publisher = json["publisher"] as? String, let n = json["name"] as? String { id = "\(publisher).\(n)" }
            version = json["version"] as? String
        }
        if id == nil || version == nil, let r = name.range(of: #"-\d+\.\d+"#, options: .regularExpression) {
            id = id ?? String(name[..<r.lowerBound])
            version = version ?? String(name[name.index(after: r.lowerBound)...])
        }
        guard let id, let version, !id.isEmpty, !version.isEmpty else { return nil }
        return (id.lowercased(), version)
    }

    /// package.json 里的显示名（%xxx% 时去 package.nls.json 查）
    static func displayInfo(_ dir: String, fallback: String) -> (String, String) {
        guard let data = FileManager.default.contents(atPath: Paths.join(dir, "package.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (fallback, "") }
        var name = json["displayName"] as? String ?? json["name"] as? String ?? fallback
        if name.hasPrefix("%") && name.hasSuffix("%") {
            let key = String(name.dropFirst().dropLast())
            for nls in ["package.nls.zh-cn.json", "package.nls.json"] {
                if let d = FileManager.default.contents(atPath: Paths.join(dir, nls)),
                   let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    if let s = j[key] as? String { name = s; break }
                    if let o = j[key] as? [String: Any], let s = o["message"] as? String { name = s; break }
                }
            }
            if name.hasPrefix("%") { name = fallback }
        }
        return (name, json["publisher"] as? String ?? "")
    }

    public static func uninstallCommand(_ e: EditorExtension, cli: String) -> [String] { [cli, "--uninstall-extension", e.identifier] }
    public static func installCommand(_ identifier: String, cli: String) -> [String] { [cli, "--install-extension", identifier] }
}

// MARK: - Homebrew

public struct BrewPackage: Codable, Sendable, Identifiable, Hashable {
    public var id: String { (isCask ? "cask:" : "formula:") + name }
    public var name: String
    public var desc: String?
    public var version: String
    /// 有新版本时的版本号
    public var latest: String?
    public var isCask: Bool
    /// 用户自己装的（不是作为别的包的依赖装进来的）
    public var onRequest: Bool
    public var outdated: Bool
    public var pinned: Bool
    /// 依赖它的已装包
    public var dependents: [String] = []
    public var homepage: String?
    public var path: String
    public var size: Int64?
    public var installedAt: Date?
}

public struct BrewScan: Codable, Sendable {
    public var available: Bool
    public var packages: [BrewPackage] = []
    public var error: String?

    public init(available: Bool, packages: [BrewPackage] = [], error: String? = nil) {
        self.available = available
        self.packages = packages
        self.error = error
    }
    public var outdatedCount: Int { packages.filter(\.outdated).count }
}

public enum Homebrew {
    struct Info: Decodable {
        struct Formula: Decodable {
            struct Installed: Decodable {
                struct Dep: Decodable { let full_name: String }
                let version: String
                let installed_on_request: Bool?
                let time: Double?
                let runtime_dependencies: [Dep]?
            }
            let name: String
            let desc: String?
            let homepage: String?
            let installed: [Installed]
            let outdated: Bool?
            let pinned: Bool?
        }
        struct Cask: Decodable {
            let token: String
            let name: [String]?
            let desc: String?
            let homepage: String?
            let installed: String?
            let installed_time: Double?
            let outdated: Bool?
        }
        let formulae: [Formula]
        let casks: [Cask]
    }

    struct Outdated: Decodable {
        struct Item: Decodable { let name: String; let current_version: String }
        let formulae: [Item]
        let casks: [Item]
    }

    public static func prefix(_ env: LoginEnvironment) -> String? {
        guard let brew = env.which("brew") ?? DevPaths.brewPrefixes.map({ Paths.join($0, "bin/brew") }).first(where: Paths.exists) else { return nil }
        return Paths.parent(Paths.parent(Paths.resolvedPath(brew)))
    }

    public static func scan(env: LoginEnvironment, sizes: Bool = true) -> BrewScan {
        guard let prefix = prefix(env) else { return BrewScan(available: false) }
        let brew = Paths.join(prefix, "bin/brew")
        let info = Shell.run(brew, ["info", "--json=v2", "--installed"], timeout: 60, environment: env.processEnvironment)
        guard info.ok, let parsed = try? JSONDecoder().decode(Info.self, from: Data(info.stdout.utf8)) else {
            return BrewScan(available: true, error: L("brew info 失败：\(info.stderr.prefix(200))"))
        }
        let outdatedRun = Shell.run(brew, ["outdated", "--json=v2"], timeout: 60, environment: env.processEnvironment)
        let outdated = (try? JSONDecoder().decode(Outdated.self, from: Data(outdatedRun.stdout.utf8)))
        var latest: [String: String] = [:]
        for i in (outdated?.formulae ?? []) + (outdated?.casks ?? []) { latest[i.name] = i.current_version }
        return BrewScan(available: true, packages: packages(parsed, latest: latest, prefix: prefix, sizes: sizes))
    }

    static func packages(_ info: Info, latest: [String: String], prefix: String, sizes: Bool) -> [BrewPackage] {
        // 谁依赖谁
        var dependents: [String: [String]] = [:]
        for f in info.formulae {
            for dep in f.installed.first?.runtime_dependencies ?? [] {
                let name = dep.full_name.split(separator: "/").last.map(String.init) ?? dep.full_name
                dependents[name, default: []].append(f.name)
            }
        }
        var out: [BrewPackage] = []
        for f in info.formulae {
            let inst = f.installed.first
            out.append(BrewPackage(
                name: f.name, desc: f.desc, version: inst?.version ?? "?", latest: latest[f.name], isCask: false,
                onRequest: inst?.installed_on_request ?? true, outdated: (f.outdated ?? false) || latest[f.name] != nil,
                pinned: f.pinned ?? false, dependents: (dependents[f.name] ?? []).sorted(), homepage: f.homepage,
                path: Paths.join(prefix, "Cellar", f.name), installedAt: inst?.time.map { Date(timeIntervalSince1970: $0) }))
        }
        for c in info.casks {
            out.append(BrewPackage(
                name: c.token, desc: c.desc ?? c.name?.first, version: c.installed ?? "?", latest: latest[c.token], isCask: true,
                onRequest: true, outdated: (c.outdated ?? false) || latest[c.token] != nil, pinned: false, homepage: c.homepage,
                path: Paths.join(prefix, "Caskroom", c.token), installedAt: c.installed_time.map { Date(timeIntervalSince1970: $0) }))
        }
        if sizes {
            let measured = ParallelSizer.sizes(out.map { SizeRequest(path: $0.path) })
            for i in out.indices { out[i].size = measured[i].bytes }
        }
        return out.sorted { $0.name < $1.name }
    }

    public static func upgrade(_ p: BrewPackage) -> [String] { p.isCask ? ["brew", "upgrade", "--cask", p.name] : ["brew", "upgrade", p.name] }
    public static func uninstall(_ p: BrewPackage) -> [String] { p.isCask ? ["brew", "uninstall", "--cask", p.name] : ["brew", "uninstall", p.name] }
    public static let upgradeAll = ["brew", "upgrade"]
    public static let cleanup = ["brew", "cleanup", "--prune=all"]
    public static let autoremove = ["brew", "autoremove"]
}

// MARK: - 全局包

public struct GlobalPackage: Codable, Sendable, Identifiable, Hashable {
    public var id: String { "\(manager):\(name)" }
    /// npm / pnpm / bun / uv / pipx / cargo / go / dotnet
    public var manager: String
    public var name: String
    public var version: String?
    /// 提供的命令
    public var binaries: [String] = []
    /// go install 的模块路径（升级用）
    public var module: String?
    /// 只有 go 的包：二进制文件路径（卸载就是删掉它）
    public var path: String?
}

public enum GlobalPackages {
    public static let managerTitles: [String: String] = [
        "npm": "npm", "pnpm": "pnpm", "bun": "Bun", "uv": "uv tool", "pipx": "pipx", "cargo": "cargo install",
        "go": "go install", "dotnet": "dotnet tool",
    ]

    public static func scan(env: LoginEnvironment) -> [GlobalPackage] {
        let found = Locked([GlobalPackage]())
        let scanners: [() -> [GlobalPackage]] = [
            { npm(env) }, { pnpm(env) }, { bun(env) }, { uv(env) }, { pipx(env) }, { cargo(env) }, { go(env) }, { dotnet(env) },
        ]
        DispatchQueue.concurrentPerform(iterations: scanners.count) { i in
            let list = scanners[i]()
            found.withLock { $0 += list }
        }
        return found.withLock { $0 }.sorted { ($0.manager, $0.name) < ($1.manager, $1.name) }
    }

    static func npm(_ env: LoginEnvironment) -> [GlobalPackage] {
        guard env.which("npm") != nil else { return [] }
        let r = env.run("npm", ["ls", "-g", "--depth=0", "--json"], timeout: 30)
        return parseNpm(r.stdout, manager: "npm").filter { !["npm", "corepack"].contains($0.name) }
    }

    static func parseNpm(_ json: String, manager: String) -> [GlobalPackage] {
        guard let data = json.data(using: .utf8), let root = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let objects: [[String: Any]] = (root as? [[String: Any]]) ?? [(root as? [String: Any]) ?? [:]]
        var out: [GlobalPackage] = []
        for obj in objects {
            for (name, value) in (obj["dependencies"] as? [String: Any]) ?? [:] {
                out.append(GlobalPackage(manager: manager, name: name, version: (value as? [String: Any])?["version"] as? String))
            }
        }
        return out
    }

    static func pnpm(_ env: LoginEnvironment) -> [GlobalPackage] {
        guard env.which("pnpm") != nil else { return [] }
        return parseNpm(env.run("pnpm", ["ls", "-g", "--json"], timeout: 30).stdout, manager: "pnpm")
    }

    static func bun(_ env: LoginEnvironment) -> [GlobalPackage] {
        let pkg = Paths.join(env.home, ".bun/install/global/package.json")
        guard let data = FileManager.default.contents(atPath: pkg),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return ((json["dependencies"] as? [String: String]) ?? [:]).map { GlobalPackage(manager: "bun", name: $0.key, version: $0.value) }
    }

    /// `uv tool list`：“名字 v版本” 一行，后面跟 “- 命令” 若干行
    static func uv(_ env: LoginEnvironment) -> [GlobalPackage] {
        guard env.which("uv") != nil else { return [] }
        return parseUvTools(env.run("uv", ["tool", "list"], timeout: 20).stdout)
    }

    static func parseUvTools(_ text: String) -> [GlobalPackage] {
        var out: [GlobalPackage] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix("- ") {
                if !out.isEmpty { out[out.count - 1].binaries.append(String(line.dropFirst(2))) }
            } else if !line.hasPrefix(" ") {
                let parts = line.split(separator: " ")
                guard let name = parts.first else { continue }
                let version = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "v")) : nil
                out.append(GlobalPackage(manager: "uv", name: String(name), version: version))
            }
        }
        return out
    }

    static func pipx(_ env: LoginEnvironment) -> [GlobalPackage] {
        guard env.which("pipx") != nil else { return [] }
        let r = env.run("pipx", ["list", "--json"], timeout: 30)
        guard let data = r.stdout.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let venvs = json["venvs"] as? [String: Any] else { return [] }
        return venvs.compactMap { name, value in
            let main = ((value as? [String: Any])?["metadata"] as? [String: Any])?["main_package"] as? [String: Any]
            return GlobalPackage(manager: "pipx", name: name, version: main?["package_version"] as? String,
                                 binaries: main?["apps"] as? [String] ?? [])
        }
    }

    /// `cargo install --list`：“名字 v版本:” 一行，后面缩进的是命令
    static func cargo(_ env: LoginEnvironment) -> [GlobalPackage] {
        guard env.which("cargo") != nil else { return [] }
        return parseCargo(env.run("cargo", ["install", "--list"], timeout: 20).stdout)
    }

    static func parseCargo(_ text: String) -> [GlobalPackage] {
        var out: [GlobalPackage] = []
        for line in text.split(separator: "\n") {
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                if !out.isEmpty { out[out.count - 1].binaries.append(line.trimmingCharacters(in: .whitespaces)) }
            } else {
                let head = line.hasSuffix(":") ? String(line.dropLast()) : String(line)
                let parts = head.split(separator: " ")
                guard let name = parts.first else { continue }
                let version = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "v")) : nil
                out.append(GlobalPackage(manager: "cargo", name: String(name), version: version))
            }
        }
        return out
    }

    /// GOBIN（或 GOPATH/bin）里的程序；`go version -m` 读出模块路径和版本
    static func go(_ env: LoginEnvironment) -> [GlobalPackage] {
        guard env.which("go") != nil else { return [] }
        let r = env.run("go", ["env", "GOBIN", "GOPATH"], timeout: 10)
        let lines = r.stdout.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let bin = lines.first.flatMap { $0.isEmpty ? nil : $0 } ?? (lines.count > 1 ? Paths.join(lines[1], "bin") : Paths.join(env.home, "go/bin"))
        var out: [GlobalPackage] = []
        for name in Paths.children(bin) where !name.hasPrefix(".") {
            let path = Paths.join(bin, name)
            let info = env.run("go", ["version", "-m", path], timeout: 10).stdout
            var module: String?, version: String?
            for line in info.split(separator: "\n") {
                let cols = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if cols.first == "path", cols.count > 1 { module = cols[1] }
                if cols.first == "mod", cols.count > 2 { version = cols[2] }
            }
            out.append(GlobalPackage(manager: "go", name: name, version: version, binaries: [name], module: module, path: path))
        }
        return out
    }

    static func dotnet(_ env: LoginEnvironment) -> [GlobalPackage] {
        guard env.which("dotnet") != nil else { return [] }
        let r = env.run("dotnet", ["tool", "list", "-g"], timeout: 20)
        var out: [GlobalPackage] = []
        for line in r.stdout.split(separator: "\n").dropFirst(2) {
            let cols = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard cols.count >= 2 else { continue }
            out.append(GlobalPackage(manager: "dotnet", name: cols[0], version: cols[1], binaries: Array(cols.dropFirst(2))))
        }
        return out
    }

    /// 卸载命令；go 安装的程序返回 nil（直接把文件移到废纸篓）
    public static func uninstallCommand(_ p: GlobalPackage) -> [String]? {
        switch p.manager {
        case "npm": return ["npm", "uninstall", "-g", p.name]
        case "pnpm": return ["pnpm", "remove", "-g", p.name]
        case "bun": return ["bun", "remove", "-g", p.name]
        case "uv": return ["uv", "tool", "uninstall", p.name]
        case "pipx": return ["pipx", "uninstall", p.name]
        case "cargo": return ["cargo", "uninstall", p.name]
        case "dotnet": return ["dotnet", "tool", "uninstall", "-g", p.name]
        default: return nil
        }
    }

    public static func upgradeCommand(_ p: GlobalPackage) -> [String]? {
        switch p.manager {
        case "npm": return ["npm", "install", "-g", "\(p.name)@latest"]
        case "pnpm": return ["pnpm", "add", "-g", "\(p.name)@latest"]
        case "bun": return ["bun", "add", "-g", "\(p.name)@latest"]
        case "uv": return ["uv", "tool", "upgrade", p.name]
        case "pipx": return ["pipx", "upgrade", p.name]
        case "cargo": return ["cargo", "install", p.name]
        case "go": return p.module.map { ["go", "install", "\($0)@latest"] }
        case "dotnet": return ["dotnet", "tool", "update", "-g", p.name]
        default: return nil
        }
    }
}
