import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Observation
import PomeloCore
import SwiftUI

/// 启动器（类似 Raycast）：全局快捷键唤出的浮动搜索框，搜索应用、文件、大肥鱼管家的功能、系统命令和剪贴板历史。
@MainActor
@Observable
final class LauncherController {
    static let size = NSSize(width: 760, height: 480)
    private static let launcherHotKeyID: UInt32 = 1
    private static let clipboardHotKeyID: UInt32 = 2

    @ObservationIgnored unowned let app: AppModel

    var query = "" {
        didSet { if query != oldValue { queryChanged() } }
    }
    var mode: LauncherMode = .root
    private(set) var sections: [LauncherSection] = []
    var selectedID: String?
    var showingActions = false
    var actionIndex = 0
    var confirming: PendingConfirm?
    private(set) var toast: String?
    /// 每次打开都会变，让搜索框重新获得焦点
    private(set) var focusToken = 0
    /// 输入法正在组字（拼音还没上屏）。这时 query 还是空的，搜索框要藏起占位文字
    private(set) var isComposing = false
    private(set) var isVisible = false
    /// 快捷键注册失败（被其他应用占用）时的说明，设置页显示
    private(set) var hotKeyError: String?
    private(set) var clipboardHotKeyError: String?

    let clipboard: ClipboardHistory
    @ObservationIgnored let appIndex = AppIndex()
    @ObservationIgnored let fileSearch = FileSearch()
    @ObservationIgnored let usage = LauncherUsage()
    @ObservationIgnored private var panel: LauncherPanel?
    @ObservationIgnored private var keyMonitor: Any?
    /// 打开启动器之前的前台应用（粘贴的目标）
    @ObservationIgnored private(set) var previousApp: NSRunningApplication?
    @ObservationIgnored private var toastWork: DispatchWorkItem?
    @ObservationIgnored private var appIconPaths: [String: String] = [:]

    struct PendingConfirm {
        let action: LauncherAction
        let confirm: LauncherConfirm
        let itemID: String?
    }

    init(app: AppModel) {
        self.app = app
        clipboard = ClipboardHistory(retentionDays: app.prefs.clipboardRetentionDays)
        appIndex.onUpdate = { [weak self] in self?.refresh(keepSelection: true) }
        fileSearch.onUpdate = { [weak self] in self?.refresh(keepSelection: true) }
    }

    // MARK: - 启动与设置

    func start() {
        applySettings()
        appIndex.refreshIfNeeded()
    }

    /// 设置改变后调用：注册 / 注销快捷键，开关剪贴板记录
    func applySettings() {
        let p = app.prefs
        let center = HotKeyCenter.shared
        if p.launcherEnabled {
            let ok = center.register(id: Self.launcherHotKeyID, combo: p.launcherHotKey) { [weak self] in self?.toggle(.root) }
            hotKeyError = ok ? nil : Self.inUseMessage(p.launcherHotKey)
        } else {
            center.unregister(id: Self.launcherHotKeyID)
            hotKeyError = nil
            hide()
        }
        if p.launcherEnabled && p.clipboardEnabled {
            clipboard.start()
            let ok = center.register(id: Self.clipboardHotKeyID, combo: p.clipboardHotKey) { [weak self] in self?.toggle(.clipboard) }
            clipboardHotKeyError = ok ? nil : Self.inUseMessage(p.clipboardHotKey)
        } else {
            clipboard.stop()
            center.unregister(id: Self.clipboardHotKeyID)
            clipboardHotKeyError = nil
        }
        if clipboard.retentionDays != p.clipboardRetentionDays { clipboard.retentionDays = p.clipboardRetentionDays }
    }

    private static func inUseMessage(_ combo: KeyCombo?) -> String {
        L("\(combo?.display ?? L("这个快捷键"))已被系统或其他应用（例如 Raycast、Alfred、输入法）占用，请换一个。")
    }

    // MARK: - 显示与隐藏

    func toggle(_ mode: LauncherMode = .root) {
        if isVisible && self.mode == mode { hide(); return }
        show(mode)
    }

    func show(_ mode: LauncherMode = .root, query: String = "") {
        guard app.prefs.launcherEnabled else { return }
        if !isVisible {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        }
        appIndex.refreshIfNeeded()
        reloadDevItems()
        showingActions = false
        confirming = nil
        self.mode = mode
        if self.query != query { self.query = query } else { refresh() }
        selectFirst()

        let panel = self.panel ?? makePanel()
        panel.appearance = switch app.prefs.appearanceMode.colorScheme {
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        default: nil
        }
        if !isVisible { position(panel) }
        isComposing = panel.searchEditor.hasMarkedText()
        panel.makeKeyAndOrderFront(nil)
        isVisible = true
        focusToken += 1
        installKeyMonitor()
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        showingActions = false
        confirming = nil
        fileSearch.cancel()
        panel?.orderOut(nil)
    }

    func back() {
        guard mode != .root else { return }
        mode = .root
        if query.isEmpty { refresh() } else { query = "" }
        selectFirst()
    }

    func makePanel() -> LauncherPanel {
        let p = buildPanel()
        p.onResignKey = { [weak self] in self?.hide() }
        panel = p
        return p
    }

    /// 建好面板并接上内容（正式面板和自检用的屏幕外面板共用）
    func buildPanel() -> LauncherPanel {
        let p = LauncherPanel(size: Self.size)
        p.searchEditor.onComposingChange = { [weak self] composing in
            guard let self, self.isComposing != composing else { return }
            self.isComposing = composing
        }
        p.setRoot(LauncherView().environment(self).environment(app))
        return p
    }

    /// 放在鼠标所在屏幕的上方居中（和 Spotlight / Raycast 的位置类似）
    private func position(_ p: NSPanel) {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        let size = Self.size
        let y = vf.maxY - size.height - vf.height * 0.16
        p.setFrame(NSRect(x: vf.midX - size.width / 2, y: max(vf.minY, y), width: size.width, height: size.height), display: false)
    }

    // MARK: - 键盘

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] incoming in
            nonisolated(unsafe) let event = incoming
            guard let self else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard self.isVisible, let panel = self.panel, event.window === panel else { return false }
                // 正在用输入法打字（有未上屏的拼音）时，按键交给输入法
                if let editor = panel.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
                return self.handleKey(event)
            }
            return handled ? nil : event
        }
    }

    /// 返回 true 表示按键已处理
    func handleKey(_ e: NSEvent) -> Bool {
        let code = Int(e.keyCode)
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let isReturn = code == kVK_Return || code == kVK_ANSI_KeypadEnter

        if let c = confirming {
            if isReturn { confirming = nil; confirmPending(c) }
            else if code == kVK_Escape { confirming = nil }
            return true
        }

        if showingActions {
            let actions = selectedItem?.actions ?? []
            switch code {
            case kVK_UpArrow: actionIndex = max(0, actionIndex - 1)
            case kVK_DownArrow: actionIndex = min(max(0, actions.count - 1), actionIndex + 1)
            case kVK_Escape: showingActions = false
            case kVK_ANSI_K where flags == .command: showingActions = false
            default:
                if isReturn && flags.isEmpty {
                    showingActions = false
                    if actions.indices.contains(actionIndex) { perform(actions[actionIndex]) }
                } else if let a = actions.first(where: { $0.shortcut?.matches(e) == true }) {
                    showingActions = false
                    perform(a)
                }
            }
            return true
        }

        switch code {
        case kVK_Escape:
            if !query.isEmpty { query = "" } else if mode != .root { back() } else { hide() }
            return true
        case kVK_UpArrow:
            move(-1); return true
        case kVK_DownArrow:
            move(1); return true
        case kVK_ANSI_P where flags == .control:
            move(-1); return true
        case kVK_ANSI_N where flags == .control:
            move(1); return true
        case kVK_ANSI_K where flags == .command:
            if selectedItem?.actions.isEmpty == false { actionIndex = 0; showingActions = true }
            return true
        case kVK_ANSI_W where flags == .command:
            hide(); return true
        case kVK_ANSI_Comma where flags == .command:
            handle(openPomelo(.settings)); return true
        case kVK_Delete where flags.isEmpty && query.isEmpty && mode != .root:
            back(); return true
        default:
            break
        }

        guard let item = selectedItem else { return isReturn }
        if let a = item.actions.first(where: { $0.shortcut?.matches(e) == true }) {
            perform(a); return true
        }
        if isReturn {
            if flags.isEmpty, let a = item.actions.first { perform(a) }
            else if flags == .command, item.actions.count > 1 { perform(item.actions[1]) }
            return true
        }
        return false
    }

    // MARK: - 选择与执行

    var flatItems: [LauncherItem] { sections.flatMap(\.items) }

    var selectedItem: LauncherItem? {
        guard let selectedID else { return nil }
        return flatItems.first { $0.id == selectedID }
    }

    func select(_ id: String) {
        selectedID = id
        showingActions = false
    }

    func selectFirst() { selectedID = flatItems.first?.id }

    func move(_ delta: Int) {
        let items = flatItems
        guard !items.isEmpty else { return }
        let i = items.firstIndex { $0.id == selectedID } ?? -1
        let next = min(max(0, i + delta), items.count - 1)
        selectedID = items[next].id
    }

    /// 点击：第一次选中，再点一次执行
    func click(_ item: LauncherItem) {
        if selectedID == item.id, let a = item.actions.first { perform(a) } else { select(item.id) }
    }

    func runAction(at index: Int) {
        let actions = selectedItem?.actions ?? []
        showingActions = false
        if actions.indices.contains(index) { perform(actions[index]) }
    }

    func perform(_ a: LauncherAction) {
        if let c = a.confirm {
            confirming = PendingConfirm(action: a, confirm: c, itemID: selectedID)
            return
        }
        execute(a, itemID: selectedID)
    }

    func confirmPending(_ p: PendingConfirm) { execute(p.action, itemID: p.itemID) }

    private func execute(_ a: LauncherAction, itemID: String?) {
        if let id = itemID, mode == .root || mode == .files {
            usage.record(id.hasPrefix("recent:") ? String(id.dropFirst(7)) : id)
        }
        handle(a.run())
    }

    private func handle(_ outcome: LauncherOutcome) {
        switch outcome {
        case .close:
            hide()
        case .closeWithHUD(let text):
            hide()
            LauncherHUD.show(text, appearance: app.prefs.appearanceMode.colorScheme)
        case .reload:
            refresh(keepSelection: true)
        case .toast(let text):
            showToast(text)
            refresh(keepSelection: true)
        case .push(let m, let q):
            mode = m
            if query != q { query = q } else { refresh() }
            selectFirst()
        case .none:
            break
        }
    }

    func showToast(_ text: String) {
        toast = text
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.toast = nil } }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: work)
    }

    // MARK: - 列表

    private func queryChanged() {
        showingActions = false
        refresh()
        selectFirst()
    }

    func refresh(keepSelection: Bool = false) {
        let old = selectedID
        switch mode {
        case .root: sections = rootSections()
        case .clipboard: sections = clipboardSections()
        case .files: sections = fileSections()
        case .runningApps: sections = runningAppSections()
        }
        let ids = flatItems.map(\.id)
        if keepSelection, let old, ids.contains(old) { selectedID = old } else if !ids.contains(selectedID ?? "") { selectedID = ids.first }
        if !ids.contains(selectedID ?? "") { selectedID = ids.first }
    }

    var isSearchingFiles: Bool { fileSearch.isSearching && (mode == .root || mode == .files) }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    private func rootSections() -> [LauncherSection] {
        let q = trimmedQuery
        let pomelo = pomeloCommands()
        let system = systemCommands()
        let commands = pomelo + system
        let apps = appItems()
        let repos = repoItems()
        let scripts = scriptItems(q)
        if q.isEmpty {
            fileSearch.cancel()
            var out: [LauncherSection] = []
            let recent = (apps + commands + repos + scripts).filter { usage.hasUsed($0.id) }
                .sorted { usage.bonus($0.id) > usage.bonus($1.id) }.prefix(5)
                .map { item -> LauncherItem in var copy = item; copy.id = "recent:" + item.id; return copy }
            if !recent.isEmpty { out.append(LauncherSection(id: "recent", title: L("最近使用"), items: recent)) }
            out.append(LauncherSection(id: "pomelo", title: ThemeSkin.current.appName, items: pomelo))
            out.append(LauncherSection(id: "system", title: L("系统"), items: system))
            return out
        }
        var out: [LauncherSection] = []
        if let quick = brightnessQuickItem(q) { out.append(LauncherSection(id: "quick", title: L("亮度"), items: [quick])) }
        if let quick = aiQuickItem(q) { out.append(LauncherSection(id: "quick-ai", title: L("AI 用量"), items: [quick])) }
        let tools = devToolItems(q) + portItems(q)
        if !tools.isEmpty { out.append(LauncherSection(id: "tools", title: L("开发小工具"), items: tools)) }
        var scored: [(LauncherItem, Int)] = []
        for item in apps + commands {
            if let s = SearchMatcher.score(q, keys: item.keys) { scored.append((item, s + usage.bonus(item.id))) }
        }
        scored.sort { $0.1 > $1.1 }
        if !scored.isEmpty { out.append(LauncherSection(id: "results", title: L("结果"), items: scored.prefix(30).map(\.0))) }
        func best(_ items: [LauncherItem], _ limit: Int) -> [LauncherItem] {
            items.compactMap { item in SearchMatcher.score(q, keys: item.keys).map { (item, $0 + usage.bonus(item.id)) } }
                .sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
        }
        let repoHits = best(repos, 6)
        if !repoHits.isEmpty { out.append(LauncherSection(id: "repos", title: L("项目"), items: repoHits)) }
        let scriptHits = best(scripts, 6)
        if !scriptHits.isEmpty { out.append(LauncherSection(id: "scripts", title: L("脚本"), items: scriptHits)) }
        if app.prefs.launcherSearchFiles {
            fileSearch.search(q, limit: 8)
            let files = fileSearch.results.map(fileItem)
            if !files.isEmpty { out.append(LauncherSection(id: "files", title: L("文件"), items: files)) }
            if q.count >= 2 {
                out.append(LauncherSection(id: "more", title: "", items: [LauncherItem(
                    id: "cmd:search-files", title: L("在所有文件中搜索“\(q)”"), icon: .symbol("doc.text.magnifyingglass", Theme.sky),
                    accessory: L("文件"), actions: [LauncherAction(title: L("搜索文件"), symbol: "magnifyingglass") { .push(.files, query: q) }])]))
            }
        }
        return out
    }

    /// “亮度 60”“亮度 +10”“brightness 30”“ld 80”：直接调所有显示器
    private func brightnessQuickItem(_ q: String) -> LauncherItem? {
        let lower = q.lowercased()
        guard let prefix = ["亮度", "brightness", "liangdu", "ld"].first(where: { lower.hasPrefix($0) }) else { return nil }  // l10n:keep 输入前缀
        var rest = String(lower.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        if rest.hasSuffix("%") { rest.removeLast() }
        guard !rest.isEmpty, let number = Double(rest), !app.display.items.isEmpty else { return nil }
        let relative = rest.hasPrefix("+") || rest.hasPrefix("-")
        let display = app.display
        let title = relative ? L("所有显示器亮度 \(rest)%") : L("所有显示器亮度设为 \(Int(min(100, max(0, number))))%")
        return LauncherItem(
            id: "quick:brightness", title: title, subtitle: display.items.map { "\($0.device.name) \($0.brightness.map { "\(Int($0.rounded()))%" } ?? "—")" }.joined(separator: " · "),
            icon: .symbol("sun.max.fill", Theme.amber), accessory: L("显示器"),
            actions: [LauncherAction(title: L("调节"), symbol: "sun.max") {
                for item in display.items {
                    display.setBrightness(relative ? (item.brightness ?? 50) + number : number, for: item.id)
                }
                return .closeWithHUD(relative ? L("亮度 \(rest)%") : L("亮度 \(Int(min(100, max(0, number))))%"))
            }])
    }

    /// “额度”“余量”“token”“quota”：直接显示各个订阅还剩多少、今天用了多少 token
    private func aiQuickItem(_ q: String) -> LauncherItem? {
        let lower = q.lowercased().trimmingCharacters(in: .whitespaces)
        let words = ["额度", "余量", "用量", "quota", "usage", "token", "tokens", "edu", "yuliang"]  // l10n:keep 输入的关键词
        guard lower == "ai" || words.contains(where: { lower.count >= 2 && ($0.hasPrefix(lower) || lower.hasPrefix($0)) }) else { return nil }
        let ai = app.aiUsage
        let quota = ai.accounts.prefix(3).map { "\($0.name) " + L("剩 \(Int((100 - $0.fullest).rounded()))%") }
        var sub: [String] = []
        if let t = ai.tokens {
            sub.append(L("今日 \(TokenFormat.short(t.today.total.total)) token"))
            sub.append(L("近 7 天 \(TokenFormat.short(t.week.total.total))"))
        }
        if let a = ai.accounts.first, let w = a.tightest, w.resetsAt != nil { sub.append(AIQuota.resetText(w.resetsAt)) }
        return LauncherItem(
            id: "quick:ai", title: quota.isEmpty ? L("还没有读到订阅额度") : quota.joined(separator: " · "),
            subtitle: sub.joined(separator: " · "), icon: .symbol("chart.bar.xaxis", Theme.accent), accessory: L("AI 用量"),
            actions: [LauncherAction(title: L("打开 AI 用量"), symbol: "arrow.up.right") { [weak self] in
                self?.openPomelo(.aiUsage) ?? .close
            }])
    }

    private func fileSections() -> [LauncherSection] {
        let q = trimmedQuery
        fileSearch.search(q, limit: 60)
        let files = fileSearch.results.map(fileItem)
        return files.isEmpty ? [] : [LauncherSection(id: "files", title: L("文件"), items: files)]
    }

    // MARK: 应用

    private func appItems() -> [LauncherItem] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
        return appIndex.apps.map { appItem($0, running: running.contains($0.path)) }
    }

    private func appItem(_ a: LaunchableApp, running: Bool) -> LauncherItem {
        let path = a.path
        var actions: [LauncherAction] = [
            LauncherAction(title: L("打开"), symbol: "arrow.up.forward.app") {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
                return .close
            },
            LauncherAction(title: L("在访达中显示"), symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                return .close
            },
            LauncherAction(title: L("复制路径"), symbol: "doc.on.doc", shortcut: .copyPath) { [weak self] in
                self?.copyText(path) ?? .none
            },
        ]
        let isProtected = ProtectedSoftware.matches(a.bundleID) || ProtectedSoftware.matches(a.name)
        if running && !isProtected, let proc = runningApp(path: path) {
            actions.append(LauncherAction(title: L("退出 \(a.name)"), symbol: "xmark.circle") {
                proc.terminate()
                return .closeWithHUD(L("已退出 \(a.name)"))
            })
        }
        if !a.isSystem && !a.isWrappediOS && !isProtected && a.bundleID != app.ownBundleID {
            let bid = a.bundleID
            actions.append(LauncherAction(title: L("用\(ThemeSkin.current.appName)卸载…"), symbol: "xmark.app") { [weak self] in
                guard let self else { return .none }
                let outcome = self.openPomelo(.uninstaller)
                self.app.uninstaller.select(bundleID: bid)
                return outcome
            })
        }
        return LauncherItem(id: "app:" + a.bundleID.lowercased(), title: a.name, icon: .file(path), accessory: L("应用"),
                            badge: running ? Theme.ok : nil, actions: actions, keys: a.keys)
    }

    private func runningApp(path: String) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == path }
    }

    // MARK: 文件

    private func fileItem(_ path: String) -> LauncherItem {
        let isDir = Paths.isDirectory(path) && !path.hasSuffix(".app")
        var actions: [LauncherAction] = [
            LauncherAction(title: L("打开"), symbol: "arrow.up.forward.square") {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
                return .close
            },
            LauncherAction(title: L("在访达中显示"), symbol: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                return .close
            },
            LauncherAction(title: L("复制路径"), symbol: "doc.on.doc", shortcut: .copyPath) { [weak self] in
                self?.copyText(path) ?? .none
            },
        ]
        if isDir {
            actions.append(LauncherAction(title: L("用空间透镜分析"), symbol: "circle.hexagongrid") { [weak self] in
                guard let self else { return .none }
                let outcome = self.openPomelo(.spaceLens)
                self.app.spaceLens.scan(path: path)
                return outcome
            })
        }
        let name = Paths.name(path)
        actions.append(LauncherAction(
            title: L("移到废纸篓"), symbol: "trash", shortcut: .remove, destructive: true,
            confirm: LauncherConfirm(title: L("把“\(name)”移到废纸篓？"), message: L("\(Paths.display(path))\n可以从废纸篓恢复。"), button: L("移到废纸篓"))
        ) { [weak self] in
            self?.trash(path)
            return .none
        })
        return LauncherItem(id: "file:" + path, title: name, subtitle: Paths.display(Paths.parent(path)), icon: .file(path),
                            accessory: isDir ? L("文件夹") : L("文件"), actions: actions)
    }

    /// 移到废纸篓：走和其他模块相同的删除引擎与路径安全检查（系统和受保护目录会被拒绝）
    private func trash(_ path: String) {
        let appearance = app.prefs.appearanceMode.colorScheme
        Task.detached(priority: .userInitiated) {
            let report = Remover().remove(CleanTarget(path: path), method: .trash, origin: .user)
            await MainActor.run {
                if let f = report.failures.first {
                    self.showToast(L("没能移到废纸篓：\(f.reason)"))
                } else {
                    LauncherHUD.show(L("已移到废纸篓：\(Paths.name(path))"), symbol: "trash", appearance: appearance)
                    self.hide()
                }
            }
        }
    }

    private func copyText(_ s: String) -> LauncherOutcome {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        return .closeWithHUD(L("已复制"))
    }

    // MARK: 大肥鱼管家的功能

    /// 打开主窗口的某个页面，可选开始扫描（扫描都是只读的）
    @discardableResult
    func openPomelo(_ section: AppSection, scan: Bool = false) -> LauncherOutcome {
        hide()
        app.section = section
        app.openMainWindow()
        if scan { app.startScan(section) }
        return .none
    }

    private func pomeloCommands() -> [LauncherItem] {
        var items: [LauncherItem] = []
        let d = app.disk
        items.append(LauncherItem(
            id: "cmd:disk", title: L("磁盘：可用 \(ByteFormat.string(d.free))"),
            subtitle: L("\(d.volumeName) · 已用 \(Int((d.usedFraction * 100).rounded()))% · 共 \(ByteFormat.string(d.total))"),
            icon: .symbol("internaldrive", Theme.disk), accessory: ThemeSkin.current.appName,
            actions: [
                LauncherAction(title: L("用空间透镜分析"), symbol: "circle.hexagongrid") { [weak self] in
                    self?.openPomelo(.spaceLens, scan: true) ?? .none
                },
                LauncherAction(title: L("智能清理"), symbol: "sparkles") { [weak self] in
                    self?.openPomelo(.junk, scan: true) ?? .none
                },
            ],
            keys: SearchMatcher.keys(for: ["磁盘空间", "disk space", "存储空间", "storage", "可用空间"])))  // l10n:keep 搜索关键词

        let english: [AppSection: String] = [
            .junk: "Smart Clean junk cache", .spaceLens: "Space Lens disk usage", .largeFiles: "Large Files",
            .duplicates: "Duplicates", .similarPhotos: "Similar Photos", .uninstaller: "Uninstall Apps uninstaller",
            .projects: "Project Cleanup node_modules", .monitor: "System Monitor activity cpu memory",
            .mouse: "Mouse smooth scrolling buttons Mac Mouse Fix 鼠标 平滑滚动 侧键",  // l10n:keep 搜索关键词
            .display: "Display brightness monitor DDC 显示器 亮度 对比度",  // l10n:keep 搜索关键词
            .environment: "Dev environment doctor PATH node python rust go java 开发环境 体检 版本",  // l10n:keep 搜索关键词
            .repos: "Projects repos git 项目 仓库",  // l10n:keep 搜索关键词
            .extensions: "Extensions packages homebrew brew npm MCP vscode cursor 扩展 插件 包",  // l10n:keep 搜索关键词
            .services: "Services ports docker containers 端口 服务 容器",  // l10n:keep 搜索关键词
            .aiUsage: "AI usage tokens quota limits Claude Codex 用量 额度 余量 token 消耗",  // l10n:keep 搜索关键词
            .speedTest: "Speed test disk network internet bandwidth wifi 测速 网速 磁盘速度 硬盘 读写 带宽",  // l10n:keep 搜索关键词
            .wallpaper: "Wallpaper desktop background anime danbooru bing wikimedia 4k 壁纸 桌面 背景 换壁纸 二次元 动漫 必应 维基 竖屏",  // l10n:keep 搜索关键词
        ]
        let scannable: Set<AppSection> = [.junk, .spaceLens, .largeFiles, .projects]
        for s in AppSection.allCases where s != .settings {
            var actions = [LauncherAction(title: L("打开\(s.title)"), symbol: "arrow.up.forward.app") { [weak self] in
                self?.openPomelo(s) ?? .none
            }]
            if scannable.contains(s) {
                actions.insert(LauncherAction(title: L("打开并开始扫描"), symbol: "magnifyingglass") { [weak self] in
                    self?.openPomelo(s, scan: true) ?? .none
                }, at: 0)
            }
            if s == .wallpaper {
                actions.insert(LauncherAction(title: L("换一张壁纸"), symbol: "shuffle") { [weak self] in
                    self?.app.wallpaper.next()
                    return .closeWithHUD(L("正在换壁纸…"))
                }, at: 0)
            }
            if s == .speedTest {
                actions.insert(contentsOf: [
                    LauncherAction(title: L("测网速"), symbol: "network") { [weak self] in
                        _ = self?.openPomelo(.speedTest)
                        self?.app.speedTest.appear()
                        self?.app.speedTest.run("net")
                        return .none
                    },
                    LauncherAction(title: L("测磁盘速度"), symbol: "internaldrive") { [weak self] in
                        _ = self?.openPomelo(.speedTest)
                        self?.app.speedTest.appear()
                        self?.app.speedTest.run("disk")
                        return .none
                    },
                ], at: 0)
            }
            items.append(LauncherItem(id: "cmd:section." + s.rawValue, title: s.title, subtitle: s.subtitle,
                                      icon: .symbol(s.symbol, Theme.accent), accessory: ThemeSkin.current.appName, actions: actions,
                                      keys: SearchMatcher.keys(for: [s.title, english[s] ?? "", s.subtitle])))
        }

        for item in app.display.items {
            let id = item.id
            let display = app.display
            let current = item.brightness.map { L("当前 \(Int($0.rounded()))%") } ?? L("读不到亮度")
            items.append(LauncherItem(
                id: "cmd:brightness.\(item.device.name)", title: L("亮度：\(item.device.name)"),
                subtitle: L("\(current) · \(item.device.method.title) · ↩ 调亮 · ⌘↩ 调暗"),
                icon: .symbol("sun.max", Theme.amber), accessory: L("显示器"),
                actions: [
                    LauncherAction(title: L("调亮一档"), symbol: "sun.max") {
                        display.setBrightness((display.items.first { $0.id == id }?.brightness ?? 50) + DisplayController.step, for: id)
                        return .reload
                    },
                    LauncherAction(title: L("调暗一档"), symbol: "sun.min") {
                        display.setBrightness((display.items.first { $0.id == id }?.brightness ?? 50) - DisplayController.step, for: id)
                        return .reload
                    },
                    LauncherAction(title: L("最亮"), symbol: "sun.max.fill") { display.setBrightness(100, for: id); return .reload },
                    LauncherAction(title: "50%", symbol: "circle.lefthalf.filled") { display.setBrightness(50, for: id); return .reload },
                    LauncherAction(title: L("打开显示器设置"), symbol: "gearshape") { [weak self] in self?.openPomelo(.display) ?? .none },
                ],
                keys: SearchMatcher.keys(for: ["亮度 \(item.device.name)", "brightness display 显示器 屏幕亮度", "调亮 调暗"])))  // l10n:keep 搜索关键词
        }

        let mouse = app.mouse
        items.append(LauncherItem(
            id: "cmd:mouse-toggle", title: mouse.settings.enabled ? L("关闭鼠标增强") : L("打开鼠标增强"),
            subtitle: L("平滑滚动、侧键和拖动手势 · 当前：\(mouse.statusText)"),
            icon: .symbol("computermouse", Theme.accent), accessory: ThemeSkin.current.appName,
            actions: [
                LauncherAction(title: mouse.settings.enabled ? L("关闭鼠标增强") : L("打开鼠标增强"), symbol: "power") {
                    mouse.toggleEnabled()
                    return .closeWithHUD(mouse.settings.enabled ? L("鼠标增强已打开") : L("鼠标增强已关闭"))
                },
                LauncherAction(title: L("打开鼠标增强设置"), symbol: "gearshape") { [weak self] in
                    self?.openPomelo(.mouse) ?? .none
                },
            ],
            keys: SearchMatcher.keys(for: ["鼠标增强 开关", "toggle mouse smooth scrolling", "平滑滚动", "Mac Mouse Fix"])))  // l10n:keep 搜索关键词

        if app.prefs.clipboardEnabled {
            let hotkey = app.prefs.clipboardHotKey.map { " · \($0.display)" } ?? ""
            items.append(LauncherItem(
                id: "cmd:clipboard", title: L("剪贴板历史"), subtitle: L("\(clipboard.entries.count) 条记录\(hotkey)"),
                icon: .symbol("doc.on.clipboard", Theme.purple), accessory: ThemeSkin.current.appName,
                actions: [LauncherAction(title: L("打开剪贴板历史"), symbol: "doc.on.clipboard") { .push(.clipboard) }],
                keys: SearchMatcher.keys(for: ["剪贴板历史", "clipboard history", "粘贴板"])))  // l10n:keep 搜索关键词
        }
        items.append(LauncherItem(
            id: "cmd:settings", title: L("\(ThemeSkin.current.appName)设置"), subtitle: L("启动器快捷键、剪贴板、清理方式"), icon: .symbol("gearshape", Theme.ink3),
            accessory: ThemeSkin.current.appName,
            actions: [LauncherAction(title: L("打开设置"), symbol: "gearshape") { [weak self] in self?.openPomelo(.settings) ?? .none }],
            keys: SearchMatcher.keys(for: ["大肥鱼管家设置", "大肥鱼", "奶蛙管家设置", "奶蛙", "dafeiyu settings preferences", "naiwa", "pomelo", "偏好设置", "快捷键"])))  // l10n:keep 搜索关键词
        items.append(LauncherItem(
            id: "cmd:quit-pomelo", title: L("彻底退出\(ThemeSkin.current.appName)"), subtitle: L("包括菜单栏监控和启动器"), icon: .symbol("power", Theme.ink3),
            accessory: ThemeSkin.current.appName,
            actions: [LauncherAction(title: L("退出"), symbol: "power") {
                AppDelegate.quitCompletely()
                return .none
            }],
            keys: SearchMatcher.keys(for: ["彻底退出大肥鱼管家", "彻底退出奶蛙管家", "quit dafeiyu", "quit naiwa", "quit pomelo"])))  // l10n:keep 搜索关键词
        return items
    }

    // MARK: 系统命令

    private func systemCommands() -> [LauncherItem] {
        func item(_ id: String, _ title: String, _ subtitle: String?, _ symbol: String, _ color: Color,
                  _ keywords: [String], _ actions: [LauncherAction]) -> LauncherItem {
            LauncherItem(id: "sys:" + id, title: title, subtitle: subtitle, icon: .symbol(symbol, color), accessory: L("命令"),
                         actions: actions, keys: SearchMatcher.keys(for: [title] + keywords))
        }
        /// 先关掉启动器，再执行（锁屏、睡眠这类命令要等面板消失）
        func later(_ work: @escaping @MainActor () -> Void) -> LauncherOutcome {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated(work) }
            return .close
        }
        let scheme = app.prefs.appearanceMode.colorScheme
        func automationFailed(_ ok: Bool, _ msg: String) {
            guard !ok else { return }
            LauncherHUD.show(L("需要在“系统设置 › 隐私与安全性 › 自动化”里允许大肥鱼管家控制“系统事件”"),
                             symbol: "exclamationmark.triangle.fill", appearance: scheme)
        }

        var list: [LauncherItem] = []
        list.append(item("lock", L("锁定屏幕"), nil, "lock.fill", Theme.accent, ["lock screen"], [
            LauncherAction(title: L("锁定屏幕"), symbol: "lock.fill") { later { SystemCommands.lockScreen() } },
        ]))
        list.append(item("sleep", L("睡眠"), nil, "moon.zzz.fill", Theme.purple, ["sleep"], [
            LauncherAction(title: L("睡眠"), symbol: "moon.zzz.fill") { later { SystemCommands.sleep() } },
        ]))
        list.append(item("display-sleep", L("关闭显示器"), nil, "display", Theme.blue, ["display sleep", "息屏"], [  // l10n:keep 搜索关键词
            LauncherAction(title: L("关闭显示器"), symbol: "display") { later { SystemCommands.displaySleep() } },
        ]))
        let dark = SystemCommands.isDarkMode
        list.append(item("appearance", dark ? L("切换到浅色模式") : L("切换到深色模式"), L("系统外观"), dark ? "sun.max.fill" : "moon.fill",
                         Theme.amber, ["深色模式", "浅色模式", "暗黑模式", "dark mode", "light mode", "appearance"], [  // l10n:keep 搜索关键词
            LauncherAction(title: dark ? L("切换到浅色模式") : L("切换到深色模式"), symbol: "circle.lefthalf.filled") {
                SystemCommands.systemEvents("tell appearance preferences to set dark mode to not dark mode") { ok, msg in
                    automationFailed(ok, msg)
                }
                return .close
            },
        ]))
        let hidden = SystemCommands.showsHiddenFiles
        list.append(item("hidden-files", hidden ? L("不显示隐藏文件") : L("显示隐藏文件"), L("访达会重新打开"), hidden ? "eye.slash" : "eye",
                         Theme.teal, ["隐藏文件", "hidden files", "dotfiles"], [  // l10n:keep 搜索关键词
            LauncherAction(title: hidden ? L("不显示隐藏文件") : L("显示隐藏文件"), symbol: "eye") {
                SystemCommands.setShowsHiddenFiles(!hidden)
                return .closeWithHUD(hidden ? L("访达不再显示隐藏文件") : L("访达已显示隐藏文件"))
            },
        ]))
        let trashCount = SystemCommands.trashCount
        list.append(item("empty-trash", L("清空废纸篓"), trashCount.map { $0 == 0 ? L("废纸篓是空的") : L("\($0) 个项目") }, "trash.fill",
                         Theme.danger, ["empty trash", "废纸篓"], [  // l10n:keep 搜索关键词
            LauncherAction(
                title: L("清空废纸篓"), symbol: "trash.fill", destructive: true,
                confirm: LauncherConfirm(
                    title: L("清空废纸篓？"),
                    message: L10n.sentences(trashCount.map { L("废纸篓里的 \($0) 个项目会被永久删除，") } ?? L("废纸篓里的所有项目会被永久删除，"),
                                           L("无法恢复。")),
                    button: L("清空废纸篓"))
            ) {
                // 和智能清理里“清空废纸篓”相同的删除引擎，并记入清理记录
                Task.detached(priority: .userInitiated) {
                    let target = CleanTarget(path: Paths.join(Paths.home, ".Trash"), mode: .contents, allowUnlock: true)
                    let r = Remover().remove(target, method: .permanent, origin: .rule)
                    await MainActor.run {
                        self.app.recordCleanup(module: LKey("清空废纸篓"), report: r, items: 1)
                        let ok = r.failures.isEmpty && r.permissionDenied.isEmpty
                        let text = ok ? L("废纸篓已清空，释放了 \(ByteFormat.string(r.freedBytes))")
                                      : L("部分项目没能删除（可能需要完全磁盘访问权限）")
                        LauncherHUD.show(text, symbol: ok ? "trash" : "exclamationmark.triangle.fill", appearance: scheme)
                    }
                }
                return .close
            },
        ]))
        let volumes = SystemCommands.ejectableVolumes()
        list.append(item("eject", L("推出所有磁盘"), volumes.isEmpty ? L("没有可推出的磁盘") : volumes.map(\.lastPathComponent).joined(separator: L("、")),
                         "eject.fill", Theme.sky, ["eject", "u盘", "移动硬盘", "外接磁盘"], [  // l10n:keep 搜索关键词
            LauncherAction(title: L("推出所有磁盘"), symbol: "eject.fill") {
                let vols = SystemCommands.ejectableVolumes()
                guard !vols.isEmpty else { return .toast(L("没有可推出的磁盘")) }
                SystemCommands.eject(vols) { ok, failed in
                    let text = failed.isEmpty ? L("已推出 \(ok) 个磁盘") : L("\(failed.joined(separator: L("、"))) 正在使用，没能推出")
                    LauncherHUD.show(text, symbol: failed.isEmpty ? "eject" : "exclamationmark.triangle.fill", appearance: scheme)
                }
                return .close
            },
        ]))
        list.append(item("quit-apps", L("退出应用…"), L("选择要退出的应用"), "xmark.circle", Theme.orange, ["quit app", "force quit", "强制退出", "结束进程"], [  // l10n:keep 搜索关键词
            LauncherAction(title: L("选择应用"), symbol: "list.bullet") { .push(.runningApps) },
        ]))
        for (id, title, command, symbol, keywords) in [
            ("restart", L("重新启动"), "restart", "arrow.clockwise", ["restart", "reboot", "重启"]),  // l10n:keep 最后的数组是搜索关键词
            ("shutdown", L("关机"), "shut down", "power", ["shut down", "shutdown", "关闭电脑"]),  // l10n:keep 最后的数组是搜索关键词
            ("logout", L("注销"), "log out", "rectangle.portrait.and.arrow.right", ["log out", "logout", "退出登录"]),  // l10n:keep 最后的数组是搜索关键词
        ] {
            list.append(item(id, title, nil, symbol, Theme.danger, keywords, [
                LauncherAction(title: title, symbol: symbol, destructive: true,
                               confirm: LauncherConfirm(title: L("\(title)？"), message: L("未保存的内容可能会丢失。"), button: title)) {
                    SystemCommands.systemEvents(command) { ok, msg in automationFailed(ok, msg) }
                    return .close
                },
            ]))
        }
        return list
    }

    // MARK: 退出应用

    private func runningAppSections() -> [LauncherSection] {
        let me = ProcessInfo.processInfo.processIdentifier
        let q = trimmedQuery
        let apps = NSWorkspace.shared.runningApplications.filter { a in
            guard a.activationPolicy == .regular, a.processIdentifier != me, a.bundleIdentifier != "com.apple.finder" else { return false }
            // 安全软件、VPN 等不提供退出
            let bid = a.bundleIdentifier ?? ""
            return !ProtectedSoftware.matches(bid) && !ProtectedSoftware.matches(a.localizedName ?? "")
        }
        var items: [(LauncherItem, Int)] = []
        for a in apps {
            let name = a.localizedName ?? a.bundleIdentifier ?? L("应用")
            let keys = SearchMatcher.keys(for: [name, a.bundleIdentifier ?? ""])
            guard let score = SearchMatcher.score(q, keys: keys) else { continue }
            let icon: LauncherIcon = a.bundleURL.map { .file($0.path) } ?? .symbol("app", Theme.ink3)
            items.append((LauncherItem(
                id: "run:\(a.processIdentifier)", title: name, subtitle: a.isHidden ? L("已隐藏") : nil, icon: icon,
                accessory: a.isActive ? L("前台") : nil,
                actions: [
                    LauncherAction(title: L("退出 \(name)"), symbol: "xmark.circle") { [weak self] in
                        a.terminate()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            MainActor.assumeIsolated { self?.refresh(keepSelection: true) }
                        }
                        return .toast(L("已请求退出 \(name)"))
                    },
                    LauncherAction(title: L("强制退出 \(name)"), symbol: "exclamationmark.octagon", destructive: true,
                                   confirm: LauncherConfirm(title: L("强制退出 \(name)？"), message: L("未保存的内容会丢失。"), button: L("强制退出"))) { [weak self] in
                        a.forceTerminate()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            MainActor.assumeIsolated { self?.refresh(keepSelection: true) }
                        }
                        return .toast(L("已强制退出 \(name)"))
                    },
                ], keys: keys), score))
        }
        items.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.title.localizedStandardCompare($1.0.title) == .orderedAscending }
        return items.isEmpty ? [] : [LauncherSection(id: "running", title: L("正在运行"), items: items.map(\.0))]
    }

    // MARK: 剪贴板

    private func clipboardSections() -> [LauncherSection] {
        let q = SearchMatcher.normalize(query)
        let list = clipboard.entries.filter { q.isEmpty || SearchMatcher.normalize($0.searchText).contains(q) }
        let cal = Calendar.current
        var today: [LauncherItem] = [], yesterday: [LauncherItem] = [], earlier: [LauncherItem] = []
        for e in list {
            let item = clipItem(e)
            if cal.isDateInToday(e.date) { today.append(item) }
            else if cal.isDateInYesterday(e.date) { yesterday.append(item) }
            else { earlier.append(item) }
        }
        return [("today", L("今天"), today), ("yesterday", L("昨天"), yesterday), ("earlier", L("更早"), earlier)]
            .filter { !$0.2.isEmpty }
            .map { LauncherSection(id: $0.0, title: $0.1, items: $0.2) }
    }

    private func clipItem(_ e: ClipboardHistory.Entry) -> LauncherItem {
        let icon: LauncherIcon
        switch e.kind {
        case .text: icon = sourceIcon(e) ?? .symbol("text.alignleft", Theme.ink3)
        case .image: icon = .symbol("photo", Theme.teal)
        case .files: icon = (e.files?.first).map { .file($0) } ?? .symbol("doc", Theme.ink3)
        }
        let target = previousApp?.localizedName
        return LauncherItem(
            id: e.id.uuidString, title: e.title, icon: icon, accessory: DateText.relative(e.date),
            actions: [
                LauncherAction(title: target.map { L("粘贴到 \($0)") } ?? L("粘贴"), symbol: "doc.on.clipboard") { [weak self] in
                    self?.paste(e) ?? .none
                },
                LauncherAction(title: L("复制"), symbol: "doc.on.doc") { [weak self] in
                    self?.clipboard.copy(e)
                    return .closeWithHUD(L("已复制"))
                },
                LauncherAction(title: L("删除这条记录"), symbol: "trash", shortcut: .remove, destructive: true) { [weak self] in
                    self?.clipboard.remove(e)
                    return .reload
                },
                LauncherAction(title: L("清空剪贴板历史"), symbol: "trash.slash", shortcut: .removeAll, destructive: true,
                               confirm: LauncherConfirm(title: L("清空剪贴板历史？"), message: L("所有 \(clipboard.entries.count) 条记录都会被删除。"),
                                                        button: L("清空"))) { [weak self] in
                    self?.clipboard.clear()
                    return .reload
                },
            ],
            clip: e)
    }

    private func paste(_ e: ClipboardHistory.Entry) -> LauncherOutcome {
        let target = previousApp
        hide()
        if clipboard.paste(e, into: target) { return .none }
        // 没有辅助功能权限：第一次弹出系统授权提示，之后只复制
        let d = UserDefaults.standard
        if !d.bool(forKey: "askedAccessibilityForPaste") {
            d.set(true, forKey: "askedAccessibilityForPaste")
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        return .closeWithHUD(L("已复制，按 ⌘V 粘贴（允许“辅助功能”后可直接粘贴）"))
    }

    private func sourceIcon(_ e: ClipboardHistory.Entry) -> LauncherIcon? {
        guard let bid = e.sourceBundleID else { return nil }
        if let p = appIconPaths[bid] { return .file(p) }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) else { return nil }
        appIconPaths[bid] = url.path
        return .file(url.path)
    }
}

/// 启动器窗口：不激活大肥鱼管家本身（其他应用保持在前台），但能接收键盘输入
final class LauncherPanel: NSPanel {
    var onResignKey: (() -> Void)?
    private let fixedSize: NSSize
    /// 搜索框专用的字段编辑器，用来得知输入法组字的开始和结束
    let searchEditor: LauncherFieldEditor = {
        let e = LauncherFieldEditor()
        e.isFieldEditor = true
        e.isRichText = false
        return e
    }()

    init(size: NSSize) {
        fixedSize = size
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .modalPanel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        animationBehavior = .utilityWindow
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            standardWindowButton(b)?.isHidden = true
        }
        // .titled 会在内容尺寸上再加一段标题栏高度；内容铺满整个窗口，所以窗口就是内容大小
        setFrame(NSRect(origin: .zero, size: size), display: false)
    }

    /// 放入 SwiftUI 内容。关掉 NSHostingView 的自动尺寸：否则它会按“内容 + 标题栏”把窗口撑高 28pt，底部多出一条空白
    func setRoot<Content: View>(_ root: Content) {
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        contentView = host
        setFrame(NSRect(origin: frame.origin, size: fixedSize), display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        if object is NSTextField { return searchEditor }
        return super.fieldEditor(createFlag, for: object)
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    /// Esc 由启动器自己处理
    override func cancelOperation(_ sender: Any?) {}
}

/// 输入法组字（拼音还没上屏）时 AppKit 不发“文字变化”通知，
/// 所以在输入法调用的这几个入口直接报告当前是否在组字
final class LauncherFieldEditor: NSTextView {
    var onComposingChange: ((Bool) -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onComposingChange?(hasMarkedText())
    }

    override func unmarkText() {
        super.unmarkText()
        onComposingChange?(hasMarkedText())
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        onComposingChange?(hasMarkedText())
    }
}
