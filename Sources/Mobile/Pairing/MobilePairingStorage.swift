import CryptoKit
import Foundation
import OSLog

private let mobilePairingStorageLog = Logger(subsystem: "com.cmuxterm.app", category: "mobile-pairing-storage")

/// Where the Mac keeps its pairing state: `<Application Support>/<bundle id>/mobile/`.
/// Per bundle id, so tagged Debug builds and tests never share the real app's
/// paired devices. Nothing here uses the keychain: the host key and the
/// paired-device list are files readable only by the user (0600, directory 0700).
enum MobilePairingStorage {
    static func defaultDirectory(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "no bundle identifier for the pairing directory"])
        }
        let support = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return support.appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent("mobile", isDirectory: true)
    }

    /// Creates `directory` (0700) if needed.
    static func ensureDirectory(_ directory: URL, fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    /// Atomically writes `data` to `url` and restricts it to the user (0600).
    static func writePrivately(_ data: Data, to url: URL, fileManager: FileManager = .default) throws {
        try ensureDirectory(url.deletingLastPathComponent(), fileManager: fileManager)
        try data.write(to: url, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// The Mac's P-256 host key at `url`, created on first use. A file that
    /// exists but does not hold a valid key is an error, never silently
    /// replaced: a new key would make every paired phone reject this Mac.
    static func loadOrCreateHostKey(at url: URL, fileManager: FileManager = .default) throws -> P256.Signing.PrivateKey {
        if fileManager.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            do {
                return try P256.Signing.PrivateKey(rawRepresentation: data)
            } catch {
                mobilePairingStorageLog.error("host key at \(url.path, privacy: .public) is unreadable (\(data.count, privacy: .public) bytes); refusing to replace it")
                throw error
            }
        }
        let key = P256.Signing.PrivateKey()
        try writePrivately(key.rawRepresentation, to: url, fileManager: fileManager)
        mobilePairingStorageLog.notice("created mobile host key at \(url.path, privacy: .public)")
        return key
    }
}
