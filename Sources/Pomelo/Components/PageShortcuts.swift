import AppKit
import PomeloCore
import SwiftUI

// 主窗口里通用的两个快捷键（菜单“编辑 › 查找”“显示 › 刷新”）：
//   ⌘F  把键盘焦点放进当前页的搜索框
//   ⌘R  当前页重新扫描 / 刷新
// 每一页该做什么在 AppModel（canRefresh / refreshPage / focusPageSearch）里；这里是菜单项和搜索框上的那个修饰器

extension AppSection {
    /// 这一页有没有搜索框
    var hasSearchField: Bool {
        switch self {
        case .uninstaller, .monitor, .wallpaper, .repos, .extensions, .tasks, .systemInfo, .startup, .notes: return true
        default: return false
        }
    }

    /// ⌘R 在菜单里叫什么：要扫一遍的页面叫“重新扫描”，其他的叫“刷新”
    var refreshTitle: String {
        switch self {
        case .junk, .spaceLens, .largeFiles, .duplicates, .similarPhotos, .projects: return L("重新扫描")
        default: return L("刷新")
        }
    }
}

/// 加在页面的搜索框上：按 ⌘F 时把键盘焦点拿过来，并选中已经输入的字（接着打字就是重新搜）
private struct PageSearchField: ViewModifier {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onChange(of: model.searchFocusTick) {
                focused = true
                // 焦点落进去之后再全选：只在第一响应者确实是输入框的编辑器时才发（不然会变成全选列表）
                DispatchQueue.main.async {
                    if let editor = model.mainWindow?.firstResponder as? NSTextView, editor.isFieldEditor {
                        editor.selectAll(nil)
                    }
                }
            }
    }
}

extension View {
    /// 这是当前页的搜索框：⌘F 把焦点放到这里
    func pageSearchField() -> some View { modifier(PageSearchField()) }
}

/// “编辑 › 查找”（⌘F）
struct FindCommand: View {
    let model: AppModel

    var body: some View {
        Button("查找") { model.focusPageSearch() }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(!model.section.hasSearchField)
    }
}

/// “显示 › 刷新 / 重新扫描”（⌘R）
struct RefreshCommand: View {
    let model: AppModel

    var body: some View {
        Button(model.section.refreshTitle) { model.refreshPage() }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(!model.canRefresh(model.section))
    }
}

#if DEBUG
// MARK: - 调试自检

extension AppModel {
    /// 调试自检（scripts/render_preview.sh <目录> zh -PomeloShellSelfTest）：用独立的测试包，主窗口全透明地显示出来（看不见、点不到），检查
    ///   1. 调色盘弹出框：打开 → 连着换主题色、换形象主题 → 弹出框还是原来那个，没关
    ///   2. 主菜单里有“查找 ⌘F”“刷新 / 重新扫描 ⌘R”，该灰的时候灰；点“查找”后键盘焦点进了当前页的搜索框
    ///   3. 大文件列表里按回车勾选 / 取消勾选选中的行
    /// 每一条打印成 SELFTEST 开头的一行，主菜单的结构写到 <目录>/main-menu.txt。不执行任何清理、删除，不改正式 App 的设置
    func runShellSelfTest(outDir: String) {
        Task { @MainActor in
            func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            func log(_ s: String) { print("SELFTEST " + s); fflush(stdout) }
            var failures = 0
            func expect(_ ok: Bool, _ what: String) {
                log((ok ? "ok    " : "FAIL  ") + what)
                if !ok { failures += 1 }
            }
            for _ in 0..<80 where mainWindow == nil { await wait(0.1) }
            guard let w = mainWindow else { log("FAIL  no main window"); exit(1) }
            // 主窗口全透明、不接鼠标地显示出来：不打扰正在用电脑的人，也不抢焦点
            // （带标题栏的窗口一显示就会被系统挪回屏幕里，摆到屏幕外面这条路走不通）
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            // 弹出框是另一个窗口：不要动画，一出现就同样弄成透明
            let center = NotificationCenter.default
            let hooks = [
                center.addObserver(forName: NSPopover.willShowNotification, object: nil, queue: nil) { note in
                    MainActor.assumeIsolated { (note.object as? NSPopover)?.animates = false }
                },
                center.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: nil) { note in
                    MainActor.assumeIsolated {
                        guard let win = note.object as? NSWindow, win.alphaValue != 0,
                              String(describing: type(of: win)).contains("Popover") else { return }
                        win.alphaValue = 0
                        win.ignoresMouseEvents = true
                    }
                },
            ]
            defer { hooks.forEach(center.removeObserver) }
            w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: 1240, height: 780)), display: false)
            mainContentAlive = true
            mainWindowVisible = true
            section = .junk
            w.orderFrontRegardless()
            await wait(1.2)

            @MainActor func save(_ view: NSView?, _ name: String) {
                guard let view, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: Paths.join(outDir, name)))
                }
            }

            // 1. 调色盘弹出框
            @MainActor func popover() -> NSWindow? {
                NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
            }
            themePaletteOpen = true
            await wait(1.2)
            let first = popover()
            expect(first != nil, "palette popover opens")
            if let first {
                // 调色盘按钮在窗口左上：离左边约 190–216，离顶约 42–68；弹出框在它正下方
                let dx = first.frame.midX - w.frame.minX, below = w.frame.maxY - first.frame.maxY
                log("      popover size \(Int(first.frame.width))x\(Int(first.frame.height)), centre \(Int(dx)) from the left edge, top \(Int(below)) below the window top")
                expect(abs(dx - 203) < 40 && below > 40 && below < 110, "popover sits under the palette button")
            }
            let skin = prefs.themeSkin
            if let accent = skin.accents.first(where: { $0 != prefs.themeAccent }) {
                prefs.themeAccent = accent
                await wait(0.9)
                expect(themePaletteOpen && popover() === first && first != nil, "still open (same popover) after picking an accent")
            }
            if let other = ThemeSkin.allCases.first(where: { $0 != skin }) {
                prefs.themeSkin = other
                await wait(1.2)
                expect(themePaletteOpen && popover() === first && first != nil, "still open (same popover) after picking a skin")
                expect(ThemeSkin.current == other, "skin applied")
                save(popover()?.contentView, "selftest-palette-popover.png")
                save(w.contentView, "selftest-window-after-skin.png")
                if let back = skin.accents.first {
                    prefs.themeSkin = skin
                    prefs.themeAccent = back
                    await wait(0.9)
                    expect(themePaletteOpen && popover() === first && first != nil, "still open after switching back")
                }
            }
            themePaletteOpen = false
            await wait(0.8)
            expect(popover() == nil, "popover closes")

            // 2. 主菜单：查找 ⌘F、刷新 ⌘R
            @MainActor func describe(_ menu: NSMenu, _ indent: String) -> String {
                var out = ""
                for item in menu.items {
                    if item.isSeparatorItem { out += indent + "---\n"; continue }
                    var mods = ""
                    let m = item.keyEquivalentModifierMask
                    if m.contains(.control) { mods += "⌃" }
                    if m.contains(.option) { mods += "⌥" }
                    if m.contains(.shift) { mods += "⇧" }
                    if m.contains(.command) { mods += "⌘" }
                    out += indent + item.title + (item.keyEquivalent.isEmpty ? "" : "  [\(mods)\(item.keyEquivalent)]")
                        + (item.isEnabled ? "" : "  (disabled)") + (item.isHidden ? "  (hidden)" : "") + "\n"
                    if let sub = item.submenu { out += describe(sub, indent + "    ") }
                }
                return out
            }
            /// 点开菜单、按快捷键之前，系统会先让菜单更新一遍（menuNeedsUpdate）；这里照样做一遍再看
            @MainActor func refreshMenus() {
                for top in NSApp.mainMenu?.items ?? [] {
                    guard let sub = top.submenu else { continue }
                    sub.delegate?.menuNeedsUpdate?(sub)
                    sub.update()
                }
            }
            @MainActor func menuItem(_ key: String) -> NSMenuItem? {
                for top in NSApp.mainMenu?.items ?? [] {
                    if let item = top.submenu?.items.first(where: { $0.keyEquivalent == key && $0.keyEquivalentModifierMask == .command }) {
                        return item
                    }
                }
                return nil
            }
            /// 像真的按下 ⌘+某个键那样走一遍：先给窗口，再给主菜单。返回有没有人接
            @MainActor func pressCommand(_ key: String, _ code: UInt16) -> Bool {
                guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                               characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code) else { return false }
                if w.performKeyEquivalent(with: e) { return true }
                return NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false
            }
            refreshMenus()
            try? (NSApp.mainMenu.map { describe($0, "") } ?? "(no main menu)")
                .write(toFile: Paths.join(outDir, "main-menu.txt"), atomically: true, encoding: .utf8)
            log("      menu delegates: " + (NSApp.mainMenu?.items ?? []).map { item in
                item.title + "=" + (item.submenu?.delegate.map { String(describing: type(of: $0)) } ?? "none")
            }.joined(separator: ", "))
            expect(menuItem("f") != nil, "menu has Find ⌘F")
            expect(menuItem("r") != nil, "menu has Refresh ⌘R")
            expect(menuItem("f")?.isEnabled == false, "Find is disabled on Smart Clean (no search field)")
            expect(menuItem("r")?.isEnabled == true, "Refresh is enabled on Smart Clean (idle)")
            log("      ⌘R title on Smart Clean: \(menuItem("r")?.title ?? "-")")
            var tick = searchFocusTick
            let handledOnJunk = pressCommand("f", 3)
            await wait(0.3)
            expect(searchFocusTick == tick, "⌘F does nothing on Smart Clean (handled: \(handledOnJunk))")
            section = .monitor
            await wait(0.8)
            log("      before the menu is asked to update — ⌘R on Monitor: \(menuItem("r")?.title ?? "-"), enabled \(menuItem("r")?.isEnabled == true)")
            refreshMenus()
            expect(menuItem("r")?.isEnabled == false, "Refresh is disabled on Monitor (live page)")
            log("      ⌘R title on Monitor: \(menuItem("r")?.title ?? "-")")
            for page in [AppSection.uninstaller, .repos] {
                section = page
                await wait(1.5)
                _ = w.makeFirstResponder(nil)
                tick = searchFocusTick
                // 不先更新菜单，直接按键：真用的时候就是这样
                let handled = pressCommand("f", 3)
                await wait(0.6)
                expect(handled && searchFocusTick == tick + 1, "⌘F is taken on \(page.rawValue) (handled: \(handled))")
                expect(menuItem("f")?.isEnabled == true, "Find is enabled on \(page.rawValue)")
                expect((w.firstResponder as? NSTextView)?.isFieldEditor == true, "⌘F puts the keyboard focus in the search field on \(page.rawValue)")
                log("      first responder: \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil"), window key: \(w.isKeyWindow)")
            }
            section = .display
            await wait(0.8)
            refreshMenus()
            expect(menuItem("r")?.isEnabled == true && menuItem("f")?.isEnabled == false, "on Display: Refresh enabled, Find disabled")
            log("      ⌘R title on Display: \(menuItem("r")?.title ?? "-")")

            // 3. 大文件：回车勾选 / 取消勾选
            let dir = NSTemporaryDirectory() + "dfy-selftest-" + UUID().uuidString
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            for name in ["a.bin", "b.bin"] {
                FileManager.default.createFile(atPath: Paths.join(dir, name), contents: Data(repeating: 7, count: 2_000_000))
            }
            let rows = await Task.detached { LargeFileFinder.find(roots: [dir], minSize: 1_000_000, cancel: CancelToken()) }.value
            // 样本文件现在就删掉：回车万一还是原来的“在访达中显示”，也没有东西可显示
            try? FileManager.default.removeItem(atPath: dir)
            expect(rows.count == 2, "sample rows for Large Files (\(rows.count))")
            if rows.count == 2 {
                largeFiles.files = rows
                largeFiles.checked = []
                largeFiles.phase = .ready
                section = .largeFiles
                await wait(1.2)
                largeFiles.tableSelection = [rows[0].id]
                await wait(0.4)
                @MainActor func find<T: NSView>(_ type: T.Type, in view: NSView?) -> T? {
                    guard let view else { return nil }
                    if let v = view as? T { return v }
                    for sub in view.subviews { if let v = find(type, in: sub) { return v } }
                    return nil
                }
                let table = find(NSTableView.self, in: w.contentView)
                expect(table != nil && w.makeFirstResponder(table), "table takes the keyboard focus")
                @MainActor func pressReturn() {
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: w.windowNumber, context: nil, characters: "\r",
                                                    charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
                            w.sendEvent(e)
                        }
                    }
                }
                pressReturn()
                await wait(0.4)
                expect(largeFiles.checked == [rows[0].id], "Return checks the selected row")
                pressReturn()
                await wait(0.4)
                expect(largeFiles.checked.isEmpty, "Return again unchecks it")
                largeFiles.tableSelection = Set(rows.map(\.id))
                await wait(0.3)
                pressReturn()
                await wait(0.4)
                expect(largeFiles.checked == Set(rows.map(\.id)), "Return checks every selected row")
                // 窗口缩到最窄时筛选那一行排不排得下（英文界面最挤）
                w.setFrame(NSRect(origin: w.frame.origin, size: NSSize(width: 1080, height: 680)), display: true)
                await wait(0.8)
                save(w.contentView, "selftest-largefiles-min-width.png")
            }
            // 4. “显示”菜单：系统自己加进来的那几项（进入全屏幕、标签页栏）出现后，分隔线有没有多出来
            NSApp.setActivationPolicy(.regular)
            await wait(0.8)
            refreshMenus()
            if let view = menuItem("r")?.menu {
                log("      View menu as a regular app: " + view.items.map {
                    $0.isSeparatorItem ? "---" : $0.title + ($0.isHidden ? " (hidden)" : "")
                }.joined(separator: " | "))
            }
            log(failures == 0 ? "ALL OK" : "\(failures) FAILED")
            exit(failures == 0 ? 0 : 1)
        }
    }
}
#endif
