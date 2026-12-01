import Foundation

/// The phone's pairing state: its signing key, and the credential it holds
/// for each paired Mac (keyed by the Mac's id, its host key fingerprint).
/// The app provides the implementation; the RPC client and the shell use it.
public protocol CmxPairingCredentialProviding: Sendable {
    /// The credential for the Mac whose id is `macDeviceID`, or `nil` when
    /// this phone is not paired with it.
    func credential(forMac macDeviceID: String) async -> CmxDevicePairingCredential?
    /// This phone's signing key, created on first use.
    func deviceSigningKey() async throws -> any CmxDeviceSigningKey
    /// Stores the result of a successful pairing claim.
    func save(_ claim: CmxPairingClaim) async throws
    /// Forgets the credential for a Mac (the user removed it).
    func forget(macDeviceID: String) async
    /// The name this phone gives the Mac when pairing.
    var deviceName: String { get }
}
