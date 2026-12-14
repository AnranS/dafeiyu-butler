import AppKit
import Carbon.HIToolbox
import PomeloCore
import SwiftUI

// MARK: - 条目与操作

enum LauncherMode: Equatable {
    case root
    case clipboard
    case files
    case runningApps

    var title: String {
        switch self {
        case .root: return ThemeSkin.current.appName
        case .clipboard: return L("剪贴板历史")
        case .files: return L("搜索文件")
        case .runningApps: return L("退出应用")
        }
    }

    var placeholder: String {
        switch self {
        case .root: return L("搜索应用、文件和命令…")
        case .clipboard: return L("搜索剪贴板历史…")
        case .files: return L("输入文件名…")
        case .runningApps: return L("搜索正在运行的应用…")
        }
    }
}

enum LauncherIcon {
    /// 文件 / 应用的系统图标
    case file(String)
    /// SF Symbol + 颜色
    case symbol(String, Color)
    case image(NSImage)
}

/// 操作的快捷键（启动器里按下时直接执行，不需要打开 ⌘K 面板）
struct LauncherShortcut: Equatable {
    var keyCode: Int
    var modifiers: NSEvent.ModifierFlags
    var display: String

    static let enter = LauncherShortcut(keyCode: kVK_Return, modifiers: [], display: "↩")
    static let cmdEnter = LauncherShortcut(keyCode: kVK_Return, modifiers: .command, display: "⌘↩")
    static let optEnter = LauncherShortcut(keyCode: kVK_Return, modifiers: .option, display: "⌥↩")
    static let copyPath = LauncherShortcut(keyCode: kVK_ANSI_C, modifiers: [.command, .shift], display: "⌘⇧C")
    static let remove = LauncherShortcut(keyCode: kVK_ANSI_X, modifiers: .control, display: "⌃X")
    static let removeAll = LauncherShortcut(keyCode: kVK_ANSI_X, modifiers: [.control, .shift], display: "⌃⇧X")

    func matches(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let code = Int(event.keyCode)
        let sameKey = code == keyCode || (keyCode == kVK_Return && code == kVK_ANSI_KeypadEnter)
        return sameKey && flags == modifiers
    }
}

/// 需要先确认的操作（在启动器面板里弹出，不会抢走其他应用的焦点）
struct LauncherConfirm {
    var title: String
    var message: String
    var button: String
    var destructive = true
}

enum LauncherOutcome {
    /// 关闭启动器
    case close
    /// 关闭启动器并在屏幕下方提示一句
    case closeWithHUD(String)
    /// 留在启动器里，刷新列表
    case reload
    /// 留在启动器里，提示一句
    case toast(String)
    /// 进入子页面（剪贴板历史、退出应用…）
    case push(LauncherMode, query: String = "")
    case none
}

struct LauncherAction: Identifiable {
    let id = UUID()
    var title: String
    var symbol: String
    var shortcut: LauncherShortcut? = nil
    var destructive = false
    var confirm: LauncherConfirm? = nil
    var run: @MainActor () -> LauncherOutcome
}

struct LauncherItem: Identifiable {
    var id: String
    var title: String
    var subtitle: String? = nil
    var icon: LauncherIcon
    /// 右侧的类型标签：应用 / 命令 / 文件…
    var accessory: String? = nil
    /// 右侧的小圆点（例如应用正在运行）
    var badge: Color? = nil
    /// 第一个是 ↩，第二个是 ⌘↩
    var actions: [LauncherAction]
    /// SearchMatcher.keys 生成的搜索键
    var keys: [String] = []
    /// 剪贴板条目（右侧预览用）
    var clip: ClipboardHistory.Entry? = nil
}

struct LauncherSection: Identifiable {
    var id: String
    var title: String
    var items: [LauncherItem]
}

// MARK: - 使用频率（越常用越靠前）

@MainActor
final class LauncherUsage {
    private struct Record: Codable { var count: Int; var last: Date }
    private var records: [String: Record] = [:]
    private let url: URL

    init() {
        let dir = URL(fileURLWithPath: Brand.supportDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("launcher-usage.json")
        if let data = try? Data(contentsOf: url), let r = try? JSONDecoder().decode([String: Record].self, from: data) {
            records = r
        }
    }

    func record(_ id: String) {
        var r = records[id] ?? Record(count: 0, last: Date())
        r.count += 1
        r.last = Date()
        records[id] = r
        if records.count > 2000 {
            // 只保留最近用过的
            let keep = records.sorted { $0.value.last > $1.value.last }.prefix(1500)
            records = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if let data = try? JSONEncoder().encode(records) { try? data.write(to: url, options: .atomic) }
    }

    /// 0…300 的加分：次数越多、越近期越高（两周减半）
    func bonus(_ id: String) -> Int {
        guard let r = records[id] else { return 0 }
        let days = max(0, Date().timeIntervalSince(r.last) / 86_400)
        let value = Double(r.count) * pow(0.5, days / 14)
        return min(300, Int(value * 40))
    }

    func hasUsed(_ id: String) -> Bool { records[id] != nil }
}
