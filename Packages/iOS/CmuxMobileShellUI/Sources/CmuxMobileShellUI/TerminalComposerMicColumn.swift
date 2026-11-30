#if os(iOS)
import CmuxMobileShell
import CmuxMobileSupport
import SwiftUI

/// The mic, in its own column right of the key row and the message box,
/// spanning both. Large and filled so it is easy to hit, with a gap on its left
/// so a thumb going for it doesn't land on the keys or the Send button.
/// Hosted by `GhosttySurfaceRepresentable` in the surface's side column.
struct TerminalComposerMicColumn: View {
    @Bindable var store: CMUXMobileShellStore
    let dictation: TerminalComposerDictation
    @AppStorage(MobileDictationPreference.defaultsKey) private var dictationPreference = ""

    /// The column's width: the gap on the left, the button, a margin on the right.
    static let width: CGFloat = leadingGap + buttonWidth + trailingMargin
    private static let leadingGap: CGFloat = 14
    private static let buttonWidth: CGFloat = 54
    private static let trailingMargin: CGFloat = 10
    /// A many-line message makes the column tall; the button stops growing here
    /// and stays at the bottom, by the field's last line.
    private static let maximumButtonHeight: CGFloat = 112

    private var dictatesOnMac: Bool {
        TerminalComposerDictation.dictatesOnMac(stored: dictationPreference, store: store)
    }

    private var isDisabled: Bool {
        dictation.micIsDisabled(dictatesOnMac: dictatesOnMac)
    }

    var body: some View {
        Button {
            dictation.toggle(store: store, dictatesOnMac: dictatesOnMac)
        } label: {
            ZStack {
                Capsule().fill(fill)
                if dictation.onMac.isTranscribing {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: dictation.isListening ? "stop.fill" : "mic.fill")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .symbolEffect(.pulse, isActive: dictation.isListening)
                }
            }
            .frame(width: Self.buttonWidth)
            .frame(maxHeight: Self.maximumButtonHeight)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.leading, Self.leadingGap)
        .padding(.trailing, Self.trailingMargin)
        .padding(.vertical, 6)
        .accessibilityIdentifier("MobileComposerMic")
        .accessibilityLabel(
            dictation.isListening
                ? L10n.string("mobile.composer.mic.stop", defaultValue: "Stop dictation")
                : L10n.string("mobile.composer.mic.start", defaultValue: "Start dictation")
        )
    }

    private var fill: AnyShapeStyle {
        if dictation.isListening { return AnyShapeStyle(Color.red) }
        if isDisabled || dictation.onMac.isTranscribing { return AnyShapeStyle(Color.gray.opacity(0.5)) }
        return AnyShapeStyle(Color.accentColor)
    }
}
#endif
