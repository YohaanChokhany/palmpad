import ApplicationServices
import CoreGraphics
import Foundation
import os
import PalmpadKit

/// Posts pointer, button and scroll events with `CGEvent`.
///
/// Needs the Accessibility permission; without it `post` silently does nothing.
/// Not thread-safe: call it only from the server queue, which its momentum timer also uses.
final class InputInjector {
    private let queue: DispatchQueue
    private let source = CGEventSource(stateID: .hidSystemState)
    private var pointerDecoder = CumulativeMotionDecoder()
    private var scrollDecoder = CumulativeMotionDecoder()
    private var buttonsDown: Set<MouseButton> = []
    /// Modifier flags from the press that started the current click or drag, kept on every
    /// event until release so a Command-drag stays a Command-drag.
    private var heldFlags: CGEventFlags = []
    /// Scroll events carry whole pixels; the fractions are carried to the next event.
    private var scrollRemainderX = 0.0
    private var scrollRemainderY = 0.0
    /// The glide after a flick, run here rather than streamed from the phone (D16), and the
    /// stroke it belongs to.
    private var glide: MomentumGlide?
    private var glideStroke: UInt32 = 0
    private var glideTimer: DispatchSourceTimer?
    private var glideLastTick: UInt64 = 0
    /// 120 Hz, as fast as a ProMotion display; the glide's step scales with real elapsed time.
    private static let glideInterval: DispatchTimeInterval = .nanoseconds(1_000_000_000 / 120)

    init(queue: DispatchQueue) {
        self.queue = queue
    }

    // MARK: - Accessibility

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system "would like to control this computer" prompt if not yet granted.
    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    // MARK: - Events

    func pointer(_ motion: PointerMotion, seq: UInt64) {
        guard let (dx, dy) = pointerDecoder.delta(stroke: motion.stroke, seq: seq, x: motion.x, y: motion.y),
              dx != 0 || dy != 0 else { return }
        let current = currentLocation()
        let target = clampToDisplays(CGPoint(x: current.x + dx, y: current.y + dy), from: current)

        let (type, button): (CGEventType, CGMouseButton) =
            buttonsDown.contains(.left) ? (.leftMouseDragged, .left)
            : buttonsDown.contains(.right) ? (.rightMouseDragged, .right)
            : (.mouseMoved, .left)
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: target, mouseButton: button) else { return }
        // Relative deltas too, for apps that read them instead of positions (games, 3D views).
        event.flags = heldFlags
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(dx.rounded()))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(dy.rounded()))
        event.post(tap: .cghidEventTap)
    }

    func button(_ press: ButtonEvent) {
        let type: CGEventType
        switch (press.button, press.isDown) {
        case (.left, true): type = .leftMouseDown
        case (.left, false): type = .leftMouseUp
        case (.right, true): type = .rightMouseDown
        case (.right, false): type = .rightMouseUp
        }
        if press.isDown {
            buttonsDown.insert(press.button)
            heldFlags = press.modifiers.eventFlags
        } else {
            buttonsDown.remove(press.button)
        }
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: currentLocation(),
                                  mouseButton: press.button == .left ? .left : .right) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, press.clickCount)))
        event.flags = press.isDown ? heldFlags : press.modifiers.eventFlags
        event.post(tap: .cghidEventTap)
        if !press.isDown, buttonsDown.isEmpty { heldFlags = [] }
    }

    func scroll(_ motion: ScrollMotion, seq: UInt64) {
        guard let (dx, dy) = scrollDecoder.delta(stroke: motion.stroke, seq: seq, x: motion.x, y: motion.y) else {
            return
        }
        switch motion.phase {
        case .began:
            // Fingers on the trackpad again: a glide still running stops, as on a Mac.
            stopGlide()
        case .momentumBegan:
            stopGlide()
            postScroll(dx: 0, dy: 0, phase: .momentumBegan)
            if let velocity = motion.velocity { startGlide(velocity, stroke: motion.stroke) }
            return
        case .momentumEnded:
            // The phone stopped it (fingers landed). For a glide already over, nothing to do.
            if glide != nil, glideStroke == motion.stroke { stopGlide() }
            return
        case .momentumChanged:
            // Phones before protocol 12 streamed the glide; it now runs here.
            return
        default:
            break
        }
        postScroll(dx: dx, dy: dy, phase: motion.phase)
    }

    private func startGlide(_ velocity: SIMD2<Double>, stroke: UInt32) {
        glide = MomentumGlide(velocity: velocity)
        glideStroke = stroke
        glideLastTick = DispatchTime.now().uptimeNanoseconds
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.glideInterval, repeating: Self.glideInterval, leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in self?.glideTick() }
        timer.resume()
        glideTimer = timer
    }

    private func glideTick() {
        guard var glide else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let milliseconds = Double(now - glideLastTick) / 1_000_000
        glideLastTick = now
        guard let step = glide.advance(milliseconds: milliseconds) else {
            stopGlide()
            return
        }
        self.glide = glide
        postScroll(dx: step.x, dy: step.y, phase: .momentumChanged)
    }

    /// Ends a running glide with the momentum-ended event apps expect.
    private func stopGlide() {
        guard glide != nil else { return }
        glide = nil
        glideTimer?.cancel()
        glideTimer = nil
        postScroll(dx: 0, dy: 0, phase: .momentumEnded)
    }

    /// One scroll event, `dx`/`dy` in the phone's direction (Mac points).
    private func postScroll(dx: Double, dy: Double, phase: ScrollEventPhase) {
        // Always natural here: the phone sends the fingers' motion already reversed when its
        // setting is Classic. Reading the Mac's "Natural scrolling" setting made vertical
        // scrolling flip between builds (2026-11-28), so the Mac's setting plays no part.
        let natural = true
        let wheel = ScrollWheel.values(fingerX: dx, fingerY: dy, natural: natural)
        let totalX = wheel.horizontal + scrollRemainderX
        let totalY = wheel.vertical + scrollRemainderY
        let wholeX = totalX.rounded(.towardZero), wholeY = totalY.rounded(.towardZero)
        scrollRemainderX = totalX - wholeX
        scrollRemainderY = totalY - wholeY

        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(wholeY), wheel2: Int32(wholeX), wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        let (scrollPhase, momentumPhase) = Self.phaseFields(phase)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
        event.post(tap: .cghidEventTap)
        // Direction diagnosis (2026-11-28): what came in and what went out, per event.
        Self.scrollLog.debug("""
            \(phase.rawValue, privacy: .public) finger \(String(format: "%.1f,%.1f", dx, dy), privacy: .public) \
            natural \(natural, privacy: .public) wheel v\(Int32(wholeY), privacy: .public) h\(Int32(wholeX), privacy: .public)
            """)

        if phase == .ended || phase == .momentumEnded {
            scrollRemainderX = 0
            scrollRemainderY = 0
        }
    }

    /// Called when a phone connects: its sequence and stroke numbers start from zero again.
    func resetMotionState() {
        stopGlide()
        pointerDecoder.reset()
        scrollDecoder.reset()
        scrollRemainderX = 0
        scrollRemainderY = 0
    }

    /// Releases any held button. Called when a phone disconnects mid-drag, so a dropped
    /// connection can't leave the Mac with the mouse button stuck down.
    func releaseAll() {
        stopGlide()
        for button in buttonsDown {
            self.button(ButtonEvent(button: button, isDown: false))
        }
        buttonsDown.removeAll()
    }

    // MARK: - Helpers

    /// (scroll phase, momentum phase) values a hardware trackpad would set.
    /// Scroll phase: 1 began, 2 changed, 4 ended. Momentum phase: 1 begin, 2 continue, 3 end.
    private static func phaseFields(_ phase: ScrollEventPhase) -> (Int64, Int64) {
        switch phase {
        case .began: return (1, 0)
        case .changed: return (2, 0)
        case .ended: return (4, 0)
        case .momentumBegan: return (0, 1)
        case .momentumChanged: return (0, 2)
        case .momentumEnded: return (0, 3)
        }
    }

    private static let scrollLog = Logger.helper("scroll")

    private func currentLocation() -> CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    /// Keeps the pointer on a display. If the target falls in a gap between displays,
    /// it is clamped to the display the pointer was on.
    private func clampToDisplays(_ point: CGPoint, from current: CGPoint) -> CGPoint {
        let displays = Self.displayBounds()
        if displays.contains(where: { $0.contains(point) }) { return point }
        let home = displays.first(where: { $0.contains(current) }) ?? displays.first ?? .zero
        return CGPoint(
            x: min(max(point.x, home.minX), home.maxX - 1),
            y: min(max(point.y, home.minY), home.maxY - 1)
        )
    }

    private static func displayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }
}
