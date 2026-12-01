public import Foundation

/// The shell store's seam onto a presence subscribe stream. This build has no
/// presence service, so only test fakes conform.
public protocol PresenceSubscribing: Sendable {
    /// Open one subscribe stream: a ``PresenceUpdate/snapshot(_:)`` first,
    /// then transition events. The stream finishes when the server closes it
    /// (e.g. the token-expiry deadline) and throws on transport or decode
    /// errors; the consumer owns reconnect policy.
    func subscribe() async throws -> AsyncThrowingStream<PresenceUpdate, any Error>
}
