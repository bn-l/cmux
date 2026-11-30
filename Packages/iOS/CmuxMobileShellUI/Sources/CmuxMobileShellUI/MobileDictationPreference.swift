import Foundation

/// Where the composer's dictation turns speech into text
/// (PLAN_ios_app_without_servers.md, "Dictation").
///
/// - ``mac``: record, send the clip to the paired Mac, which transcribes it
///   with the speech-to-text server set in its Settings > Mobile > Dictation Server.
/// - ``device``: Apple's on-device recognizer only; audio never leaves the phone.
///
/// Until the user picks one, the Mac is used whenever it offers dictation.
/// An explicit pick sticks: "On my Mac" with no server on the Mac is an error
/// the composer shows, not a quiet switch to the phone.
enum MobileDictationPreference: String, CaseIterable, Sendable {
    case mac
    case device

    static let defaultsKey = "cmux.mobile.dictation.preference"

    /// The engine to use for the stored choice (`""` when none) and the Mac's
    /// dictation model (`nil` when it has no server).
    static func resolved(stored: String, macModel: String?) -> MobileDictationPreference {
        MobileDictationPreference(rawValue: stored) ?? (macModel == nil ? .device : .mac)
    }
}
