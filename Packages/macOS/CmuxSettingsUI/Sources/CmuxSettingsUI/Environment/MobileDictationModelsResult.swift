/// The answer to the Mobile section's dictation Test button: the transcription
/// server's model ids, or why it couldn't be asked.
public enum MobileDictationModelsResult: Equatable, Sendable {
    case models([String])
    /// A message to show under the Test button.
    case failed(String)
}
