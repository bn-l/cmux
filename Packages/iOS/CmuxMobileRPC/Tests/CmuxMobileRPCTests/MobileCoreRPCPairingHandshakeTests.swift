import CMUXMobileCore
import CryptoKit
import Foundation
import Testing
@testable import CmuxMobileRPC

/// The RPC client proves the phone's pairing on every new connection before
/// any request uses it, and refuses hosts that can't prove the pinned key.
@Suite struct MobileCoreRPCPairingHandshakeTests {
    /// A scripted Mac: answers the pairing handshake with `signingKey`
    /// (verifying the phone's proof against `devicePublicKey`), answers every
    /// other request with an empty result, and records what it was sent.
    final class PairedHostTransport: CmxByteTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [[String: Any]] = []
        private var challenge: (clientNonce: Data, serverNonce: Data, deviceID: String)?
        private let replies: AsyncStream<Data>
        private let replyContinuation: AsyncStream<Data>.Continuation
        private let signingKey: P256.Signing.PrivateKey
        private let devicePublicKey: P256.Signing.PublicKey
        private let verifyingHostKey: P256.Signing.PublicKey

        /// - Parameter verifyingHostKey: the key the phone pinned; the proof the
        ///   phone signs names its fingerprint.
        init(signingKey: P256.Signing.PrivateKey, devicePublicKey: P256.Signing.PublicKey, verifyingHostKey: P256.Signing.PublicKey) {
            self.signingKey = signingKey
            self.devicePublicKey = devicePublicKey
            self.verifyingHostKey = verifyingHostKey
            (replies, replyContinuation) = AsyncStream<Data>.makeStream()
        }

        var methods: [String] { lock.withLock { requests.compactMap { $0["method"] as? String } } }
        var sentAnyAuthObject: Bool { lock.withLock { requests.contains { $0["auth"] != nil } } }

        func connect() async throws {}
        func close() async { replyContinuation.finish() }

        func receive() async throws -> Data? {
            for await reply in replies { return reply }
            return nil
        }

        func send(_ data: Data) async throws {
            var buffer = data
            for frame in try MobileSyncFrameCodec.decodeFrames(from: &buffer) {
                let request = try #require(try JSONSerialization.jsonObject(with: frame) as? [String: Any])
                lock.withLock { requests.append(request) }
                let reply = try respond(to: request)
                replyContinuation.yield(try MobileSyncFrameCodec.encodeFrame(try JSONSerialization.data(withJSONObject: reply)))
            }
        }

        private func respond(to request: [String: Any]) throws -> [String: Any] {
            let params = request["params"] as? [String: Any] ?? [:]
            var reply: [String: Any] = ["id": request["id"] ?? NSNull()]
            switch request["method"] as? String {
            case "mobile.auth.hello":
                let clientNonce = CmxBase64URL.decode(params["client_nonce"] as? String ?? "") ?? Data()
                let serverNonce = CmxDeviceAuthTranscript.makeNonce()
                let deviceID = params["device_id"] as? String ?? ""
                lock.withLock { challenge = (clientNonce, serverNonce, deviceID) }
                let signature = try signingKey.signature(for: CmxDeviceAuthTranscript.hostHello(clientNonce: clientNonce, serverNonce: serverNonce, deviceID: deviceID))
                reply["ok"] = true
                reply["result"] = ["server_nonce": CmxBase64URL.encode(serverNonce), "host_signature": CmxBase64URL.encode(signature.derRepresentation)]
            case "mobile.auth.prove":
                let pending = lock.withLock { challenge }
                let valid = pending.map { pending in
                    CmxDeviceAuthTranscript.isValid(
                        signature: params["device_signature"] as? String ?? "",
                        of: CmxDeviceAuthTranscript.deviceProve(serverNonce: pending.serverNonce, clientNonce: pending.clientNonce, hostKeyFingerprint: CmxHostKeyFingerprint.of(verifyingHostKey)),
                        by: devicePublicKey
                    )
                } ?? false
                if valid {
                    reply["ok"] = true
                    reply["result"] = ["device_id": pending?.deviceID ?? ""]
                } else {
                    reply["ok"] = false
                    reply["error"] = ["code": "unauthorized", "message": "bad proof"]
                }
            default:
                reply["ok"] = true
                reply["result"] = [String: Any]()
            }
            return reply
        }
    }

    private let route: CmxAttachRoute
    private let ticket: CmxAttachTicket
    private let hostKey = P256.Signing.PrivateKey()
    private let deviceKey = P256.Signing.PrivateKey()

    init() throws {
        route = try hostPortRoute(kind: .debugLoopback, host: "127.0.0.1", port: 59_200)
        ticket = try CmxAttachTicket(
            workspaceID: "",
            terminalID: nil,
            macDeviceID: "paired-mac",
            macDisplayName: nil,
            routes: [route],
            expiresAt: nil
        )
    }

    private func client(host: PairedHostTransport, credential: CmxDevicePairingCredential?) -> MobileCoreRPCClient {
        let runtime = TestMobileSyncRuntime(
            transportFactory: FixedTransportFactory(transport: host),
            pairingCredential: { macDeviceID in macDeviceID == "paired-mac" ? credential : nil },
            rpcRequestTimeoutNanoseconds: 5_000_000_000
        )
        return MobileCoreRPCClient(runtime: runtime, route: route, ticket: ticket)
    }

    @Test func eachConnectionAuthenticatesBeforeItsFirstRequest() async throws {
        // Arrange
        let host = PairedHostTransport(signingKey: hostKey, devicePublicKey: deviceKey.publicKey, verifyingHostKey: hostKey.publicKey)
        let credential = CmxDevicePairingCredential(deviceID: "device-1", hostPublicKey: hostKey.publicKey, signingKey: deviceKey)
        let rpc = client(host: host, credential: credential)

        // Act
        _ = try await rpc.sendRequest(try MobileCoreRPCClient.requestData(method: "mobile.workspace.list"))
        await rpc.disconnect()

        // Assert
        #expect(host.methods == ["mobile.auth.hello", "mobile.auth.prove", "mobile.workspace.list"])
        #expect(!host.sentAnyAuthObject, "requests must not carry credentials")
    }

    @Test func connectAuthenticatesWithoutSendingARequest() async throws {
        // Arrange
        let host = PairedHostTransport(signingKey: hostKey, devicePublicKey: deviceKey.publicKey, verifyingHostKey: hostKey.publicKey)
        let credential = CmxDevicePairingCredential(deviceID: "device-1", hostPublicKey: hostKey.publicKey, signingKey: deviceKey)
        let rpc = client(host: host, credential: credential)

        // Act
        try await rpc.connect()
        try await rpc.connect()
        let methodsAfterConnect = host.methods
        _ = try await rpc.sendRequest(try MobileCoreRPCClient.requestData(method: "mobile.workspace.list"))
        await rpc.disconnect()

        // Assert: one handshake, reused by the later request.
        #expect(methodsAfterConnect == ["mobile.auth.hello", "mobile.auth.prove"])
        #expect(host.methods == ["mobile.auth.hello", "mobile.auth.prove", "mobile.workspace.list"])
    }

    @Test func anUnpairedPhoneSendsNothing() async throws {
        // Arrange
        let host = PairedHostTransport(signingKey: hostKey, devicePublicKey: deviceKey.publicKey, verifyingHostKey: hostKey.publicKey)
        let rpc = client(host: host, credential: nil)

        // Act / Assert
        await #expect {
            _ = try await rpc.sendRequest(try MobileCoreRPCClient.requestData(method: "mobile.workspace.list"))
        } throws: { error in
            guard case .authorizationFailed? = error as? MobileShellConnectionError else { return false }
            return true
        }
        #expect(host.methods.isEmpty)
    }

    @Test func anImpostorHostGetsNeitherAProofNorTheRequest() async throws {
        // Arrange: the phone pinned `hostKey`; the host answering signs with another key.
        let impostorKey = P256.Signing.PrivateKey()
        let host = PairedHostTransport(signingKey: impostorKey, devicePublicKey: deviceKey.publicKey, verifyingHostKey: hostKey.publicKey)
        let credential = CmxDevicePairingCredential(deviceID: "device-1", hostPublicKey: hostKey.publicKey, signingKey: deviceKey)
        let rpc = client(host: host, credential: credential)

        // Act / Assert
        await #expect {
            _ = try await rpc.sendRequest(try MobileCoreRPCClient.requestData(method: "mobile.terminal.input", params: ["text": "secret"]))
        } throws: { error in
            guard case .authorizationFailed? = error as? MobileShellConnectionError else { return false }
            return true
        }
        #expect(host.methods == ["mobile.auth.hello"], "the phone kept talking to a host that failed to prove its key")
    }
}
