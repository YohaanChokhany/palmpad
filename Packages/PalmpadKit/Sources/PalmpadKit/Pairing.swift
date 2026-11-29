import Foundation
import Security

/// What the helper's QR code carries (design doc 5.5): the Mac's Bonjour name, its
/// certificate fingerprint, and a single-use token. Encoded as a `palmpad://pair` URL so
/// the iPhone Camera app can scan it and hand it straight to the app.
public struct PairingInvite: Equatable, Sendable {
    public static let urlScheme = "palmpad"
    public static let tokenLength = 16

    public var macName: String
    public var fingerprint: CertificateFingerprint
    public var token: Data

    public init(macName: String, fingerprint: CertificateFingerprint, token: Data) {
        self.macName = macName
        self.fingerprint = fingerprint
        self.token = token
    }

    /// A fresh invite with a random token from the system CSPRNG.
    public static func generate(macName: String, fingerprint: CertificateFingerprint) -> PairingInvite {
        var bytes = [UInt8](repeating: 0, count: tokenLength)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
        return PairingInvite(macName: macName, fingerprint: fingerprint, token: Data(bytes))
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.urlScheme
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "v", value: String(PalmpadKit.protocolVersion)),
            URLQueryItem(name: "n", value: macName),
            URLQueryItem(name: "fp", value: fingerprint.base64URL),
            URLQueryItem(name: "t", value: token.base64URLEncodedString()),
        ]
        return components.url!
    }

    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == Self.urlScheme, components.host == "pair" else { return nil }
        let items = Dictionary(
            (components.queryItems ?? []).compactMap { item in item.value.map { (item.name, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        guard items["v"] == String(PalmpadKit.protocolVersion),
              let name = items["n"], !name.isEmpty,
              let fingerprint = items["fp"].flatMap(CertificateFingerprint.init(base64URL:)),
              let token = items["t"].flatMap(Data.init(base64URL:)), token.count == Self.tokenLength
        else { return nil }
        self.init(macName: name, fingerprint: fingerprint, token: token)
    }

    /// Constant-time token check, for the helper.
    public func matches(token candidate: Data) -> Bool {
        token.constantTimeEquals(candidate)
    }
}
