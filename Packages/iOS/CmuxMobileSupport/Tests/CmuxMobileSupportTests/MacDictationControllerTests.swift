import Foundation
import Testing
@testable import CmuxMobileSupport

/// "On my Mac" dictation on the phone: record, send the clip to the Mac,
/// merge the text. The recorder and the microphone permission are fakes; the
/// transcription closure stands in for the paired Mac.
@MainActor
@Suite struct MacDictationControllerTests {
    private final class FakeRecorder: DictationClipRecording, @unchecked Sendable {
        private let lock = NSLock()
        private var pendingReady: (@Sendable (Bool) -> Void)?
        private var _starts = 0
        private var _cancels = 0
        let holdsStart: Bool
        let startSucceeds: Bool
        let clip: DictationClip?

        init(holdsStart: Bool = false, startSucceeds: Bool = true, clip: DictationClip? = DictationClip(data: Data([1, 2, 3]), format: "m4a")) {
            self.holdsStart = holdsStart
            self.startSucceeds = startSucceeds
            self.clip = clip
        }

        var starts: Int { lock.withLock { _starts } }
        var cancels: Int { lock.withLock { _cancels } }

        func start(onReady: @escaping @Sendable (Bool) -> Void) {
            lock.withLock { _starts += 1 }
            if holdsStart {
                lock.withLock { pendingReady = onReady }
            } else {
                onReady(startSucceeds)
            }
        }

        /// Lets a held start report.
        func releaseStart() {
            let ready = lock.withLock { pendingReady }
            ready?(startSucceeds)
        }

        func finish(_ completion: @escaping @Sendable (DictationClip?) -> Void) { completion(clip) }
        func cancel() { lock.withLock { _cancels += 1 } }
    }

    private struct FakePermission: MicrophonePermissionProviding {
        var status: MicrophonePermission
        var grantsOnRequest = true
        func request(_ completion: @escaping @Sendable (Bool) -> Void) { completion(grantsOnRequest) }
    }

    private struct MacError: LocalizedError {
        var errorDescription: String?
    }

    /// The text the composer would show, and what the Mac received.
    private final class Composer {
        var text: String?
        var sent: [(Data, String)] = []
    }

    private func until(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func aRecordingIsSentToTheMacAndItsTextAppendedToTheDraft() async {
        // Arrange
        let controller = MacDictationController(recorder: FakeRecorder(), permissions: FakePermission(status: .granted))
        let composer = Composer()

        // Act
        controller.toggle(existingText: "git", transcribe: { data, format in
            composer.sent.append((data, format))
            return " status please "
        }, onText: { composer.text = $0 })
        await until { controller.state == .listening }
        #expect(controller.recordingStartedAt != nil)
        #expect(controller.locksComposerField)
        controller.toggle(existingText: "ignored", transcribe: { _, _ in "" }, onText: { _ in })
        await until { controller.state == .idle }

        // Assert
        #expect(composer.text == "git status please")
        #expect(composer.sent.map(\.0) == [Data([1, 2, 3])])
        #expect(composer.sent.map(\.1) == ["m4a"])
        #expect(controller.failureMessage == nil)
        #expect(controller.recordingStartedAt == nil)
        #expect(!controller.locksComposerField)
    }

    @Test func aFailedTranscriptionSaysWhyAndLeavesTheDraftAlone() async {
        // Arrange
        let controller = MacDictationController(recorder: FakeRecorder(), permissions: FakePermission(status: .granted))
        let composer = Composer()

        // Act
        controller.toggle(existingText: "draft", transcribe: { _, _ in
            throw MacError(errorDescription: "The Mac could not reach its transcription server.")
        }, onText: { composer.text = $0 })
        await until { controller.state == .listening }
        controller.stop()
        await until { controller.state == .idle }

        // Assert
        #expect(composer.text == nil, "a failure must not touch the draft")
        #expect(controller.failureMessage == "The Mac could not reach its transcription server.")
        #expect(controller.isAvailable, "a server error is not a reason to disable the mic")
    }

    @Test func noSpeechIsReportedNotInserted() async {
        let controller = MacDictationController(recorder: FakeRecorder(), permissions: FakePermission(status: .granted))
        let composer = Composer()

        controller.toggle(existingText: "draft", transcribe: { _, _ in "  \n" }, onText: { composer.text = $0 })
        await until { controller.state == .listening }
        controller.stop()
        await until { controller.state == .idle }

        #expect(composer.text == nil)
        #expect(controller.failureMessage != nil)
    }

    @Test func aDeniedMicrophoneDisablesDictationAndSaysWhy() async {
        let recorder = FakeRecorder()
        let controller = MacDictationController(recorder: recorder, permissions: FakePermission(status: .denied))

        controller.toggle(existingText: "", transcribe: { _, _ in "x" }, onText: { _ in })

        #expect(controller.state == .unavailable)
        #expect(!controller.isAvailable)
        #expect(controller.failureMessage?.contains("Microphone") == true)
        #expect(recorder.starts == 0, "nothing may record without permission")
    }

    @Test func theFirstUseAsksForTheMicrophoneThenRecords() async {
        let recorder = FakeRecorder()
        let controller = MacDictationController(recorder: recorder, permissions: FakePermission(status: .undetermined, grantsOnRequest: true))

        controller.toggle(existingText: "", transcribe: { _, _ in "x" }, onText: { _ in })
        await until { controller.state == .listening }

        #expect(controller.state == .listening)
        #expect(recorder.starts == 1)
    }

    @Test func cancellingWhileTheMacTranscribesDropsTheLateText() async {
        // Arrange: the Mac answers only after the user has moved on.
        let controller = MacDictationController(recorder: FakeRecorder(), permissions: FakePermission(status: .granted))
        let composer = Composer()
        let gate = AsyncStream<Void>.makeStream()
        controller.toggle(existingText: "", transcribe: { _, _ in
            for await _ in gate.stream { break }
            return "too late"
        }, onText: { composer.text = $0 })
        await until { controller.state == .listening }
        controller.stop()
        await until { controller.isTranscribing }
        #expect(controller.isTranscribing)

        // Act
        controller.cancel()
        gate.continuation.yield()
        try? await Task.sleep(for: .milliseconds(50))

        // Assert
        #expect(controller.state == .idle)
        #expect(composer.text == nil)
        #expect(controller.failureMessage == nil, "a cancel is not a failure")
    }

    @Test func aRecordingStopsByItselfAtTheLimit() async {
        let controller = MacDictationController(
            recorder: FakeRecorder(),
            permissions: FakePermission(status: .granted),
            maximumDuration: 0.05
        )
        let composer = Composer()

        controller.toggle(existingText: "", transcribe: { _, _ in "capped" }, onText: { composer.text = $0 })
        await until { composer.text != nil }

        #expect(composer.text == "capped")
        #expect(controller.state == .idle)
    }

    @Test func aSecondTapWhileTheRecorderStartsAbandonsIt() async {
        // Arrange
        let recorder = FakeRecorder(holdsStart: true)
        let controller = MacDictationController(recorder: recorder, permissions: FakePermission(status: .granted))
        controller.toggle(existingText: "", transcribe: { _, _ in "x" }, onText: { _ in })
        #expect(controller.state == .requestingPermission)

        // Act
        controller.toggle(existingText: "", transcribe: { _, _ in "x" }, onText: { _ in })
        recorder.releaseStart()
        try? await Task.sleep(for: .milliseconds(50))

        // Assert
        #expect(controller.state == .idle, "the late recorder start must not resurrect the abandoned attempt")
        #expect(recorder.cancels >= 1)
    }

    @Test func aRecorderThatCannotStartIsReported() async {
        let controller = MacDictationController(recorder: FakeRecorder(startSucceeds: false), permissions: FakePermission(status: .granted))

        controller.toggle(existingText: "", transcribe: { _, _ in "x" }, onText: { _ in })
        await until { controller.state == .idle }

        #expect(controller.state == .idle)
        #expect(controller.failureMessage != nil)
        #expect(controller.isAvailable)
    }

    @Test func anEmptyClipIsNotSent() async {
        let controller = MacDictationController(recorder: FakeRecorder(clip: nil), permissions: FakePermission(status: .granted))
        let composer = Composer()

        controller.toggle(existingText: "", transcribe: { data, format in
            composer.sent.append((data, format))
            return "x"
        }, onText: { composer.text = $0 })
        await until { controller.state == .listening }
        controller.stop()
        await until { controller.state == .idle }

        #expect(composer.sent.isEmpty)
        #expect(controller.failureMessage != nil)
    }
}
