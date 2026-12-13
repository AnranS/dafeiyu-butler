import AppKit
import CoreGraphics
import QuartzCore

// 鼠标增强的事件引擎：在独立线程上用 CGEventTap 接管鼠标滚轮和中键 / 侧键，
// 平滑滚动由显示器刷新驱动（CADisplayLink），和画面同步。需要“辅助功能”权限。
//
// 只处理普通鼠标的滚轮（非连续滚动事件）和第 3 个及以后的按键；触控板、妙控鼠标、左右键一律放行。

// MARK: - 计时（测试时换成手动时钟）

public protocol MouseScheduledTask: AnyObject { func cancel() }

public protocol MouseScheduler: AnyObject {
    func now() -> Double
    func schedule(after seconds: Double, _ block: @escaping () -> Void) -> MouseScheduledTask
}

/// 在事件线程的 RunLoop 上计时
final class RunLoopScheduler: MouseScheduler {
    weak var runLoop: CFRunLoop?

    private final class Task: MouseScheduledTask {
        var timer: CFRunLoopTimer?
        func cancel() {
            if let timer { CFRunLoopTimerInvalidate(timer) }
            timer = nil
        }
    }

    func now() -> Double { CACurrentMediaTime() }

    func schedule(after seconds: Double, _ block: @escaping () -> Void) -> MouseScheduledTask {
        let task = Task()
        let timer = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + seconds, 0, 0, 0) { _ in
            task.timer = nil
            block()
        }
        task.timer = timer
        CFRunLoopAddTimer(runLoop ?? CFRunLoopGetCurrent(), timer, .commonModes)
        return task
    }
}

// MARK: - 引擎

public final class MouseEngine: @unchecked Sendable {
    /// 按住多久算“长按”
    public static let holdDelay = 0.32
    /// 双击的第二下要在这个时间内按下（只在设置了双击动作的按键上等待）
    public static let doubleClickWindow = 0.28
    /// 移动超过这个距离算“拖动”
    public static let dragThreshold = 7.0
    /// 拖动切换桌面：第一次触发的距离、继续切换的距离
    static let spacesFirstDistance = 36.0
    static let spacesRepeatDistance = 240.0
    /// 拖动滚动的速度倍数（页面跟着指针走）
    static let dragScrollFactor = 1.25

    private let sink: MouseEventSink
    private let performer: MouseActionPerforming
    let scheduler: MouseScheduler

    /// 只在事件线程读写
    private(set) var settings = MouseSettings()
    private var tracker = TickTracker()
    let scroller = SmoothScroller(phases: true)
    let zoomer = SmoothScroller(phases: true, momentumPhase: false)
    /// 合成的滚动事件带的修饰键（去掉了被“按住修饰键滚动”用掉的键）
    private var scrollFlags = CGEventFlags()
    /// 像素取整后剩下的零头
    private var remainderX = 0.0
    private var remainderY = 0.0
    private var presses: [Int: Press] = [:]
    private var pendingClicks: [Int: PendingClick] = [:]
    private var lastDiscreteAction = -10.0
    private var pointerLocked = false

    /// 主线程写、事件线程读
    private let lock = NSLock()
    private var _frontmostBundleID: String?
    private var _buttonsPaused = false

    // 线程与系统对象
    private var thread: Thread?
    private var cfRunLoop: CFRunLoop?
    private var runLoop: RunLoop?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var displayLink: CADisplayLink?
    private var fallbackTimer: Timer?
    private var animating = false
    private let linkTarget = LinkTarget()

    public init(sink: MouseEventSink, performer: MouseActionPerforming) {
        self.sink = sink
        self.performer = performer
        self.scheduler = RunLoopScheduler()
        linkTarget.engine = self
    }

    /// 测试用：手动时钟
    init(sink: MouseEventSink, performer: MouseActionPerforming, scheduler: MouseScheduler) {
        self.sink = sink
        self.performer = performer
        self.scheduler = scheduler
        linkTarget.engine = self
    }

    public var isRunning: Bool { thread != nil }

    /// 当前最前面的应用（主线程在切换应用时更新）
    public var frontmostBundleID: String? {
        get { lock.withLock { _frontmostBundleID } }
        set { lock.withLock { _frontmostBundleID = newValue } }
    }

    /// 设置页里识别按键时暂停接管按键
    public var buttonsPaused: Bool {
        get { lock.withLock { _buttonsPaused } }
        set { lock.withLock { _buttonsPaused = newValue } }
    }

    // MARK: 启动与停止（主线程调用）

    /// 启动事件拦截。没有“辅助功能”权限时创建失败，返回 false
    @discardableResult
    public func start() -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard thread == nil else { return true }
        let box = StartResult()
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            guard let self else { ready.signal(); return }
            self.threadMain(box: box, ready: ready)
        }
        t.name = "Dafeiyu Mouse"
        t.qualityOfService = .userInteractive
        t.start()
        ready.wait()
        guard box.ok else { return false }
        thread = t
        installDisplayLink()
        return true
    }

    public func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard thread != nil, let rl = cfRunLoop else { return }
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue) { [self] in
            releaseEverything()
            displayLink?.invalidate()
            displayLink = nil
            fallbackTimer?.invalidate()
            fallbackTimer = nil
            CFRunLoopStop(rl)
            done.signal()
        }
        CFRunLoopWakeUp(rl)
        _ = done.wait(timeout: .now() + 1)
        // 这几个引用只在主线程清空（事件线程退出后不再碰它们）
        thread = nil
        cfRunLoop = nil
        runLoop = nil
    }

    /// 更新设置（主线程调用；在事件线程上生效，和事件处理串行）
    public func apply(_ new: MouseSettings) {
        perform { [self] in
            let old = settings
            settings = new
            if old.scroll != new.scroll || !new.enabled {
                // 换了滚动方式：先把正在进行的手势收尾
                post(scroller.stop(now: scheduler.now()))
                post(zoomer.stop(now: scheduler.now()), zoom: true)
                scroller.phases = new.scroll.trackpadSimulation
                tracker.reset()
            }
            if !new.enabled { releaseEverything() }
        }
    }

    /// 显示器变化后（插拔显示器）重建刷新驱动
    public func screensChanged() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard thread != nil else { return }
        installDisplayLink()
    }

    /// 在事件线程执行（没启动时直接执行）。只在主线程调用
    private func perform(_ block: @escaping () -> Void) {
        if thread != nil, let rl = cfRunLoop {
            CFRunLoopPerformBlock(rl, CFRunLoopMode.commonModes.rawValue, block)
            CFRunLoopWakeUp(rl)
        } else {
            block()
        }
    }

    private final class StartResult: @unchecked Sendable { var ok = false }

    private func threadMain(box: StartResult, ready: DispatchSemaphore) {
        let rl = CFRunLoopGetCurrent()!
        cfRunLoop = rl
        runLoop = RunLoop.current
        (scheduler as? RunLoopScheduler)?.runLoop = rl
        // 左右键只是“看一眼”（点击时停下惯性），原样放行
        let types: [CGEventType] = [.scrollWheel, .otherMouseDown, .otherMouseUp, .otherMouseDragged, .leftMouseDown, .rightMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: mouseTapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            cfRunLoop = nil
            runLoop = nil
            ready.signal()
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(rl, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        tapSource = source
        box.ok = true
        ready.signal()

        CFRunLoopRun()

        CGEvent.tapEnable(tap: tap, enable: false)
        if let source { CFRunLoopRemoveSource(rl, source, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        tapSource = nil
    }

    /// 被系统停用（回调太慢或用户输入）时重新启用
    fileprivate func handleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard let out = process(type: type, event: event) else { return nil }
        return Unmanaged.passUnretained(out)
    }

    // MARK: - 刷新驱动

    private final class LinkTarget: NSObject {
        weak var engine: MouseEngine?
        @objc func tick(_ link: CADisplayLink) { engine?.animationTick() }
        @objc func timerTick(_ timer: Timer) { engine?.animationTick() }
    }

    /// 在主线程创建（NSScreen 只能在主线程用），挂到事件线程的 RunLoop 上
    private func installDisplayLink() {
        let screen = NSScreen.screens.max { $0.maximumFramesPerSecond < $1.maximumFramesPerSecond }
        let link = screen?.displayLink(target: linkTarget, selector: #selector(LinkTarget.tick(_:)))
        link?.isPaused = true
        perform { [self] in
            displayLink?.invalidate()
            fallbackTimer?.invalidate()
            fallbackTimer = nil
            displayLink = link
            if let link, let runLoop {
                link.add(to: runLoop, forMode: .common)
                link.isPaused = !animating
            }
        }
    }

    private func startAnimating() {
        guard !animating else { return }
        animating = true
        if let displayLink {
            displayLink.isPaused = false
        } else if thread != nil, let runLoop {
            // 没有显示器（例如只用远程桌面）时用定时器
            let t = Timer(timeInterval: 1.0 / 120, target: linkTarget, selector: #selector(LinkTarget.timerTick(_:)),
                          userInfo: nil, repeats: true)
            runLoop.add(t, forMode: .common)
            fallbackTimer = t
        }
    }

    private func stopAnimating() {
        guard animating else { return }
        animating = false
        displayLink?.isPaused = true
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    /// 每一帧：送出平滑滚动 / 缩放的这一小段
    func animationTick() {
        let now = scheduler.now()
        post(scroller.step(now: now))
        post(zoomer.step(now: now), zoom: true)
        if (!scroller.isActive || scroller.isDirect) && !zoomer.isActive { stopAnimating() }
    }

    var isAnimating: Bool { animating }

    // MARK: - 事件分发

    /// 处理一个事件。返回 nil 表示吞掉（不再传给应用）
    func process(type: CGEventType, event: CGEvent) -> CGEvent? {
        if MouseEventMarker.isOurs(event) { return event }
        guard settings.enabled else { return event }
        switch type {
        case .scrollWheel: return handleScroll(event)
        case .otherMouseDown: return buttonDown(event)
        case .otherMouseUp: return buttonUp(event)
        case .otherMouseDragged: return buttonDragged(event)
        case .leftMouseDown, .rightMouseDown:
            // 和触控板一样：手指一碰（这里是点一下）惯性就停
            if scroller.isActive && !scroller.isDirect {
                post(scroller.stop(now: scheduler.now()))
                if !zoomer.isActive { stopAnimating() }
            }
            return event
        default: return event
        }
    }

    // MARK: - 滚轮

    private enum ScrollEffect { case none, zoom, horizontal, discrete(MouseAction.Kind) }

    private func handleScroll(_ e: CGEvent) -> CGEvent? {
        // 触控板、妙控鼠标和带高精度滚轮驱动的鼠标发的是连续事件，不处理
        if e.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 { return e }
        if e.getIntegerValueField(.scrollWheelEventScrollPhase) != 0 || e.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 {
            return e
        }
        var dirY = Self.direction(e.getIntegerValueField(.scrollWheelEventDeltaAxis1), e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
        var dirX = Self.direction(e.getIntegerValueField(.scrollWheelEventDeltaAxis2), e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2))
        guard dirY != 0 || dirX != 0 else { return e }
        let sourceVertical = dirY != 0
        let s = settings.scroll
        let now = scheduler.now()

        if let front = frontmostBundleID, settings.smoothExcludedApps.contains(front) {
            if s.reverse { Self.reverseInPlace(e) }
            return e
        }

        // 1. 按住某个鼠标按键滚动
        var effect = ScrollEffect.none
        var mode = ScrollInputMode.normal
        var consumed = CGEventFlags()
        let flags = e.flags
        if let (button, action) = heldScrollRemap(flags: flags) {
            presses[button]?.holdTask?.cancel()
            presses[button]?.state = .scrolled
            switch action {
            case .scrollZoom: effect = .zoom
            case .scrollHorizontal: effect = .horizontal
            case .scrollPrecise: mode = .precise
            case .scrollFast: mode = .fast
            default: effect = .discrete(action)
            }
        } else {
            // 2. 按住修饰键滚动
            func held(_ key: ModifierKey?) -> ModifierKey? { key.flatMap { flags.contains($0.flag) ? $0 : nil } }
            if let k = held(s.zoomKey) {
                effect = .zoom
                consumed.insert(k.flag)
            } else {
                if let k = held(s.horizontalKey) {
                    effect = .horizontal
                    consumed.insert(k.flag)
                }
                if let k = held(s.preciseKey) {
                    mode = .precise
                    consumed.insert(k.flag)
                } else if let k = held(s.fastKey) {
                    mode = .fast
                    consumed.insert(k.flag)
                }
            }
        }

        // 缩放和离散动作按“物理方向”算：滚轮往前推 = 放大 / 往上
        var physical = dirY != 0 ? dirY : dirX
        if NSEvent(cgEvent: e)?.isDirectionInvertedFromDevice == true { physical = -physical }

        switch effect {
        case .zoom:
            post(scroller.stop(now: now))
            let (speed, _) = tracker.tick(direction: physical, vertical: true, now: now)
            let amount = 0.08 * (1 + 1.5 * min(1, speed))
            zoomer.add(dx: 0, dy: Double(physical) * amount, now: now, motion: ScrollTuning.zoomMotion)
            startAnimating()
            return nil
        case .discrete(let kind):
            discreteScroll(kind, up: physical > 0, now: now)
            return nil
        case .horizontal:
            if dirY != 0 {
                dirX = dirY
                dirY = 0
            }
        case .none:
            break
        }

        if zoomer.isActive { post(zoomer.stop(now: now), zoom: true) }
        if s.reverse {
            dirX = -dirX
            dirY = -dirY
        }
        let vertical = dirY != 0
        let (x, boost) = tracker.tick(direction: vertical ? dirY : dirX, vertical: vertical, now: now)

        let px: Double
        if s.speed == .system && mode == .normal {
            // 跟随系统速度：用系统算好的像素距离（已含系统的滚动加速）
            if s.smoothness == .off {
                // 不平滑也不变速：原事件上改方向即可
                if s.reverse { Self.reverseInPlace(e) }
                if case .horizontal = effect { Self.swapAxesInPlace(e) }
                e.flags = flags.subtracting(consumed)
                return e
            }
            let field: CGEventField = sourceVertical ? .scrollWheelEventPointDeltaAxis1 : .scrollWheelEventPointDeltaAxis2
            px = max(abs(Double(e.getIntegerValueField(field))), 1)
        } else {
            px = ScrollTuning.pixelsPerTick(s, mode: mode, x: x, screenHeight: Self.screenHeight(at: e.location))
                * (mode == .normal ? boost : 1)
        }

        scrollFlags = flags.subtracting(consumed)
        let dx = Double(dirX) * px, dy = Double(dirY) * px
        if let motion = ScrollTuning.motion(s, mode: mode, x: x) {
            scroller.phases = s.trackpadSimulation
            scroller.add(dx: dx, dy: dy, now: now, motion: motion)
            startAnimating()
        } else {
            // 不做动画：这一格立即滚完
            post(scroller.stop(now: now))
            post([ScrollFrame(dx: dx, dy: dy)])
        }
        return nil
    }

    /// 离散动作（按住按键滚动切换桌面 / 调音量…）
    private func discreteScroll(_ kind: MouseAction.Kind, up: Bool, now: Double) {
        let action: MouseAction.Kind
        var throttle = 0.28
        switch kind {
        case .scrollSpaces: action = up ? .spaceLeft : .spaceRight
        case .scrollVolume:
            action = up ? .volumeUp : .volumeDown
            throttle = 0
        case .scrollLaunchpadDesktop:
            action = up ? .launchpad : .showDesktop
            throttle = 0.6
        default: return
        }
        guard now - lastDiscreteAction >= throttle else { return }
        lastDiscreteAction = now
        performer.perform(MouseAction(action))
    }

    /// 正在按住、并且设置了“按住滚动”的按键
    private func heldScrollRemap(flags: CGEventFlags) -> (Int, MouseAction.Kind)? {
        for (button, p) in presses.sorted(by: { $0.value.time < $1.value.time }) where p.state == .pending || p.state == .scrolled {
            if let r = settings.remap(button: button, trigger: .scroll, modifiers: flags) { return (button, r.action.kind) }
        }
        return nil
    }

    static func direction(_ line: Int64, _ fixed: Double) -> Int {
        if line != 0 { return line > 0 ? 1 : -1 }
        if fixed != 0 { return fixed > 0 ? 1 : -1 }
        return 0
    }

    static func reverseInPlace(_ e: CGEvent) {
        let ints: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                                    .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2]
        // 先读后写：改了行数会影响系统重算的像素值
        let values = ints.map { e.getIntegerValueField($0) }
        let f1 = e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let f2 = e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        for (field, v) in zip(ints, values) { e.setIntegerValueField(field, value: -v) }
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -f1)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: -f2)
    }

    static func swapAxesInPlace(_ e: CGEvent) {
        let l1 = e.getIntegerValueField(.scrollWheelEventDeltaAxis1), l2 = e.getIntegerValueField(.scrollWheelEventDeltaAxis2)
        let p1 = e.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), p2 = e.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)
        let f1 = e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1), f2 = e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        e.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: l2)
        e.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: l1)
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: p2)
        e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: p1)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: f2)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: f1)
    }

    /// 指针所在屏幕的高度（快速滚动一格接近一屏）
    static func screenHeight(at point: CGPoint) -> Double {
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        if CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 {
            return Double(CGDisplayBounds(id).height)
        }
        return Double(CGDisplayBounds(CGMainDisplayID()).height)
    }

    // MARK: - 输出

    private func post(_ frames: [ScrollFrame], zoom: Bool = false) {
        for f in frames {
            if zoom {
                if let e = SyntheticEvents.magnify(f.dy, phase: f.phase) { sink.post(e, tap: .cgSessionEventTap) }
                continue
            }
            remainderX += f.dx
            remainderY += f.dy
            let ix = remainderX.rounded(), iy = remainderY.rounded()
            remainderX -= ix
            remainderY -= iy
            let hasPhase = f.phase != .none || f.momentum != .none
            if ix == 0 && iy == 0 && !hasPhase { continue }
            if let e = SyntheticEvents.scroll(dx: Int32(clamping: Int(ix)), dy: Int32(clamping: Int(iy)), phase: f.phase,
                                              momentum: f.momentum, flags: scrollFlags) {
                sink.post(e, tap: .cgSessionEventTap)
            }
            if f.phase == .ended || f.momentum == .ended {
                remainderX = 0
                remainderY = 0
            }
        }
    }

    // MARK: - 按键

    private enum PressState { case pending, held, dragging, passthrough, scrolled }

    private struct Press {
        var button: Int
        var down: CGEvent
        var time: Double
        var mods: CGEventFlags
        var state = PressState.pending
        var holdTask: MouseScheduledTask?
        /// 双击的第二下：前一下的单击先压着
        var firstClick: PendingClick?
        var moveX = 0.0
        var moveY = 0.0
        var drag: MouseAction.Kind?
        // 拖动切换桌面
        var spacesAxis: Int = 0          // 0 未定，1 横向，2 纵向
        var spacesX = 0.0
        var spacesY = 0.0
        var spacesFired = false
        // 拖动滚动：最近的移动（算松手速度）
        var samples: [(t: Double, dx: Double, dy: Double)] = []
    }

    private struct PendingClick {
        var button: Int
        var mods: CGEventFlags
        var down: CGEvent
        var up: CGEvent
        var task: MouseScheduledTask?
    }

    private static func buttonNumber(_ e: CGEvent) -> Int { Int(e.getIntegerValueField(.mouseEventButtonNumber)) + 1 }

    private func hasRemaps(button: Int, mods: CGEventFlags) -> Bool {
        settings.remaps.contains { r in
            r.button == button && (r.trigger == .scroll || r.modifierFlags == mods)
        }
    }

    private func buttonDown(_ e: CGEvent) -> CGEvent? {
        let button = Self.buttonNumber(e)
        guard button >= 3, !buttonsPaused else { return e }
        let mods = e.flags.intersection(ModifierKey.mask)
        // 同一个键还压着上一次按下（例如丢了松开事件）：先放掉
        if let stale = presses.removeValue(forKey: button) {
            stale.holdTask?.cancel()
            if stale.state == .passthrough, let up = Self.upEvent(for: stale.down) { sink.post(up, tap: .cgSessionEventTap) }
            if stale.state == .dragging { endDrag(stale) }
        }
        guard hasRemaps(button: button, mods: mods) else {
            if let pending = pendingClicks.removeValue(forKey: button) { resolve(pending) }
            return e
        }
        let now = scheduler.now()
        var press = Press(button: button, down: e.copy() ?? e, time: now, mods: mods)
        if var pending = pendingClicks.removeValue(forKey: button) {
            pending.task?.cancel()
            pending.task = nil
            if pending.mods == mods, settings.remap(button: button, trigger: .doubleClick, modifiers: mods) != nil {
                press.firstClick = pending
            } else {
                resolve(pending)
            }
        }
        if settings.remap(button: button, trigger: .hold, modifiers: mods) != nil {
            press.holdTask = scheduler.schedule(after: Self.holdDelay) { [weak self] in self?.holdFired(button) }
        }
        presses[button] = press
        return nil
    }

    private func holdFired(_ button: Int) {
        guard var p = presses[button], p.state == .pending,
              let r = settings.remap(button: button, trigger: .hold, modifiers: p.mods) else { return }
        if let first = p.firstClick {
            // 第二下变成了长按：前一下按单击处理
            resolve(first)
            p.firstClick = nil
        }
        p.state = .held
        p.holdTask = nil
        presses[button] = p
        performer.perform(r.action)
    }

    private func buttonDragged(_ e: CGEvent) -> CGEvent? {
        let button = Self.buttonNumber(e)
        guard var p = presses[button] else { return e }
        let dx = e.getDoubleValueField(.mouseEventDeltaX)
        let dy = e.getDoubleValueField(.mouseEventDeltaY)
        let now = scheduler.now()
        switch p.state {
        case .passthrough:
            // 按原顺序补发（按下事件是我们补发的，后面的也走同一条路，保证先后顺序）
            if let c = MouseEventMarker.markedCopy(e) { sink.post(c, tap: .cgSessionEventTap) }
            return nil
        case .dragging:
            dragMoved(&p, dx: dx, dy: dy, now: now)
            presses[button] = p
            return nil
        case .held, .scrolled:
            return nil
        case .pending:
            p.moveX += dx
            p.moveY += dy
            guard hypot(p.moveX, p.moveY) >= Self.dragThreshold else {
                presses[button] = p
                return nil
            }
            p.holdTask?.cancel()
            p.holdTask = nil
            if let first = p.firstClick {
                resolve(first)
                p.firstClick = nil
            }
            if let r = settings.remap(button: button, trigger: .drag, modifiers: p.mods) {
                p.state = .dragging
                p.drag = r.action.kind
                startDrag(&p, flags: e.flags, now: now)
                dragMoved(&p, dx: p.moveX, dy: p.moveY, now: now)
            } else {
                // 没有设置拖动：按原生的按住拖动处理（例如在设计软件里用中键平移画布）
                p.state = .passthrough
                if let d = MouseEventMarker.markedCopy(p.down) { sink.post(d, tap: .cgSessionEventTap) }
                if let c = MouseEventMarker.markedCopy(e) { sink.post(c, tap: .cgSessionEventTap) }
            }
            presses[button] = p
            return nil
        }
    }

    private func buttonUp(_ e: CGEvent) -> CGEvent? {
        let button = Self.buttonNumber(e)
        guard let p = presses.removeValue(forKey: button) else { return e }
        p.holdTask?.cancel()
        switch p.state {
        case .passthrough:
            if let c = MouseEventMarker.markedCopy(e) { sink.post(c, tap: .cgSessionEventTap) }
            return nil
        case .dragging:
            endDrag(p)
            // 拖动切换桌面时只挪了一点、什么也没触发：当作单击
            guard p.drag == .dragSpaces && !p.spacesFired else { return nil }
        case .held, .scrolled:
            return nil
        case .pending:
            break
        }
        if p.firstClick != nil, let r = settings.remap(button: button, trigger: .doubleClick, modifiers: p.mods) {
            performer.perform(r.action)
            return nil
        }
        var click = PendingClick(button: button, mods: p.mods, down: p.down, up: e.copy() ?? e)
        if settings.remap(button: button, trigger: .doubleClick, modifiers: p.mods) != nil {
            // 等一等，看是不是双击
            click.task = scheduler.schedule(after: Self.doubleClickWindow) { [weak self] in
                guard let self, let pending = self.pendingClicks.removeValue(forKey: button) else { return }
                self.resolve(pending)
            }
            pendingClicks[button] = click
        } else {
            resolve(click)
        }
        return nil
    }

    /// 单击：有单击动作就执行，没有就把原来的按下 / 松开补发给应用
    private func resolve(_ click: PendingClick) {
        click.task?.cancel()
        if let r = settings.remap(button: click.button, trigger: .click, modifiers: click.mods) {
            performer.perform(r.action)
        } else {
            for ev in [click.down, click.up] {
                if let c = MouseEventMarker.markedCopy(ev) { sink.post(c, tap: .cgSessionEventTap) }
            }
        }
    }

    private static func upEvent(for down: CGEvent) -> CGEvent? {
        guard let up = MouseEventMarker.markedCopy(down) else { return nil }
        up.type = .otherMouseUp
        return up
    }

    // MARK: 拖动手势

    private func startDrag(_ p: inout Press, flags: CGEventFlags, now: Double) {
        if settings.lockPointerDuringDrag && !pointerLocked {
            CGAssociateMouseAndMouseCursorPosition(0)
            pointerLocked = true
        }
        switch p.drag {
        case .dragScroll:
            post(zoomer.stop(now: now), zoom: true)
            scroller.phases = settings.scroll.trackpadSimulation
            scrollFlags = flags.intersection(ModifierKey.mask)
            post(scroller.beginDirect(now: now))
            stopAnimating()
        default:
            break
        }
    }

    private func dragMoved(_ p: inout Press, dx: Double, dy: Double, now: Double) {
        switch p.drag {
        case .dragScroll:
            // 页面跟着指针走：往下拖内容往下移
            let sx = dx * Self.dragScrollFactor, sy = dy * Self.dragScrollFactor
            post(scroller.directDelta(dx: sx, dy: sy))
            p.samples.append((now, sx, sy))
            p.samples.removeAll { now - $0.t > 0.08 }
        case .dragSpaces:
            p.spacesX += dx
            p.spacesY += dy
            let ax = abs(p.spacesX), ay = abs(p.spacesY)
            switch p.spacesAxis {
            case 0:
                if ax >= Self.spacesFirstDistance && ax > ay * 1.2 {
                    // 和触控板三指轻扫一样：往左拖显示右边的桌面
                    performer.perform(MouseAction(p.spacesX < 0 ? .spaceRight : .spaceLeft))
                    p.spacesAxis = 1
                    p.spacesFired = true
                    p.spacesX = 0
                } else if ay >= Self.spacesFirstDistance && ay > ax * 1.2 {
                    performer.perform(MouseAction(p.spacesY < 0 ? .missionControl : .appWindows))
                    p.spacesAxis = 2
                    p.spacesFired = true
                }
            case 1:
                if ax >= Self.spacesRepeatDistance {
                    performer.perform(MouseAction(p.spacesX < 0 ? .spaceRight : .spaceLeft))
                    p.spacesX = 0
                }
            default:
                break
            }
        default:
            break
        }
    }

    private func endDrag(_ p: Press) {
        if pointerLocked {
            CGAssociateMouseAndMouseCursorPosition(1)
            pointerLocked = false
        }
        guard p.drag == .dragScroll else { return }
        let now = scheduler.now()
        var vx = 0.0, vy = 0.0
        let recent = p.samples.filter { now - $0.t <= 0.08 }
        if let first = recent.first, recent.count >= 2 {
            let span = max(0.016, now - first.t)
            vx = recent.reduce(0) { $0 + $1.dx } / span
            vy = recent.reduce(0) { $0 + $1.dy } / span
        }
        let momentum = settings.scroll.smoothness != .off || settings.scroll.trackpadSimulation
        post(scroller.endDirect(vx: vx, vy: vy, now: now, friction: momentum ? ScrollTuning.dragMomentum : nil))
        if scroller.isActive { startAnimating() }
    }

    /// 关闭或停用时：结束所有手势，补发还按着的按键的松开，避免应用里按键“卡住”
    private func releaseEverything() {
        let now = scheduler.now()
        post(scroller.stop(now: now))
        post(zoomer.stop(now: now), zoom: true)
        stopAnimating()
        for (_, p) in presses {
            p.holdTask?.cancel()
            if p.state == .passthrough, let up = Self.upEvent(for: p.down) { sink.post(up, tap: .cgSessionEventTap) }
        }
        presses.removeAll()
        for (_, c) in pendingClicks { c.task?.cancel() }
        pendingClicks.removeAll()
        if pointerLocked {
            CGAssociateMouseAndMouseCursorPosition(1)
            pointerLocked = false
        }
        tracker.reset()
    }

    // MARK: - 测试

    /// 测试用：直接替换设置（不经过事件线程）
    func setSettingsForTesting(_ s: MouseSettings) {
        settings = s
        scroller.phases = s.scroll.trackpadSimulation
    }

    /// 测试用：在事件线程上执行（和事件回调串行，不会交错）
    func runOnEngineThreadForTesting(_ block: @escaping () -> Void) { perform(block) }
}

private func mouseTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let engine = Unmanaged<MouseEngine>.fromOpaque(refcon).takeUnretainedValue()
    return engine.handleTap(type: type, event: event)
}
