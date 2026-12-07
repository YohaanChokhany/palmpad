import PalmpadKit
import SwiftUI
import UIKit

/// The trackpad surface. Raw UIKit touch handling (not SwiftUI gestures) because it needs
/// exact finger counts, per-sample motion and custom tap timing.
///
/// Gestures (design doc 5.3):
/// - 1 finger: move the pointer. Tap: left click. Tap, tap: double click. Tap, then touch
///   and hold still until a haptic tick, then move: drag.
/// - 2 fingers: scroll, with momentum after a flick. Tap: right click. Tap, tap: smart zoom.
/// - 2 fingers spreading or pinching: zoom.
/// - 3 fingers: drag (left button held while they move).
/// - 4 fingers: swipe left or right to switch Space, up for Mission Control, down for
///   App Exposé. The phone reports progress; the Mac decides how to perform it.
///
/// Motion comes from `FingerMotion` (each finger's own movement), never from the midpoint of
/// whichever fingers are down (see `FingerMotion`). Two-finger scrolling and its momentum are
/// `ScrollSession`, replay-tested against recorded gestures in PalmpadKit.
final class TrackpadView: UIView {
    /// Where outgoing input goes. Called on the main thread.
    var send: (Message) -> Void = { _ in }
    /// Modifiers latched in the key bar, applied to clicks and drags (Command-click, Option-drag).
    var clickModifiers: () -> KeyModifiers = { [] }
    /// Called whenever a finger lands (the SwiftUI side hides its hint on the first one).
    var onTouch: () -> Void = {}
    private let settings = AppSettings.shared

    // MARK: Tuning

    private enum Tuning {
        static let tapMaxDuration: TimeInterval = 0.25
        static let tapSlop: CGFloat = 8                 // points of travel before a touch is a move
        static let doubleTapWindow: TimeInterval = 0.35 // close to macOS's default double-click interval
        /// How long a two-finger tap's right click waits for a second tap (smart zoom). Shorter
        /// than `doubleTapWindow` because every right click pays it (0.35 s felt slow). A
        /// second tap must *start* within it, so it can't go below the gap between quick taps
        /// (roughly 0.1 to 0.2 s).
        static let smartZoomWindow: TimeInterval = 0.2
        /// Hold to drag (2026-11-28): a touch held still this long arms a drag. Right after a
        /// tap or two it's quick; a first touch waits longer, since a finger often rests still
        /// for a moment before pointing.
        static let dragHold: TimeInterval = 0.25
        static let firstTouchDragHold: TimeInterval = 0.45
        // Pointer acceleration: gain rises from min to max as finger speed approaches `fullSpeed`.
        static let minGain = 1.2
        static let maxGain = 4.0
        static let fullSpeed = 1200.0                   // points per second
        static let linearGain = 2.0                     // pointer gain with acceleration at 0%
        // Pinch vs scroll: a pinch changes finger spread faster than it moves the midpoint.
        static let pinchSlop: CGFloat = 12              // spread change before a pinch counts
        static let pinchDominance: CGFloat = 1.3        // spread change must beat midpoint travel by this
        static let swipeSlop: CGFloat = 12              // four-finger travel before the axis is chosen
    }

    private enum Mode { case idle, pointer, scroll, pinch, threeFingerDrag, fourFingerSwipe, ignored, settling }
    private enum SwipeAxis { case horizontal, vertical }

    // MARK: State

    private var mode = Mode.idle
    private var gestureStart: TimeInterval = 0
    private var maxFingers = 0
    private var travel: CGFloat = 0          // finger-centre path length in the current mode
    private var lastMoveTime: TimeInterval = 0

    private var fingers = FingerMotion()
    private var touchIDs: [ObjectIdentifier: Int] = [:]
    private var nextTouchID = 0

    /// Pointer, scroll and momentum stroke numbers, shared by every trackpad view: the Mac
    /// drops strokes numbered below its last one, so a new view (after a rotation, or a
    /// preview in Settings) must never start again from zero.
    private static var lastStroke: UInt32 = 0
    private var stroke: UInt32 {
        get { Self.lastStroke }
        set { Self.lastStroke = newValue }
    }
    private var cumulative = CGPoint.zero    // pointer stroke total

    // Scrolling: the tested pipeline, plus the wire bookkeeping for what it emits.
    private var scrollSession = ScrollSession()
    private var scrollStroke: UInt32 = 0
    private var scrollTotal = SIMD2<Double>.zero
    private var scrollSent = false           // this two-finger touch has started scrolling
    private var momentumStroke: UInt32 = 0
    private var momentumTotal = SIMD2<Double>.zero
    private var momentumLink: CADisplayLink?

    private var dragging = false             // left button held by us
    private var lastTapEnd: TimeInterval = -.infinity
    private var lastClickCount = 0
    private var afterTap = false             // this gesture began within the double-tap window
    private var dragClicks = 1               // the click count of the drag in progress
    private var dragArmed = false            // the touch after a tap was held still long enough
    /// With smart zoom on, a two-finger tap's right click waits here for `smartZoomWindow`:
    /// a second two-finger tap in that time is a smart zoom instead (as on a Mac). Anything
    /// else the fingers do first sends it at once, before their own input.
    private var pendingRightClick: DispatchWorkItem?
    private var lastTwoFingerTapEnd: TimeInterval = -.infinity
    /// After a two-finger gesture hands over to one finger, that finger is ignored until this
    /// time (Settings, "Pointer after two-finger gestures"). Time, not distance: in the
    /// recordings the two fingers lift at most 17 ms apart, but the finger left
    /// behind is still moving at flick speed in that gap (up to 50 pt), so any distance
    /// threshold big enough to hide it would also swallow deliberate pointing.
    private var handoverUntil: TimeInterval?
    private var gestureID = 0                // tells a stale hold timer from the current touch

    // Gestures
    private var pinchStartSpread: CGFloat = 0
    private var pinchRuledOut = false
    private var pinchProgress = 0.0
    private var swipeOffset = CGPoint.zero
    private var swipeAxis: SwipeAxis?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        // The surface itself is drawn by SwiftUI behind this view; this view only adds touch dots.
        backgroundColor = .clear
    }

    // MARK: Touch indicators

    /// A soft dot under each finger, so it's clear what the trackpad is seeing.
    private var touchDots: [ObjectIdentifier: CALayer] = [:]
    var feel: SurfaceFeel?
    var showsDots = true
    /// How many fingers are down, whenever it changes (the Settings preview stops its page
    /// scrolling while touched).
    var onFingerCount: ((Int) -> Void)?
    private var fingersDown: Set<ObjectIdentifier> = []

    private func showTouches(_ touches: Set<UITouch>) {
        // Positions follow the finger exactly; implicit animations would make them lag.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for touch in touches {
            let key = ObjectIdentifier(touch)
            let point = touch.location(in: self)
            feel?.touch(key, at: point, phase: touch.phase, time: touch.timestamp)
            let before = fingersDown.count
            if touch.phase == .began { fingersDown.insert(key) }
            if touch.phase == .ended || touch.phase == .cancelled { fingersDown.remove(key) }
            if fingersDown.count != before { onFingerCount?(fingersDown.count) }
            switch touch.phase {
            case .began:
                guard showsDots else { continue }
                let dot = CALayer()
                dot.bounds = CGRect(x: 0, y: 0, width: 46, height: 46)
                dot.cornerRadius = 23
                dot.backgroundColor = tintColor.withAlphaComponent(0.16).cgColor
                dot.borderColor = tintColor.withAlphaComponent(0.35).cgColor
                dot.borderWidth = 1
                dot.position = point
                layer.addSublayer(dot)
                touchDots[key] = dot
                let grow = CABasicAnimation(keyPath: "transform.scale")
                grow.fromValue = 0.5
                grow.duration = 0.15
                dot.add(grow, forKey: "grow")
            case .moved, .stationary:
                touchDots[key]?.position = point
            case .ended, .cancelled:
                if let dot = touchDots.removeValue(forKey: key) {
                    CATransaction.setDisableActions(false)
                    CATransaction.setCompletionBlock { dot.removeFromSuperlayer() }
                    dot.opacity = 0
                    dot.transform = CATransform3DMakeScale(1.3, 1.3, 1)
                }
            default:
                break
            }
        }
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Touch handling

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let now = event?.timestamp ?? CACurrentMediaTime()
        showTouches(touches)
        onTouch()
        for update in updates(touches, event) { _ = fingers.apply(update) }
        let count = activeTouches(event).count

        // Two or more fingers landing stop momentum; one doesn't (pointing during a flick is fine).
        forward(scrollSession.fingersLanded(count: count))

        if mode == .idle {
            gestureStart = now
            maxFingers = 0
            travel = 0
            afterTap = now - lastTapEnd < Tuning.doubleTapWindow
            dragArmed = false
            gestureID &+= 1
            Haptics.prepare()
            if settings.doubleTapDrag { armDragAfterHold(gestureID) }
        }
        maxFingers = max(maxFingers, count)
        switchMode(for: count, fingersAdded: true)
        if mode == .scroll, let spread = spread(event) { pinchStartSpread = spread }
        lastMoveTime = now
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let now = event?.timestamp ?? CACurrentMediaTime()
        showTouches(touches)
        handleMotion(updates(touches, event), event: event, now: now)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let now = event?.timestamp ?? CACurrentMediaTime()
        showTouches(touches)
        handleMotion(updates(touches, event), event: event, now: now)
        fingersLifted(event, now: now)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    /// Applies finger samples in time order. Scrolling gets every sample; other modes get the
    /// combined motion of the callback.
    private func handleMotion(_ samples: [FingerUpdate], event: UIEvent?, now: TimeInterval) {
        var total = CGPoint.zero
        var lastTime = lastMoveTime
        var scrollOutputs: [ScrollOutput] = []
        for sample in samples {
            let share = fingers.apply(sample)
            total.x += share.x
            total.y += share.y
            if mode == .scroll && share != .zero && !isPinching(event) {
                let outputs = scrollSession.move(share, time: sample.time, dt: max(sample.time - lastTime, 0))
                if !outputs.isEmpty {
                    flushPendingRightClick()
                    scrollSent = true
                }
                scrollOutputs += outputs
            }
            lastTime = sample.time
        }
        // One callback carries several touch samples; sent together, their moves become one
        // message with the running total.
        forward(scrollOutputs)
        let dt = max(now - lastMoveTime, 1.0 / 240)
        lastMoveTime = now
        travel += hypot(total.x, total.y)
        let moved = travel > Tuning.tapSlop

        switch mode {
        case .pointer:
            if pendingRightClick != nil {
                // The right click lands where the pointer is, so hold small movements back
                // (the first finger of a second two-finger tap often slides a little).
                guard moved else { return }
                flushPendingRightClick()
            }
            if settings.doubleTapDrag && !dragging {
                // Hold to drag: a touch held still until it arms (a haptic tick) drags when it
                // moves, with as many clicks as touches: hold alone is a normal drag, tap then
                // hold a double-click drag (word by word), tap tap hold a triple-click drag
                // (line by line). Moving before it arms is ordinary pointing, so clicking and
                // then repositioning the cursor doesn't drag. Lifting quickly after a tap is a
                // double click instead (in fingersLifted).
                if dragArmed {
                    guard moved else { return }
                    beginDrag(haptic: false, clickCount: dragClickCount)   // the tick already told the user
                } else if afterTap {
                    // Held back so a double click lands where the first one did.
                    guard moved else { return }
                    afterTap = false
                }
            }
            if let until = handoverUntil {
                // Handover window: ignore this finger. Afterwards it moves the cursor from where it
                // is, so nothing from the window is applied as a jump.
                guard now >= until else { return }
                handoverUntil = nil
            }
            if total != .zero { movePointer(by: total, dt: dt) }
        case .threeFingerDrag:
            guard moved else { return }
            if !dragging { beginDrag() }
            if total != .zero { movePointer(by: total, dt: dt) }
        case .pinch:
            if let spread = spread(event), pinchStartSpread > 0 {
                pinchProgress = spread / pinchStartSpread - 1
                sendGesture(.magnify, .changed, pinchProgress)
            }
        case .fourFingerSwipe:
            swipeOffset.x += total.x
            swipeOffset.y += total.y
            if swipeAxis == nil, hypot(swipeOffset.x, swipeOffset.y) > Tuning.swipeSlop {
                swipeAxis = abs(swipeOffset.x) >= abs(swipeOffset.y) ? .horizontal : .vertical
                sendGesture(swipeKind, .began, 0)
            }
            if swipeAxis != nil { sendGesture(swipeKind, .changed, swipeProgress) }
        case .scroll, .idle, .ignored, .settling:
            break
        }
    }

    /// Before a two-finger touch starts scrolling, decides whether it is a pinch instead, and
    /// switches to pinch mode if so. Returns true while pinching.
    private func isPinching(_ event: UIEvent?) -> Bool {
        guard mode == .scroll else { return mode == .pinch }
        guard !scrollSent, !pinchRuledOut, settings.pinchZoom, let spread = spread(event) else { return false }
        let change = abs(spread - pinchStartSpread)
        if change > Tuning.pinchSlop && change > travel * Tuning.pinchDominance {
            _ = scrollSession.endWithoutMomentum()
            mode = .pinch
            pinchProgress = spread / pinchStartSpread - 1
            sendGesture(.magnify, .began, 0)
            sendGesture(.magnify, .changed, pinchProgress)
            return true
        }
        if travel > Tuning.tapSlop * 3 { pinchRuledOut = true }  // clearly a scroll
        return false
    }

    private func fingersLifted(_ event: UIEvent?, now: TimeInterval) {
        let remaining = activeTouches(event).count
        if remaining > 0 {
            // Some fingers still down. A scroll ends here and coasts if it was a flick; the
            // momentum keeps running while the finger left behind moves the pointer.
            if mode == .scroll { forward(scrollSession.fingerLifted(remaining: remaining, time: now)) }
            endGestures()
            // (A `where` clause in a case list guards only the last pattern, so the finger count
            // is checked in the switch subject instead.)
            switch (mode, remaining) {
            case (.threeFingerDrag, _):
                break   // lifting a finger mid-drag shouldn't drop the window
            case (.scroll, 1), (.pinch, 1), (.settling, 1):
                // As on a Mac trackpad, the finger left behind moves the pointer at once.
                mode = .settling
                afterTap = false
                switchMode(for: 1, fingersAdded: false)
                handoverUntil = now + settings.handoverDelay
            default:
                mode = .settling   // e.g. 4 fingers to 3, or 3 to 2: wait until all lift
            }
            return
        }

        let wasGesture = mode == .pinch || mode == .fourFingerSwipe
        endGestures()
        // Last finger up: ends a scroll still running (momentum starts there if earned).
        forward(scrollSession.fingerLifted(remaining: 0, time: now))
        let isTap = !wasGesture && !scrollSent && travel <= Tuning.tapSlop
            && now - gestureStart < Tuning.tapMaxDuration
        let isTwoFingerTap = isTap && maxFingers == 2
        if !isTwoFingerTap {
            flushPendingRightClick()
            lastTwoFingerTapEnd = -.infinity
        }
        if dragging {
            endDrag()
        } else if isTap && maxFingers == 1 {
            let count = afterTap ? min(lastClickCount + 1, 3) : 1
            click(.left, count: count)
            lastClickCount = count
            lastTapEnd = now
        } else if isTwoFingerTap {
            twoFingerTap(at: now)
        }
        if !(isTap && maxFingers == 1) { lastTapEnd = -.infinity }
        mode = .idle
        scrollSent = false
    }

    // MARK: Modes

    private func switchMode(for fingers: Int, fingersAdded: Bool) {
        let newMode: Mode
        switch fingers {
        case 1: newMode = .pointer
        case 2: newMode = .scroll
        case 3: newMode = settings.threeFingerDrag ? .threeFingerDrag : .ignored
        case 4: newMode = settings.fourFingerSwipes ? .fourFingerSwipe : .ignored
        default: newMode = .ignored
        }
        guard newMode != mode else { return }
        if mode == .scroll { forward(scrollSession.endWithoutMomentum()) }
        endGestures()
        if mode == .threeFingerDrag && dragging && newMode != .threeFingerDrag { endDrag() }
        mode = newMode
        stroke &+= 1
        cumulative = .zero
        handoverUntil = nil
        travel = fingersAdded && fingers > 1 ? 0 : travel
        pinchRuledOut = false
        pinchStartSpread = 0
        swipeOffset = .zero
        swipeAxis = nil
        if newMode == .scroll {
            scrollSent = false
            scrollSession.config = settings.scrollConfig
            scrollSession.begin()
        }
    }

    // MARK: Scroll output

    /// Sends what ScrollSession produced. Finger scrolling and momentum each get their own
    /// stroke number with a running total, as the wire protocol expects (design doc 5.4).
    /// Sends the scroll session's outputs. Consecutive moves go as one message: each carries
    /// the total since the scroll began, so only the last of a run tells the Mac anything new.
    private func forward(_ outputs: [ScrollOutput]) {
        var movePending = false
        func flushMove() {
            if movePending { sendScroll(scrollStroke, scrollTotal, .changed) }
            movePending = false
        }
        for output in outputs {
            if output.phase != .changed && output.phase != .momentumChanged { flushMove() }
            switch output.phase {
            case .began:
                stroke &+= 1
                scrollStroke = stroke
                scrollTotal = output.step
                sendScroll(scrollStroke, scrollTotal, .began)
            case .changed:
                scrollTotal += output.step
                movePending = true
            case .ended:
                sendScroll(scrollStroke, scrollTotal, .ended)
            case .momentumBegan:
                stroke &+= 1
                momentumStroke = stroke
                momentumTotal = .zero
                // The Mac glides from this velocity on its own (D16); nothing more is sent
                // unless fingers land and stop it.
                send(.scroll(ScrollMotion(stroke: momentumStroke, x: 0, y: 0, phase: .momentumBegan,
                                          velocity: output.velocity)))
                startMomentumTicks()
            case .momentumChanged:
                // Followed here only to know when the glide is over (same curve as the Mac's).
                momentumTotal += output.step
            case .momentumEnded:
                sendScroll(momentumStroke, momentumTotal, .momentumEnded)
                momentumLink?.invalidate()
                momentumLink = nil
            }
        }
        flushMove()
    }

    private func sendScroll(_ stroke: UInt32, _ total: SIMD2<Double>, _ phase: ScrollEventPhase) {
        send(.scroll(ScrollMotion(stroke: stroke, x: total.x, y: total.y, phase: phase)))
    }

    private func startMomentumTicks() {
        momentumLink?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(momentumTick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        momentumLink = link
    }

    @objc private func momentumTick(_ link: CADisplayLink) {
        // A glide that runs out on its own ends on the Mac too: no message for that.
        forward(scrollSession.tick(time: link.timestamp).filter { $0.phase != .momentumEnded })
        if !scrollSession.isMomentumActive {
            link.invalidate()
            if momentumLink === link { momentumLink = nil }
        }
    }

    // MARK: Gestures

    private var swipeKind: GestureKind { swipeAxis == .horizontal ? .spaceSwipe : .missionControlSwipe }

    /// Travel along the chosen axis as a fraction of the trackpad's size on that axis.
    private var swipeProgress: Double {
        swipeAxis == .horizontal
            ? Double(swipeOffset.x / max(bounds.width, 1))
            : Double(swipeOffset.y / max(bounds.height, 1))
    }

    private func sendGesture(_ kind: GestureKind, _ phase: GesturePhase, _ progress: Double) {
        if kind != .smartZoom { flushPendingRightClick() }
        send(.gesture(GestureEvent(kind: kind, phase: phase, progress: progress)))
    }

    /// Closes any pinch or four-finger swipe in progress (fingers lifted or count changed).
    private func endGestures() {
        switch mode {
        case .pinch:
            // The final progress, not 0: `ended` reports where the pinch finished.
            sendGesture(.magnify, .ended, pinchProgress)
        case .fourFingerSwipe where swipeAxis != nil:
            sendGesture(swipeKind, .ended, swipeProgress)
        default:
            break
        }
        swipeAxis = nil
    }

    // MARK: Pointer and buttons

    private func movePointer(by delta: CGPoint, dt: TimeInterval) {
        let speed = Double(hypot(delta.x, delta.y)) / dt
        let t = min(speed / Tuning.fullSpeed, 1)
        let curve = Tuning.minGain + (Tuning.maxGain - Tuning.minGain) * t * t * (3 - 2 * t)  // smoothstep
        // Settings: blend from constant speed (0%) to the full curve (100%), then scale.
        let blend = settings.pointerAcceleration
        let gain = settings.pointerSpeed * ((1 - blend) * Tuning.linearGain + blend * curve)
        cumulative.x += delta.x * gain
        cumulative.y += delta.y * gain
        send(.pointer(PointerMotion(stroke: stroke, x: cumulative.x, y: cumulative.y)))
    }

    private func twoFingerTap(at now: TimeInterval) {
        guard settings.smartZoom else {
            if settings.twoFingerRightClick { click(.right, count: 1) }
            return
        }
        if gestureStart - lastTwoFingerTapEnd < Tuning.smartZoomWindow {
            // The second tap: smart zoom, and the first tap's right click never happens.
            pendingRightClick?.cancel()
            pendingRightClick = nil
            lastTwoFingerTapEnd = -.infinity
            sendGesture(.smartZoom, .ended, 0)
            Haptics.tap()
            return
        }
        lastTwoFingerTapEnd = now
        guard settings.twoFingerRightClick else { return }
        // `DispatchWorkItem` is a cancellable block; `asyncAfter` runs it unless cancelled first.
        let item = DispatchWorkItem { [weak self] in
            // Fingers still down may be the second tap: their lift decides (fingersLifted).
            guard let self, self.mode == .idle else { return }
            self.flushPendingRightClick()
        }
        pendingRightClick = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Tuning.smartZoomWindow, execute: item)
    }

    /// Sends a waiting two-finger right click now.
    private func flushPendingRightClick() {
        guard let item = pendingRightClick else { return }
        pendingRightClick = nil
        item.cancel()
        click(.right, count: 1)
    }

    private func click(_ button: MouseButton, count: Int) {
        flushPendingRightClick()   // keeps the order the taps happened in
        let modifiers = clickModifiers()
        send(.button(ButtonEvent(button: button, isDown: true, clickCount: count, modifiers: modifiers)))
        send(.button(ButtonEvent(button: button, isDown: false, clickCount: count, modifiers: modifiers)))
        Haptics.tap()
    }

    /// After `dragHold`, if the same single finger is still down and hasn't moved, arm the drag.
    /// Clicks for a hold-to-drag: one more than the taps just before it, up to three.
    private var dragClickCount: Int { afterTap ? min(lastClickCount + 1, 3) : 1 }

    private func armDragAfterHold(_ id: Int) {
        let hold = afterTap ? Tuning.dragHold : Tuning.firstTouchDragHold
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in
            guard let self, self.gestureID == id, self.mode == .pointer,
                  self.maxFingers == 1, self.travel <= Tuning.tapSlop else { return }
            self.dragArmed = true
            Haptics.drag()
        }
    }

    private func beginDrag(haptic: Bool = true, clickCount: Int = 1) {
        flushPendingRightClick()
        dragging = true
        dragClicks = clickCount
        send(.button(ButtonEvent(button: .left, isDown: true, clickCount: clickCount, modifiers: clickModifiers())))
        if haptic { Haptics.drag() }
    }

    private func endDrag() {
        dragging = false
        send(.button(ButtonEvent(button: .left, isDown: false, clickCount: dragClicks)))
        dragClicks = 1
    }

    // MARK: Touch helpers

    /// Finger samples for these touches, coalesced (full touch rate), in time order. The last
    /// sample of each touch carries its phase; the ones before it are moves.
    private func updates(_ touches: Set<UITouch>, _ event: UIEvent?) -> [FingerUpdate] {
        var list: [FingerUpdate] = []
        for touch in touches {
            let key = ObjectIdentifier(touch)
            let id = touchIDs[key] ?? {
                let next = nextTouchID
                nextTouchID &+= 1
                touchIDs[key] = next
                return next
            }()
            let coalesced = touch.phase == .began ? [] : (event?.coalescedTouches(for: touch) ?? [])
            let samples = coalesced.isEmpty ? [touch] : coalesced
            for (index, sample) in samples.enumerated() {
                let point = sample.location(in: self)
                let phase: FingerPhase = index == samples.count - 1 ? Self.phase(touch.phase) : .moved
                list.append(FingerUpdate(id: id, x: point.x, y: point.y, phase: phase, time: sample.timestamp))
            }
            if touch.phase == .ended || touch.phase == .cancelled { touchIDs[key] = nil }
        }
        return list.sorted { $0.time < $1.time }
    }

    private static func phase(_ phase: UITouch.Phase) -> FingerPhase {
        switch phase {
        case .began: .began
        case .ended: .ended
        case .cancelled: .cancelled
        case .stationary: .stationary
        default: .moved
        }
    }

    private func activeTouches(_ event: UIEvent?) -> [UITouch] {
        (event?.allTouches ?? []).filter { $0.phase != .ended && $0.phase != .cancelled && $0.view === self }
    }

    /// Distance between the two fingers of a two-finger touch.
    private func spread(_ event: UIEvent?) -> CGFloat? {
        let points = activeTouches(event).map { $0.location(in: self) }
        guard points.count == 2 else { return nil }
        return hypot(points[0].x - points[1].x, points[0].y - points[1].y)
    }

    deinit {
        momentumLink?.invalidate()
    }
}

/// SwiftUI wrapper. `UIViewRepresentable` is SwiftUI's bridge for hosting a UIKit view:
/// `makeUIView` builds it once, `updateUIView` runs when SwiftUI state it reads changes.
/// Holds the touch view, inside native interactive Liquid Glass when that style is chosen.
/// Touches reach the glass only through views inside it: drawn behind the touch view (as
/// SwiftUI's `.glassEffect` was), it never saw one and stayed still.
final class TrackpadHost: UIView {
    let trackpad = TrackpadView()
    private var glassView: UIVisualEffectView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        place(trackpad, in: self)
        trackpad.addGestureRecognizer(TouchClaim())
    }

    /// Inside a scroll view (the Settings previews): touches reach the trackpad at once, not
    /// after the scroll view's short wait to see whether they're a scroll.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        var view = superview
        while let current = view {
            if let scroll = current as? UIScrollView { scroll.delaysContentTouches = false }
            view = current.superview
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var clearGlass = false

    /// `clear`: Apple's clear glass, for a textured appearance. The regular glass blurred
    /// Silk's and Contours' fine lines away; the clear one lets them show through.
    func setGlass(_ on: Bool, clear: Bool, corner: CGFloat) {
        if on, let glassView, clear != clearGlass {
            clearGlass = clear
            glassView.effect = Self.effect(clear: clear)
            return
        }
        guard on != (glassView != nil) else { return }
        clearGlass = clear
        trackpad.removeFromSuperview()
        glassView?.removeFromSuperview()
        glassView = nil
        if on {
            let glass = UIVisualEffectView(effect: Self.effect(clear: clear))
            glass.cornerConfiguration = .uniformCorners(radius: .fixed(corner))
            place(glass, in: self)
            place(trackpad, in: glass.contentView)
            glassView = glass
        } else {
            place(trackpad, in: self)
        }
    }

    private static func effect(clear: Bool) -> UIGlassEffect {
        let effect = UIGlassEffect(style: clear ? .clear : .regular)
        effect.isInteractive = true
        return effect
    }

    private func place(_ view: UIView, in parent: UIView) {
        view.frame = parent.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        parent.addSubview(view)
    }
}

/// Keeps the views around the trackpad from taking its touches (the Settings previews): their
/// gestures (scrolling, a sheet's swipe down, the swipe back) must wait for this to fail, and
/// it never does while fingers are on the trackpad. It recognizes on touch-down but cancels
/// and delays nothing, so the trackpad gets every touch as usual. Those gestures still work
/// from anywhere outside the trackpad.
private final class TouchClaim: UIGestureRecognizer, UIGestureRecognizerDelegate {
    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .possible { state = .began }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        finishIfLifted(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        finishIfLifted(event)
    }

    private func finishIfLifted(_ event: UIEvent) {
        let stillDown = event.allTouches?.contains { $0.view === view && $0.phase != .ended && $0.phase != .cancelled } ?? false
        if !stillDown { state = .ended }
    }

    // Every gesture of a view outside the trackpad waits for this: the scroll view, but also
    // a sheet's swipe down to dismiss and the navigation's swipe back, which took vertical and
    // sideways drags on the Settings previews. Gestures inside the trackpad (its glass) run
    // alongside it.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        !isInside(other)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        isInside(other)
    }

    private func isInside(_ other: UIGestureRecognizer) -> Bool {
        guard let mine = view, let theirs = other.view else { return false }
        return theirs.isDescendant(of: mine) || mine.isDescendant(of: theirs) && theirs is UIVisualEffectView
    }
}

struct TrackpadSurface: UIViewRepresentable {
    var clickModifiers: () -> KeyModifiers = { [] }
    var onTouch: () -> Void = {}
    /// The look's physics, fed every touch (`TrackpadVisual` draws it).
    var feel: SurfaceFeel?
    /// The soft dot under each finger; off when the gel shows the fingers itself.
    var showsDots = true
    /// Native interactive Liquid Glass around the touch view; `clearGlass` for a textured
    /// appearance under it.
    var glass = false
    var clearGlass = false
    var onFingerCount: ((Int) -> Void)? = nil
    var corner: CGFloat = 34
    let send: (Message) -> Void

    func makeUIView(context: Context) -> TrackpadHost {
        let host = TrackpadHost()
        updateUIView(host, context: context)
        return host
    }

    func updateUIView(_ host: TrackpadHost, context: Context) {
        host.setGlass(glass, clear: clearGlass, corner: corner)
        let view = host.trackpad
        view.send = send
        view.clickModifiers = clickModifiers
        view.onTouch = onTouch
        view.feel = feel
        view.showsDots = showsDots
        view.onFingerCount = onFingerCount
    }
}
