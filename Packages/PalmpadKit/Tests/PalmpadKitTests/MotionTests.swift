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
