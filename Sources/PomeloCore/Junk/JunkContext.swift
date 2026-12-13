import Foundation

/// 规则运行时需要的环境信息。
public final class JunkContext: @unchecked Sendable {
    public let catalog: AppCatalog
    public let ignoredPaths: [String]
    public let hasFullDiskAccess: Bool
    public let tempDir: String
    public let home = Paths.home
    public let uid = getuid()
    public let ownBundleID: String

    public init(catalog: AppCatalog, ignoredPaths: [String] = [], hasFullDiskAccess: Bool,
                ownBundleID: String = Bundle.main.bundleIdentifier ?? Brand.bundleID) {
        self.catalog = catalog
        // 规范化为真实路径，避免 /var 与 /private/var 这类写法差异让忽略规则失效
        self.ignoredPaths = ignoredPaths.map { p in
            let e = Paths.expand(p)
            return Paths.realpath(e) ?? e
        }
        self.hasFullDiskAccess = hasFullDiskAccess
        let tmp = NSTemporaryDirectory()
        self.tempDir = Paths.realpath(tmp) ?? tmp
        self.ownBundleID = ownBundleID
    }

    public func lib(_ sub: String) -> String { Paths.lib(sub) }
    public func home(_ sub: String) -> String { Paths.join(home, sub) }

    /// 展开 ~ 和通配符，只返回存在的路径。
    public func existing(_ patterns: [String]) -> [String] {
        var out: [String] = []
        for p in patterns {
            let e = Paths.expand(p)
            if e.contains("*") || e.contains("?") || e.contains("{") || e.contains("[") {
                out.append(contentsOf: Paths.glob(e))
            } else if Paths.exists(e) && !Paths.hasSymlinkAncestor(e) {
                out.append(e)
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// 生成“清空目录内容”的目标列表（不存在的会被过滤）。
    public func contents(_ patterns: [String], olderThanDays: Int? = nil) -> [CleanTarget] {
        existing(patterns).filter { Paths.isDirectory($0) }.map {
            CleanTarget(path: $0, mode: .contents, olderThanDays: olderThanDays)
        }
    }

    /// 生成“删除路径本身”的目标列表。
    public func items(_ patterns: [String], olderThanDays: Int? = nil) -> [CleanTarget] {
        existing(patterns).map { CleanTarget(path: $0, mode: .item, olderThanDays: olderThanDays) }
    }

    /// 应用名：优先已安装应用的本地化名称。
    public func appName(bundleID: String) -> String? {
        catalog.displayName(forBundleID: bundleID)
    }

    /// 根据 bundle id 判断所属类别。
    public func category(forBundleID bid: String) -> JunkCategory? {
        let b = bid.lowercased()
        if KnownApps.chatBundlePrefixes.contains(where: { b.hasPrefix($0) }) { return .chat }
        if KnownApps.browserBundlePrefixes.contains(where: { b.hasPrefix($0) }) { return .browser }
        if KnownApps.devBundlePrefixes.contains(where: { b.hasPrefix($0) }) { return .developer }
        return nil
    }
}

/// 常见应用的数据目录（Application Support 下的文件夹名）→ 应用信息。
public struct KnownApp: Sendable {
    public let name: String
    public let bundleIDs: [String]
    public let category: JunkCategory
}

public enum KnownApps {
    /// key 为 ~/Library/Application Support 下的“归属目录”（厂商目录会带第二级，如 Google/Chrome）
    public static let byOwner: [String: KnownApp] = [
        "Google/Chrome": .init(name: "Google Chrome", bundleIDs: ["com.google.Chrome"], category: .browser),
        "Google/Chrome Beta": .init(name: "Chrome Beta", bundleIDs: ["com.google.Chrome.beta"], category: .browser),
        "Google/Chrome Dev": .init(name: "Chrome Dev", bundleIDs: ["com.google.Chrome.dev"], category: .browser),
        "Google/Chrome Canary": .init(name: "Chrome Canary", bundleIDs: ["com.google.Chrome.canary"], category: .browser),
        "Google/Chrome for Testing": .init(name: "Chrome for Testing", bundleIDs: ["com.google.chrome.for.testing"], category: .developer),
        "Microsoft Edge": .init(name: "Microsoft Edge", bundleIDs: ["com.microsoft.edgemac"], category: .browser),
        "Microsoft Edge Beta": .init(name: "Edge Beta", bundleIDs: ["com.microsoft.edgemac.Beta"], category: .browser),
        "Microsoft Edge Dev": .init(name: "Edge Dev", bundleIDs: ["com.microsoft.edgemac.Dev"], category: .browser),
        "BraveSoftware/Brave-Browser": .init(name: "Brave", bundleIDs: ["com.brave.Browser"], category: .browser),
        "Arc": .init(name: "Arc", bundleIDs: ["company.thebrowser.Browser"], category: .browser),
        "Dia": .init(name: "Dia", bundleIDs: ["company.thebrowser.dia"], category: .browser),
        "Vivaldi": .init(name: "Vivaldi", bundleIDs: ["com.vivaldi.Vivaldi"], category: .browser),
        "com.operasoftware.Opera": .init(name: "Opera", bundleIDs: ["com.operasoftware.Opera"], category: .browser),
        "Chromium": .init(name: "Chromium", bundleIDs: ["org.chromium.Chromium"], category: .browser),
        "Comet": .init(name: "Comet", bundleIDs: ["ai.perplexity.comet"], category: .browser),
        "LarkShell": .init(name: L("飞书"), bundleIDs: ["com.electron.lark"], category: .chat),
        "Feishu": .init(name: L("飞书"), bundleIDs: ["com.bytedance.feishu"], category: .chat),
        "Slack": .init(name: "Slack", bundleIDs: ["com.tinyspeck.slackmacgap"], category: .chat),
        "discord": .init(name: "Discord", bundleIDs: ["com.hnc.Discord"], category: .chat),
        "Microsoft/Teams": .init(name: "Microsoft Teams", bundleIDs: ["com.microsoft.teams2", "com.microsoft.teams"], category: .chat),
        "Microsoft Teams": .init(name: "Microsoft Teams", bundleIDs: ["com.microsoft.teams"], category: .chat),
        "Telegram Desktop": .init(name: "Telegram", bundleIDs: ["com.tdesktop.Telegram"], category: .chat),
        "DingTalkMac": .init(name: L("钉钉"), bundleIDs: ["com.alibaba.DingTalkMac"], category: .chat),
        "Code": .init(name: "Visual Studio Code", bundleIDs: ["com.microsoft.VSCode"], category: .developer),
        "Code - Insiders": .init(name: "VS Code Insiders", bundleIDs: ["com.microsoft.VSCodeInsiders"], category: .developer),
        "Cursor": .init(name: "Cursor", bundleIDs: ["com.todesktop.230313mzl4w4u92"], category: .developer),
        "Windsurf": .init(name: "Windsurf", bundleIDs: ["com.exafunction.windsurf"], category: .developer),
        "Trae": .init(name: "Trae", bundleIDs: ["com.trae.app"], category: .developer),
        "Trae CN": .init(name: "Trae CN", bundleIDs: ["cn.trae.app"], category: .developer),
        "VSCodium": .init(name: "VSCodium", bundleIDs: ["com.vscodium"], category: .developer),
        "Kiro": .init(name: "Kiro", bundleIDs: [], category: .developer),
        "Antigravity": .init(name: "Antigravity", bundleIDs: ["com.google.antigravity"], category: .developer),
        "微信开发者工具": .init(name: L("微信开发者工具"), bundleIDs: [], category: .developer),   // 实际 bundle id 为通用的 com.github.Electron
        "Postman": .init(name: "Postman", bundleIDs: ["com.postmanlabs.mac"], category: .developer),
        "Notion": .init(name: "Notion", bundleIDs: ["notion.id"], category: .appCache),
        "Figma": .init(name: "Figma", bundleIDs: ["com.figma.Desktop"], category: .appCache),
        "Doubao": .init(name: L("豆包"), bundleIDs: ["com.bot.pc.doubao"], category: .appCache),
    ]

    /// 应用在主目录下的点目录（卸载时作为“很可能”的残留，默认不勾选）
    public static let dotFolders: [String: [String]] = [
        "com.microsoft.vscode": [".vscode"],
        "com.microsoft.vscodeinsiders": [".vscode-insiders"],
        "com.todesktop.230313mzl4w4u92": [".cursor"],
        "com.exafunction.windsurf": [".windsurf", ".codeium"],
        "com.docker.docker": [".docker"],
    ]

    /// Application Support 下的“厂商目录”，其下第二级才是具体应用
    public static let vendorDirectories: Set<String> = [
        "Google", "Microsoft", "BraveSoftware", "JetBrains", "Tencent", "Mozilla", "Adobe",
        "Yandex", "Opera Software", "Epic", "Unity", "Autodesk", "ByteDance", "Alibaba",
    ]

    public static let chatBundlePrefixes = [
        "com.tencent.xinwechat", "com.tencent.qq", "com.tencent.weworkmac", "com.alibaba.dingtalkmac",
        "com.electron.lark", "com.bytedance.lark", "com.bytedance.feishu", "com.tinyspeck.slackmacgap",
        "com.hnc.discord", "com.microsoft.teams", "ru.keepcoder.telegram", "org.telegram.",
        "com.tdesktop.telegram", "net.whatsapp.whatsapp", "desktop.whatsapp", "jp.naver.line.mac",
        "com.skype.skype", "us.zoom.xos", "com.tencent.meeting",
    ]

    public static let browserBundlePrefixes = [
        "com.google.chrome", "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser.",
        "com.vivaldi.vivaldi", "com.operasoftware.", "org.mozilla.", "org.chromium.chromium",
        "com.apple.safari", "ai.perplexity.comet",
    ]

    public static let devBundlePrefixes = [
        "com.apple.dt.", "com.microsoft.vscode", "com.todesktop.230313mzl4w4u92", "com.jetbrains.",
        "com.google.android.studio", "com.postmanlabs.", "com.docker.", "dev.warp.", "com.googlecode.iterm2",
        "com.exafunction.windsurf", "com.vscodium", "com.github.githubclient", "com.sublimetext.",
        "com.panic.nova", "com.google.antigravity", "cn.trae.app", "com.trae.app",
    ]

    public static func ownerKey(forRelativePath rel: String) -> String {
        let comps = rel.split(separator: "/").map(String.init)
        guard let first = comps.first else { return rel }
        if vendorDirectories.contains(first), comps.count >= 2 { return first + "/" + comps[1] }
        return first
    }
}
