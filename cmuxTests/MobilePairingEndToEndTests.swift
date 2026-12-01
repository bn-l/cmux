import CMUXMobileCore
import CryptoKit
import Foundation
import Network
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The phone's real handshake code (``CmxDeviceHandshake`` in CMUXMobileCore)
/// against the Mac's real ``MobileHostService`` listener over TCP on loopback:
/// pairing from the offer, authenticating new connections, the gate, the
/// identity reply, and revocation of a live connection.
@MainActor
@Suite(.serialized) struct MobilePairingEndToEndTests {
    /// A minimal TCP ``CmxByteTransport`` for the test (the app's transport
    /// lives in an iOS package this target does not link).
    final class TCPTransport: CmxByteTransport, @unchecked Sendable {
        private let connection: NWConnection
        private let queue = DispatchQueue(label: "cmux-main10.e2e.tcp")

        init(host: String, port: Int) {
            connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        }

        func connect() async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let resumed = OSAllocatedUnfairLockBox()
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready: if resumed.claim() { continuation.resume() }
                    case let .failed(error), let .waiting(error): if resumed.claim() { continuation.resume(throwing: error) }
                    case .cancelled: if resumed.claim() { continuation.resume(throwing: CmxDeviceHandshakeError.connectionClosed) }
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        }

        func receive() async throws -> Data? {
            try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isComplete, error in
                    if let error { continuation.resume(throwing: error); return }
                    if let data, !data.isEmpty { continuation.resume(returning: data); return }
                    continuation.resume(returning: isComplete ? nil : Data())
                }
            }
        }

        func send(_ data: Data) async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        }

        func close() async { connection.cancel() }
    }

    final class OSAllocatedUnfairLockBox: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    struct Host {
        let port: Int
        let authenticator: MobileDeviceAuthenticator
    }

    /// Starts the real listener on loopback with a temp-dir authenticator.
    private func startHost() async throws -> Host {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-main10-e2e-\(UUID().uuidString)", isDirectory: true)
        let authenticator = MobileDeviceAuthenticator(
            hostKey: try MobilePairingStorage.loadOrCreateHostKey(at: directory.appendingPathComponent("host-key")),
            devices: try MobilePairedDeviceStore(fileURL: directory.appendingPathComponent("paired-devices.json"))
        )
        let service = MobileHostService.shared
        service.stop()
        UserDefaults.standard.set(true, forKey: MobileHostService.listeningEnabledDefaultsKey)
        UserDefaults.standard.set(Int.random(in: 49_200...60_000), forKey: MobileHostService.portDefaultsKey)
        MobileHostService.debugBindHostOverrideForTesting = "127.0.0.1"
        service.debugInstallAuthenticatorForTesting(authenticator)
        _ = await service.ensureListeningAndReady()
        let port = try #require(service.debugListenerPortForTesting(), "the mobile host listener did not bind on loopback")
        return Host(port: port, authenticator: authenticator)
    }

    private func stopHost() {
        MobileHostService.shared.stop()
        MobileHostService.shared.debugInstallAuthenticatorForTesting(nil)
        MobileHostService.debugBindHostOverrideForTesting = nil
        UserDefaults.standard.removeObject(forKey: MobileHostService.listeningEnabledDefaultsKey)
        UserDefaults.standard.removeObject(forKey: MobileHostService.portDefaultsKey)
    }

    private func connect(_ port: Int) async throws -> TCPTransport {
        let transport = TCPTransport(host: "127.0.0.1", port: port)
        try await transport.connect()
        return transport
    }

    /// Sends one raw request and returns the decoded response object.
    private func rawCall(_ transport: TCPTransport, method: String, params: [String: Any] = [:]) async throws -> [String: Any] {
        let request = try JSONSerialization.data(withJSONObject: ["id": "e2e-1", "method": method, "params": params])
        try await transport.send(try MobileSyncFrameCodec.encodeFrame(request))
        var buffer = Data()
        while true {
            guard let chunk = try await transport.receive() else { throw CmxDeviceHandshakeError.connectionClosed }
            buffer.append(chunk)
            if let frame = try MobileSyncFrameCodec.decodeFrames(from: &buffer).first {
                return try #require(try JSONSerialization.jsonObject(with: frame) as? [String: Any])
            }
        }
    }

    private func errorCode(_ response: [String: Any]) -> String? {
        (response["error"] as? [String: Any])?["code"] as? String
    }

    @Test func aPhonePairsFromTheOfferAndAuthenticatesNewConnections() async throws {
        // Arrange
        let host = try await startHost()
        defer { stopHost() }
        let made = try #require(MobileHostService.shared.makePairingOffer(), "no pairing offer while listening")
        let offer = try CmxLocalPairingOffer(urlString: made.offer.urlString, allowLoopback: true)
        let phoneKey = P256.Signing.PrivateKey()

        // Act: claim on one connection, authenticate on a fresh one.
        let claimConnection = try await connect(host.port)
        let claim = try await CmxDeviceHandshake.claim(over: claimConnection, offer: offer, key: phoneKey, deviceName: "E2E iPhone")
        await claimConnection.close()
        let pinnedHostKey = try #require(CmxDeviceAuthTranscript.publicKey(fromWire: claim.hostPublicKey))
        let session = try await connect(host.port)
        try await CmxDeviceHandshake.authenticate(over: session, deviceID: claim.deviceID, key: phoneKey, hostPublicKey: pinnedHostKey)
        let status = try await rawCall(session, method: "mobile.host.status")

        // Assert
        #expect(claim.hostKeyFingerprint == offer.hostKeyFingerprint)
        #expect(host.authenticator.devices.device(id: claim.deviceID)?.name == "E2E iPhone")
        let result = try #require(status["result"] as? [String: Any])
        #expect(result["mac_device_id"] as? String == offer.hostKeyFingerprint, "an authenticated status reply must carry the Mac's identity")
        await session.close()
    }

    @Test func protectedVerbsAreRefusedOnAConnectionThatHasNotAuthenticated() async throws {
        // Arrange
        let host = try await startHost()
        defer { stopHost() }
        let stranger = try await connect(host.port)

        // Act
        let input = try await rawCall(stranger, method: "mobile.terminal.input", params: ["text": "echo owned\n"])
        let status = try await rawCall(stranger, method: "mobile.host.status")

        // Assert
        #expect(errorCode(input) == "unauthorized")
        let result = try #require(status["result"] as? [String: Any])
        #expect(result["mac_device_id"] == nil, "an unauthenticated status reply leaked the Mac's identity")
        #expect(result["mac_display_name"] == nil)
        await stranger.close()
    }

    @Test func aSecondClaimWithTheSameCodeIsRefusedOverTheWire() async throws {
        let host = try await startHost()
        defer { stopHost() }
        let offer = try #require(MobileHostService.shared.makePairingOffer()?.offer)
        let first = try await connect(host.port)
        _ = try await CmxDeviceHandshake.claim(over: first, offer: offer, key: P256.Signing.PrivateKey(), deviceName: "A")
        await first.close()

        let second = try await connect(host.port)
        await #expect(throws: CmxDeviceHandshakeError.refused(code: "pairing_unavailable", message: "Open Pair… on the Mac and scan the new code.")) {
            _ = try await CmxDeviceHandshake.claim(over: second, offer: offer, key: P256.Signing.PrivateKey(), deviceName: "B")
        }
        await second.close()
        #expect(host.authenticator.devices.devices.count == 1)
    }

    @Test func thePhoneRejectsAHostWhoseKeyIsNotTheOneInTheCode() async throws {
        // Arrange: a valid code, but the QR's fingerprint names a different key.
        let host = try await startHost()
        defer { stopHost() }
        let real = try #require(MobileHostService.shared.makePairingOffer()?.offer)
        let tampered = CmxLocalPairingOffer(host: real.host, port: real.port, code: real.code,
                                            hostKeyFingerprint: CmxHostKeyFingerprint.of(P256.Signing.PrivateKey().publicKey))
        let connection = try await connect(host.port)

        // Act / Assert
        await #expect(throws: CmxDeviceHandshakeError.hostKeyMismatch) {
            _ = try await CmxDeviceHandshake.claim(over: connection, offer: tampered, key: P256.Signing.PrivateKey(), deviceName: "x")
        }
        await connection.close()
    }

    @Test func removingThePhoneClosesItsLiveConnection() async throws {
        // Arrange: a paired, authenticated session.
        let host = try await startHost()
        defer { stopHost() }
        let offer = try #require(MobileHostService.shared.makePairingOffer()?.offer)
        let phoneKey = P256.Signing.PrivateKey()
        let claimConnection = try await connect(host.port)
        let claim = try await CmxDeviceHandshake.claim(over: claimConnection, offer: offer, key: phoneKey, deviceName: "Doomed")
        await claimConnection.close()
        let session = try await connect(host.port)
        try await CmxDeviceHandshake.authenticate(over: session, deviceID: claim.deviceID, key: phoneKey,
                                                  hostPublicKey: try #require(CmxDeviceAuthTranscript.publicKey(fromWire: claim.hostPublicKey)))

        // Act
        try MobileHostService.shared.removePairedDevice(id: claim.deviceID)

        // Assert: the Mac closes the socket, so a read ends within 3 s (a
        // still-open socket would block it; closing our side releases it).
        let closed = await withTaskGroup(of: Bool?.self) { group in
            group.addTask { (try? await session.receive()) == nil }
            group.addTask { try? await Task.sleep(for: .seconds(3)); return nil }
            let first = await group.next() ?? nil
            await session.close()
            group.cancelAll()
            return first ?? false
        }
        #expect(closed, "the removed phone's connection stayed open")
        let reconnect = try await connect(host.port)
        await #expect(throws: CmxDeviceHandshakeError.self) {
            try await CmxDeviceHandshake.authenticate(over: reconnect, deviceID: claim.deviceID, key: phoneKey,
                                                      hostPublicKey: try #require(CmxDeviceAuthTranscript.publicKey(fromWire: claim.hostPublicKey)))
        }
        await reconnect.close()
    }
}
