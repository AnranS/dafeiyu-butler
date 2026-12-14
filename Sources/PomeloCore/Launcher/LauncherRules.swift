import Foundation

/// 启动器里的文件搜索（Spotlight）：查询太短时命中太多、拖慢系统，至少要这么长才搜
public enum FileSearchRule {
    public static let minimumCJK = 2
    public static let minimumOther = 3

    /// 含汉字（或其他中日韩文字）时至少 2 个字，否则至少 3 个字符
    public static func minimumLength(for query: String) -> Int {
        query.unicodeScalars.contains(where: isCJK) ? minimumCJK : minimumOther
    }

    public static func shouldSearch(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        return !q.isEmpty && q.count >= minimumLength(for: q)
    }

    static func isCJK(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return true
        default: return false
        }
    }
}

/// “退出所有应用”：哪些应用可以退出。大肥鱼管家自己、访达，以及安全软件、VPN、输入法等受保护的软件
/// （ProtectedSoftware，例如飞连、CorpLink、Defender、微信输入法）永远不退出，也不出现在可退出的列表里
public enum QuitPolicy {
    public static let neverQuit: Set<String> = ["com.apple.finder", "com.apple.loginwindow", "com.apple.dock", "com.apple.systemuiserver"]

    public static func canQuit(bundleID: String?, name: String?, ownBundleID: String) -> Bool {
        let bid = (bundleID ?? "").lowercased()
        let name = name ?? ""
        // 没有 bundle id 也没有名字的进程不认识，不碰
        guard !bid.isEmpty || !name.isEmpty else { return false }
        if bid == ownBundleID.lowercased() || bid == Brand.bundleID.lowercased() || neverQuit.contains(bid) { return false }
        return !ProtectedSoftware.matches(bid) && !ProtectedSoftware.matches(name)
    }
}

/// 粘贴时合成 ⌘V：找出当前键盘布局里打出“v”的键码（Dvorak 等布局和 QWERTY 不一样）
public enum KeyCodeLookup {
    /// 美式键盘上 V 的键码（kVK_ANSI_V）
    public static let ansiV: UInt16 = 9

    /// translate(键码, 是否按着 ⌘) 返回这个键打出的字符（查不到为 nil）。
    /// 先找按着 ⌘ 时打出目标字符的键（“Dvorak – QWERTY ⌘”这类布局按 ⌘ 时换回 QWERTY），再找不按 ⌘ 的，都没有就用 fallback
    public static func keyCode(for character: Character, fallback: UInt16 = ansiV,
                               translate: (UInt16, Bool) -> String?) -> UInt16 {
        let target = String(character).lowercased()
        for command in [true, false] {
            for code in UInt16(0)..<128 where translate(code, command)?.lowercased() == target {
                return code
            }
        }
        return fallback
    }
}
