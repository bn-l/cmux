public import CMUXMobileCore
import CryptoKit
public import Foundation
import os

private let credentialStoreLog = Logger(subsystem: "dev.cmux.ios", category: "pairing-credentials")

/// This phone's pairing state, kept as files in its own Application Support
/// folder. Nothing uses the keychain (PLAN_ios_app_without_servers.md):
/// - `device-key`: on a device, the Secure Enclave key's `dataRepresentation`,
///   an encrypted blob only this phone's Secure Enclave can use; in the
///   simulator (no Secure Enclave) and in host tests, a software key.
/// - `pairing-credentials.json`: per paired Mac, the device id the Mac
///   assigned this phone and the Mac's pinned host public key (public data).
///
/// Files are protected until first unlock, so a background reconnect works
/// while the phone is locked.
public actor MobilePairingCredentialStore: CmxPairingCredentialProviding {
    /// How the device key is held.
    public enum KeyStorage: Sendable {
        case secureEnclave
        case software

        /// Secure Enclave on a physical device; software in the simulator and
        /// on macOS (tests). Decided at compile time, so a device build can
        /// never take the software path.
        public static var platformDefault: KeyStorage {
            #if os(iOS) && !targetEnvironment(simulator)
            .secureEnclave
            #else
            .software
            #endif
        }
    }

    private struct Entry: Codable, Equatable {
        let macDeviceID: String
        let deviceID: String
        let hostPublicKey: String
    }

    public nonisolated let deviceName: String
    private let directory: URL
    private let keyStorage: KeyStorage
    private var signingKey: (any CmxDeviceSigningKey)?
    private var entries: [String: Entry]?

    public init(directory: URL, deviceName: String, keyStorage: KeyStorage = .platformDefault) {
        self.directory = directory
        self.deviceName = deviceName
        self.keyStorage = keyStorage
    }

    /// `<Application Support>/cmux/pairing`.
    public static func defaultDirectory(fileManager: FileManager = .default) throws -> URL {
        try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("cmux", isDirectory: true)
            .appendingPathComponent("pairing", isDirectory: true)
    }

    public func credential(forMac macDeviceID: String) async -> CmxDevicePairingCredential? {
        do {
            guard let entry = try loadEntries()[macDeviceID],
                  let hostKey = CmxDeviceAuthTranscript.publicKey(fromWire: entry.hostPublicKey) else {
                return nil
            }
            return CmxDevicePairingCredential(deviceID: entry.deviceID, hostPublicKey: hostKey, signingKey: try loadSigningKey())
        } catch {
            credentialStoreLog.error("credential lookup failed for \(macDeviceID, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    public func deviceSigningKey() async throws -> any CmxDeviceSigningKey {
        try loadSigningKey()
    }

    public func save(_ claim: CmxPairingClaim) async throws {
        var updated = try loadEntries()
        updated[claim.hostKeyFingerprint] = Entry(
            macDeviceID: claim.hostKeyFingerprint,
            deviceID: claim.deviceID,
            hostPublicKey: claim.hostPublicKey
        )
        try write(JSONEncoder().encode(Array(updated.values).sorted { $0.macDeviceID < $1.macDeviceID }), to: credentialsURL)
        entries = updated
        credentialStoreLog.notice("saved pairing credential for \(claim.hostKeyFingerprint, privacy: .public)")
    }

    public func forget(macDeviceID: String) async {
        do {
            var updated = try loadEntries()
            guard updated.removeValue(forKey: macDeviceID) != nil else { return }
            try write(JSONEncoder().encode(Array(updated.values).sorted { $0.macDeviceID < $1.macDeviceID }), to: credentialsURL)
            entries = updated
        } catch {
            credentialStoreLog.error("forgetting \(macDeviceID, privacy: .public) failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Files

    private var credentialsURL: URL { directory.appendingPathComponent("pairing-credentials.json") }
    private var keyURL: URL { directory.appendingPathComponent("device-key") }

    private func loadEntries() throws -> [String: Entry] {
        if let entries { return entries }
        guard FileManager.default.fileExists(atPath: credentialsURL.path) else {
            entries = [:]
            return [:]
        }
        let decoded = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: credentialsURL))
        let loaded = Dictionary(decoded.map { ($0.macDeviceID, $0) }, uniquingKeysWith: { _, last in last })
        entries = loaded
        return loaded
    }

    private func loadSigningKey() throws -> any CmxDeviceSigningKey {
        if let signingKey { return signingKey }
        let key: any CmxDeviceSigningKey
        if FileManager.default.fileExists(atPath: keyURL.path) {
            let data = try Data(contentsOf: keyURL)
            switch keyStorage {
            case .secureEnclave: key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: data)
            case .software: key = try P256.Signing.PrivateKey(rawRepresentation: data)
            }
        } else {
            switch keyStorage {
            case .secureEnclave:
                let created = try SecureEnclave.P256.Signing.PrivateKey()
                try write(created.dataRepresentation, to: keyURL)
                key = created
            case .software:
                let created = P256.Signing.PrivateKey()
                try write(created.rawRepresentation, to: keyURL)
                key = created
            }
            credentialStoreLog.notice("created device key (\(String(describing: self.keyStorage), privacy: .public))")
        }
        signingKey = key
        return key
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }
}
