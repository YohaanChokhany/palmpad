import Foundation
import Network
import Security

public extension NWParameters {
    /// Mutual TLS 1.3 over TCP with Nagle off (D7, D8).
    ///
    /// Both sides present `identity`. The default trust evaluation (CA chains, hostnames)
    /// is replaced by `acceptPeer`, which sees only the peer certificate's fingerprint and
    /// decides. It runs during the handshake, so a rejected peer never reaches `.ready`
    /// and the app never reads a byte from it.
    ///
    /// - Parameters:
    ///   - isServer: the helper passes `true`, which makes the client certificate mandatory.
    ///   - verifyQueue: where `acceptPeer` runs. Pass the queue that owns the state it reads.
    static func palmpadTLS(
        identity: DeviceIdentity,
        isServer: Bool,
        verifyQueue: DispatchQueue,
        acceptPeer: @escaping (CertificateFingerprint) -> Bool
    ) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        if let secIdentity = sec_identity_create(identity.identity) {
            sec_protocol_options_set_local_identity(options, secIdentity)
        }
        if isServer {
            sec_protocol_options_set_peer_authentication_required(options, true)
        }
        sec_protocol_options_set_verify_block(options, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
                  let leaf = chain.first else {
                complete(false)
                return
            }
            let fingerprint = CertificateFingerprint(certificateDER: SecCertificateCopyData(leaf) as Data)
            complete(acceptPeer(fingerprint))
        }, verifyQueue)
        return palmpad(tls: tls)
    }
}

public extension NWConnection {
    /// Fingerprint of the peer's certificate, available once the connection is `.ready`.
    var peerCertificateFingerprint: CertificateFingerprint? {
        guard let metadata = metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            return nil
        }
        var leaf: SecCertificate?
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) { certificate in
            if leaf == nil { leaf = sec_certificate_copy_ref(certificate).takeRetainedValue() }
        }
        return leaf.map { CertificateFingerprint(certificateDER: SecCertificateCopyData($0) as Data) }
    }
}
