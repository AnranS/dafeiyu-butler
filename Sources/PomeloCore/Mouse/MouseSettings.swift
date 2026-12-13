import CoreGraphics
import Foundation

// 鼠标增强的设置：平滑滚动、滚动时的修饰键、鼠标按键自定义。
// 功能设计参考 Mac Mouse Fix（https://github.com/noah-nuebling/mac-mouse-fix），代码为独立实现。

// MARK: - 修饰键

public enum ModifierKey: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case control, option, shift, command

    public var id: String { rawValue }

    public var flag: CGEventFlags {
        switch self {
        case .control: return .maskControl
        case .option: return .maskAlternate
        case .shift: return .maskShift
        case .command: return .maskCommand
        }
    }

    public var symbol: String {
        switch self {
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .command: return "⌘"
        }
    }

    public var name: String {
        switch self {
        case .control: return "Control"
        case .option: return "Option"
        case .shift: return "Shift"
        case .command: return "Command"
        }
    }

    /// 只关心 ⌃⌥⇧⌘ 这四个键（大写锁定、Fn 等忽略）
    public static let mask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]

    public static func keys(in flags: CGEventFlags) -> Set<ModifierKey> {
        Set(allCases.filter { flags.contains($0.flag) })
    }

    public static func flags(_ keys: some Sequence<ModifierKey>) -> CGEventFlags {
        keys.reduce(into: CGEventFlags()) { $0.insert($1.flag) }
    }

    /// 按系统惯例的顺序显示：⌃⌥⇧⌘
    public static func display(_ keys: some Sequence<ModifierKey>) -> String {
        let set = Set(keys)
        return allCases.filter(set.contains).map(\.symbol).joined()
    }

    /// 只有一个修饰键时返回它（Mac Mouse Fix 的设置里可能是组合键，这里只支持单键）
    public static func single(in flags: CGEventFlags) -> ModifierKey? {
        let keys = self.keys(in: flags)
        return keys.count == 1 ? keys.first : nil
    }
}

// MARK: - 滚动

public struct ScrollSettings: Codable, Equatable, Sendable {
    public enum Smoothness: String, Codable, CaseIterable, Sendable, Identifiable {
        case off, low, regular, high
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .off: return L("关")
            case .low: return L("低")
            case .regular: return L("标准")
            case .high: return L("高")
            }
        }
    }

    public enum Speed: String, Codable, CaseIterable, Sendable, Identifiable {
        case system, low, medium, high
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .system: return L("跟随系统")
            case .low: return L("慢")
            case .medium: return L("中")
            case .high: return L("快")
            }
        }
    }

    /// 平滑程度：关 / 低（短动画）/ 标准 / 高（有惯性）
    public var smoothness: Smoothness = .regular
    /// 滚动速度（滚得越快，每一格走得越远）
    public var speed: Speed = .medium
    /// 慢慢滚时每一格走得更少，便于精确定位
    public var precise = false
    /// 反转鼠标滚轮方向（不影响触控板）
    public var reverse = false
    /// 模拟触控板：发送带“手指按下 / 抬起 / 惯性”阶段的滚动事件，页面边缘有回弹，浏览器等应用会按触控板处理
    public var trackpadSimulation = true

    /// 按住这些键滚动：横向滚动 / 精确滚动 / 快速滚动 / 缩放（nil 表示不用）
    public var horizontalKey: ModifierKey? = .shift
    public var preciseKey: ModifierKey? = .option
    public var fastKey: ModifierKey? = .control
    public var zoomKey: ModifierKey? = .command

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ScrollSettings()
        smoothness = c.lenient(.smoothness, d.smoothness)
        speed = c.lenient(.speed, d.speed)
        precise = c.lenient(.precise, d.precise)
        reverse = c.lenient(.reverse, d.reverse)
        trackpadSimulation = c.lenient(.trackpadSimulation, d.trackpadSimulation)
        // 可选值：存了 null 表示“不用”，没存才用默认值
        horizontalKey = c.lenientOptional(.horizontalKey, d.horizontalKey)
        preciseKey = c.lenientOptional(.preciseKey, d.preciseKey)
        fastKey = c.lenientOptional(.fastKey, d.fastKey)
        zoomKey = c.lenientOptional(.zoomKey, d.zoomKey)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(smoothness, forKey: .smoothness)
        try c.encode(speed, forKey: .speed)
        try c.encode(precise, forKey: .precise)
        try c.encode(reverse, forKey: .reverse)
        try c.encode(trackpadSimulation, forKey: .trackpadSimulation)
        try c.encode(horizontalKey, forKey: .horizontalKey)
        try c.encode(preciseKey, forKey: .preciseKey)
        try c.encode(fastKey, forKey: .fastKey)
        try c.encode(zoomKey, forKey: .zoomKey)
    }

    private enum CodingKeys: String, CodingKey {
        case smoothness, speed, precise, reverse, trackpadSimulation, horizontalKey, preciseKey, fastKey, zoomKey
    }
}

// MARK: - 按键

public enum ButtonTrigger: String, Codable, CaseIterable, Sendable, Identifiable {
    case click, doubleClick, hold, drag, scroll

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .click: return L("单击")
        case .doubleClick: return L("双击")
        case .hold: return L("长按")
        case .drag: return L("按住拖动")
        case .scroll: return L("按住滚动")
        }
    }

    /// 这种触发方式能选的动作类别
    public var category: MouseAction.Category {
        switch self {
        case .click, .doubleClick, .hold: return .instant
        case .drag: return .drag
        case .scroll: return .scroll
        }
    }
}

/// 鼠标按键编号从 1 开始：1 左键、2 右键、3 中键（滚轮按下）、4 和 5 是侧键（通常是后退 / 前进）
public enum MouseButtons {
    public static let middle = 3
    /// 可以自定义的按键（左右键不接管）
    public static let customizable = Array(3...12)

    public static func name(_ button: Int) -> String {
        switch button {
        case 1: return L("左键")
        case 2: return L("右键")
        case 3: return L("中键")
        case 4: return L("侧键 4")
        case 5: return L("侧键 5")
        default: return L("按键 \(button)")
        }
    }
}

public struct ButtonRemap: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    /// 按键编号（3 中键、4 / 5 侧键…）
    public var button: Int
    public var trigger: ButtonTrigger
    /// 同时按住的键盘修饰键（空 = 不按）
    public var modifiers: [ModifierKey]
    public var action: MouseAction

    public init(id: UUID = UUID(), button: Int, trigger: ButtonTrigger, modifiers: [ModifierKey] = [], action: MouseAction) {
        self.id = id
        self.button = button
        self.trigger = trigger
        self.modifiers = ModifierKey.allCases.filter(Set(modifiers).contains)
        self.action = action
    }

    public var modifierFlags: CGEventFlags { ModifierKey.flags(modifiers) }

    /// “⌘ + 侧键 4 单击”
    public var triggerTitle: String {
        let mods = ModifierKey.display(modifiers)
        return (mods.isEmpty ? "" : mods + " + ") + MouseButtons.name(button) + " " + trigger.title
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lenient(.id, UUID())
        button = try c.decode(Int.self, forKey: .button)
        trigger = try c.decode(ButtonTrigger.self, forKey: .trigger)
        modifiers = c.lenient(.modifiers, [ModifierKey]())
        action = try c.decode(MouseAction.self, forKey: .action)
    }

    private enum CodingKeys: String, CodingKey { case id, button, trigger, modifiers, action }
}

// MARK: - 动作

public struct MouseAction: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        // 系统功能（通过系统快捷键触发，和按下 ⌃↑ 等效果一样）
        case missionControl, appWindows, showDesktop, launchpad, spaceLeft, spaceRight
        case notificationCenter, lookUp, spotlight, screenshot
        /// 其他系统快捷功能（编号见 hotKeyID；从 Mac Mouse Fix 导入时使用）
        case symbolicHotKey
        // 导航
        case back, forward, smartZoom, middleClick
        // 媒体键
        case playPause, nextTrack, previousTrack, volumeUp, volumeDown, mute, brightnessUp, brightnessDown
        /// 自定义键盘快捷键
        case shortcut
        // 大肥鱼管家
        case launcher, clipboard
        /// 什么也不做（屏蔽这个按键）
        case none
        // 按住拖动
        case dragSpaces, dragScroll
        // 按住滚动
        case scrollZoom, scrollHorizontal, scrollPrecise, scrollFast, scrollSpaces, scrollVolume, scrollLaunchpadDesktop
    }

    public enum Category: Sendable { case instant, drag, scroll }

    public var kind: Kind
    /// 键盘快捷键（kind == .shortcut）
    public var keyCode: UInt16?
    public var keyFlags: UInt64?
    /// 快捷键的显示文字，例如“⌘⇧4”
    public var keyLabel: String?
    /// 系统快捷功能编号（kind == .symbolicHotKey）
    public var hotKeyID: Int?

    public init(_ kind: Kind) { self.kind = kind }

    public static func shortcut(keyCode: UInt16, flags: CGEventFlags, label: String) -> MouseAction {
        var a = MouseAction(.shortcut)
        a.keyCode = keyCode
        a.keyFlags = flags.intersection(ModifierKey.mask).rawValue
        a.keyLabel = label
        return a
    }

    public static func symbolicHotKey(_ id: Int) -> MouseAction {
        if let known = SymbolicHotKey.kind(for: id) { return MouseAction(known) }
        var a = MouseAction(.symbolicHotKey)
        a.hotKeyID = id
        return a
    }

    public var category: Category {
        switch kind {
        case .dragSpaces, .dragScroll: return .drag
        case .scrollZoom, .scrollHorizontal, .scrollPrecise, .scrollFast, .scrollSpaces, .scrollVolume, .scrollLaunchpadDesktop:
            return .scroll
        default: return .instant
        }
    }

    public var title: String {
        switch kind {
        case .missionControl: return L("调度中心")
        case .appWindows: return L("应用程序窗口")
        case .showDesktop: return L("显示桌面")
        case .launchpad: return L("启动台 / 应用程序")
        case .spaceLeft: return L("左边的桌面")
        case .spaceRight: return L("右边的桌面")
        case .notificationCenter: return L("通知中心")
        case .lookUp: return L("查询（词典 / 数据检测）")
        case .spotlight: return L("聚焦搜索")
        case .screenshot: return L("截屏与录屏")
        case .symbolicHotKey: return L("系统快捷功能 #\(hotKeyID ?? 0)")
        case .back: return L("后退")
        case .forward: return L("前进")
        case .smartZoom: return L("智能缩放")
        case .middleClick: return L("中键点按")
        case .playPause: return L("播放 / 暂停")
        case .nextTrack: return L("下一首")
        case .previousTrack: return L("上一首")
        case .volumeUp: return L("调高音量")
        case .volumeDown: return L("调低音量")
        case .mute: return L("静音")
        case .brightnessUp: return L("调高亮度")
        case .brightnessDown: return L("调低亮度")
        case .shortcut: return L("快捷键 \(KeyNames.localized(keyLabel ?? ""))")
        case .launcher: return L("启动器")
        case .clipboard: return L("剪贴板历史")
        case .none: return L("不做任何事")
        case .dragSpaces: return L("切换桌面与调度中心")
        case .dragScroll: return L("拖动滚动")
        case .scrollZoom: return L("缩放")
        case .scrollHorizontal: return L("横向滚动")
        case .scrollPrecise: return L("精确滚动")
        case .scrollFast: return L("快速滚动")
        case .scrollSpaces: return L("切换桌面")
        case .scrollVolume: return L("调节音量")
        case .scrollLaunchpadDesktop: return L("启动台与显示桌面")
        }
    }

    /// 补充说明（设置页里的小字）
    public var detail: String? {
        switch kind {
        case .back, .forward: return L("浏览器、访达、Xcode、VS Code 等都能用，会按应用选择最合适的方式")
        case .dragSpaces: return L("左右拖动切换桌面，向上拖打开调度中心，向下拖显示应用程序窗口")
        case .dragScroll: return L("像在触控板上用两指一样拖动页面")
        case .scrollSpaces: return L("向上滚切到左边的桌面，向下滚切到右边的桌面")
        case .scrollLaunchpadDesktop: return L("向上滚打开启动台，向下滚显示桌面")
        case .none: return L("按下后不会传给应用")
        default: return nil
        }
    }

    public var symbol: String {
        switch kind {
        case .missionControl: return "rectangle.3.group"
        case .appWindows: return "macwindow.on.rectangle"
        case .showDesktop: return "menubar.dock.rectangle"
        case .launchpad: return "square.grid.3x3"
        case .spaceLeft: return "arrow.left.square"
        case .spaceRight: return "arrow.right.square"
        case .notificationCenter: return "bell"
        case .lookUp: return "character.book.closed"
        case .spotlight: return "magnifyingglass"
        case .screenshot: return "camera.viewfinder"
        case .symbolicHotKey: return "command"
        case .back: return "chevron.backward"
        case .forward: return "chevron.forward"
        case .smartZoom: return "plus.magnifyingglass"
        case .middleClick: return "computermouse"
        case .playPause: return "playpause"
        case .nextTrack: return "forward"
        case .previousTrack: return "backward"
        case .volumeUp: return "speaker.wave.3"
        case .volumeDown: return "speaker.wave.1"
        case .mute: return "speaker.slash"
        case .brightnessUp: return "sun.max"
        case .brightnessDown: return "sun.min"
        case .shortcut: return "keyboard"
        case .launcher: return "magnifyingglass.circle"
        case .clipboard: return "doc.on.clipboard"
        case .none: return "nosign"
        case .dragSpaces: return "rectangle.split.3x1"
        case .dragScroll: return "hand.draw"
        case .scrollZoom: return "plus.magnifyingglass"
        case .scrollHorizontal: return "arrow.left.and.right"
        case .scrollPrecise: return "scope"
        case .scrollFast: return "hare"
        case .scrollSpaces: return "rectangle.split.3x1"
        case .scrollVolume: return "speaker.wave.2"
        case .scrollLaunchpadDesktop: return "square.grid.3x3"
        }
    }

    /// 设置页的动作菜单：按类别分组（不含导入专用的 symbolicHotKey 和需要录制的 shortcut）
    public static func menu(for category: Category) -> [(String, [Kind])] {
        switch category {
        case .instant:
            return [
                (L("导航"), [.back, .forward, .middleClick, .smartZoom]),
                (L("系统"), [.missionControl, .appWindows, .showDesktop, .spaceLeft, .spaceRight, .launchpad,
                         .notificationCenter, .spotlight, .lookUp, .screenshot]),
                (L("媒体"), [.playPause, .nextTrack, .previousTrack, .volumeUp, .volumeDown, .mute, .brightnessUp, .brightnessDown]),
                (L("大肥鱼管家"), [.launcher, .clipboard]),
                (L("其他"), [.none]),
            ]
        case .drag:
            return [(L("拖动"), [.dragSpaces, .dragScroll])]
        case .scroll:
            return [(L("滚动"), [.scrollZoom, .scrollHorizontal, .scrollPrecise, .scrollFast, .scrollSpaces, .scrollVolume,
                              .scrollLaunchpadDesktop])]
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        keyCode = try? c.decodeIfPresent(UInt16.self, forKey: .keyCode)
        keyFlags = try? c.decodeIfPresent(UInt64.self, forKey: .keyFlags)
        keyLabel = try? c.decodeIfPresent(String.self, forKey: .keyLabel)
        hotKeyID = try? c.decodeIfPresent(Int.self, forKey: .hotKeyID)
    }

    private enum CodingKeys: String, CodingKey { case kind, keyCode, keyFlags, keyLabel, hotKeyID }
}

// MARK: - 全部设置

public struct MouseSettings: Codable, Equatable, Sendable {
    /// 总开关（需要“辅助功能”权限）
    public var enabled = false
    public var scroll = ScrollSettings()
    public var remaps: [ButtonRemap] = MouseSettings.defaultRemaps
    /// 在这些应用里不做平滑滚动和变速（bundle id），例如游戏、远程桌面
    public var smoothExcludedApps: [String] = []
    /// 按住拖动时把指针固定在原处
    public var lockPointerDuringDrag = false

    public init() {}

    /// 默认：侧键 4 / 5 单击后退 / 前进；按住侧键 4 拖动切换桌面，按住侧键 5 拖动滚动页面；中键保持原样
    public static let defaultRemaps: [ButtonRemap] = [
        ButtonRemap(button: 4, trigger: .click, action: MouseAction(.back)),
        ButtonRemap(button: 5, trigger: .click, action: MouseAction(.forward)),
        ButtonRemap(button: 4, trigger: .drag, action: MouseAction(.dragSpaces)),
        ButtonRemap(button: 5, trigger: .drag, action: MouseAction(.dragScroll)),
    ]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = MouseSettings()
        enabled = c.lenient(.enabled, d.enabled)
        scroll = c.lenient(.scroll, d.scroll)
        // 单条规则解码失败（例如新版本加的动作）只丢弃那一条
        if let list = try? c.decodeIfPresent([Lossy<ButtonRemap>].self, forKey: .remaps) {
            remaps = list.compactMap(\.value)
        } else {
            remaps = d.remaps
        }
        smoothExcludedApps = c.lenient(.smoothExcludedApps, d.smoothExcludedApps)
        lockPointerDuringDrag = c.lenient(.lockPointerDuringDrag, d.lockPointerDuringDrag)
    }

    private enum CodingKeys: String, CodingKey { case enabled, scroll, remaps, smoothExcludedApps, lockPointerDuringDrag }

    /// 某个按键、某种触发方式、某组修饰键对应的规则
    public func remap(button: Int, trigger: ButtonTrigger, modifiers: CGEventFlags) -> ButtonRemap? {
        let mods = modifiers.intersection(ModifierKey.mask)
        return remaps.first { $0.button == button && $0.trigger == trigger && $0.modifierFlags == mods }
    }

    /// 同一按键 + 触发方式 + 修饰键只保留最后一条
    public mutating func normalize() {
        var seen = Set<String>()
        var result: [ButtonRemap] = []
        for r in remaps.reversed() {
            let key = "\(r.button)-\(r.trigger.rawValue)-\(r.modifierFlags.rawValue)"
            if seen.insert(key).inserted, r.action.category == r.trigger.category { result.append(r) }
        }
        remaps = result.reversed()
    }
}

// MARK: - 解码工具

/// 解码失败时不抛错，value 为 nil
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    /// 缺失或类型不对时用默认值（让旧版本存下的设置在新版本里仍然可用）
    func lenient<T: Decodable>(_ key: Key, _ fallback: T) -> T {
        let value: T? = try? decodeIfPresent(T.self, forKey: key)
        return value ?? fallback
    }

    /// 可选值：key 存在且为 null 时返回 nil；key 不存在时用默认值
    func lenientOptional<T: Decodable>(_ key: Key, _ fallback: T?) -> T? {
        guard contains(key) else { return fallback }
        if (try? decodeNil(forKey: key)) == true { return nil }
        return (try? decode(T.self, forKey: key)) ?? fallback
    }
}
