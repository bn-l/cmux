import Foundation
import Testing

@testable import CmuxSettingsUI

/// The Mobile section's paired-device list model and its row text.
@MainActor
@Suite struct MobilePairedDevicesModelTests {
    private func device(_ name: String, lastSeen: Date?) -> MobilePairedDeviceSnapshot {
        MobilePairedDeviceSnapshot(
            id: UUID().uuidString,
            name: name,
            pairedAt: Date(timeIntervalSince1970: 1_800_000_000),
            lastSeenAt: lastSeen
        )
    }

    @Test func initializationTouchesNothing() {
        // Arrange
        var reads = 0
        var streams = 0

        // Act
        _ = MobilePairedDevicesModel(
            currentDevices: { reads += 1; return [] },
            makeStream: { streams += 1; return AsyncStream { $0.finish() } }
        )

        // Assert
        #expect(reads == 0)
        #expect(streams == 0)
    }

    @Test func seedsFromTheHostThenFollowsUpdates() async throws {
        // Arrange
        let first = device("iPhone A", lastSeen: nil)
        let second = device("iPhone B", lastSeen: Date())
        let (stream, continuation) = AsyncStream<[MobilePairedDeviceSnapshot]>.makeStream()
        let model = MobilePairedDevicesModel(currentDevices: { [first] }, makeStream: { stream })

        // Act
        model.startObserving()
        let seeded = model.devices
        continuation.yield([first, second])
        for _ in 0..<50 where model.devices.count != 2 {
            try await Task.sleep(for: .milliseconds(20))
        }

        // Assert
        #expect(seeded == [first])
        #expect(model.devices == [first, second], "the model did not follow the host's update")
        continuation.finish()
    }

    @Test func rowSubtitleSaysWhetherTheDeviceHasConnected() {
        let never = MobileSection.pairedDeviceSubtitle(device("A", lastSeen: nil))
        let seen = MobileSection.pairedDeviceSubtitle(device("B", lastSeen: Date(timeIntervalSince1970: 1_800_100_000)))
        #expect(never.hasPrefix("Paired "))
        #expect(never.contains("Not connected yet"))
        #expect(seen.contains("Last connected"))
        #expect(!seen.contains("Not connected yet"))
    }
}
