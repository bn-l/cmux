import CMUXMobileCore
import UIKit
import UserNotifications
import cmuxFeature

/// App delegate for local notifications: the notification-center delegate
/// for foreground presentation, taps and dismissals. All notification policy
/// lives in ``MobileNotificationCoordinator``, constructed at the app
/// composition root and injected here by `cmuxApp`. There is no remote push.
final class CmuxAppDelegate: NSObject, @preconcurrency UIApplicationDelegate, UNUserNotificationCenterDelegate {
    /// The app-root notification coordinator, injected by `cmuxApp` at launch.
    @MainActor var notificationCoordinator: MobileNotificationCoordinator?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let ids = Self.cmuxIDs(from: notification.request.content.userInfo)
        let present = await notificationCoordinator?.shouldPresentInForeground(
            workspaceId: ids.workspaceId,
            surfaceId: ids.surfaceId,
            macDeviceId: ids.macDeviceId
        ) ?? true
        return present ? [.banner, .sound, .badge] : []
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        // A swipe/clear of a cmux banner delivers the custom dismiss action
        // (enabled via the `cmux.terminal` category's `.customDismissAction`).
        // Forward it to the Mac so the desktop banner + store entry clear too.
        let ids = Self.cmuxIDs(from: request.content.userInfo)
        if response.actionIdentifier == UNNotificationDismissActionIdentifier {
            await notificationCoordinator?.handleDismiss(
                notificationId: Self.notificationID(from: request),
                macDeviceId: ids.macDeviceId
            )
            return
        }
        // A tap (default action) deep-links to the workspace/terminal AND marks
        // the notification read on the Mac, mirroring the Mac's own tap path
        // (which opens + marks read). The two compose: deep-link locally, clear
        // on the Mac.
        await notificationCoordinator?.handleTap(
            workspaceId: ids.workspaceId,
            surfaceId: ids.surfaceId,
            macDeviceId: ids.macDeviceId
        )
        await notificationCoordinator?.handleDismiss(
            notificationId: Self.notificationID(from: request),
            macDeviceId: ids.macDeviceId
        )
    }

    private nonisolated static func cmuxIDs(
        from userInfo: [AnyHashable: Any]
    ) -> (workspaceId: String?, surfaceId: String?, macDeviceId: String?) {
        guard let cmux = userInfo["cmux"] as? [String: Any] else { return (nil, nil, nil) }
        return (
            cmux["workspaceId"] as? String,
            cmux["surfaceId"] as? String,
            cmux["macDeviceId"] as? String
        )
    }

    /// The stable Mac-side notification id for a delivered request, or `nil` when
    /// it does not carry one. The `cmux.notificationId` user-info key is
    /// authoritative; without it there is nothing on the Mac to mark read, so
    /// the dismiss is not forwarded.
    private nonisolated static func notificationID(from request: UNNotificationRequest) -> String? {
        guard let cmux = request.content.userInfo["cmux"] as? [String: Any],
              let id = (cmux["notificationId"] as? String)?.trimmingCharacters(in: .whitespaces),
              !id.isEmpty else {
            return nil
        }
        return id
    }
}
