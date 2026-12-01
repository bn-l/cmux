public import Foundation
public import Observation

/// Records a dictation clip for the paired Mac to transcribe
/// (PLAN_ios_app_without_servers.md, "Dictation", "On my Mac").
///
/// Unlike ``ComposerDictationController`` there are no partial results: the
/// phone records, and on stop sends the clip to the Mac (`transcribe`), which
/// forwards it to its speech-to-text server. The text is then merged into the
/// composer the same way (``ComposerDictationTextMerger``), appending to what
/// was typed.
///
/// States (``ComposerDictationState``):
/// `idle` → `requestingPermission` (microphone permission, then the recorder
/// spinning up off-main) → `listening` (recording, ``recordingStartedAt`` set)
/// → `stopping` (the Mac is transcribing) → `idle`. A denied microphone lands
/// in `unavailable`. A failed transcription returns to `idle` with
/// ``failureMessage``; nothing falls back to on-device recognition.
@MainActor
@Observable
public final class MacDictationController {
    public private(set) var state: ComposerDictationState = .idle
    /// When the current recording started, for the timer; `nil` unless listening.
    public private(set) var recordingStartedAt: Date?
    /// Why the last dictation produced no text, until the next start.
    public private(set) var failureMessage: String?

    /// Recordings stop on their own after this long. Five minutes of the
    /// recorder's AAC is about 1–3 MB, well inside one connection frame.
    public static let maximumDuration: TimeInterval = 300

    /// A clip on its way to the Mac, and the format it was recorded in.
    public typealias Transcribe = @MainActor (_ audio: Data, _ format: String) async throws -> String

    @ObservationIgnored private let recorder: any DictationClipRecording
    @ObservationIgnored private let permissions: any MicrophonePermissionProviding
    @ObservationIgnored private let textMerger: ComposerDictationTextMerger
    @ObservationIgnored private let maximumDuration: TimeInterval
    @ObservationIgnored private var transcribe: Transcribe?
    @ObservationIgnored private var onText: ((String) -> Void)?
    @ObservationIgnored private var baseText = ""
    /// Bumped by every start and teardown so late callbacks from an abandoned
    /// attempt (recorder ready, clip finished, transcription) are discarded.
    @ObservationIgnored private var startToken = 0
    @ObservationIgnored private var capTask: Task<Void, Never>?
    @ObservationIgnored private var transcriptionTask: Task<Void, Never>?

    public convenience init() {
        #if DEBUG
        if let clipPath = UITestConfig.dictationClipPath {
            self.init(recorder: PreparedClipRecorder(url: URL(fileURLWithPath: clipPath)), permissions: GrantedMicrophonePermission())
            return
        }
        #endif
        #if os(iOS)
        self.init(recorder: ComposerDictationRecorder(), permissions: SystemMicrophonePermission())
        #else
        self.init(recorder: UnavailableClipRecorder(), permissions: SystemMicrophonePermission())
        #endif
    }

    init(
        recorder: any DictationClipRecording,
        permissions: any MicrophonePermissionProviding,
        textMerger: ComposerDictationTextMerger = ComposerDictationTextMerger(),
        maximumDuration: TimeInterval = MacDictationController.maximumDuration
    ) {
        self.recorder = recorder
        self.permissions = permissions
        self.textMerger = textMerger
        self.maximumDuration = maximumDuration
    }

    public var isAvailable: Bool { state != .unavailable }
    /// The field is locked from the tap until the text has arrived, so an edit
    /// can't be overwritten by the transcript.
    public var locksComposerField: Bool { state.locksComposerField }
    /// The Mac is working on the clip.
    public var isTranscribing: Bool { state == .stopping }

    /// Start recording if idle, send the clip if recording, or abandon a start
    /// still waiting for permission or the recorder.
    public func toggle(existingText: String, transcribe: @escaping Transcribe, onText: @escaping (String) -> Void) {
        if state.isListening {
            stop()
        } else if state.canCancelPendingStart {
            cancel()
        } else {
            start(existingText: existingText, transcribe: transcribe, onText: onText)
        }
    }

    func start(existingText: String, transcribe: @escaping Transcribe, onText: @escaping (String) -> Void) {
        guard state.canStart else { return }
        failureMessage = nil
        baseText = existingText
        self.transcribe = transcribe
        self.onText = onText
        state = .requestingPermission
        startToken &+= 1
        let token = startToken
        switch permissions.status {
        case .granted:
            beginRecording(token: token)
        case .denied:
            denyMicrophone()
        case .undetermined:
            permissions.request { [weak self] granted in
                Task { @MainActor in
                    guard let self, token == self.startToken, self.state == .requestingPermission else { return }
                    granted ? self.beginRecording(token: token) : self.denyMicrophone()
                }
            }
        }
    }

    /// Stop recording and send the clip to the Mac. From any state other than
    /// recording this cancels instead, so send and focus loss always settle.
    public func stop() {
        guard state == .listening else {
            cancel()
            return
        }
        state = .stopping
        recordingStartedAt = nil
        capTask?.cancel()
        capTask = nil
        let token = startToken
        recorder.finish { [weak self] clip in
            Task { @MainActor in self?.recordingFinished(clip, token: token) }
        }
    }

    /// Hide ``failureMessage`` (the user dismissed it).
    public func clearFailure() {
        failureMessage = nil
    }

    /// Drop the recording or the pending transcription. Safe from any state.
    public func cancel() {
        teardown()
        if state != .unavailable {
            state = .idle
        }
    }

    // MARK: Steps

    private func beginRecording(token: Int) {
        recorder.start { [weak self] started in
            Task { @MainActor in self?.recorderReady(started, token: token) }
        }
    }

    private func recorderReady(_ started: Bool, token: Int) {
        guard token == startToken, state == .requestingPermission else { return }
        guard started else {
            teardown()
            state = .idle
            failureMessage = L10n.string("mobile.dictation.mac.recordFailed", defaultValue: "The microphone could not start recording.")
            return
        }
        state = .listening
        recordingStartedAt = Date()
        let limit = maximumDuration
        capTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    private func recordingFinished(_ clip: DictationClip?, token: Int) {
        guard token == startToken, state == .stopping else { return }
        guard let clip, !clip.data.isEmpty, let transcribe else {
            finish(failure: L10n.string("mobile.dictation.mac.emptyRecording", defaultValue: "Nothing was recorded."))
            return
        }
        transcriptionTask = Task { [weak self] in
            do {
                // A whole transcript, trimmed: a trailing newline from the server
                // must not reach a terminal composer.
                let text = try await transcribe(clip.data, clip.format).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let self, token == self.startToken, self.state == .stopping else { return }
                if !text.isEmpty {
                    self.onText?(self.textMerger.merged(base: self.baseText, transcript: text))
                    self.finish(failure: nil)
                } else {
                    self.finish(failure: L10n.string("mobile.dictation.mac.noSpeech", defaultValue: "No speech was recognized."))
                }
            } catch {
                guard let self, !(error is CancellationError), token == self.startToken, self.state == .stopping else { return }
                self.finish(failure: error.localizedDescription)
            }
        }
    }

    private func denyMicrophone() {
        teardown()
        state = .unavailable
        failureMessage = L10n.string(
            "mobile.dictation.microphoneDenied",
            defaultValue: "Microphone access is off for cmux. Turn it on in the iPhone's Settings > cmux."
        )
    }

    private func finish(failure: String?) {
        teardown()
        state = .idle
        failureMessage = failure
    }

    private func teardown() {
        startToken &+= 1
        capTask?.cancel()
        capTask = nil
        transcriptionTask?.cancel()
        transcriptionTask = nil
        recorder.cancel()
        recordingStartedAt = nil
        transcribe = nil
        onText = nil
        baseText = ""
    }
}

/// A recorded clip and its format name for the Mac (`m4a`).
public struct DictationClip: Sendable, Equatable {
    public var data: Data
    public var format: String

    public init(data: Data, format: String) {
        self.data = data
        self.format = format
    }
}

/// Records one clip at a time, off the main actor. Callbacks run on the
/// recorder's own queue.
protocol DictationClipRecording: Sendable {
    /// Activate the audio session and start recording; reports whether it started.
    func start(onReady: @escaping @Sendable (Bool) -> Void)
    /// Stop and hand back the clip (`nil` if nothing was recorded), then release
    /// the audio session.
    func finish(_ completion: @escaping @Sendable (DictationClip?) -> Void)
    /// Stop and discard. Idempotent; a no-op when not recording.
    func cancel()
}

enum MicrophonePermission: Equatable, Sendable {
    case granted, denied, undetermined
}

protocol MicrophonePermissionProviding: Sendable {
    var status: MicrophonePermission { get }
    /// Asks once; `completion` runs on an arbitrary queue.
    func request(_ completion: @escaping @Sendable (Bool) -> Void)
}

#if !os(iOS)
/// macOS host builds (package tests) have no recorder.
struct UnavailableClipRecorder: DictationClipRecording {
    func start(onReady: @escaping @Sendable (Bool) -> Void) { onReady(false) }
    func finish(_ completion: @escaping @Sendable (DictationClip?) -> Void) { completion(nil) }
    func cancel() {}
}
#endif

#if DEBUG
/// UI tests: "records" by handing back a prepared clip
/// (``UITestConfig/dictationClipPath``). A missing file fails the start, so a
/// wrong path is loud.
struct PreparedClipRecorder: DictationClipRecording {
    let url: URL

    func start(onReady: @escaping @Sendable (Bool) -> Void) {
        onReady(FileManager.default.isReadableFile(atPath: url.path))
    }

    func finish(_ completion: @escaping @Sendable (DictationClip?) -> Void) {
        completion((try? Data(contentsOf: url)).map { DictationClip(data: $0, format: url.pathExtension.lowercased()) })
    }

    func cancel() {}
}

struct GrantedMicrophonePermission: MicrophonePermissionProviding {
    var status: MicrophonePermission { .granted }
    func request(_ completion: @escaping @Sendable (Bool) -> Void) { completion(true) }
}
#endif
