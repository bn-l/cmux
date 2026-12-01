import CryptoKit
import Foundation

/// The messages the Mac and a paired phone sign, so each side can prove it
/// holds its key. Signatures are P-256 ECDSA (DER), sent base64url.
///
/// Protocol (PLAN_ios_app_without_servers.md):
/// 1. Pairing, once: the phone sends `mobile.pair.claim` with the one-time
///    code, its public key and a fresh client nonce. The Mac answers with the
///    device id it assigned, its host public key, and a host signature over
///    ``pairClaim(clientNonce:devicePublicKey:deviceID:)``. The phone checks
///    the host key against the offer's fingerprint and verifies the signature.
/// 2. Every connection: `mobile.auth.hello` (device id + client nonce) →
///    server nonce and a host signature over
///    ``hostHello(clientNonce:serverNonce:deviceID:)``; then
///    `mobile.auth.prove` with a device signature over
///    ``deviceProve(serverNonce:clientNonce:hostKeyFingerprint:)``.
///
/// Every message starts with a distinct label and length-prefixes each field,
/// so a signature for one step can't be replayed as another and no two field
/// sequences encode to the same bytes.
public enum CmxDeviceAuthTranscript {
    public static let nonceByteCount = 32

    public static func pairClaim(clientNonce: Data, devicePublicKey: P256.Signing.PublicKey, deviceID: String) -> Data {
        encode(label: "cmux-mobile-pair-v1|pair-claim", fields: [
            clientNonce,
            devicePublicKey.x963Representation,
            Data(deviceID.utf8),
        ])
    }

    public static func hostHello(clientNonce: Data, serverNonce: Data, deviceID: String) -> Data {
        encode(label: "cmux-mobile-pair-v1|host-hello", fields: [
            clientNonce,
            serverNonce,
            Data(deviceID.utf8),
        ])
    }

    public static func deviceProve(serverNonce: Data, clientNonce: Data, hostKeyFingerprint: String) -> Data {
        encode(label: "cmux-mobile-pair-v1|device-prove", fields: [
            serverNonce,
            clientNonce,
            Data(hostKeyFingerprint.utf8),
        ])
    }

    /// A fresh nonce from the system's cryptographic random source.
    public static func makeNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: nonceByteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return Data(bytes)
    }

    /// Whether `signature` (base64url DER) is `publicKey`'s signature of
    /// `message`. Malformed input is simply not valid.
    public static func isValid(signature: String, of message: Data, by publicKey: P256.Signing.PublicKey) -> Bool {
        guard let der = CmxBase64URL.decode(signature),
              let ecdsa = try? P256.Signing.ECDSASignature(derRepresentation: der) else {
            return false
        }
        return publicKey.isValidSignature(ecdsa, for: message)
    }

    /// Decodes a base64url X9.63 P-256 public key from the wire.
    public static func publicKey(fromWire string: String) -> P256.Signing.PublicKey? {
        guard let data = CmxBase64URL.decode(string) else { return nil }
        return try? P256.Signing.PublicKey(x963Representation: data)
    }

    /// The wire form of a public key (base64url X9.63).
    public static func wire(_ publicKey: P256.Signing.PublicKey) -> String {
        CmxBase64URL.encode(publicKey.x963Representation)
    }

    private static func encode(label: String, fields: [Data]) -> Data {
        var data = Data(label.utf8)
        for field in fields {
            var length = UInt32(field.count).bigEndian
            withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
            data.append(field)
        }
        return data
    }
}
