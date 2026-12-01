import CryptoKit
import Foundation

/// What the phone needs to authenticate a connection to one paired Mac: the
/// device id the Mac assigned it, the Mac's host key pinned at pairing, and
/// the phone's signing key.
public struct CmxDevicePairingCredential: Sendable {
    public let deviceID: String
    public let hostPublicKey: P256.Signing.PublicKey
    public let signingKey: any CmxDeviceSigningKey

    public init(deviceID: String, hostPublicKey: P256.Signing.PublicKey, signingKey: any CmxDeviceSigningKey) {
        self.deviceID = deviceID
        self.hostPublicKey = hostPublicKey
        self.signingKey = signingKey
    }

    /// The Mac's id on the phone: its host key fingerprint.
    public var macDeviceID: String { CmxHostKeyFingerprint.of(hostPublicKey) }
}
