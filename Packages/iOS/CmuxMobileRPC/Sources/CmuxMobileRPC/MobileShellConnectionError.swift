public import Foundation

/// Errors surfaced while connecting to or talking with a paired Mac over the
/// mobile-sync RPC transport.
public enum MobileShellConnectionError: LocalizedError {
    /// The server returned a response that could not be parsed.
    case invalidResponse
    /// The persistent transport closed.
    case connectionClosed
    /// A request exceeded its timeout deadline.
    case requestTimedOut
    /// A manual host did not advertise a secure route.
    case insecureManualRoute
    /// The Mac refused this phone (not paired, or the pairing was removed),
    /// or the host could not prove it is the paired Mac. The associated value
    /// is a user-facing message.
    case authorizationFailed(String)
    /// A server-reported RPC error: optional code plus a message.
    case rpcError(String?, String)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Invalid mobile sync response"
        case .connectionClosed:
            return "Mobile sync connection closed"
        case .requestTimedOut:
            return "Mobile sync request timed out"
        case .insecureManualRoute:
            return "Manual host did not advertise a secure mobile sync route"
        case let .authorizationFailed(message):
            return message
        case let .rpcError(_, message):
            return message
        }
    }
}
