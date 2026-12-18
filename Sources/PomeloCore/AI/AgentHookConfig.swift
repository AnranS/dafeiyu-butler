import Foundation

/// 把大肥鱼管家的钩子加进 Claude Code（~/.claude/settings.json 的 hooks）和 Codex（~/.codex/hooks.json）。
///
/// 规矩：
/// - 用户在设置里打开才加，关掉就只拿掉我们自己的那几条（命令里带着 marker）；
/// - 用户自己的钩子一个字节都不动、顺序不变：只在原文里插入 / 删掉我们那几段（JSONSpans 找位置），
///   加了再拿掉，文件和原来一模一样；
/// - 不碰 statusLine 等别的设置；写之前先备份（ManagedEnv.backup，按完整路径区分）；配置文件是符号链接时写进它指向的文件；
/// - 文件不是合法的 JSON（有注释、多了逗号……）就不改，告诉用户。
/// Codex 新加的钩子要用户在 Codex 里确认（/hooks）一次才会运行，我们不替用户点这个头
public enum AgentHookConfig {
    /// 命令末尾的注释：认出哪些是我们加的
    public static let marker = "# dafeiyu-agent-hook"
    /// 钩子的超时（秒）。命令几毫秒就退出，这只是保险
    public static let timeout = 5

    /// 钩子命令。App 被删了、挪走了也不报错、不卡住智能体：读掉标准输入，退出 0
    public static func command(cli: String, agent: AgentKind) -> String {
        let q = Shell.quote(cli)
        return "[ -x \(q) ] && exec \(q) hook \(agent.rawValue); cat >/dev/null 2>&1; exit 0 \(marker)"
    }

    /// Claude Code 要挂的事件。只挂这个版本认识的（不认识的事件名可能让整份设置校验不过）：
    /// PermissionRequest / PostToolUseFailure 2.0.45 起有，StopFailure 2.1.78 起有；版本读不出来时只挂一直都有的那几个
    public static func claudeEvents(version: String?) -> [String] {
        var events = ["SessionStart", "UserPromptSubmit", "PostToolUse", "Notification", "Stop", "SessionEnd"]
        guard let v = version.flatMap(parseVersion) else { return events }
        if !VersionCompare.isNewer("2.0.45", than: v) {
            events.insert("PermissionRequest", at: 3)
            events.insert("PostToolUseFailure", at: 3)
        }
        if !VersionCompare.isNewer("2.1.78", than: v) { events.append("StopFailure") }
        return events
    }

    /// Codex 的钩子（hooks 功能，事件名和输入字段与 Claude Code 一样）。没有 Notification，
    /// 等你批准靠 PermissionRequest；只挂这几个老早就有的
    public static let codexEvents = ["SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "Stop"]

    /// `claude --version` 的输出“2.1.349 (Claude Code)”、`codex --version` 的“codex-cli 0.177.4”里的版本号
    public static func parseVersion(_ output: String) -> String? {
        for token in output.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "(" || $0 == ")" }) {
            let t = token.hasPrefix("v") ? token.dropFirst() : token[...]
            if t.first?.isNumber == true, t.contains(".") { return String(t) }
        }
        return nil
    }

    /// `codex features list` 里 hooks 那一行：nil = 这个版本还没有钩子功能，false = 关着
    public static func codexHooksFeature(_ output: String) -> Bool? {
        for line in output.split(separator: "\n") {
            let cols = line.split(separator: " ", omittingEmptySubsequences: true)
            guard cols.first == "hooks" else { continue }
            return cols.last == "true"
        }
        return nil
    }

    public static func claudeSettingsFile(home: String = Paths.home) -> String { Paths.join(home, ".claude/settings.json") }
    public static func codexHooksFile(home: String = Paths.home) -> String { Paths.join(home, ".codex/hooks.json") }

    // MARK: 读

    public enum State: Equatable, Sendable {
        case notInstalled
        case installed
        /// 装过，但命令（App 挪了地方）或事件（升级了版本）和现在的不一样
        case outdated
        /// 文件在但读不懂：不改它
        case unreadable
    }

    public struct Inspection: Equatable, Sendable {
        /// 我们的钩子挂在哪些事件上，各自的命令
        public var ours: [String: [String]] = [:]
        /// Claude Code 的 disableAllHooks：钩子全被关了
        public var allHooksDisabled = false
        public var unreadable = false
    }

    public static func inspect(text: String?) -> Inspection {
        var out = Inspection()
        guard let text, !isBlank(text) else { return out }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            out.unreadable = true
            return out
        }
        out.allHooksDisabled = obj["disableAllHooks"] as? Bool ?? false
        for (event, groups) in (obj["hooks"] as? [String: Any]) ?? [:] {
            for group in groups as? [[String: Any]] ?? [] {
                for handler in group["hooks"] as? [[String: Any]] ?? [] {
                    if let c = handler["command"] as? String, c.contains(marker) { out.ours[event, default: []].append(c) }
                }
            }
        }
        return out
    }

    public static func state(_ i: Inspection, command: String, events: [String]) -> State {
        if i.unreadable { return .unreadable }
        if i.ours.isEmpty { return .notInstalled }
        let fine = Set(i.ours.keys) == Set(events) && i.ours.values.allSatisfy { $0 == [command] }
        return fine ? .installed : .outdated
    }

    // MARK: 改（文本）

    public enum Failure: Error, LocalizedError, Equatable {
        /// 不是合法的 JSON（注释、多余的逗号……）
        case unparseable(String)
        /// 结构不是我们认识的样子（hooks 不是对象、某个事件不是数组）
        case unsupported(String)

        public var errorDescription: String? {
            switch self {
            case .unparseable(let f):
                return L("\(Paths.display(f)) 不是标准的 JSON（可能有注释或多余的逗号），为了不弄坏它没有改动")
            case .unsupported(let f):
                return L("\(Paths.display(f)) 里 hooks 的写法和平常不一样，为了不弄坏它没有改动，请手动编辑")
            }
        }
    }

    /// 加上我们的钩子（已经有就先拿掉旧的再加，相当于更新）。file 只用在报错里
    public static func adding(to text: String, command: String, events: [String], file: String = "") throws -> String {
        var b = [UInt8](try removing(from: text, file: file).utf8)
        let group = Value.object([("hooks", .array([.object([("type", .string("command")), ("command", .string(command)),
                                                              ("timeout", .int(timeout))])]))])
        if isBlank(String(decoding: b, as: UTF8.self)) {
            let hooks = Value.object(events.map { ($0, Value.array([group])) })
            return render(.object([("hooks", hooks)]), indent: "", unit: "  ") + "\n"
        }
        for (n, event) in events.enumerated() {
            let root = try parseRoot(b, file: file)
            guard let hooks = root.member("hooks") else {
                // 还没有 hooks：剩下的事件一次放进去
                let value = Value.object(events[n...].map { ($0, Value.array([group])) })
                b = append(member: "hooks", value: value, to: root, in: b)
                break
            }
            guard hooks.value.members != nil else { throw Failure.unsupported(file) }
            if let existing = hooks.value.member(event) {
                guard existing.value.elements != nil else { throw Failure.unsupported(file) }
                b = append(element: group, to: existing.value, in: b)
            } else {
                b = append(member: event, value: .array([group]), to: hooks.value, in: b)
            }
        }
        return String(decoding: b, as: UTF8.self)
    }

    /// 拿掉我们的钩子（整组都是我们的才拿；别的原样留着）。一次拿一组、拿完重新扫一遍，位置不会算错
    public static func removing(from text: String, file: String = "") throws -> String {
        guard !isBlank(text) else { return text }
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8))) is [String: Any] else { throw Failure.unparseable(file) }
        var b = [UInt8](text.utf8)
        while true {
            let root = try parseRoot(b, file: file)
            guard let hooks = root.member("hooks"), let events = hooks.value.members else { break }
            var target: (event: JSONSpans.Member, index: Int)?
            for event in events {
                if let i = event.value.elements?.firstIndex(where: { isOurs($0, b) }) {
                    target = (event, i)
                    break
                }
            }
            guard let (event, index) = target, let elements = event.value.elements else { break }
            let range: Range<Int>
            if elements.count > 1 {
                range = removal(of: index, starts: elements.map(\.start), ends: elements.map(\.end), container: event.value)
            } else if events.count > 1 {
                // 这个事件只剩我们这一组：整个事件拿掉
                let i = events.firstIndex { $0.keyStart == event.keyStart }!
                range = removal(of: i, starts: events.map(\.keyStart), ends: events.map(\.value.end), container: hooks.value)
            } else {
                // hooks 里只剩这一个事件：hooks 整个拿掉（多半是我们加的）
                let members = root.members ?? []
                let i = members.firstIndex { $0.keyStart == hooks.keyStart }!
                range = removal(of: i, starts: members.map(\.keyStart), ends: members.map(\.value.end), container: root)
            }
            b.removeSubrange(range)
        }
        return String(decoding: b, as: UTF8.self)
    }

    /// 拿掉第 i 个：有前一个就从前一个的末尾删到它的末尾（连同它前面的逗号和换行），
    /// 它是第一个就从它的开头删到下一个的开头；只有它一个就把括号里面清空
    static func removal(of i: Int, starts: [Int], ends: [Int], container: JSONSpans.Node) -> Range<Int> {
        if starts.count == 1 { return (container.start + 1)..<(container.end - 1) }
        if i > 0 { return ends[i - 1]..<ends[i] }
        return starts[0]..<starts[1]
    }

    static func isOurs(_ group: JSONSpans.Node, _ b: [UInt8]) -> Bool {
        guard let handlers = group.member("hooks")?.value.elements, !handlers.isEmpty else { return false }
        return handlers.allSatisfy { h in
            guard let c = h.member("command"), let s = JSONSpans.string(c.value, in: b) else { return false }
            return s.contains(marker)
        }
    }

    static func parseRoot(_ b: [UInt8], file: String) throws -> JSONSpans.Node {
        guard let root = try? JSONSpans.parse(b) else { throw Failure.unparseable(file) }
        guard root.members != nil else { throw Failure.unsupported(file) }
        return root
    }

    static func isBlank(_ s: String) -> Bool { s.allSatisfy { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" } }

    // MARK: 插入

    /// 要写进去的值（自己排版，键的顺序固定）
    indirect enum Value {
        case object([(String, Value)])
        case array([Value])
        case string(String)
        case int(Int)
    }

    /// unit 为 nil 时写成一行
    static func render(_ v: Value, indent: String, unit: String?) -> String {
        let inner = indent + (unit ?? "")
        let nl = unit == nil ? "" : "\n"
        let sep = unit == nil ? ", " : ",\n"
        switch v {
        case .string(let s):
            return quote(s)
        case .int(let n):
            return String(n)
        case .array(let items):
            guard !items.isEmpty else { return "[]" }
            let body = items.map { (unit == nil ? "" : inner) + render($0, indent: inner, unit: unit) }.joined(separator: sep)
            return "[" + nl + body + nl + (unit == nil ? "" : indent) + "]"
        case .object(let pairs):
            guard !pairs.isEmpty else { return "{}" }
            let body = pairs.map { (unit == nil ? "" : inner) + quote($0.0) + ": " + render($0.1, indent: inner, unit: unit) }
                .joined(separator: sep)
            return "{" + nl + body + nl + (unit == nil ? "" : indent) + "}"
        }
    }

    static func quote(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// 某个位置所在那一行开头的空白，以及这个位置前面是不是只有空白（是不是这一行的第一个东西）
    static func lineIndent(_ b: [UInt8], at pos: Int) -> (indent: String, first: Bool) {
        var start = pos
        while start > 0, b[start - 1] != 0x0A { start -= 1 }
        var end = start
        while end < b.count, b[end] == 0x20 || b[end] == 0x09 { end += 1 }
        return (String(decoding: b[start..<end], as: UTF8.self), end >= pos)
    }

    /// 文件用几个空格缩进：看最外层第一个键比 { 那一行多缩进了多少，看不出来就两个空格
    static func indentUnit(_ b: [UInt8]) -> String? {
        guard let root = try? JSONSpans.parse(b) else { return "  " }
        guard b.contains(0x0A) else { return nil }   // 整个文件写在一行里：我们也写成一行
        guard let first = root.members?.first else { return "  " }
        let outer = lineIndent(b, at: root.start).indent
        let (inner, isFirst) = lineIndent(b, at: first.keyStart)
        guard isFirst, inner.count > outer.count, inner.hasPrefix(outer) else { return "  " }
        return String(inner.dropFirst(outer.count))
    }

    static func append(element v: Value, to array: JSONSpans.Node, in b: [UInt8]) -> [UInt8] {
        let starts = array.elements?.map(\.start) ?? []
        let ends = array.elements?.map(\.end) ?? []
        return append({ indent, unit in render(v, indent: indent, unit: unit) }, starts: starts, ends: ends, container: array, in: b)
    }

    static func append(member key: String, value v: Value, to object: JSONSpans.Node, in b: [UInt8]) -> [UInt8] {
        let starts = object.members?.map(\.keyStart) ?? []
        let ends = object.members?.map(\.value.end) ?? []
        return append({ indent, unit in quote(key) + ": " + render(v, indent: indent, unit: unit) },
                      starts: starts, ends: ends, container: object, in: b)
    }

    /// 在容器的最后一项后面接上一项：跟着最后一项的缩进写；容器是空的就按容器那一行的缩进再多一级
    private static func append(_ text: (String, String?) -> String, starts: [Int], ends: [Int], container: JSONSpans.Node,
                               in b: [UInt8]) -> [UInt8] {
        var out = b
        let unit = indentUnit(b)
        if let lastStart = starts.last, let lastEnd = ends.last {
            let (indent, first) = lineIndent(b, at: lastStart)
            let insert = first && unit != nil ? ",\n" + indent + text(indent, unit) : ", " + text("", nil)
            out.insert(contentsOf: Array(insert.utf8), at: lastEnd)
        } else {
            let outer = lineIndent(b, at: container.start).indent
            let inner = (container.start + 1)..<(container.end - 1)
            if let unit {
                let indent = outer + unit
                out.replaceSubrange(inner, with: Array(("\n" + indent + text(indent, unit) + "\n" + outer).utf8))
            } else {
                out.replaceSubrange(inner, with: Array(text("", nil).utf8))
            }
        }
        return out
    }

    // MARK: 改（文件）

    /// 装上（或更新）。返回备份的路径（原来没有这个文件时为 nil）
    @discardableResult
    public static func install(file: String, command: String, events: [String]) throws -> String? {
        let exists = Paths.exists(file)
        let text = exists ? try ManagedEnv.readText(file) : ""
        let updated = try adding(to: text, command: command, events: events, file: file)
        guard updated != text else { return nil }
        let backup = exists ? try ManagedEnv.backup(file) : nil
        try FileManager.default.createDirectory(atPath: Paths.parent(file), withIntermediateDirectories: true)
        try ManagedEnv.writeText(updated, to: file)
        return backup
    }

    /// 拿掉。没有我们的钩子时什么都不写，返回 nil
    @discardableResult
    public static func uninstall(file: String) throws -> String? {
        guard Paths.exists(file) else { return nil }
        let text = try ManagedEnv.readText(file)
        let updated = try removing(from: text, file: file)
        guard updated != text else { return nil }
        let backup = try ManagedEnv.backup(file)
        try ManagedEnv.writeText(updated, to: file)
        return backup
    }
}
