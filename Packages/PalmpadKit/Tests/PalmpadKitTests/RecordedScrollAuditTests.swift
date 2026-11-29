import Foundation
import Testing
@testable import PalmpadKit

/// Checks on the replay harness itself: that it exercises the recordings, and that it
/// catches the lift-off bug the recording exposed when fed the old midpoint logic.
struct RecordedScrollAuditTests {
    @Test func everyTrialProducesScrolling() {
        for trial in RecordedScrollTests.trials {
            let replay = RecordedScrollTests.replay(trial)
            print(String(format: "AUDIT #%2d %-14@ finger %8.1f  momentum %8.1f  (%d events)",
                         trial.index, trial.kind as NSString, replay.fingerY, replay.momentumY, replay.momentum.count))
            #expect(!replay.finger.isEmpty, "trial \(trial.index) produced no scrolling")
        }
    }

    /// The old approach: difference the midpoint of whichever fingers are still down.
    /// Replaying the recordings through it must show the backward jump at lift, or the
    /// replay tests would not have caught the bug.
    @Test func oldMidpointLogicJumpsBackwardsAtLift() {
        var trialsWithJump = 0
        for trial in RecordedScrollTests.trials where trial.kind.hasPrefix("flick") || trial.kind.hasPrefix("normal") {
            var positions: [Int: SIMD2<Double>] = [:]
            var lastMidpoint: SIMD2<Double>?
            var worst = 0.0
            let sign = RecordedScrollTests.direction(trial.kind)
            for sample in trial.samples.sorted(by: { $0.t < $1.t }) {
                if sample.phase == "ended" || sample.phase == "cancelled" { positions[sample.id] = nil }
                else { positions[sample.id] = SIMD2(sample.x, sample.y) }
                guard !positions.isEmpty else { lastMidpoint = nil; continue }
                let midpoint = positions.values.reduce(SIMD2<Double>.zero, +) / Double(positions.count)
                if sample.phase != "began", let last = lastMidpoint { worst = max(worst, -(midpoint.y - last.y) * sign) }
                lastMidpoint = midpoint
            }
            if worst > 20 { trialsWithJump += 1 }
        }
        #expect(trialsWithJump >= 6, "old logic jumped backwards in \(trialsWithJump) trials")
    }
}
