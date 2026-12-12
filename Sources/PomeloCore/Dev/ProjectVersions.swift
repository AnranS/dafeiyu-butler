import Foundation

/// 项目声明的版本要求（.nvmrc、.python-version、.tool-versions、rust-toolchain.toml、go.mod……）
public struct VersionRequirement: Codable, Hashable, Sendable, Identifiable {
    public var kind: ToolKind
    /// 原始写法：20、>=18、3.12、1.22.3、stable
    public var spec: String
    /// 来自哪个文件
    public var file: String
    public var id: String { "\(kind.rawValue)|\(file)|\(spec)" }

    public init(kind: ToolKind, spec: String, file: String) {
        self.kind = kind
        self.spec = spec
        self.file = file
    }
}

public enum ProjectVersions {
    /// 读取目录里的版本声明（只看这一层）
    public static func requirements(in dir: String) -> [VersionRequirement] {
        var out: [VersionRequirement] = []
        func read(_ name: String) -> String? {
            guard let t = try? String(contentsOfFile: Paths.join(dir, name), encoding: .utf8) else { return nil }
            return t
        }
        func firstLine(_ name: String) -> String? {
            read(name)?.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && !$0.hasPrefix("#") }
        }
        func add(_ kind: ToolKind, _ spec: String?, _ file: String) {
            guard let s = spec?.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'")), !s.isEmpty else { return }
            if !out.contains(where: { $0.kind == kind && $0.spec == s }) { out.append(VersionRequirement(kind: kind, spec: s, file: file)) }
        }

        add(.node, firstLine(".nvmrc"), ".nvmrc")
        add(.node, firstLine(".node-version"), ".node-version")
        add(.python, firstLine(".python-version"), ".python-version")
        add(.ruby, firstLine(".ruby-version"), ".ruby-version")
        add(.java, firstLine(".java-version"), ".java-version")
        add(.go, firstLine(".go-version"), ".go-version")

        if let pkg = read("package.json"), let data = pkg.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let engines = json["engines"] as? [String: Any], let node = engines["node"] as? String {
            add(.node, node, "package.json")
        }
        if let py = read("pyproject.toml"), let spec = tomlValue(py, key: "requires-python") { add(.python, spec, "pyproject.toml") }
        if let gomod = read("go.mod") {
            for line in gomod.split(separator: "\n") {
                let l = line.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("toolchain go") { add(.go, String(l.dropFirst("toolchain go".count)), "go.mod") }
                else if l.hasPrefix("go ") { add(.go, ">=" + l.dropFirst(3), "go.mod") }
            }
        }
        if let rt = read("rust-toolchain.toml"), let channel = tomlValue(rt, key: "channel") { add(.rust, channel, "rust-toolchain.toml") }
        else if let rt = firstLine("rust-toolchain") { add(.rust, rt, "rust-toolchain") }
        if let gj = read("global.json"), let data = gj.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let sdk = json["sdk"] as? [String: Any], let v = sdk["version"] as? String {
            add(.dotnet, v, "global.json")
        }
        // asdf / mise
        for name in [".tool-versions"] {
            for line in (read(name) ?? "").split(separator: "\n") {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 2, !parts[0].hasPrefix("#"), let kind = toolKind(String(parts[0])) else { continue }
                add(kind, String(parts[1]), name)
            }
        }
        for name in ["mise.toml", ".mise.toml"] {
            guard let text = read(name) else { continue }
            var inTools = false
            for line in text.split(separator: "\n") {
                let l = line.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("[") { inTools = l == "[tools]"; continue }
                guard inTools, let eq = l.firstIndex(of: "=") else { continue }
                let key = l[..<eq].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                if let kind = toolKind(key) { add(kind, String(l[l.index(after: eq)...]), name) }
            }
        }
        return out
    }

    static func toolKind(_ name: String) -> ToolKind? {
        switch name.lowercased() {
        case "node", "nodejs": return .node
        case "python": return .python
        case "golang", "go": return .go
        case "rust": return .rust
        case "java": return .java
        case "ruby": return .ruby
        case "dotnet", "dotnet-core": return .dotnet
        case "deno": return .deno
        case "bun": return .bun
        default: return nil
        }
    }

    /// 取 TOML 里 key = "value" 的值（只处理简单写法）
    static func tomlValue(_ text: String, key: String) -> String? {
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            guard l.hasPrefix(key), let eq = l.firstIndex(of: "=") else { continue }
            guard l[..<eq].trimmingCharacters(in: .whitespaces) == key else { continue }
            let raw = l[l.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            // 带引号的取到配对的引号为止（后面可能还有 # 注释）；不带引号的截到 # 前
            if let q = raw.first, q == "\"" || q == "'" {
                let rest = raw.dropFirst()
                return String(rest.prefix { $0 != q })
            }
            return raw.split(separator: "#", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? raw
        }
        return nil
    }

    // MARK: 版本匹配

    /// 某个版本是否满足要求。看不懂的写法（lts/*、nightly-2024-01-01……）返回 nil
    public static func satisfies(_ version: String, spec rawSpec: String) -> Bool? {
        var spec = rawSpec.trimmingCharacters(in: .whitespaces)
        if spec.hasPrefix("v") { spec.removeFirst() }
        let v = version.hasPrefix("v") ? String(version.dropFirst()) : version
        if spec.isEmpty || spec == "*" || spec == "latest" || spec == "x" { return true }
        if spec.hasPrefix("lts") || spec.contains("/") { return nil }
        if ["stable", "beta", "nightly"].contains(where: { spec.hasPrefix($0) }) { return nil }
        // 或：">=16 || >=18"
        if spec.contains("||") {
            let parts = spec.components(separatedBy: "||").map { satisfies(v, spec: $0) }
            if parts.contains(true) { return true }
            return parts.contains(nil) ? nil : false
        }
        // 且：">=3.11,<3.13" 或 ">=18 <21"
        let clauses = spec.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
        var result = true
        for c in clauses {
            guard let ok = clause(v, c) else { return nil }
            result = result && ok
        }
        return result
    }

    static func clause(_ v: String, _ c: String) -> Bool? {
        let ops = [">=", "<=", "==", "~=", "!=", ">", "<", "=", "^", "~"]
        var op = ""
        var target = c
        for o in ops where c.hasPrefix(o) {
            op = o
            target = String(c.dropFirst(o.count))
            break
        }
        target = target.trimmingCharacters(in: .whitespaces)
        if target.hasPrefix("v") { target.removeFirst() }
        let t = numbers(target)
        guard !t.isEmpty else { return nil }
        let x = numbers(v)
        func cmp() -> Int {
            for i in 0..<max(x.count, t.count) {
                let a = i < x.count ? x[i] : 0, b = i < t.count ? t[i] : 0
                if a != b { return a < b ? -1 : 1 }
            }
            return 0
        }
        func prefixMatch() -> Bool { t.indices.allSatisfy { $0 < x.count && x[$0] == t[$0] } }
        switch op {
        case "", "=", "==": return prefixMatch()
        case "!=": return !prefixMatch()
        case ">=": return cmp() >= 0
        case ">": return cmp() > 0
        case "<=": return cmp() <= 0 || prefixMatch()
        case "<": return cmp() < 0
        case "^":   // 同一个大版本（0.x 时同一个小版本），且不低于
            guard cmp() >= 0, let major = t.first, let vm = x.first else { return false }
            if major == 0, t.count > 1 { return vm == 0 && x.count > 1 && x[1] == t[1] }
            return vm == major
        case "~", "~=":   // 前面几位相同，最后一位不低于
            guard cmp() >= 0 else { return false }
            let keep = max(1, t.count - 1)
            return (0..<keep).allSatisfy { $0 < x.count && x[$0] == t[$0] }
        default: return nil
        }
    }

    static func numbers(_ s: String) -> [Int] {
        var out: [Int] = []
        for part in s.split(separator: ".") {
            let digits = part.prefix { $0.isNumber }
            guard let n = Int(digits) else { break }
            out.append(n)
            if digits.count != part.count { break }   // 3.12rc1 → [3, 12]
        }
        return out
    }
}
