import CoreGraphics
import Foundation

/// 从 Mac Mouse Fix 3 的设置文件导入（~/Library/Application Support/com.nuebling.mac-mouse-fix/config.plist）。
/// 只读取，不修改 Mac Mouse Fix 的任何文件。
public enum MacMouseFixImport {
    public static let helperBundleID = "com.nuebling.mac-mouse-fix.helper"
    public static let appBundleID = "com.nuebling.mac-mouse-fix"

    public static var configPath: String {
        Paths.lib("Application Support/com.nuebling.mac-mouse-fix/config.plist")
    }

    public static var hasConfig: Bool { FileManager.default.fileExists(atPath: configPath) }

    public struct Result: Sendable {
        public var settings: MouseSettings
        /// 导入了哪些（给用户看）
        public var imported: [String]
        /// 跳过了哪些（大肥鱼管家不支持的设置）
        public var skipped: [String]
    }

    /// 读取并转换；文件不存在或格式不对时返回 nil。保留 base 里的总开关和排除列表
    public static func load(base: MouseSettings) -> Result? {
        guard let data = FileManager.default.contents(atPath: configPath),
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return convert(root, base: base)
    }

    public static func convert(_ root: [String: Any], base: MouseSettings) -> Result {
        var s = base
        var imported: [String] = []
        var skipped: [String] = []

        if let scroll = root["Scroll"] as? [String: Any] {
            var sc = base.scroll
            switch scroll["smooth"] as? String {
            case "off": sc.smoothness = .off
            case "low": sc.smoothness = .low
            case "regular": sc.smoothness = .regular
            case "high": sc.smoothness = .high
            default: break
            }
            if let v = scroll["speed"] as? String, let speed = ScrollSettings.Speed(rawValue: v) { sc.speed = speed }
            if let v = scroll["precise"] as? Bool { sc.precise = v }
            if let v = scroll["reverseDirection"] as? Bool { sc.reverse = v }
            if let v = scroll["trackpadSimulation"] as? Bool { sc.trackpadSimulation = v }
            if let mods = scroll["modifiers"] as? [String: Any] {
                func key(_ name: String) -> ModifierKey? {
                    guard let raw = (mods[name] as? NSNumber)?.uint64Value, raw != 0 else { return nil }
                    return ModifierKey.single(in: CGEventFlags(rawValue: raw))
                }
                sc.horizontalKey = key("horizontal")
                sc.preciseKey = key("precise")
                sc.fastKey = key("swift")
                sc.zoomKey = key("zoom")
            }
            s.scroll = sc
            imported.append(L("滚动：平滑 \(sc.smoothness.title)、速度 \(sc.speed.title)") + (sc.trackpadSimulation ? L("、模拟触控板") : "")
                            + (sc.reverse ? L("、反转方向") : ""))
        }

        if let general = root["General"] as? [String: Any], let lock = general["lockPointerDuringDrag"] as? Bool {
            s.lockPointerDuringDrag = lock
        }

        if let remaps = root["Remaps"] as? [[String: Any]] {
            var list: [ButtonRemap] = []
            for dict in remaps {
                switch remap(from: dict) {
                case .success(let r):
                    list.append(r)
                    imported.append("\(r.triggerTitle) → \(r.action.title)")
                case .failure(let reason):
                    skipped.append(reason.text)
                }
            }
            s.remaps = list
            s.normalize()
        }
        return Result(settings: s, imported: imported, skipped: skipped)
    }

    struct Skip: Error { let text: String }

    static func remap(from dict: [String: Any]) -> Swift.Result<ButtonRemap, Skip> {
        let effect = dict["effect"] as? [String: Any] ?? [:]
        let pre = dict["modifiers"] as? [String: Any] ?? [:]
        var mods: [ModifierKey] = []
        if let raw = (pre["keyboardModifiers"] as? NSNumber)?.uint64Value {
            mods = Array(ModifierKey.keys(in: CGEventFlags(rawValue: raw)))
        }
        let buttonMods = pre["buttonModifiers"] as? [[String: Any]] ?? []

        // 触发方式
        let button: Int
        let trigger: ButtonTrigger
        if let t = dict["trigger"] as? [String: Any] {
            guard buttonMods.isEmpty else { return .failure(Skip(text: L("按住一个键再按另一个键的组合（暂不支持）"))) }
            guard let b = (t["button"] as? NSNumber)?.intValue, b >= 3 else { return .failure(Skip(text: L("左右键的设置"))) }
            let level = (t["level"] as? NSNumber)?.intValue ?? 1
            let duration = t["duration"] as? String ?? "click"
            button = b
            switch (duration, level) {
            case ("click", 1): trigger = .click
            case ("click", 2): trigger = .doubleClick
            case ("hold", 1): trigger = .hold
            default: return .failure(Skip(text: L("\(MouseButtons.name(b)) 的\(level)连击 / 长按组合（暂不支持）")))
            }
        } else if let t = dict["trigger"] as? String, t == "dragTrigger" || t == "scrollTrigger" {
            guard buttonMods.count == 1, let b = (buttonMods[0]["button"] as? NSNumber)?.intValue, b >= 3,
                  ((buttonMods[0]["level"] as? NSNumber)?.intValue ?? 1) == 1 else {
                return .failure(Skip(text: L("多个按键组合的拖动 / 滚动（暂不支持）")))
            }
            button = b
            trigger = t == "dragTrigger" ? .drag : .scroll
        } else {
            return .failure(Skip(text: L("无法识别的触发方式")))
        }

        // 动作
        let action: MouseAction
        switch trigger {
        case .drag:
            switch effect["modifiedDragType"] as? String {
            case "threeFingerSwipe": action = MouseAction(.dragSpaces)
            case "twoFingerSwipe": action = MouseAction(.dragScroll)
            default: return .failure(Skip(text: L("\(MouseButtons.name(button)) 拖动：\(effect["modifiedDragType"] as? String ?? "?")（暂不支持）")))
            }
        case .scroll:
            if let input = effect["modifiedScrollInputModification"] as? String {
                switch input {
                case "precision": action = MouseAction(.scrollPrecise)
                case "fast": action = MouseAction(.scrollFast)
                default: return .failure(Skip(text: L("\(MouseButtons.name(button)) 滚动：\(input)（暂不支持）")))
                }
            } else {
                switch effect["modifiedScrollEffectModification"] as? String {
                case "zoom": action = MouseAction(.scrollZoom)
                case "horizontal": action = MouseAction(.scrollHorizontal)
                case "fourFingerPinch": action = MouseAction(.scrollLaunchpadDesktop)
                case "threeFingerSwipeHorizontal": action = MouseAction(.scrollSpaces)
                case let other: return .failure(Skip(text: L("\(MouseButtons.name(button)) 滚动：\(other ?? "?")（暂不支持）")))
                }
            }
        default:
            guard let a = instantAction(effect) else {
                return .failure(Skip(text: L("\(MouseButtons.name(button)) \(trigger.title)：\(effect["type"] as? String ?? "?")（暂不支持）")))
            }
            action = a
        }
        return .success(ButtonRemap(button: button, trigger: trigger, modifiers: mods, action: action))
    }

    static func instantAction(_ effect: [String: Any]) -> MouseAction? {
        switch effect["type"] as? String {
        case "symbolicHotkey":
            guard let id = (effect["variant"] as? NSNumber)?.intValue else { return nil }
            return .symbolicHotKey(id)
        case "navigationSwipe":
            switch effect["variant"] as? String {
            case "left": return MouseAction(.back)
            case "right": return MouseAction(.forward)
            default: return nil
            }
        case "smartZoom":
            return MouseAction(.smartZoom)
        case "keyboardShortcut":
            guard let code = (effect["keycode"] as? NSNumber)?.uint16Value else { return nil }
            let flags = CGEventFlags(rawValue: (effect["flags"] as? NSNumber)?.uint64Value ?? 0)
            return .shortcut(keyCode: code, flags: flags, label: KeyNames.label(keyCode: code, flags: flags))
        case "systemDefinedEvent":
            let map: [Int: MouseAction.Kind] = [16: .playPause, 17: .nextTrack, 18: .previousTrack, 0: .volumeUp,
                                                1: .volumeDown, 7: .mute, 2: .brightnessUp, 3: .brightnessDown]
            guard let t = (effect["systemDefinedEventType"] as? NSNumber)?.intValue, let kind = map[t] else { return nil }
            return MouseAction(kind)
        case "mouseButton":
            let button = (effect["button"] as? NSNumber)?.intValue
            let clicks = (effect["nOfClicks"] as? NSNumber)?.intValue ?? 1
            return button == MouseButtons.middle && clicks == 1 ? MouseAction(.middleClick) : nil
        default:
            return nil
        }
    }
}

/// 按键码 → 显示文字（美式键位，只用于显示）
public enum KeyNames {
    static let names: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 36: "↩", 37: "L",
        38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 48: "⇥",
        49: "空格", 50: "`", 51: "⌫", 53: "⎋", 117: "⌦", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",  // l10n:keep 存下来的按键名，显示时 localized
        123: "←", 124: "→", 125: "↓", 126: "↑", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    /// 保存下来的按键文字（“⌘空格”“键 105”）按当前语言显示
    public static func localized(_ label: String) -> String {
        var s = label.replacingOccurrences(of: "空格", with: L("空格"))
        if let r = s.range(of: #"键 (\d+)"#, options: .regularExpression) {
            let code = s[r].dropFirst(2)
            s.replaceSubrange(r, with: L("键 \(code)"))
        }
        return s
    }

    public static func label(keyCode: UInt16, flags: CGEventFlags) -> String {
        ModifierKey.display(ModifierKey.keys(in: flags)) + (names[keyCode] ?? "键 \(keyCode)")  // l10n:keep 存下来的按键名，显示时 localized
    }
}
