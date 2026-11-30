import Foundation
#if os(iOS)
import AVFoundation
import os

private let recorderLog = Logger(subsystem: "dev.cmux.ios", category: "dictation-recorder")

/// Records the "On my Mac" dictation clip: 16 kHz mono AAC in an `.m4a` file
/// under the app's temporary directory, deleted once read or discarded.
///
/// Like ``ComposerDictationAudioEngine``, every audio-session and recorder call
/// runs on one private serial queue: `setActive` and `record()` block for
/// 100–300 ms, and FIFO order keeps a cancel queued behind a start (the
/// supersession rule ``MacDictationController`` relies on). All mutable state
/// is touched only on ``queue``.
final class ComposerDictationRecorder: DictationClipRecording, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.cmux.composer.dictation-recorder")
    private var recorder: AVAudioRecorder?
    private var fileURL: URL?

    static var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
    }

    /// Sets up and activates the audio session for recording a clip. The mode
    /// is `.measurement`, as for on-device dictation: a real iPhone refuses
    /// `.record` with the playback mode `.spokenAudio` (OSStatus -50), though
    /// the simulator accepts it.
    static func activateSession(_ session: AVAudioSession) throws {
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
    }

    func start(onReady: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in
            teardownLocked()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("cmux-dictation-\(UUID().uuidString).m4a")
            do {
                try Self.activateSession(.sharedInstance())
                let recorder = try AVAudioRecorder(url: url, settings: Self.settings)
                self.recorder = recorder
                fileURL = url
                guard recorder.record() else {
                    recorderLog.error("AVAudioRecorder.record() returned false")
                    teardownLocked()
                    onReady(false)
                    return
                }
                onReady(true)
            } catch {
                recorderLog.error("dictation recording failed to start: \(String(describing: error), privacy: .public)")
                fileURL = url
                teardownLocked()
                onReady(false)
            }
        }
    }

    func finish(_ completion: @escaping @Sendable (DictationClip?) -> Void) {
        queue.async { [self] in
            guard let recorder, let fileURL else {
                completion(nil)
                return
            }
            recorder.stop()
            let data = try? Data(contentsOf: fileURL)
            recorderLog.info("dictation clip bytes=\(data?.count ?? 0, privacy: .public)")
            teardownLocked()
            completion(data.map { DictationClip(data: $0, format: "m4a") })
        }
    }

    func cancel() {
        queue.async { [self] in teardownLocked() }
    }

    /// Stops recording, deletes the file and releases the audio session. Runs
    /// on ``queue``; a no-op when nothing is recording.
    private func teardownLocked() {
        dispatchPrecondition(condition: .onQueue(queue))
        let hadSession = recorder != nil
        recorder?.stop()
        recorder = nil
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
            self.fileURL = nil
        }
        if hadSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
#endif

/// The system's microphone permission for this app.
struct SystemMicrophonePermission: MicrophonePermissionProviding {
    var status: MicrophonePermission {
        #if os(iOS)
        switch AVAudioApplication.shared.recordPermission {
        case .granted: .granted
        case .denied: .denied
        case .undetermined: .undetermined
        @unknown default: .undetermined
        }
        #else
        .denied
        #endif
    }

    func request(_ completion: @escaping @Sendable (Bool) -> Void) {
        #if os(iOS)
        AVAudioApplication.requestRecordPermission { completion($0) }
        #else
        completion(false)
        #endif
    }
}
