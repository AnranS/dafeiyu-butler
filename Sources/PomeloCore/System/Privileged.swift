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
        var lines: [String] = []
        for (i, cmd) in commands.enumerated() {
            let quoted = cmd.map(Shell.quote).joined(separator: " ")
            lines.append("{ \(quoted) ; } >/dev/null 2>&1 || echo \(failMarker)\(i)")
        }
        let script = lines.joined(separator: "\n")
        let apple = "do shell script \(appleScriptString(script)) with administrator privileges with prompt \(appleScriptString(prompt))"
        let r = Shell.run("/usr/bin/osascript", ["-e", apple], timeout: 1800)
        if r.status != 0 {
            let cancelled = r.stderr.contains("-128") || r.stderr.lowercased().contains("cancel")
            return Outcome(cancelled: cancelled, failedIndexes: Set(commands.indices), output: r.stderr)
        }
        var failed = Set<Int>()
        for line in r.stdout.split(whereSeparator: \.isNewline) {
            if line.hasPrefix(failMarker), let i = Int(line.dropFirst(failMarker.count)) { failed.insert(i) }
        }
        return Outcome(cancelled: false, failedIndexes: failed, output: r.stdout)
    }

    /// 生成删除目标的管理员命令。无法完整表达目标规则时返回空数组（调用方应记为失败、不删除）。
    ///
    /// - 直接删除用 `find -xdev ... -delete`：不跨设备；也不像 root 身份的 `rm -rf` 那样会清除文件的“已锁定”标记。
    /// - 移到废纸篓用 `mv -n`：目标重名时绝不覆盖。
    public static func commands(for target: CleanTarget, method: RemovalMethod) -> [[String]] {
        guard target.excluded.isEmpty else { return [] }
        let days = target.olderThanDays.flatMap { $0 > 0 ? $0 : nil }
        switch method {
        case .trash:
            // 移动只能整体进行：不支持“只清空内容”或按时间过滤
            guard target.mode == .item, days == nil else { return [] }
            let dest = Paths.join(Paths.home, ".Trash", reserveTrashName(for: target.path))
            return [["/bin/mv", "-n", target.path, dest]]
        case .permanent:
            switch (target.mode, days) {
            case (.item, nil):
                return [["/usr/bin/find", target.path, "-xdev", "-delete"]]
            case (.contents, nil):
                return [["/usr/bin/find", target.path, "-xdev", "-mindepth", "1", "-delete"]]
            case (.item, let d?):
                return [["/usr/bin/find", target.path, "-xdev", "-type", "f", "-mtime", "+\(d)", "-delete"]]
            case (.contents, let d?):
                return [["/usr/bin/find", target.path, "-xdev", "-mindepth", "1", "-type", "f", "-mtime", "+\(d)", "-delete"]]
            }
        }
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
