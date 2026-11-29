import Foundation
import Testing
@testable import PalmpadKit

struct FramingTests {
    private func envelope(_ seq: UInt64) -> Envelope {
        Envelope(seq: seq, sentAt: 1_000 + seq, message: .hello(Hello(deviceName: "iPhone")))
    }

    @Test func roundTripsOneEnvelope() throws {
        var decoder = FrameDecoder()
        let payloads = try decoder.append(MessageCodec.encodeFramed(envelope(1)))
        #expect(payloads.count == 1)
        #expect(try MessageCodec.decode(payload: payloads[0]) == envelope(1))
    }

    @Test func splitsCoalescedFrames() throws {
        var stream = Data()
        for seq in 1...3 { stream.append(try MessageCodec.encodeFramed(envelope(UInt64(seq)))) }
        var decoder = FrameDecoder()
        let decoded = try decoder.append(stream).map(MessageCodec.decode(payload:))
        #expect(decoded == [envelope(1), envelope(2), envelope(3)])
    }

    @Test func reassemblesByteAtATime() throws {
        var stream = try MessageCodec.encodeFramed(envelope(1))
        stream.append(try MessageCodec.encodeFramed(envelope(2)))
        var decoder = FrameDecoder()
        var decoded: [Envelope] = []
        for byte in stream {
            decoded += try decoder.append(Data([byte])).map(MessageCodec.decode(payload:))
        }
        #expect(decoded == [envelope(1), envelope(2)])
    }

    @Test func rejectsOversizedLengthField() {
        var decoder = FrameDecoder()
        let hostile = Data([0xFF, 0xFF, 0xFF, 0xFF])
        #expect(throws: FramingError.payloadTooLarge(Int(UInt32.max))) {
            try decoder.append(hostile)
        }
    }

    @Test func helloAckRoundTrips() throws {
        let ack = Envelope(seq: 7, sentAt: 42, message: .helloAck(HelloAck(deviceName: "MacBook", echoSentAt: 1_001)))
        var decoder = FrameDecoder()
        let payload = try #require(try decoder.append(MessageCodec.encodeFramed(ack)).first)
        #expect(try MessageCodec.decode(payload: payload) == ack)
    }
}
