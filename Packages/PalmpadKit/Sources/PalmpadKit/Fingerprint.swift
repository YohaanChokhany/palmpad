import CryptoKit
import Foundation

/// SHA-256 of a certificate's DER bytes. This is what each side pins (design doc 5.5).
public struct CertificateFingerprint: Hashable, Codable, Sendable, CustomStringConvertible {
    public let bytes: Data

    public init(certificateDER: Data) {
        bytes = Data(SHA256.hash(data: certificateDER))
    }

    public init?(base64URL: String) {
        guard let data = Data(base64URL: base64URL), data.count == SHA256.byteCount else { return nil }
        bytes = data
    }

    public var base64URL: String { bytes.base64URLEncodedString() }

    /// Short form for display, e.g. "3F9A C21B 7E04 D8B2". Enough to eyeball, not to verify.
    public var description: String {
        let hex = bytes.prefix(8).map { String(format: "%02X", $0) }.joined()
        return stride(from: 0, to: hex.count, by: 4).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return String(hex[start..<hex.index(start, offsetBy: 4)])
        }.joined(separator: " ")
    }
}

extension Data {
    /// Base64 with the URL-safe alphabet and no padding, so it survives inside a URL query.
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL: String) {
        var base64 = base64URL
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }

    /// Comparison whose running time does not depend on where the first mismatch is,
    /// so a network attacker cannot learn a secret token byte by byte from timing.
    func constantTimeEquals(_ other: Data) -> Bool {
        guard count == other.count else { return false }
        return zip(self, other).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
