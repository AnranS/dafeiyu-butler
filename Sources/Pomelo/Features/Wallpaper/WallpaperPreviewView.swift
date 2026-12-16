import AppKit
import Carbon.HIToolbox
import PomeloCore
import SwiftUI

/// 壁纸的放大预览：整个窗口压暗，大图居中。双指捏合、双击或点放大镜放大，放大后拖动、两指滑动看细节；
/// ← → 切换，↩ 设为壁纸，Esc 或空格关闭，点图外面的空白也关闭。“全屏看”按设成桌面时的样子铺满整块屏幕。
/// 先拿缩略图顶着，原图下好了再换上（下好的原图之后设为壁纸时直接用，不再下一遍）。
struct WallpaperPreviewOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let m = model.wallpaper
        ZStack {
            if model.section == .wallpaper, let item = m.preview {
                WallpaperPreviewContent(item: item)
                    .transition(.opacity)
            }
        }
        .animation(Motion.ease, value: m.preview == nil)
    }
}

private struct WallpaperPreviewContent: View {
    @Environment(AppModel.self) private var model
    let item: WallpaperItem
    @State private var zoomed = false
    /// 点放大镜按钮：每点一次加一，图那边看到变了就切换放大 / 适合窗口
    @State private var zoomToggle = 0

    /// 压暗的底上用固定的浅色字（深浅外观下预览都是暗的）
    private static let ink = Color.white.opacity(0.92)
    private static let ink3 = Color.white.opacity(0.55)

    var body: some View {
        let m = model.wallpaper
        ZStack {
            Color.black.opacity(0.9)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { m.closePreview() }
            ZoomableImage(image: m.previewImage ?? m.previewThumb, pixelSize: pixelSize, itemID: item.id,
                          zoomToggle: zoomToggle, zoomed: $zoomed,
                          onBackgroundClick: { m.closePreview() }, onKey: handle)
                .padding(EdgeInsets(top: 60, leading: 78, bottom: 96, trailing: 78))
            stepButtons
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                bottomBar
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
        }
        .environment(\.colorScheme, .dark)
    }

    /// 大图的像素尺寸（决定“原始像素”多大）：大图到了按大图；没到时比例按缩略图，长边按原图（最多 4096）估
    private var pixelSize: CGSize {
        let m = model.wallpaper
        if let image = m.previewImage, image.size.width > 0, image.size.height > 0 { return image.size }
        let w = item.width ?? 0, h = item.height ?? 0
        let long = CGFloat(min(WallpaperModel.previewMaxPixel, w > 0 && h > 0 ? max(w, h) : 3840))
        let aspect: CGFloat
        if let t = m.previewThumb, t.size.width > 0, t.size.height > 0 {
            aspect = t.size.width / t.size.height
        } else if w > 0, h > 0 {
            aspect = CGFloat(w) / CGFloat(h)
        } else {
            aspect = item.orientation == .portrait ? 9.0 / 16.0 : 16.0 / 9.0
        }
        return aspect >= 1 ? CGSize(width: long, height: (long / aspect).rounded())
                           : CGSize(width: (long * aspect).rounded(), height: long)
    }

    // MARK: 上面：第几张、快捷键、加载状态、放大和关闭

    private var topBar: some View {
        let m = model.wallpaper
        return HStack(spacing: 12) {
            if let pos = m.previewPosition, pos.count > 1 {
                Text(verbatim: "\(pos.index) / \(pos.count)")
                    .font(.geistMono(12, .medium)).foregroundStyle(Self.ink)
            }
            Text("← → 切换 · 双击放大 · ↩ 设为壁纸 · Esc 关闭")
                .font(.uiCaption).foregroundStyle(Self.ink3).lineLimit(1)
            Spacer(minLength: 12)
            status
            Spacer(minLength: 12)
            Button { zoomToggle += 1 } label: {
                Image(systemName: zoomed ? "arrow.down.right.and.arrow.up.left" : "plus.magnifyingglass")
            }
            .buttonStyle(IconCircleButtonStyle())
            .help(zoomed ? L("适合窗口") : L("放大到原图像素（双击图片也可以）"))
            Button { m.closePreview() } label: { Image(systemName: "xmark") }
                .buttonStyle(IconCircleButtonStyle())
                .help(L("关闭（Esc）"))
        }
        .foregroundStyle(Self.ink)
        // 让开左上角的红绿灯
        .padding(.leading, 70)
        .frame(height: 30)
    }

    @ViewBuilder private var status: some View {
        let m = model.wallpaper
        if let err = m.previewError {
            HStack(spacing: 8) {
                Label(L("大图没加载出来：\(err)"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warn).lineLimit(1)
                Button(L("重试")) { m.retryPreview() }
                    .buttonStyle(StudioButtonStyle(kind: .secondary))
            }
            .font(.uiCaption)
        } else if m.previewLoading, m.previewImage == nil {
            HStack(spacing: 8) {
                if let p = m.previewProgress {
                    ProgressView(value: p).progressViewStyle(.circular).controlSize(.small)
                    Text(L("正在下载原图 \(Int(p * 100))%")).monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                    Text("正在加载大图…")
                }
            }
            .font(.uiCaption)
            .foregroundStyle(Self.ink)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(Color.white.opacity(0.1)))
        }
    }

    // MARK: 左右切换

    private var stepButtons: some View {
        let m = model.wallpaper
        return HStack {
            stepButton(-1, symbol: "chevron.left", help: L("上一张（←）"))
            Spacer()
            if m.previewLoadingMore {
                ProgressView().controlSize(.small).frame(width: 40, height: 40)
            } else {
                stepButton(1, symbol: "chevron.right", help: L("下一张（→）"))
            }
        }
        .padding(.horizontal, 22)
    }

    private func stepButton(_ step: Int, symbol: String, help: String) -> some View {
        let m = model.wallpaper
        let enabled = m.canStepPreview(step)
        return Button { m.stepPreview(step) } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Self.ink)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.white.opacity(0.1)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
        .help(help)
    }

    // MARK: 下面：标题、出处和操作

    private var bottomBar: some View {
        let m = model.wallpaper
        let applying = m.applyingID == item.id
        let inUse = m.isInUse(item)
        let favorite = m.isFavorite(item)
        let subtitle = item.gallerySubtitle
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.geist(14, .semibold)).foregroundStyle(Self.ink).lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.uiCaption).foregroundStyle(Self.ink3).lineLimit(1)
                }
            }
            .help(subtitle.isEmpty ? item.title : item.title + "\n" + subtitle)
            Spacer(minLength: 16)
            Button { m.apply(item) } label: {
                if applying {
                    ProgressView().controlSize(.small)
                } else {
                    Label(inUse ? L("使用中") : L("设为壁纸"), systemImage: inUse ? "checkmark.circle.fill" : "checkmark.rectangle")
                }
            }
            .buttonStyle(StudioButtonStyle(kind: .primary))
            .disabled(m.applyingID != nil)
            .help(L("\(m.applyHelp(item))（↩）"))
            if item.source != .theme {
                Button { m.toggleFavorite(item) } label: {
                    Image(systemName: favorite ? "heart.fill" : "heart")
                        .foregroundStyle(favorite ? Theme.danger : Self.ink)
                }
                .buttonStyle(IconCircleButtonStyle())
                .help(favorite ? L("取消收藏") : L("收藏"))
            }
            Button { m.saveToPictures(item) } label: {
                if m.savingID == item.id {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "square.and.arrow.down")
                }
            }
            .buttonStyle(IconCircleButtonStyle())
            .disabled(m.savingID != nil)
            .help(L("保存到“图片”"))
            if let page = item.pageURL {
                Button { NSWorkspace.shared.open(page) } label: { Image(systemName: "arrow.up.right.square") }
                    .buttonStyle(IconCircleButtonStyle())
                    .help(L("打开出处"))
            }
            Button { showFullScreen() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(IconCircleButtonStyle())
                .disabled(m.previewImage == nil)
                .help(L("全屏看：按设成桌面时的样子铺满整块屏幕，按任意键退出"))
        }
        .foregroundStyle(Self.ink)
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(white: 0.12).opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        // 点面板上的空白处不关闭预览
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onTapGesture {}
        .frame(maxWidth: 960)
    }

    private func showFullScreen() {
        guard let image = model.wallpaper.previewImage else { return }
        WallpaperFullScreen.show(image, from: NSApp.keyWindow ?? NSApp.mainWindow, hideNotch: model.prefs.wallpaperHideNotch)
    }

    /// 键盘（图那边只把自己窗口里的按键转过来）
    private func handle(_ key: PreviewKey) -> Bool {
        let m = model.wallpaper
        switch key {
        case .close: m.closePreview()
        case .previous: m.stepPreview(-1)
        case .next: m.stepPreview(1)
        case .apply: if m.applyingID == nil { m.apply(item) }
        }
        return true
    }
}

/// 预览里处理的按键（按着 ⌘、⌃、⌥ 的不管，留给菜单）
enum PreviewKey {
    case close, previous, next, apply

    init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
        switch Int(keyCode) {
        case kVK_Escape, kVK_Space: self = .close
        case kVK_LeftArrow: self = .previous
        case kVK_RightArrow: self = .next
        case kVK_Return, kVK_ANSI_KeypadEnter: self = .apply
        default: return nil
        }
    }
}

// MARK: - 可以缩放的大图

/// AppKit 的 NSScrollView：双指捏合缩放、双击在“适合窗口”和“原图像素”之间切换，放大后拖动或两指滑动平移
private struct ZoomableImage: NSViewRepresentable {
    let image: NSImage?
    let pixelSize: CGSize
    let itemID: String
    let zoomToggle: Int
    @Binding var zoomed: Bool
    let onBackgroundClick: () -> Void
    let onKey: (PreviewKey) -> Bool

    func makeNSView(context: Context) -> ZoomImageScrollView {
        let v = ZoomImageScrollView(frame: .zero)
        v.lastZoomToggle = zoomToggle
        return v
    }

    func updateNSView(_ v: ZoomImageScrollView, context: Context) {
        let binding = $zoomed
        v.onBackgroundClick = onBackgroundClick
        v.onKey = onKey
        v.onZoomChange = { z in
            // 不在 SwiftUI 更新视图的过程中改状态
            DispatchQueue.main.async { if binding.wrappedValue != z { binding.wrappedValue = z } }
        }
        v.show(image: image, pixelSize: pixelSize, id: itemID)
        if v.lastZoomToggle != zoomToggle {
            v.lastZoomToggle = zoomToggle
            v.toggleZoom()
        }
    }

    static func dismantleNSView(_ v: ZoomImageScrollView, coordinator: ()) {
        v.teardown()
    }
}

/// 文档视图按大图的像素换算成点定大小，所以缩放比例 1 = 图上一个像素对屏幕上一个像素
final class ZoomImageScrollView: NSScrollView {
    var onBackgroundClick: (() -> Void)?
    var onKey: ((PreviewKey) -> Bool)?
    var onZoomChange: ((Bool) -> Void)?
    var lastZoomToggle = 0
    private let imageView = PreviewImageView()
    private var shownID: String?
    private var pixelSize = CGSize.zero
    /// 现在是不是“适合窗口”（窗口变大变小时跟着重新适合）
    private var fitted = true
    private var keyMonitor: Any?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let clip = CenteringClipView()
        clip.drawsBackground = false
        contentView = clip
        documentView = imageView
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        scrollerKnobStyle = .light
        allowsMagnification = true
        clip.onBackgroundClick = { [weak self] in self?.onBackgroundClick?() }
        imageView.onDoubleClick = { [weak self] p in self?.toggleZoom(at: p) }
        NotificationCenter.default.addObserver(self, selector: #selector(liveMagnifyEnded),
                                               name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    /// 换图：换了一张回到“适合窗口”；同一张的大图到了直接换上（尺寸和估的不一样时重新适合）
    func show(image: NSImage?, pixelSize px: CGSize, id: String) {
        imageView.image = image
        guard id != shownID || px != pixelSize else { return }
        shownID = id
        pixelSize = px
        imageView.frame = CGRect(origin: .zero, size: docSize)
        fit()
    }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private var docSize: CGSize {
        CGSize(width: max(1, pixelSize.width / backingScale), height: max(1, pixelSize.height / backingScale))
    }

    private var fitMagnification: CGFloat {
        WallpaperZoom.fitScale(content: imageView.frame.size, container: contentView.frame.size)
    }

    private func updateLimits() {
        let f = fitMagnification
        minMagnification = f
        maxMagnification = max(4 * f, 2)
    }

    private func fit() {
        updateLimits()
        magnification = fitMagnification
        setFitted(true)
    }

    override func layout() {
        super.layout()
        guard shownID != nil else { return }
        updateLimits()
        let f = fitMagnification
        if fitted || magnification < f {
            if abs(magnification - f) > 0.0005 { magnification = f }
            setFitted(true)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else {
            teardown()
            return
        }
        // 换到了缩放比例不同的屏幕：按新的比例重新算文档大小
        if shownID != nil, imageView.frame.size != docSize {
            imageView.frame = CGRect(origin: .zero, size: docSize)
            fit()
        }
        // 搜索框之类别再接着收键盘
        window.makeFirstResponder(self)
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let key = PreviewKey(keyCode: event.keyCode, modifiers: event.modifierFlags) else { return event }
            let target = event.window
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let target, target === self.window else { return false }
                return self.onKey?(key) ?? false
            }
            return handled ? nil : event
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard shownID != nil, imageView.frame.size != docSize else { return }
        imageView.frame = CGRect(origin: .zero, size: docSize)
        fit()
    }

    func teardown() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    /// 双击或点放大镜：适合窗口时放大到原图像素（point 是双击的位置，放大后它留在中间），放大了就回到适合窗口
    func toggleZoom(at point: NSPoint? = nil) {
        let f = fitMagnification
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if magnification <= f * 1.01 {
            let target = WallpaperZoom.zoomInScale(fit: f, maxScale: maxMagnification)
            let center = point ?? NSPoint(x: imageView.frame.midX, y: imageView.frame.midY)
            if animate {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    animator().setMagnification(target, centeredAt: center)
                }
            } else {
                setMagnification(target, centeredAt: center)
            }
            setFitted(false)
        } else {
            if animate {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    animator().magnification = f
                }
            } else {
                magnification = f
            }
            setFitted(true)
        }
    }

    @objc private func liveMagnifyEnded() {
        setFitted(magnification <= fitMagnification * 1.01)
    }

    private func setFitted(_ value: Bool) {
        let changed = fitted != value
        fitted = value
        window?.invalidateCursorRects(for: imageView)
        if changed { onZoomChange?(!value) }
    }
}

/// 图比可见区域小的方向上居中；点到图外面的空白处关闭预览
private final class CenteringClipView: NSClipView {
    var onBackgroundClick: (() -> Void)?

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        if rect.width > doc.frame.width { rect.origin.x = (doc.frame.width - rect.width) / 2 }
        if rect.height > doc.frame.height { rect.origin.y = (doc.frame.height - rect.height) / 2 }
        return rect
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let doc = documentView, doc.frame.contains(p) {
            super.mouseDown(with: event)
        } else {
            onBackgroundClick?()
        }
    }
}

/// 画大图：屏幕上直接把图交给图层（缩放、平移都由显卡做）；截图（cacheDisplay）时走 draw
private final class PreviewImageView: NSView {
    var image: NSImage? {
        didSet {
            guard oldValue !== image else { return }
            needsDisplay = true
        }
    }
    var onDoubleClick: ((NSPoint) -> Void)?
    private var dragStart: NSPoint?
    private var originStart: NSPoint?
    private var dragging = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        layer.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        layer.contentsGravity = .resize
        // 缩小显示 4K 图时用多级纹理，不出锯齿
        layer.minificationFilter = .trilinear
        layer.magnificationFilter = .linear
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else { return }
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1)
    }

    /// 放大后图比可见区域大：可以拖动
    private var canPan: Bool {
        guard let clip = enclosingScrollView?.contentView else { return false }
        return bounds.width > clip.bounds.width + 0.5 || bounds.height > clip.bounds.height + 0.5
    }

    override func resetCursorRects() {
        if canPan { addCursorRect(visibleRect, cursor: .openHand) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?(convert(event.locationInWindow, from: nil))
            return
        }
        dragStart = event.locationInWindow
        originStart = enclosingScrollView?.contentView.bounds.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let origin = originStart, let sv = enclosingScrollView, canPan else { return }
        if !dragging {
            dragging = true
            NSCursor.closedHand.push()
        }
        let scale = sv.magnification
        let clip = sv.contentView
        let proposed = NSRect(origin: NSPoint(x: origin.x - (event.locationInWindow.x - start.x) / scale,
                                              y: origin.y - (event.locationInWindow.y - start.y) / scale),
                              size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        sv.reflectScrolledClipView(clip)
    }

    override func mouseUp(with event: NSEvent) {
        if dragging {
            NSCursor.pop()
            dragging = false
        }
        dragStart = nil
        originStart = nil
    }
}

// MARK: - 全屏看

/// 在主窗口所在的屏幕上铺满显示（和设成桌面时一样等比铺满、多出来的裁掉；开着“隐藏刘海”时顶部画黑边），
/// 按任意键、点一下或切到别的应用就退出
final class WallpaperFullScreen: NSWindow {
    private static var shown: WallpaperFullScreen?
    private weak var returnTo: NSWindow?

    static func show(_ image: NSImage, from window: NSWindow?, hideNotch: Bool) {
        shown?.dismiss(restoreFocus: false)
        guard let screen = window?.screen ?? NSScreen.main,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let w = WallpaperFullScreen(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.returnTo = window
        w.isReleasedWhenClosed = false
        w.level = .screenSaver
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        w.backgroundColor = .black
        w.isOpaque = true
        w.hasShadow = false
        w.contentView = FullScreenImageView(image: cg, topBar: hideNotch ? screen.safeAreaInsets.top : 0)
        w.setFrame(screen.frame, display: false)
        shown = w
        NSApp.activate()
        w.alphaValue = 0
        w.makeKeyAndOrderFront(nil)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            w.alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                w.animator().alphaValue = 1
            }
        }
    }

    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) { dismiss() }
    override func mouseDown(with event: NSEvent) { dismiss() }
    override func rightMouseDown(with event: NSEvent) { dismiss() }

    /// 切到了别的应用（或者别的窗口）：只关掉自己，不把主窗口拉回前面
    override func resignKey() {
        super.resignKey()
        dismiss(restoreFocus: false)
    }

    private func dismiss(restoreFocus: Bool = true) {
        guard Self.shown === self else { return }
        Self.shown = nil
        // close 而不只是 orderOut：窗口和 4K 大图一起释放
        close()
        if restoreFocus, NSApp.isActive { returnTo?.makeKeyAndOrderFront(nil) }
    }
}

/// 全屏看的内容：图层等比铺满；底部提示怎么退出，两秒后淡掉
private final class FullScreenImageView: NSView {
    private let imageLayer = CALayer()
    private let barLayer = CALayer()
    private let topBar: CGFloat
    private let hint = NSTextField(labelWithString: L("按任意键或点一下退出"))
    private let hintBox = NSView()

    init(image: CGImage, topBar: CGFloat) {
        self.topBar = topBar
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        imageLayer.contents = image
        imageLayer.contentsGravity = .resizeAspectFill
        imageLayer.masksToBounds = true
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)
        barLayer.backgroundColor = NSColor.black.cgColor
        barLayer.isHidden = topBar <= 0
        layer?.addSublayer(barLayer)

        hint.font = .systemFont(ofSize: 13, weight: .medium)
        hint.textColor = .white
        hintBox.wantsLayer = true
        hintBox.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        hintBox.layer?.cornerRadius = 15
        hintBox.addSubview(hint)
        addSubview(hintBox)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard let self else { return }
            await NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.6
                self.hintBox.animator().alphaValue = 0
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 窗口铺满屏幕后跟着重新摆图层
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        barLayer.frame = CGRect(x: 0, y: bounds.height - topBar, width: bounds.width, height: topBar)
        CATransaction.commit()
        let size = hint.intrinsicContentSize
        let box = CGSize(width: size.width + 32, height: 30)
        hintBox.frame = CGRect(x: (bounds.width - box.width) / 2, y: 48, width: box.width, height: box.height)
        hint.frame = CGRect(x: 16, y: (box.height - size.height) / 2, width: size.width, height: size.height)
    }
}
