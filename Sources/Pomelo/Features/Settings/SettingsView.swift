import PomeloCore
import ServiceManagement
import SwiftUI

/// 设置页的分页
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, cleaning, launcher, fans, dev, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return L("通用")
        case .cleaning: return L("清理")
        case .launcher: return L("启动器")
        case .fans: return L("风扇")
        case .dev: return L("开发")
        case .about: return L("关于")
        }
    }

    /// dafeiyu://settings?tab=dev 用的名字
    init?(name: String) {
        let aliases: [String: SettingsTab] = ["general": .general, "clean": .cleaning, "cleaning": .cleaning,
                                              "launcher": .launcher, "clipboard": .launcher, "fans": .fans, "fan": .fans, "dev": .dev, "develop": .dev,
                                              "mcp": .dev, "scripts": .dev, "about": .about]
        guard let t = aliases[name.lowercased()] else { return nil }
        self = t
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            ModuleHeader(section: .settings) {
                LeafTabs(options: SettingsTab.allCases.map { ($0, $0.title) },
                         selection: Binding(get: { model.settingsTab }, set: { model.settingsTab = $0 }))
            }
            Group {
                switch model.settingsTab {
                case .general: GeneralSettingsForm()
                case .cleaning: CleaningSettingsForm()
                case .launcher: Form { LauncherSettingsSections() }
                case .fans: FanSettingsForm()
                case .dev: DevSettingsForm()
                case .about: AboutSettingsForm()
                }
            }
            .formStyle(.grouped)
            .toggleStyle(InkToggleStyle(fill: true))
        }
    }
}

/// 界面语言：写 App 自己的 AppleLanguages（和系统设置里的“App 语言”同一个机制），重新打开后生效
private struct LanguageSetting: View {
    @State private var choice = L10n.choice

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: 6) {
                // 语言名称始终用它自己的语言显示
                LeafTabs(options: [(L10n.Choice.system, L("跟随系统")), (.zhHans, "简体中文"), (.en, "English")],  // l10n:keep 语言名用它自己的语言
                         selection: Binding(get: { choice }, set: { choice = $0; L10n.setChoice($0) }))
                if L10n.effectiveLanguage(for: choice) != L10n.language {
                    HStack(spacing: 8) {
                        Text("重新打开后生效").font(.uiCaption).foregroundStyle(Theme.ink3)
                        Button("立即重新打开") { AppDelegate.relaunch() }
                    }
                }
            }
        } label: {
            Text(verbatim: "语言 · Language")
        }
    }
}

/// 通用：外观、启动与后台、权限、菜单栏监控
private struct GeneralSettingsForm: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.prefs
        Form {
            Section("外观") {
                LabeledContent("形象主题") {
                    SkinPicker(selection: Binding(get: { prefs.themeSkin }, set: { prefs.themeSkin = $0 }))
                }
                LabeledContent("外观") {
                    LeafTabs(options: AppearanceMode.allCases.map { ($0, $0.title) },
                             selection: Binding(get: { prefs.appearanceMode }, set: { prefs.appearanceMode = $0 }))
                }
                LabeledContent("主题色") {
                    AccentSwatches(skin: prefs.themeSkin,
                                   selection: Binding(get: { prefs.themeAccent }, set: { prefs.themeAccent = $0 }))
                }
                LabeledContent("背景") {
                    BackgroundPicker()
                }
                LanguageSetting()
                // 读数、历史、提醒上限都按摄氏度存，换单位只影响显示
                LabeledContent("温度单位") {
                    LeafTabs(options: [(TemperatureUnit.celsius, L("摄氏 °C")), (.fahrenheit, L("华氏 °F"))],
                             selection: Binding(get: { prefs.tempUnit }, set: {
                                 prefs.tempUnit = $0
                                 model.monitor.renderMenuBar()
                             }))
                }
            }

            Section("启动与后台") {
                LaunchAtLoginToggle()
                Toggle(isOn: $prefs.keepRunningInBackground) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("关闭窗口后常驻后台")
                        Text("点红色关闭按钮或 ⌘W 只隐藏窗口。开着菜单栏监控时，从程序坞退出或按 ⌘Q 也只关掉主界面，菜单栏继续运行；要彻底退出，用菜单栏面板里的“退出”或 ⌥⌘Q")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
            }

            Section("权限") {
                HStack {
                    Image(systemName: model.hasFullDiskAccess ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .foregroundStyle(model.hasFullDiskAccess ? Theme.ok : Theme.warn)
                        .font(.uiTitle2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.hasFullDiskAccess ? "已获得完全磁盘访问权限" : "未获得完全磁盘访问权限")
                        Text("用于扫描邮件、Safari、微信等受保护目录。在“系统设置 › 隐私与安全性 › 完全磁盘访问权限”中打开大肥鱼管家。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                    Spacer()
                    Button("打开系统设置") { Permissions.openFullDiskAccessSettingsAndRevealApp() }
                    Button("重新检测") { model.hasFullDiskAccess = Permissions.hasFullDiskAccess() }
                }
                AccessibilityPermissionRow(purpose: L("用于快捷键优先（和其他应用撞了快捷键时先给大肥鱼管家）、鼠标增强、键盘亮度键调外接显示器、剪贴板历史直接粘贴。"))
            }

            Section {
                Toggle(isOn: Binding(get: { prefs.showMenuBarMonitor }, set: { model.setMenuBarMonitor(enabled: $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("在菜单栏显示系统监控")
                        Text("实时显示网速、CPU、内存、磁盘；点开可查看详情、占用最高的进程，并一键清理。关闭主窗口后大肥鱼管家会留在菜单栏。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                if prefs.showMenuBarMonitor {
                    Text("菜单栏显示")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), alignment: .leading)], alignment: .leading, spacing: 8) {
                        // 形象主题的小头像（大肥鱼 / 奶蛙），放在数字左边
                        Toggle(L("形象图标"), isOn: Binding(get: { prefs.menuBarMascot }, set: {
                            prefs.menuBarMascot = $0
                            model.monitor.renderMenuBar()
                        }))
                        .toggleStyle(.checkbox)
                        ForEach(MenuBarItem.allCases) { item in
                            Toggle(item.title, isOn: Binding(
                                get: { prefs.menuBarItems.contains(item.rawValue) },
                                set: { on in
                                    var list = prefs.menuBarItems.filter { $0 != item.rawValue }
                                    if on {
                                        list.append(item.rawValue)
                                        // 保持固定顺序
                                        list = MenuBarItem.allCases.map(\.rawValue).filter(list.contains)
                                    }
                                    prefs.menuBarItems = list
                                    model.monitor.renderMenuBar()
                                }))
                            .toggleStyle(.checkbox)
                            .help(item.detail ?? "")
                        }
                    }
                    if prefs.menuBarItems.contains(MenuBarItem.temperature.rawValue) {
                        LabeledContent("CPU 温度显示") {
                            LeafTabs(options: [(MenuBarTemperatureMode.average, L("平均")), (.hottest, L("最热"))],
                                     selection: Binding(get: { prefs.menuBarTemperatureMode }, set: {
                                         prefs.menuBarTemperatureMode = $0
                                         model.monitor.renderMenuBar()
                                     }))
                            .help(MenuBarItem.temperature.detail ?? "")
                        }
                    }
                    if prefs.menuBarItems.contains(MenuBarItem.fan.rawValue) {
                        LabeledContent("风扇转速显示") {
                            LeafTabs(options: [("max", L("最快的")), ("avg", L("平均")), ("min", L("最慢的"))],
                                     selection: Binding(get: { prefs.menuBarFanMode }, set: {
                                         prefs.menuBarFanMode = $0
                                         model.monitor.renderMenuBar()
                                     }))
                            .help(L("有几个风扇时，菜单栏上显示哪一个的转速"))
                        }
                    }
                    LabeledContent("样式") {
                        LeafTabs(options: [("text", L("两行小字")), ("rings", L("圆环"))],
                                 selection: Binding(get: { prefs.menuBarStyle }, set: {
                                     prefs.menuBarStyle = $0
                                     model.monitor.renderMenuBar()
                                 }))
                        .help(L("圆环：CPU、GPU、内存、磁盘剩余百分比、AI 余量画成一个个小圆环，数字在环里；网速、温度这些还是小字"))
                    }
                    Toggle(isOn: Binding(get: { prefs.menuBarColored }, set: {
                        prefs.menuBarColored = $0
                        model.monitor.renderMenuBar()
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("彩色")
                            Text("圆环按指标上色，上行 / 下行箭头分开上色；CPU、温度、内存高了，磁盘、AI 余量少了，数字变黄、变红")
                                .font(.uiCaption).foregroundStyle(Theme.ink3)
                        }
                    }
                    Toggle(isOn: Binding(get: { prefs.menuBarCollapsed }, set: { _ in model.monitor.toggleCollapsed() })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("收起数字，只显示头像")
                            Text("右键点菜单栏上的图标（或按住 Control 点）可以随时收起 / 展开，菜单栏面板标题栏的 » 按钮也可以")
                                .font(.uiCaption).foregroundStyle(Theme.ink3)
                        }
                    }
                    LabeledContent("刷新间隔") {
                        LeafTabs(options: [(1.0, L("1 秒")), (2.0, L("2 秒")), (5.0, L("5 秒"))],
                                 selection: Binding(get: { prefs.monitorInterval }, set: {
                                     prefs.monitorInterval = $0
                                     model.monitor.start()
                                 }), itemWidth: 52)
                    }
                }
            } header: {
                Text("菜单栏监控")
            }

            Section {
                Toggle(isOn: $prefs.notifyAIQuota) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI 额度提醒")
                        Text("订阅额度用到 80%、用完、照现在的速度会在重置前用完，以及用完后重置时发通知。只读本机记录，不联网。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                Toggle(isOn: $prefs.notifyLowDisk) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("磁盘空间不足提醒")
                        Text("启动盘剩余不到 20 GB 或 10% 时提醒，一天最多一次；点通知打开智能清理。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                Toggle(isOn: $prefs.notifyAgentWaiting) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("智能体在等你")
                        Text("Claude Code、Codex 弹出批准框、问你问题时提醒，每次只提醒一次；会话所在的终端就在最前面时不提醒。点通知切到那个终端或编辑器。要先在 设置 › 开发 › 智能体状态提醒 里打开。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                Toggle(isOn: $prefs.notifyAgentDone) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("智能体做完了")
                        Text("做完一轮（或者出错停下）时提醒，带上最后一句回复；3 秒内又开始干活的不提醒。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                TaskNotificationSettings()
                MonitorAlertSettings()
                HStack {
                    Text("没有收到通知？在系统设置里允许大肥鱼管家发通知。")
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                    Spacer()
                    Button("通知设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                }
            } header: {
                Text("通知")
            }

            LinkSendersSection()
        }
    }
}

/// dafeiyu:// 链接：别的程序想通过链接调亮度、测速、换壁纸时会先问；这里列出选过“始终允许”的来源，可以收回
private struct LinkSendersSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let prefs = model.prefs
        let senders = prefs.linkAllowedSenders
            .map { (key: $0.key, name: LinkGuard.displayName(key: $0.key, storedName: $0.value)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        Section {
            if senders.isEmpty {
                Text("还没有选过“始终允许”的来源。").font(.uiCallout).foregroundStyle(Theme.ink3)
            }
            ForEach(senders, id: \.key) { sender in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sender.name)
                        // 应用记的是 bundle id，命令行工具记的是路径：名字能随便起，认的是这一行
                        if sender.key != LinkGuard.goneKey, sender.key != sender.name {
                            Text(sender.key).font(.geistMono(10.5)).foregroundStyle(Theme.ink3)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer()
                    Button("移除") { prefs.linkAllowedSenders[sender.key] = nil }
                }
            }
        } header: {
            Text("链接")
        } footer: {
            FooterNote(L("别的应用通过 dafeiyu:// 链接调亮度、开始测速、换壁纸时，会先问你同不同意；只是打开某一页的链接不用问。问的时候选过“始终允许”的来源列在这里，移除后下次再问。写脚本的话用命令行 dafeiyu brightness、dafeiyu speedtest 更合适，不经过链接。"))
        }
    }
}

/// 清理：清理方式、忽略列表、清理记录
private struct CleaningSettingsForm: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.prefs
        Form {
            Section("清理方式") {
                Toggle(isOn: $prefs.trashUserData) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("个人数据移到废纸篓（推荐）")
                        Text("聊天文件、安装包、设备备份等标记为“个人数据”的项目先移到废纸篓，可以恢复。缓存和日志始终直接删除。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                Toggle(isOn: $prefs.quitAppsBeforeCleaning) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("清理前自动退出相关应用")
                        Text("例如清理浏览器、飞书缓存前先退出它们，避免正在使用的缓存被删除导致异常。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
            }

            Section {
                Toggle(isOn: Binding(get: { prefs.autoCleanEnabled }, set: {
                    prefs.autoCleanEnabled = $0
                    model.autoCleaner.settingsChanged()
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("按时清理缓存和日志")
                        Text("在后台按时清理默认勾选的安全项目：应用缓存、日志、临时文件、开发工具缓存。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                if prefs.autoCleanEnabled {
                    HStack {
                        Text("频率")
                        Spacer()
                        LeafTabs(options: AutoClean.Interval.allCases.map { ($0, $0.title) },
                                 selection: $prefs.autoCleanIntervalValue)
                            .frame(width: 160)
                    }
                }
                HStack {
                    Text("上次")
                    Spacer()
                    if model.autoCleaner.running {
                        ProgressView().controlSize(.small)
                        Text("正在清理…").foregroundStyle(Theme.ink3)
                    } else if let last = prefs.autoCleanLastDate {
                        Text(prefs.autoCleanLastItems > 0
                             ? L("\(DateText.full(last)) · 释放 \(ByteFormat.string(prefs.autoCleanLastFreed))")
                             : L("\(DateText.full(last)) · 没有要清的"))
                            .monospacedDigit().foregroundStyle(Theme.ink3)
                    } else {
                        Text("还没有清理过").foregroundStyle(Theme.ink3)
                    }
                    Button("现在清理一次") { model.autoCleaner.run() }
                        .disabled(model.autoCleaner.running)
                }
                .font(.uiCallout)
            } header: {
                Text("定时自动清理")
            } footer: {
                FooterNote(L("不会清废纸篓、个人数据、安装包、邮件附件和设备备份，不需要管理员密码；相关应用开着时跳过它的缓存。省电模式下不清。清完记在下面的清理记录里。"))
            }

            Section {
                if prefs.ignoredPaths.isEmpty {
                    Text("没有忽略的位置。在扫描结果中右键某一项，选择“以后忽略此位置”即可添加。")
                        .font(.uiCallout).foregroundStyle(Theme.ink3)
                }
                FolderListEditor(paths: $prefs.ignoredPaths, message: L("选择清理时要跳过的文件夹"))
            } header: {
                Text("忽略列表")
            } footer: {
                FooterNote(L("这些位置（及其子目录）在智能清理中永远不会被扫描或删除。"))
            }

            Section("清理记录") {
                HStack {
                    Text("累计释放")
                    Spacer()
                    Text(ByteFormat.string(model.history.totalFreed)).monospacedDigit()
                }
                ForEach(model.history.entries.prefix(15)) { e in
                    HStack {
                        Text(DateText.full(e.date)).monospacedDigit().foregroundStyle(Theme.ink3)
                        Text(L10n.lookup(e.module))
                        Spacer()
                        if e.trashedBytes > 0 {
                            Text("移到废纸篓 \(ByteFormat.string(e.trashedBytes))").foregroundStyle(Theme.ink3)
                        }
                        Text(ByteFormat.string(e.freedBytes)).monospacedDigit()
                    }
                    .font(.uiCallout)
                }
                if !model.history.entries.isEmpty {
                    Button("清空记录", role: .destructive) { model.history.clear() }
                }
            }
        }
    }
}

/// 关于
private struct AboutSettingsForm: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.prefs
        let updates = model.updates
        Form {
            Section("关于") {
                LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L("开发版"))
                LabeledContent("更新") {
                    HStack(spacing: 8) {
                        switch updates.state {
                        case .idle:
                            EmptyView()
                        case .checking:
                            ProgressView().controlSize(.small)
                            Text("正在检查…").foregroundStyle(Theme.ink3)
                        case .upToDate:
                            Text("已是最新版本").foregroundStyle(Theme.ink3)
                        case .available(let version, let page):
                            Text("有新版本 \(version)").foregroundStyle(Theme.accent)
                            Button("下载") { NSWorkspace.shared.open(page) }
                        case .failed:
                            Text("检查失败，稍后再试").foregroundStyle(Theme.ink3)
                        }
                        Button("检查更新") { updates.check() }
                            .disabled(updates.state == .checking)
                    }
                }
                Toggle(isOn: $prefs.autoCheckUpdates) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动检查更新")
                        Text("一天最多向 GitHub 查一次最新版本号，不会自动下载或安装，也不发送任何个人信息。")
                            .font(.uiCaption).foregroundStyle(Theme.ink3)
                    }
                }
                LabeledContent("命令行") {
                    Text(MCPIntegrationModel.cliPath)
                        .font(.geistMono(11.5)).foregroundStyle(Theme.ink3).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Button("官网") { open("https://anrans.github.io/dafeiyu-butler/") }
                    Button("使用指南") { open("https://anrans.github.io/dafeiyu-butler/guide.html") }
                    Button("源代码") { open("https://github.com/AnranS/dafeiyu-butler") }
                }
            }
            Section("说明") {
                Text("清理方面，大肥鱼管家不会修改应用本体（不删除语言文件、不瘦身二进制，避免破坏签名），不会触碰 iCloud 云盘、钥匙串、照片图库、邮件和聊天记录数据库，也不会处理安全软件、VPN、输入法与网盘客户端的数据。")
                    .font(.uiCallout).foregroundStyle(Theme.ink3)
                Text("开发工具方面，大肥鱼管家只改开发环境目录里 env.sh 中标记好的一段（写入前备份），其他配置文件只在你点按钮时改动并先备份；安装、卸载、结束进程等操作都会先显示要执行的命令。")
                    .font(.uiCallout).foregroundStyle(Theme.ink3)
                Text("鼠标增强的功能设计参考了 Mac Mouse Fix，显示器亮度参考了 MonitorControl，代码均为独立实现。")
                    .font(.uiCallout).foregroundStyle(Theme.ink3)
            }
        }
    }

    private func open(_ s: String) {
        if let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }
}

/// 登录时启动（使用系统的 SMAppService）
/// 开机自启（SMAppService 登录项）
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    /// 打开 / 关闭；失败时返回给用户看的说明
    @discardableResult
    static func set(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            return L("设置失败：\(error.localizedDescription)。建议先把大肥鱼管家拷贝到“应用程序”文件夹再开启。")
        }
        if on && SMAppService.mainApp.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return L("需要在“系统设置 › 通用 › 登录项”中允许大肥鱼管家。")
        }
        return nil
    }

    /// 首次运行新版本时默认开启一次开机自启（之后完全按用户的选择来）
    static func applyDefaultOnce() {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "launchAtLoginDefaultApplied") else { return }
        d.set(true, forKey: "launchAtLoginDefaultApplied")
        if !isEnabled { set(true) }
    }

    /// App 换了位置（改名为 Dafeiyu.app、移到“应用程序”）后，系统记的登录项可能还指向旧位置：重新登记一次
    static func refreshLocationIfMoved() {
        let d = UserDefaults.standard
        let path = Bundle.main.bundlePath
        defer { d.set(path, forKey: "loginItemBundlePath") }
        guard d.string(forKey: "loginItemBundlePath") != path, isEnabled else { return }
        try? SMAppService.mainApp.unregister()
        try? SMAppService.mainApp.register()
    }
}

struct LaunchAtLoginToggle: View {
    @State private var enabled = LoginItem.isEnabled
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { enabled }, set: { on in
                error = LoginItem.set(on)
                enabled = LoginItem.isEnabled
            })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("开机自启")
                    Text("登录系统后自动在后台运行，不弹出窗口")
                        .font(.uiCaption).foregroundStyle(Theme.ink3)
                }
            }
            if let error {
                Text(error).font(.uiCaption).foregroundStyle(Theme.warn)
            }
        }
        .onAppear { enabled = LoginItem.isEnabled }
    }
}

/// 通知里系统监控的几项：过热降频提醒，以及 CPU 占用、CPU 温度、内存、启动盘的负载提醒（各自的上限、提示音、要不要重复提醒）
private struct MonitorAlertSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.prefs
        Toggle(isOn: $prefs.notifyThermal) {
            VStack(alignment: .leading, spacing: 2) {
                Text("过热降频提醒")
                Text("Mac 热到系统开始降低 CPU、GPU 频率时提醒一次；降下来 5 分钟以后再热起来才会再提醒。不用开着菜单栏监控。")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("系统负载提醒")
                Text("连续 30 秒超过上限才提醒，回落一会儿以后才会再提醒；开着任何一项时，菜单栏监控关着也会在后台采样（很省电）。")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
            ForEach(LoadAlertKind.allCases, id: \.self) { kind in
                row(kind)
            }
            if prefs.anyLoadAlert {
                HStack(spacing: 16) {
                    Toggle("提示音", isOn: $prefs.alertSound).toggleStyle(.checkbox)
                    Toggle("一直高着就每 5 分钟再提醒", isOn: $prefs.alertRepeat).toggleStyle(.checkbox)
                    Spacer()
                }
                .padding(.leading, 22)
            }
        }
    }

    private func row(_ kind: LoadAlertKind) -> some View {
        let prefs = model.prefs
        let on = prefs.alertEnabled(kind)
        let unit = prefs.tempUnit
        let isTemp = kind == .temperature
        // 温度按选的单位显示和调整（存的是摄氏度）
        let shown = Binding<Double>(
            get: { isTemp ? unit.value(prefs.alertLimit(kind)).rounded() : prefs.alertLimit(kind) },
            set: { prefs.setAlertLimit(kind, isTemp ? unit.celsius($0) : $0) })
        let range = isTemp ? unit.value(kind.range.lowerBound).rounded()...unit.value(kind.range.upperBound).rounded() : kind.range
        return HStack(spacing: 10) {
            Toggle(title(kind), isOn: Binding(get: { on }, set: {
                prefs.setAlertEnabled(kind, $0)
                model.monitor.refreshRunning()
            }))
            .toggleStyle(.checkbox)
            Spacer()
            if on {
                Text("超过").foregroundStyle(Theme.ink3)
                Stepper(value: shown, in: range, step: 5) {
                    Text(verbatim: isTemp ? "\(Int(shown.wrappedValue))\(unit.symbol)" : "\(Int(shown.wrappedValue))%")
                        .monospacedDigit().frame(minWidth: 44, alignment: .trailing)
                }
                .fixedSize()
            }
        }
        .padding(.leading, 22)
    }

    private func title(_ kind: LoadAlertKind) -> String {
        switch kind {
        case .cpu: return L("CPU 占用")
        case .temperature: return L("CPU 温度")
        case .memory: return L("内存占用")
        case .disk: return L("启动盘已用")
        }
    }
}

/// 通知里任务看板的两项：任务提醒、每日任务摘要（几点发）
private struct TaskNotificationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var prefs = model.prefs
        Toggle(isOn: Binding(get: { prefs.notifyTasks }, set: {
            prefs.notifyTasks = $0
            model.taskBoard.scheduleReminders()
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("任务提醒")
                Text("到了任务上设的提醒时间（没设提醒、截止带着具体时间的，到截止时间）发通知；通知上可以直接点“完成”或“1 小时后提醒”。AI 工具通过 MCP 新建的任务也会按时提醒。")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        }
        Toggle(isOn: Binding(get: { prefs.taskDigestEnabled }, set: {
            prefs.taskDigestEnabled = $0
            model.taskBoard.scheduleReminders()
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("每日任务摘要")
                Text("每天在这个时间说一声今天到期几项、逾期几项；那天没有到期和逾期的任务就不发。")
                    .font(.uiCaption).foregroundStyle(Theme.ink3)
            }
        }
        if prefs.taskDigestEnabled {
            HStack {
                Text("几点发")
                Spacer()
                DatePicker("", selection: Binding(get: {
                    Calendar.current.date(bySettingHour: prefs.taskDigestMinutes / 60, minute: prefs.taskDigestMinutes % 60, second: 0, of: Date()) ?? Date()
                }, set: { d in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                    prefs.taskDigestMinutes = (c.hour ?? 9) * 60 + (c.minute ?? 0)
                    model.taskBoard.scheduleReminders()
                }), displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.field)
                .fixedSize()
            }
        }
    }
}
