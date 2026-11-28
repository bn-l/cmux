import CMUXMobileCore
import CryptoKit
import Foundation

// Copied from `Packages/iOS/CmuxMobileShell/Tests/CmuxMobileShellTests/TestPairedMac.swift`
// (test targets cannot share code across packages). Adapted so a test can
// script a second Mac: `init(hostKey:deviceKey:)`, and the credentials type is
// named for this target.

/// A scripted Mac's identity for these tests: its host key, the device id it
/// gave this phone, the phone's device key and a valid one-time code. The fake
/// hosts use it to answer the device handshake the way the real Mac does
/// (`Sources/Mobile/Pairing/MobileDeviceAuthenticator.swift`), so every
/// feature test connects through the real authentication.
struct TestPairedMac: Sendable {
    static let shared = TestPairedMac()

    let hostKey: P256.Signing.PrivateKey
    /// The phone's key as this Mac knows it. A phone has one key for every
    /// Mac, so a second scripted Mac shares ``shared``'s.
    let deviceKey: P256.Signing.PrivateKey
    let deviceID = "test-device"
    let pairingCode = CmxLocalPairingCode.generate()

    init(hostKey: P256.Signing.PrivateKey = .init(), deviceKey: P256.Signing.PrivateKey = .init()) {
        self.hostKey = hostKey
        self.deviceKey = deviceKey
    }

    /// Another Mac this phone can pair with: its own host key and code, the
    /// same phone key.
    static func anotherMac() -> TestPairedMac {
        TestPairedMac(deviceKey: shared.deviceKey)
    }

    /// The Mac's id on the phone (its host key fingerprint).
    var macDeviceID: String { CmxHostKeyFingerprint.of(hostKey.publicKey) }

    /// The `cmux-benp://pair` URL the Mac's pairing window would show for a
    /// listener on `host:port`.
    func offerURL(host: String = "127.0.0.1", port: Int, code: String? = nil, fingerprint: String? = nil) -> String {
        CmxLocalPairingOffer(
            host: host,
            port: port,
            code: code ?? pairingCode,
            hostKeyFingerprint: fingerprint ?? macDeviceID
        ).urlString
    }
}

/// The phone's pairing credentials in tests. Holds the shared device key and
/// any saved claims. With `pairedWithEveryMac` every Mac id is answered with
/// ``TestPairedMac/shared``'s credential (a phone that already paired with the
/// scripted Mac); without it only a successful claim lets the phone in.
actor TestPairingCredentials: CmxPairingCredentialProviding {
    nonisolated let deviceName = "Test iPhone"
    private let mac: TestPairedMac
    private let pairedWithEveryMac: Bool
    private var saved: [String: CmxPairingClaim] = [:]
    private(set) var forgotten: [String] = []

    init(mac: TestPairedMac = .shared, pairedWithEveryMac: Bool = true) {
        self.mac = mac
        self.pairedWithEveryMac = pairedWithEveryMac
    }

    func credential(forMac macDeviceID: String) async -> CmxDevicePairingCredential? {
        if let claim = saved[macDeviceID],
           let hostKey = CmxDeviceAuthTranscript.publicKey(fromWire: claim.hostPublicKey) {
            return CmxDevicePairingCredential(deviceID: claim.deviceID, hostPublicKey: hostKey, signingKey: mac.deviceKey)
        }
        guard pairedWithEveryMac, !forgotten.contains(macDeviceID) else { return nil }
        return CmxDevicePairingCredential(deviceID: mac.deviceID, hostPublicKey: mac.hostKey.publicKey, signingKey: mac.deviceKey)
    }

    func deviceSigningKey() async throws -> any CmxDeviceSigningKey { mac.deviceKey }

    func save(_ claim: CmxPairingClaim) async throws {
        saved[claim.hostKeyFingerprint] = claim
    }

    func forget(macDeviceID: String) async {
        saved[macDeviceID] = nil
        forgotten.append(macDeviceID)
    }

    func savedClaims() -> [CmxPairingClaim] { Array(saved.values) }
}

/// The scripted Mac's half of the handshake on one connection. Requests other
/// than the handshake must wait for ``isAuthenticated``; the fake transports
/// answer them with `unauthorized` until then, like the real Mac.
struct TestHandshakeResponder {
    let mac: TestPairedMac
    private var clientNonce: Data?
    private var serverNonce: Data?
    private(set) var isAuthenticated = false

    init(mac: TestPairedMac = .shared) {
        self.mac = mac
    }

    /// The reply frame for a handshake request, or `nil` when `request` is not
    /// part of the handshake.
    mutating func reply(to request: [String: Any]?) -> Data? {
        let id = request?["id"] as? String
        let params = request?["params"] as? [String: Any] ?? [:]
        switch request?["method"] as? String {
        case "mobile.pair.claim":
            guard params["code"] as? String == mac.pairingCode else {
                return Self.errorFrame(id: id, code: "pairing_code_rejected", message: "pairing code rejected")
            }
            guard let nonce = (params["client_nonce"] as? String).flatMap(CmxBase64URL.decode),
                  let deviceKey = (params["device_public_key"] as? String).flatMap(CmxDeviceAuthTranscript.publicKey(fromWire:)) else {
                return Self.errorFrame(id: id, code: "invalid_params", message: "malformed claim")
            }
            let transcript = CmxDeviceAuthTranscript.pairClaim(clientNonce: nonce, devicePublicKey: deviceKey, deviceID: mac.deviceID)
            return Self.resultFrame(id: id, result: [
                "device_id": mac.deviceID,
                "host_public_key": CmxDeviceAuthTranscript.wire(mac.hostKey.publicKey),
                "host_signature": sign(transcript),
            ])
        case "mobile.auth.hello":
            guard params["device_id"] as? String == mac.deviceID,
                  let nonce = (params["client_nonce"] as? String).flatMap(CmxBase64URL.decode) else {
                return Self.errorFrame(id: id, code: "unauthorized", message: "unknown device")
            }
            let server = CmxDeviceAuthTranscript.makeNonce()
            clientNonce = nonce
            serverNonce = server
            return Self.resultFrame(id: id, result: [
                "server_nonce": CmxBase64URL.encode(server),
                "host_signature": sign(CmxDeviceAuthTranscript.hostHello(clientNonce: nonce, serverNonce: server, deviceID: mac.deviceID)),
            ])
        case "mobile.auth.prove":
            guard let clientNonce, let serverNonce,
                  let signature = params["device_signature"] as? String,
                  CmxDeviceAuthTranscript.isValid(
                      signature: signature,
                      of: CmxDeviceAuthTranscript.deviceProve(serverNonce: serverNonce, clientNonce: clientNonce, hostKeyFingerprint: mac.macDeviceID),
                      by: mac.deviceKey.publicKey
                  ) else {
                return Self.errorFrame(id: id, code: "unauthorized", message: "proof rejected")
            }
            isAuthenticated = true
            return Self.resultFrame(id: id, result: ["device_id": mac.deviceID])
        default:
            return nil
        }
    }

    /// The `unauthorized` reply the Mac sends for a request on an
    /// unauthenticated connection.
    static func unauthorizedFrame(for request: [String: Any]?) -> Data {
        errorFrame(id: request?["id"] as? String, code: "unauthorized", message: "connection is not authenticated")
    }

    private func sign(_ message: Data) -> String {
        // P-256 signing of an in-memory message cannot fail.
        CmxBase64URL.encode(try! mac.hostKey.signature(for: message).derRepresentation)
    }

    private static func resultFrame(id: String?, result: [String: Any]) -> Data {
        frame(["id": id ?? UUID().uuidString, "ok": true, "result": result])
    }

    private static func errorFrame(id: String?, code: String, message: String) -> Data {
        frame(["id": id ?? UUID().uuidString, "ok": false, "error": ["code": code, "message": message]])
    }

    private static func frame(_ envelope: [String: Any]) -> Data {
        // Encoding a JSON object of strings and nested dictionaries cannot fail.
        try! MobileSyncFrameCodec.encodeFrame(JSONSerialization.data(withJSONObject: envelope))
    }
}
