import Foundation
import Network

public extension NWParameters {
    /// TCP with Nagle's algorithm off (D7). Nagle batches small writes for up to
    /// ~40 ms waiting for an ACK, which is exactly wrong for pointer samples.
    ///
    /// Plain TCP, no TLS. Only for Bonjour browsing (which sends no data); every real
    /// connection uses `palmpadTLS` (design doc section 5.5).
    static func palmpadTCP() -> NWParameters { palmpad(tls: nil) }

    /// The options every Palmpad connection shares: no Nagle, local network only.
    ///
    /// Peer-to-peer is on (D15, 2026-11-28): Bonjour and the connection may also use Apple's
    /// direct Wi-Fi link between devices (AWDL, the AirDrop link), so the phone reaches a Mac
    /// nearby when they're on different networks or none, as long as Wi-Fi is on on both.
    internal static func palmpad(tls: NWProtocolTLS.Options?) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }
}

/// Wraps an `NWConnection` with framing and envelope encoding.
///
/// Threading: every callback runs on `queue`, and all mutable state is touched only
/// on `queue`. `@unchecked Sendable` tells the compiler "I guarantee thread safety
/// myself", which this class does by funnelling everything through that one queue.
public final class FramedConnection: @unchecked Sendable {
    public let connection: NWConnection
    public let queue: DispatchQueue

    /// Called on `queue` for each decoded envelope. Motion samples made redundant by a newer
    /// one in the same read are left out (`MotionCoalescing`).
    public var onEnvelope: ((Envelope) -> Void)?
    /// Called on `queue` on every state change of the underlying connection.
    public var onStateChange: ((NWConnection.State) -> Void)?

    private var decoder = FrameDecoder()
    private var nextSeq: UInt64 = 0

    public init(connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            self?.onStateChange?(state)
        }
        receiveNext()
        connection.start(queue: queue)
    }

    /// Safe to call from any thread.
    public func send(_ message: Message) {
        queue.async { [self] in
            guard let bytes = framed(message) else { return connection.cancel() }
            connection.send(content: bytes, completion: .contentProcessed { [weak self] error in
                if error != nil { self?.connection.cancel() }
            })
        }
    }

    /// Sends one last message, then closes once it has been handed to the network.
    /// (Calling `cancel()` right after `send` can drop the message.)
    public func sendAndClose(_ message: Message) {
        queue.async { [self] in
            guard let bytes = framed(message) else { return connection.cancel() }
            connection.send(content: bytes, completion: .contentProcessed { [weak self] _ in
                self?.connection.cancel()
            })
        }
    }

    /// The next envelope's bytes, numbered in order. Call on `queue`.
    private func framed(_ message: Message) -> Data? {
        nextSeq += 1
        return try? MessageCodec.encodeFramed(Envelope(seq: nextSeq, sentAt: MonotonicClock.nowNanoseconds(), message: message))
    }

    public func cancel() {
        connection.cancel()
    }

    private func receiveNext() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do {
                    let envelopes = try self.decoder.append(data).map(MessageCodec.decode(payload:))
                    for envelope in MotionCoalescing.latest(envelopes) {
                        self.onEnvelope?(envelope)
                    }
                } catch {
                    // Bad framing or an unknown message: the stream is no longer trustworthy.
                    self.connection.cancel()
                    return
                }
            }
            if isComplete || error != nil {
                self.connection.cancel()
                return
            }
            self.receiveNext()
        }
    }
}
