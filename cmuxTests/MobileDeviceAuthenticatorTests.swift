import CMUXMobileCore
import CryptoKit
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Account-free pairing on the Mac (PLAN_ios_app_without_servers.md,
/// phase 2), driven end to end with real P-256 keys, as a phone would.
@MainActor
@Suite(.serialized) struct MobileDeviceAuthenticatorTests {
    /// A phone: its key, and the helpers to speak the three verbs.
    struct Phone {
        let key = P256.Signing.PrivateKey()

        func claimParams(code: String, nonce: Data = CmxDeviceAuthTranscript.makeNonce(), name: String = "Test iPhone") -> [String: Any] {
            [
                "code": code,
                "device_public_key": CmxDeviceAuthTranscript.wire(key.publicKey),
                "device_name": name,
                "client_nonce": CmxBase64URL.encode(nonce),
            ]
        }

        func proveSignature(serverNonce: Data, clientNonce: Data, hostKeyFingerprint: String) throws -> String {
            let message = CmxDeviceAuthTranscript.deviceProve(serverNonce: serverNonce, clientNonce: clientNonce, hostKeyFingerprint: hostKeyFingerprint)
            return CmxBase64URL.encode(try key.signature(for: message).derRepresentation)
        }
    }

    final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

    struct Fixture {
        let directory: URL
        let hostKey: P256.Signing.PrivateKey
        let clock: Clock
        let authenticator: MobileDeviceAuthenticator
    }

    private func makeFixture() throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-main10-pairing-\(UUID().uuidString)", isDirectory: true)
        let hostKey = try MobilePairingStorage.loadOrCreateHostKey(at: directory.appendingPathComponent("host-key"))
        let store = try MobilePairedDeviceStore(fileURL: directory.appendingPathComponent("paired-devices.json"))
        let clock = Clock()
        let authenticator = MobileDeviceAuthenticator(hostKey: hostKey, devices: store, now: { clock.now })
        return Fixture(directory: directory, hostKey: hostKey, clock: clock, authenticator: authenticator)
    }

    private func ok(_ result: MobileHostRPCResult, sourceLocation: SourceLocation = #_sourceLocation) -> [String: Any]? {
        guard case let .ok(payload) = result, let object = payload as? [String: Any] else {
            Issue.record("expected ok, got \(result)", sourceLocation: sourceLocation)
            return nil
        }
        return object
    }

    private func errorCode(_ result: MobileHostRPCResult) -> String? {
        guard case let .failure(error) = result else { return nil }
        return error.code
    }

    /// Pairs `phone` and runs hello/prove on `connection`; returns the device id.
    private func pairAndAuthenticate(_ phone: Phone, on connection: UUID, in fixture: Fixture) throws -> String {
        let code = fixture.authenticator.issuePairingCode().code
        let claimed = try #require(ok(fixture.authenticator.handle(method: "mobile.pair.claim", params: phone.claimParams(code: code), connectionID: connection)))
        let deviceID = try #require(claimed["device_id"] as? String)
        try authenticate(phone, deviceID: deviceID, on: connection, in: fixture)
        return deviceID
    }

    private func authenticate(_ phone: Phone, deviceID: String, on connection: UUID, in fixture: Fixture) throws {
        let clientNonce = CmxDeviceAuthTranscript.makeNonce()
        let hello = try #require(ok(fixture.authenticator.handle(method: "mobile.auth.hello", params: ["device_id": deviceID, "client_nonce": CmxBase64URL.encode(clientNonce)], connectionID: connection)))
        let serverNonce = try #require(CmxBase64URL.decode(hello["server_nonce"] as? String ?? ""))
        let signature = try phone.proveSignature(serverNonce: serverNonce, clientNonce: clientNonce, hostKeyFingerprint: fixture.authenticator.hostKeyFingerprint)
        _ = try #require(ok(fixture.authenticator.handle(method: "mobile.auth.prove", params: ["device_signature": signature], connectionID: connection)))
    }

    // MARK: Pairing and handshake

    @Test func pairingAndHandshakeAuthorizeOnlyThatConnection() throws {
        // Arrange
        let fixture = try makeFixture()
        let phone = Phone()
        let connection = UUID()
        let otherConnection = UUID()
        let code = fixture.authenticator.issuePairingCode().code
        let clientNonce = CmxDeviceAuthTranscript.makeNonce()

        // Act: claim
        let claimed = try #require(ok(fixture.authenticator.handle(
            method: "mobile.pair.claim",
            params: phone.claimParams(code: code, nonce: clientNonce),
            connectionID: connection
        )))

        // Assert: the phone can verify it reached the Mac behind the QR code.
        let deviceID = try #require(claimed["device_id"] as? String)
        let hostPublicKey = try #require(CmxDeviceAuthTranscript.publicKey(fromWire: claimed["host_public_key"] as? String ?? ""))
        #expect(CmxHostKeyFingerprint.of(hostPublicKey) == fixture.authenticator.hostKeyFingerprint)
        #expect(CmxDeviceAuthTranscript.isValid(
            signature: claimed["host_signature"] as? String ?? "",
            of: CmxDeviceAuthTranscript.pairClaim(clientNonce: clientNonce, devicePublicKey: phone.key.publicKey, deviceID: deviceID),
            by: hostPublicKey
        ), "the pair.claim host signature does not verify")
        #expect(fixture.authenticator.authorizedDeviceID(connectionID: connection) == nil, "claiming alone must not authorize")

        // Act: hello + prove
        try authenticate(phone, deviceID: deviceID, on: connection, in: fixture)

        // Assert
        #expect(fixture.authenticator.authorizedDeviceID(connectionID: connection) == deviceID)
        #expect(fixture.authenticator.authorizedDeviceID(connectionID: otherConnection) == nil)
        #expect(fixture.authenticator.devices.device(id: deviceID)?.lastSeenAt == fixture.clock.now)
    }

    @Test func helloSignatureProvesTheHostToThePhone() throws {
        // Arrange
        let fixture = try makeFixture()
        let phone = Phone()
        let deviceID = try pairAndAuthenticate(phone, on: UUID(), in: fixture)
        let clientNonce = CmxDeviceAuthTranscript.makeNonce()

        // Act
        let hello = try #require(ok(fixture.authenticator.handle(method: "mobile.auth.hello", params: ["device_id": deviceID, "client_nonce": CmxBase64URL.encode(clientNonce)], connectionID: UUID())))

        // Assert
        let serverNonce = try #require(CmxBase64URL.decode(hello["server_nonce"] as? String ?? ""))
        #expect(serverNonce.count == CmxDeviceAuthTranscript.nonceByteCount)
        #expect(CmxDeviceAuthTranscript.isValid(
            signature: hello["host_signature"] as? String ?? "",
            of: CmxDeviceAuthTranscript.hostHello(clientNonce: clientNonce, serverNonce: serverNonce, deviceID: deviceID),
            by: fixture.hostKey.publicKey
        ))
    }

    // MARK: The one-time code

    @Test func aPairingCodeWorksOnlyOnce() throws {
        let fixture = try makeFixture()
        let code = fixture.authenticator.issuePairingCode().code
        _ = try #require(ok(fixture.authenticator.handle(method: "mobile.pair.claim", params: Phone().claimParams(code: code), connectionID: UUID())))

        let second = fixture.authenticator.handle(method: "mobile.pair.claim", params: Phone().claimParams(code: code), connectionID: UUID())

        #expect(errorCode(second) == "pairing_unavailable")
        #expect(fixture.authenticator.devices.devices.count == 1)
    }

    @Test func anExpiredCodeIsRefused() throws {
        let fixture = try makeFixture()
        let code = fixture.authenticator.issuePairingCode().code
        fixture.clock.now = fixture.clock.now.addingTimeInterval(MobilePairingCodeIssuer.lifetime + 1)

        let result = fixture.authenticator.handle(method: "mobile.pair.claim", params: Phone().claimParams(code: code), connectionID: UUID())

        #expect(errorCode(result) == "pairing_unavailable")
        #expect(fixture.authenticator.devices.devices.isEmpty)
    }

    @Test func wrongGuessesBurnTheCode() throws {
        // Arrange
        let fixture = try makeFixture()
        let code = fixture.authenticator.issuePairingCode().code

        // Act: the maximum number of wrong guesses, then the right code.
        var outcomes: [String?] = []
        for _ in 0..<MobilePairingCodeIssuer.maximumFailedAttempts {
            outcomes.append(errorCode(fixture.authenticator.handle(method: "mobile.pair.claim", params: Phone().claimParams(code: CmxLocalPairingCode.generate()), connectionID: UUID())))
        }
        let late = fixture.authenticator.handle(method: "mobile.pair.claim", params: Phone().claimParams(code: code), connectionID: UUID())

        // Assert
        #expect(outcomes.dropLast().allSatisfy { $0 == "pairing_code_rejected" })
        #expect(errorCode(late) == "pairing_unavailable", "the real code still worked after the code was burned")
        #expect(fixture.authenticator.devices.devices.isEmpty)
    }

    @Test func withdrawingTheCodeRefusesClaims() throws {
        let fixture = try makeFixture()
        let code = fixture.authenticator.issuePairingCode().code
        fixture.authenticator.withdrawPairingCode()
        #expect(errorCode(fixture.authenticator.handle(method: "mobile.pair.claim", params: Phone().claimParams(code: code), connectionID: UUID())) == "pairing_unavailable")
    }

    // MARK: Adversarial handshakes

    @Test func aDeviceSignatureFromAnotherConnectionIsRejected() throws {
        // Arrange: a legitimate phone's proof for connection A, replayed on B.
        let fixture = try makeFixture()
        let phone = Phone()
        let deviceID = try pairAndAuthenticate(phone, on: UUID(), in: fixture)
        let connectionA = UUID()
        let connectionB = UUID()
        let nonceA = CmxDeviceAuthTranscript.makeNonce()
        let helloA = try #require(ok(fixture.authenticator.handle(method: "mobile.auth.hello", params: ["device_id": deviceID, "client_nonce": CmxBase64URL.encode(nonceA)], connectionID: connectionA)))
        let serverNonceA = try #require(CmxBase64URL.decode(helloA["server_nonce"] as? String ?? ""))
        let proofForA = try phone.proveSignature(serverNonce: serverNonceA, clientNonce: nonceA, hostKeyFingerprint: fixture.authenticator.hostKeyFingerprint)
        _ = fixture.authenticator.handle(method: "mobile.auth.hello", params: ["device_id": deviceID, "client_nonce": CmxBase64URL.encode(nonceA)], connectionID: connectionB)

        // Act
        let replayed = fixture.authenticator.handle(method: "mobile.auth.prove", params: ["device_signature": proofForA], connectionID: connectionB)

        // Assert
        #expect(errorCode(replayed) == "unauthorized")
        #expect(fixture.authenticator.authorizedDeviceID(connectionID: connectionB) == nil)
    }

    @Test func aProofSignedByAnotherKeyFailsAndNeedsAFreshHello() throws {
        // Arrange
        let fixture = try makeFixture()
        let phone = Phone()
        let deviceID = try pairAndAuthenticate(phone, on: UUID(), in: fixture)
        let attacker = Phone()
        let connection = UUID()
        let nonce = CmxDeviceAuthTranscript.makeNonce()
        let hello = try #require(ok(fixture.authenticator.handle(method: "mobile.auth.hello", params: ["device_id": deviceID, "client_nonce": CmxBase64URL.encode(nonce)], connectionID: connection)))
        let serverNonce = try #require(CmxBase64URL.decode(hello["server_nonce"] as? String ?? ""))

        // Act
        let forged = fixture.authenticator.handle(method: "mobile.auth.prove", params: ["device_signature": try attacker.proveSignature(serverNonce: serverNonce, clientNonce: nonce, hostKeyFingerprint: fixture.authenticator.hostKeyFingerprint)], connectionID: connection)
        let honestButLate = fixture.authenticator.handle(method: "mobile.auth.prove", params: ["device_signature": try phone.proveSignature(serverNonce: serverNonce, clientNonce: nonce, hostKeyFingerprint: fixture.authenticator.hostKeyFingerprint)], connectionID: connection)

        // Assert
        #expect(errorCode(forged) == "unauthorized")
        #expect(errorCode(honestButLate) == "unauthorized", "a challenge must allow one proof attempt only")
        #expect(fixture.authenticator.authorizedDeviceID(connectionID: connection) == nil)
    }

    @Test func helloForAnUnknownDeviceIsRefused() throws {
        let fixture = try makeFixture()
        let result = fixture.authenticator.handle(method: "mobile.auth.hello", params: ["device_id": UUID().uuidString, "client_nonce": CmxBase64URL.encode(CmxDeviceAuthTranscript.makeNonce())], connectionID: UUID())
        #expect(errorCode(result) == "unauthorized")
    }

    @Test func proveWithoutHelloIsRefused() throws {
        let fixture = try makeFixture()
        let result = fixture.authenticator.handle(method: "mobile.auth.prove", params: ["device_signature": "AAAA"], connectionID: UUID())
        #expect(errorCode(result) == "unauthorized")
    }

    @Test func malformedParametersAreRejectedBeforeTouchingTheCode() throws {
        let fixture = try makeFixture()
        let code = fixture.authenticator.issuePairingCode().code
        let phone = Phone()
        var shortNonce = phone.claimParams(code: code)
        shortNonce["client_nonce"] = CmxBase64URL.encode(Data(repeating: 1, count: 8))
        var badKey = phone.claimParams(code: code)
        badKey["device_public_key"] = "AAAA"
        var missingCode = phone.claimParams(code: code)
        missingCode.removeValue(forKey: "code")
        for params in [shortNonce, badKey, missingCode] {
            #expect(errorCode(fixture.authenticator.handle(method: "mobile.pair.claim", params: params, connectionID: UUID())) == "invalid_params")
        }
        #expect(fixture.authenticator.hasLivePairingCode, "malformed claims must not burn or consume the code")
    }

    // MARK: Revocation

    @Test func removingADeviceRevokesItsConnectionsImmediately() throws {
        // Arrange
        let fixture = try makeFixture()
        let connection = UUID()
        let deviceID = try pairAndAuthenticate(Phone(), on: connection, in: fixture)

        // Act
        let closed = try fixture.authenticator.removeDevice(deviceID)

        // Assert
        #expect(closed == [connection])
        #expect(fixture.authenticator.authorizedDeviceID(connectionID: connection) == nil)
        #expect(fixture.authenticator.devices.devices.isEmpty)
    }

    // MARK: Service gate

    @Test func theServiceGateFollowsTheConnectionsAuthentication() throws {
        // Arrange
        let fixture = try makeFixture()
        MobileHostService.shared.debugInstallAuthenticatorForTesting(fixture.authenticator)
        defer { MobileHostService.shared.debugInstallAuthenticatorForTesting(nil) }
        let authenticated = UUID()
        let stranger = UUID()
        _ = try pairAndAuthenticate(Phone(), on: authenticated, in: fixture)
        let request = MobileHostRPCRequest(id: 1, method: "mobile.terminal.input", params: ["text": "ls\n"])

        // Act / Assert
        #expect(MobileHostService.shared.debugAuthorizationError(for: request, connectionID: authenticated) == nil)
        guard case let .failure(error)? = MobileHostService.shared.debugAuthorizationError(for: request, connectionID: stranger) else {
            Issue.record("an unauthenticated connection was allowed to send terminal input")
            return
        }
        #expect(error.code == "unauthorized")
    }

    // MARK: Storage

    @Test func pairedDevicesSurviveReloadAndFilesArePrivate() throws {
        // Arrange
        let fixture = try makeFixture()
        let deviceID = try pairAndAuthenticate(Phone(), on: UUID(), in: fixture)
        let listURL = fixture.directory.appendingPathComponent("paired-devices.json")
        let keyURL = fixture.directory.appendingPathComponent("host-key")

        // Act
        let reloaded = try MobilePairedDeviceStore(fileURL: listURL)
        let reloadedKey = try MobilePairingStorage.loadOrCreateHostKey(at: keyURL)

        // Assert
        #expect(reloaded.device(id: deviceID) != nil)
        #expect(reloadedKey.rawRepresentation == fixture.hostKey.rawRepresentation, "the host key changed on reload")
        for url in [listURL, keyURL] {
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
            #expect(mode == 0o600, "\(url.lastPathComponent) mode is \(String(mode ?? -1, radix: 8))")
        }
        let directoryMode = try FileManager.default.attributesOfItem(atPath: fixture.directory.path)[.posixPermissions] as? Int
        #expect(directoryMode == 0o700)
    }

    @Test func corruptPairingFilesAreErrorsNotSilentResets() throws {
        let fixture = try makeFixture()
        let keyURL = fixture.directory.appendingPathComponent("host-key")
        let listURL = fixture.directory.appendingPathComponent("paired-devices.json")
        try Data("garbage".utf8).write(to: keyURL)
        try Data("{not json".utf8).write(to: listURL)

        #expect(throws: (any Error).self) { try MobilePairingStorage.loadOrCreateHostKey(at: keyURL) }
        #expect(throws: (any Error).self) { try MobilePairedDeviceStore(fileURL: listURL) }
        #expect(try Data(contentsOf: keyURL) == Data("garbage".utf8), "the unreadable host key was overwritten")
    }

    @Test func deviceNamesAreSanitized() {
        #expect(MobilePairedDeviceStore.sanitizedName("  Ben's iPhone\n") == "Ben's iPhone")
        #expect(MobilePairedDeviceStore.sanitizedName("evil\u{1b}[31mred") == "evil[31mred")
        #expect(MobilePairedDeviceStore.sanitizedName("") == "iPhone")
        #expect(MobilePairedDeviceStore.sanitizedName(String(repeating: "x", count: 500)).count == 64)
    }
}
