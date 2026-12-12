import AppKit
import XCTest
@testable import PomeloCore

// MARK: - 测试替身

final class RecordingSink: MouseEventSink {
    var events: [(event: CGEvent, tap: CGEventTapLocation)] = []
    /// 每个事件送出的时刻（合成事件本身的时间戳要等真正发送时才有）
    var times: [Double] = []
    func post(_ event: CGEvent, tap: CGEventTapLocation) {
        events.append((event, tap))
        times.append(CACurrentMediaTime())
    }

    var scrolls: [NSEvent] { events.compactMap { $0.event.type == .scrollWheel ? NSEvent(cgEvent: $0.event) : nil } }
    var magnifies: [NSEvent] { events.compactMap { NSEvent(cgEvent: $0.event) }.filter { $0.type == .magnify } }
    var buttons: [CGEvent] {
        events.map(\.event).filter { [.otherMouseDown, .otherMouseUp, .otherMouseDragged].contains($0.type) }
    }
}

final class RecordingPerformer: MouseActionPerforming {
    var actions: [MouseAction.Kind] = []
    func perform(_ action: MouseAction) { actions.append(action.kind) }
}

final class ManualScheduler: MouseScheduler {
    var time = 1000.0

    final class Task: MouseScheduledTask {
        let fire: Double
        var block: (() -> Void)?
        init(fire: Double, block: @escaping () -> Void) {
            self.fire = fire
            self.block = block
        }
        func cancel() { block = nil }
    }

    private var tasks: [Task] = []

    func now() -> Double { time }

    func schedule(after seconds: Double, _ block: @escaping () -> Void) -> MouseScheduledTask {
        let t = Task(fire: time + seconds, block: block)
        tasks.append(t)
        return t
    }

    /// 时间前进，到点的任务按顺序执行
    func advance(_ dt: Double) {
        let end = time + dt
        while let next = tasks.filter({ $0.block != nil && $0.fire <= end }).min(by: { $0.fire < $1.fire }) {
            time = next.fire
            let b = next.block
            next.block = nil
            b?()
        }
        time = end
        tasks.removeAll { $0.block == nil }
    }
}

// MARK: - 物理模型

final class ScrollPhysicsTests: XCTestCase {
    func testFrictionClosedFormsAreConsistent() {
        for f in [Friction(coefficient: 40, exponent: 0.7, stopSpeed: 30), Friction(coefficient: 23, exponent: 1, stopSpeed: 30)] {
            for v0 in [100.0, 800, 4000] {
                let d = f.distance(from: v0)
                XCTAssertGreaterThan(d, 0)
                XCTAssertEqual(f.initialSpeed(forDistance: d), v0, accuracy: v0 * 1e-9)
                let total = f.duration(from: v0)
                XCTAssertEqual(f.distance(from: v0, after: total), d, accuracy: 1e-9)
                XCTAssertEqual(f.speed(from: v0, after: 0), v0, accuracy: 1e-9)
                // 位置随时间单调增加，速度单调减小
                var last = 0.0, lastV = v0
                for i in 1...50 {
                    let t = total * Double(i) / 50
                    let x = f.distance(from: v0, after: t)
                    let v = f.speed(from: v0, after: t)
                    XCTAssertGreaterThanOrEqual(x, last - 1e-9)
                    XCTAssertLessThanOrEqual(v, lastV + 1e-9)
                    last = x
                    lastV = v
                }
            }
        }
    }

    func testCurveCoversExactDistanceAndIsContinuous() {
        let motions = [ScrollSettings.Smoothness.low, .regular, .high].map {
            var s = ScrollSettings()
            s.smoothness = $0
            return ScrollTuning.motion(s, mode: .normal, x: 0.3)!
        }
        for m in motions {
            for d in [3.0, 90, 600, 4000] {
                let c = ScrollCurve(distance: d, baseDuration: m.baseDuration, friction: m.friction)
                XCTAssertEqual(c.position(at: c.totalDuration), d, accuracy: 1e-9)
                XCTAssertEqual(c.position(at: c.totalDuration + 1), d)
                var last = 0.0
                for i in 0...400 {
                    let p = c.position(at: c.totalDuration * Double(i) / 400)
                    XCTAssertGreaterThanOrEqual(p, last - 1e-9)
                    last = p
                }
                // 匀速段和惯性段交界处没有跳变：2 微秒内走过的距离 ≈ 速度 × 2 微秒
                if c.linearDuration > 0 && c.friction != nil {
                    let a = c.position(at: c.linearDuration - 1e-6), b = c.position(at: c.linearDuration + 1e-6)
                    XCTAssertEqual(b - a, c.linearSpeed * 2e-6, accuracy: c.linearSpeed * 1e-7 + 1e-9)
                }
            }
        }
    }

    func testMomentumCurve() {
        let c = ScrollCurve(momentumFrom: 2000, friction: ScrollTuning.dragMomentum)
        XCTAssertGreaterThan(c.distance, 0)
        XCTAssertEqual(c.linearDuration, 0)
        XCTAssertEqual(c.position(at: c.totalDuration), c.distance, accuracy: 1e-9)
        XCTAssertEqual(ScrollCurve(momentumFrom: 10, friction: ScrollTuning.dragMomentum).distance, 0)
    }

    func testPixelsPerTickGrowsWithSpeed() {
        var s = ScrollSettings()
        s.smoothness = .high
        s.speed = .medium
        let slow = ScrollTuning.pixelsPerTick(s, mode: .normal, x: 0, screenHeight: 1000)
        let fast = ScrollTuning.pixelsPerTick(s, mode: .normal, x: 1, screenHeight: 1000)
        XCTAssertEqual(slow, 90)
        XCTAssertEqual(fast, 180)
        XCTAssertLessThan(ScrollTuning.pixelsPerTick(s, mode: .precise, x: 0, screenHeight: 1000), 5)
        XCTAssertGreaterThan(ScrollTuning.pixelsPerTick(s, mode: .fast, x: 0, screenHeight: 1000), 400)
        s.precise = true
        XCTAssertEqual(ScrollTuning.pixelsPerTick(s, mode: .normal, x: 0, screenHeight: 1000), 12)
        XCTAssertNil(ScrollTuning.motion({ var o = ScrollSettings(); o.smoothness = .off; return o }(), mode: .normal, x: 0))
        XCTAssertNotNil(ScrollTuning.motion({ var o = ScrollSettings(); o.smoothness = .off; return o }(), mode: .fast, x: 0))
    }

    func testTickTrackerSpeedAndSwipeBoost() {
        var t = TickTracker()
        var now = 0.0
        // 慢慢一格一格滚：不加速
        for _ in 0..<5 {
            let r = t.tick(direction: 1, vertical: true, now: now)
            XCTAssertEqual(r.speed, 0)
            XCTAssertEqual(r.boost, 1)
            now += 0.3
        }
        // 很快地连续滚：加速
        var last = (speed: 0.0, boost: 1.0)
        for _ in 0..<6 {
            now += 0.02
            last = t.tick(direction: 1, vertical: true, now: now)
        }
        XCTAssertGreaterThan(last.speed, 0.5)
        // 连续甩好几下：逐步加速
        for _ in 0..<5 {
            now += 0.3
            for _ in 0..<5 {
                now += 0.02
                last = t.tick(direction: 1, vertical: true, now: now)
            }
        }
        XCTAssertGreaterThan(last.boost, 1)
        // 换方向：重新计数
        now += 0.02
        XCTAssertEqual(t.tick(direction: -1, vertical: true, now: now).boost, 1)
    }

    func testScrollerDeliversExactDistanceWithTrackpadPhases() {
        let s = SmoothScroller(phases: true)
        var high = ScrollSettings()
        high.smoothness = .high
        s.add(dx: 0, dy: 90, now: 0, motion: ScrollTuning.motion(high, mode: .normal, x: 0)!)
        var frames: [ScrollFrame] = []
        var t = 0.0
        while s.isActive && t < 5 {
            t += 1.0 / 120
            frames += s.step(now: t)
        }
        XCTAssertFalse(s.isActive)
        XCTAssertEqual(frames.reduce(0) { $0 + $1.dy }, 90, accuracy: 1e-6)
        XCTAssertEqual(frames.first?.phase, .began)
        // 手势：开始 → 进行中 → 抬起；惯性：开始 → 进行中 → 结束
        let gestureEnd = frames.firstIndex { $0.phase == .ended }
        let momentumBegin = frames.firstIndex { $0.momentum == .began }
        XCTAssertNotNil(gestureEnd)
        XCTAssertNotNil(momentumBegin)
        XCTAssertLessThan(gestureEnd!, momentumBegin!)
        XCTAssertEqual(frames.last?.momentum, .ended)
        XCTAssertEqual(frames.filter { $0.phase == .began }.count, 1)
        XCTAssertEqual(frames.filter { $0.momentum == .began }.count, 1)
        // 结束事件不带位移
        XCTAssertTrue(frames.filter { $0.phase == .ended || $0.momentum == .ended }.allSatisfy { $0.dx == 0 && $0.dy == 0 })
    }

    func testScrollerWithoutPhases() {
        let s = SmoothScroller(phases: false)
        s.add(dx: -40, dy: 0, now: 0, motion: ScrollMotion(baseDuration: 0.1, friction: nil))
        var frames: [ScrollFrame] = []
        var t = 0.0
        while s.isActive && t < 2 {
            t += 1.0 / 240
            frames += s.step(now: t)
        }
        XCTAssertTrue(frames.allSatisfy { $0.phase == .none && $0.momentum == .none })
        XCTAssertEqual(frames.reduce(0) { $0 + $1.dx }, -40, accuracy: 1e-6)
    }

    func testReversingDirectionDropsRemainder() {
        let s = SmoothScroller(phases: true)
        let m = ScrollMotion(baseDuration: 0.2, friction: nil)
        s.add(dx: 0, dy: 100, now: 0, motion: m)
        var total = 0.0
        var t = 0.0
        for _ in 0..<6 {
            t += 0.01
            total += s.step(now: t).reduce(0) { $0 + $1.dy }
        }
        let before = total
        XCTAssertGreaterThan(before, 0)
        XCTAssertLessThan(before, 100)
        s.add(dx: 0, dy: -50, now: t, motion: m)
        while s.isActive && t < 3 {
            t += 0.01
            total += s.step(now: t).reduce(0) { $0 + $1.dy }
        }
        XCTAssertEqual(total, before - 50, accuracy: 1e-6)
    }

    func testDirectDragThenMomentum() {
        let s = SmoothScroller(phases: true)
        XCTAssertTrue(s.beginDirect(now: 0).isEmpty)
        let first = s.directDelta(dx: 0, dy: 12)
        XCTAssertEqual(first.first?.phase, .began)
        XCTAssertEqual(s.directDelta(dx: 0, dy: 8).first?.phase, .changed)
        let end = s.endDirect(vx: 0, vy: 1500, now: 0.1, friction: ScrollTuning.dragMomentum)
        XCTAssertEqual(end.first?.phase, .ended)
        var frames: [ScrollFrame] = []
        var t = 0.1
        while s.isActive && t < 5 {
            t += 1.0 / 120
            frames += s.step(now: t)
        }
        XCTAssertEqual(frames.first?.momentum, .began)
        XCTAssertEqual(frames.last?.momentum, .ended)
        XCTAssertGreaterThan(frames.reduce(0) { $0 + $1.dy }, 0)
    }
}

// MARK: - 引擎

final class MouseEngineTests: XCTestCase {
    var sink: RecordingSink!
    var performer: RecordingPerformer!
    var clock: ManualScheduler!
    var engine: MouseEngine!

    override func setUp() {
        sink = RecordingSink()
        performer = RecordingPerformer()
        clock = ManualScheduler()
        engine = MouseEngine(sink: sink, performer: performer, scheduler: clock)
    }

    func configure(_ change: (inout MouseSettings) -> Void) {
        var s = MouseSettings()
        s.enabled = true
        s.remaps = []
        change(&s)
        engine.setSettingsForTesting(s)
    }

    func wheel(_ dy: Int32, dx: Int32 = 0, flags: CGEventFlags = []) -> CGEvent {
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!
        e.flags = flags
        return e
    }

    func mouse(_ type: CGEventType, button: Int, dx: Int64 = 0, dy: Int64 = 0, flags: CGEventFlags = []) -> CGEvent {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 300, y: 300),
                        mouseButton: CGMouseButton(rawValue: UInt32(button - 1))!)!
        e.setIntegerValueField(.mouseEventDeltaX, value: dx)
        e.setIntegerValueField(.mouseEventDeltaY, value: dy)
        e.flags = flags
        return e
    }

    /// 让动画跑完
    func runAnimation(seconds: Double = 4) {
        let end = clock.time + seconds
        while engine.isAnimating && clock.time < end {
            clock.advance(1.0 / 120)
            engine.animationTick()
        }
    }

    // 滚轮

    func testPassThroughWhenDisabled() {
        engine.setSettingsForTesting(MouseSettings())
        let e = wheel(1)
        XCTAssertTrue(engine.process(type: .scrollWheel, event: e) === e)
        XCTAssertTrue(sink.events.isEmpty)
    }

    func testTrackpadAndOwnEventsPassThrough() {
        configure { _ in }
        let trackpad = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 5, wheel2: 0, wheel3: 0)!
        XCTAssertTrue(engine.process(type: .scrollWheel, event: trackpad) === trackpad)
        let ours = wheel(1)
        MouseEventMarker.mark(ours)
        XCTAssertTrue(engine.process(type: .scrollWheel, event: ours) === ours)
        XCTAssertTrue(sink.events.isEmpty)
    }

    func testSmoothScrollProducesTrackpadLikeEvents() {
        configure {
            $0.scroll.smoothness = .high
            $0.scroll.speed = .medium
            $0.scroll.trackpadSimulation = true
        }
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(1)))
        XCTAssertTrue(engine.isAnimating)
        runAnimation()
        XCTAssertFalse(engine.isAnimating)
        let out = sink.scrolls
        XCTAssertGreaterThan(out.count, 5)
        XCTAssertTrue(out.allSatisfy { $0.hasPreciseScrollingDeltas })
        XCTAssertTrue(sink.events.allSatisfy { MouseEventMarker.isOurs($0.event) && $0.tap == .cgSessionEventTap })
        // 一格 = 90 像素（高平滑、中速、慢滚）
        XCTAssertEqual(out.reduce(0) { $0 + $1.scrollingDeltaY }, 90)
        XCTAssertEqual(out.first?.phase, .began)
        XCTAssertTrue(out.contains { $0.phase == .ended })
        XCTAssertTrue(out.contains { $0.momentumPhase == .began })
        XCTAssertEqual(out.last?.momentumPhase, .ended)
    }

    func testClickStopsMomentum() {
        configure { $0.scroll.smoothness = .high }
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(1)))
        for _ in 0..<20 {
            clock.advance(1.0 / 120)
            engine.animationTick()
        }
        let click = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
        XCTAssertTrue(engine.process(type: .leftMouseDown, event: click) === click)   // 点击照常传给应用
        XCTAssertFalse(engine.isAnimating)
        let out = sink.scrolls
        XCTAssertTrue(out.last?.phase == .ended || out.last?.momentumPhase == .ended)
        XCTAssertLessThan(out.reduce(0) { $0 + $1.scrollingDeltaY }, 90)   // 没走完就停了
        let count = sink.events.count
        clock.advance(1)
        engine.animationTick()
        XCTAssertEqual(sink.events.count, count)
    }

    func testReverseAndHorizontalModifier() {
        configure {
            $0.scroll.smoothness = .regular
            $0.scroll.reverse = true
            $0.scroll.trackpadSimulation = false
        }
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(1)))
        runAnimation()
        XCTAssertLessThan(sink.scrolls.reduce(0) { $0 + $1.scrollingDeltaY }, 0)
        XCTAssertTrue(sink.scrolls.allSatisfy { $0.phase == [] && $0.momentumPhase == [] })

        sink.events.removeAll()
        clock.advance(1)
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(1, flags: [.maskShift])))
        runAnimation()
        let out = sink.scrolls
        XCTAssertEqual(out.reduce(0) { $0 + $1.scrollingDeltaY }, 0)
        XCTAssertLessThan(out.reduce(0) { $0 + $1.scrollingDeltaX }, 0)
        // ⇧ 被“横向滚动”用掉了，不再传给应用
        XCTAssertTrue(sink.events.allSatisfy { !$0.event.flags.contains(.maskShift) })
    }

    func testZoomModifierSendsPinchGesture() {
        configure { $0.scroll.smoothness = .high }
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(1, flags: [.maskCommand])))
        runAnimation()
        let m = sink.magnifies
        XCTAssertGreaterThan(m.count, 2)
        XCTAssertEqual(m.first?.phase, .began)
        XCTAssertEqual(m.last?.phase, .ended)
        XCTAssertGreaterThan(m.reduce(0) { $0 + $1.magnification }, 0.05)
        XCTAssertTrue(sink.scrolls.isEmpty)
    }

    func testSmoothnessOffScrollsImmediately() {
        configure {
            $0.scroll.smoothness = .off
            $0.scroll.speed = .medium
        }
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(-1)))
        XCTAssertFalse(engine.isAnimating)
        XCTAssertEqual(sink.scrolls.count, 1)
        XCTAssertEqual(sink.scrolls.first?.scrollingDeltaY, -30)
    }

    func testSystemSpeedWithoutSmoothingKeepsOriginalEvent() {
        configure {
            $0.scroll.smoothness = .off
            $0.scroll.speed = .system
            $0.scroll.reverse = true
        }
        let e = wheel(2)
        let out = engine.process(type: .scrollWheel, event: e)
        XCTAssertTrue(out === e)
        XCTAssertEqual(e.getIntegerValueField(.scrollWheelEventDeltaAxis1), -2)
        XCTAssertTrue(sink.events.isEmpty)
    }

    func testExcludedAppIsLeftAlone() {
        configure { $0.smoothExcludedApps = ["com.example.game"] }
        engine.frontmostBundleID = "com.example.game"
        let e = wheel(1)
        XCTAssertTrue(engine.process(type: .scrollWheel, event: e) === e)
        XCTAssertTrue(sink.events.isEmpty)
    }

    // 按键

    func testButtonsWithoutRulesPassThrough() {
        configure { $0.remaps = [ButtonRemap(button: 4, trigger: .click, action: MouseAction(.back))] }
        let down = mouse(.otherMouseDown, button: 3)
        XCTAssertTrue(engine.process(type: .otherMouseDown, event: down) === down)
        let up = mouse(.otherMouseUp, button: 3)
        XCTAssertTrue(engine.process(type: .otherMouseUp, event: up) === up)
        // 带修饰键时规则不匹配，也放行
        let cmdDown = mouse(.otherMouseDown, button: 4, flags: .maskCommand)
        XCTAssertTrue(engine.process(type: .otherMouseDown, event: cmdDown) === cmdDown)
    }

    func testClickRule() {
        configure { $0.remaps = [ButtonRemap(button: 4, trigger: .click, action: MouseAction(.spaceRight))] }
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 4)))
        XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 4)))
        XCTAssertEqual(performer.actions, [.spaceRight])
        XCTAssertTrue(sink.events.isEmpty)
    }

    func testModifierClickRule() {
        configure { $0.remaps = [ButtonRemap(button: 5, trigger: .click, modifiers: [.command], action: MouseAction(.missionControl))] }
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 5, flags: .maskCommand)))
        XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 5, flags: .maskCommand)))
        XCTAssertEqual(performer.actions, [.missionControl])
    }

    func testQuickClickWithoutClickRuleIsReplayed() {
        configure { $0.remaps = [ButtonRemap(button: 4, trigger: .hold, action: MouseAction(.missionControl))] }
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 4)))
        clock.advance(0.1)
        XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 4)))
        XCTAssertTrue(performer.actions.isEmpty)
        let replay = sink.buttons
        XCTAssertEqual(replay.map(\.type), [.otherMouseDown, .otherMouseUp])
        XCTAssertTrue(replay.allSatisfy { MouseEventMarker.isOurs($0) && $0.getIntegerValueField(.mouseEventButtonNumber) == 3 })
    }

    func testHold() {
        configure {
            $0.remaps = [ButtonRemap(button: 4, trigger: .hold, action: MouseAction(.missionControl)),
                         ButtonRemap(button: 4, trigger: .click, action: MouseAction(.back))]
        }
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 4)))
        clock.advance(0.2)
        XCTAssertTrue(performer.actions.isEmpty)
        clock.advance(0.2)
        XCTAssertEqual(performer.actions, [.missionControl])
        XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 4)))
        XCTAssertEqual(performer.actions, [.missionControl])
    }

    func testDoubleClick() {
        configure {
            $0.remaps = [ButtonRemap(button: 5, trigger: .click, action: MouseAction(.forward)),
                         ButtonRemap(button: 5, trigger: .doubleClick, action: MouseAction(.smartZoom))]
        }
        func click() {
            XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 5)))
            clock.advance(0.05)
            XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 5)))
        }
        click()
        clock.advance(0.1)
        click()
        clock.advance(1)
        XCTAssertEqual(performer.actions, [.smartZoom])

        performer.actions.removeAll()
        click()
        XCTAssertTrue(performer.actions.isEmpty)   // 还在等第二下
        clock.advance(0.5)
        XCTAssertEqual(performer.actions, [.forward])
    }

    func testDragScroll() {
        configure {
            $0.remaps = [ButtonRemap(button: 5, trigger: .drag, action: MouseAction(.dragScroll))]
            $0.scroll.trackpadSimulation = true
        }
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 5)))
        for _ in 0..<5 {
            clock.advance(0.01)
            XCTAssertNil(engine.process(type: .otherMouseDragged, event: mouse(.otherMouseDragged, button: 5, dy: 10)))
        }
        let during = sink.scrolls
        XCTAssertEqual(during.first?.phase, .began)
        XCTAssertGreaterThan(during.reduce(0) { $0 + $1.scrollingDeltaY }, 50)
        clock.advance(0.01)
        XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 5)))
        runAnimation()
        let all = sink.scrolls
        XCTAssertTrue(all.contains { $0.phase == .ended })
        XCTAssertEqual(all.last?.momentumPhase, .ended)   // 松手时还在动：带惯性
        XCTAssertTrue(performer.actions.isEmpty)
        XCTAssertTrue(sink.buttons.isEmpty)   // 拖动没有传给应用
    }

    func testDragWithoutDragRuleBecomesNativeDrag() {
        configure { $0.remaps = [ButtonRemap(button: 3, trigger: .click, action: MouseAction(.missionControl))] }
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 3)))
        XCTAssertNil(engine.process(type: .otherMouseDragged, event: mouse(.otherMouseDragged, button: 3, dx: 3)))
        XCTAssertTrue(sink.buttons.isEmpty)   // 还没超过拖动距离
        XCTAssertNil(engine.process(type: .otherMouseDragged, event: mouse(.otherMouseDragged, button: 3, dx: 10)))
        XCTAssertNil(engine.process(type: .otherMouseDragged, event: mouse(.otherMouseDragged, button: 3, dx: 10)))
        XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 3)))
        XCTAssertEqual(sink.buttons.map(\.type), [.otherMouseDown, .otherMouseDragged, .otherMouseDragged, .otherMouseUp])
        XCTAssertTrue(performer.actions.isEmpty)
    }

    func testDragSpaces() {
        configure { $0.remaps = [ButtonRemap(button: 4, trigger: .drag, action: MouseAction(.dragSpaces)),
                                 ButtonRemap(button: 4, trigger: .click, action: MouseAction(.back))] }
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 4)))
        for _ in 0..<5 {
            XCTAssertNil(engine.process(type: .otherMouseDragged, event: mouse(.otherMouseDragged, button: 4, dx: -10)))
        }
        XCTAssertEqual(performer.actions, [.spaceRight])
        for _ in 0..<25 {
            XCTAssertNil(engine.process(type: .otherMouseDragged, event: mouse(.otherMouseDragged, button: 4, dx: -10)))
        }
        XCTAssertEqual(performer.actions, [.spaceRight, .spaceRight])
        XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 4)))
        XCTAssertEqual(performer.actions, [.spaceRight, .spaceRight])

        // 只挪了一点就松开：当作单击
        performer.actions.removeAll()
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 4)))
        XCTAssertNil(engine.process(type: .otherMouseDragged, event: mouse(.otherMouseDragged, button: 4, dy: 12)))
        XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 4)))
        XCTAssertEqual(performer.actions, [.back])
    }

    func testButtonHeldScrollZooms() {
        configure { $0.remaps = [ButtonRemap(button: 5, trigger: .scroll, action: MouseAction(.scrollZoom))] }
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 5)))
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(1)))
        runAnimation()
        XCTAssertGreaterThan(sink.magnifies.count, 1)
        XCTAssertNil(engine.process(type: .otherMouseUp, event: mouse(.otherMouseUp, button: 5)))
        XCTAssertTrue(sink.buttons.isEmpty)   // 用来滚动了，不再补发单击
        XCTAssertTrue(sink.scrolls.isEmpty)
    }

    func testButtonHeldScrollSwitchesSpacesWithThrottle() {
        configure { $0.remaps = [ButtonRemap(button: 4, trigger: .scroll, action: MouseAction(.scrollSpaces))] }
        XCTAssertNil(engine.process(type: .otherMouseDown, event: mouse(.otherMouseDown, button: 4)))
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(-1)))
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(-1)))   // 太快，被节流
        clock.advance(0.5)
        XCTAssertNil(engine.process(type: .scrollWheel, event: wheel(1)))
        XCTAssertEqual(performer.actions, [.spaceRight, .spaceLeft])
    }
}

// MARK: - 合成事件

final class SyntheticEventTests: XCTestCase {
    func testGestureEventsAreRecognizedByAppKit() {
        let back = SyntheticEvents.navigationSwipe(back: true).compactMap { NSEvent(cgEvent: $0) }
        XCTAssertEqual(back.first?.type, .swipe)
        XCTAssertEqual(back.first?.deltaX, 1)
        let forward = SyntheticEvents.navigationSwipe(back: false).compactMap { NSEvent(cgEvent: $0) }
        XCTAssertEqual(forward.first?.deltaX, -1)
        XCTAssertEqual(NSEvent(cgEvent: SyntheticEvents.smartZoom()!)?.type, .smartMagnify)
        let zoom = NSEvent(cgEvent: SyntheticEvents.magnify(0.1, phase: .began)!)
        XCTAssertEqual(zoom?.type, .magnify)
        XCTAssertEqual(zoom?.magnification ?? 0, 0.1, accuracy: 1e-6)
        XCTAssertEqual(zoom?.phase, .began)
        let scroll = NSEvent(cgEvent: SyntheticEvents.scroll(dx: 3, dy: -7, phase: .changed, momentum: .none, flags: [])!)
        XCTAssertEqual(scroll?.scrollingDeltaY, -7)
        XCTAssertEqual(scroll?.scrollingDeltaX, 3)
        XCTAssertEqual(scroll?.phase, .changed)
    }

    func testClicksAndKeys() {
        let click = SyntheticEvents.mouseClick(button: 4, at: CGPoint(x: 10, y: 20))
        XCTAssertEqual(click.map(\.type), [.otherMouseDown, .otherMouseUp])
        XCTAssertEqual(click.first?.getIntegerValueField(.mouseEventButtonNumber), 3)
        XCTAssertEqual(click.first?.location, CGPoint(x: 10, y: 20))
        let keys = SyntheticEvents.keyPress(33, flags: .maskCommand)
        XCTAssertEqual(keys.map(\.type), [.keyDown, .keyUp])
        XCTAssertTrue(keys.allSatisfy { $0.flags.contains(.maskCommand) && MouseEventMarker.isOurs($0) })
        XCTAssertEqual(SyntheticEvents.mediaKey(0).count, 2)
    }

    func testBackForwardMethodPerApp() {
        XCTAssertEqual(BackForward.method(for: "com.apple.Safari"), .navigationSwipe)
        XCTAssertEqual(BackForward.method(for: "com.apple.finder"), .navigationSwipe)
        XCTAssertEqual(BackForward.method(for: "com.google.Chrome"), .mouseButton)
        XCTAssertEqual(BackForward.method(for: "com.microsoft.VSCode"), .mouseButton)
        XCTAssertEqual(BackForward.method(for: "com.apple.systempreferences"), .commandBracket)
        XCTAssertEqual(BackForward.method(for: "com.apple.Notes"), .optionCommandBracket)
        XCTAssertEqual(BackForward.method(for: nil), .mouseButton)
    }

    func testSymbolicHotKeyTable() {
        XCTAssertEqual(SymbolicHotKey.id(for: .spaceLeft), 79)
        XCTAssertEqual(SymbolicHotKey.kind(for: 81), .spaceRight)
        XCTAssertEqual(MouseAction.symbolicHotKey(32).kind, .missionControl)
        XCTAssertEqual(MouseAction.symbolicHotKey(999).hotKeyID, 999)
    }
}

// MARK: - 设置与导入

final class MouseSettingsTests: XCTestCase {
    func testCodableRoundTripAndLenientDecoding() throws {
        var s = MouseSettings()
        s.enabled = true
        s.scroll.horizontalKey = nil
        s.scroll.smoothness = .high
        s.remaps.append(ButtonRemap(button: 6, trigger: .click, action: .shortcut(keyCode: 0, flags: .maskCommand, label: "⌘A")))
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(MouseSettings.self, from: data), s)

        // 旧版本 / 缺字段：用默认值；null 表示“不用”
        let partial = #"{"enabled":true,"scroll":{"smoothness":"high","horizontalKey":null}}"#
        let p = try JSONDecoder().decode(MouseSettings.self, from: Data(partial.utf8))
        XCTAssertTrue(p.enabled)
        XCTAssertEqual(p.scroll.smoothness, .high)
        XCTAssertNil(p.scroll.horizontalKey)
        XCTAssertEqual(p.scroll.zoomKey, .command)
        XCTAssertEqual(p.remaps, MouseSettings.defaultRemaps)

        // 一条规则无法识别：只丢掉这一条
        let unknown = #"{"remaps":[{"button":4,"trigger":"click","action":{"kind":"teleport"}},{"button":5,"trigger":"click","action":{"kind":"forward"}}]}"#
        let u = try JSONDecoder().decode(MouseSettings.self, from: Data(unknown.utf8))
        XCTAssertEqual(u.remaps.count, 1)
        XCTAssertEqual(u.remaps.first?.action.kind, .forward)
    }

    func testNormalizeKeepsLastRuleAndDropsMismatchedCategories() {
        var s = MouseSettings()
        s.remaps = [
            ButtonRemap(button: 4, trigger: .click, action: MouseAction(.back)),
            ButtonRemap(button: 4, trigger: .click, action: MouseAction(.missionControl)),
            ButtonRemap(button: 4, trigger: .drag, action: MouseAction(.back)),
        ]
        s.normalize()
        XCTAssertEqual(s.remaps.map(\.action.kind), [.missionControl])
    }

    /// 和本机 Mac Mouse Fix 3.1 实际设置文件结构一致的样例
    func testImportMacMouseFixConfig() {
        let config: [String: Any] = [
            "General": ["lockPointerDuringDrag": false],
            "Scroll": [
                "modifiers": ["horizontal": 131072, "precise": 524288, "swift": 262144, "zoom": 1048576],
                "precise": false, "reverseDirection": false, "smooth": "high", "speed": "medium", "trackpadSimulation": true,
            ],
            "Remaps": [
                ["effect": ["type": "symbolicHotkey", "variant": 81], "modifiers": [String: Any](),
                 "trigger": ["button": 4, "duration": "click", "level": 1]],
                ["effect": ["type": "symbolicHotkey", "variant": 79], "modifiers": [String: Any](),
                 "trigger": ["button": 5, "duration": "click", "level": 1]],
            ],
        ]
        let r = MacMouseFixImport.convert(config, base: MouseSettings())
        let s = r.settings
        XCTAssertEqual(s.scroll.smoothness, .high)
        XCTAssertEqual(s.scroll.speed, .medium)
        XCTAssertTrue(s.scroll.trackpadSimulation)
        XCTAssertFalse(s.scroll.reverse)
        XCTAssertEqual(s.scroll.horizontalKey, .shift)
        XCTAssertEqual(s.scroll.preciseKey, .option)
        XCTAssertEqual(s.scroll.fastKey, .control)
        XCTAssertEqual(s.scroll.zoomKey, .command)
        XCTAssertEqual(s.remaps.map(\.button), [4, 5])
        XCTAssertEqual(s.remaps.map(\.trigger), [.click, .click])
        XCTAssertEqual(s.remaps.map(\.action.kind), [.spaceRight, .spaceLeft])
        XCTAssertTrue(r.skipped.isEmpty)
        XCTAssertFalse(s.enabled)   // 导入不会自动打开
    }

    func testImportMacMouseFixDefaults() {
        let remaps: [[String: Any]] = [
            ["effect": ["type": "symbolicHotkey", "variant": 70], "modifiers": [String: Any](),
             "trigger": ["button": 4, "duration": "click", "level": 1]],
            ["effect": ["modifiedScrollEffectModification": "fourFingerPinch"],
             "modifiers": ["buttonModifiers": [["button": 4, "level": 1]]], "trigger": "scrollTrigger"],
            ["effect": ["modifiedDragType": "threeFingerSwipe"],
             "modifiers": ["buttonModifiers": [["button": 4, "level": 1]]], "trigger": "dragTrigger"],
            ["effect": ["type": "smartZoom"], "modifiers": [String: Any](), "trigger": ["button": 5, "duration": "click", "level": 1]],
            ["effect": ["modifiedScrollEffectModification": "zoom"],
             "modifiers": ["buttonModifiers": [["button": 5, "level": 1]]], "trigger": "scrollTrigger"],
            ["effect": ["modifiedDragType": "twoFingerSwipe"],
             "modifiers": ["buttonModifiers": [["button": 5, "level": 1]]], "trigger": "dragTrigger"],
            ["effect": ["type": "symbolicHotkey", "variant": 36], "modifiers": ["keyboardModifiers": 1048576],
             "trigger": ["button": 3, "duration": "hold", "level": 1]],
            ["effect": ["type": "symbolicHotkey", "variant": 160], "modifiers": [String: Any](),
             "trigger": ["button": 3, "duration": "click", "level": 2]],
            ["effect": ["modifiedScrollEffectModification": "rotate"],
             "modifiers": ["buttonModifiers": [["button": 3, "level": 1]]], "trigger": "scrollTrigger"],
        ]
        let r = MacMouseFixImport.convert(["Remaps": remaps], base: MouseSettings())
        let pairs = r.settings.remaps.map { "\($0.button)-\($0.trigger.rawValue)-\(ModifierKey.display($0.modifiers))-\($0.action.kind.rawValue)" }
        XCTAssertEqual(pairs, [
            "4-click--lookUp", "4-scroll--scrollLaunchpadDesktop", "4-drag--dragSpaces",
            "5-click--smartZoom", "5-scroll--scrollZoom", "5-drag--dragScroll",
            "3-hold-⌘-showDesktop", "3-doubleClick--launchpad",
        ])
        XCTAssertEqual(r.skipped.count, 1)   // rotate 不支持
    }
}

// MARK: - 真机集成（手动开启）

/// 在真实系统上验证：事件拦截器能创建、独立线程能跑、显示器刷新能驱动动画。
/// 拦截器全程放行所有真实事件，合成的事件只记录、不发送，不会影响正在用的应用。
///   POMELO_LIVE_TAP_TEST=1 swift test --filter MouseEngineLiveTests
final class MouseEngineLiveTests: XCTestCase {
    func testLiveTapThreadAndDisplayLink() throws {
        guard ProcessInfo.processInfo.environment["POMELO_LIVE_TAP_TEST"] == "1" else {
            throw XCTSkip("设置 POMELO_LIVE_TAP_TEST=1 才运行")
        }
        guard AXIsProcessTrusted() else { throw XCTSkip("需要“辅助功能”权限") }
        _ = NSApplication.shared
        let sink = RecordingSink()
        let engine = MouseEngine(sink: sink, performer: RecordingPerformer())
        engine.apply(MouseSettings())   // 关闭状态：真实事件全部放行
        XCTAssertTrue(engine.start())
        XCTAssertTrue(engine.isRunning)

        let injected = expectation(description: "injected")
        engine.runOnEngineThreadForTesting {
            var s = MouseSettings()
            s.enabled = true
            s.scroll.smoothness = .high
            s.scroll.speed = .medium
            engine.setSettingsForTesting(s)
            let tick = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)!
            XCTAssertNil(engine.process(type: .scrollWheel, event: tick))
            engine.setSettingsForTesting(MouseSettings())   // 马上恢复放行
            injected.fulfill()
        }
        wait(for: [injected], timeout: 2)
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        engine.stop()
        XCTAssertFalse(engine.isRunning)

        let events = sink.events.map(\.event)
        let scrolls = events.compactMap { NSEvent(cgEvent: $0) }
        XCTAssertEqual(scrolls.reduce(0) { $0 + $1.scrollingDeltaY }, 90)
        XCTAssertEqual(scrolls.first?.phase, .began)
        XCTAssertEqual(scrolls.last?.momentumPhase, .ended)
        // 帧间隔接近显示器刷新周期
        let times = sink.times
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }.filter { $0 > 0 }.sorted()
        let median = gaps.isEmpty ? 0 : gaps[gaps.count / 2]
        let fps = NSScreen.screens.map(\.maximumFramesPerSecond).max() ?? 60
        print("LIVE events=\(events.count) duration=\(String(format: "%.3f", (times.last ?? 0) - (times.first ?? 0)))s median gap=\(String(format: "%.2f", median * 1000))ms display=\(fps)Hz")
        XCTAssertGreaterThan(events.count, 20)
        XCTAssertLessThan(median, 2.5 / Double(fps))
    }
}
