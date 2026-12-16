import AppKit
import Observation
import PomeloCore
import ServiceManagement

/// “开机自启”页：登录时打开的应用、用户和所有用户的后台项目。
///
/// 后台项目直接读 LaunchAgents / LaunchDaemons 文件夹和 launchctl；登录项要通过“系统事件”读，第一次系统会问一次
/// 是否允许，所以不在打开页面时自动读，等用户点了“读取”（允许过以后就自动读了）。
@MainActor
@Observable
final class StartupModel {
    enum LoginState: Equatable {
        /// 还没读过（没问过权限）
        case notAsked
        case loading
        case loaded
        /// 没有权限 / 读失败
        case denied(String)
    }

    @ObservationIgnored unowned let app: AppModel

    private(set) var launchItems: [StartupItem] = []
    private(set) var loginItems: [StartupItem] = []
    private(set) var loginState: LoginState = .notAsked
    private(set) var loading = false
    private(set) var loaded = false
    /// 正在开关的那几项
    private(set) var busy = Set<String>()
    /// 上一个操作没成的原因
    var message: String?
    var search = ""
    /// 只看真的会自己跑起来的（“需要时才运行”的不看）
    var automaticOnly: Bool {
        didSet { UserDefaults.standard.set(automaticOnly, forKey: Self.automaticKey) }
    }

    @ObservationIgnored private var token = 0
    @ObservationIgnored private var sample = false

    private static let allowedKey = "startupLoginItemsAllowed"
    private static let automaticKey = "startupAutomaticOnly"

    init(app: AppModel) {
        self.app = app
        automaticOnly = UserDefaults.standard.bool(forKey: Self.automaticKey)
    }

    // MARK: 读

    func setVisible(_ visible: Bool) {
        guard visible, !sample else { return }
        reload()
    }

    func reload() {
        guard !sample else { return }
        token += 1
        let token = token
        loading = true
        // 以前允许过读登录项的，这次一起读；没问过的等用户点
        let readLogin = UserDefaults.standard.bool(forKey: Self.allowedKey)
        if readLogin, loginItems.isEmpty { loginState = .loading }
        Task.detached(priority: .userInitiated) {
            let items = StartupItems.scanLaunchItems()
            let login = readLogin ? StartupItems.loginItems() : nil
            await MainActor.run {
                guard token == self.token else { return }
                self.launchItems = items
                if let login { self.apply(login) }
                self.loading = false
                self.loaded = true
            }
        }
    }

    /// 读登录项（第一次会弹“允许控制系统事件”）
    func loadLoginItems() {
        guard !sample, loginState != .loading else { return }
        loginState = .loading
        Task.detached(priority: .userInitiated) {
            let result = StartupItems.loginItems()
            await MainActor.run { self.apply(result) }
        }
    }

    private func apply(_ result: StartupItems.LoginItemsResult) {
        switch result {
        case .items(let items):
            loginItems = items
            loginState = .loaded
            UserDefaults.standard.set(true, forKey: Self.allowedKey)
        case .denied(let detail):
            loginItems = []
            loginState = .denied(detail)
            UserDefaults.standard.set(false, forKey: Self.allowedKey)
        }
    }

    // MARK: 看

    func items(_ kind: StartupItem.Kind) -> [StartupItem] {
        let source = kind == .loginItem ? loginItems : launchItems.filter { $0.kind == kind }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return source.filter { item in
            if automaticOnly, !item.startsAutomatically { return false }
            guard !q.isEmpty else { return true }
            return item.name.lowercased().contains(q) || item.label.lowercased().contains(q) || (item.program ?? "").lowercased().contains(q)
        }
    }

    var total: Int { loginItems.count + launchItems.count }
    var automaticCount: Int { (loginItems + launchItems).filter { $0.enabled && $0.startsAutomatically }.count }
    var disabledCount: Int { launchItems.filter { !$0.enabled }.count }

    // MARK: 改

    /// 启用 / 停用一个用户的后台项目
    func setEnabled(_ item: StartupItem, _ enable: Bool) {
        guard !sample, item.kind == .userAgent, !busy.contains(item.id) else { return }
        if !enable, item.isProtected { return }
        busy.insert(item.id)
        message = nil
        // 开关先动起来，命令跑完再按真实状态刷新
        if let i = launchItems.firstIndex(where: { $0.id == item.id }) { launchItems[i].enabled = enable }
        Task.detached(priority: .userInitiated) {
            let error = StartupItems.setEnabled(item, enable)
            await MainActor.run {
                self.busy.remove(item.id)
                if let error { self.message = L("“\(item.name)”没改成：\(error)") }
                self.reload()
            }
        }
    }

    /// 从登录项里拿掉（先确认）。只是不再登录时打开，应用本身不动
    func removeLoginItem(_ item: StartupItem) {
        guard !sample, item.kind == .loginItem, !busy.contains(item.id) else { return }
        let alert = NSAlert()
        alert.messageText = L("不再登录时打开“\(item.name)”？")
        alert.informativeText = L("只是从登录项里拿掉，应用本身不会被删除；以后可以再加回来。")
        alert.addButton(withTitle: L("移除"))
        alert.addButton(withTitle: L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        busy.insert(item.id)
        message = nil
        Task.detached(priority: .userInitiated) {
            let r = StartupItems.removeLoginItem(name: item.name)
            let result = StartupItems.loginItems()
            await MainActor.run {
                self.busy.remove(item.id)
                if r.status != 0 { self.message = L("“\(item.name)”没移除成：\(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
                self.apply(result)
            }
        }
    }

    /// 选一个应用加进登录项
    func addLoginItem() {
        guard !sample else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.prompt = L("添加")
        panel.message = L("选一个登录时要自动打开的应用")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loginState = .loading
        message = nil
        Task.detached(priority: .userInitiated) {
            let r = StartupItems.addLoginItem(path: url.path)
            let result = StartupItems.loginItems()
            await MainActor.run {
                if r.status != 0 { self.message = L("没加成：\(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
                self.apply(result)
            }
        }
    }

    func reveal(_ item: StartupItem) {
        guard !item.path.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
    }

    func copyLabel(_ item: StartupItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.kind == .loginItem ? item.path : item.label, forType: .string)
    }

    /// 系统设置 › 通用 › 登录项与扩展
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    // MARK: 示例数据

    func loadSample() {
        sample = true
        loaded = true
        loginState = .loaded
        loginItems = [
            StartupItem(kind: .loginItem, name: "Dafeiyu", label: "Dafeiyu", path: "/Applications/Dafeiyu.app", appPath: "/Applications/Dafeiyu.app", hidden: true),
            StartupItem(kind: .loginItem, name: "Music", label: "Music", path: "/System/Applications/Music.app", appPath: "/System/Applications/Music.app"),
        ]
        launchItems = [
            StartupItem(kind: .userAgent, name: "Notes Sync", label: "com.example.notes.sync", path: "~/Library/LaunchAgents/com.example.notes.sync.plist",
                        program: "/Applications/Notes Sync.app/Contents/MacOS/agent", running: true, runAtLoad: true, keepAlive: true),
            StartupItem(kind: .userAgent, name: "backup.sh", label: "com.example.backup", path: "~/Library/LaunchAgents/com.example.backup.plist",
                        program: "/usr/local/bin/backup.sh --daily", running: false, runAtLoad: true),
            StartupItem(kind: .userAgent, name: "Updater", label: "com.example.updater", path: "~/Library/LaunchAgents/com.example.updater.plist",
                        program: "/Applications/Example.app/Contents/MacOS/Updater", enabled: false, running: false, runAtLoad: true),
            StartupItem(kind: .userAgent, name: "Example VPN", label: "com.example.wireguard.helper", path: "~/Library/LaunchAgents/com.example.wireguard.helper.plist",
                        program: "/Applications/Example VPN.app/Contents/MacOS/helper", running: true, runAtLoad: true, keepAlive: true, isProtected: true),
            StartupItem(kind: .globalAgent, name: "Printer Tool", label: "com.example.printer.agent", path: "/Library/LaunchAgents/com.example.printer.agent.plist",
                        program: "/Library/Printers/Example/agent", running: false),
            StartupItem(kind: .globalDaemon, name: "Example Audio", label: "com.example.audio.daemon", path: "/Library/LaunchDaemons/com.example.audio.daemon.plist",
                        program: "/Library/Audio/Plug-Ins/HAL/Example.driver/daemon", runAtLoad: true, keepAlive: true),
        ]
    }
}
