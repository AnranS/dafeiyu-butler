import Foundation

/// 启动器索引应用时读取的各种名字：
/// - 系统应用把各语言的名字放在 Contents/Resources/InfoPlist.loctable（一个 plist：语言 → {键: 名字}），
///   而不是 xx.lproj/InfoPlist.strings，例如“计算器”只在 loctable 的 zh_CN 里；
/// - Info.plist 的 CFBundleAlternateNames（“系统偏好设置”“iCal”这类旧名字），里面也可能是要再查一次本地化的键（ALTERNATE_NAME_1）；
/// - 系统设置的各个面板（/System/Library/ExtensionKit/Extensions 里 com.apple.Settings.extension.ui 的扩展）。
public enum AppNames {
    static let nameKeys = ["CFBundleDisplayName", "CFBundleName"]
    public static let settingsExtensionPoint = "com.apple.Settings.extension.ui"

    /// 语言代码：“zh_CN”“zh-Hans”“zh-Hant-TW” → zh，“en_GB” → en，“pt-BR” → pt
    public static func languageCode(_ locale: String) -> String {
        let s = locale.replacingOccurrences(of: "_", with: "-").lowercased()
        return String(s.split(separator: "-").first ?? Substring(s))
    }

    /// 要读的语言：英文、中文，再加上系统设置里的首选语言
    public static func wantedLanguages(preferred: [String]) -> Set<String> {
        Set(["en", "zh"] + preferred.map(languageCode)).subtracting([""])
    }

    /// Info.plist 的 CFBundleAlternateNames：分成直接能用的名字和需要再查本地化的键（全大写加下划线，如 ALTERNATE_NAME_1）
    public static func alternateNames(_ info: [String: Any]) -> (names: [String], keys: [String]) {
        let list: [String]
        if let a = info["CFBundleAlternateNames"] as? [String] { list = a }
        else if let s = info["CFBundleAlternateNames"] as? String { list = [s] }
        else { list = [] }
        var names: [String] = [], keys: [String] = []
        for v in list where !v.isEmpty {
            if isLocalizationKey(v) { keys.append(v) } else { names.append(v) }
        }
        return (names, keys)
    }

    static func isLocalizationKey(_ s: String) -> Bool {
        s.contains("_") && s.allSatisfy { $0.isUppercase || $0.isNumber || $0 == "_" }
    }

    /// 一种语言的本地化表（InfoPlist.strings 或 loctable 里的一项）里的名字
    public static func names(inStrings dict: [String: Any], alternateKeys: [String] = []) -> [String] {
        var out: [String] = []
        for k in nameKeys + alternateKeys {
            if let v = dict[k] as? String, !v.isEmpty { out.append(v) }
        }
        // loctable 里的 CFBundleAlternateNames 是本地化后的旧名字（字符串或数组）
        if let v = dict["CFBundleAlternateNames"] as? String, !v.isEmpty { out.append(v) }
        if let a = dict["CFBundleAlternateNames"] as? [String] { out += a.filter { !$0.isEmpty } }
        return out
    }

    /// InfoPlist.loctable：只取想要的语言；语言按代码排序，结果去重前的顺序稳定
    public static func loctableNames(_ table: [String: Any], languages: Set<String>, alternateKeys: [String] = []) -> [String] {
        var out: [String] = []
        for locale in table.keys.sorted() where languages.contains(languageCode(locale)) {
            guard let dict = table[locale] as? [String: Any] else { continue }   // LocProvenance 之类的元数据不是名字表
            out += names(inStrings: dict, alternateKeys: alternateKeys)
        }
        return out
    }

    /// 去掉空的和重复的（不分大小写），保持顺序
    public static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// 像代码里的标识符而不是给人看的名字（系统设置面板的 CFBundleName 常是“PowerPreferences”“DateAndTime Extension”）
    public static func looksLikeIdentifier(_ s: String) -> Bool {
        if s.hasSuffix(" Extension") { return true }
        guard !s.contains(where: { $0.isWhitespace }) else { return false }
        if s.contains("_") { return true }
        // 不带空格的驼峰：LoginItems、WiFiSettings（全大写的 VPN、首字母小写的 iCloud 不算）
        guard let first = s.first, first.isUppercase else { return false }
        var prevLower = false
        for ch in s {
            if ch.isUppercase && prevLower { return true }
            prevLower = ch.isLowercase
        }
        return false
    }

    /// 系统设置面板：扩展的 Info.plist（和 InfoPlist.loctable）→ bundle id 和名字。
    /// 不是设置面板、不允许用 x-apple.systempreferences: 打开、或者没有像样的名字时返回 nil
    public static func settingsPane(info: [String: Any], loctable: [String: Any]?, languages: Set<String>,
                                    extraNames: [String] = []) -> (bundleID: String, names: [String])? {
        guard let bid = info["CFBundleIdentifier"] as? String, !bid.isEmpty,
              let attrs = info["EXAppExtensionAttributes"] as? [String: Any],
              attrs["EXExtensionPointIdentifier"] as? String == settingsExtensionPoint else { return nil }
        let settings = attrs["SettingsExtensionAttributes"] as? [String: Any]
        guard (settings?["allowsXAppleSystemPreferencesURLScheme"] as? Bool) == true else { return nil }
        var all = loctable.map { loctableNames($0, languages: languages) } ?? []
        all += names(inStrings: info)
        all += extraNames
        let names = unique(all.filter { !looksLikeIdentifier($0) })
        return names.isEmpty ? nil : (bid, names)
    }

    /// 打开某个设置面板的链接
    public static func settingsURL(bundleID: String) -> URL? {
        URL(string: "x-apple.systempreferences:" + bundleID)
    }
}
