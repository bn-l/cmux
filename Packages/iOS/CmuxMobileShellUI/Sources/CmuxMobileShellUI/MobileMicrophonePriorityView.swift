#if os(iOS)
import AVFoundation
import CmuxMobileSupport
import SwiftUI

/// Settings > Dictation > Microphones: the order dictation picks microphones
/// in. Every mic the phone has seen is listed, connected or not; drag to
/// reorder, and delete the ones that aren't connected.
struct MobileMicrophonePriorityView: View {
    @State private var entries: [MicrophonePriorityEntry] = []
    @State private var connected: [AvailableMicrophone] = []

    private var connectedUIDs: Set<String> { Set(connected.map(\.uid)) }

    private var usedNextUID: String? {
        MicrophonePriority.pick(from: entries, available: connected)?.uid
    }

    var body: some View {
        List {
            Section {
                if entries.isEmpty {
                    Text(L10n.string("mobile.settings.microphones.empty", defaultValue: "No microphones found."))
                        .foregroundStyle(.secondary)
                }
                ForEach(entries) { entry in
                    row(entry)
                        .deleteDisabled(connectedUIDs.contains(entry.uid))
                }
                .onMove { from, to in
                    entries.move(fromOffsets: from, toOffset: to)
                    MicrophonePriority.save(entries, to: .standard)
                }
                .onDelete { offsets in
                    entries.remove(atOffsets: offsets)
                    MicrophonePriority.save(entries, to: .standard)
                }
            } footer: {
                Text(L10n.string(
                    "mobile.settings.microphones.footer",
                    defaultValue: "Dictation records from the first microphone in this list that is connected. Drag to change the order. Microphones you connect for the first time are added at the end."
                ))
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(L10n.string("mobile.settings.dictation.microphones", defaultValue: "Microphones"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("MobileMicrophonePriorityList")
        .task { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            refresh()
        }
    }

    private func row(_ entry: MicrophonePriorityEntry) -> some View {
        let isConnected = connectedUIDs.contains(entry.uid)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(entry.name)
                if entry.uid == usedNextUID {
                    Text(L10n.string("mobile.settings.microphones.usedNext", defaultValue: "Used Next"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            Text("\(Self.kindLabel(entry.kind)) · \(isConnected ? L10n.string("mobile.settings.microphones.connected", defaultValue: "Connected") : L10n.string("mobile.settings.microphones.notConnected", defaultValue: "Not Connected"))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("MobileMicrophoneRow-\(entry.uid)")
    }

    /// Reads the connected mics under the recording category (it decides which
    /// inputs exist) and adds the ones never seen before. Setting the category
    /// without activating the session doesn't touch other apps' audio.
    private func refresh() {
        let session = AVAudioSession.sharedInstance()
        try? MicrophonePriority.setRecordingCategory(session)
        let available = MicrophonePriority.availableMicrophones(session)
        let merged = MicrophonePriority.merging(available, into: MicrophonePriority.load(from: .standard))
        MicrophonePriority.save(merged, to: .standard)
        entries = merged
        connected = available
    }

    private static func kindLabel(_ kind: MicrophoneKind) -> String {
        switch kind {
        case .builtIn: L10n.string("mobile.settings.microphones.kind.builtIn", defaultValue: "Built In")
        case .wired: L10n.string("mobile.settings.microphones.kind.wired", defaultValue: "Wired")
        case .bluetooth: L10n.string("mobile.settings.microphones.kind.bluetooth", defaultValue: "Bluetooth")
        case .usb: L10n.string("mobile.settings.microphones.kind.usb", defaultValue: "USB")
        case .car: L10n.string("mobile.settings.microphones.kind.car", defaultValue: "Car")
        case .other: L10n.string("mobile.settings.microphones.kind.other", defaultValue: "Other")
        }
    }
}
#endif
