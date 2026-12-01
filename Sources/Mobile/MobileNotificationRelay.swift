import CmuxSettings
import Foundation
import os

private let notificationRelayLog = Logger(subsystem: "com.cmuxterm.app", category: "mobile-notification-relay")

/// Mirrors this Mac's cmux notifications to paired iPhones over their live
/// connections; there is no push service (PLAN_ios_app_without_servers.md,
/// phase 5a). The store hands every change of its notification list here.
///
/// - `notification.created`: a new unread notification, with its text, when
///   Settings > Mobile > Notify iPhones allows it right now.
/// - `notification.dismissed`: ids read or removed on this Mac, so the phone
///   clears the matching banners; also remembered as tombstones for the
///   phone's reconnect sweep (`mobile.notification.reconcile`).
/// - `notification.badge`: the unread count whenever it changes; the phone sets
///   its icon badge to it.
///
/// Only connections that authenticated and subscribed to a topic receive it
/// (``MobileHostService/emitEvent(topic:payload:)``).
@MainActor
final class MobileNotificationRelay {
    static let shared = MobileNotificationRelay(
        defaults: .standard,
        presence: {
            var cache = MacPresenceDecisionCache()
            let monitor = MacPresenceMonitor.live()
            return { cache.decision(from: monitor) }
        }(),
        hasSubscribers: MobileHostService.hasSubscribers(topic:),
        emit: MobileHostService.emitEvent(topic:payload:)
    )

    static let createdTopic = "notification.created"
    static let dismissedTopic = "notification.dismissed"
    static let badgeTopic = "notification.badge"
    static let tombstoneDefaultsKey = "cmux.notifications.dismissedTombstoneIds"
    static let tombstoneCapacity = 512

    /// What one change of the notification list means for a phone.
    struct Change: Equatable {
        /// Notifications that are new and unread.
        var created: [TerminalNotification]
        /// Ids read or removed on this Mac.
        var handledIDs: [String]
    }

    private let defaults: UserDefaults
    private let presence: () -> MacPresenceMonitor.Decision
    private let hasSubscribers: (String) -> Bool
    private let emit: (String, [String: Any]) -> Void
    private var lastEmittedBadgeCount: Int?
    private var tombstoneOrder: [UUID]?

    init(
        defaults: UserDefaults,
        presence: @escaping () -> MacPresenceMonitor.Decision,
        hasSubscribers: @escaping (String) -> Bool,
        emit: @escaping (String, [String: Any]) -> Void
    ) {
        self.defaults = defaults
        self.presence = presence
        self.hasSubscribers = hasSubscribers
        self.emit = emit
    }

    /// Called by ``TerminalNotificationStore`` on every change of its list.
    func notificationsDidChange(from old: [TerminalNotification], to new: [TerminalNotification], unreadCount: Int) {
        let change = Self.change(from: old, to: new)
        if !change.handledIDs.isEmpty {
            rememberDismissed(change.handledIDs.compactMap(UUID.init(uuidString:)))
            emit(Self.dismissedTopic, ["ids": change.handledIDs, "unread_count": unreadCount])
        }
        if !change.created.isEmpty, hasSubscribers(Self.createdTopic) {
            let mode = SettingCatalog().mobile.phoneNotifications.value(in: defaults)
            if Self.shouldForward(mode, presence: presence()) {
                for notification in change.created {
                    emit(Self.createdTopic, Self.createdPayload(notification, unreadCount: unreadCount))
                }
            } else {
                notificationRelayLog.debug("not forwarding \(change.created.count, privacy: .public) notification(s): mode \(mode.rawValue, privacy: .public)")
            }
        }
        if unreadCount != lastEmittedBadgeCount {
            lastEmittedBadgeCount = unreadCount
            emit(Self.badgeTopic, ["unread_count": unreadCount])
        }
    }

    /// Whether `id` was read or removed here recently (it may have left the
    /// store), for the phone's reconnect sweep.
    func wasDismissed(_ id: UUID) -> Bool {
        loadTombstones().contains(id)
    }

    nonisolated static func change(from old: [TerminalNotification], to new: [TerminalNotification]) -> Change {
        let newByID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let oldIDs = Set(old.map(\.id))
        var handled: [String] = []
        var seen = Set<UUID>()
        for notification in old where seen.insert(notification.id).inserted {
            if let current = newByID[notification.id] {
                if !notification.isRead, current.isRead { handled.append(notification.id.uuidString) }
            } else {
                handled.append(notification.id.uuidString)
            }
        }
        var createdIDs = Set<UUID>()
        let created = new.filter { !$0.isRead && !oldIDs.contains($0.id) && createdIDs.insert($0.id).inserted }
        return Change(created: created, handledIDs: handled)
    }

    nonisolated static func shouldForward(
        _ mode: PhoneNotificationForwarding,
        presence: @autoclosure () -> MacPresenceMonitor.Decision
    ) -> Bool {
        switch mode {
        case .never: false
        case .always: true
        case .whenAway: !presence().isActive
        }
    }

    nonisolated static func createdPayload(_ notification: TerminalNotification, unreadCount: Int) -> [String: Any] {
        [
            "notification_id": notification.id.uuidString,
            "workspace_id": notification.tabId.uuidString,
            "surface_id": notification.surfaceId?.uuidString ?? NSNull(),
            "title": notification.title,
            "subtitle": notification.subtitle,
            "body": notification.body,
            "created_at": notification.createdAt.timeIntervalSince1970,
            "unread_count": unreadCount,
        ]
    }

    // MARK: Tombstones

    private func loadTombstones() -> [UUID] {
        if let tombstoneOrder { return tombstoneOrder }
        let stored = (defaults.stringArray(forKey: Self.tombstoneDefaultsKey) ?? []).compactMap(UUID.init(uuidString:))
        tombstoneOrder = stored
        return stored
    }

    private func rememberDismissed(_ ids: [UUID]) {
        var order = loadTombstones()
        let existing = Set(order)
        order.append(contentsOf: ids.filter { !existing.contains($0) })
        if order.count > Self.tombstoneCapacity {
            order.removeFirst(order.count - Self.tombstoneCapacity)
        }
        tombstoneOrder = order
        defaults.set(order.map(\.uuidString), forKey: Self.tombstoneDefaultsKey)
    }
}
