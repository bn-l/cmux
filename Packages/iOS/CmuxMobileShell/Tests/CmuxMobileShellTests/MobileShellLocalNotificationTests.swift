import CMUXMobileCore
import CmuxMobileRPC
import Foundation
import Testing
import UserNotifications
@testable import CmuxMobileShell

/// The phone shows the paired Mac's notifications as local notifications,
/// fed by `notification.created` events on the live connection (no push).
@MainActor
@Suite struct MobileShellLocalNotificationTests {
    private func notificationCreatedFrame(_ payload: [String: Any]) throws -> Data {
        let envelope: [String: Any] = ["kind": "event", "topic": "notification.created", "payload": payload]
        return try MobileSyncFrameCodec.encodeFrame(JSONSerialization.data(withJSONObject: envelope))
    }

    private func connectedStore(
        clearer: RecordingDeliveredNotificationClearer
    ) async throws -> (MobileShellComposite, LivenessHostRouter, TransportBox) {
        let clock = TestClock()
        let router = LivenessHostRouter()
        let box = TransportBox()
        let store = MobileShellComposite(
            runtime: LivenessTestRuntime(
                transportFactory: LivenessTransportFactory(router: router, box: box),
                now: { clock.now }
            ),
            isSignedIn: true,
            deliveredNotificationClearer: clearer
        )
        let connected = await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56_584))
        #expect(connected, "scripted connect must succeed")
        let subscribed = try await pollUntil { await router.count(of: "mobile.events.subscribe") >= 1 }
        #expect(subscribed, "the store must subscribe to the Mac's events")
        // Same establishment point as `makeConnectedStore`: the event listener
        // is settled once the host's capabilities have resolved.
        let established = try await pollUntil { !store.supportedHostCapabilities.isEmpty }
        #expect(established, "scripted connect must resolve host capabilities")
        return (store, router, box)
    }

    @Test func aNotificationFromTheMacIsPostedWithWhereItCameFrom() async throws {
        // Arrange
        let clearer = RecordingDeliveredNotificationClearer()
        let (store, _, box) = try await connectedStore(clearer: clearer)
        let transport = try #require(box.get())

        // Act
        await transport.deliver(try notificationCreatedFrame([
            "notification_id": "11111111-2222-3333-4444-555555555555",
            "workspace_id": "live-workspace",
            "surface_id": "live-terminal",
            "title": "Claude needs input",
            "subtitle": "~/project",
            "body": "Allow edit?",
            "unread_count": 3,
        ]))

        // Assert
        let posted = try await pollUntil { !clearer.posted.isEmpty }
        #expect(posted, "the notification must be shown")
        let first = try #require(clearer.posted.first)
        #expect(first.notification.notificationID == "11111111-2222-3333-4444-555555555555")
        #expect(first.notification.title == "Claude needs input")
        #expect(first.notification.surfaceID == "live-terminal")
        #expect(first.notification.unreadCount == 3)
        #expect(first.macDeviceID == TestPairedMac.shared.macDeviceID)
        #expect(store.connectionState == .connected, "the store (whose event loop holds it weakly) stays alive")
    }

    @Test func aMalformedNotificationEventShowsNothing() async throws {
        // Arrange
        let clearer = RecordingDeliveredNotificationClearer()
        let (store, _, box) = try await connectedStore(clearer: clearer)
        let transport = try #require(box.get())

        // Act: no id, then a blank id, then a valid one as a sentinel.
        await transport.deliver(try notificationCreatedFrame(["title": "no id"]))
        await transport.deliver(try notificationCreatedFrame(["notification_id": "  ", "title": "blank id"]))
        await transport.deliver(try notificationCreatedFrame(["notification_id": "sentinel", "title": "ok"]))

        // Assert
        let sentinelArrived = try await pollUntil { clearer.posted.contains { $0.notification.notificationID == "sentinel" } }
        #expect(sentinelArrived)
        #expect(clearer.posted.map(\.notification.notificationID) == ["sentinel"])
        #expect(store.connectionState == .connected, "a malformed event must not drop the connection")
    }

    @Test func theContentCarriesWhatTapsAndDismissalsRouteBy() throws {
        // Arrange
        let event = try #require(MobileNotificationCreatedEvent.decode(Data("""
        {"notification_id":"n-1","workspace_id":"w-1","surface_id":"s-1","title":"T","subtitle":"S","body":"B","unread_count":-2}
        """.utf8)))

        // Act
        let content = MobileLocalNotifications.content(for: event, macDeviceID: "mac-1")

        // Assert
        #expect(content.title == "T" && content.subtitle == "S" && content.body == "B")
        #expect(content.categoryIdentifier == MobileLocalNotifications.categoryIdentifier)
        #expect(content.badge == 0, "a negative count is clamped")
        let cmux = try #require(content.userInfo["cmux"] as? [String: String])
        #expect(cmux == ["notificationId": "n-1", "workspaceId": "w-1", "surfaceId": "s-1", "macDeviceId": "mac-1"])
    }
}
