#if os(iOS)
import CmuxMobileShell
import CmuxMobileSupport
import Observation

/// Dictation for one terminal's composer, shared by the message box (which
/// shows the status line, locks the field and cancels on send, focus loss and
/// teardown) and the mic column beside it (which starts and stops). The host
/// builds one per mounted composer.
@MainActor
@Observable
final class TerminalComposerDictation {
    /// On-device speech recognition.
    let onDevice = ComposerDictationController()
    /// "On my Mac": record a clip and have the paired Mac transcribe it.
    let onMac = MacDictationController()

    /// Whether either dictation owns the field.
    var locksField: Bool {
        onDevice.locksComposerField || onMac.locksComposerField
    }

    /// Whether the mic shows as recording.
    var isListening: Bool {
        onDevice.state.isListening || onMac.state.isListening
    }

    /// Whether the mic can't be used right now: the chosen dictation is
    /// unavailable (no permission, no recognizer), or the Mac is still
    /// transcribing the last clip.
    func micIsDisabled(dictatesOnMac: Bool) -> Bool {
        dictatesOnMac ? !onMac.isAvailable || onMac.isTranscribing : !onDevice.isAvailable
    }

    /// Whether a new dictation goes through the Mac, from the Settings pick
    /// (`stored`) and what the Mac offers.
    static func dictatesOnMac(stored: String, store: CMUXMobileShellStore) -> Bool {
        MobileDictationPreference.resolved(stored: stored, macModel: store.macDictationModel) == .mac
    }

    /// Start or stop dictation into `store.terminalInputText`. On start the
    /// current text is the merge base, so dictation appends to what was typed.
    func toggle(store: CMUXMobileShellStore, dictatesOnMac: Bool) {
        // A dictation already under way finishes where it started, even if the
        // Mac's offer changed meanwhile.
        let macActive = onMac.state != .idle && onMac.state != .unavailable
        let useMac = macActive || (!onDevice.locksComposerField && dictatesOnMac)
        guard useMac else {
            onDevice.toggle(existingText: store.terminalInputText) { merged in
                store.terminalInputText = merged
            }
            return
        }
        onMac.toggle(
            existingText: store.terminalInputText,
            transcribe: { [store] audio, format in
                try await store.transcribeDictationOnMac(audio, format: format)
            },
            onText: { merged in store.terminalInputText = merged }
        )
    }

    /// Drop any recording or pending transcription.
    func cancel() {
        onDevice.cancel()
        onMac.cancel()
    }
}
#endif
