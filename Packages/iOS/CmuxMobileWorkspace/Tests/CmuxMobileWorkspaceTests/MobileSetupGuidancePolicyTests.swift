import Testing

@testable import CmuxMobileWorkspace

/// Truth-table tests for ``MobileSetupGuidancePolicy``, which names the setup
/// step the phone is stuck on.
@Suite struct MobileSetupGuidancePolicyTests {
    @Test func aPhoneThatNeverPairedIsGuidedToPair() {
        #expect(MobileSetupGuidancePolicy.state(hasKnownPairedMac: false, wasRefused: false) == .neverPaired)
    }

    @Test func aKnownMacThatDoesNotAnswerIsUnreachable() {
        #expect(MobileSetupGuidancePolicy.state(hasKnownPairedMac: true, wasRefused: false) == .macUnreachable)
    }

    /// A refusal is the most specific failure: reconnecting cannot fix it.
    @Test func aRefusalWinsWhetherOrNotAMacIsKnown() {
        #expect(MobileSetupGuidancePolicy.state(hasKnownPairedMac: true, wasRefused: true) == .notAccepted)
        #expect(MobileSetupGuidancePolicy.state(hasKnownPairedMac: false, wasRefused: true) == .notAccepted)
    }

    @Test func everyStateIsReachable() {
        var seen = Set<MobileSetupGuidanceState>()
        for hasKnownPairedMac in [false, true] {
            for wasRefused in [false, true] {
                seen.insert(MobileSetupGuidancePolicy.state(hasKnownPairedMac: hasKnownPairedMac, wasRefused: wasRefused))
            }
        }
        #expect(seen == Set(MobileSetupGuidanceState.allCases))
    }
}
