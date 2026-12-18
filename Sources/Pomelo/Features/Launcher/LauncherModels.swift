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
    /// 一个 emoji（笔记页面的图标）
    case emoji(String)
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
    /// 留在启动器里，把输入框换成这段文字（快捷链接：填好关键词等着输入参数）
    case setQuery(String)
    case none
}

struct LauncherAction: Identifiable {
    let id = UUID()
    var title: String
    var symbol: String
    var shortcut: LauncherShortcut? = nil
    var destructive = false
    var confirm: LauncherConfirm? = nil
    /// 确认框里写着会变的数字（废纸篓里有几项、要退出哪几个应用）时用：按下去那一刻重新生成，
    /// 不用建条目时的旧数字。有它就以它为准，返回 nil 表示这一刻不用确认；没有就用上面固定的 confirm
    var confirmNow: (@MainActor () -> LauncherConfirm?)? = nil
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
    /// SearchMatcher.keys 生成的搜索键，建条目时就处理成能直接按字节比的形式（打字时每个条目都要比一遍）
    var keys: SearchMatcher.Keys = .empty
    /// 剪贴板条目（右侧预览用）
    var clip: ClipboardHistory.Entry? = nil
    /// 别名（已归一化，快捷链接的关键词）：输入和别名完全一样时排在最前
    var aliases: [String] = []

    var isApp: Bool { id.hasPrefix("app:") }
}

struct LauncherSection: Identifiable {
    var id: String
    var title: String
    var items: [LauncherItem]
}

// MARK: - 数据目录

/// 启动器的数据（剪贴板历史、使用记录）所在的目录。调试渲染、自检和空闲探针时换成临时目录：
/// 调试包的偏好（保留天数）和正式 App 不同，不能让它去整理、改写真实的剪贴板历史
/// （空闲探针会把启动器和剪贴板记录都真的跑起来，以前它读写的就是正式的那份）
enum LauncherStorage {
    static let directory: String = {
        #if DEBUG
        let args = CommandLine.arguments
        if args.contains("-PomeloRenderPages") || args.contains("-PomeloLauncherSelfTest") || args.contains("-PomeloIdleProbe") {
            removeStaleDebugDirectories()
            let dir = Paths.join(NSTemporaryDirectory(), "dafeiyu-launcher-debug-\(getpid())")
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            return dir
        }
        #endif
        return Brand.supportDirectory
    }()

    /// 调试渲染、自检结束时删掉上面的临时目录（正式的数据目录不动）
    static func removeDebugDirectory() {
        #if DEBUG
        guard Paths.name(directory).hasPrefix("dafeiyu-launcher-debug-"), directory != Brand.supportDirectory else { return }
        try? FileManager.default.removeItem(atPath: directory)
        #endif
    }

    #if DEBUG
    /// 以前的调试运行没来得及删的临时目录（被中途结束时会剩下，里面可能有那次运行期间复制过的内容）：放了一小时以上的清掉
    private static func removeStaleDebugDirectories() {
        let tmp = NSTemporaryDirectory()
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: tmp)) ?? [] where name.hasPrefix("dafeiyu-launcher-debug-") {
            let path = Paths.join(tmp, name)
            guard let modified = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                  Date().timeIntervalSince(modified) > 3600 else { continue }
            try? fm.removeItem(atPath: path)
        }
    }
    #endif
}

// MARK: - 记住用过什么、用什么查询找到的（排序用）

/// 存在 launcher-memory.json（和剪贴板历史在同一个数据目录）。第一次运行时把旧版的 launcher-usage.json 换算过来
@MainActor
final class LauncherMemoryStore {
    private(set) var memory = LauncherMemory()
    private let url: URL
    private var saveWork: DispatchWorkItem?
    nonisolated private static let ioQueue = DispatchQueue(label: "app.dafeiyu.launcher.memory", qos: .utility)

    init() {
        let dir = URL(fileURLWithPath: LauncherStorage.directory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("launcher-memory.json")
        // 文件在却解不开时（写坏了、被别的版本写成不认识的格式），JSONFile 先把它改名留一份
        // （launcher-memory.json.corrupt-…）：以前是当成空的继续用，下一次保存就把原来的记忆盖掉了
        if let m = JSONFile.load(LauncherMemory.self, from: url.path) {
            memory = m
        } else if let data = try? Data(contentsOf: dir.appendingPathComponent("launcher-usage.json")),
                  let old = try? JSONDecoder().decode([String: OldRecord].self, from: data) {
            memory = LauncherMemory.migrated(from: old.mapValues { (count: $0.count, last: $0.last) })
        }
    }

    private struct OldRecord: Codable { var count: Int; var last: Date }

    func record(_ id: String, query: String) {
        memory.record(id, query: query)
        save()
    }

    func hasUsed(_ id: String) -> Bool { memory.hasUsed(id) }

    /// 停顿一下再在后台写（原子写入）
    private func save() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let snapshot = self.memory
                let url = self.url
                Self.ioQueue.async {
                    if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
                }
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }
}

// MARK: - 快捷链接

/// 快捷链接列表（设置 › 启动器里编辑），存在偏好设置里。没有存过时用预设
@MainActor
@Observable
final class QuicklinkStore {
    private static let key = "launcherQuicklinks"
    var items: [Quicklink] { didSet { save() } }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key), let list = try? JSONDecoder().decode([Quicklink].self, from: data) {
            items = list
        } else {
            items = Quicklink.presets
        }
    }

    func resetToPresets() { items = Quicklink.presets }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    /// 显示用的名字：预设的中文名在英文界面翻译
    static func displayName(_ q: Quicklink) -> String {
        let name = q.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? (q.homeURL?.host ?? L("快捷链接")) : L10n.lookup(name)
    }

    /// 放进中文句子时，英文开头 / 结尾的名字两边加空格（“用 GitHub 搜索”“用 B 站搜索”，“用百度搜索”不加）
    static func spaced(_ name: String) -> String {
        guard !L10n.isEnglish else { return name }
        var s = name
        if s.first?.isASCII == true { s = " " + s }
        if s.last?.isASCII == true { s += " " }
        return s
    }
}
