import CmuxSettings
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// What the Mac sends a paired phone when its notification list changes
/// (PLAN_ios_app_without_servers.md, phase 5a), with presence, subscribers and
/// the event sink injected.
@MainActor
@Suite struct MobileNotificationRelayTests {
    private final class Sink {
        var events: [(topic: String, payload: [String: Any])] = []
        func topics() -> [String] { events.map(\.topic) }
        func payloads(_ topic: String) -> [[String: Any]] { events.filter { $0.topic == topic }.map(\.payload) }
    }

    private let suiteName = "MobileNotificationRelayTests.\(UUID().uuidString)"

    private func relay(
        mode: PhoneNotificationForwarding = .always,
        macActive: Bool = false,
        subscribed: Bool = true,
        sink: Sink
    ) throws -> (MobileNotificationRelay, UserDefaults) {
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        SettingCatalog().mobile.phoneNotifications.set(mode, in: defaults)
        let decision = MacPresenceMonitor.Decision(
            verdict: macActive ? .active(secondsSinceLastHardwareInput: 1) : .awayConsoleSessionInactiveOrLocked,
            evaluatedAt: Date()
        )
        let relay = MobileNotificationRelay(
            defaults: defaults,
            presence: { decision },
            hasSubscribers: { _ in subscribed },
            emit: { sink.events.append(($0, $1)) }
        )
        return (relay, defaults)
    }

    private func notification(read: Bool = false, title: String = "Build finished") -> TerminalNotification {
        TerminalNotification(
            id: UUID(),
            tabId: UUID(),
            surfaceId: UUID(),
            panelId: nil,
            title: title,
            subtitle: "cmux",
            body: "All 42 tests passed",
            createdAt: Date(timeIntervalSince1970: 1_750_000_000),
            isRead: read
        )
    }

    @Test func aNewUnreadNotificationIsSentWithItsTextAndTheBadge() throws {
        // Arrange
        let sink = Sink()
        let (relay, defaults) = try relay(sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let new = notification()

        // Act
        relay.notificationsDidChange(from: [], to: [new], unreadCount: 1)

        // Assert
        #expect(sink.topics() == ["notification.created", "notification.badge"])
        let created = try #require(sink.payloads("notification.created").first)
        #expect(created["notification_id"] as? String == new.id.uuidString)
        #expect(created["workspace_id"] as? String == new.tabId.uuidString)
        #expect(created["surface_id"] as? String == new.surfaceId?.uuidString)
        #expect(created["title"] as? String == "Build finished")
        #expect(created["body"] as? String == "All 42 tests passed")
        #expect(created["unread_count"] as? Int == 1)
        #expect(sink.payloads("notification.badge").first?["unread_count"] as? Int == 1)
    }

    @Test func whenAwayHoldsNotificationsBackWhileTheUserIsAtTheMac() throws {
        let sink = Sink()
        let (relay, defaults) = try relay(mode: .whenAway, macActive: true, sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        relay.notificationsDidChange(from: [], to: [notification()], unreadCount: 1)

        #expect(sink.topics() == ["notification.badge"], "the badge still syncs; only the banner is held back")
    }

    @Test func whenAwaySendsWhileTheMacIsLocked() throws {
        let sink = Sink()
        let (relay, defaults) = try relay(mode: .whenAway, macActive: false, sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        relay.notificationsDidChange(from: [], to: [notification()], unreadCount: 1)

        #expect(sink.topics().contains("notification.created"))
    }

    @Test func neverSendsNoBanners() throws {
        let sink = Sink()
        let (relay, defaults) = try relay(mode: .never, sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        relay.notificationsDidChange(from: [], to: [notification()], unreadCount: 1)

        #expect(!sink.topics().contains("notification.created"))
    }

    @Test func aNotificationAlreadyReadOnArrivalIsNotSent() throws {
        // The Mac marks a notification read at once when the user is looking at
        // its terminal; the phone must not buzz for it.
        let sink = Sink()
        let (relay, defaults) = try relay(sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        relay.notificationsDidChange(from: [], to: [notification(read: true)], unreadCount: 0)

        #expect(!sink.topics().contains("notification.created"))
    }

    @Test func nothingIsSentWithoutASubscribedPhone() throws {
        let sink = Sink()
        let (relay, defaults) = try relay(subscribed: false, sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        relay.notificationsDidChange(from: [], to: [notification()], unreadCount: 1)

        #expect(!sink.topics().contains("notification.created"))
    }

    @Test func readingAndRemovingDismissOnThePhone() throws {
        // Arrange
        let sink = Sink()
        let (relay, defaults) = try relay(sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let a = notification(title: "a")
        let b = notification(title: "b")
        var aRead = a
        aRead.isRead = true

        // Act: a is read, b is removed.
        relay.notificationsDidChange(from: [a, b], to: [aRead], unreadCount: 0)

        // Assert
        let dismissed = try #require(sink.payloads("notification.dismissed").first)
        #expect(Set(dismissed["ids"] as? [String] ?? []) == [a.id.uuidString, b.id.uuidString])
        #expect(dismissed["unread_count"] as? Int == 0)
        #expect(!sink.topics().contains("notification.created"))
    }

    @Test func theBadgeIsSentOnlyWhenTheCountChanges() throws {
        let sink = Sink()
        let (relay, defaults) = try relay(sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let first = notification()

        relay.notificationsDidChange(from: [], to: [first], unreadCount: 1)
        relay.notificationsDidChange(from: [first], to: [first], unreadCount: 1)

        #expect(sink.payloads("notification.badge").count == 1)
    }

    @Test func dismissedIdsSurviveARelaunchForTheReconnectSweep() throws {
        // Arrange
        let sink = Sink()
        let (relay, defaults) = try relay(sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let removed = notification()
        relay.notificationsDidChange(from: [removed], to: [], unreadCount: 0)

        // Act: a fresh relay over the same defaults (the Mac restarted).
        let (relaunched, _) = try self.relay(sink: Sink())

        // Assert
        #expect(relaunched.wasDismissed(removed.id))
        #expect(!relaunched.wasDismissed(UUID()))
    }

    @Test func tombstonesKeepOnlyTheNewestIds() throws {
        let sink = Sink()
        let (relay, defaults) = try relay(sink: sink)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let batch = (0..<(MobileNotificationRelay.tombstoneCapacity + 10)).map { _ in notification(read: true) }

        relay.notificationsDidChange(from: batch, to: [], unreadCount: 0)

        #expect(!relay.wasDismissed(batch[0].id), "the oldest ids are evicted")
        #expect(relay.wasDismissed(batch[batch.count - 1].id))
        #expect((defaults.stringArray(forKey: MobileNotificationRelay.tombstoneDefaultsKey) ?? []).count == MobileNotificationRelay.tombstoneCapacity)
    }
}
