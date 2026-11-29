import Foundation
import Testing
@testable import PalmpadKit

/// Replays 26 recorded two-finger gestures (2026-11-27) through the real scroll
/// pipeline (FingerMotion + ScrollSession) and checks each against what he was asked to do.
/// Directions are finger directions: fingers up is negative y, and with default settings
/// the output keeps the finger's sign.
struct RecordedScrollTests {
    // MARK: Fixture

    struct Sample: Decodable { var t: Double; var id: Int; var phase: String; var x: Double; var y: Double }
    struct Trial: Decodable { var index: Int; var kind: String; var samples: [Sample] }
    struct Session: Decodable { var trials: [Trial] }

    static let trials: [Trial] = {
        let url = Bundle.module.url(forResource: "gestures-2026-11-27", withExtension: "json", subdirectory: "Fixtures")!
        return try! JSONDecoder().decode(Session.self, from: Data(contentsOf: url)).trials
    }()

    // MARK: Replay

    struct Replay {
        var finger: [(time: Double, output: ScrollOutput)] = []   // while fingers are down
        var momentum: [ScrollOutput] = []
        var lifts: [Double] = []                                     // times the last finger lifted

        var momentumY: Double { momentum.reduce(0) { $0 + $1.step.y } }
        var fingerY: Double { finger.reduce(0) { $0 + $1.output.step.y } }
    }

    /// Feeds a trial's samples in time order, as the phone's trackpad view does, with display
    /// ticks at 120 Hz in between, then lets momentum run out.
    static func replay(_ trial: Trial, config: ScrollConfig = ScrollConfig()) -> Replay {
        var motion = FingerMotion()
        var session = ScrollSession(config: config)
        var result = Replay()
        var lastTime = 0.0
        var nextTick = 0.0
        var scrolling = false   // two or more fingers down

        func collect(_ outputs: [ScrollOutput], at time: Double) {
            for output in outputs {
                switch output.phase {
                case .began, .changed, .ended: result.finger.append((time, output))
                default: result.momentum.append(output)
                }
            }
        }
        func tick(until time: Double) {
            while nextTick < time {
                if session.isMomentumActive { collect(session.tick(time: nextTick), at: nextTick) }
                nextTick += 1.0 / 120
            }
        }

        // The 2026-11-27 recorder keyed finger ids by touch object address, which iOS reuses, so
        // a later touch can share an earlier one's id. Give every touch its own id: a "began"
        // after that id's "ended" starts a new touch.
        var ordered = trial.samples.enumerated().sorted { ($0.element.t, $0.offset) < ($1.element.t, $1.offset) }.map(\.element)
        var currentID: [Int: Int] = [:], endedIDs: Set<Int> = [], nextID = 1000
        for i in ordered.indices {
            let raw = ordered[i].id
            if ordered[i].phase == "began", endedIDs.contains(raw) {
                currentID[raw] = nextID
                nextID += 1
                endedIDs.remove(raw)
            }
            ordered[i].id = currentID[raw] ?? raw
            if ordered[i].phase == "ended" || ordered[i].phase == "cancelled" { endedIDs.insert(raw) }
        }
        // The recorder also labelled every coalesced sample with the touch's phase, so a finger's
        // last burst is all "ended". The app treats all but the final sample as moves; do the same.
        var lastEnd: [Int: Int] = [:], firstBegin: [Int: Int] = [:]
        for (i, s) in ordered.enumerated() {
            if s.phase == "ended" || s.phase == "cancelled" { lastEnd[s.id] = i }
            if s.phase == "began" && firstBegin[s.id] == nil { firstBegin[s.id] = i }
        }
        for i in ordered.indices {
            let s = ordered[i]
            if (s.phase == "ended" || s.phase == "cancelled") && lastEnd[s.id] != i { ordered[i].phase = "moved" }
            if s.phase == "began" && firstBegin[s.id] != i { ordered[i].phase = "moved" }
        }
        let samples = ordered
        for sample in samples {
            tick(until: sample.t)
            let phase = FingerPhase(rawValue: sample.phase) ?? .moved
            let update = FingerUpdate(id: sample.id, x: sample.x, y: sample.y, phase: phase, time: sample.t)
            let before = motion.count
            let delta = motion.apply(update)
            let after = motion.count
            let dt = max(sample.t - lastTime, 0)
            lastTime = sample.t

            if phase == .began {
                collect(session.fingersLanded(count: after), at: sample.t)
                if after >= 2 && !scrolling { session.begin(); scrolling = true }
                continue
            }
            if scrolling && before >= 2 && delta != .zero {
                collect(session.move(delta, time: sample.t, dt: dt), at: sample.t)
            }
            if phase == .ended || phase == .cancelled {
                if scrolling && after < 2 {
                    scrolling = false
                    collect(session.fingerLifted(remaining: after, time: sample.t), at: sample.t)
                } else if after == 0 {
                    collect(session.fingerLifted(remaining: 0, time: sample.t), at: sample.t)
                }
                if after == 0 { result.lifts.append(sample.t) }
            }
        }
        tick(until: lastTime + 5)
        return result
    }

    static func direction(_ kind: String) -> Double { kind.lowercased().contains("up") ? -1 : 1 }

    // MARK: Tests

    @Test(arguments: trials.filter { !$0.kind.hasPrefix("rapid") && $0.kind != "upThenDown" })
    func momentumNeverRunsBackwards(trial: Trial) {
        let replay = Self.replay(trial)
        let sign = Self.direction(trial.kind)
        #expect(replay.momentumY * sign >= 0, "trial \(trial.index) \(trial.kind): momentum \(replay.momentumY)")
    }

    /// The bug the recording exposed: a jump against the stroke at the moment fingers lift.
    @Test(arguments: trials.filter { !$0.kind.hasPrefix("rapid") && $0.kind != "upThenDown" })
    func noBackwardJumpAtLift(trial: Trial) {
        let replay = Self.replay(trial)
        let sign = Self.direction(trial.kind)
        guard let lift = replay.lifts.last else { return }
        let lastMoments = replay.finger.filter { lift - $0.time <= 0.05 }
        let backwards = lastMoments.map { -$0.output.step.y * sign }.max() ?? 0
        #expect(backwards <= 1, "trial \(trial.index) \(trial.kind): \(backwards) pt backwards near lift")
    }

    @Test(arguments: trials.filter { $0.kind.hasPrefix("flick") || $0.kind.hasPrefix("rapid") })
    func flicksCoast(trial: Trial) {
        let replay = Self.replay(trial)
        let sign = Self.direction(trial.kind)
        #expect(replay.momentumY * sign > 50, "trial \(trial.index) \(trial.kind): momentum \(replay.momentumY)")
    }

    /// One finger lifts and the other stays down to move the pointer: the flick still coasts,
    /// just as far as when both lift.
    @Test(arguments: trials.filter { $0.kind.hasPrefix("flick") })
    func flickCoastsWhenOneFingerStaysDown(trial: Trial) {
        var held = trial
        if let last = held.samples.lastIndex(where: { $0.phase == "ended" || $0.phase == "cancelled" }) {
            held.samples.remove(at: last)   // the last finger never lifts
        }
        let both = Self.replay(trial).momentumY
        let one = Self.replay(held).momentumY
        #expect(one * Self.direction(trial.kind) > 50, "trial \(trial.index): momentum \(one)")
        #expect(abs(one - both) < 1, "trial \(trial.index): \(one) vs \(both)")
    }

    @Test(arguments: trials.filter { $0.kind.hasPrefix("rapid") })
    func rapidFlicksNeverCoastBackwards(trial: Trial) {
        let replay = Self.replay(trial)
        let sign = Self.direction(trial.kind)
        let backwards = replay.momentum.filter { $0.step.y * sign < 0 }
        #expect(backwards.isEmpty, "trial \(trial.index): \(backwards.count) backward momentum events")
        #expect((replay.fingerY + replay.momentumY) * sign > 0)
    }

    @Test(arguments: trials.filter { $0.kind == "upHoldLift" })
    func holdingStillBeforeLiftingDoesNotCoast(trial: Trial) {
        #expect(Self.replay(trial).momentum.isEmpty)
    }

    @Test(arguments: trials.filter { $0.kind == "upThenDown" })
    func reversalEndsGoingDown(trial: Trial) {
        let replay = Self.replay(trial)
        #expect(replay.momentumY >= 0, "momentum \(replay.momentumY)")
        let lastMoves = replay.finger.suffix(10).map(\.output.step.y).reduce(0, +)
        #expect(lastMoves >= 0, "last finger moves \(lastMoves)")
    }

    @Test(arguments: trials.filter { $0.kind.hasPrefix("slow") || $0.kind.hasPrefix("normal") })
    func scrollsTheRightWay(trial: Trial) {
        let replay = Self.replay(trial)
        #expect(replay.fingerY * Self.direction(trial.kind) > 100, "trial \(trial.index): \(replay.fingerY)")
    }
}

extension RecordedScrollTests.Trial: CustomTestStringConvertible {
    var testDescription: String { "#\(index) \(kind)" }
}
