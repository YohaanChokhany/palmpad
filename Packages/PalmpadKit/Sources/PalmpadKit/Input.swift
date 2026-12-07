import Foundation

/// Pointer motion as a running total since the stroke began (design doc 5.4).
///
/// A stroke is one continuous gesture (finger down to finger up); the phone numbers them
/// in increasing order. `x`, `y` are the summed, already-accelerated displacement in Mac
/// points since the stroke started.
public struct PointerMotion: Codable, Equatable, Sendable {
    public var stroke: UInt32
    public var x: Double
    public var y: Double

    public init(stroke: UInt32, x: Double, y: Double) {
        self.stroke = stroke
        self.x = x
        self.y = y
    }
}

public enum MouseButton: String, Codable, Sendable {
    case left, right
}

/// A button press or release. `clickCount` becomes the click state macOS uses to tell a
/// double click (2) or triple click (3) from a single one; the phone decides it.
/// `modifiers` are the key-bar modifiers latched on the phone (Command-click, Option-drag);
/// on a press they stay in force until the matching release.
public struct ButtonEvent: Codable, Equatable, Sendable {
    public var button: MouseButton
    public var isDown: Bool
    public var clickCount: Int
    public var modifiers: KeyModifiers

    public init(button: MouseButton, isDown: Bool, clickCount: Int = 1, modifiers: KeyModifiers = []) {
        self.button = button
        self.isDown = isDown
        self.clickCount = clickCount
        self.modifiers = modifiers
    }
}

/// Matches the two scroll phase fields a real trackpad sets: the finger phase while
/// touching, then the momentum phase after lift-off. Apps use them for rubber-banding and
/// to tell a flick from a drag. (Not named `ScrollPhase`: SwiftUI has one, and the module
/// name can't disambiguate because the `PalmpadKit` enum shadows it.)
public enum ScrollEventPhase: String, Codable, Sendable {
    case began, changed, ended
    case momentumBegan, momentumChanged, momentumEnded
}

/// Scroll as a running total since the stroke began, like `PointerMotion`. Finger
/// scrolling and the momentum that follows are separate strokes.
///
/// Momentum (protocol 12, D16): the phone sends `momentumBegan` with the flick's velocity
/// and the Mac glides on its own (`MomentumGlide`), so the glide is as smooth as the Mac's
/// display whatever the connection does. `momentumEnded` from the phone stops it early
/// (fingers landed); one for a glide already finished is ignored.
public struct ScrollMotion: Codable, Equatable, Sendable {
    public var stroke: UInt32
    public var x: Double
    public var y: Double
    public var phase: ScrollEventPhase
    /// On `momentumBegan`: Mac points per second, before natural scrolling.
    public var velocityX: Double?
    public var velocityY: Double?

    public init(stroke: UInt32, x: Double, y: Double, phase: ScrollEventPhase,
                velocity: SIMD2<Double>? = nil) {
        self.stroke = stroke
        self.x = x
        self.y = y
        self.phase = phase
        velocityX = velocity?.x
        velocityY = velocity?.y
    }

    public var velocity: SIMD2<Double>? {
        guard let velocityX, let velocityY else { return nil }
        return SIMD2(velocityX, velocityY)
    }
}

/// Which way a scroll goes on the Mac (rewritten 2026-11-28, measured, not assumed).
///
/// Scroll messages carry the fingers' own motion, in points with y down. A posted scroll
/// event's wheel values move the content the same way on both axes: positive vertical moves
/// the content down, positive horizontal moves it right. (Measured in an `NSScrollView`: +30
/// on either wheel moved the view's origin by -90, i.e. content down or right.) So with
/// natural scrolling, where content follows the fingers, both wheels take the finger
/// motion as it is; without it, both are negated. The old helper negated horizontal only,
/// so sideways scrolling ran backwards.
public enum ScrollWheel {
    /// Wheel values (vertical, horizontal) for finger motion (dx, dy).
    public static func values(fingerX dx: Double, fingerY dy: Double, natural: Bool) -> (vertical: Double, horizontal: Double) {
        let sign = natural ? 1.0 : -1.0
        return (vertical: sign * dy, horizontal: sign * dx)
    }
}

/// Turns cumulative totals back into per-event deltas on the Mac (design doc 5.4).
///
/// For a newer sample it returns $S_k - \hat{S}$ and remembers $S_k$. Samples older than the
/// last applied one (by envelope sequence number), or from an earlier stroke, return nil,
/// so a late or duplicated packet can never move the pointer twice. A lost sample only
/// delays movement until the next one arrives.
public struct CumulativeMotionDecoder: Sendable {
    private var stroke: UInt32?
    private var lastSeq: UInt64 = 0
    private var appliedX = 0.0
    private var appliedY = 0.0

    public init() {}

    /// Forget all history. Required for every new connection: the phone's sequence numbers
    /// and stroke numbers start again from zero, and the old high-water marks would make
    /// every new sample look stale.
    public mutating func reset() {
        self = CumulativeMotionDecoder()
    }

    public mutating func delta(stroke: UInt32, seq: UInt64, x: Double, y: Double) -> (dx: Double, dy: Double)? {
        guard seq > lastSeq else { return nil }
        if let current = self.stroke {
            if stroke < current { return nil }  // straggler from a finished stroke
            if stroke > current { appliedX = 0; appliedY = 0 }
        } else {
            appliedX = 0; appliedY = 0
        }
        self.stroke = stroke
        lastSeq = seq
        defer { appliedX = x; appliedY = y }
        return (x - appliedX, y - appliedY)
    }
}

/// Drops motion samples that a newer one in the same batch makes redundant.
///
/// Pointer and scroll samples carry the running total since touch-down (design doc 5.4), so
/// when several arrive in one network read (the link stalled, or the receiver fell behind),
/// applying only the newest gives the same final position with a fraction of the work, and
/// the receiver catches up at once instead of replaying the backlog. Only a sample directly
/// followed by another of the same kind and stroke is dropped, so clicks, phase changes and
/// anything else keep their place in the stream.
public enum MotionCoalescing {
    public static func latest(_ batch: [Envelope]) -> [Envelope] {
        guard batch.count > 1 else { return batch }
        var kept: [Envelope] = []
        kept.reserveCapacity(batch.count)
        for (index, envelope) in batch.enumerated() {
            if index + 1 < batch.count, supersedes(batch[index + 1].message, envelope.message) { continue }
            kept.append(envelope)
        }
        return kept
    }

    private static func supersedes(_ next: Message, _ current: Message) -> Bool {
        switch (current, next) {
        case let (.pointer(a), .pointer(b)):
            return a.stroke == b.stroke
        case let (.scroll(a), .scroll(b)):
            return a.stroke == b.stroke && a.phase == .changed && b.phase == .changed
        default:
            return false
        }
    }
}
