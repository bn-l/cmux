import CryptoKit
import Foundation

/// The fingerprint a pairing offer carries for the Mac's host key: SHA-256 of
/// the P-256 public key's X9.63 encoding, base64url without padding (43
/// characters). The phone compares it with the key the Mac presents.
public enum CmxHostKeyFingerprint {
    public static func of(_ publicKey: P256.Signing.PublicKey) -> String {
        CmxBase64URL.encode(Data(SHA256.hash(data: publicKey.x963Representation)))
    }

    public static func isWellFormed(_ fingerprint: String) -> Bool {
        fingerprint.count == 43 && CmxBase64URL.decode(fingerprint)?.count == 32
    }
}

/// Base64url without padding (RFC 4648 §5), as used for keys, nonces and
/// signatures on the pairing wire.
public enum CmxBase64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// `nil` for anything outside the base64url alphabet, including padding.
    public static func decode(_ string: String) -> Data? {
        guard string.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return nil
        }
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        guard remainder != 1 else { return nil }
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}
