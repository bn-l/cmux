public import CmuxMobileRPC
public import Foundation
public import UserNotifications

/// How the phone shows the Mac's notifications as local notifications
/// (PLAN_ios_app_without_servers.md, phase 5a), and the keys the app's tap,
/// dismissal and settings code share with it.
///
/// lint:allow namespace-type — constants and a pure content builder with no
/// per-instance state.
public enum MobileLocalNotifications {
    /// Set when the user turns on agent notifications in the app's Settings.
    public static let enabledDefaultsKey = "cmux.notifications.enabled"

    /// The category every cmux notification uses. Its `.customDismissAction`
    /// lets the app forward a swipe-away to the Mac.
    public static let categoryIdentifier = "cmux.terminal"

    /// The notification content for one Mac notification. The `cmux` user-info
    /// block is what taps (deep link) and dismissals (sync back to the Mac)
    /// read.
    public static func content(
        for notification: MobileNotificationCreatedEvent,
        macDeviceID: String?
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.subtitle = notification.subtitle
        content.body = notification.body
        content.sound = .default
        content.categoryIdentifier = categoryIdentifier
        content.threadIdentifier = notification.workspaceID ?? ""
        if let unreadCount = notification.unreadCount {
            content.badge = NSNumber(value: max(0, unreadCount))
        }
        var cmux: [String: String] = ["notificationId": notification.notificationID]
        cmux["workspaceId"] = notification.workspaceID
        cmux["surfaceId"] = notification.surfaceID
        cmux["macDeviceId"] = macDeviceID
        content.userInfo = ["cmux": cmux]
        return content
    }
}
