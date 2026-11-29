import Foundation
import PalmpadKit

/// A phone the helper trusts. Only the certificate fingerprint matters for security;
/// the name is for the menu.
struct PairedDevice: Codable, Equatable {
    var name: String
    var fingerprint: CertificateFingerprint
    var pairedAt: Date
}

/// Persists paired phones in UserDefaults. Fingerprints are public values (hashes of
/// public certificates), so they need no secrecy; the secret is each phone's private key,
/// which never leaves the phone.
enum PairedDeviceStore {
    private static let key = "pairedDevices"

    static func load() -> [PairedDevice] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([PairedDevice].self, from: data)) ?? []
    }

    static func save(_ devices: [PairedDevice]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(devices), forKey: key)
    }
}
