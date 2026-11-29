import Foundation

/// Multi-finger gestures (design doc 5.3). The phone reports what the fingers are doing;
/// the helper decides how to perform it: keyboard shortcuts in M3a, private gesture
/// events in M3b, falling back to shortcuts when those fail.
public enum GestureKind: String, Codable, Sendable {
    /// Four fingers left or right: switch Space or full-screen app.
    case spaceSwipe
    /// Four fingers up (Mission Control) or down (App Exposé).
    case missionControlSwipe
    /// Two-finger pinch: zoom.
    case magnify
    /// Two-finger double-tap: smart zoom (Safari, Preview, Maps). Discrete: one event with
    /// phase `ended` and progress 0.
    case smartZoom
}

public enum GesturePhase: String, Codable, Sendable {
    case began, changed, ended, cancelled
}

/// A gesture update. `progress` is cumulative since `began`, like pointer motion (5.4):
/// - `spaceSwipe`: horizontal finger travel as a fraction of the trackpad's width;
///   negative is leftward (which moves to the Space on the right, as on a Mac).
/// - `missionControlSwipe`: vertical travel as a fraction of the height; negative is up.
/// - `magnify`: finger spread divided by the spread at `began`, minus 1 (0.5 = 50% wider).
public struct GestureEvent: Codable, Equatable, Sendable {
    public var kind: GestureKind
    public var phase: GesturePhase
    public var progress: Double

    public init(kind: GestureKind, phase: GesturePhase, progress: Double) {
        self.kind = kind
        self.phase = phase
        self.progress = progress
    }
}

/// Turns a gesture stream into discrete steps, the way a shortcut fallback needs them.
///
/// A swipe fires once when its progress first passes `threshold` in either direction. A
/// magnify fires one step each time progress moves a full `magnifyStep` away from the last
/// step, the same distance in and out, so relaxing the fingers slightly doesn't undo a
/// zoom. The `ended` event never steps: fingers lifting is not a pinch.
public struct GestureStepper: Sendable {
    public enum Step: Equatable, Sendable {
        case left, right, up, down, zoomIn, zoomOut
    }

    public static let swipeThreshold = 0.12
    public static let magnifyStep = 0.2

    private var fired = false
    private var magnifyBase = 0.0

    public init() {}

    public mutating func steps(for event: GestureEvent) -> [Step] {
        if event.phase == .began {
            fired = false
            magnifyBase = 0
        }
        switch event.kind {
        case .spaceSwipe, .missionControlSwipe:
            guard !fired, abs(event.progress) >= Self.swipeThreshold, event.phase != .cancelled else { return [] }
            fired = true
            if event.kind == .spaceSwipe {
                // Fingers moving left reveal the Space to the right.
                return [event.progress < 0 ? .right : .left]
            }
            return [event.progress < 0 ? .up : .down]
        case .magnify:
            guard event.phase == .began || event.phase == .changed else { return [] }
            var steps: [Step] = []
            while event.progress - magnifyBase >= Self.magnifyStep {
                magnifyBase += Self.magnifyStep
                steps.append(.zoomIn)
            }
            while magnifyBase - event.progress >= Self.magnifyStep {
                magnifyBase -= Self.magnifyStep
                steps.append(.zoomOut)
            }
            return steps
        case .smartZoom:
            return []   // no keyboard shortcut does this; the helper performs it natively or not at all
        }
    }
}
