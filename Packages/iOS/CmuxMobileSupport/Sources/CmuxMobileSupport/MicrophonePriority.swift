public import Foundation

/// What sort of microphone an input is, for its label and for ordering mics
/// seen for the first time.
public enum MicrophoneKind: String, Codable, Sendable {
    case builtIn
    case wired
    case bluetooth
    case usb
    case car
    case other
}

/// A microphone connected now (one of the audio session's available inputs).
public struct AvailableMicrophone: Equatable, Sendable {
    public let uid: String
    public let name: String
    public let kind: MicrophoneKind

    public init(uid: String, name: String, kind: MicrophoneKind) {
        self.uid = uid
        self.name = name
        self.kind = kind
    }
}

/// One microphone the phone has seen, kept in the user's order whether or not
/// it is connected. Identified by the audio port's UID; the name and kind are
/// what it was last seen as, for showing it while it's away.
public struct MicrophonePriorityEntry: Codable, Equatable, Identifiable, Sendable {
    public let uid: String
    public var name: String
    public var kind: MicrophoneKind

    public var id: String { uid }

    public init(uid: String, name: String, kind: MicrophoneKind) {
        self.uid = uid
        self.name = name
        self.kind = kind
    }
}

/// The user's microphone order for dictation (after ectoboy's input priority):
/// recording uses the first listed mic that is connected, and iOS picks as
/// usual when none is. Mics are added the first time they are seen, at the
/// end, so a newly connected headset never takes over by itself.
public enum MicrophonePriority {
    public static let defaultsKey = "cmux.dictation.microphonePriority"

    public static func load(from defaults: UserDefaults) -> [MicrophonePriorityEntry] {
        guard let data = defaults.data(forKey: defaultsKey) else { return [] }
        return (try? JSONDecoder().decode([MicrophonePriorityEntry].self, from: data)) ?? []
    }

    public static func save(_ entries: [MicrophonePriorityEntry], to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    /// The stored order with the connected mics' names brought up to date and
    /// the ones never seen before added at the end, the iPhone's own mic
    /// first among them so the first list keeps today's behaviour.
    public static func merging(
        _ available: [AvailableMicrophone],
        into stored: [MicrophonePriorityEntry]
    ) -> [MicrophonePriorityEntry] {
        var entries = stored
        for mic in available {
            if let index = entries.firstIndex(where: { $0.uid == mic.uid }) {
                entries[index].name = mic.name
                entries[index].kind = mic.kind
            }
        }
        let known = Set(entries.map(\.uid))
        let unseen = available
            .filter { !known.contains($0.uid) }
            .enumerated()
            .sorted { lhs, rhs in
                let lhsBuiltIn = lhs.element.kind == .builtIn
                let rhsBuiltIn = rhs.element.kind == .builtIn
                return lhsBuiltIn != rhsBuiltIn ? lhsBuiltIn : lhs.offset < rhs.offset
            }
            .map(\.element)
        entries += unseen.map { MicrophonePriorityEntry(uid: $0.uid, name: $0.name, kind: $0.kind) }
        return entries
    }

    /// The first listed mic that is connected now; `nil` lets iOS choose.
    public static func pick(
        from entries: [MicrophonePriorityEntry],
        available: [AvailableMicrophone]
    ) -> AvailableMicrophone? {
        for entry in entries {
            if let mic = available.first(where: { $0.uid == entry.uid }) {
                return mic
            }
        }
        return nil
    }
}
