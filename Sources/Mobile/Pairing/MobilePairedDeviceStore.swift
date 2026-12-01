import CMUXMobileCore
import CryptoKit
import Foundation
import OSLog

private let pairedDeviceStoreLog = Logger(subsystem: "com.cmuxterm.app", category: "mobile-paired-devices")

/// A phone paired with this Mac. Only the phone's public key is stored, so the
/// file holds no secret.
struct MobilePairedDevice: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var name: String
    /// Base64url X9.63 P-256 public key (``CmxDeviceAuthTranscript/wire(_:)``).
    let publicKey: String
    let pairedAt: Date
    var lastSeenAt: Date?
}

extension Notification.Name {
    /// Posted on the main queue whenever the paired-device list changes.
    static let mobilePairedDevicesDidChange = Notification.Name("cmux.mobilePairedDevicesDidChange")
}

/// The phones paired with this Mac, persisted as JSON in
/// ``MobilePairingStorage``'s directory (0600).
@MainActor
final class MobilePairedDeviceStore {
    private let fileURL: URL
    private(set) var devices: [MobilePairedDevice]

    /// Loads the list at `fileURL`. A missing file is an empty list; a file
    /// that exists but can't be decoded is an error (nothing is overwritten,
    /// so a corrupt list never silently unpairs or re-pairs anything).
    init(fileURL: URL) throws {
        self.fileURL = fileURL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            let data = try Data(contentsOf: fileURL)
            do {
                devices = try Self.decoder.decode([MobilePairedDevice].self, from: data)
            } catch {
                pairedDeviceStoreLog.error("paired-device list at \(fileURL.path, privacy: .public) is unreadable: \(String(describing: error), privacy: .public)")
                throw error
            }
        } else {
            devices = []
        }
    }

    func device(id: String) -> MobilePairedDevice? {
        devices.first { $0.id == id }
    }

    /// Adds a newly paired phone and persists the list.
    func add(name: String, publicKey: P256.Signing.PublicKey, now: Date = Date()) throws -> MobilePairedDevice {
        let device = MobilePairedDevice(
            id: UUID().uuidString,
            name: Self.sanitizedName(name),
            publicKey: CmxDeviceAuthTranscript.wire(publicKey),
            pairedAt: now,
            lastSeenAt: nil
        )
        try persist(devices + [device])
        pairedDeviceStoreLog.notice("paired device \(device.id, privacy: .public) name=\(device.name, privacy: .public)")
        return device
    }

    /// Removes a phone. Returns whether it was paired.
    @discardableResult
    func remove(id: String) throws -> Bool {
        guard devices.contains(where: { $0.id == id }) else { return false }
        try persist(devices.filter { $0.id != id })
        pairedDeviceStoreLog.notice("removed paired device \(id, privacy: .public)")
        return true
    }

    /// Records that `id` just authenticated.
    func markSeen(id: String, now: Date = Date()) throws {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        var updated = devices
        updated[index].lastSeenAt = now
        try persist(updated)
    }

    /// The phone's self-reported name, trimmed to one printable line of at
    /// most 64 characters ("iPhone" when empty).
    static func sanitizedName(_ raw: String) -> String {
        let printable = raw.unicodeScalars
            .filter { !CharacterSet.controlCharacters.contains($0) }
            .map(String.init).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return printable.isEmpty ? "iPhone" : String(printable.prefix(64))
    }

    private func persist(_ updated: [MobilePairedDevice]) throws {
        try MobilePairingStorage.writePrivately(try Self.encoder.encode(updated), to: fileURL)
        devices = updated
        NotificationCenter.default.post(name: .mobilePairedDevicesDidChange, object: nil)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
