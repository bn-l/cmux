#if os(iOS)
import Foundation
import Testing
@testable import CmuxMobileSupport

/// The real "On my Mac" recorder on a simulator: it starts, records and hands
/// back an `.m4a` clip. The controller tests use a fake recorder, so these are
/// the only tests of the recording itself (format, file, session).
///
/// Not covered here: the simulator accepts audio session modes a real iPhone
/// refuses (`.record` with `.spokenAudio` failed with OSStatus -50 on the
/// phone and passed here), so the session setup needs a run on the phone.
@Suite(.serialized) struct ComposerDictationRecorderTests {
    @Test func aRecordingProducesAnM4AClip() async throws {
        // Arrange
        let recorder = ComposerDictationRecorder()

        // Act
        let started = await withCheckedContinuation { continuation in
            recorder.start { continuation.resume(returning: $0) }
        }
        try await Task.sleep(for: .milliseconds(500))
        let clip = await withCheckedContinuation { continuation in
            recorder.finish { continuation.resume(returning: $0) }
        }

        // Assert
        #expect(started, "The recorder did not start.")
        let recorded = try #require(clip, "The recorder handed back no clip.")
        #expect(recorded.format == "m4a")
        #expect(!recorded.data.isEmpty, "The clip is empty.")
    }
}
#endif
