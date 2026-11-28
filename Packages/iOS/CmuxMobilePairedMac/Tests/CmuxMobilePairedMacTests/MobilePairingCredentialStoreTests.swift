import CMUXMobileCore
import CryptoKit
import Foundation
import Testing
@testable import CmuxMobilePairedMac

/// The phone's pairing credentials on disk (software key: host tests have no
/// Secure Enclave key to use).
@Suite struct MobilePairingCredentialStoreTests {
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-main10-credentials-\(UUID().uuidString)", isDirectory: true)

    private func store() -> MobilePairingCredentialStore {
        MobilePairingCredentialStore(directory: directory, deviceName: "Test iPhone", keyStorage: .software)
    }

    private func claim(hostKey: P256.Signing.PrivateKey = P256.Signing.PrivateKey(), deviceID: String = "device-1") -> CmxPairingClaim {
        CmxPairingClaim(
            deviceID: deviceID,
            hostPublicKey: CmxDeviceAuthTranscript.wire(hostKey.publicKey),
            hostKeyFingerprint: CmxHostKeyFingerprint.of(hostKey.publicKey)
        )
    }

    @Test func aSavedClaimIsFoundByItsFingerprintAfterReopening() async throws {
        // Arrange
        let hostKey = P256.Signing.PrivateKey()
        let saved = claim(hostKey: hostKey)
        try await store().save(saved)

        // Act
        let reopened = store()
        let credential = try #require(await reopened.credential(forMac: saved.hostKeyFingerprint))

        // Assert
        #expect(credential.deviceID == "device-1")
        #expect(credential.hostPublicKey.x963Representation == hostKey.publicKey.x963Representation)
        #expect(credential.macDeviceID == saved.hostKeyFingerprint)
        #expect(await reopened.credential(forMac: "some-other-mac") == nil)
    }

    @Test func theDeviceKeyIsCreatedOnceAndReusedAcrossLaunches() async throws {
        let first = try await store().deviceSigningKey()
        let second = try await store().deviceSigningKey()
        #expect(first.devicePublicKey.x963Representation == second.devicePublicKey.x963Representation)
    }

    @Test func forgettingAMacRemovesOnlyItsCredential() async throws {
        // Arrange
        let kept = claim(deviceID: "kept")
        let dropped = claim(deviceID: "dropped")
        let credentials = store()
        try await credentials.save(kept)
        try await credentials.save(dropped)

        // Act
        await credentials.forget(macDeviceID: dropped.hostKeyFingerprint)

        // Assert (also through a fresh instance reading the file)
        #expect(await store().credential(forMac: dropped.hostKeyFingerprint) == nil)
        #expect(await store().credential(forMac: kept.hostKeyFingerprint)?.deviceID == "kept")
    }

    @Test func filesAreReadableOnlyByTheUser() async throws {
        try await store().save(claim())
        _ = try await store().deviceSigningKey()
        for name in ["pairing-credentials.json", "device-key"] {
            let mode = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)[.posixPermissions] as? Int
            #expect(mode == 0o600, "\(name) mode is \(String(mode ?? -1, radix: 8))")
        }
    }

    @Test func aCorruptCredentialsFileMeansNotPairedRatherThanACrash() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{garbage".utf8).write(to: directory.appendingPathComponent("pairing-credentials.json"))
        #expect(await store().credential(forMac: "anything") == nil)
    }

    @Test func aDeviceBuildUsesTheSecureEnclave() {
        // The default is decided at compile time; host tests and the simulator
        // see the software path, device builds the Secure Enclave.
        #if os(iOS) && !targetEnvironment(simulator)
        #expect(MobilePairingCredentialStore.KeyStorage.platformDefault == .secureEnclave)
        #else
        #expect(MobilePairingCredentialStore.KeyStorage.platformDefault == .software)
        #endif
    }
}
