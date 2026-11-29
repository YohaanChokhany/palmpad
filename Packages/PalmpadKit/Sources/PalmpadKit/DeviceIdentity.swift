import Foundation
import Security
import SwiftASN1
import X509

/// This device's TLS identity: a P-256 private key that never leaves the Keychain, and a
/// self-signed certificate for it. Created once on first launch, then reused, so the
/// fingerprint the other side pinned stays valid.
public struct DeviceIdentity: @unchecked Sendable {
    // SecIdentity and SecCertificate are immutable CoreFoundation objects, safe to share
    // across threads; the compiler just can't prove it, hence @unchecked.
    public let identity: SecIdentity
    public let certificate: SecCertificate
    public let fingerprint: CertificateFingerprint
}

public enum DeviceIdentityError: Error, CustomStringConvertible {
    case keychain(OSStatus, String)
    case keyGeneration(String)

    public var description: String {
        switch self {
        case let .keychain(status, step):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "unknown"
            return "Keychain error \(status) during \(step): \(message)"
        case let .keyGeneration(message):
            return "Key generation failed: \(message)"
        }
    }
}

/// Keychain storage for `DeviceIdentity`, keyed by a label such as "palmpad.helper.identity".
///
/// On macOS the helper uses the login keychain (the data-protection keychain needs an
/// entitlement a Personal Team build without a provisioning profile lacks). On iOS
/// everything is the data-protection keychain.
public enum DeviceIdentityStore {
    public static func loadOrCreate(label: String, commonName: String) throws -> DeviceIdentity {
        if let existing = try load(label: label) { return existing }
        delete(label: label)  // clear any half-written leftovers from an earlier failure
        try create(label: label, commonName: commonName)
        guard let created = try load(label: label) else {
            throw DeviceIdentityError.keychain(errSecItemNotFound, "reading back new identity")
        }
        return created
    }

    /// Anchored on the private key's application tag, the one attribute both keychains honour.
    ///
    /// Labels are NOT safe on the macOS file keychain: an identity query ignores
    /// `kSecAttrLabel` and returns whatever identity comes first (on the developer's Mac, an
    /// ExpressVPN client certificate), and a certificate's label is replaced by its common
    /// name on add. So: load our key by tag, then take the identity whose certificate holds
    /// that key's public half.
    public static func load(label: String) throws -> DeviceIdentity? {
        guard let ourPublicKey = try publicKeyData(tag: Data(label.utf8)) else { return nil }

        var items: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassIdentity,
            kSecReturnRef: true,
            kSecMatchLimit: kSecMatchLimitAll,
        ] as CFDictionary, &items)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let identities = items as? [SecIdentity] else {
            throw DeviceIdentityError.keychain(status, "listing identities")
        }
        for identity in identities {
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate,
                  let certificateKey = SecCertificateCopyKey(certificate),
                  SecKeyCopyExternalRepresentation(certificateKey, nil) as Data? == ourPublicKey
            else { continue }
            return DeviceIdentity(
                identity: identity,
                certificate: certificate,
                fingerprint: CertificateFingerprint(certificateDER: SecCertificateCopyData(certificate) as Data)
            )
        }
        return nil  // key without a certificate: treated as missing, recreated by loadOrCreate
    }

    public static func delete(label: String) {
        // Certificate first, found the same way `load` finds it, since its label is unreliable.
        if let identity = try? load(label: label) {
            SecItemDelete([kSecClass: kSecClassCertificate, kSecValueRef: identity.certificate] as CFDictionary)
        }
        // Loop: SecItemDelete on the macOS file keychain may remove only one match per call.
        let keyQuery = [kSecClass: kSecClassKey, kSecAttrApplicationTag: Data(label.utf8)] as CFDictionary
        for _ in 0..<16 where SecItemDelete(keyQuery) == errSecSuccess {}
    }

    /// Public half of our private key, as raw bytes, or nil if no key carries this tag.
    private static func publicKeyData(tag: Data) throws -> Data? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassKey,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrApplicationTag: tag,
            kSecReturnRef: true,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitAll,
        ] as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let rows = item as? [[String: Any]] else {
            throw DeviceIdentityError.keychain(status, "loading private key")
        }
        // Re-check the tag ourselves rather than trusting the query's filtering.
        // CF types can't be cast with `as?`, so check the type ID before the forced cast.
        for row in rows where row[kSecAttrApplicationTag as String] as? Data == tag {
            guard let ref = row[kSecValueRef as String] as CFTypeRef?,
                  CFGetTypeID(ref) == SecKeyGetTypeID() else { continue }
            let privateKey = ref as! SecKey
            if let publicKey = SecKeyCopyPublicKey(privateKey),
               let data = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? {
                return data
            }
        }
        return nil
    }

    private static func create(label: String, commonName: String) throws {
        var privateKeyAttributes: [CFString: Any] = [
            kSecAttrIsPermanent: true,
            kSecAttrApplicationTag: Data(label.utf8),
            kSecAttrLabel: label,
        ]
        #if os(iOS)
        // Usable after the first unlock since boot (so reconnects work with the phone locked),
        // never synced or restored onto another device.
        privateKeyAttributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        let keyAttributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256,
            kSecPrivateKeyAttrs: privateKeyAttributes,
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(keyAttributes as CFDictionary, &error) else {
            let message = error.map { $0.takeRetainedValue().localizedDescription } ?? "unknown"
            throw DeviceIdentityError.keyGeneration(message)
        }

        let der = try selfSignedCertificateDER(privateKey: privateKey, commonName: commonName)
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw DeviceIdentityError.keyGeneration("SecCertificateCreateWithData rejected the DER")
        }
        let addStatus = SecItemAdd([
            kSecClass: kSecClassCertificate,
            kSecValueRef: certificate,
            kSecAttrLabel: label,
        ] as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw DeviceIdentityError.keychain(addStatus, "storing certificate")
        }
    }

    /// Self-signed leaf certificate, valid for 20 years. Trust never comes from the
    /// certificate's contents, only from the pinned fingerprint, so the fields are minimal.
    static func selfSignedCertificateDER(privateKey: SecKey, commonName: String) throws -> Data {
        let signingKey = try Certificate.PrivateKey(privateKey)
        // `DistinguishedName { ... }` and `Certificate.Extensions { ... }` are result
        // builders: the braces list components and the builder assembles them into one value.
        let name = try DistinguishedName { CommonName(commonName) }
        let now = Date()
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: signingKey.publicKey,
            notValidBefore: now.addingTimeInterval(-3600),  // tolerate a skewed clock on the peer
            notValidAfter: now.addingTimeInterval(20 * 365 * 24 * 3600),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true))
                try ExtendedKeyUsage([.serverAuth, .clientAuth])
            },
            issuerPrivateKey: signingKey
        )
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return Data(serializer.serializedBytes)
    }
}
