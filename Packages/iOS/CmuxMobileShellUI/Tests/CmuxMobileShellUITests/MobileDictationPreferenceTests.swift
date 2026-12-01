import Foundation
import Testing
@testable import CmuxMobileShellUI

/// Which engine the composer's mic uses (PLAN_ios_app_without_servers.md,
/// "Dictation"), and the recording timer's text.
@Suite struct MobileDictationPreferenceTests {
    @Test func untilTheUserPicksTheMacIsUsedWheneverItOffersDictation() {
        #expect(MobileDictationPreference.resolved(stored: "", macModel: "whisper-1") == .mac)
        #expect(MobileDictationPreference.resolved(stored: "", macModel: nil) == .device)
    }

    @Test func anExplicitPickSticksWhateverTheMacOffers() {
        // "On my Mac" with no server on the Mac is an error the composer
        // shows, not a quiet switch to on-device recognition.
        #expect(MobileDictationPreference.resolved(stored: "mac", macModel: nil) == .mac)
        #expect(MobileDictationPreference.resolved(stored: "device", macModel: "whisper-1") == .device)
    }

    @Test func anUnknownStoredValueCountsAsNoPick() {
        #expect(MobileDictationPreference.resolved(stored: "cloud", macModel: nil) == .device)
        #expect(MobileDictationPreference.resolved(stored: "cloud", macModel: "whisper-1") == .mac)
    }

    @MainActor
    @Test func theRecordingTimerShowsMinutesAndSeconds() {
        let start = Date(timeIntervalSince1970: 1_000)
        #expect(TerminalComposerView.elapsedText(from: start, to: start) == "0:00")
        #expect(TerminalComposerView.elapsedText(from: start, to: start.addingTimeInterval(9.9)) == "0:09")
        #expect(TerminalComposerView.elapsedText(from: start, to: start.addingTimeInterval(300)) == "5:00")
        #expect(TerminalComposerView.elapsedText(from: start, to: start.addingTimeInterval(-3)) == "0:00", "a clock step back never shows a negative time")
    }
}
