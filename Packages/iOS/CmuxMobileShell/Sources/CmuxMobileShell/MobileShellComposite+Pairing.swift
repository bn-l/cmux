import CMUXMobileCore
import CmuxMobileRPC
import CmuxMobileShellModel
import CmuxMobileSupport
import Foundation
import os

private let pairingLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.cmux.ios",
    category: "pairing"
)

/// Local pairing (PLAN_ios_app_without_servers.md): claiming a Mac's one-time
/// code, and building the route bundle a paired Mac's connections use. Every
/// connection built from such a bundle proves the pairing with the stored
/// credential (``MobileCoreRPCClient``), so the bundle itself carries no
/// credentials.
@MainActor
extension MobileShellComposite {
    func boundedPairingRequestTimeoutNanoseconds(
        runtime: any MobileSyncRuntime,
        attemptStartedAt: Date
    ) -> UInt64 {
        let requestTimeout = runtime.pairingRequestTimeoutNanoseconds
        let attemptTimeout = runtime.pairingAttemptTimeoutNanoseconds
        guard attemptTimeout > 0 else {
            return requestTimeout
        }

        let elapsedSeconds = max(0, runtime.now().timeIntervalSince(attemptStartedAt))
        let elapsedNanoseconds = UInt64((elapsedSeconds * 1_000_000_000).rounded(.up))
        guard elapsedNanoseconds < attemptTimeout else {
            return 0
        }
        return min(requestTimeout, attemptTimeout - elapsedNanoseconds)
    }

    /// Whether this build has a transport for `route`'s kind. Previews (no
    /// runtime) dial nothing, so they accept every route.
    func canDial(_ route: CmxAttachRoute) -> Bool {
        runtime?.supportedRouteKinds.contains(route.kind) ?? true
    }

    /// The route bundle for the paired Mac `macDeviceID` (its host key
    /// fingerprint) at `host:port`.
    func pairedMacTicket(name: String, host: String, port: Int, macDeviceID: String) throws -> CmxAttachTicket {
        try CmxAttachTicket(
            workspaceID: "",
            terminalID: nil,
            macDeviceID: macDeviceID,
            macDisplayName: name.isEmpty ? host : name,
            routes: [try Self.manualHostRoute(host: host, port: port)]
        )
    }

    /// Pairs with the Mac at `route` using its one-time `code`, stores the
    /// credential, and returns the paired Mac's route bundle.
    ///
    /// The claim is the authentication step of one RPC connection, so it gets
    /// the session's deadline and its guard against piling up stuck connects.
    /// The shell's normal connect then authenticates a fresh connection with
    /// the stored credential.
    ///
    /// `expectedHostKeyFingerprint` comes from a scanned QR code; a code typed
    /// by hand has none, and the phone pins the key the Mac at that Tailscale
    /// address presents.
    func claimPairing(
        route: CmxAttachRoute,
        code: String,
        expectedHostKeyFingerprint: String?,
        displayName: String,
        attemptStartedAt: Date?
    ) async throws -> CmxAttachTicket {
        guard let runtime else {
            throw MobileShellConnectionError.connectionClosed
        }
        guard case let .hostPort(host, port) = route.endpoint else {
            throw MobileShellConnectionError.invalidResponse
        }
        let timeout = attemptStartedAt.map { boundedPairingRequestTimeoutNanoseconds(runtime: runtime, attemptStartedAt: $0) }
            ?? runtime.pairingRequestTimeoutNanoseconds
        guard timeout > 0 else { throw MobileShellConnectionError.requestTimedOut }
        let credentials = runtime.pairingCredentials
        let result = PairingClaimResult()
        let client = MobileCoreRPCClient(
            runtime: runtime,
            route: route,
            ticket: try CmxAttachTicket(workspaceID: "", terminalID: nil, macDeviceID: "", macDisplayName: displayName, routes: [route]),
            connectionAuthentication: .custom { transport in
                await result.set(try await CmxDeviceHandshake.claim(
                    over: transport,
                    code: code,
                    expectedHostKeyFingerprint: expectedHostKeyFingerprint,
                    key: try await credentials.deviceSigningKey(),
                    deviceName: credentials.deviceName
                ))
            },
            connectAttemptRegistry: connectAttemptRegistry
        )
        do {
            try await client.connect(timeoutNanoseconds: timeout)
        } catch {
            await client.disconnect()
            pairingLog.error("pairing claim failed: \(String(describing: error), privacy: .public)")
            throw Self.pairingClaimError(error)
        }
        await client.disconnect()
        guard let claim = await result.claim else {
            throw MobileShellConnectionError.invalidResponse
        }
        try await credentials.save(claim)
        pairingLog.notice("paired with mac=\(claim.hostKeyFingerprint, privacy: .public)")
        return try pairedMacTicket(name: displayName, host: host, port: port, macDeviceID: claim.hostKeyFingerprint)
    }

    /// Maps a failed claim onto the shell's connection errors with copy that
    /// says what to do.
    static func pairingClaimError(_ error: any Error) -> any Error {
        guard let handshakeError = error as? CmxDeviceHandshakeError else { return error }
        switch handshakeError {
        case .refused(code: "pairing_code_rejected", _):
            return MobileShellConnectionError.authorizationFailed(L10n.string(
                "mobile.pairing.codeRejected",
                defaultValue: "That pairing code is not valid. Check it against the code on the Mac."
            ))
        case .refused(code: "pairing_unavailable", _):
            return MobileShellConnectionError.authorizationFailed(L10n.string(
                "mobile.pairing.codeExpired",
                defaultValue: "That code expired or was already used. Click New Code in the Mac's pairing window and try again."
            ))
        case let .refused(code, message):
            return MobileShellConnectionError.rpcError(code, message)
        case .hostKeyMismatch, .hostSignatureInvalid:
            return MobileShellConnectionError.authorizationFailed(L10n.string(
                "mobile.pairing.claimHostMismatch",
                defaultValue: "The computer at this address is not the Mac that showed this pairing code."
            ))
        case .connectionClosed:
            return MobileShellConnectionError.connectionClosed
        case .malformedResponse:
            return MobileShellConnectionError.invalidResponse
        }
    }
}

/// Carries the claim out of the connection's authentication step.
private actor PairingClaimResult {
    private(set) var claim: CmxPairingClaim?

    func set(_ claim: CmxPairingClaim) {
        self.claim = claim
    }
}
