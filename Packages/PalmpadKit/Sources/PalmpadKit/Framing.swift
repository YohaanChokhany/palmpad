import Foundation

/// Length-prefixed framing: a 4-byte big-endian payload length, then the payload.
///
/// TCP is a byte stream, so one `receive` can hold half a message or three of them.
/// The prefix tells the reader where each message ends. Nothing here depends on TCP;
/// a datagram transport would simply skip framing.
public enum Framing {
    public static let headerLength = 4
    /// Upper bound on one payload. Guards against a corrupt or hostile length field
    /// making the reader buffer gigabytes. Raise it when video frames arrive.
    public static let maxPayloadLength = 1 << 20

    public static func frame(_ payload: Data) throws -> Data {
        guard payload.count <= maxPayloadLength else {
            throw FramingError.payloadTooLarge(payload.count)
        }
        var length = UInt32(payload.count).bigEndian
        var out = Data(bytes: &length, count: headerLength)
        out.append(payload)
        return out
    }
}

public enum FramingError: Error, Equatable {
    case payloadTooLarge(Int)
}

/// Accumulates stream bytes and yields complete payloads.
///
/// A `struct` with a `mutating` method: Swift value types need `mutating` to change
/// their own stored properties. The owner keeps it in a `var`.
public struct FrameDecoder {
    private var buffer = Data()

    public init() {}

    /// Appends newly received bytes and returns every payload that is now complete,
    /// in order. Leftover partial bytes stay buffered for the next call.
    public mutating func append(_ data: Data) throws -> [Data] {
        buffer.append(data)
        var payloads: [Data] = []

        while buffer.count >= Framing.headerLength {
            // Data slices keep their parent's indices, so always offset from startIndex.
            let start = buffer.startIndex
            let length = buffer[start..<start + Framing.headerLength]
                .reduce(0) { ($0 << 8) | Int($1) }
            guard length <= Framing.maxPayloadLength else {
                throw FramingError.payloadTooLarge(length)
            }
            let frameEnd = start + Framing.headerLength + length
            guard buffer.endIndex >= frameEnd else { break }

            payloads.append(Data(buffer[(start + Framing.headerLength)..<frameEnd]))
            buffer = Data(buffer[frameEnd...])
        }
        return payloads
    }
}
