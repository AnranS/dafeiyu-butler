import AppKit
import Darwin
import PomeloCore

// dafeiyu:// 链接大多只是打开某一页，谁发来都无所谓；有三个动作会改东西：调亮度、跑一次测速、换一张壁纸。
// 这三个从别的程序发来时先问用户（AppModel.handleURL(_:sender:)）。这里是不依赖界面的判断逻辑：
// 链接是不是会改东西、发来的是谁、问的时候怎么说。

/// 链接要做的、会改东西的动作（参数已经校验、夹到合法范围）
enum LinkAction: Equatable {
    enum SpeedKind: String, Equatable { case disk, net, all }

    /// display：nil = 鼠标所在的显示器（按设置），"all" = 全部，其他 = 显示器名字的一部分（小写）
    case brightnessSet(percent: Double, display: String?)
    case brightnessStep(delta: Double, display: String?)
    case speedTest(SpeedKind)
    case wallpaperNext

    /// 问用户时的说法，接在“想”后面：“把屏幕亮度设为 60%”
    var summary: String {
        switch self {
        case .brightnessSet(let percent, let display):
            let n = Int(percent.rounded())
            return display == "all" ? L("把所有显示器的亮度设为 \(n)%") : L("把屏幕亮度设为 \(n)%")
        case .brightnessStep(let delta, let display):
            let n = Int(abs(delta).rounded())
            if delta >= 0 {
                return display == "all" ? L("把所有显示器的亮度调高 \(n)%") : L("把屏幕亮度调高 \(n)%")
            }
            return display == "all" ? L("把所有显示器的亮度调低 \(n)%") : L("把屏幕亮度调低 \(n)%")
        case .speedTest(.disk): return L("跑一次磁盘测速")
        case .speedTest(.net): return L("跑一次网络测速")
        case .speedTest(.all): return L("跑一次磁盘和网络测速")
        case .wallpaperNext: return L("换一张桌面壁纸")
        }
    }
}

/// 发来链接的程序
struct LinkSender: Equatable {
    enum Kind: Equatable {
        /// 我们自己：App 本体（点通知、界面里的按钮）、包里的命令行工具
        case own
        /// 还在运行的应用（浏览器、聊天软件、快捷指令……），按 bundle id 认
        case app
        /// 还在运行、不属于哪个应用的可执行文件（osascript、python……），按路径认
        case tool
        /// 来查的时候已经退出了：终端或脚本里的 open 命令都是这样，认不出是谁
        case gone
    }

    var kind: Kind
    /// “始终允许”记的是它：应用的 bundle id、工具的路径；已经退出的统一记 LinkGuard.goneKey
    var key: String
    /// 给用户看的名字（gone 没有名字）
    var name: String

    static let own = LinkSender(kind: .own, key: "", name: "")
    static let gone = LinkSender(kind: .gone, key: LinkGuard.goneKey, name: "")
}

enum LinkGuard {
    /// “已经退出的程序”在始终允许列表里的名字
    static let goneKey = "cli"
    /// dafeiyu://<这一段>：测速页、壁纸页的几种写法（AppModel 的页面别名表用的也是这两份）
    static let speedTestHosts: Set<String> = ["speedtest", "speed-test", "speed"]
    static let wallpaperHosts: Set<String> = ["wallpaper", "wallpapers"]
    static let brightnessHost = "brightness"

    /// 链接指的是哪一页 / 哪个动作：dafeiyu://<这一段>?…（小写）
    static func host(of url: URL) -> String {
        (url.host ?? url.pathComponents.dropFirst().first ?? "").lowercased()
    }

    // MARK: 链接会不会改东西

    /// 这条链接要做的会改东西的动作；只是打开页面、开始只读扫描的返回 nil。
    /// 做什么只看链接自己写了什么（不看 App 现在停在哪一页），参数不合法的也返回 nil
    static func action(for url: URL) -> LinkAction? {
        guard let scheme = url.scheme?.lowercased(), scheme == Brand.urlScheme || scheme == Brand.legacyURLScheme else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        // 同一个参数写了几遍时认第一个
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        let host = host(of: url)
        if host == brightnessHost {
            // dafeiyu://brightness?set=60 / ?step=10 / ?step=-10，可加 &display=all|cursor|<名字的一部分>
            var display = value("display")?.lowercased()
            if display == "" || display == "cursor" { display = nil }
            if let d = display, d.count > 64 { display = String(d.prefix(64)) }
            if let v = value("set").flatMap(Double.init), v.isFinite {
                return .brightnessSet(percent: min(max(v, 0), 100), display: display)
            }
            if let v = value("step").flatMap(Double.init), v.isFinite {
                return .brightnessStep(delta: min(max(v, -100), 100), display: display)
            }
            return nil
        }
        if speedTestHosts.contains(host) {
            // dafeiyu://speedtest?run=disk|net|all
            switch value("run")?.lowercased() {
            case "disk": return .speedTest(.disk)
            case "net", "network": return .speedTest(.net)
            case "all", "1", "true", "yes": return .speedTest(.all)
            default: return nil
            }
        }
        if wallpaperHosts.contains(host) {
            // dafeiyu://wallpaper?next=1
            return items.contains { $0.name == "next" } ? .wallpaperNext : nil
        }
        return nil
    }

    // MARK: 发来的是谁

    /// 路径里最外层的 .app：浏览器的辅助进程（…/Google Chrome.app/…/Google Chrome Helper.app/…）算在浏览器头上
    static func outermostApp(inPath path: String) -> String? {
        var parts: [String] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            parts.append(String(component))
            if component.lowercased().hasSuffix(".app") { return "/" + parts.joined(separator: "/") }
        }
        return nil
    }

    private static func isInside(_ path: String, _ directory: String) -> Bool {
        guard !directory.isEmpty, directory != "/" else { return false }
        return path.hasPrefix(directory.hasSuffix("/") ? directory : directory + "/")
    }

    /// 按可执行文件和它所在的应用判断发送方（不碰系统，方便单独测）。
    /// - Parameters:
    ///   - executablePath: 发送进程的可执行文件
    ///   - appBundlePath / appBundleID / appName: 它所在的最外层 .app（没有就都是 nil）
    static func classify(executablePath: String, appBundlePath: String?, appBundleID: String?, appName: String?,
                         ownBundleID: String?, ownBundlePath: String) -> LinkSender {
        // 我们自己包里的东西（App 本体、命令行工具、小组件扩展），或者同一个 bundle id 的另一份拷贝
        if isInside(executablePath, ownBundlePath) { return .own }
        if let id = appBundleID, let own = ownBundleID, id == own { return .own }
        if let appBundlePath {
            let fallback = ((appBundlePath as NSString).lastPathComponent as NSString).deletingPathExtension
            let name = (appName?.isEmpty == false) ? appName! : fallback
            return LinkSender(kind: .app, key: (appBundleID?.isEmpty == false) ? appBundleID! : appBundlePath, name: name)
        }
        return LinkSender(kind: .tool, key: executablePath, name: (executablePath as NSString).lastPathComponent)
    }

    /// 发来 Apple Event 的进程是谁。要在收到事件的那一刻就查：open 这类命令发完就退出，晚一点连路径都拿不到
    static func sender(pid: pid_t?) -> LinkSender {
        guard let pid, pid > 0 else { return .gone }
        if pid == getpid() { return .own }
        var buffer = [CChar](repeating: 0, count: 4096)   // PROC_PIDPATHINFO_MAXSIZE
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let running = NSRunningApplication(processIdentifier: pid)
        guard let executable = n > 0 ? String(cString: buffer) : running?.executableURL?.path else { return .gone }
        let outer = outermostApp(inPath: executable)
        var name = outer.map { FileManager.default.displayName(atPath: $0) }
        if let n = name, n.lowercased().hasSuffix(".app") { name = String(n.dropLast(4)) }
        return classify(executablePath: executable, appBundlePath: outer,
                        appBundleID: outer.flatMap { Bundle(path: $0)?.bundleIdentifier },
                        appName: name ?? running?.localizedName,
                        ownBundleID: Bundle.main.bundleIdentifier, ownBundlePath: Bundle.main.bundlePath)
    }

    // MARK: 要不要问

    enum Decision: Equatable { case run, ask }

    /// 会改东西的链接：自己发的、用户选过“始终允许”的来源直接做，其他的先问
    static func decision(for sender: LinkSender, allowed: Set<String>) -> Decision {
        if sender.kind == .own { return .run }
        return allowed.contains(sender.key) ? .run : .ask
    }

    /// 问用户的那个框上写什么
    struct Prompt: Equatable {
        var title: String
        var message: String
        /// “始终允许…”按钮上的字
        var always: String
        /// 选了“始终允许”后，列表里显示的名字
        var rememberedName: String
    }

    static func prompt(for action: LinkAction, from sender: LinkSender) -> Prompt {
        var lines: [String] = []
        let title: String
        let always: String
        if sender.kind == .gone {
            title = L("有程序想\(action.summary)")
            lines.append(L("发来这条 dafeiyu:// 链接的程序已经退出了，一般是终端或脚本里的 open 命令。不是你自己运行的话，选“不允许”。"))
            always = L("始终允许命令行和脚本")
        } else {
            title = L("“\(sender.name)”想\(action.summary)")
            lines.append(L("它发来了一条 dafeiyu:// 链接。不是你自己触发的话，选“不允许”。"))
            always = L("始终允许“\(sender.name)”")
        }
        if case .speedTest = action {
            lines.append(L("磁盘测速会临时写一个大文件，网络测速会用掉一些流量。"))
        }
        return Prompt(title: title, message: lines.joined(separator: "\n"), always: always,
                      rememberedName: sender.kind == .gone ? "" : sender.name)
    }

    /// 设置里“始终允许”列表显示的名字
    static func displayName(key: String, storedName: String) -> String {
        if key == goneKey { return L("命令行和脚本（open 命令）") }
        return storedName.isEmpty ? key : storedName
    }
}
