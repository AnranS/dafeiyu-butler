import AppKit
import Foundation

enum AppRules {
    // MARK: - 聊天与办公软件（显式规则，路径来自实测）

    static func chat(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        func add(_ id: String, _ title: String, _ detail: String, _ icon: IconHint, _ targets: [CleanTarget],
                 _ safety: Safety, note: String? = nil, bids: [String], group: String? = nil, trash: Bool? = nil) {
            guard !targets.isEmpty else { return }
            items.append(JunkItem(id: id, category: .chat, title: title, detail: detail, icon: icon, targets: targets,
                                  safety: safety, note: note, bundleIDs: bids, preferTrash: trash, groupKey: group))
        }

        // 飞书 / Lark（含沙盒版）：数据库、Cookies、Local Storage 等一律不碰
        let larkBids = ["com.electron.lark"]
        let larkIcon: IconHint = .app("com.electron.lark")
        let larkBases = ["LarkShell", "LarkInternational", "Feishu"].map { ctx.lib("Application Support/\($0)") }
            + [ctx.lib("Containers/com.bytedance.macos.feishu/Data/Library/Application Support/LarkShell")]
        for base in larkBases where Paths.isDirectory(base) {
            add("chat.lark.images.\(base)", L("飞书 图片与表情缓存"), L("聊天中的图片、表情、头像缩略图，会按需重新下载"), larkIcon,
                ctx.contents(["\(base)/sdk_storage/*/resources/{images,stickers,avatars,reaction,temp}"]), .safe,
                bids: larkBids, group: "app.LarkShell.images")
            add("chat.lark.logs.\(base)", L("飞书 日志"), L("运行日志（保留最近 1 天）"), larkIcon,
                ctx.contents(["\(base)/sdk_storage/log"], olderThanDays: 1), .safe, bids: larkBids, group: "app.LarkShell.logs")
            add("chat.lark.update.\(base)", L("飞书 更新包残留"), L("下载过的升级安装包"), larkIcon,
                ctx.contents(["\(base)/update/update_downloading"], olderThanDays: 3), .safe, bids: larkBids, group: "app.LarkShell.cache")
        }
        add("chat.lark.cache", L("飞书 缓存"), L("应用缓存与内置浏览器缓存"), larkIcon,
            ctx.contents(["~/Library/Caches/LarkShell", "~/Library/Caches/LarkInternational", "~/Library/Caches/com.electron.lark",
                          "~/Library/Caches/com.electron.lark.helper", "~/Library/Caches/com.feishu.*",
                          "~/Library/Containers/com.bytedance.macos.feishu/Data/Library/Caches"]),
            .safe, bids: larkBids, group: "app.LarkShell.cache")

        // 微信 4.x：服务器只保留聊天媒体约 5 天，本地图片视频往往是唯一副本 → 按个人数据处理
        let wx = ctx.lib("Containers/com.tencent.xinWeChat/Data")
        let wxBids = ["com.tencent.xinWeChat"]
        let wxIcon: IconHint = .app("com.tencent.xinWeChat")
        let wxAccounts = Paths.glob("\(wx)/Documents/xwechat_files/*").filter {
            Paths.isDirectory($0) && !["all_users", "Backup"].contains(Paths.name($0))
        }
        add("chat.wechat.cache", L("微信 缓存"), L("应用缓存、更新包残留、小程序与内置浏览器缓存"), wxIcon,
            ctx.contents(["~/Library/Caches/com.tencent.xinWeChat", "\(wx)/Library/Caches", "\(wx)/.wxapplet/WMPF",
                          "\(wx)/Documents/app_data/radium/web/profiles/*/{Cache,Code Cache,GPUCache}",
                          "\(wx)/Documents/app_data/radium/web/profiles/*/Service Worker/CacheStorage"]),
            .safe, bids: wxBids, group: "app.wechat.cache")
        add("chat.wechat.logs", L("微信 日志"), "app_data/log", wxIcon,
            ctx.contents(["\(wx)/Documents/app_data/log"], olderThanDays: 1), .safe, bids: wxBids)
        add("chat.wechat.thumbs", L("微信 图片缓存"), L("xwechat_files/*/cache（按月份存放的缩略图等）"), wxIcon,
            wxAccounts.flatMap { ctx.contents(["\($0)/cache"]) }, .caution,
            note: L("大部分可重新生成，但部分较早的缩略图可能无法再加载"), bids: wxBids)
        add("chat.wechat.images", L("微信 聊天图片"), "msg/attach", wxIcon,
            wxAccounts.flatMap { ctx.contents(["\($0)/msg/attach"]) }, .risky,
            note: L("微信服务器只保留聊天图片约 5 天，删除后较早的图片通常无法再查看"), bids: wxBids, trash: true)
        add("chat.wechat.videos", L("微信 聊天视频"), "msg/video", wxIcon,
            wxAccounts.flatMap { ctx.contents(["\($0)/msg/video"]) }, .risky,
            note: L("微信服务器只保留聊天视频约 5 天，删除后较早的视频通常无法再查看"), bids: wxBids, trash: true)
        add("chat.wechat.files", L("微信 聊天文件"), L("msg/file（收到的文档、压缩包等）"), wxIcon,
            wxAccounts.flatMap { ctx.contents(["\($0)/msg/file"]) }, .risky,
            note: L("这些是收到的文件本身，请确认已另存需要的文件"), bids: wxBids, trash: true)
        add("chat.wechat.v3", L("微信（旧版）聊天图片、视频与文件"), L("微信 3.x 的 MessageTemp"), wxIcon,
            ctx.contents(["\(wx)/Library/Application Support/com.tencent.xinWeChat/*/*/Message/MessageTemp"]), .risky,
            note: L("升级到微信 4 后通常不再使用，但其中仍是聊天图片与文件"), bids: wxBids, trash: true)

        // QQ
        let qqData = ctx.lib("Containers/com.tencent.qq/Data")
        let qq = "\(qqData)/Library/Application Support/QQ"
        let qqBids = ["com.tencent.qq"]
        let qqIcon: IconHint = .app("com.tencent.qq")
        add("chat.qq.cache", L("QQ 缓存"), L("应用与内置浏览器缓存、日志"), qqIcon,
            ctx.contents(["~/Library/Caches/com.tencent.qq", "\(qq)/Cache", "\(qq)/Code Cache", "\(qq)/nt_qq_*/nt_temp"])
                + ctx.contents(["\(qq)/nt_qq_*/nt_data/log"], olderThanDays: 1),
            .safe, bids: qqBids, group: "app.qq.cache")
        add("chat.qq.containercache", L("QQ 容器缓存"), "Library/Caches", qqIcon,
            ctx.contents(["\(qqData)/Library/Caches"]), .caution,
            note: L("旧版 QQ 会把接收的图片和文件存放在这里"), bids: qqBids)
        add("chat.qq.media", L("QQ 聊天图片与视频"), L("nt_data/Pic、Video、Emoji"), qqIcon,
            ctx.contents(["\(qq)/nt_qq_*/nt_data/{Pic,Video,Ptt,Emoji}"]), .risky,
            note: L("删除后较早的图片、视频可能无法再查看"), bids: qqBids, trash: true)
        add("chat.qq.files", L("QQ 聊天文件"), "nt_data/File", qqIcon,
            ctx.contents(["\(qq)/nt_qq_*/nt_data/File"]), .risky,
            note: L("收到的文件本身，请确认已另存"), bids: qqBids, trash: true)

        // 企业微信：Profiles/*/Caches 里存放的是收到的工作文件，不是缓存
        let ww = ctx.lib("Containers/com.tencent.WeWorkMac/Data")
        let wwBids = ["com.tencent.WeWorkMac"]
        let wwIcon: IconHint = .app("com.tencent.WeWorkMac")
        add("chat.wework.cache", L("企业微信 缓存"), L("应用与内置浏览器缓存、日志"), wwIcon,
            ctx.contents(["~/Library/Caches/com.tencent.WeWorkMac", "\(ww)/Library/Caches",
                          "\(ww)/Documents/cefcache/*/{Cache,Code Cache,GPUCache}",
                          "\(ww)/Documents/cefcache/*/Service Worker/CacheStorage",
                          "\(ww)/Documents/Profiles/*/Caches/{Avatars,Emotions,Emotion}"])
                + ctx.contents(["\(ww)/Library/Application Support/WXWork/Log"], olderThanDays: 1),
            .safe, bids: wwBids, group: "app.wework.cache")
        add("chat.wework.media", L("企业微信 聊天图片与视频"), L("Profiles/*/Caches/Images、Videos"), wwIcon,
            ctx.contents(["\(ww)/Documents/Profiles/*/Caches/{Images,Videos,Video_Thumbnail,Voices}"]), .risky,
            note: L("删除后较早的图片、视频可能无法再查看"), bids: wwBids, trash: true)
        add("chat.wework.files", L("企业微信 聊天文件"), "Profiles/*/Caches/Files", wwIcon,
            ctx.contents(["\(ww)/Documents/Profiles/*/Caches/Files"]), .risky,
            note: L("收到的工作文件本身，请确认已另存"), bids: wwBids, trash: true)

        // 钉钉（DingTalkMac/<id>_v2 与沙盒容器中是聊天数据，不碰）
        let dtIcon: IconHint = .app("com.alibaba.DingTalkMac")
        add("chat.dingtalk.cache", L("钉钉 缓存与日志"), "", dtIcon,
            ctx.contents(["~/Library/Caches/dd.work.exclusive4aliding", "~/Library/Caches/com.alibaba.AliLang.osx"])
                + ctx.contents(["~/Library/Application Support/iDingTalk/log", "~/Library/Application Support/iDingTalk/holmeslogs"], olderThanDays: 1),
            .safe, bids: ["com.alibaba.DingTalkMac"], group: "app.dingtalk.cache")
        add("chat.dingtalk.appcache", L("钉钉 应用缓存"), L("~/Library/Caches/com.alibaba.DingTalkMac 等"), dtIcon,
            ctx.contents(["~/Library/Caches/com.alibaba.DingTalkMac", "~/Library/Caches/DingTalk"]), .caution,
            note: L("可能包含聊天中下载的图片"), bids: ["com.alibaba.DingTalkMac"])

        // Telegram（媒体可从云端重新下载）
        add("chat.telegram.media", L("Telegram 媒体缓存"), L("可从云端重新下载"), .app("ru.keepcoder.Telegram"),
            ctx.contents(["~/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/*/account-*/postbox/media"]), .caution,
            note: L("也可以在 Telegram 的“数据与存储”中管理"), bids: ["ru.keepcoder.Telegram"])
        return items
    }

    // MARK: - 浏览器（显式部分，App Support 中的缓存由 appSupport 规则发现并合并）

    static func browsers(_ ctx: JunkContext) -> [JunkItem] {
        var items: [JunkItem] = []
        let safari = ctx.contents([
            "~/Library/Caches/com.apple.Safari", "~/Library/Caches/com.apple.Safari.SafeBrowsing",
            "~/Library/Containers/com.apple.Safari/Data/Library/Caches",
            "~/Library/Caches/com.apple.WebKit.Networking", "~/Library/Caches/com.apple.WebKit.WebContent",
        ])
        if !safari.isEmpty {
            items.append(JunkItem(
                id: "browser.safari", category: .browser, title: L("Safari 缓存"), icon: .app("com.apple.Safari"),
                targets: safari, safety: .safe, bundleIDs: ["com.apple.Safari"], groupKey: "app.safari.cache"))
        }
        let chromiumCaches: [(String, [String])] = [
            ("Google/Chrome", ["~/Library/Caches/Google/Chrome", "~/Library/Application Support/Google/GoogleUpdater/crx_cache"]),
            ("Google/Chrome Beta", ["~/Library/Caches/Google/Chrome Beta"]),
            ("Google/Chrome Dev", ["~/Library/Caches/Google/Chrome Dev"]),
            ("Google/Chrome Canary", ["~/Library/Caches/Google/Chrome Canary"]),
            ("Microsoft Edge", ["~/Library/Caches/Microsoft Edge", "~/Library/Caches/com.microsoft.edgemac"]),
            ("BraveSoftware/Brave-Browser", ["~/Library/Caches/BraveSoftware/Brave-Browser"]),
            ("Arc", ["~/Library/Caches/Arc", "~/Library/Caches/company.thebrowser.Browser"]),
            ("Dia", ["~/Library/Caches/company.thebrowser.dia"]),
            ("Vivaldi", ["~/Library/Caches/Vivaldi", "~/Library/Caches/com.vivaldi.Vivaldi"]),
            ("com.operasoftware.Opera", ["~/Library/Caches/com.operasoftware.Opera"]),
            ("Chromium", ["~/Library/Caches/Chromium"]),
        ]
        for (owner, paths) in chromiumCaches {
            let t = ctx.contents(paths)
            guard !t.isEmpty, let known = KnownApps.byOwner[owner] else { continue }
            items.append(JunkItem(
                id: "browser.\(owner)", category: .browser, title: L("\(known.name) 缓存"),
                icon: known.bundleIDs.first.map { .app($0) } ?? .symbol("globe"), targets: t, safety: .safe,
                bundleIDs: known.bundleIDs, groupKey: "app.\(owner).cache"))
        }
        let firefox = ctx.contents(["~/Library/Caches/Firefox", "~/Library/Caches/Mozilla"])
        if !firefox.isEmpty {
            items.append(JunkItem(
                id: "browser.firefox", category: .browser, title: L("Firefox 缓存"), icon: .app("org.mozilla.firefox"),
                targets: firefox, safety: .safe, bundleIDs: ["org.mozilla.firefox"], groupKey: "app.firefox.cache"))
        }
        return items
    }

    // MARK: - Application Support 中的 Chromium / Electron 缓存（自动发现）

    static func appSupport(_ ctx: JunkContext) -> [JunkItem] {
        var findings = AppDataWalker.walk(root: ctx.lib("Application Support"), maxDepth: 6)
        // 沙盒版应用的 Application Support（如 Mac App Store 版飞书）
        for sandboxed in ["com.bytedance.macos.feishu"] {
            let root = ctx.lib("Containers/\(sandboxed)/Data/Library/Application Support")
            if Paths.isDirectory(root) { findings += AppDataWalker.walk(root: root, maxDepth: 6) }
        }
        findings.removeAll { ProtectedSoftware.matches($0.owner) }
        var items: [JunkItem] = []
        let grouped = Dictionary(grouping: findings) { "\($0.owner)\u{1}\($0.kind.rawValue)" }
        for (_, group) in grouped {
            guard let first = group.first else { continue }
            let owner = first.owner
            let known = KnownApps.byOwner[owner]
            let ownerLast = owner.split(separator: "/").last.map(String.init) ?? owner
            let app = known?.bundleIDs.lazy.compactMap { ctx.catalog.app(bundleID: $0) }.first
                ?? ctx.catalog.app(named: known?.name ?? ownerLast)
                ?? ctx.catalog.app(named: ownerLast)
            let name = known?.name ?? app?.name ?? ownerLast
            let bids = Array(Set((known?.bundleIDs ?? []) + (app.map { [$0.bundleID] } ?? [])))
            let isEditorFamily = group.contains { $0.isEditorCache }
            let category = known?.category
                ?? app.flatMap { ctx.category(forBundleID: $0.bundleID) }
                ?? (isEditorFamily ? .developer : .appCache)
            let icon: IconHint = (app?.bundleID ?? bids.first).map { .app($0) } ?? .symbol("app.dashed")
            let paths = group.map(\.path).sorted()

            switch first.kind {
            case .cache:
                items.append(JunkItem(
                    id: "appsupport.\(owner).cache", category: category, title: L("\(name) 缓存"),
                    detail: L("网页缓存、代码缓存、GPU 缓存等"), icon: icon,
                    targets: paths.map { CleanTarget(path: $0, mode: .contents) }, safety: .safe,
                    note: category == .browser || category == .chat ? L("建议先退出 \(name) 再清理") : nil,
                    bundleIDs: bids, groupKey: "app.\(owner).cache"))
            case .offline:
                items.append(JunkItem(
                    id: "appsupport.\(owner).offline", category: category, title: L("\(name) 离线网页缓存"),
                    detail: L("Service Worker / CacheStorage：网页的离线资源"), icon: icon,
                    targets: paths.map { CleanTarget(path: $0, mode: .contents) }, safety: .safe,
                    note: L("删除后网页首次打开会稍慢，离线可用的内容需要联网后重新加载。建议先退出 \(name)"),
                    bundleIDs: bids, groupKey: "app.\(owner).offline"))
            case .model:
                items.append(JunkItem(
                    id: "appsupport.\(owner).model", category: category, title: L("\(name) 端侧 AI 模型"),
                    detail: "OptGuideOnDeviceModel", icon: icon,
                    targets: paths.map { CleanTarget(path: $0, mode: .contents) }, safety: .caution,
                    note: L("浏览器内置 AI 模型，删除后使用相关功能时会重新下载"), bundleIDs: bids,
                    groupKey: "app.\(owner).model"))
            case .logs:
                if known != nil {
                    items.append(JunkItem(
                        id: "appsupport.\(owner).logs", category: category, title: L("\(name) 日志"),
                        detail: L("保留最近 1 天"), icon: icon,
                        targets: paths.map { CleanTarget(path: $0, mode: .contents, olderThanDays: 1) },
                        safety: .safe, bundleIDs: bids, groupKey: "app.\(owner).logs"))
                } else {
                    // 不认识的应用里名为 logs 的目录不一定是运行日志（例如 Adium 的聊天记录就叫 Logs），默认不勾选
                    items.append(JunkItem(
                        id: "appsupport.\(owner).logs", category: .logs, title: L("其他应用目录中的日志"),
                        detail: L("Application Support 中名为 log / logs 的目录"), icon: .symbol("doc.text"),
                        targets: paths.map { CleanTarget(path: $0, mode: .contents, olderThanDays: 1) },
                        safety: .caution, note: L("通常是运行日志，但少数应用会把聊天记录等数据放在 Logs 目录中，请展开确认"),
                        groupKey: "logs.appsupport.unknown"))
                }
            case .crash:
                items.append(JunkItem(
                    id: "appsupport.\(owner).crash", category: .logs, title: L("崩溃报告"),
                    detail: L("应用崩溃时生成的诊断报告"), icon: .symbol("exclamationmark.triangle"),
                    targets: paths.map { CleanTarget(path: $0, mode: .contents) }, safety: .safe,
                    groupKey: "logs.crash"))
            }
        }
        return items
    }

    // MARK: - ~/Library/Caches（通用）

    /// 永远不碰：iCloud、钥匙串、家庭、照片分析等
    static let cacheNever: Set<String> = [
        "CloudKit", "FamilyCircle", "PassKit", "com.apple.bird", "com.apple.cloudd", "com.apple.nsurlsessiond",
        "com.apple.akd", "com.apple.iCloudHelper", "com.apple.homed", "com.apple.HomeKit",
        "com.apple.containermanagerd", "com.apple.ap.adprivacyd", "com.apple.ScreenTimeAgent", "com.apple.passd",
        "com.apple.icloud.fmfd", "com.apple.findmy.fmipcore", "com.apple.icloud.searchpartyd",
        "com.apple.mediaanalysisd", "com.apple.photoanalysisd", "com.apple.Photos", "com.apple.intelligenceplatform",
        "com.apple.knowledge-agent", "com.apple.cache_delete", "com.apple.appleaccountd", "com.apple.amsaccountsd",
        "com.apple.icloudmailagent", "com.apple.iCloudNotificationAgent", "com.apple.icloudwebd",
        "com.apple.itunescloudd", "com.apple.remindd", "com.apple.dataaccess.dataaccessd",
        "com.apple.frauddefensed", "com.apple.AuthenticationServicesCore.AuthenticationServicesAgent",
        "com.apple.Family-Settings.extension", "com.apple.askpermissiond", "com.apple.businessservicesd",
        "familycircled", "com.apple.familycircled", "com.apple.icloud.searchpartyuseragent", "Homebrew",
    ]

    /// Apple 自带、确认可以安全清理的缓存
    static let appleSafeCaches: Set<String> = [
        "com.apple.helpd", "com.apple.python", "com.apple.iTunes",
        "com.apple.Maps", "com.apple.news", "com.apple.stocks", "com.apple.weather", "com.apple.TV",
        "com.apple.iBooksX", "com.apple.QuickTimePlayerX", "com.apple.Preview", "com.apple.preferencepanes.usercache",
        "com.apple.tipsd", "com.apple.DictionaryServices", "GeoServices", "com.apple.SystemProfiler.AboutExtension",
        "com.apple.parsecd", "com.apple.gamed", "com.apple.feedbacklogger", "com.apple.sirittsd",
        "com.apple.translationd", "com.apple.AMPLibraryAgent", "com.apple.AMPDevicesAgent",
    ]

    /// 缓存里可能有离线下载内容的媒体应用（前缀，小写）
    static let mediaApps = ["com.spotify.client", "com.apple.music", "com.apple.podcasts", "com.netease.163music",
                            "com.tencent.qqmusicmac", "com.kugou", "com.kuwo", "com.apple.tv"]

    static func genericCaches(_ ctx: JunkContext) -> [JunkItem] {
        let root = ctx.lib("Caches")
        var items: [JunkItem] = []
        for name in Paths.children(root) {
            if cacheNever.contains(name) || name == ctx.ownBundleID || ProtectedSoftware.matches(name) { continue }
            let p = Paths.join(root, name)
            if Paths.isSymlink(p) { continue }
            let isApple = name.hasPrefix("com.apple.")
            var safety = Safety.safe
            var minSize: Int64 = 0
            var note: String? = nil
            if isApple && !appleSafeCaches.contains(name) {
                safety = .caution
                minSize = 50_000_000
                note = L("macOS 系统组件的缓存，一般可删除，但建议只在确实很大时清理")
            }
            if looksProtected(name) {
                safety = .caution
                note = L("名称表明“不要删除”或是隐藏目录，默认不勾选")
            } else if mediaApps.contains(where: { name.lowercased().hasPrefix($0) }) {
                safety = .caution
                note = L("音乐 / 视频类应用的缓存里可能有离线下载的内容")
            }
            let target = Paths.isDirectory(p) ? CleanTarget(path: p, mode: .contents) : CleanTarget(path: p)
            let r = resolve(name: name, ctx: ctx)
            items.append(JunkItem(
                id: "cache.\(name)", category: r.category, title: r.title, detail: Paths.display(p),
                icon: r.icon, targets: [target], safety: safety, note: note, bundleIDs: r.bundleIDs,
                minimumSizeToShow: minSize, groupKey: safety == .safe ? r.groupKey : "cache.\(name)"))
        }
        return items
    }

    // MARK: - 沙盒应用缓存 ~/Library/Containers/*/Data/Library/Caches

    static let containerAppleSafe: Set<String> = [
        "com.apple.mail", "com.apple.Notes", "com.apple.iWork.Pages", "com.apple.iWork.Numbers",
        "com.apple.iWork.Keynote", "com.apple.Preview", "com.apple.QuickTimePlayerX", "com.apple.TextEdit",
        "com.apple.Maps", "com.apple.news", "com.apple.stocks", "com.apple.weather", "com.apple.podcasts",
        "com.apple.AppStore", "com.apple.iBooksX", "com.apple.freeform", "com.apple.Safari",
    ]

    static func containerCaches(_ ctx: JunkContext) -> [JunkItem] {
        let root = ctx.lib("Containers")
        var items: [JunkItem] = []
        for name in Paths.children(root) {
            let base = Paths.join(root, name)
            let caches = Paths.join(base, "Data/Library/Caches")
            guard Paths.isDirectory(caches), !Paths.isSymlink(base) else { continue }
            var bid = name
            if !Paths.looksLikeBundleID(name) {
                let meta = NSDictionary(contentsOfFile: Paths.join(base, ".com.apple.containermanagerd.metadata.plist"))
                bid = (meta?["MCMMetadataIdentifier"] as? String) ?? name
            }
            let lower = bid.lowercased()
            if ["clouddocs", "fileprovider", "bird", "icloud", "photos", "photoanalysis", "mediaanalysis", "keychain", "intelligence", "familycircle"]
                .contains(where: { lower.contains($0) }) { continue }
            if bid == ctx.ownBundleID || ProtectedSoftware.matches(bid) || lower.contains("dingtalk") { continue }
            var safety = Safety.safe
            var minSize: Int64 = 0
            if lower.hasPrefix("com.apple.") && !containerAppleSafe.contains(bid) {
                safety = .caution
                minSize = 50_000_000
            }
            let r = resolve(name: bid, ctx: ctx)
            items.append(JunkItem(
                id: "container.\(name)", category: r.category, title: r.title, detail: Paths.display(caches),
                icon: r.icon, targets: [CleanTarget(path: caches, mode: .contents)], safety: safety,
                bundleIDs: r.bundleIDs, minimumSizeToShow: minSize, groupKey: r.groupKey))
        }
        return items
    }

    // MARK: - 应用组缓存 ~/Library/Group Containers/*/Library/Caches

    static let groupNames: [String: String] = [
        "UBF8T346G9.Office": "Microsoft Office", "UBF8T346G9.ms": "Microsoft", "UBF8T346G9.OfficeOneDriveSyncIntegration": "OneDrive",
    ]

    static func groupContainerCaches(_ ctx: JunkContext) -> [JunkItem] {
        let root = ctx.lib("Group Containers")
        var items: [JunkItem] = []
        for name in Paths.children(root) {
            let lower = name.lowercased()
            // Apple 的共享容器、Office（UBF8T346G9.*，含激活信息）、安全 / 网盘类软件一律不碰
            if lower.contains("com.apple") || lower.contains("icloud") || name.hasPrefix("UBF8T346G9.")
                || ProtectedSoftware.matches(name) { continue }
            let dirs = ["Library/Caches", "Library/Logs", "Logs"].map { Paths.join(root, name, $0) }.filter(Paths.isDirectory)
            guard !dirs.isEmpty else { continue }
            // 去掉 Team ID 前缀和 group. 前缀，猜测 bundle id
            var guess = name
            if let dot = guess.firstIndex(of: "."), guess.distance(from: guess.startIndex, to: dot) == 10,
               guess[..<dot].allSatisfy({ $0.isUppercase || $0.isNumber }) {
                guess = String(guess[guess.index(after: dot)...])
            }
            if guess.hasPrefix("group.") { guess = String(guess.dropFirst(6)) }
            var r = resolve(name: guess, ctx: ctx)
            if let n = groupNames[name] { r.title = n }
            items.append(JunkItem(
                id: "group.\(name)", category: r.category, title: r.title, detail: Paths.display(Paths.join(root, name)),
                icon: r.icon, targets: dirs.map { CleanTarget(path: $0, mode: .contents) }, safety: .safe,
                bundleIDs: r.bundleIDs, groupKey: r.groupKey))
        }
        return items
    }

    // MARK: - ~/.cache（命令行工具的 XDG 缓存）

    static let modelKeywords = ["hugging", "torch", "whisper", "model", "llama", "ollama", "lm-studio", "gpt4all",
                                "clip", "sentence", "transformers", "kaggle", "insightface", "paddle",
                                "diffusers", "comfy", "stable", "mlx", "vllm", "sglang"]
    static let browserEngineCaches: Set<String> = ["puppeteer", "ms-playwright", "selenium", "chrome-for-testing"]

    static func xdgCache(_ ctx: JunkContext) -> [JunkItem] {
        let root = ctx.home(".cache")
        var items: [JunkItem] = []
        for name in Paths.children(root) {
            let p = Paths.join(root, name)
            if Paths.isSymlink(p) || ProtectedSoftware.matches(name) { continue }
            let lower = name.lowercased()
            var safety = Safety.safe
            var note: String? = nil
            if looksProtected(name) {
                safety = .caution
                note = L("名称表明“不要删除”或是隐藏目录，默认不勾选")
            } else if modelKeywords.contains(where: { lower.contains($0) }) {
                safety = .caution
                note = L("AI 模型文件，可重新下载，但体积大、下载耗时")
            } else if browserEngineCaches.contains(lower) {
                safety = .caution
                note = L("自动化测试用的浏览器内核，删除后需重新安装")
            } else if lower.hasPrefix("bazel") {
                safety = .caution
                note = L("Bazel 输出与缓存，删除后需要完整重新构建")
            }
            let target = Paths.isDirectory(p) ? CleanTarget(path: p, mode: .contents) : CleanTarget(path: p)
            items.append(JunkItem(
                id: "xdg.\(name)", category: .developer, title: name, detail: "~/.cache/\(name)",
                icon: .symbol("terminal"), targets: [target], safety: safety, note: note,
                groupKey: "xdg.\(name)"))
        }
        return items
    }

    /// 名字里写着“不要删除”、或是隐藏目录：不默认勾选
    static func looksProtected(_ name: String) -> Bool {
        let n = AppCatalog.normalize(name)
        return name.hasPrefix(".") || n.contains("donotdelete") || n.contains("dontdelete") || n.contains("keep")
    }

    // MARK: - 名称解析

    struct Resolved {
        var title: String
        var icon: IconHint
        var bundleIDs: [String]
        var category: JunkCategory
        var groupKey: String
    }

    static let ownerByBundleID: [String: String] = {
        var m: [String: String] = [:]
        for (owner, app) in KnownApps.byOwner {
            for b in app.bundleIDs { m[b.lowercased()] = owner }
        }
        return m
    }()

    /// 应用不在常规目录（如 iOS App、其他磁盘上的 App）时，向 LaunchServices 查询名称。
    static func launchServicesName(bundleID: String) -> String? {
        // 扩展（如 com.foo.app.NotificationServiceExtension）逐级向上找宿主应用
        var parts = bundleID.split(separator: ".").map(String.init)
        while parts.count >= 3 {
            let bid = parts.joined(separator: ".")
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                var name = FileManager.default.displayName(atPath: url.path)
                if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
                return name.isEmpty ? nil : name
            }
            parts.removeLast()
        }
        return nil
    }

    /// 把目录名（bundle id 或应用名）解析成显示名、图标、类别与合并键。
    static func resolve(name: String, ctx: JunkContext) -> Resolved {
        var cleaned = name
        for suffix in [".ShipIt", ".helper", ".Helper", ".savedState"] where cleaned.hasSuffix(suffix) {
            cleaned = String(cleaned.dropLast(suffix.count))
        }
        if Paths.looksLikeBundleID(cleaned) {
            if let app = ctx.catalog.owner(ofBundleID: cleaned) {
                let category = ctx.category(forBundleID: app.bundleID) ?? .appCache
                let owner = ownerByBundleID[app.bundleID.lowercased()]
                let key = owner.map { "app.\($0).cache" } ?? "app.bid.\(app.bundleID.lowercased()).cache"
                let suffix = name.hasSuffix(".ShipIt") ? L("（更新包缓存）") : ""
                return Resolved(title: app.name + suffix, icon: .app(app.bundleID), bundleIDs: [app.bundleID],
                                category: category, groupKey: suffix.isEmpty ? key : "cache.\(name)")
            }
            let category = ctx.category(forBundleID: cleaned) ?? .appCache
            if let lsName = launchServicesName(bundleID: cleaned) {
                return Resolved(title: lsName, icon: .app(cleaned), bundleIDs: [cleaned],
                                category: category, groupKey: "app.bid.\(cleaned.lowercased()).cache")
            }
            return Resolved(title: name, icon: .symbol("app.dashed"), bundleIDs: [],
                            category: category, groupKey: "cache.\(name)")
        }
        // 非 bundle id：尝试按应用名匹配（例如 “notion-updater” → Notion）
        var base = cleaned
        for suffix in ["-updater", " Updater", "-desktop-updater", "_updater", "-helper"] where base.lowercased().hasSuffix(suffix.lowercased()) {
            base = String(base.dropLast(suffix.count))
        }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        if let known = KnownApps.byOwner[name] {
            return Resolved(title: known.name, icon: known.bundleIDs.first.map { .app($0) } ?? .symbol("app.dashed"),
                            bundleIDs: known.bundleIDs, category: known.category, groupKey: "app.\(name).cache")
        }
        if let app = ctx.catalog.app(named: base) {
            let isUpdater = base != cleaned
            let category = ctx.category(forBundleID: app.bundleID) ?? .appCache
            let owner = ownerByBundleID[app.bundleID.lowercased()]
            let key = owner.map { "app.\($0).cache" } ?? "app.bid.\(app.bundleID.lowercased()).cache"
            return Resolved(title: app.name + (isUpdater ? L("（更新包缓存）") : ""), icon: .app(app.bundleID),
                            bundleIDs: [app.bundleID], category: category,
                            groupKey: isUpdater ? "cache.\(name)" : key)
        }
        return Resolved(title: name, icon: .symbol("folder"), bundleIDs: [], category: .appCache,
                        groupKey: "cache.\(name)")
    }
}

// MARK: - Application Support 遍历器

struct AppDataFinding {
    enum Kind: String { case cache, offline, logs, crash, model }
    let owner: String
    let kind: Kind
    let path: String
    var isEditorCache = false
}

enum AppDataWalker {
    /// Chromium / Electron 用户数据目录中可安全删除的缓存目录
    static let chromiumCacheDirs: Set<String> = [
        "Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache",
        "GraphiteDawnCache", "GrShaderCache", "ShaderCache", "component_crx_cache", "extensions_crx_cache",
        "GPUPersistentCache",
    ]
    /// 判断一个目录是不是 Chromium profile / Electron userData 的标志文件
    static let profileMarkers: Set<String> = [
        "Preferences", "Local State", "Cookies", "Network", "Local Storage", "Session Storage", "Web Data",
        "TransportSecurity", "Network Persistent State", "Secure Preferences", "History", "Favicons",
    ]
    /// VS Code 系编辑器（VS Code / Cursor / Windsurf / Trae ...）的缓存目录
    static let editorCacheDirs: Set<String> = ["CachedData", "CachedExtensionVSIXs", "CachedProfilesData", "CachedConfigurations"]
    static let noDescend: Set<String> = [
        "node_modules", "IndexedDB", "Local Storage", "Session Storage", "blob_storage", "File System",
        "databases", "Extensions", "WebStorage", "Service Worker", "Crashpad", "extensions", "workspaceStorage",
        "globalStorage", "History",
    ]
    static let skipOwners: Set<String> = [
        "MobileSync", "CallHistoryDB", "CallHistoryTransactions", "AddressBook", "Knowledge", "CloudDocs",
        "FileProvider", "iCloud", "Steam", "DiskImages", "Dock", "AppleMediaServices", "Caches",
        "CrashReporter", "SyncServices", "Animoji", "FaceTime", "Shortcuts",
    ]
    static let logDirNames: Set<String> = ["logs", "log", "Logs"]

    static func walk(root: String, maxDepth: Int) -> [AppDataFinding] {
        var out: [AppDataFinding] = []
        let reader = BulkDirectoryReader()
        var stack: [(path: String, rel: String, depth: Int)] = []
        reader.forEach(root) { e in
            guard e.kind == .directory, !e.isMountPoint, !e.name.hasPrefix(".") else { return }
            if skipOwners.contains(e.name) || e.name.hasPrefix("com.apple.") { return }
            stack.append((Paths.join(root, e.name), e.name, 1))
        }
        while let (dir, rel, depth) = stack.popLast() {
            var names = Set<String>()
            var dirs: [String] = []
            reader.forEach(dir) { e in
                names.insert(e.name)
                if e.kind == .directory && !e.isMountPoint { dirs.append(e.name) }
            }
            let owner = KnownApps.ownerKey(forRelativePath: rel)
            let dirSet = Set(dirs)
            let isProfile = !names.isDisjoint(with: profileMarkers)
            if isProfile {
                for n in dirSet.intersection(chromiumCacheDirs) {
                    out.append(.init(owner: owner, kind: .cache, path: Paths.join(dir, n)))
                }
                // 只取 CacheStorage（Cache API 的离线资源）。ScriptCache / Database 是已注册的 Service Worker 本身，不碰
                if dirSet.contains("Service Worker") {
                    let p = Paths.join(dir, "Service Worker/CacheStorage")
                    if Paths.isDirectory(p) { out.append(.init(owner: owner, kind: .offline, path: p)) }
                }
                // WebStorage（存储桶）里同时有 IndexedDB 等站点数据，只取其中的 CacheStorage
                if dirSet.contains("WebStorage") {
                    for p in Paths.glob(Paths.join(dir, "WebStorage/*/CacheStorage")) where Paths.isDirectory(p) {
                        out.append(.init(owner: owner, kind: .offline, path: p))
                    }
                }
                if dirSet.contains("OptGuideOnDeviceModel") {
                    out.append(.init(owner: owner, kind: .model, path: Paths.join(dir, "OptGuideOnDeviceModel")))
                }
            }
            if dirSet.contains("Crashpad") {
                for sub in ["completed", "pending", "new"] {
                    let p = Paths.join(dir, "Crashpad/\(sub)")
                    if Paths.isDirectory(p) { out.append(.init(owner: owner, kind: .crash, path: p)) }
                }
            }
            let editor = dirSet.intersection(editorCacheDirs)
            if !editor.isEmpty && dirSet.contains("User") {
                for n in editor {
                    out.append(.init(owner: owner, kind: .cache, path: Paths.join(dir, n), isEditorCache: true))
                }
            }
            for d in dirs {
                if isProfile && chromiumCacheDirs.contains(d) { continue }
                if !editor.isEmpty && editorCacheDirs.contains(d) { continue }
                if logDirNames.contains(d) {
                    out.append(.init(owner: owner, kind: .logs, path: Paths.join(dir, d)))
                    continue
                }
                if noDescend.contains(d) || d.hasPrefix(".") { continue }
                let ext = (d as NSString).pathExtension.lowercased()
                if ["app", "framework", "bundle", "plugin", "photoslibrary", "xpc"].contains(ext) { continue }
                if depth < maxDepth { stack.append((Paths.join(dir, d), rel + "/" + d, depth + 1)) }
            }
        }
        return out
    }
}

/// 安全 / VPN / 终端管控 / 输入法 / 密码管理 / 网盘同步类软件：它们的“缓存”可能是配置、凭据或同步状态，一律不碰。
public enum ProtectedSoftware {
    static let keywords = [
        "inputmethod", "wetype", "sogou", "im.rime", "squirrel", "baiduinput", "1password", "agilebits", "bitwarden",
        "lastpass", "keepass", "dashlane", "enpass", "wdav", "defender", "crowdstrike", "falcon", "sentinel",
        "jamf", "kandji", "mosyle", "companyportal", "intune", "corplink", "feilian", "surge", "clash", "v2ray",
        "shadowsocks", "tunnelblick", "openvpn", "wireguard", "zscaler", "globalprotect", "paloalto", "anyconnect",
        "cisco", "com.eset", "esets", "sophos", "kaspersky", "mcafee", "symantec", "norton", "trendmicro", "onedrive", "dropbox",
        "drivefs", "googledrive", "box.desktop", "nextcloud", "synology", "keychain", "cloudkit", "clouddocs",
        "lemonmonitor", "alisecurity", "aliyunsec",
    ]

    public static func matches(_ name: String) -> Bool {
        let n = name.lowercased().replacingOccurrences(of: " ", with: "")
        return keywords.contains { n.contains($0) }
    }
}
