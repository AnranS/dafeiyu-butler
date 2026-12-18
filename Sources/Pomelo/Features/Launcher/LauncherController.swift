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
    var showingActions = false {
        didSet { if !showingActions { actionQuery = ""; flushDeferredRefresh() } }
    }
    var actionIndex = 0
    /// ⌘K 面板里输入的文字（只显示匹配的操作）
    private(set) var actionQuery = ""
    var confirming: PendingConfirm? {
        didSet { if confirming == nil { flushDeferredRefresh() } }
    }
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
    let quicklinks = QuicklinkStore()
    @ObservationIgnored let appIndex = AppIndex()
    @ObservationIgnored let fileSearch = FileSearch()
    /// 用过什么、用什么查询找到的（排序用）
    @ObservationIgnored let usage = LauncherMemoryStore()
    @ObservationIgnored let inputSource = LauncherInputSource()
    @ObservationIgnored private var panel: LauncherPanel?
    @ObservationIgnored private var keyMonitor: Any?
    /// 打开启动器之前的前台应用（粘贴的目标）
    @ObservationIgnored private(set) var previousApp: NSRunningApplication?
    @ObservationIgnored private var toastWork: DispatchWorkItem?
    @ObservationIgnored private var appIconPaths: [String: String] = [:]
    /// 根页面的条目（应用、命令、项目、快捷链接）：面板出现以后、应用索引更新、执行操作后重建一次，打字时只打分排序。
    /// 打开启动器时先用上一次建好的这份把面板显示出来（见 show）
    @ObservationIgnored private var rootCache: RootItems?
    /// 名字 → 搜索键（拼音转换很慢，同样的名字只算一次）
    @ObservationIgnored private var keysMemo: [String: SearchMatcher.Keys] = [:]
    /// 音量、麦克风、废纸篓、可推出的磁盘（后台线程读，建条目时只用读好的结果）
    @ObservationIgnored let systemState = LauncherSystemState()
    /// 打开以后那一次“把会变的条目换成新的”还没做（等后台读完，最多等 80 毫秒）
    @ObservationIgnored private var openRefreshPending = false
    @ObservationIgnored private var openRefreshTimer: DispatchWorkItem?
    /// ⌘K 面板或确认框开着的时候来了刷新：先记着，关掉以后再刷
    @ObservationIgnored private var refreshDeferred = false
    @ObservationIgnored private var prewarmWork: DispatchWorkItem?
    @ObservationIgnored private var volumeObservers: [NSObjectProtocol] = []
    /// 正挂着“AI 用量变了就重画”的监听
    @ObservationIgnored private var watchingAIUsage = false
    /// 上次关掉的时间和页面（“保留上次的搜索”）
    @ObservationIgnored private var hiddenAt: Date?
    @ObservationIgnored private var hiddenMode: LauncherMode = .root
    /// 调试截图时不显示本机的项目、脚本、文件
    @ObservationIgnored var hidesPersonalItems = false

    struct PendingConfirm {
        let action: LauncherAction
        let confirm: LauncherConfirm
        let itemID: String?
    }

    private struct RootItems {
        var apps: [LauncherItem]
        var pomelo: [LauncherItem]
        var system: [LauncherItem]
        var repos: [LauncherItem]
        var links: [LauncherItem]
        /// 应用 + 功能 + 系统命令 + 快捷链接（“结果”一栏要搜的），建的时候接好，不用每敲一个键接一次
        var searchable: [LauncherItem]
    }

    init(app: AppModel) {
        self.app = app
        clipboard = ClipboardHistory(retentionDays: app.prefs.clipboardRetentionDays)
        appIndex.onUpdate = { [weak self] in
            guard let self else { return }
            #if DEBUG
            if self.traceOpenCost() { return }
            #endif
            self.itemsChanged()
        }
        fileSearch.onUpdate = { [weak self] in self?.refreshFromBackground() }
        systemState.onLanded = { [weak self] part, changed in self?.systemStateLanded(part, changed: changed) }
    }

    // MARK: - 启动与设置

    func start() {
        applySettings()
        appIndex.refreshIfNeeded()
        reloadDevItems()
        // 音量、废纸篓、磁盘先在后台读一次，第一次打开时条目上就有数
        systemState.refresh()
        // 面板开着的时候插上 / 推出了磁盘：重新列一遍
        if volumeObservers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
                volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, self.isVisible else { return }
                        self.systemState.refresh([.volumes])
                    }
                })
            }
        }
    }

    /// 设置改变后调用：注册 / 注销快捷键，开关剪贴板记录
    func applySettings() {
        let p = app.prefs
        let center = HotKeyCenter.shared
        center.priority = p.hotKeyPriority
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
        invalidateItems()
    }

    private static func inUseMessage(_ combo: KeyCombo?) -> String {
        L("\(combo?.display ?? L("这个快捷键"))已被系统或其他应用（例如 Raycast、Alfred、输入法）占用：打开下面的“快捷键优先”（需要辅助功能权限）就能抢过来，或者换一个。")
    }

    // MARK: - 显示与隐藏

    func toggle(_ mode: LauncherMode = .root) {
        if isVisible && self.mode == mode { hide(); return }
        show(mode)
    }

    func show(_ mode: LauncherMode = .root, query: String = "") {
        guard app.prefs.launcherEnabled else { return }
        let reopening = !isVisible
        if reopening {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        }
        let started = DispatchTime.now().uptimeNanoseconds
        // 先把面板显示出来：列表用上一次建好的条目，这里不重建、不读音量、不碰文件系统。
        // 应用索引和脚本在后台重读；音量、废纸篓、可推出的磁盘、正在运行的应用等面板出现以后再换成新的（refreshDynamicItems）
        appIndex.refreshIfNeeded()
        reloadDevItems()
        showingActions = false
        confirming = nil
        // 关掉后不久又打开：保留上次的搜索（设置 › 启动器）
        let keep = reopening && query.isEmpty && mode == hiddenMode && keepsLastQuery
        self.mode = mode
        if keep {
            refresh(keepSelection: true)
        } else {
            if self.query != query { self.query = query } else { refresh() }
            selectFirst()
        }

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
        Self.trace("show: main thread until the panel is ordered front", since: started)
        refreshDynamicItems()
        // 作为登录项启动后第一次打开时，面板有时拿不到键盘焦点：下一轮再确认一次
        DispatchQueue.main.async { [weak self, weak panel] in
            guard let self, let panel, self.isVisible, self.panel === panel else { return }
            if !panel.isKeyWindow { panel.makeKeyAndOrderFront(nil) }
        }
    }

    private var keepsLastQuery: Bool {
        let seconds = app.prefs.launcherKeepQuerySeconds
        guard seconds > 0, let t = hiddenAt else { return false }
        return Date().timeIntervalSince(t) <= Double(seconds)
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        hiddenAt = Date()
        hiddenMode = mode
        showingActions = false
        confirming = nil
        fileSearch.cancel()
        panel?.orderOut(nil)
        inputSource.restore()
    }

    /// 搜索框拿到焦点：按设置切到英文输入源（只对正式的启动器面板，调试截图用的面板不切）
    func searchFieldFocused(in window: NSWindow?) {
        guard isVisible, let panel, window === panel else { return }
        inputSource.activate(editor: panel.searchEditor, setting: app.prefs.launcherInputSource)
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

        // 按住回车不放时系统会连发按键，连发的那几下一律不算：否则第一下弹出确认框（清空废纸篓、关机、强制退出……），
        // 后面连发的就替用户点了“确认”；不用确认的操作也会被连着执行好几遍。要松开再按一次才算
        if isReturn && e.isARepeat { return true }

        if let c = confirming {
            if isReturn { confirming = nil; confirmPending(c) }
            else if code == kVK_Escape { confirming = nil }
            return true
        }

        if showingActions {
            handleActionPanelKey(e, code: code, flags: flags, isReturn: isReturn)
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
            if selectedItem?.actions.isEmpty == false { actionIndex = 0; actionQuery = ""; showingActions = true }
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

    /// ⌘K 面板打开时：↑↓ 选择、↩ 执行、直接打字筛选操作、⌫ 删字、Esc 先清空筛选再关闭
    private func handleActionPanelKey(_ e: NSEvent, code: Int, flags: NSEvent.ModifierFlags, isReturn: Bool) {
        let actions = visibleActions
        switch code {
        case kVK_UpArrow: actionIndex = max(0, actionIndex - 1)
        case kVK_DownArrow: actionIndex = min(max(0, actions.count - 1), actionIndex + 1)
        case kVK_ANSI_P where flags == .control: actionIndex = max(0, actionIndex - 1)
        case kVK_ANSI_N where flags == .control: actionIndex = min(max(0, actions.count - 1), actionIndex + 1)
        case kVK_Escape:
            if actionQuery.isEmpty { showingActions = false } else { setActionQuery("") }
        case kVK_ANSI_K where flags == .command:
            showingActions = false
        case kVK_Delete:
            if !actionQuery.isEmpty { setActionQuery(String(actionQuery.dropLast())) }
        default:
            let all = selectedItem?.actions ?? []
            if isReturn && flags == .command && all.count > 1 {
                showingActions = false
                perform(all[1])
            } else if isReturn {
                showingActions = false
                if actions.indices.contains(actionIndex) { perform(actions[actionIndex]) }
            } else if let a = all.first(where: { $0.shortcut?.matches(e) == true }) {
                showingActions = false
                perform(a)
            } else if flags.subtracting(.shift).isEmpty, let typed = e.characters, !typed.isEmpty,
                      typed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) }) {
                setActionQuery(actionQuery + typed)
            }
        }
    }

    private func setActionQuery(_ q: String) {
        actionQuery = q
        actionIndex = 0
    }

    /// ⌘K 面板里显示的操作：输入了文字时只留下标题匹配的（支持拼音和首字母）
    var visibleActions: [LauncherAction] {
        let all = selectedItem?.actions ?? []
        let q = SearchMatcher.Query(actionQuery)
        guard !q.isEmpty else { return all }
        return all.filter { SearchMatcher.match(q, keys: searchKeys([$0.title])) != nil }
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
        let actions = visibleActions
        showingActions = false
        if actions.indices.contains(index) { perform(actions[index]) }
    }

    func perform(_ a: LauncherAction) {
        // 确认框里写着数目的（废纸篓里有几项、要退出哪几个应用）按这一刻的算，不用建条目时的
        let c: LauncherConfirm?
        if let now = a.confirmNow {
            c = now()
            // 同时在后台把废纸篓重数一遍，数到了再把确认框里的数目换成最新的（见 systemStateLanded）
            systemState.refresh([.trash])
        } else {
            c = a.confirm
        }
        if let c {
            confirming = PendingConfirm(action: a, confirm: c, itemID: selectedID)
            return
        }
        execute(a, itemID: selectedID)
    }

    func confirmPending(_ p: PendingConfirm) { execute(p.action, itemID: p.itemID) }

    /// 会参与排序的条目（记下用过、用什么查询找到的）
    private static let rememberedPrefixes = ["app:", "pane:", "cmd:", "sys:", "repo:", "script:", "ql:"]

    private func execute(_ a: LauncherAction, itemID: String?) {
        if let raw = itemID, mode == .root || mode == .files {
            let id = raw.hasPrefix("recent:") ? String(raw.dropFirst(7)) : raw
            if Self.rememberedPrefixes.contains(where: id.hasPrefix) { usage.record(id, query: trimmedQuery) }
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
            invalidateItems()
            refresh(keepSelection: true)
        case .toast(let text):
            showToast(text)
            invalidateItems()
            refresh(keepSelection: true)
        case .push(let m, let q):
            mode = m
            if query != q { query = q } else { refresh() }
            selectFirst()
        case .setQuery(let q):
            // 搜索框换成这段文字，光标在最后（见 LauncherSearchField），接着输入参数
            mode = .root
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

    /// 让根页面的条目下次重建（状态可能变了：深浅色、亮度、正在运行的应用……）
    func invalidateItems() {
        rootCache = nil
        // 面板关着：过一会儿在主线程空闲时先建好，下次按快捷键直接用
        if !isVisible { schedulePrewarm() }
    }

    private var rootItems: RootItems {
        if let c = rootCache { return c }
        let started = DispatchTime.now().uptimeNanoseconds
        let apps = appItems(), pomelo = pomeloCommands(), system = systemCommands(), links = quicklinkItems()
        let c = RootItems(apps: apps, pomelo: pomelo, system: system,
                          repos: hidesPersonalItems ? [] : repoItems(), links: links,
                          searchable: apps + pomelo + system + links)
        rootCache = c
        if !Self.traceQuiet { Self.trace("root items rebuilt on the main thread", since: started) }
        return c
    }

    // MARK: 打开以后再刷新

    /// 面板已经用旧条目显示出来了：在后台读音量、废纸篓、磁盘，读完（最多等 80 毫秒）把条目重建一次。
    /// 重建只用内存里的状态和后台读好的结果，主线程不碰文件系统——哪个网络卷没响应也不会卡住面板
    private func refreshDynamicItems() {
        systemState.refresh()
        openRefreshPending = true
        openRefreshTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.finishOpenRefresh() } }
        openRefreshTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func finishOpenRefresh() {
        guard openRefreshPending else { return }
        openRefreshPending = false
        openRefreshTimer?.cancel()
        openRefreshTimer = nil
        itemsChanged()
    }

    /// 后台读到了音量 / 废纸篓 / 磁盘
    private func systemStateLanded(_ part: LauncherSystemState.Part, changed: Bool) {
        // 废纸篓数到了，开着的确认框里写着数目：换成刚数到的
        if part == .trash, let p = confirming, let now = p.action.confirmNow, let c = now(),
           c.title != p.confirm.title || c.message != p.confirm.message || c.button != p.confirm.button {
            confirming = PendingConfirm(action: p.action, confirm: c, itemID: p.itemID)
        }
        if openRefreshPending {
            // 三样都读到了就不用等到 80 毫秒
            if systemState.isFresh { finishOpenRefresh() }
            return
        }
        if changed { itemsChanged() }
    }

    /// 条目的内容变了：重建；面板开着、在根页面时把列表重画一次（选中的那一项不变）
    func itemsChanged() {
        invalidateItems()
        if mode == .root { refreshFromBackground() }
    }

    /// 后台的事做完了要重画列表。⌘K 面板或确认框开着时先不动——列表换了以后同一个序号可能对应另一个操作——关掉以后再画
    func refreshFromBackground() {
        guard isVisible else { return }
        if showingActions || confirming != nil { refreshDeferred = true; return }
        refresh(keepSelection: true)
    }

    private func flushDeferredRefresh() {
        guard refreshDeferred, !showingActions, confirming == nil else { return }
        refreshDeferred = false
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.refreshFromBackground() }
        }
    }

    private func schedulePrewarm() {
        prewarmWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.prewarmWork = nil
                guard !self.isVisible, self.rootCache == nil, self.app.prefs.launcherEnabled, !self.appIndex.apps.isEmpty else { return }
                _ = self.rootItems
            }
        }
        prewarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    /// 调试：DFY_LAUNCHER_TRACE=1 时打印主线程上的耗时（只有数字，不含任何条目内容）
    static let tracesTimings = ProcessInfo.processInfo.environment["DFY_LAUNCHER_TRACE"] != nil
    private static var traceQuiet = false

    static func trace(_ what: String, since started: UInt64) {
        guard tracesTimings else { return }
        print(String(format: "TRACE %@: %.2f ms", what, Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000))
        fflush(stdout)
    }

    #if DEBUG
    @ObservationIgnored private var tracedOpenCost = false

    /// 调试（DFY_LAUNCHER_TRACE=1）：应用索引第一次建好时量一遍“按下快捷键到面板出现之间主线程要做的事”。
    /// 以前 = 读音量、数废纸篓、列磁盘 + 重建全部条目 + 排出列表；现在 = 用建好的条目排出列表（重建挪到面板出现以后）。
    /// 只打印耗时。返回 true 表示这次量过了（条目已经是新的）
    private func traceOpenCost() -> Bool {
        guard Self.tracesTimings, !tracedOpenCost, !appIndex.apps.isEmpty, !isVisible, mode == .root, query.isEmpty else { return false }
        tracedOpenCost = true
        func ms(_ body: () -> Void) -> Double {
            let t = DispatchTime.now().uptimeNanoseconds
            body()
            return Double(DispatchTime.now().uptimeNanoseconds - t) / 1_000_000
        }
        func median(_ xs: [Double]) -> Double { xs.sorted()[xs.count / 2] }
        Self.traceQuiet = true
        var queries: [Double] = [], rebuild: [Double] = [], cached: [Double] = []
        for _ in 0..<21 {
            queries.append(ms {
                _ = LauncherSystemState.Audio.read()
                _ = SystemCommands.trashCount
                _ = SystemCommands.ejectableVolumes()
            })
            rebuild.append(ms { rootCache = nil; refresh() })
            cached.append(ms { refresh() })
        }
        Self.traceQuiet = false
        print(String(format: "TRACE open, first time in this process: system queries %.2f ms + rebuild and list %.2f ms; list from cached items %.2f ms",
                     queries[0], rebuild[0], cached[0]))
        print(String(format: "TRACE open, warm (median of 20): before = system queries %.2f ms + rebuild and list %.2f ms = %.2f ms on the main thread before the panel; now = list from cached items %.2f ms before the panel, rebuild %.2f ms after it",
                     median(Array(queries.dropFirst())), median(Array(rebuild.dropFirst())),
                     median(Array(queries.dropFirst())) + median(Array(rebuild.dropFirst())),
                     median(Array(cached.dropFirst())), median(Array(rebuild.dropFirst()))))
        fflush(stdout)
        return true
    }
    #endif

    /// SearchMatcher.keys 的缓存版（建条目时就处理成能直接按字节比的形式）
    func searchKeys(_ names: [String]) -> SearchMatcher.Keys {
        let k = names.joined(separator: "\u{1F}")
        if let v = keysMemo[k] { return v }
        let v = SearchMatcher.indexedKeys(for: names)
        if keysMemo.count > 3000 { keysMemo.removeAll(keepingCapacity: true) }
        keysMemo[k] = v
        return v
    }

    var isSearchingFiles: Bool { fileSearch.isSearching && (mode == .root || mode == .files) }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }

    /// 按规则链排序（别名 > 标题完全一致 > 记住的查询 > 匹配程度 > 使用分 > 应用优先，见 LauncherRanking）
    private func ranked(_ items: [LauncherItem], _ q: SearchMatcher.Query, limit: Int) -> [LauncherItem] {
        // 只记下命中的是第几个，排好以后再取出前几个条目（不把每个命中的条目都拷一份）
        var hits: [(index: Int, match: SearchMatcher.Match)] = []
        for i in items.indices {
            if let m = SearchMatcher.match(q, keys: items[i].keys) { hits.append((i, m)) }
        }
        let sorted = LauncherRanking.sorted(hits, query: q, memory: usage.memory) { h in
            let item = items[h.index]
            return LauncherRanking.Candidate(id: item.id, title: item.title, isApp: item.isApp, aliases: item.aliases, match: h.match)
        }
        return sorted.prefix(limit).map { items[$0.index] }
    }

    private func rootSections() -> [LauncherSection] {
        let q = trimmedQuery
        let items = rootItems
        let scripts = hidesPersonalItems ? [] : scriptItems(q)
        if q.isEmpty {
            fileSearch.cancel()
            var out: [LauncherSection] = []
            let used = (items.apps + items.pomelo + items.system + items.repos + items.links + scripts).filter { usage.hasUsed($0.id) }
            let recent = ranked(used, SearchMatcher.Query(""), limit: 5)
                .map { item -> LauncherItem in var copy = item; copy.id = "recent:" + item.id; return copy }
            if !recent.isEmpty { out.append(LauncherSection(id: "recent", title: L("最近使用"), items: recent)) }
            out.append(LauncherSection(id: "pomelo", title: ThemeSkin.current.appName, items: items.pomelo))
            out.append(LauncherSection(id: "system", title: L("系统"), items: items.system))
            return out
        }
        let pq = SearchMatcher.Query(q)
        var out: [LauncherSection] = []
        // 像网址 / 域名：最上面给一个“在浏览器打开”
        if let url = WebQuery.url(from: q) {
            out.append(LauncherSection(id: "open-url", title: "", items: [openURLItem(url, typed: q)]))
        }
        // 快捷链接的关键词加参数：“bd 天气”
        if let k = WebQuery.splitKeyword(q),
           let link = quicklinks.items.first(where: { $0.takesArgument && !$0.keyword.isEmpty && SearchMatcher.normalize($0.keyword) == SearchMatcher.normalize(k.keyword) }) {
            out.append(LauncherSection(id: "quicklink", title: L("快捷链接"), items: [webSearchItem(link, argument: k.rest, idSuffix: ":kw")]))
        }
        if let quick = brightnessQuickItem(q) { out.append(LauncherSection(id: "quick", title: L("亮度"), items: [quick])) }
        if let quick = aiQuickItem(q) { out.append(LauncherSection(id: "quick-ai", title: L("AI 用量"), items: [quick])) }
        if let capture = noteCaptureItem(q) { out.append(LauncherSection(id: "quick-note", title: L("笔记"), items: [capture])) }
        let tools = devToolItems(q) + portItems(q)
        if !tools.isEmpty { out.append(LauncherSection(id: "tools", title: L("开发小工具"), items: tools)) }
        let results = ranked(items.searchable, pq, limit: 30)
        if !results.isEmpty { out.append(LauncherSection(id: "results", title: L("结果"), items: results)) }
        let repoHits = ranked(items.repos, pq, limit: 6)
        if !repoHits.isEmpty { out.append(LauncherSection(id: "repos", title: L("项目"), items: repoHits)) }
        let scriptHits = ranked(scripts, pq, limit: 6)
        if !scriptHits.isEmpty { out.append(LauncherSection(id: "scripts", title: L("脚本"), items: scriptHits)) }
        // 笔记：标题和正文（调试截图时和别的个人内容一样不列）
        if !hidesPersonalItems {
            let notes = noteItems(q)
            if !notes.isEmpty { out.append(LauncherSection(id: "notes", title: L("笔记"), items: notes)) }
        }
        if app.prefs.launcherSearchFiles && !hidesPersonalItems {
            fileSearch.search(q, limit: 8)
            let files = fileSearch.results.map(fileItem)
            if !files.isEmpty { out.append(LauncherSection(id: "files", title: L("文件"), items: files)) }
            if FileSearchRule.shouldSearch(q) {
                out.append(LauncherSection(id: "more", title: "", items: [LauncherItem(
                    id: "cmd:search-files", title: L("在所有文件中搜索“\(q)”"), icon: .symbol("doc.text.magnifyingglass", Theme.sky),
                    accessory: L("文件"), actions: [LauncherAction(title: L("搜索文件"), symbol: "magnifyingglass") { .push(.files, query: q) }])]))
            }
        }
        // 最后：用各个网站搜索（只在选中后才打开浏览器，打字时不发任何网络请求）
        let web = quicklinks.items.filter { $0.takesArgument && $0.fallback }.map { webSearchItem($0, argument: q) }
        if !web.isEmpty { out.append(LauncherSection(id: "web", title: L("网页搜索"), items: web)) }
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
        // 额度或 token 数在后台更新了：重画这一条
        watchAIUsage()
        // token 账本平时不在后台读（没人看）：这一条显示出来时补一次
        ai.glance()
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

    /// 搜到的笔记（最多 6 条）：回车打开那一页
    private func noteItems(_ q: String) -> [LauncherItem] {
        let notes = app.notes
        notes.ensureLoaded()
        guard q.count >= 1 else { return [] }
        return notes.library.search(q, limit: 6).map { hit in
            LauncherItem(id: "note:" + hit.id, title: hit.title, subtitle: hit.snippet.isEmpty ? nil : hit.snippet,
                         icon: hit.icon.map { .emoji($0) }
                             ?? .symbol(notes.library[hit.id]?.isDatabase == true ? "tablecells" : "doc.text", Theme.accent),
                         accessory: L("笔记"),
                         actions: [LauncherAction(title: L("打开"), symbol: "arrow.up.right") { [weak self] in
                             guard let self else { return .close }
                             let r = self.openPomelo(.notes)
                             notes.open(hit.id)
                             return r
                         }])
        }
    }

    /// “记一笔 买牛奶”“note 想法”：记到笔记的收件箱
    private func noteCaptureItem(_ q: String) -> LauncherItem? {
        let prefixes = ["记一笔", "记一下", "jiyibi", "note", "inbox"]  // l10n:keep 输入的关键词
        // 后面跟空格（含全角空格）或冒号；大小写都认（Note: 、INBOX …）
        let lower = q.lowercased()
        guard let p = prefixes.first(where: { p in [" ", "\u{3000}", ":", "："].contains { lower.hasPrefix(p + $0) } }) else {  // l10n:keep
            return nil
        }
        let text = String(q.dropFirst(p.count + 1)).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return LauncherItem(
            id: "quick:note", title: L("记到收件箱：\(text)"), subtitle: L("笔记里的“收件箱”页面，带上现在的时间"),
            icon: .symbol("tray.and.arrow.down.fill", Theme.accent), accessory: L("记一笔"),
            actions: [
                LauncherAction(title: L("记下"), symbol: "checkmark") { [weak self] in
                    guard self?.app.notes.capture(text) != nil else { return .toast(L("没记上")) }
                    return .closeWithHUD(L("记好了"))
                },
                LauncherAction(title: L("记下并打开收件箱"), symbol: "arrow.up.right") { [weak self] in
                    guard let self, let id = self.app.notes.capture(text) else { return .toast(L("没记上")) }
                    let r = self.openPomelo(.notes)
                    self.app.notes.open(id)
                    return r
                },
            ])
    }

    /// AI 用量那一条正显示着：额度或 token 数变了就重画一次（重画时会再挂上）
    private func watchAIUsage() {
        guard !watchingAIUsage else { return }
        watchingAIUsage = true
        let ai = app.aiUsage
        withObservationTracking {
            _ = ai.tokens
            _ = ai.accounts
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.watchingAIUsage = false
                    if self.mode == .root, self.sections.contains(where: { $0.id == "quick-ai" }) { self.refreshFromBackground() }
                }
            }
        }
    }

    private func fileSections() -> [LauncherSection] {
        let q = trimmedQuery
        guard !hidesPersonalItems else { return [] }
        fileSearch.search(q, limit: 60)
        let files = fileSearch.results.map(fileItem)
        return files.isEmpty ? [] : [LauncherSection(id: "files", title: L("文件"), items: files)]
    }

    // MARK: 网址和快捷链接

    private func openURLItem(_ url: URL, typed: String) -> LauncherItem {
        LauncherItem(
            id: "url:" + url.absoluteString, title: L("在浏览器打开“\(typed)”"), subtitle: url.absoluteString,
            icon: .symbol("safari", Theme.sky), accessory: L("网址"),
            actions: [
                LauncherAction(title: L("在浏览器打开"), symbol: "safari") {
                    NSWorkspace.shared.open(url)
                    return .close
                },
                LauncherAction(title: L("复制网址"), symbol: "doc.on.doc", shortcut: .copyPath) { [weak self] in
                    self?.copyText(url.absoluteString) ?? .none
                },
            ])
    }

    private static func quicklinkSymbol(_ link: Quicklink) -> (String, Color) {
        let u = link.url.lowercased()
        if u.contains("github") { return ("chevron.left.forwardslash.chevron.right", Theme.ink2) }
        if u.contains("bilibili") { return ("play.tv", Theme.pink) }
        if u.contains("youdao") || u.contains("translat") || u.contains("fanyi") { return ("character.book.closed", Theme.teal) }
        if u.contains("zhihu") { return ("questionmark.bubble", Theme.sky) }
        return link.takesArgument ? ("magnifyingglass", Theme.sky) : ("link", Theme.sky)
    }

    /// “用百度搜索“天气””；名字是“翻译”这类时写成“翻译“hello””
    private func webSearchItem(_ link: Quicklink, argument: String, idSuffix: String = "") -> LauncherItem {
        let name = QuicklinkStore.displayName(link)
        let lower = name.lowercased()
        let translator = lower.hasSuffix("翻译") || lower.hasSuffix("translate")  // l10n:keep 判断名字结尾
        let title = translator ? (L10n.isEnglish ? "\(name) “\(argument)”" : "\(name)“\(argument)”")
                               : L("用\(QuicklinkStore.spaced(name))搜索“\(argument)”")
        let url = link.url(for: argument)
        let (symbol, color) = Self.quicklinkSymbol(link)
        var actions = [LauncherAction(title: L("在浏览器打开"), symbol: "safari") {
            guard let url else { return .toast(L("网址模板无效")) }
            NSWorkspace.shared.open(url)
            return .close
        }]
        if let url {
            actions.append(LauncherAction(title: L("复制网址"), symbol: "doc.on.doc", shortcut: .copyPath) { [weak self] in
                self?.copyText(url.absoluteString) ?? .none
            })
        }
        return LauncherItem(id: "web:\(link.id.uuidString)\(idSuffix)", title: title, subtitle: url?.host,
                            icon: .symbol(symbol, color), accessory: L("网页"), actions: actions)
    }

    /// 快捷链接本身（按名字、关键词搜到）：书签直接打开；带 {argument} 的填好关键词等着输入
    private func quicklinkItems() -> [LauncherItem] {
        quicklinks.items.compactMap { link in
            let name = QuicklinkStore.displayName(link)
            let keyword = link.keyword.trimmingCharacters(in: .whitespaces)
            let (symbol, color) = Self.quicklinkSymbol(link)
            var actions: [LauncherAction] = []
            if link.takesArgument && !keyword.isEmpty {
                actions.append(LauncherAction(title: L("输入要搜索的内容"), symbol: "text.cursor") { .setQuery(keyword + " ") })
            }
            if let home = link.homeURL {
                actions.append(LauncherAction(title: link.takesArgument ? L("打开网站首页") : L("在浏览器打开"), symbol: "safari") {
                    NSWorkspace.shared.open(home)
                    return .close
                })
            }
            guard !actions.isEmpty else { return nil }
            let subtitle = link.takesArgument ? (keyword.isEmpty ? link.homeURL?.host : L("输入“\(keyword) 关键词”直接搜索")) : link.homeURL?.host
            return LauncherItem(id: "ql:" + link.id.uuidString, title: name, subtitle: subtitle, icon: .symbol(symbol, color),
                                accessory: L("快捷链接"), actions: actions,
                                keys: searchKeys([name, keyword, link.name]),
                                aliases: keyword.isEmpty ? [] : [SearchMatcher.normalize(keyword)])
        }
    }

    // MARK: 应用

    private func appItems() -> [LauncherItem] {
        var running: [String: NSRunningApplication] = [:]
        for r in NSWorkspace.shared.runningApplications {
            if let p = r.bundleURL?.path { running[p] = r }
        }
        return appIndex.apps.map { a in a.settingsURL != nil ? paneItem(a) : appItem(a, running: running[a.path]) }
    }

    private func appItem(_ a: LaunchableApp, running proc: NSRunningApplication?) -> LauncherItem {
        let path = a.path
        let name = a.name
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
        // 安全软件、VPN、输入法和大肥鱼管家自己不提供退出
        let isOwn = a.bundleID == app.ownBundleID || a.bundleID == Brand.bundleID
        if let proc, !a.isProtected, !isOwn {
            actions.append(LauncherAction(title: L("退出 \(name)"), symbol: "xmark.circle") {
                proc.terminate()
                return .closeWithHUD(L("已退出 \(name)"))
            })
            let scheme = app.prefs.appearanceMode.colorScheme
            actions.append(LauncherAction(title: L("重新打开 \(name)"), symbol: "arrow.clockwise") {
                LauncherRunningApps.relaunch(proc, url: URL(fileURLWithPath: path)) { ok in
                    if !ok {
                        LauncherHUD.show(L("\(name) 没有退出（可能有未保存的内容），没有重新打开"),
                                         symbol: "exclamationmark.triangle.fill", appearance: scheme)
                    }
                }
                return .closeWithHUD(L("正在重新打开 \(name)…"))
            })
        }
        if !a.isSystem && !a.isWrappediOS && !a.isEmbedded && !a.isProtected && !isOwn {
            let bid = a.bundleID
            actions.append(LauncherAction(title: L("用\(ThemeSkin.current.appName)卸载…"), symbol: "xmark.app") { [weak self] in
                guard let self else { return .none }
                let outcome = self.openPomelo(.uninstaller)
                self.app.uninstaller.select(bundleID: bid)
                return outcome
            })
        }
        return LauncherItem(id: "app:" + a.bundleID.lowercased(), title: name, icon: .file(path), accessory: L("应用"),
                            badge: proc != nil ? Theme.ok : nil, actions: actions, keys: a.keys)
    }

    /// 系统设置的某个面板（声音、蓝牙、通用……）
    private func paneItem(_ a: LaunchableApp) -> LauncherItem {
        let url = a.settingsURL
        return LauncherItem(
            id: "pane:" + a.bundleID.lowercased(), title: a.name, icon: .file(a.path), accessory: L("系统设置"),
            actions: [LauncherAction(title: L("打开"), symbol: "gearshape") {
                if let url { NSWorkspace.shared.open(url) }
                return .close
            }],
            keys: a.keys)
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
        // 调试截图不显示磁盘名、显示器型号
        if !hidesPersonalItems { items.append(LauncherItem(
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
            keys: searchKeys(["磁盘空间", "disk space", "存储空间", "storage", "可用空间"]))) }  // l10n:keep 搜索关键词

        let english: [AppSection: String] = [
            .junk: "Smart Clean junk cache", .spaceLens: "Space Lens disk usage", .largeFiles: "Large Files",
            .duplicates: "Duplicates", .similarPhotos: "Similar Photos", .uninstaller: "Uninstall Apps uninstaller",
            .projects: "Project Cleanup node_modules", .monitor: "System Monitor activity cpu memory",
            .mouse: "Mouse smooth scrolling buttons Mac Mouse Fix 鼠标 平滑滚动 侧键",  // l10n:keep 搜索关键词
            .display: "Display brightness monitor DDC 显示器 亮度 对比度",  // l10n:keep 搜索关键词
            .environment: "Dev environment doctor PATH node python rust go java 开发环境 体检 版本",  // l10n:keep 搜索关键词
            .repos: "Projects repos git 项目 仓库",  // l10n:keep 搜索关键词
            .terminals: "Terminals tmux sessions panes agents shell 终端 会话 窗格 智能体",  // l10n:keep 搜索关键词
            .extensions: "Extensions packages homebrew brew npm MCP vscode cursor 扩展 插件 包",  // l10n:keep 搜索关键词
            .services: "Services ports docker containers 端口 服务 容器",  // l10n:keep 搜索关键词
            .aiUsage: "AI usage tokens quota limits Claude Codex 用量 额度 余量 token 消耗",  // l10n:keep 搜索关键词
            .speedTest: "Speed test disk network internet bandwidth wifi 测速 网速 磁盘速度 硬盘 读写 带宽",  // l10n:keep 搜索关键词
            .tasks: "Tasks todo to-do board kanban reminders checklist 任务 看板 待办 提醒 清单 进展",  // l10n:keep 搜索关键词
            .notes: "Notes notion docs wiki pages database markdown 笔记 记事 文档 页面 数据库 知识库 biji",  // l10n:keep 搜索关键词
            .startup: "Startup login items launch agents daemons autostart background 开机自启 自启动 启动项 登录项 开机启动 后台项目",  // l10n:keep 搜索关键词
            .controls: "Controls control center keep awake caffeinate audio output input volume sound device 控制中心 保持唤醒 屏幕常亮 不睡眠 音频 输出 输入 音量 声音 扬声器 麦克风",  // l10n:keep 搜索关键词
            .systemInfo: "System Info about this mac hardware specs serial model chip memory 本机信息 关于本机 硬件 配置 型号 序列号 芯片 内存",  // l10n:keep 搜索关键词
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
            if s == .tasks {
                actions.insert(LauncherAction(title: L("新建任务"), symbol: "plus") { [weak self] in
                    _ = self?.openPomelo(.tasks)
                    self?.app.taskBoard.newTask()
                    return .none
                }, at: 0)
            }
            if s == .notes {
                actions.insert(LauncherAction(title: L("新建笔记"), symbol: "square.and.pencil") { [weak self] in
                    _ = self?.openPomelo(.notes)
                    self?.app.notes.newPage()
                    return .none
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
                                      keys: searchKeys([s.title, english[s] ?? "", s.subtitle])))
        }

        for item in app.display.items where !hidesPersonalItems {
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
                keys: searchKeys(["亮度 \(item.device.name)", "brightness display 显示器 屏幕亮度", "调亮 调暗"])))  // l10n:keep 搜索关键词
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
            keys: searchKeys(["鼠标增强 开关", "toggle mouse smooth scrolling", "平滑滚动", "Mac Mouse Fix"])))  // l10n:keep 搜索关键词

        if app.prefs.clipboardEnabled {
            let hotkey = app.prefs.clipboardHotKey.map { " · \($0.display)" } ?? ""
            items.append(LauncherItem(
                id: "cmd:clipboard", title: L("剪贴板历史"), subtitle: L("\(clipboard.entries.count) 条记录\(hotkey)"),
                icon: .symbol("doc.on.clipboard", Theme.purple), accessory: ThemeSkin.current.appName,
                actions: [LauncherAction(title: L("打开剪贴板历史"), symbol: "doc.on.clipboard") { .push(.clipboard) }],
                keys: searchKeys(["剪贴板历史", "clipboard history", "粘贴板"])))  // l10n:keep 搜索关键词
        }
        items.append(LauncherItem(
            id: "cmd:settings", title: L("\(ThemeSkin.current.appName)设置"), subtitle: L("启动器快捷键、剪贴板、清理方式"), icon: .symbol("gearshape", Theme.ink3),
            accessory: ThemeSkin.current.appName,
            actions: [LauncherAction(title: L("打开设置"), symbol: "gearshape") { [weak self] in self?.openPomelo(.settings) ?? .none }],
            keys: searchKeys(["大肥鱼管家设置", "大肥鱼", "奶蛙管家设置", "奶蛙", "dafeiyu settings preferences", "naiwa", "pomelo", "偏好设置", "快捷键"])))  // l10n:keep 搜索关键词
        items.append(LauncherItem(
            id: "cmd:quit-pomelo", title: L("彻底退出\(ThemeSkin.current.appName)"), subtitle: L("包括菜单栏监控和启动器"), icon: .symbol("power", Theme.ink3),
            accessory: ThemeSkin.current.appName,
            actions: [LauncherAction(title: L("退出"), symbol: "power") {
                AppDelegate.quitCompletely()
                return .none
            }],
            keys: searchKeys(["彻底退出大肥鱼管家", "彻底退出奶蛙管家", "quit dafeiyu", "quit naiwa", "quit pomelo"])))  // l10n:keep 搜索关键词
        return items
    }

    // MARK: 系统命令

    private func systemCommands() -> [LauncherItem] {
        func item(_ id: String, _ title: String, _ subtitle: String?, _ symbol: String, _ color: Color,
                  _ keywords: [String], _ actions: [LauncherAction]) -> LauncherItem {
            LauncherItem(id: "sys:" + id, title: title, subtitle: subtitle, icon: .symbol(symbol, color), accessory: L("命令"),
                         actions: actions, keys: searchKeys([title] + keywords))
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
        /// 模拟按键的命令（媒体键、显示桌面）需要“辅助功能”权限
        func needsAccessibility() -> LauncherOutcome {
            .closeWithHUD(L("需要在“系统设置 › 隐私与安全性 › 辅助功能”里允许大肥鱼管家"))
        }

        var list: [LauncherItem] = []
        var lock = item("lock", L("锁定屏幕"), nil, "lock.fill", Theme.accent, ["lock screen", "锁屏"], [  // l10n:keep 搜索关键词
            LauncherAction(title: L("锁定屏幕"), symbol: "lock.fill") { later { SystemCommands.lockScreen() } },
        ])
        // 系统设置里有个叫“锁屏”的面板；输入“锁屏”“suoping”“lock”时要的几乎都是锁屏这个动作
        lock.aliases = ["锁屏", "suoping", "lock"]  // l10n:keep 别名
        list.append(lock)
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

        // 音量、麦克风（CoreAudio，不需要权限）。条目上显示的是后台读好的那份（还没读到时不写）；
        // 调音量的操作在按下去的时候读当前的音量再调，调完马上把这份更新，列表里的数字跟着变
        let state = systemState
        let audio = state.audio
        let muted = audio?.muted == true
        let volumeText: String? = audio.map { a in
            a.volume.map { muted ? L("当前 \($0)%（已静音）") : L("当前 \($0)%") } ?? L("读不到音量")
        }
        func step(_ up: Bool) -> LauncherAction {
            LauncherAction(title: up ? L("调高音量") : L("调低音量"), symbol: up ? "speaker.wave.3.fill" : "speaker.wave.1.fill") {
                let v = SystemAudio.stepVolume(up: up)
                state.readAudioNow()
                guard let v else { return .toast(L("当前的输出设备不能调音量")) }
                return .toast(L("音量 \(v)%"))
            }
        }
        list.append(item("volume-up", L("调高音量"), volumeText, "speaker.wave.3.fill", Theme.sky,
                         ["volume up", "louder", "音量", "声音", "yinliang"], [step(true), step(false)]))  // l10n:keep 搜索关键词
        list.append(item("volume-down", L("调低音量"), volumeText, "speaker.wave.1.fill", Theme.sky,
                         ["volume down", "quieter", "音量", "声音", "yinliang"], [step(false), step(true)]))  // l10n:keep 搜索关键词
        list.append(item("mute", muted ? L("取消静音") : L("静音"), volumeText, muted ? "speaker.fill" : "speaker.slash.fill", Theme.sky,
                         ["mute", "unmute", "静音", "声音", "jingyin"], [  // l10n:keep 搜索关键词
            LauncherAction(title: muted ? L("取消静音") : L("静音"), symbol: muted ? "speaker.fill" : "speaker.slash.fill") {
                if SystemAudio.setMuted(!muted, input: false) { return .closeWithHUD(muted ? L("已取消静音") : L("已静音")) }
                guard SystemKeys.canPost else { return needsAccessibility() }
                SystemKeys.media(7)
                return .close
            },
        ]))
        let mic = audio?.microphoneMuted
        let micSubtitle: String? = audio == nil ? nil
            : (mic == nil ? L("没有找到麦克风") : (mic == true ? L("麦克风现在是静音的") : L("当前默认的输入设备")))
        list.append(item("microphone", mic == true ? L("打开麦克风") : L("麦克风静音"), micSubtitle,
                         mic == true ? "mic.fill" : "mic.slash.fill", Theme.orange,
                         ["microphone mute", "mic", "麦克风", "话筒", "maikefeng"], [  // l10n:keep 搜索关键词
            LauncherAction(title: mic == true ? L("打开麦克风") : L("麦克风静音"), symbol: mic == true ? "mic.fill" : "mic.slash.fill") {
                // 按标题说的做：条目上的状态可能是面板打开前的，麦克风已经是那个状态时不再反过来切
                let wantMuted = mic != true
                if SystemAudio.microphoneMuted == wantMuted {
                    return .closeWithHUD(wantMuted ? L("麦克风已静音") : L("麦克风已打开"))
                }
                guard let now = SystemAudio.toggleMicrophone() else { return .toast(L("没能切换麦克风（没有找到输入设备，或设备不支持）")) }
                return .closeWithHUD(now ? L("麦克风已静音") : L("麦克风已打开"))
            },
        ]))

        // 保持唤醒（控制中心的那两个开关）
        let controls = app.controls
        for (mode, symbol, keywords) in [
            (KeepAwakeMode.display, "sun.max.fill", ["keep awake", "caffeinate", "keep screen on", "屏幕常亮", "保持唤醒", "常亮", "防止休眠", "changliang"]),  // l10n:keep 最后的数组是搜索关键词
            (KeepAwakeMode.system, "bolt.fill", ["prevent sleep", "no sleep", "caffeinate", "不睡眠", "保持唤醒", "防止睡眠", "bushuimian"]),  // l10n:keep 最后的数组是搜索关键词
        ] {
            let on = controls.awakeMode == mode
            let title = on ? L("关掉\(mode.title)") : L("打开\(mode.title)")
            let duration = KeepAwake.durationTitle(controls.awakeMinutes == 0 ? nil : controls.awakeMinutes)
            list.append(item("awake-" + mode.rawValue, title, on ? L("现在开着") : L("时长：\(duration)（在控制中心里改）"), symbol, Theme.amber, keywords, [
                LauncherAction(title: title, symbol: symbol) {
                    // 按标题说的做：已经是那个状态就不再反过来切
                    if on {
                        if controls.awakeMode == mode { controls.stopAwake() }
                        return .closeWithHUD(L("已关掉\(mode.title)"))
                    }
                    if controls.awakeMode != mode { controls.startAwake(mode) }
                    return controls.awakeMode == mode ? .closeWithHUD(L("\(mode.title)已打开")) : .toast(L("没能打开\(mode.title)"))
                },
            ]))
        }
        // 换音频输出设备
        for device in AudioDevices.all() where device.hasOutput && !device.isDefaultOutput {
            let title = L("声音输出到 \(device.name)")
            list.append(item("audio-output-\(device.uid)", title, device.transport.title.isEmpty ? L("音频输出") : device.transport.title,
                             device.symbol(input: false), Theme.pink,
                             ["audio output", "sound output", "speaker", "切换输出", "音频输出", "扬声器", "shuchu"], [  // l10n:keep 搜索关键词
                LauncherAction(title: title, symbol: device.symbol(input: false)) {
                    guard AudioDevices.setDefault(device.id, input: false) else { return .toast(L("没能切换到“\(device.name)”")) }
                    controls.refreshAudio()
                    return .closeWithHUD(L("声音输出到 \(device.name)"))
                },
            ]))
        }

        // 媒体播放（模拟媒体键）
        for (id, title, symbol, key, keywords) in [
            ("play-pause", L("播放 / 暂停"), "playpause.fill", SystemKeys.playPause, ["play pause", "music", "播放", "暂停", "音乐"]),  // l10n:keep 最后的数组是搜索关键词
            ("next-track", L("下一首"), "forward.fill", SystemKeys.next, ["next track", "skip", "下一曲", "切歌"]),  // l10n:keep 最后的数组是搜索关键词
            ("previous-track", L("上一首"), "backward.fill", SystemKeys.previous, ["previous track", "上一曲"]),  // l10n:keep 最后的数组是搜索关键词
        ] {
            list.append(item(id, title, nil, symbol, Theme.pink, keywords, [
                LauncherAction(title: title, symbol: symbol) {
                    guard SystemKeys.canPost else { return needsAccessibility() }
                    SystemKeys.media(key)
                    return .close
                },
            ]))
        }

        list.append(item("show-desktop", L("显示桌面"), nil, "menubar.dock.rectangle", Theme.teal, ["show desktop", "桌面", "xianshizhuomian"], [  // l10n:keep 搜索关键词
            LauncherAction(title: L("显示桌面"), symbol: "menubar.dock.rectangle") {
                guard SystemKeys.canPost else { return needsAccessibility() }
                return later { _ = SystemKeys.showDesktop() }
            },
        ]))
        let keep = previousApp
        list.append(item("hide-others", L("隐藏其他应用"), keep?.localizedName.map { L("只留下 \($0)") }, "rectangle.on.rectangle.slash",
                         Theme.teal, ["hide others", "hide other apps", "隐藏", "yincang"], [  // l10n:keep 搜索关键词
            LauncherAction(title: L("隐藏其他应用"), symbol: "rectangle.on.rectangle.slash") {
                let n = LauncherRunningApps.hideOthers(keep: keep)
                return .closeWithHUD(L("已隐藏 \(n) 个应用"))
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
        // 废纸篓里有几项是后台数好的（主线程不读文件系统）。确认框里的数目在按下去的那一刻再定：
        // 这份数是最近一次要求之后读到的才写数目，否则只写“所有项目”；同时在后台重数一遍，数到了把确认框里的换成最新的
        let trashCount = state.trashCount
        func trashConfirm(_ count: Int?) -> LauncherConfirm {
            LauncherConfirm(
                title: L("清空废纸篓？"),
                message: L10n.sentences(count.map { L("废纸篓里的 \($0) 个项目会被永久删除，") } ?? L("废纸篓里的所有项目会被永久删除，"),
                                       L("无法恢复。")),
                button: L("清空废纸篓"))
        }
        list.append(item("empty-trash", L("清空废纸篓"), trashCount.map { $0 == 0 ? L("废纸篓是空的") : L("\($0) 个项目") }, "trash.fill",
                         Theme.danger, ["empty trash", "废纸篓"], [  // l10n:keep 搜索关键词
            LauncherAction(
                title: L("清空废纸篓"), symbol: "trash.fill", destructive: true,
                confirm: trashConfirm(trashCount),
                confirmNow: { trashConfirm(state.isFresh(.trash) ? state.trashCount : nil) }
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
        // 条目上写的磁盘是后台列好的（列磁盘要问每个卷，网络卷没响应时会卡住，不能在主线程做）；还没列到时不写。
        // 按下去的时候在后台重新列一遍再推出，推出的一定是这一刻挂着的磁盘
        let volumes = hidesPersonalItems ? [] : state.volumes
        let volumesText: String? = volumes.map { $0.isEmpty ? L("没有可推出的磁盘") : $0.map(\.lastPathComponent).joined(separator: L("、")) }
        list.append(item("eject", L("推出所有磁盘"), volumesText,
                         "eject.fill", Theme.sky, ["eject", "u盘", "移动硬盘", "外接磁盘"], [  // l10n:keep 搜索关键词
            LauncherAction(title: L("推出所有磁盘"), symbol: "eject.fill") {
                SystemCommands.ejectAllVolumes { found, ok, failed in
                    let text = found == 0 ? L("没有可推出的磁盘")
                        : (failed.isEmpty ? L("已推出 \(ok) 个磁盘") : L("\(failed.joined(separator: L("、"))) 正在使用，没能推出"))
                    LauncherHUD.show(text, symbol: failed.isEmpty ? "eject" : "exclamationmark.triangle.fill", appearance: scheme)
                }
                return .close
            },
        ]))
        list.append(item("quit-apps", L("退出应用…"), L("选择要退出的应用"), "xmark.circle", Theme.orange, ["quit app", "force quit", "强制退出", "结束进程"], [  // l10n:keep 搜索关键词
            LauncherAction(title: L("选择应用"), symbol: "list.bullet") { .push(.runningApps) },
        ]))
        // 退出所有应用：先确认；大肥鱼管家自己、访达、安全软件 / VPN / 输入法（ProtectedSoftware）永远不退出
        let own = app.ownBundleID
        let quittable = LauncherRunningApps.quittable(ownBundleID: own).compactMap(\.localizedName)
        func quitAllConfirm(_ names: [String]) -> LauncherConfirm? {
            guard !names.isEmpty else { return nil }
            let preview = names.prefix(6).joined(separator: L("、")) + (names.count > 6 ? L(" 等") : "")
            return LauncherConfirm(
                title: L("退出所有应用？"),
                message: L10n.sentences(L("会退出 \(names.count) 个应用：\(preview)。"),
                                        L("有未保存内容的应用会先询问；\(ThemeSkin.current.appName)、访达和安全软件不会退出。")),
                button: L("全部退出"))
        }
        let quitAll = LauncherAction(
            title: L("退出所有应用"), symbol: "xmark.rectangle", destructive: true,
            confirm: quitAllConfirm(quittable),
            // 确认框里列的应用按按下去那一刻正在运行的算
            confirmNow: { quitAllConfirm(LauncherRunningApps.quittable(ownBundleID: own).compactMap(\.localizedName)) }
        ) {
            let list = LauncherRunningApps.quittable(ownBundleID: own)
            guard !list.isEmpty else { return .toast(L("没有可以退出的应用")) }
            for a in list { a.terminate() }
            return .closeWithHUD(L("已请求退出 \(list.count) 个应用"))
        }
        list.append(item("quit-all", L("退出所有应用"), quittable.isEmpty ? L("没有可以退出的应用") : L("\(quittable.count) 个应用正在运行"),
                         "xmark.rectangle", Theme.orange, ["quit all apps", "close all apps", "退出全部", "关闭所有应用"], [quitAll]))  // l10n:keep 搜索关键词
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
        let q = SearchMatcher.Query(trimmedQuery)
        let own = app.ownBundleID
        // 安全软件、VPN、输入法、访达和大肥鱼管家自己不提供退出
        let apps = NSWorkspace.shared.runningApplications.filter { a in
            a.activationPolicy == .regular && a.processIdentifier != me
                && QuitPolicy.canQuit(bundleID: a.bundleIdentifier, name: a.localizedName, ownBundleID: own)
        }
        var items: [(LauncherItem, Int)] = []
        for a in apps {
            let name = a.localizedName ?? a.bundleIdentifier ?? L("应用")
            let keys = searchKeys([name, a.bundleIdentifier ?? ""])
            guard let score = SearchMatcher.match(q, keys: keys)?.score else { continue }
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
        let list = clipboard.matching(query)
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
                                                        button: L("清空")),
                               confirmNow: { [clipboard] in
                                   LauncherConfirm(title: L("清空剪贴板历史？"), message: L("所有 \(clipboard.entries.count) 条记录都会被删除。"),
                                                   button: L("清空"))
                               }) { [weak self] in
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
        // 比其他应用的模态窗口（.modalPanel）高一层，不会被它们挡住
        level = NSWindow.Level(rawValue: NSWindow.Level.modalPanel.rawValue + 1)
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
