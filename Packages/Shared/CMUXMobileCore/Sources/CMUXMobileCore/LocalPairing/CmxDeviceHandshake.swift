import CryptoKit
import Foundation

/// A key that signs for a phone: the Secure Enclave key on a device, a
/// software key in the simulator and in tests.
public protocol CmxDeviceSigningKey: Sendable {
    var devicePublicKey: P256.Signing.PublicKey { get }
    func signTranscript(_ message: Data) throws -> P256.Signing.ECDSASignature
}

extension P256.Signing.PrivateKey: CmxDeviceSigningKey {
    public var devicePublicKey: P256.Signing.PublicKey { publicKey }
    public func signTranscript(_ message: Data) throws -> P256.Signing.ECDSASignature {
        try signature(for: message)
    }
}

extension SecureEnclave.P256.Signing.PrivateKey: CmxDeviceSigningKey {
    public var devicePublicKey: P256.Signing.PublicKey { publicKey }
    public func signTranscript(_ message: Data) throws -> P256.Signing.ECDSASignature {
        try signature(for: message)
    }
}

/// Why a pairing claim or a connection handshake failed on the phone.
public enum CmxDeviceHandshakeError: Error, Equatable, Sendable {
    /// The Mac refused the request (e.g. `pairing_code_rejected`, `unauthorized`).
    case refused(code: String, message: String)
    /// The Mac's host key is not the one in the pairing code / pinned at pairing.
    case hostKeyMismatch
    /// The Mac's signature did not verify: whoever answered does not hold the key.
    case hostSignatureInvalid
    case malformedResponse
    case connectionClosed
}

/// What a successful pairing claim gives the phone to keep.
public struct CmxPairingClaim: Equatable, Sendable {
    public let deviceID: String
    /// Base64url X9.63 host public key, to pin for every later connection.
    public let hostPublicKey: String
    public let hostKeyFingerprint: String

    public init(deviceID: String, hostPublicKey: String, hostKeyFingerprint: String) {
        self.deviceID = deviceID
        self.hostPublicKey = hostPublicKey
        self.hostKeyFingerprint = hostKeyFingerprint
    }
}

/// The phone's half of local pairing (PLAN_ios_app_without_servers.md),
/// spoken over a freshly connected transport before anything else is sent.
/// It only trusts the Mac after checking the Mac's signature with the key
/// from the pairing code (claim) or the key pinned at pairing (every
/// connection).
public enum CmxDeviceHandshake {
    /// Claims a pairing offer: sends the one-time code and this phone's
    /// public key, then checks the answer came from the Mac whose key
    /// fingerprint the offer carries.
    public static func claim(
        over transport: any CmxByteTransport,
        offer: CmxLocalPairingOffer,
        key: any CmxDeviceSigningKey,
        deviceName: String
    ) async throws -> CmxPairingClaim {
        try await claim(
            over: transport,
            code: offer.code,
            expectedHostKeyFingerprint: offer.hostKeyFingerprint,
            key: key,
            deviceName: deviceName
        )
    }

    /// Claims a pairing with a one-time code. With `expectedHostKeyFingerprint`
    /// (QR pairing) the Mac's key must match it; with `nil` (a code typed by
    /// hand, without the fingerprint) the phone pins whichever key the Mac at
    /// that Tailscale address presents. Either way the Mac must sign the claim.
    public static func claim(
        over transport: any CmxByteTransport,
        code: String,
        expectedHostKeyFingerprint: String?,
        key: any CmxDeviceSigningKey,
        deviceName: String
    ) async throws -> CmxPairingClaim {
        let clientNonce = CmxDeviceAuthTranscript.makeNonce()
        var reader = FrameReader(transport: transport)
        let result = try await call(transport, &reader, method: "mobile.pair.claim", params: [
            "code": code,
            "device_public_key": CmxDeviceAuthTranscript.wire(key.devicePublicKey),
            "device_name": deviceName,
            "client_nonce": CmxBase64URL.encode(clientNonce),
        ])
        guard let deviceID = result["device_id"] as? String, !deviceID.isEmpty,
              let hostKeyWire = result["host_public_key"] as? String,
              let hostKey = CmxDeviceAuthTranscript.publicKey(fromWire: hostKeyWire),
              let signature = result["host_signature"] as? String else {
            throw CmxDeviceHandshakeError.malformedResponse
        }
        let fingerprint = CmxHostKeyFingerprint.of(hostKey)
        if let expectedHostKeyFingerprint,
           !CmxLocalPairingCode.constantTimeEquals(fingerprint, expectedHostKeyFingerprint) {
            throw CmxDeviceHandshakeError.hostKeyMismatch
        }
        let transcript = CmxDeviceAuthTranscript.pairClaim(clientNonce: clientNonce, devicePublicKey: key.devicePublicKey, deviceID: deviceID)
        guard CmxDeviceAuthTranscript.isValid(signature: signature, of: transcript, by: hostKey) else {
            throw CmxDeviceHandshakeError.hostSignatureInvalid
        }
        return CmxPairingClaim(deviceID: deviceID, hostPublicKey: hostKeyWire, hostKeyFingerprint: fingerprint)
    }

    /// Authenticates a new connection as the paired device `deviceID`.
    /// Throws unless the Mac proves it holds `hostPublicKey` and accepts this
    /// phone's proof.
    public static func authenticate(
        over transport: any CmxByteTransport,
        deviceID: String,
        key: any CmxDeviceSigningKey,
        hostPublicKey: P256.Signing.PublicKey
    ) async throws {
        let clientNonce = CmxDeviceAuthTranscript.makeNonce()
        var reader = FrameReader(transport: transport)
        let hello = try await call(transport, &reader, method: "mobile.auth.hello", params: [
            "device_id": deviceID,
            "client_nonce": CmxBase64URL.encode(clientNonce),
        ])
        guard let serverNonceString = hello["server_nonce"] as? String,
              let serverNonce = CmxBase64URL.decode(serverNonceString),
              serverNonce.count == CmxDeviceAuthTranscript.nonceByteCount,
              let hostSignature = hello["host_signature"] as? String else {
            throw CmxDeviceHandshakeError.malformedResponse
        }
        let helloTranscript = CmxDeviceAuthTranscript.hostHello(clientNonce: clientNonce, serverNonce: serverNonce, deviceID: deviceID)
        guard CmxDeviceAuthTranscript.isValid(signature: hostSignature, of: helloTranscript, by: hostPublicKey) else {
            throw CmxDeviceHandshakeError.hostSignatureInvalid
        }
        let proof = try key.signTranscript(CmxDeviceAuthTranscript.deviceProve(
            serverNonce: serverNonce,
            clientNonce: clientNonce,
            hostKeyFingerprint: CmxHostKeyFingerprint.of(hostPublicKey)
        ))
        let proved = try await call(transport, &reader, method: "mobile.auth.prove", params: [
            "device_signature": CmxBase64URL.encode(proof.derRepresentation),
        ])
        guard proved["device_id"] as? String == deviceID else {
            throw CmxDeviceHandshakeError.malformedResponse
        }
    }

    /// Sends one request and waits for its response, skipping anything else.
    private static func call(
        _ transport: any CmxByteTransport,
        _ reader: inout FrameReader,
        method: String,
        params: [String: Any]
    ) async throws -> [String: Any] {
        let id = "handshake-\(UUID().uuidString)"
        let request = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params])
        try await transport.send(try MobileSyncFrameCodec.encodeFrame(request))
        while true {
            let frame = try await reader.next()
            guard let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any] else {
                throw CmxDeviceHandshakeError.malformedResponse
            }
            guard object["id"] as? String == id else { continue }
            if object["ok"] as? Bool == true {
                guard let result = object["result"] as? [String: Any] else { throw CmxDeviceHandshakeError.malformedResponse }
                return result
            }
            let error = object["error"] as? [String: Any]
            throw CmxDeviceHandshakeError.refused(
                code: error?["code"] as? String ?? "unknown",
                message: error?["message"] as? String ?? ""
            )
        }
    }

    /// Reads whole frames from the transport during the handshake. The Mac
    /// sends nothing unsolicited before authentication, so no bytes are left
    /// behind for the session's read loop.
    private struct FrameReader {
        let transport: any CmxByteTransport
        var buffer = Data()
        var frames: [Data] = []

        mutating func next() async throws -> Data {
            while frames.isEmpty {
                guard let chunk = try await transport.receive(), !chunk.isEmpty else {
                    throw CmxDeviceHandshakeError.connectionClosed
                }
                buffer.append(chunk)
                frames = try MobileSyncFrameCodec.decodeFrames(from: &buffer)
            }
            return frames.removeFirst()
        }
    }
}
