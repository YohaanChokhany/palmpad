import Foundation
import Network
import Testing
@testable import PalmpadKit

struct PairingInviteTests {
    @Test func urlRoundTrips() throws {
        let fingerprint = CertificateFingerprint(certificateDER: Data("cert".utf8))
        let invite = PairingInvite.generate(macName: "Studio Mac", fingerprint: fingerprint)
        #expect(PairingInvite(url: invite.url) == invite)
        #expect(invite.url.absoluteString.hasPrefix("palmpad://pair?"))
    }

    @Test func rejectsMalformedInvites() {
        #expect(PairingInvite(url: URL(string: "palmpad://pair?v=2&n=Mac")!) == nil)
        #expect(PairingInvite(url: URL(string: "https://pair?v=2")!) == nil)
    }

    @Test func tokenCheckIsExact() {
        let invite = PairingInvite.generate(macName: "Mac", fingerprint: CertificateFingerprint(certificateDER: Data()))
        #expect(invite.matches(token: invite.token))
        var wrong = invite.token
        wrong[wrong.startIndex] ^= 1
        #expect(!invite.matches(token: wrong))
        #expect(!invite.matches(token: invite.token.prefix(8)))
    }
}

/// Uses the real login keychain under throwaway labels, deleted afterwards.
/// `.serialized` runs these one at a time so they don't race on the keychain.
@Suite(.serialized)
struct SecurityTests {
    private static func label(_ role: String) -> String { "palmpad.test.\(role).\(UUID().uuidString)" }

    @Test func identityIsCreatedOnceAndReloaded() throws {
        let label = Self.label("identity")
        defer { DeviceIdentityStore.delete(label: label) }

        let first = try DeviceIdentityStore.loadOrCreate(label: label, commonName: "Test")
        let second = try DeviceIdentityStore.loadOrCreate(label: label, commonName: "Test")
        #expect(first.fingerprint == second.fingerprint)

        DeviceIdentityStore.delete(label: label)
        #expect(try DeviceIdentityStore.load(label: label) == nil)
    }

    @Test func handshakeSucceedsWithCorrectPins() async throws {
        let outcome = try await handshake(serverPinsClient: true, clientPinsServer: true)
        #expect(outcome.clientReady)
        #expect(outcome.serverReceived == [.hello(Hello(deviceName: "client"))])
        #expect(outcome.serverSawClientFingerprint)
    }

    @Test func serverRejectsUnpinnedClientBeforeReadingInput() async throws {
        let outcome = try await handshake(serverPinsClient: false, clientPinsServer: true)
        #expect(outcome.serverReceived.isEmpty)
        #expect(!outcome.serverConnectionReady)
    }

    @Test func clientRejectsUnpinnedServer() async throws {
        let outcome = try await handshake(serverPinsClient: true, clientPinsServer: false)
        #expect(!outcome.clientReady)
        #expect(outcome.serverReceived.isEmpty)
    }

    // MARK: - Loopback harness

    private struct Outcome {
        var clientReady = false
        var serverConnectionReady = false
        var serverSawClientFingerprint = false
        var serverReceived: [Message] = []
    }

    /// Runs a server and a client in this process over 127.0.0.1, with each side either
    /// pinning the other's real fingerprint or a wrong one, then reports what happened.
    private func handshake(serverPinsClient: Bool, clientPinsServer: Bool) async throws -> Outcome {
        let serverLabel = Self.label("server"), clientLabel = Self.label("client")
        defer {
            DeviceIdentityStore.delete(label: serverLabel)
            DeviceIdentityStore.delete(label: clientLabel)
        }
        let serverIdentity = try DeviceIdentityStore.loadOrCreate(label: serverLabel, commonName: "server")
        let clientIdentity = try DeviceIdentityStore.loadOrCreate(label: clientLabel, commonName: "client")
        let wrong = CertificateFingerprint(certificateDER: Data("someone else".utf8))

        let queue = DispatchQueue(label: "tls-test")
        let outcome = Locked(Outcome())

        let serverPin = serverPinsClient ? clientIdentity.fingerprint : wrong
        let listener = try NWListener(using: .palmpadTLS(
            identity: serverIdentity, isServer: true, verifyQueue: queue,
            acceptPeer: { $0 == serverPin }
        ))
        let serverConnections = Locked<[FramedConnection]>([])
        listener.newConnectionHandler = { nwConnection in
            let connection = FramedConnection(connection: nwConnection, queue: queue)
            serverConnections { $0.append(connection) }
            connection.onStateChange = { state in
                if case .ready = state {
                    let seen = nwConnection.peerCertificateFingerprint == clientIdentity.fingerprint
                    outcome { $0.serverConnectionReady = true; $0.serverSawClientFingerprint = seen }
                }
            }
            connection.onEnvelope = { envelope in outcome { $0.serverReceived.append(envelope.message) } }
            connection.start()
        }

        let port: NWEndpoint.Port = try await withCheckedThrowingContinuation { continuation in
            let resumed = Locked(false)
            listener.stateUpdateHandler = { state in
                let result: Result<NWEndpoint.Port, Error>? = switch state {
                case .ready: .success(listener.port!)
                case .failed(let error): .failure(error)
                default: nil
                }
                // Resume once: the first ready or failed state wins.
                guard let result, resumed({ done in defer { done = true }; return !done }) else { return }
                continuation.resume(with: result)
            }
            listener.start(queue: queue)
        }

        let clientPin = clientPinsServer ? serverIdentity.fingerprint : wrong
        let client = FramedConnection(
            connection: NWConnection(
                host: "127.0.0.1", port: port,
                using: .palmpadTLS(identity: clientIdentity, isServer: false, verifyQueue: queue,
                                     acceptPeer: { $0 == clientPin })
            ),
            queue: queue
        )
        client.onStateChange = { state in
            if case .ready = state {
                outcome { $0.clientReady = true }
                client.send(.hello(Hello(deviceName: "client")))
            }
        }
        client.start()

        try await Task.sleep(for: .seconds(2))
        client.cancel()
        listener.cancel()
        serverConnections { $0.forEach { $0.cancel() } }
        return outcome { $0 }
    }
}

/// A value shared between queues in a test, behind a lock: `box { $0.field = 1 }`.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func callAsFunction<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&value) } }
}
