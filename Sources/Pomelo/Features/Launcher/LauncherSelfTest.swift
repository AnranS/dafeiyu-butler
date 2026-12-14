#if DEBUG
import AppKit
import Carbon.HIToolbox
import PomeloCore
import SwiftUI

/// 调试：`Dafeiyu --args -PomeloLauncherSelfTest <输出目录>`
/// 只检查搜索、按键和界面，不执行任何操作、不抢键盘焦点（面板放在屏幕外、不设为 key window），结束后退出。
extension LauncherController {
    func runSelfTest(outDir: String) {
        Task { @MainActor in
            func wait(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            func key(_ code: Int, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
                NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                                 context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                 keyCode: UInt16(code))!
            }
            func log(_ s: String) { print("TEST " + s); fflush(stdout) }

            appIndex.refreshIfNeeded()
            for _ in 0..<80 where appIndex.apps.isEmpty { await wait(0.1) }
            log("apps indexed: \(appIndex.apps.count)")
            log("hotkey \(app.prefs.launcherHotKey?.display ?? "-") error: \(hotKeyError ?? "none")")
            HotKeyCenter.shared.unregister(id: 1)   // 测试实例不要占着快捷键

            for q in ["wx", "weixin", "微信", "saf", "vsc", "xtsz", "设置", "lock", "suoping", "qingli", "kongjian", "清空", "dark", "退出", "eject", "rednote", "小红书", "xhs", "activity", "huodong"] {
                mode = .root
                query = q
                let top = (sections.first?.items.prefix(3).map { "\($0.title)[\($0.accessory ?? "")]" } ?? []).joined(separator: " | ")
                log("query “\(q)” → \(top)")
            }

            // 键盘
            mode = .root
            query = ""
            let first = selectedID
            _ = handleKey(key(kVK_DownArrow))
            let second = selectedID
            _ = handleKey(key(kVK_UpArrow))
            log("↓ moves: \(first != second)  ↑ back: \(selectedID == first)")
            _ = handleKey(key(kVK_ANSI_N, .control))
            log("⌃N moves: \(selectedID == second)")
            query = "wx"
            _ = handleKey(key(kVK_Escape))
            log("esc clears query: \(query.isEmpty)")
            _ = handleKey(key(kVK_ANSI_K, .command))
            log("⌘K opens actions: \(showingActions) (\(selectedItem?.actions.count ?? 0) actions)")
            _ = handleKey(key(kVK_Escape))
            log("esc closes actions: \(!showingActions)")
            query = "清空废纸篓"
            if selectedItem?.id == "sys:empty-trash" {
                _ = handleKey(key(kVK_Return))
                log("empty trash asks first: \(confirming != nil) — \(confirming?.confirm.message ?? "")")
                _ = handleKey(key(kVK_Escape))
                log("esc cancels confirm: \(confirming == nil)")
            } else {
                log("empty trash not top result: \(selectedItem?.title ?? "nil")")
            }
            query = ""
            _ = handleKey(key(kVK_ANSI_K, .command))
            _ = handleKey(key(kVK_Escape))

            // 子页面
            handleKeyPush(.runningApps)
            log("running apps listed: \(flatItems.count)")
            _ = handleKey(key(kVK_Escape))
            log("esc returns to root: \(mode == .root)")

            // 文件搜索
            mode = .files
            query = "readme"
            for _ in 0..<60 where fileSearch.isSearching || fileSearch.results.isEmpty { await wait(0.1) }
            log("file search “readme”: \(fileSearch.results.count) results")
            mode = .root
            query = "readme"
            refresh()
            await wait(0.3)
            for _ in 0..<40 where fileSearch.isSearching { await wait(0.1) }
            await wait(0.3)
            log("root sections for “readme”: \(sections.map { "\($0.title)(\($0.items.count))" }.joined(separator: ", "))")

            // 截图（屏幕外渲染）
            let panel = makeTestPanel()
            await wait(0.3)
            log("panel frame \(Int(panel.frame.width))×\(Int(panel.frame.height)), content \(Int(panel.contentView?.bounds.height ?? 0))")
            @MainActor func shot(_ name: String) async {
                await wait(0.5)
                guard let view = panel.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { log("shot \(name) failed"); return }
                view.cacheDisplay(in: view.bounds, to: rep)
                if let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: Paths.join(outDir, name + ".png")))
                    log("shot \(name).png")
                }
            }
            mode = .root
            query = ""
            refresh()
            selectFirst()
            await shot("launcher-root")
            query = "kongjian"
            await shot("launcher-search")
            query = ""
            move(2)
            showingActions = true
            actionIndex = 0
            await shot("launcher-actions")
            showingActions = false
            query = "清空废纸篓"
            if let a = selectedItem?.actions.first, let c = a.confirm {
                confirming = PendingConfirm(action: a, confirm: c, itemID: selectedID)
                await shot("launcher-confirm")
                confirming = nil
            }
            // 输入法组字：拼音还没上屏时占位文字必须藏起来，上屏后才开始搜索
            query = ""
            await wait(0.3)
            let editor = panel.searchEditor
            log("search field uses launcher editor: \(panel.firstResponder === editor)")
            editor.setMarkedText("ni hao", selectedRange: NSRange(location: 6, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
            await wait(0.2)
            log("IME composing hides placeholder: \(isComposing) (query still empty: \(query.isEmpty))")
            await shot("launcher-ime")
            editor.insertText("你好", replacementRange: NSRange(location: NSNotFound, length: 0))
            await wait(0.2)
            log("IME commit → composing: \(isComposing), query: “\(query)”")
            query = ""
            clipboard.debugSetEntries(Self.sampleClips())
            mode = .clipboard
            query = ""
            refresh()
            selectFirst()
            await shot("launcher-clipboard")
            exit(0)
        }
    }

    private func handleKeyPush(_ m: LauncherMode) {
        mode = m
        query = ""
        refresh()
        selectFirst()
    }

    private func makeTestPanel() -> LauncherPanel {
        let p = buildPanel()
        p.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        p.orderFrontRegardless()
        return p
    }

    static func sampleClips() -> [ClipboardHistory.Entry] {
        let now = Date()
        return [
            .init(kind: .text, text: "git commit -m \"launcher: add clipboard history\"", date: now.addingTimeInterval(-40),
                  sourceBundleID: "com.apple.Terminal", sourceName: "终端"),
            .init(kind: .text, text: "func greet(_ name: String) -> String {\n    \"你好，\\(name)\"\n}", date: now.addingTimeInterval(-600),
                  sourceBundleID: "com.apple.dt.Xcode", sourceName: "Xcode"),
            .init(kind: .files, files: ["/Applications/Safari.app"], date: now.addingTimeInterval(-3600 * 3),
                  sourceBundleID: "com.apple.finder", sourceName: "访达"),
            .init(kind: .text, text: "https://anrans.github.io/dafeiyu-butler/", date: now.addingTimeInterval(-86_400 - 100),
                  sourceBundleID: "com.apple.Safari", sourceName: "Safari"),
        ]
    }
}

extension ClipboardHistory {
    /// 只在内存里替换（不写盘），给自检截图用
    func debugSetEntries(_ list: [Entry]) { setEntriesForTesting(list) }
}
#endif
