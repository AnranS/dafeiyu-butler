import Foundation

/// 产品名称、命令行和数据目录。2.0 起叫“大肥鱼管家”（Dafeiyu），之前叫 Pomelo 柚子清理。
/// bundle id 沿用改名前的 app.pomelo.cleaner：这样“完全磁盘访问权限”“辅助功能”等授权和所有设置都不用重来。
public enum Brand {
    /// 中文名（界面语言是英文时显示 englishName）
    public static let chineseName = "大肥鱼管家"  // l10n:keep
    public static let englishName = "Dafeiyu"
    /// 命令行工具，在 App 里的位置是 Contents/Helpers/dafeiyu
    public static let cliName = "dafeiyu"
    public static let urlScheme = "dafeiyu"
    /// 改名前的链接 pomelo://… 继续可用
    public static let legacyURLScheme = "pomelo"
    public static let bundleID = "app.pomelo.cleaner"
    /// MCP 服务器在各 AI 工具配置里的名字
    public static let mcpServerName = "dafeiyu"
    public static let legacyMCPServerName = "pomelo"

    /// 当前界面语言下的名字
    public static var name: String { L10n.isEnglish ? englishName : chineseName }
    /// 另一种语言的名字（侧边栏标题下面那一行）
    public static var otherName: String { L10n.isEnglish ? chineseName : englishName }

    /// ~/Library/Application Support/Dafeiyu：清理记录、剪贴板历史、项目缓存、脚本命令、配置文件备份。
    /// 第一次用到时把改名前的 …/Pomelo 整个搬过来（同一个卷上的重命名，原子操作）。
    public static let supportDirectory: String = isTesting
        ? Paths.join(NSTemporaryDirectory(), "dafeiyu-tests/Application Support")
        : migrated(Paths.lib("Application Support/Pomelo"), to: Paths.lib("Application Support/Dafeiyu"))
    /// ~/Library/Caches/Dafeiyu：下载的安装包、临时脚本（缓存，不用搬）
    public static var cacheDirectory: String {
        isTesting ? Paths.join(NSTemporaryDirectory(), "dafeiyu-tests/Caches") : Paths.lib("Caches/Dafeiyu")
    }

    /// 单元测试里不碰真实的数据目录（备份、项目缓存都写到临时目录）
    static let isTesting = NSClassFromString("XCTestCase") != nil

    public static func support(_ sub: String) -> String { Paths.join(supportDirectory, sub) }
    public static func cache(_ sub: String) -> String { Paths.join(cacheDirectory, sub) }

    static func migrated(_ old: String, to new: String) -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old) else { return new }
        if !fm.fileExists(atPath: new) {
            try? fm.moveItem(atPath: old, toPath: new)
            return new
        }
        // 两边都有（比如改名前的版本还开着，又写了一些）：新目录里没有的搬过去，同名的以新目录为准；
        // 搬空了才删旧目录，不会删掉任何文件
        for name in (try? fm.contentsOfDirectory(atPath: old)) ?? [] where !fm.fileExists(atPath: Paths.join(new, name)) {
            try? fm.moveItem(atPath: Paths.join(old, name), toPath: Paths.join(new, name))
        }
        if (try? fm.contentsOfDirectory(atPath: old))?.isEmpty == true { try? fm.removeItem(atPath: old) }
        return new
    }

    /// 所在的 App（命令行工具在 Contents/Helpers 里，Bundle.main 不是 App 本身）。开发时（.build 里）为 nil
    public static let appBundle: Bundle? = {
        if Bundle.main.bundleURL.pathExtension == "app" { return Bundle.main }
        var url = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
        while url.path != "/" {
            url.deleteLastPathComponent()
            if url.pathExtension == "app" { return Bundle(url: url) }
        }
        return nil
    }()

    public static var version: String {
        (appBundle ?? Bundle.main).infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    /// 命令行工具的路径：App 里是 Contents/Helpers/dafeiyu，开发时和 App 的可执行文件放在一起
    public static var cliPath: String {
        if let app = appBundle { return app.bundleURL.appendingPathComponent("Contents/Helpers/\(cliName)").path }
        return (Bundle.main.executableURL?.deletingLastPathComponent() ?? Bundle.main.bundleURL).appendingPathComponent(cliName).path
    }
}
