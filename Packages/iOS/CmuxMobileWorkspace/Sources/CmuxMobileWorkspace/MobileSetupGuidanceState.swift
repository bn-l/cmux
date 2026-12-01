/// The setup step a phone is stuck on, highlighted in the "Trouble
/// connecting?" help. Ordered as a user meets them.
public enum MobileSetupGuidanceState: Hashable, Sendable, CaseIterable {
    /// This phone has never paired a Mac.
    case neverPaired
    /// This phone paired a Mac before, but cannot reach it now.
    case macUnreachable
    /// The Mac answered and refused this phone: it was removed on the Mac, or
    /// the host at that address is not the paired Mac.
    case notAccepted
}
