import Testing
@testable import PalmpadKit

/// Lift-off cases hit on a real phone (2026-11-27). Steps are at 120 Hz;
/// negative y is a flick "up". Finger travel equals |step| here (gain 1) for simplicity.
struct ScrollTrackerTests {
    private let frame = 1.0 / 120

    /// Feeds `steps` one per frame starting at `start`; returns what was sent and the end time.
    private func feed(_ tracker: inout ScrollTracker, _ steps: [SIMD2<Double>], from start: Double) -> ([SIMD2<Double>], Double) {
        var sent: [SIMD2<Double>] = []
        var time = start
        for step in steps {
            time += frame
            let travel = (step * step).sum().squareRoot()
            if let out = tracker.add(step: step, fingerTravel: travel, time: time, dt: frame) { sent.append(out) }
        }
        return (sent, time)
    }

    @Test func flickKeepsItsDirection() {
        var tracker = ScrollTracker()
        let (_, end) = feed(&tracker, Array(repeating: [0, -12], count: 10), from: 0)
        let v = tracker.momentumVelocity(at: end)
        #expect(v.y < -1000)   // 12 points per 8.3 ms upward = 1440 pt/s
    }

    /// Regression: a recoil at lift-off launched momentum backwards.
    @Test func recoilIsDroppedAndMomentumContinuesForward() {
        var tracker = ScrollTracker()
        var (_, time) = feed(&tracker, Array(repeating: [0, -12], count: 10), from: 0)
        let (sent, end) = feed(&tracker, [[0, 5], [0, 6], [0, 5]], from: time)   // 16 pt back, under the hold
        time = end
        #expect(sent.isEmpty)
        #expect(tracker.momentumVelocity(at: time).y < 0)
    }

    /// Regression: fingers slow down, then recoil after more than 50 ms. A speed-based filter
    /// had switched off by then and let the recoil set the momentum.
    @Test func lateRecoilAfterSlowdownGivesNoBackwardMomentum() {
        var tracker = ScrollTracker()
        var (_, time) = feed(&tracker, Array(repeating: [0, -12], count: 10), from: 0)
        time += 0.07   // fingers pause
        let (sent, end) = feed(&tracker, [[0, 4], [0, 4], [0, 4]], from: time)
        #expect(sent.isEmpty)
        #expect(tracker.momentumVelocity(at: end) == .zero)
    }

    @Test func deliberateReversalGoesThroughWithItsRealSpeed() {
        var tracker = ScrollTracker()
        var (_, time) = feed(&tracker, Array(repeating: [0, -10], count: 10), from: 0)
        let (sent, end) = feed(&tracker, Array(repeating: [0, 8], count: 6), from: time)   // 48 pt back
        time = end
        #expect(sent.first == [0, 24])            // 3 held steps released together once past 20
        #expect(sent.count == 4)
        let v = tracker.momentumVelocity(at: time)
        #expect(v.y > 900 && v.y < 1000)          // 8 pt per frame = 960 pt/s, not inflated
    }

    @Test func restingBeforeLiftGivesNoMomentum() {
        var tracker = ScrollTracker()
        let (_, end) = feed(&tracker, Array(repeating: [0, -12], count: 10), from: 0)
        #expect(tracker.momentumVelocity(at: end + 0.06) == .zero)
    }
}
