/// Picks the setup step to highlight from what the phone knows.
///
/// lint:allow namespace-type — a pure decision over three facts, with no
/// per-instance state to inject.
public struct MobileSetupGuidancePolicy {
    private init() {}

    /// - Parameters:
    ///   - hasKnownPairedMac: Whether this phone has paired a Mac before.
    ///   - wasRefused: Whether the last connection was refused by the Mac.
    public static func state(hasKnownPairedMac: Bool, wasRefused: Bool) -> MobileSetupGuidanceState {
        if wasRefused {
            return .notAccepted
        }
        return hasKnownPairedMac ? .macUnreachable : .neverPaired
    }
}
