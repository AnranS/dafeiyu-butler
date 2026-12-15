import Foundation

public struct ProjectArtifact: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let kind: String
    public var size: Int64 = 0
}

public struct DevProject: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public var name: String { Paths.name(path) }
    public var lastActivity: Date
    public var artifacts: [ProjectArtifact]
    public var size: Int64 { artifacts.reduce(0) { $0 + $1.size } }
    public var isGitRepo: Bool

    public var daysInactive: Int { max(0, Int(Date().timeIntervalSince(lastActivity) / 86400)) }
}

/// 查找项目中的构建产物与依赖目录（node_modules、target、build、.venv ……），可随时重新生成。
public enum ProjectArtifactFinder {
    struct Rule {
        let name: String
        /// 同级目录需要存在的标志文件（任意一个即可；支持 *.ext）
        let markers: [String]
        /// 目录内需要存在的文件
        let inside: String?
        let kind: String
        var prefixMatch = false
    }

    static let rules: [Rule] = [
        Rule(name: "node_modules", markers: ["package.json"], inside: nil, kind: L("Node.js 依赖")),
        Rule(name: "target", markers: ["Cargo.toml"], inside: nil, kind: L("Rust 编译产物")),
        Rule(name: "target", markers: ["pom.xml"], inside: nil, kind: L("Maven 编译产物")),
        Rule(name: "build", markers: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"], inside: nil, kind: L("Gradle 构建产物")),
        Rule(name: "build", markers: ["CMakeLists.txt"], inside: "CMakeCache.txt", kind: L("CMake 构建目录")),
        Rule(name: "build", markers: ["pubspec.yaml"], inside: nil, kind: L("Flutter 构建产物")),
        Rule(name: ".gradle", markers: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts", "gradlew"], inside: nil, kind: L("Gradle 项目缓存")),
        Rule(name: ".cxx", markers: ["build.gradle", "build.gradle.kts"], inside: nil, kind: L("Android NDK 构建缓存")),
        Rule(name: ".build", markers: ["Package.swift"], inside: nil, kind: L("SwiftPM 构建产物")),
        Rule(name: "DerivedData", markers: ["*.xcodeproj", "*.xcworkspace"], inside: nil, kind: L("Xcode 构建产物")),
        Rule(name: "Pods", markers: ["Podfile"], inside: nil, kind: L("CocoaPods 依赖")),
        Rule(name: ".next", markers: ["package.json"], inside: nil, kind: L("Next.js 构建缓存")),
        Rule(name: ".nuxt", markers: ["package.json"], inside: nil, kind: L("Nuxt 构建缓存")),
        Rule(name: ".svelte-kit", markers: ["package.json"], inside: nil, kind: L("SvelteKit 构建缓存")),
        Rule(name: ".turbo", markers: ["package.json", "turbo.json"], inside: nil, kind: L("Turborepo 缓存")),
        Rule(name: ".parcel-cache", markers: ["package.json"], inside: nil, kind: L("Parcel 缓存")),
        Rule(name: ".angular", markers: ["angular.json"], inside: nil, kind: L("Angular 缓存")),
        Rule(name: ".dart_tool", markers: ["pubspec.yaml"], inside: nil, kind: L("Dart 工具缓存")),
        Rule(name: ".venv", markers: [], inside: "pyvenv.cfg", kind: L("Python 虚拟环境")),
        Rule(name: "venv", markers: [], inside: "pyvenv.cfg", kind: L("Python 虚拟环境")),
        Rule(name: ".tox", markers: ["tox.ini", "pyproject.toml", "setup.py"], inside: nil, kind: L("tox 环境")),
        Rule(name: ".terraform", markers: ["*.tf"], inside: nil, kind: L("Terraform 插件")),
        Rule(name: "vendor", markers: ["composer.json"], inside: nil, kind: L("PHP 依赖")),
        Rule(name: "_build", markers: ["mix.exs"], inside: nil, kind: L("Elixir 构建产物")),
        Rule(name: "deps", markers: ["mix.exs"], inside: nil, kind: L("Elixir 依赖")),
        Rule(name: ".stack-work", markers: ["stack.yaml"], inside: nil, kind: L("Haskell 构建产物")),
        Rule(name: "zig-cache", markers: ["build.zig"], inside: nil, kind: L("Zig 缓存")),
        Rule(name: ".zig-cache", markers: ["build.zig"], inside: nil, kind: L("Zig 缓存")),
        Rule(name: "zig-out", markers: ["build.zig"], inside: nil, kind: L("Zig 输出")),
        Rule(name: "cmake-build-", markers: ["CMakeLists.txt"], inside: nil, kind: L("CLion 构建目录"), prefixMatch: true),
        Rule(name: "obj", markers: ["*.csproj", "*.fsproj"], inside: nil, kind: L(".NET 中间文件")),
        Rule(name: "bin", markers: ["*.csproj", "*.fsproj"], inside: nil, kind: L(".NET 编译产物")),
    ]

    static let skipNames: Set<String> = [".git", ".svn", ".hg", "Library", ".Trash", ".cache", ".npm", ".cargo",
                                         ".rustup", ".gradle", ".m2", ".android", ".pub-cache", ".local", ".docker",
                                         ".vscode", ".cursor", "go", "Applications", "Pictures", "Music", "Movies"]

    public struct Progress: Sendable {
        public var directories: Int64
        public var currentPath: String
    }

    public static func find(roots: [String], cancel: CancelToken, maxDepth: Int = 12,
                            progress: @escaping @Sendable (Progress) -> Void) -> [DevProject] {
        struct Found { let projectRoot: String; let isGit: Bool; let artifact: ProjectArtifact; let activity: Double }
        let found = Locked([Found]())
        // (目录, 深度, 最近的 git 仓库根)
        let queue = WorkQueue<(String, Int, String?)>()
        for r in roots where Paths.isDirectory(r) { queue.push((r, 0, nil)) }
        let dirs = Counter()
        let throttle = Throttle(interval: 0.1)
        let home = Paths.home

        runWorkers(count: WalkTuning.workers, name: "projects") { _ in
            let reader = BulkDirectoryReader()
            while let (dir, depth, repo) = queue.pop() {
                if cancel.isCancelled { queue.stop(); break }
                var entries: [BulkEntry] = []
                reader.forEach(dir) { entries.append($0) }
                let names = Set(entries.map(\.name))
                let isRepo = names.contains(".git")
                let repoRoot = isRepo ? dir : repo
                var subdirs: [(String, Int, String?)] = []
                // 活跃度：同级所有文件与目录（包括依赖目录本身）的最近修改时间
                var newestActivity: Double = 0
                for e in entries { newestActivity = max(newestActivity, e.modificationTime) }

                for e in entries where e.kind == .directory && !e.isMountPoint {
                    let p = Paths.join(dir, e.name)
                    if let rule = match(e.name, names: names, dirPath: p) {
                        let projectRoot = repoRoot ?? dir
                        found.withLock {
                            $0.append(Found(projectRoot: projectRoot, isGit: repoRoot != nil,
                                            artifact: ProjectArtifact(path: p, name: e.name, kind: rule.kind),
                                            activity: newestActivity))
                        }
                        continue
                    }
                    if e.name.hasPrefix(".") || PackageTypes.isPackage(name: e.name) { continue }
                    if depth == 0 && dir == home && skipNames.contains(e.name) { continue }
                    if skipNames.contains(e.name) && e.name.hasPrefix(".") { continue }
                    if depth + 1 <= maxDepth { subdirs.append((p, depth + 1, repoRoot)) }
                }
                queue.push(contentsOf: subdirs)
                queue.done()
                dirs.add(1)
                if throttle.shouldFire() { progress(Progress(directories: dirs.value, currentPath: dir)) }
            }
        }
        if cancel.isCancelled { return [] }

        let all = found.withLock { $0 }
        let sizes = ParallelSizer.sizes(all.map { SizeRequest(path: $0.artifact.path) }, cancel: cancel)
        var projects: [String: DevProject] = [:]
        for (i, f) in all.enumerated() {
            var a = f.artifact
            a.size = sizes[i].bytes
            guard a.size > 0 else { continue }
            let activity = Date(timeIntervalSince1970: max(f.activity, gitActivity(f.projectRoot) ?? 0))
            if var p = projects[f.projectRoot] {
                p.artifacts.append(a)
                p.lastActivity = max(p.lastActivity, activity)
                projects[f.projectRoot] = p
            } else {
                projects[f.projectRoot] = DevProject(path: f.projectRoot, lastActivity: activity, artifacts: [a], isGitRepo: f.isGit)
            }
        }
        return projects.values.map { p in
            var p = p
            p.artifacts.sort { $0.size > $1.size }
            return p
        }.sorted { $0.size > $1.size }
    }

    static func match(_ name: String, names: Set<String>, dirPath: String) -> Rule? {
        for rule in rules {
            let nameOK = rule.prefixMatch ? name.hasPrefix(rule.name) : name == rule.name
            guard nameOK else { continue }
            if let inside = rule.inside, !Paths.exists(Paths.join(dirPath, inside)) { continue }
            if rule.markers.isEmpty { return rule }
            for m in rule.markers {
                if m.hasPrefix("*.") {
                    let ext = String(m.dropFirst(1))
                    if names.contains(where: { $0.hasSuffix(ext) }) { return rule }
                } else if names.contains(m) {
                    return rule
                }
            }
        }
        return nil
    }

    // MARK: 删除前再确认

    public static var noLongerArtifactReason: String { L("已经不像构建产物了（对应的项目文件不在了），已跳过") }

    /// 这个目录现在还算不算“可以重新生成的产物”：还是个真目录（不是符号链接），名字、同级的项目文件、
    /// 目录里的标志文件都还对得上扫描时的那条规则。
    /// 扫描结果可能放了很久：比如 build.gradle 早就删了，build/ 里现在放的是别的东西，这时就不能再当产物删
    public static func stillQualifies(_ artifact: ProjectArtifact) -> Bool {
        guard Paths.isDirectory(artifact.path) else { return false }
        let names = Set(Paths.children(Paths.parent(artifact.path)))
        return match(artifact.name, names: names, dirPath: artifact.path)?.kind == artifact.kind
    }

    /// 删除前核对一批产物目录（和 StaleCheck.plan 同样的结果格式）
    public static func recheck(_ artifacts: [ProjectArtifact]) -> StaleCheck.Plan {
        var plan = StaleCheck.Plan()
        for a in artifacts {
            if stillQualifies(a) {
                plan.removable.append(a.path)
            } else if Paths.exists(a.path) {
                plan.skipped.append(.init(path: a.path, reason: noLongerArtifactReason))
                plan.invalid.insert(a.path)
                plan.staleCount += 1
            } else {
                plan.skipped.append(.init(path: a.path, reason: StaleCheck.missingReason))
                plan.invalid.insert(a.path)
            }
        }
        return plan
    }

    /// git 仓库最近一次活动（提交、切换分支、拉取）。
    static func gitActivity(_ root: String) -> Double? {
        let candidates = [".git/index", ".git/HEAD", ".git/FETCH_HEAD", ".git/logs/HEAD"].map { Paths.join(root, $0) }
        let dates = candidates.compactMap { Paths.modificationDate($0)?.timeIntervalSince1970 }
        return dates.max()
    }
}
