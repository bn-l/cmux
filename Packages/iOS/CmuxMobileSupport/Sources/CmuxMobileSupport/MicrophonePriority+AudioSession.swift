#if os(iOS)
public import AVFoundation
import os

private let microphoneLog = Logger(subsystem: "dev.cmux.ios", category: "microphone-priority")

extension MicrophoneKind {
    init(portType: AVAudioSession.Port) {
        switch portType {
        case .builtInMic: self = .builtIn
        case .headsetMic, .lineIn: self = .wired
        case .bluetoothHFP: self = .bluetooth
        case .usbAudio: self = .usb
        case .carAudio: self = .car
        default: self = .other
        }
    }
}

extension AvailableMicrophone {
    init(_ port: AVAudioSessionPortDescription) {
        self.init(uid: port.uid, name: port.portName, kind: MicrophoneKind(portType: port.portType))
    }
}

extension MicrophonePriority {
    /// The category every dictation recording uses: record only, with
    /// Bluetooth headset mics (AirPods) among the inputs so they can be put
    /// first. `.measurement` mode: a real iPhone refuses `.record` with the
    /// playback mode `.spokenAudio` (OSStatus -50).
    public static func setRecordingCategory(_ session: AVAudioSession) throws {
        try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
    }

    /// The connected mics, as the session sees them under the recording
    /// category (the category decides which inputs exist).
    public static func availableMicrophones(_ session: AVAudioSession) -> [AvailableMicrophone] {
        (session.availableInputs ?? []).map(AvailableMicrophone.init)
    }

    /// Adds newly seen mics to the stored order and makes the first connected
    /// one in it the session's input; with none connected, clears the choice so
    /// iOS picks. Call after ``setRecordingCategory(_:)`` and before activating.
    public static func applyPreferredInput(to session: AVAudioSession, defaults: UserDefaults = .standard) {
        let available = availableMicrophones(session)
        let entries = merging(available, into: load(from: defaults))
        save(entries, to: defaults)
        let chosen = pick(from: entries, available: available)
        let port = chosen.flatMap { mic in session.availableInputs?.first { $0.uid == mic.uid } }
        do {
            try session.setPreferredInput(port)
            microphoneLog.info("dictation input: \(chosen?.name ?? "iOS default", privacy: .public) (\(available.count, privacy: .public) available)")
        } catch {
            microphoneLog.error("setPreferredInput(\(chosen?.name ?? "nil", privacy: .public)) failed: \(String(describing: error), privacy: .public)")
        }
    }
}
#endif
