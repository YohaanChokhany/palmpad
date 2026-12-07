import Testing
@testable import PalmpadKit

struct CumulativeMotionDecoderTests {
    @Test func appliesDifferencesWithinAStroke() {
        var decoder = CumulativeMotionDecoder()
        #expect(decoder.delta(stroke: 1, seq: 1, x: 3, y: 4)! == (3, 4))
        #expect(decoder.delta(stroke: 1, seq: 2, x: 5, y: 4)! == (2, 0))
    }

    @Test func lostSampleIsRecoveredByTheNextOne() {
        var decoder = CumulativeMotionDecoder()
        _ = decoder.delta(stroke: 1, seq: 1, x: 1, y: 1)
        // seq 2 (x: 2) lost in transit
        #expect(decoder.delta(stroke: 1, seq: 3, x: 3, y: 3)! == (2, 2))
    }

    @Test func staleOrDuplicateSamplesAreDropped() {
        var decoder = CumulativeMotionDecoder()
        _ = decoder.delta(stroke: 1, seq: 5, x: 10, y: 0)
        #expect(decoder.delta(stroke: 1, seq: 4, x: 8, y: 0) == nil)
        #expect(decoder.delta(stroke: 1, seq: 5, x: 10, y: 0) == nil)
    }

    @Test func newStrokeStartsFromZeroAndOldStrokeIsIgnored() {
        var decoder = CumulativeMotionDecoder()
        _ = decoder.delta(stroke: 1, seq: 1, x: 50, y: 50)
        #expect(decoder.delta(stroke: 2, seq: 2, x: 1, y: -1)! == (1, -1))
        #expect(decoder.delta(stroke: 1, seq: 3, x: 60, y: 60) == nil)
    }

    /// Regression (2026-11-27): after the phone app restarted, the helper kept the old
    /// connection's sequence number and dropped all pointer and scroll input as stale.
    @Test func newConnectionNeedsAReset() {
        var decoder = CumulativeMotionDecoder()
        _ = decoder.delta(stroke: 900, seq: 50_000, x: 10, y: 10)
        #expect(decoder.delta(stroke: 1, seq: 1, x: 3, y: 0) == nil)   // what went wrong
        decoder.reset()
        #expect(decoder.delta(stroke: 1, seq: 1, x: 3, y: 0)! == (3, 0))
    }

    @Test func inputMessagesRoundTrip() throws {
        var decoder = FrameDecoder()
        for message: Message in [
            .pointer(PointerMotion(stroke: 3, x: 1.5, y: -2)),
            .button(ButtonEvent(button: .right, isDown: true, clickCount: 2)),
            .scroll(ScrollMotion(stroke: 4, x: 0, y: 12.25, phase: .momentumChanged)),
            .text(TextInput("héllo 👋\n")),
            .keyPress(KeyStroke(.character("c"), modifiers: [.command, .shift])),
            .keyPress(KeyStroke(.special(.f5))),
        ] {
            let envelope = Envelope(seq: 1, sentAt: 0, message: message)
            let payload = try #require(try decoder.append(MessageCodec.encodeFramed(envelope)).first)
            #expect(try MessageCodec.decode(payload: payload) == envelope)
        }
    }
}

struct MotionCoalescingTests {
    private func envelope(_ seq: UInt64, _ message: Message) -> Envelope {
        Envelope(seq: seq, sentAt: seq, message: message)
    }

    private func pointer(_ stroke: UInt32, _ x: Double) -> Message {
        .pointer(PointerMotion(stroke: stroke, x: x, y: 0))
    }

    private func scroll(_ stroke: UInt32, _ y: Double, _ phase: ScrollEventPhase) -> Message {
        .scroll(ScrollMotion(stroke: stroke, x: 0, y: y, phase: phase))
    }

    @Test func keepsOnlyTheNewestPointerSampleOfARun() {
        let batch = [envelope(1, pointer(1, 1)), envelope(2, pointer(1, 2)), envelope(3, pointer(1, 3))]
        #expect(MotionCoalescing.latest(batch).map(\.seq) == [3])
    }

    @Test func coalescedBatchLandsWhereTheFullBatchDoes() {
        let batch = (1...20).map { envelope(UInt64($0), pointer(1, Double($0 * $0))) }
        var full = CumulativeMotionDecoder(), coalesced = CumulativeMotionDecoder()
        var fullX = 0.0, coalescedX = 0.0
        for e in batch { if case .pointer(let m) = e.message { fullX += full.delta(stroke: m.stroke, seq: e.seq, x: m.x, y: m.y)!.dx } }
        for e in MotionCoalescing.latest(batch) {
            if case .pointer(let m) = e.message { coalescedX += coalesced.delta(stroke: m.stroke, seq: e.seq, x: m.x, y: m.y)!.dx }
        }
        #expect(fullX == coalescedX)
    }

    @Test func clicksKeepTheMotionAroundThem() {
        let click = Message.button(ButtonEvent(button: .left, isDown: true))
        let batch = [envelope(1, pointer(1, 1)), envelope(2, pointer(1, 2)), envelope(3, click), envelope(4, pointer(1, 3))]
        #expect(MotionCoalescing.latest(batch).map(\.seq) == [2, 3, 4])
    }

    @Test func newStrokeIsNotMergedIntoTheOldOne() {
        let batch = [envelope(1, pointer(1, 5)), envelope(2, pointer(2, 1))]
        #expect(MotionCoalescing.latest(batch).map(\.seq) == [1, 2])
    }

    @Test func scrollPhasesAreKept() {
        let batch = [envelope(1, scroll(4, 1, .began)), envelope(2, scroll(4, 2, .changed)),
                     envelope(3, scroll(4, 3, .changed)), envelope(4, scroll(4, 3, .ended))]
        #expect(MotionCoalescing.latest(batch).map(\.seq) == [1, 3, 4])
    }
}
