public import CMUXMobileCore
internal import CmuxMobileShellModel
internal import CmuxMobileSupport
public import Foundation
internal import os

/// A multiplexed RPC client over a single persistent transport to a paired Mac.
///
/// Every new connection proves this phone's pairing with
/// ``CmxDeviceHandshake/authenticate(over:deviceID:key:hostPublicKey:)``
/// before any request uses it (PLAN_ios_app_without_servers.md, phase 2):
/// the Mac authorizes the connection, so requests carry no credentials.
///
/// All stored properties are immutable `let`s of `Sendable` types (the session
/// is an actor), so this is genuinely `Sendable` without opting out of checking.
public final class MobileCoreRPCClient: MobileSyncing, Sendable {
    /// How a new connection is authenticated before requests use it.
    public enum ConnectionAuthentication: Sendable {
        /// The pairing handshake with this Mac's credential (production).
        case pairingHandshake
        /// A caller-supplied step, for tests of connection mechanics with
        /// scripted transports that do not speak the handshake.
        case custom(@Sendable (_ transport: any CmxByteTransport) async throws -> Void)
    }

    private let runtime: any MobileSyncRuntime
    private let route: CmxAttachRoute
    private let ticket: CmxAttachTicket
    /// The route bundle this client connects with.
    public var attachTicket: CmxAttachTicket { ticket }
    // `internal` (not `private`) so `@testable import` can observe session
    // queue state from tests, instead of exposing a debug hook in production.
    let session: MobileCoreRPCSession

    /// Create a client bound to one route of a paired Mac.
    /// - Parameters:
    ///   - runtime: Transport factory, pairing credentials, timeouts, clock.
    ///   - route: The route this client connects over.
    ///   - ticket: The paired Mac's route bundle; its `macDeviceID` (the host
    ///     key fingerprint) selects the pairing credential.
    public init(
        runtime: any MobileSyncRuntime,
        route: CmxAttachRoute,
        ticket: CmxAttachTicket,
        connectionAuthentication: ConnectionAuthentication = .pairingHandshake,
        connectAttemptRegistry: MobileRPCConnectAttemptRegistry = MobileRPCConnectAttemptRegistry(),
        abandonedConnectCleanupTimeoutNanoseconds: UInt64 = 1_000_000_000,
        lateAbandonedConnectCloseTimeoutNanoseconds: UInt64 = 5_000_000_000
    ) {
        self.runtime = runtime
        self.route = route
        self.ticket = ticket
        self.session = MobileCoreRPCSession(
            connectAttemptKey: route.mobileRPCConnectAttemptKey,
            connectAttemptRegistry: connectAttemptRegistry,
            abandonedConnectCleanupTimeoutNanoseconds: abandonedConnectCleanupTimeoutNanoseconds,
            lateAbandonedConnectCloseTimeoutNanoseconds: lateAbandonedConnectCloseTimeoutNanoseconds,
            makeTransport: { [route, runtime] in
                try runtime.transportFactory.makeTransport(for: route)
            },
            authenticate: { [runtime, macDeviceID = ticket.macDeviceID] transport in
                switch connectionAuthentication {
                case .pairingHandshake:
                    try await Self.authenticate(transport, runtime: runtime, macDeviceID: macDeviceID)
                case let .custom(authenticate):
                    try await authenticate(transport)
                }
            }
        )
    }

    /// Tear down the persistent transport (called when the client is replaced
    /// or the Mac is forgotten).
    public func disconnect() async {
        await session.tearDown(error: .connectionClosed)
    }

    /// Subscribe to server-pushed events. Returns a stream of envelopes
    /// matching any of the requested topics. Cancel by terminating iteration.
    public func subscribe(to topics: Set<String>) async -> AsyncStream<MobileEventEnvelope> {
        await session.addEventListener(topics: topics).stream
    }

    /// Build a JSON-RPC request frame with the given method and params.
    public static func requestData(
        method: String,
        params: [String: Any] = [:],
        id: String = UUID().uuidString
    ) throws -> Data {
        let request: [String: Any] = [
            "id": id,
            "method": method,
            "params": params,
        ]
        return try JSONSerialization.data(withJSONObject: request)
    }

    /// Opens the connection and runs its authentication step, without
    /// sending a request. The timeout is a hard deadline for both.
    public func connect(timeoutNanoseconds: UInt64? = nil) async throws {
        let deadline = RPCRequestDeadline(
            timeoutNanoseconds: timeoutNanoseconds ?? runtime.rpcRequestTimeoutNanoseconds
        )
        try await session.connect(deadlineUptimeNanoseconds: deadline.uptimeNanoseconds)
    }

    /// Sends one JSON-RPC request over the paired Mac connection. The timeout
    /// is a hard end-to-end deadline covering connection setup (including the
    /// pairing handshake) and the response wait.
    public func sendRequest(_ requestData: Data, timeoutNanoseconds: UInt64? = nil) async throws -> Data {
        let deadline = RPCRequestDeadline(
            timeoutNanoseconds: timeoutNanoseconds ?? runtime.rpcRequestTimeoutNanoseconds
        )
        // Multiplexed over a persistent transport: each request gets a unique
        // id and the session's reader task routes the response back here.
        let (id, request) = try Self.requestWithGuaranteedID(requestData)
        try Task.checkCancellation()
        return try await session.send(
            payload: request,
            requestID: id,
            deadlineUptimeNanoseconds: deadline.uptimeNanoseconds
        )
    }

    /// Proves this phone's pairing on `transport`. Failures map onto the
    /// shell's connection errors: an unpaired phone or an impostor host is an
    /// authorization failure the UI explains; a dropped socket stays retryable.
    static func authenticate(
        _ transport: any CmxByteTransport,
        runtime: any MobileSyncRuntime,
        macDeviceID: String
    ) async throws {
        guard let credential = await runtime.pairingCredentials.credential(forMac: macDeviceID) else {
            throw MobileShellConnectionError.authorizationFailed(Self.notPairedMessage)
        }
        do {
            try await CmxDeviceHandshake.authenticate(
                over: transport,
                deviceID: credential.deviceID,
                key: credential.signingKey,
                hostPublicKey: credential.hostPublicKey
            )
        } catch let error as CmxDeviceHandshakeError {
            switch error {
            case .connectionClosed:
                throw MobileShellConnectionError.connectionClosed
            case .refused(code: "unauthorized", _):
                throw MobileShellConnectionError.authorizationFailed(Self.notPairedMessage)
            case let .refused(code, message):
                throw MobileShellConnectionError.rpcError(code, message)
            case .hostKeyMismatch, .hostSignatureInvalid:
                throw MobileShellConnectionError.authorizationFailed(L10n.string(
                    "mobile.pairing.hostIdentityMismatch",
                    defaultValue: "The computer at this address is not the Mac this iPhone paired with."
                ))
            case .malformedResponse:
                throw MobileShellConnectionError.invalidResponse
            }
        }
    }

    private static var notPairedMessage: String {
        L10n.string(
            "mobile.pairing.notPaired",
            defaultValue: "This iPhone is no longer paired with that Mac. Pair it again from Settings > Mobile on the Mac."
        )
    }

    private static func requestWithGuaranteedID(_ requestData: Data) throws -> (String, Data) {
        guard var dict = try JSONSerialization.jsonObject(with: requestData) as? [String: Any] else {
            throw MobileShellConnectionError.invalidResponse
        }
        if let existing = dict["id"] as? String, !existing.isEmpty {
            return (existing, requestData)
        }
        let id = UUID().uuidString
        dict["id"] = id
        return (id, try JSONSerialization.data(withJSONObject: dict))
    }
}

private extension CmxAttachRoute {
    var mobileRPCConnectAttemptKey: String {
        "\(kind.rawValue)|\(id)|\(endpoint.logDescription)"
    }
}
