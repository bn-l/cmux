import Foundation

/// The URL scheme of cmux pairing links: ``CmxLocalPairingOffer/scheme``
/// (`cmux-benp`). This build has one channel, so it registers and emits one
/// scheme, distinct from the upstream App Store app's `cmux-ios`/`cmux-ios-dev`
/// so the Camera app never hands this Mac's QR to that app.
///
/// The iOS app registers it through `CMUX_IOS_URL_SCHEME` in
/// `ios/Config/Shared.xcconfig`; keep the two in sync.
///
/// lint:allow namespace-type — a compile-time constant and stateless
/// predicates over it, with no per-instance state to inject.
public struct CmxPairingURLScheme {
    private init() {}

    /// The scheme this build registers and emits.
    public static let current = CmxLocalPairingOffer.scheme

    /// Every scheme the parsers accept.
    public static let all: [String] = [current]

    /// Whether `scheme` is the pairing scheme (case-insensitive).
    public static func isPairingScheme(_ scheme: String?) -> Bool {
        guard let scheme else { return false }
        return all.contains { $0.caseInsensitiveCompare(scheme) == .orderedSame }
    }

    /// Whether `rawValue` starts with the pairing scheme (the scanner/paste-side
    /// prefix check, before URL parsing).
    public static func hasPairingScheme(_ rawValue: String) -> Bool {
        let lowercased = rawValue.lowercased()
        return all.contains { lowercased.hasPrefix($0 + "://") }
    }
}
