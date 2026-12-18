import AppKit
import ApplicationServices
import Observation
import PomeloCore
import SwiftUI

/// 显示器亮度：列出显示器、读取 / 设置亮度和对比度、键盘亮度键和快捷键、调节时的提示浮层。
@MainActor
@Observable
final class DisplayController {
    struct Item: Identifiable, Equatable {
        var device: DisplayDevice
        /// 0…100；nil 表示还没读到（或读不到）
        var brightness: Double?
        var contrast: Double?
        var id: CGDirectDisplayID { device.id }
    }

    /// 亮度键 / 快捷键调哪台显示器
    enum KeyTarget: String, CaseIterable, Identifiable {
        case cursor, all
        var id: String { rawValue }
        var title: String { self == .cursor ? L("鼠标所在的显示器") : L("所有显示器") }
    }

    private(set) var items: [Item] = []
    private(set) var loading = false
    private(set) var loadedOnce = false
    private(set) var trusted = AXIsProcessTrusted()
    private(set) var keysRunning = false
    private(set) var upHotKeyError: String?
    private(set) var downHotKeyError: String?

    /// 用键盘亮度键调节外接显示器
    var keysEnabled: Bool {
        didSet { defaults.set(keysEnabled, forKey: "brightnessKeys"); updateKeyTap() }
    }
    var keyTarget: KeyTarget {
        didSet { defaults.set(keyTarget.rawValue, forKey: "brightnessKeyTarget"); publishSnapshot() }
    }
    /// 调节时在屏幕上显示亮度
    var showHUD: Bool { didSet { defaults.set(showHUD, forKey: "brightnessHUD") } }
    var upHotKey: KeyCombo? { didSet { KeyCombo.save(upHotKey, "brightnessUpHotKey"); registerHotKeys() } }
    var downHotKey: KeyCombo? { didSet { KeyCombo.save(downHotKey, "brightnessDownHotKey"); registerHotKeys() } }

    /// 一档 = 1/16（和系统亮度键一样）；按住 ⌥⇧ 时 1/64
    nonisolated static let step = 100.0 / 16
    nonisolated static let fineStep = 100.0 / 64

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let service = DisplayBrightnessService.shared
    @ObservationIgnored private var keyTap: MediaKeyTap?
    @ObservationIgnored private var refreshToken = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var hiddenForSample = false
    /// 给事件线程看的快照（亮度键要立刻决定是否接管）
    @ObservationIgnored private let snapshot = Locked(KeySnapshot())

    struct KeySnapshot {
        var enabled = false
        var target = KeyTarget.cursor
        var methods: [CGDirectDisplayID: BrightnessMethod] = [:]
    }

    init() {
        defaults.register(defaults: ["brightnessKeys": true, "brightnessKeyTarget": "cursor", "brightnessHUD": true])
        keysEnabled = defaults.bool(forKey: "brightnessKeys")
        keyTarget = KeyTarget(rawValue: defaults.string(forKey: "brightnessKeyTarget") ?? "cursor") ?? .cursor
        showHUD = defaults.bool(forKey: "brightnessHUD")
        upHotKey = KeyCombo.load("brightnessUpHotKey", default: nil)
        downHotKey = KeyCombo.load("brightnessDownHotKey", default: nil)
    }

    // MARK: 启动

    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            // 插拔显示器后稍等一会儿，DDC 通道才准备好
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if AXIsProcessTrusted() != self.trusted { self.updateKeyTap() }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
        refresh()
        registerHotKeys()
        updateKeyTap()
    }

    /// 重新列出显示器并读取亮度（DDC 较慢，在后台做）
    func refresh() {
        guard !hiddenForSample else { return }
        refreshToken += 1
        let token = refreshToken
        loading = true
        let service = service
        Task.detached(priority: .userInitiated) {
            let devices = service.refresh()
            let values: [CGDirectDisplayID: (Double?, Double?)] = Dictionary(uniqueKeysWithValues: devices.map { d in
                (d.id, (service.brightness(of: d.id).map { $0 * 100 },
                        d.supportsContrast ? service.contrast(of: d.id).map { $0 * 100 } : nil))
            })
            await MainActor.run {
                guard token == self.refreshToken else { return }
                self.items = devices.map { Item(device: $0, brightness: values[$0.id]?.0, contrast: values[$0.id]?.1) }
                self.loading = false
                self.loadedOnce = true
                self.publishSnapshot()
            }
        }
    }

    /// 调试渲染的示例页用：不列本机的显示器（外接显示器的型号不进截图）。还在读的那次结果丢掉，
    /// 之后的 refresh() 也不再读（菜单栏面板出现时会 refresh 一次）
    func hideForSample() {
        hiddenForSample = true
        refreshToken += 1
        items = []
        loading = false
        loadedOnce = true
    }

    // MARK: 设置

    func setBrightness(_ value: Double, for id: CGDirectDisplayID) {
        let v = min(100, max(0, value))
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].brightness = v
        service.setBrightness(v / 100, of: id)
    }

    func setContrast(_ value: Double, for id: CGDirectDisplayID) {
        let v = min(100, max(0, value))
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].contrast = v
        service.setContrast(v / 100, of: id)
    }

    /// 所有显示器设成同一个亮度
    func setAll(_ value: Double) {
        for item in items { setBrightness(value, for: item.id) }
    }

    var averageBrightness: Double? {
        let values = items.compactMap(\.brightness)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    /// 相对调节：target 为 nil 时按设置（鼠标所在 / 全部）
    @discardableResult
    func step(_ delta: Double, target: KeyTarget? = nil, hud: Bool? = nil) -> Bool {
        let ids = targetIDs(target ?? keyTarget)
        guard !ids.isEmpty else { return false }
        var last: Double?
        for id in ids {
            guard let current = items.first(where: { $0.id == id })?.brightness else { continue }
            let v = min(100, max(0, current + delta))
            setBrightness(v, for: id)
            last = v
        }
        guard let value = last else {
            refresh()
            return false
        }
        if hud ?? showHUD {
            let name = ids.count > 1 ? L("所有显示器") : (items.first { $0.id == ids[0] }?.device.name ?? L("显示器"))
            BrightnessHUD.show(name: name, value: value, on: ids.count > 1 ? nil : ids[0])
        }
        return true
    }

    private func targetIDs(_ target: KeyTarget) -> [CGDirectDisplayID] {
        switch target {
        case .all: return items.map(\.id)
        case .cursor:
            if let id = DisplayBrightnessService.displayUnderCursor(), items.contains(where: { $0.id == id }) { return [id] }
            return items.first.map { [$0.id] } ?? []
        }
    }

    // MARK: 亮度键与快捷键

    /// 事件线程调用：要不要接管这次亮度调节（目标是外接显示器时接管；内建屏、苹果显示器交给系统）
    nonisolated func handleExternalBrightness(up: Bool, fine: Bool, isDown: Bool) -> Bool {
        let snap = snapshot.withLock { $0 }
        guard snap.enabled, !snap.methods.isEmpty else { return false }
        let targets: [CGDirectDisplayID]
        if snap.target == .all {
            targets = Array(snap.methods.keys)
        } else if let id = DisplayBrightnessService.displayUnderCursor() {
            targets = [id]
        } else {
            targets = []
        }
        guard !targets.isEmpty, targets.contains(where: { snap.methods[$0] != nil && snap.methods[$0] != .system }) else { return false }
        if isDown {
            let delta = (fine ? Self.fineStep : Self.step) * (up ? 1 : -1)
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = self.step(delta) } }
        }
        return true
    }

    private func publishSnapshot() {
        let methods = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.device.method) })
        let enabled = keysEnabled
        let target = keyTarget
        snapshot.withLock {
            $0.enabled = enabled
            $0.target = target
            $0.methods = methods
        }
    }

    func updateKeyTap() {
        trusted = AXIsProcessTrusted()
        publishSnapshot()
        if keysEnabled && trusted {
            if keyTap == nil {
                let tap = MediaKeyTap { [weak self] press in
                    guard let self, press.key == MediaKeyTap.Key.brightnessUp || press.key == MediaKeyTap.Key.brightnessDown else { return false }
                    let fine = press.flags.contains(.maskAlternate) && press.flags.contains(.maskShift)
                    return self.handleExternalBrightness(up: press.key == MediaKeyTap.Key.brightnessUp, fine: fine, isDown: press.isDown)
                }
                keysRunning = tap.start()
                if keysRunning { keyTap = tap }
            }
        } else {
            keyTap?.stop()
            keyTap = nil
            keysRunning = false
        }
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private static let upHotKeyID: UInt32 = 20
    private static let downHotKeyID: UInt32 = 21

    private func registerHotKeys() {
        let center = HotKeyCenter.shared
        let upOK = center.register(id: Self.upHotKeyID, combo: upHotKey) { [weak self] in _ = self?.step(Self.step) }
        let downOK = center.register(id: Self.downHotKeyID, combo: downHotKey) { [weak self] in _ = self?.step(-Self.step) }
        upHotKeyError = upOK ? nil : L("\(upHotKey?.display ?? "")已被其他应用占用")
        downHotKeyError = downOK ? nil : L("\(downHotKey?.display ?? "")已被其他应用占用")
    }
}

// MARK: - 亮度提示浮层

/// 调节时在屏幕右上角显示一会儿（和系统音量 / 亮度提示的位置一致），不抢焦点、不挡鼠标
@MainActor
enum BrightnessHUD {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(name: String, value: Double, on display: CGDirectDisplayID?) {
        let host = NSHostingView(rootView: BrightnessHUDView(name: name, value: value).padding(10)
            .momentsAppearance(NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light))
        let size = host.fittingSize
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
            panel = p
            return p
        }()
        p.contentView = host
        let screen = display.flatMap { id in
            NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
        } ?? NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let vf = screen?.visibleFrame ?? .zero
        p.setFrame(NSRect(x: vf.maxX - size.width - 6, y: vf.maxY - size.height - 4, width: size.width, height: size.height), display: true)
        if !p.isVisible || p.alphaValue < 1 {
            p.alphaValue = 0
            p.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.12; p.animator().alphaValue = 1 }
        }
        hideWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; p.animator().alphaValue = 0 }) {
                    MainActor.assumeIsolated { if p.alphaValue == 0 { p.orderOut(nil) } }
                }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }
}

private struct BrightnessHUDView: View {
    let name: String
    let value: Double

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: value < 30 ? "sun.min.fill" : "sun.max.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.amber)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(name).font(.geist(12, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 8)
                    Text("\(Int(value.rounded()))%").font(.geistMono(12, .medium)).foregroundStyle(Theme.ink2)
                }
                MeterBar(fraction: value / 100, color: Theme.amber, height: 5)
            }
            .frame(width: 190)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .glassPanel(cornerRadius: 16)
    }
}
