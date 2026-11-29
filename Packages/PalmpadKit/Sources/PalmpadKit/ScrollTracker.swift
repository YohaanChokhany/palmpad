import Foundation

/// Decides what of a two-finger scroll to send, and what momentum to give it at lift-off.
///
/// Fingers leaving the glass wobble: at the end of a flick they slow down and often recoil
/// a few millimetres before contact ends. Sent as is, the recoil scrolls backwards and, being
/// the latest motion, sets the momentum direction too. Rules:
///
/// 1. Motion against the stroke's direction so far (the *segment*) is held back until it has
///    covered `reversalHold` of finger travel. Then it is a deliberate reversal: the held
///    motion is released and a new segment starts. If the fingers lift first, it is dropped.
///    "Against" is judged by direction, never by current speed, because the speed has
///    already dropped by the time the recoil comes.
/// 2. Momentum uses the velocity over the last `velocityWindow`, measured as distance over
///    the real time each step took, and only if it continues the segment's direction.
/// 3. Fingers that rested for `restBeforeLift` before lifting get no momentum.
///
/// Vectors are `SIMD2<Double>`: Swift's built-in two-lane vector, so `a + b`, `a * 2`
/// work element-wise.
public struct ScrollTracker: Sendable {
    public static let reversalHold = 20.0          // finger travel, phone points (~3 mm)
    public static let velocityWindow = 0.1         // seconds
    public static let restBeforeLift = 0.05        // seconds

    private var samples: [(time: Double, step: SIMD2<Double>, duration: Double)] = []
    private var held = SIMD2<Double>.zero
    private var heldTravel = 0.0
    private var heldSince: Double?
    /// Net output since the stroke began or last genuinely reversed.
    public private(set) var segment = SIMD2<Double>.zero

    public init() {}

    public mutating func reset() {
        self = ScrollTracker()
    }

    /// Feeds one scroll step. `step` is the output (after gain); `fingerTravel` is the finger
    /// distance that produced it, in phone points; `dt` is how long it took. Returns what to
    /// send now, or nil while a possible recoil is being held back.
    public mutating func add(step: SIMD2<Double>, fingerTravel: Double, time: Double, dt: Double) -> SIMD2<Double>? {
        var output = step
        var duration = dt
        if segment != .zero, Self.dot(step, segment) < 0 {
            held += step
            heldTravel += fingerTravel
            if heldSince == nil { heldSince = time - dt }
            guard heldTravel > Self.reversalHold else { return nil }
            // A deliberate reversal: release it with the real time it took.
            output = held
            duration = time - (heldSince ?? (time - dt))
            samples.removeAll()
            segment = .zero
        }
        held = .zero
        heldTravel = 0
        heldSince = nil
        segment += output
        samples.append((time, output, max(duration, 0)))
        samples.removeAll { time - $0.time > Self.velocityWindow }
        return output
    }

    /// Recent velocity in output points per second; zero if the fingers have been still.
    public func velocity(at time: Double) -> SIMD2<Double> {
        let recent = samples.filter { time - $0.time <= Self.velocityWindow }
        guard let last = recent.last, time - last.time <= Self.restBeforeLift else { return .zero }
        let duration = max(recent.reduce(0) { $0 + $1.duration }, 1.0 / 240)
        let distance = recent.reduce(SIMD2<Double>.zero) { $0 + $1.step }
        return distance / duration
    }

    /// The velocity momentum should start with: `velocity`, but zero if it opposes the segment.
    public func momentumVelocity(at time: Double) -> SIMD2<Double> {
        let v = velocity(at: time)
        return Self.dot(v, segment) > 0 ? v : .zero
    }

    private static func dot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        (a * b).sum()
    }
}
