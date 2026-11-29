import Foundation

// The two-finger scroll pipeline, free of UIKit so tests can replay real recorded touches
// through it (Tests/PalmpadKitTests/Fixtures). The phone's trackpad view feeds it touch
// samples and sends what it returns.

// MARK: - Finger motion

public enum FingerPhase: String, Codable, Sendable {
    case began, moved, stationary, ended, cancelled
}

/// One finger sample (a coalesced touch on the phone).
public struct FingerUpdate: Sendable {
    public var id: Int
    public var x: Double
    public var y: Double
    public var phase: FingerPhase
    public var time: Double

    public init(id: Int, x: Double, y: Double, phase: FingerPhase, time: Double) {
        self.id = id
        self.x = x
        self.y = y
        self.phase = phase
        self.time = time
    }
}

/// How the centre of the fingers moves, built from each finger's own movement: each finger
/// contributes 1/N of its motion, and a finger joining or leaving moves nothing.
///
/// Don't go back to differencing the midpoint of the fingers that are down: when one lifts,
/// the midpoint jumps to the other finger, usually against the flick, and momentum launched
/// backwards (17 of 26 recordings; `RecordedScrollAuditTests` proves it).
public struct FingerMotion: Sendable {
    private var positions: [Int: SIMD2<Double>] = [:]

    public init() {}

    public var count: Int { positions.count }

    /// Applies one sample; returns how far it moved the centre of the fingers.
    public mutating func apply(_ update: FingerUpdate) -> SIMD2<Double> {
        let point = SIMD2(update.x, update.y)
        switch update.phase {
        case .began:
            positions[update.id] = point
            return .zero
        case .moved, .stationary, .ended, .cancelled:
            guard let previous = positions[update.id] else { return .zero }
            let share = (point - previous) / Double(positions.count)
            if update.phase == .ended || update.phase == .cancelled {
                positions[update.id] = nil
            } else {
                positions[update.id] = point
            }
            return share
        }
    }

    public mutating func reset() {
        positions = [:]
    }
}

// MARK: - Scroll session

public struct ScrollConfig: Sendable {
    public var speed = 1.0                  // Settings, Scrolling, Speed
    public var acceleration = 1.0           // Settings, Scrolling, Acceleration (0...1)
    public var reversed = false             // Settings, Scrolling, Direction
    /// Flips sideways scrolling only, on top of `reversed`: set when the phone's Horizontal
    /// direction differs from its Vertical one (for tools like LinearMouse that flip one axis).
    public var reversedHorizontal = false
    public var momentum = true              // Settings, Scrolling, Momentum

    public var gain = 0.6                   // Mac points per phone point at slow speed
    public var accelerationMax = 2.0        // extra gain at full speed
    public var fullSpeed = 1500.0           // phone points per second for full acceleration
    public var slop = 8.0                   // phone points before a two-finger touch scrolls
    public var momentumMinSpeed = 150.0     // Mac points per second
    public var momentumStopSpeed = 15.0
    public var momentumDecayPerMs = 0.997

    public init() {}
}

public struct ScrollOutput: Equatable, Sendable {
    public var step: SIMD2<Double>          // Mac points, this event only
    public var phase: ScrollEventPhase
    /// On `momentumBegan`: the flick's velocity (Mac points per second), for the Mac to glide
    /// from (D16).
    public var velocity: SIMD2<Double>?

    public init(step: SIMD2<Double>, phase: ScrollEventPhase, velocity: SIMD2<Double>? = nil) {
        self.step = step
        self.phase = phase
        self.velocity = velocity
    }
}

/// The glide after a flick: the velocity decays exponentially with time until it falls
/// below the stop speed. One curve for both sides: the phone's `ScrollSession` and, since
/// D16, the helper, which runs the glide itself so a jittery connection can't make it
/// stutter.
public struct MomentumGlide: Sendable {
    public private(set) var velocity: SIMD2<Double>
    private let decayPerMs: Double
    private let stopSpeed: Double

    public init(velocity: SIMD2<Double>, config: ScrollConfig = ScrollConfig()) {
        self.velocity = velocity
        decayPerMs = config.momentumDecayPerMs
        stopSpeed = config.momentumStopSpeed
    }

    /// Advances by `milliseconds`: the step to scroll (Mac points), or nil once it has stopped.
    public mutating func advance(milliseconds: Double) -> SIMD2<Double>? {
        velocity *= pow(decayPerMs, max(milliseconds, 0))
        guard velocity.length >= stopSpeed else { return nil }
        return velocity * (max(milliseconds, 0) / 1000)
    }
}

/// One two-finger scroll and the momentum after it. Feed it centre-of-fingers motion from
/// `FingerMotion`, finger counts, and display ticks; it returns scroll events to send.
public struct ScrollSession: Sendable {
    public var config: ScrollConfig
    private var tracker = ScrollTracker()
    private var travel = 0.0
    /// Finger travel over the last 30 ms, for acceleration. Per-sample speed is unusable:
    /// two fingers' samples can arrive a fraction of a millisecond apart.
    private var recentTravel: [(time: Double, distance: Double)] = []
    private var scrolling = false
    private var glide: MomentumGlide?
    private var momentumLastTime = 0.0

    public init(config: ScrollConfig = ScrollConfig()) {
        self.config = config
    }

    public var isMomentumActive: Bool { glide != nil }

    /// Two or more fingers are down and a scroll may start.
    public mutating func begin() {
        tracker.reset()
        travel = 0
        recentTravel = []
        scrolling = false
    }

    /// Fingers landed. Two or more stop any momentum (a new scroll or gesture is starting);
    /// one does not, so moving the pointer doesn't end a flick.
    public mutating func fingersLanded(count: Int) -> [ScrollOutput] {
        count >= 2 ? stopMomentum() : []
    }

    /// Centre-of-fingers motion `delta` (phone points) over `dt` seconds.
    public mutating func move(_ delta: SIMD2<Double>, time: Double, dt: Double) -> [ScrollOutput] {
        let fingerTravel = delta.length
        travel += fingerTravel
        guard travel > config.slop else { return [] }

        recentTravel.append((time, fingerTravel))
        recentTravel.removeAll { time - $0.time > 0.03 }
        let span = max(time - (recentTravel.first?.time ?? time) + dt, 1.0 / 120)
        let speed = recentTravel.reduce(0) { $0 + $1.distance } / span
        let t = min(speed / config.fullSpeed, 1)
        let acceleration = 1 + config.acceleration * config.accelerationMax * t * t * (3 - 2 * t)
        let gain = config.gain * config.speed * acceleration * (config.reversed ? -1 : 1)
        let axes = SIMD2<Double>(config.reversedHorizontal ? -1 : 1, 1)
        guard let step = tracker.add(step: delta * gain * axes, fingerTravel: fingerTravel, time: time, dt: dt) else {
            return []
        }
        let phase: ScrollEventPhase = scrolling ? .changed : .began
        scrolling = true
        return [ScrollOutput(step: step, phase: phase)]
    }

    /// A finger lifted; `remaining` are still down. The scroll ends at the first lift and
    /// momentum starts then if the scroll earned it, whether or not the other finger follows:
    /// a finger left behind moves the pointer while the page coasts, as on a Mac trackpad.
    /// (Two fingers lift at most 17 ms apart in the recordings, so the velocity is the same.)
    public mutating func fingerLifted(remaining: Int, time: Double) -> [ScrollOutput] {
        guard scrolling else { return [] }
        let velocity = tracker.momentumVelocity(at: time)
        scrolling = false
        tracker.reset()
        return [ScrollOutput(step: .zero, phase: .ended)] + startMomentum(velocity, at: time)
    }

    /// The scroll stops without momentum (e.g. a third finger landed, starting a drag).
    public mutating func endWithoutMomentum() -> [ScrollOutput] {
        guard scrolling else { return [] }
        scrolling = false
        tracker.reset()
        return [ScrollOutput(step: .zero, phase: .ended)]
    }

    /// Advances momentum to `time` (call once per display frame).
    public mutating func tick(time: Double) -> [ScrollOutput] {
        guard var glide else { return [] }
        let dtMs = max((time - momentumLastTime) * 1000, 0)
        momentumLastTime = time
        guard let step = glide.advance(milliseconds: dtMs) else { return stopMomentum() }
        self.glide = glide
        return [ScrollOutput(step: step, phase: .momentumChanged)]
    }

    private mutating func startMomentum(_ velocity: SIMD2<Double>, at time: Double) -> [ScrollOutput] {
        guard config.momentum, velocity.length > config.momentumMinSpeed else { return [] }
        glide = MomentumGlide(velocity: velocity, config: config)
        momentumLastTime = time
        return [ScrollOutput(step: .zero, phase: .momentumBegan, velocity: velocity)]
    }

    private mutating func stopMomentum() -> [ScrollOutput] {
        guard glide != nil else { return [] }
        glide = nil
        return [ScrollOutput(step: .zero, phase: .momentumEnded)]
    }
}

extension SIMD2 where Scalar == Double {
    var length: Double { (self * self).sum().squareRoot() }
}
