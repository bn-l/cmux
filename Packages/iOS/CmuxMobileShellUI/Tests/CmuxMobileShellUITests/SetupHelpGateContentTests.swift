import CmuxMobileWorkspace
import Testing
@testable import CmuxMobileShellUI

@Suite struct SetupHelpGateContentTests {
    @Test func setupGatesUseInAppInstructionsOnly() {
        for gate in MobileSetupGuidanceState.allCases {
            #expect(SetupHelpGateContent.content(for: gate).link == nil, "\(gate)")
        }
    }

    @Test func noGateMentionsAccountsOrWiFi() {
        for gate in MobileSetupGuidanceState.allCases {
            let content = SetupHelpGateContent.content(for: gate)
            let copy = "\(content.title) \(content.body)".lowercased()
            for word in ["account", "sign in", "signed in", "wi-fi"] {
                #expect(!copy.contains(word), "\(gate): \(copy)")
            }
        }
    }
}
