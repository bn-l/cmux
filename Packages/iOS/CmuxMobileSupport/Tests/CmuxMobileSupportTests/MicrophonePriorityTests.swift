import Foundation
import Testing
@testable import CmuxMobileSupport

/// The dictation microphone order: a mic the user put first wins whenever it
/// is connected, newly seen mics never jump the queue, and mics that are away
/// keep their place.
@Suite struct MicrophonePriorityTests {
    private static let iPhone = AvailableMicrophone(uid: "Built-In Microphone", name: "iPhone Microphone", kind: .builtIn)
    private static let airPods = AvailableMicrophone(uid: "AA:BB:CC:DD:EE:FF-tacl", name: "Ben's AirPods Pro", kind: .bluetooth)
    private static let usbMic = AvailableMicrophone(uid: "AppleUSBAudioEngine:Rode:NT-USB", name: "NT-USB", kind: .usb)

    private static func entry(_ mic: AvailableMicrophone) -> MicrophonePriorityEntry {
        MicrophonePriorityEntry(uid: mic.uid, name: mic.name, kind: mic.kind)
    }

    @Test func theFirstListPutsTheIPhoneMicFirstWhateverOrderIOSListsThemIn() {
        // Arrange / Act
        let entries = MicrophonePriority.merging([Self.airPods, Self.usbMic, Self.iPhone], into: [])

        // Assert
        #expect(entries.map(\.uid) == [Self.iPhone.uid, Self.airPods.uid, Self.usbMic.uid])
        #expect(MicrophonePriority.pick(from: entries, available: [Self.airPods, Self.iPhone]) == Self.iPhone)
    }

    @Test func aNewlyConnectedHeadsetGoesLastAndDoesNotTakeOver() {
        // Arrange
        let stored = [Self.entry(Self.iPhone)]

        // Act
        let entries = MicrophonePriority.merging([Self.iPhone, Self.airPods], into: stored)

        // Assert
        #expect(entries.map(\.uid) == [Self.iPhone.uid, Self.airPods.uid])
        #expect(MicrophonePriority.pick(from: entries, available: [Self.iPhone, Self.airPods]) == Self.iPhone)
    }

    @Test func aMicTheUserPutFirstWinsWhileConnectedAndTheNextOneWhileAway() {
        // Arrange
        let stored = [Self.entry(Self.airPods), Self.entry(Self.usbMic), Self.entry(Self.iPhone)]

        // Act
        let withAirPods = MicrophonePriority.pick(from: stored, available: [Self.iPhone, Self.usbMic, Self.airPods])
        let withoutAirPods = MicrophonePriority.pick(from: stored, available: [Self.iPhone, Self.usbMic])

        // Assert
        #expect(withAirPods == Self.airPods)
        #expect(withoutAirPods == Self.usbMic)
    }

    @Test func micsThatAreAwayKeepTheirPlaceAndNameWhileTheConnectedOnesAreRenamed() {
        // Arrange
        let stored = [Self.entry(Self.airPods), Self.entry(Self.iPhone)]
        let renamed = AvailableMicrophone(uid: Self.iPhone.uid, name: "iPhone Mikrofon", kind: .builtIn)

        // Act
        let entries = MicrophonePriority.merging([renamed], into: stored)

        // Assert
        #expect(entries.map(\.uid) == [Self.airPods.uid, Self.iPhone.uid])
        #expect(entries[0].name == Self.airPods.name)
        #expect(entries[1].name == "iPhone Mikrofon")
    }

    @Test func withNoListedMicConnectedIOSChooses() {
        // Arrange
        let stored = [Self.entry(Self.airPods)]

        // Act / Assert
        #expect(MicrophonePriority.pick(from: stored, available: [Self.usbMic]) == nil)
        #expect(MicrophonePriority.pick(from: [], available: [Self.iPhone]) == nil)
    }

    @Test func theOrderSurvivesSavingAndLoading() throws {
        // Arrange
        let suite = "cmux.tests.microphonePriority.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let entries = [Self.entry(Self.usbMic), Self.entry(Self.iPhone), Self.entry(Self.airPods)]

        // Act
        MicrophonePriority.save(entries, to: defaults)

        // Assert
        #expect(MicrophonePriority.load(from: defaults) == entries)
    }

    @Test func unreadableStoredDataLoadsAsAnEmptyList() throws {
        // Arrange
        let suite = "cmux.tests.microphonePriority.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("not json".utf8), forKey: MicrophonePriority.defaultsKey)

        // Act / Assert
        #expect(MicrophonePriority.load(from: defaults).isEmpty)
    }
}
