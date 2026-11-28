import CryptoKit
import Foundation
import Testing
@testable import CMUXMobileCore

/// The phone refuses a host that can't prove it holds the pinned key, using a
/// scripted host that answers with whatever the test hands it.
@Suite struct CmxDeviceHandshakeTests {
    /// Answers each request frame with `respond(method, params)`.
    final class ScriptedHost: CmxByteTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var outbox: [Data] = []
        private let respond: (String, [String: Any]) -> [String: Any]

        init(respond: @escaping (String, [String: Any]) -> [String: Any]) { self.respond = respond }

        func connect() async throws {}
        func close() async {}

        func send(_ data: Data) async throws {
            var buffer = data
            for frame in try MobileSyncFrameCodec.decodeFrames(from: &buffer) {
                let request = try #require(try JSONSerialization.jsonObject(with: frame) as? [String: Any])
                var reply = respond(request["method"] as? String ?? "", request["params"] as? [String: Any] ?? [:])
                reply["id"] = request["id"]
                let encoded = try MobileSyncFrameCodec.encodeFrame(try JSONSerialization.data(withJSONObject: reply))
                lock.withLock { outbox.append(encoded) }
            }
        }

        func receive() async throws -> Data? {
            return lock.withLock { outbox.isEmpty ? nil : outbox.removeFirst() }
        }
    }

    @Test func aHelloSignedByTheWrongKeyIsRejectedBeforeTheDeviceSignsAnything() async throws {
        // Arrange: the phone pinned `pinned`, but the host answers with `impostor`.
        let pinned = P256.Signing.PrivateKey()
        let impostor = P256.Signing.PrivateKey()
        var proveRequests = 0
        let host = ScriptedHost { method, params in
            switch method {
            case "mobile.auth.hello":
                let clientNonce = CmxBase64URL.decode(params["client_nonce"] as? String ?? "") ?? Data()
                let serverNonce = CmxDeviceAuthTranscript.makeNonce()
                let message = CmxDeviceAuthTranscript.hostHello(clientNonce: clientNonce, serverNonce: serverNonce, deviceID: params["device_id"] as? String ?? "")
                let signature = try! impostor.signature(for: message)
                return ["ok": true, "result": ["server_nonce": CmxBase64URL.encode(serverNonce), "host_signature": CmxBase64URL.encode(signature.derRepresentation)]]
            default:
                proveRequests += 1
                return ["ok": true, "result": ["device_id": "d"]]
            }
        }

        // Act / Assert
        await #expect(throws: CmxDeviceHandshakeError.hostSignatureInvalid) {
            try await CmxDeviceHandshake.authenticate(over: host, deviceID: "d", key: P256.Signing.PrivateKey(), hostPublicKey: pinned.publicKey)
        }
        #expect(proveRequests == 0, "the phone sent a proof to a host it had not verified")
    }

    @Test func aCorrectlySignedHelloIsAccepted() async throws {
        // Arrange: the control case for the test above.
        let hostKey = P256.Signing.PrivateKey()
        let host = ScriptedHost { method, params in
            guard method == "mobile.auth.hello" else { return ["ok": true, "result": ["device_id": "d"]] }
            let clientNonce = CmxBase64URL.decode(params["client_nonce"] as? String ?? "") ?? Data()
            let serverNonce = CmxDeviceAuthTranscript.makeNonce()
            let signature = try! hostKey.signature(for: CmxDeviceAuthTranscript.hostHello(clientNonce: clientNonce, serverNonce: serverNonce, deviceID: "d"))
            return ["ok": true, "result": ["server_nonce": CmxBase64URL.encode(serverNonce), "host_signature": CmxBase64URL.encode(signature.derRepresentation)]]
        }

        // Act / Assert
        try await CmxDeviceHandshake.authenticate(over: host, deviceID: "d", key: P256.Signing.PrivateKey(), hostPublicKey: hostKey.publicKey)
    }

    @Test func aRefusalSurfacesTheHostsCode() async {
        let host = ScriptedHost { _, _ in ["ok": false, "error": ["code": "unauthorized", "message": "This device is not paired with this Mac."]] }
        await #expect(throws: CmxDeviceHandshakeError.refused(code: "unauthorized", message: "This device is not paired with this Mac.")) {
            try await CmxDeviceHandshake.authenticate(over: host, deviceID: "d", key: P256.Signing.PrivateKey(), hostPublicKey: P256.Signing.PrivateKey().publicKey)
        }
    }
}
