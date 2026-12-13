import Foundation

/// 界面语言：简体中文（源语言，代码里直接写中文）和 English（Resources/Localization/en.lproj/Localizable.strings，
/// 以中文原文为 key）。
///
/// - App 里：SwiftUI 的 Text("中文") 等字面量由系统按 Bundle.main 的首选语言自动翻译；
///   其他字符串（模型里的标题、提示、AppKit 弹窗）用 `L("中文")`。两者用同一份 Localizable.strings。
/// - 设置 › 通用 › 语言：写 App 自己的 AppleLanguages（跟随系统时删掉），重新打开后生效——和系统设置里
///   “App 语言”是同一个机制，菜单栏、系统弹窗也会一起切换。
/// - 命令行工具读同一个设置；也可以用环境变量 DAFEIYU_LANG=en / zh-Hans 临时指定。
public enum L10n {
    public enum Choice: String, CaseIterable, Sendable {
        case system, zhHans = "zh-Hans", en
    }

    static let supported = ["zh-Hans", "en"]

    /// App 的偏好设置。在 App 进程里 UserDefaults(suiteName: 自己的 bundle id) 会返回 nil，只能用 .standard
    static var appDefaults: UserDefaults? {
        Bundle.main.bundleIdentifier == Brand.bundleID ? .standard : UserDefaults(suiteName: Brand.bundleID)
    }

    /// 设置里选的语言（App 自己的 AppleLanguages）
    public static var choice: Choice {
        guard let langs = appDefaults?.persistentDomain(forName: Brand.bundleID)?["AppleLanguages"] as? [String],
              let first = langs.first else { return .system }
        return first.hasPrefix("en") ? .en : first.hasPrefix("zh") ? .zhHans : .system
    }

    /// 修改语言设置（重新打开后生效）
    public static func setChoice(_ c: Choice) {
        let d = appDefaults
        switch c {
        case .system: d?.removeObject(forKey: "AppleLanguages")
        case .zhHans: d?.set(["zh-Hans"], forKey: "AppleLanguages")
        case .en: d?.set(["en"], forKey: "AppleLanguages")
        }
    }

    /// 选了某个设置后实际会用的语言（“跟随系统”时看系统的语言顺序），用来判断要不要重新打开
    public static func effectiveLanguage(for c: Choice) -> String {
        switch c {
        case .zhHans: return "zh-Hans"
        case .en: return "en"
        case .system:
            let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
            let pick = Bundle.preferredLocalizations(from: supported, forPreferences: global ?? Locale.preferredLanguages).first
            return pick?.hasPrefix("en") == true ? "en" : "zh-Hans"
        }
    }

    /// 2.0 之前只有中文界面：老用户升级后固定为中文（系统语言是英文也不会突然变成英文），可以在设置里改；
    /// 新安装的跟随系统。只在正式 App 里、最早的时机调用一次（之后才会确定界面语言）
    public static func keepChineseForUpgradedUsers() {
        guard let id = Bundle.main.bundleIdentifier, id == Brand.bundleID else { return }
        let d = UserDefaults.standard
        let flag = "languageDefaultApplied"
        guard d.object(forKey: flag) == nil else { return }
        let domain = d.persistentDomain(forName: id) ?? [:]
        let upgraded = domain.keys.contains { !$0.hasPrefix("NS") && !$0.hasPrefix("Apple") }
        if upgraded && domain["AppleLanguages"] == nil { d.set(["zh-Hans"], forKey: "AppleLanguages") }
        d.set(true, forKey: flag)
    }

    /// 当前进程实际使用的语言
    public static let language: String = resolve()
    /// 英文界面（只有找得到英文翻译时才算：开发时的 .build 和单元测试里始终是中文）
    public static var isEnglish: Bool { language == "en" && !table.isEmpty }

    static func resolve() -> String {
        if let env = ProcessInfo.processInfo.environment["DAFEIYU_LANG"], !env.isEmpty {
            return env.lowercased().hasPrefix("en") ? "en" : "zh-Hans"
        }
        // App 本身：和 SwiftUI 查 Text 翻译时用的语言保持一致
        if Bundle.main.bundleURL.pathExtension == "app", let first = Bundle.main.preferredLocalizations.first {
            return first.hasPrefix("en") ? "en" : "zh-Hans"
        }
        // 命令行工具：App 的语言设置，没有就跟随系统（UserDefaults 会回落到全局的 AppleLanguages）
        let prefs = appDefaults?.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages
        let pick = Bundle.preferredLocalizations(from: supported, forPreferences: prefs).first ?? "zh-Hans"
        return pick.hasPrefix("en") ? "en" : "zh-Hans"
    }

    /// 英文翻译表（中文界面时为空）
    static let table: [String: String] = {
        guard language == "en",
              let path = Brand.appBundle?.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: "en"),
              let dict = NSDictionary(contentsOfFile: path) as? [String: String] else { return [:] }
        return dict
    }()

    /// 按原文查翻译；没有翻译时返回原文
    public static func lookup(_ key: String) -> String { table[key] ?? key }

    /// 把几句（已翻译的）话连起来：中文直接相连，英文句子之间要空格；空的部分跳过
    public static func sentences(_ parts: String...) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: isEnglish ? " " : "")
    }
}

/// `L("已释放 \(size)")`：插值部分在 key 里写成 %@（翻译里可以用 %1$@、%2$@ 调整顺序）
public struct L10nKey: ExpressibleByStringInterpolation, Sendable {
    public let key: String
    public let args: [String]

    public init(stringLiteral value: String) {
        key = value
        args = []
    }

    public init(stringInterpolation: Interpolation) {
        key = stringInterpolation.key
        args = stringInterpolation.args
    }

    public struct Interpolation: StringInterpolationProtocol {
        var key = ""
        var args: [String] = []
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public mutating func appendLiteral(_ literal: String) { key += literal.replacingOccurrences(of: "%", with: "%%") }
        public mutating func appendInterpolation<T>(_ value: T) {
            key += "%@"
            args.append("\(value)")
        }
    }
}

/// 只把原文标记为“要翻译”（提取翻译时会收进去），返回原文本身。用于会被保存下来的文字：
/// 存中文原文，显示时再用 `L10n.lookup` 翻译，这样切换语言后旧记录也能正确显示
public func LKey(_ key: String) -> String { key }

/// 本地化：中文原文作 key，英文界面时查 en.lproj/Localizable.strings
public func L(_ k: L10nKey) -> String { k.resolved(with: L10n.lookup) }

extension L10nKey {
    /// 查到译文（或原文）后把插值填进去；没有插值时原样返回，不做格式化
    func resolved(with lookup: (String) -> String) -> String {
        let format = lookup(key)
        if args.isEmpty { return format }
        return String(format: format, arguments: args.map { $0 as NSString })
    }
}
