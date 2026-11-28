import Foundation

/// A phone paired with this Mac, as the Mobile settings section lists it.
/// Foundation-only so the settings package stays independent of the host's
/// pairing types.
public struct MobilePairedDeviceSnapshot: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let pairedAt: Date
    public let lastSeenAt: Date?

    public init(id: String, name: String, pairedAt: Date, lastSeenAt: Date?) {
        self.id = id
        self.name = name
        self.pairedAt = pairedAt
        self.lastSeenAt = lastSeenAt
    }
}
