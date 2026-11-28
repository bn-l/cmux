import CMUXMobileCore
import CryptoKit
import Foundation
import OSLog

private let deviceAuthLog = Logger(subsystem: "com.cmuxterm.app", category: "mobile-device-auth")

/// Decides which connections belong to a paired phone
/// (PLAN_ios_app_without_servers.md, phase 2). It answers the three
/// unauthenticated verbs and tracks each connection's handshake:
///
/// - `mobile.pair.claim {code, device_public_key, device_name, client_nonce}`:
///   consumes the live one-time code, stores the phone's public key, and
///   answers `{device_id, host_public_key, host_signature}`.
/// - `mobile.auth.hello {device_id, client_nonce}` →
///   `{server_nonce, host_signature}`.
/// - `mobile.auth.prove {device_signature}` → `{device_id}`; the connection is
///   then authorized as that device until it closes or the device is removed.
///
/// Signed messages are ``CmxDeviceAuthTranscript``'s. Nonces are 32 random
/// bytes, keys and signatures base64url.
@MainActor
final class MobileDeviceAuthenticator {
    nonisolated static let methods: Set<String> = ["mobile.pair.claim", "mobile.auth.hello", "mobile.auth.prove"]

    private enum ConnectionState {
        case challenged(deviceID: String, clientNonce: Data, serverNonce: Data)
        case authorized(deviceID: String)
    }

    let devices: MobilePairedDeviceStore
    let hostKeyFingerprint: String
    private let hostKey: P256.Signing.PrivateKey
    private let now: () -> Date
    private var pairingCode = MobilePairingCodeIssuer()
    private var states: [UUID: ConnectionState] = [:]

    init(hostKey: P256.Signing.PrivateKey, devices: MobilePairedDeviceStore, now: @escaping () -> Date = Date.init) {
        self.hostKey = hostKey
        self.hostKeyFingerprint = CmxHostKeyFingerprint.of(hostKey.publicKey)
        self.devices = devices
        self.now = now
    }

    // MARK: Pairing code

    /// Issues the code for a newly opened pairing window, replacing any live one.
    func issuePairingCode() -> (code: String, expiresAt: Date) {
        let issued = pairingCode.issue(now: now())
        deviceAuthLog.notice("pairing code issued, expires \(issued.expiresAt.formatted(.iso8601), privacy: .public)")
        return issued
    }

    /// Withdraws the live code (the pairing window closed).
    func withdrawPairingCode() {
        pairingCode.withdraw()
    }

    var hasLivePairingCode: Bool { pairingCode.isLive(now: now()) }

    // MARK: Connections

    /// The paired device a connection has proven to be, or `nil`. A device
    /// removed after the connection authenticated no longer counts.
    func authorizedDeviceID(connectionID: UUID) -> String? {
        guard case let .authorized(deviceID)? = states[connectionID] else { return nil }
        return devices.device(id: deviceID) == nil ? nil : deviceID
    }

    func connectionClosed(_ connectionID: UUID) {
        states.removeValue(forKey: connectionID)
    }

    /// Unpairs `deviceID` and returns the connections authenticated as it, so
    /// the caller can close them.
    func removeDevice(_ deviceID: String) throws -> [UUID] {
        try devices.remove(id: deviceID)
        let connections = states.compactMap { id, state -> UUID? in
            switch state {
            case let .authorized(stateDevice) where stateDevice == deviceID: return id
            case let .challenged(stateDevice, _, _) where stateDevice == deviceID: return id
            default: return nil
            }
        }
        connections.forEach { states.removeValue(forKey: $0) }
        return connections
    }

    // MARK: Verbs

    /// Handles one of ``methods`` for `connectionID`.
    func handle(method: String, params: [String: Any], connectionID: UUID) -> MobileHostRPCResult {
        switch method {
        case "mobile.pair.claim": return pairClaim(params, connectionID: connectionID)
        case "mobile.auth.hello": return hello(params, connectionID: connectionID)
        case "mobile.auth.prove": return prove(params, connectionID: connectionID)
        default: return .failure(MobileHostRPCError(code: "method_not_found", message: "Unknown pairing method"))
        }
    }

    private func pairClaim(_ params: [String: Any], connectionID: UUID) -> MobileHostRPCResult {
        guard let code = params["code"] as? String,
              let keyString = params["device_public_key"] as? String,
              let devicePublicKey = CmxDeviceAuthTranscript.publicKey(fromWire: keyString),
              let clientNonce = Self.nonce(params["client_nonce"]) else {
            return .failure(MobileHostRPCError(code: "invalid_params", message: "pair.claim needs code, device_public_key and a 32-byte client_nonce"))
        }
        switch pairingCode.claim(code, now: now()) {
        case .noActiveCode:
            deviceAuthLog.error("pair.claim refused: no live pairing code")
            return .failure(MobileHostRPCError(code: "pairing_unavailable", message: "Open Pair… on the Mac and scan the new code."))
        case let .wrongCode(attemptsLeft):
            deviceAuthLog.error("pair.claim refused: wrong code (\(attemptsLeft, privacy: .public) attempts left)")
            return .failure(MobileHostRPCError(code: "pairing_code_rejected", message: "That pairing code is not valid."))
        case .accepted:
            break
        }
        do {
            let device = try devices.add(name: params["device_name"] as? String ?? "", publicKey: devicePublicKey, now: now())
            let signature = try hostKey.signature(for: CmxDeviceAuthTranscript.pairClaim(
                clientNonce: clientNonce,
                devicePublicKey: devicePublicKey,
                deviceID: device.id
            ))
            return .ok([
                "device_id": device.id,
                "host_public_key": CmxDeviceAuthTranscript.wire(hostKey.publicKey),
                "host_signature": CmxBase64URL.encode(signature.derRepresentation),
            ])
        } catch {
            deviceAuthLog.error("pair.claim failed to store the device: \(String(describing: error), privacy: .public)")
            return .failure(MobileHostRPCError(code: "internal_error", message: "The Mac could not save the pairing."))
        }
    }

    private func hello(_ params: [String: Any], connectionID: UUID) -> MobileHostRPCResult {
        guard let deviceID = params["device_id"] as? String,
              let clientNonce = Self.nonce(params["client_nonce"]) else {
            return .failure(MobileHostRPCError(code: "invalid_params", message: "auth.hello needs device_id and a 32-byte client_nonce"))
        }
        states.removeValue(forKey: connectionID)
        guard devices.device(id: deviceID) != nil else {
            deviceAuthLog.error("auth.hello refused: unknown device \(deviceID, privacy: .public)")
            return .failure(Self.unauthorized)
        }
        let serverNonce = CmxDeviceAuthTranscript.makeNonce()
        do {
            let signature = try hostKey.signature(for: CmxDeviceAuthTranscript.hostHello(
                clientNonce: clientNonce,
                serverNonce: serverNonce,
                deviceID: deviceID
            ))
            states[connectionID] = .challenged(deviceID: deviceID, clientNonce: clientNonce, serverNonce: serverNonce)
            return .ok([
                "server_nonce": CmxBase64URL.encode(serverNonce),
                "host_signature": CmxBase64URL.encode(signature.derRepresentation),
            ])
        } catch {
            deviceAuthLog.error("auth.hello signing failed: \(String(describing: error), privacy: .public)")
            return .failure(MobileHostRPCError(code: "internal_error", message: "The Mac could not sign the challenge."))
        }
    }

    private func prove(_ params: [String: Any], connectionID: UUID) -> MobileHostRPCResult {
        guard case let .challenged(deviceID, clientNonce, serverNonce)? = states[connectionID] else {
            return .failure(MobileHostRPCError(code: "unauthorized", message: "Send mobile.auth.hello first."))
        }
        // One attempt per challenge: a failed proof needs a fresh hello.
        states.removeValue(forKey: connectionID)
        guard let signature = params["device_signature"] as? String,
              let device = devices.device(id: deviceID),
              let publicKey = CmxDeviceAuthTranscript.publicKey(fromWire: device.publicKey),
              CmxDeviceAuthTranscript.isValid(
                  signature: signature,
                  of: CmxDeviceAuthTranscript.deviceProve(serverNonce: serverNonce, clientNonce: clientNonce, hostKeyFingerprint: hostKeyFingerprint),
                  by: publicKey
              ) else {
            deviceAuthLog.error("auth.prove refused for device \(deviceID, privacy: .public)")
            return .failure(Self.unauthorized)
        }
        states[connectionID] = .authorized(deviceID: deviceID)
        do {
            try devices.markSeen(id: deviceID, now: now())
        } catch {
            deviceAuthLog.error("could not record last-seen for \(deviceID, privacy: .public): \(String(describing: error), privacy: .public)")
        }
        deviceAuthLog.notice("device \(deviceID, privacy: .public) authenticated")
        return .ok(["device_id": deviceID])
    }

    nonisolated static let unauthorized = MobileHostRPCError(code: "unauthorized", message: "This device is not paired with this Mac.")

    private static func nonce(_ value: Any?) -> Data? {
        guard let string = value as? String, let data = CmxBase64URL.decode(string),
              data.count == CmxDeviceAuthTranscript.nonceByteCount else { return nil }
        return data
    }
}
