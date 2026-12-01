#if os(iOS)
import CMUXMobileCore
import CmuxMobileShell
import CmuxMobileShellModel
import Foundation
import Observation
import UIKit
import UserNotifications
import os

private let notificationLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.cmux.ios", category: "notifications")

/// Bridges local notifications between the app-target `AppDelegate` and the
/// mobile shell store: drives the opt-in, and routes foreground presentation,
/// taps and dismissals to the active ``CMUXMobileShellStore`` for "mirror
/// macOS" suppression, deep links, and dismiss sync with the Mac. There is no
/// remote push: notifications come from the paired Mac over its own connection
/// (PLAN_ios_app_without_servers.md).
///
/// The coordinator is the seam between the `UIApplicationDelegate` (which must
/// own `UNUserNotificationCenterDelegate`) and the per-scene store. Constructed
/// once at the composition root and injected into the SwiftUI environment and
/// the app delegate; no singleton.
@MainActor
@Observable
public final class MobileNotificationCoordinator {
    /// Durable phone→Mac dismiss outbox for swipes that arrive before any shell
    /// store exists (a background launch from Notification Center). Backed by
    /// the same `UserDefaults` key the store's own queue uses, so the store's
    /// flush-on-subscribe delivers these too.
    @ObservationIgnored private let pendingDismissQueue: PendingNotificationDismissQueue
    // UserDefaults is Apple-documented thread-safe; a synchronous read mirrors
    // the opt-in flag for the menu UI without awaiting the actor service.
    private nonisolated(unsafe) let defaults: UserDefaults
    /// Shared with the shell, which only posts the Mac's notifications while it is set.
    private static let enabledKey = MobileLocalNotifications.enabledDefaultsKey

    /// The category every cmux terminal notification uses. The matching
    /// ``UNNotificationCategory`` registered below carries
    /// `.customDismissAction`, so a swipe/clear delivers
    /// `UNNotificationDismissActionIdentifier` to the app and we can forward the
    /// dismiss to the Mac.
    public static let dismissSyncCategoryIdentifier = MobileLocalNotifications.categoryIdentifier

    @ObservationIgnored private weak var store: CMUXMobileShellStore?

    /// A tap whose navigation could not complete yet. On a cold launch the
    /// notification-center delegate delivers the tap before the root view has
    /// mounted (no store bound yet), and even once bound the tapped workspace
    /// is not in the store until the Mac attach finishes. The tap is parked
    /// here and re-applied from ``bind(store:)`` and ``workspacesDidChange()``
    /// until the target exists or the request expires.
    private struct PendingDeeplink {
        let workspaceId: String?
        let surfaceId: String?
        let macDeviceId: String?
        let createdAt: Date
    }

    @ObservationIgnored private var pendingDeeplink: PendingDeeplink?
    /// Bounded so a tap from long ago cannot yank the user out of whatever
    /// they navigated to in the meantime, but generous enough to cover cold
    /// launch plus a slow attach.
    private static let pendingDeeplinkLifetime: TimeInterval = 120
    @ObservationIgnored private let now: () -> Date

    /// Creates a notification coordinator.
    /// - Parameters:
    ///   - defaults: The store backing the opt-in flag. Defaults to `.standard`.
    ///   - pendingDismissQueue: The durable phone→Mac dismiss outbox shared (via
    ///     `UserDefaults`) with the shell store, used when a swipe arrives before
    ///     any store exists. Defaults to the standard-defaults-backed queue.
    ///   - now: Clock seam for the pending-deeplink expiry. Defaults to
    ///     `Date.init`.
    public init(
        defaults: UserDefaults = .standard,
        pendingDismissQueue: PendingNotificationDismissQueue = PendingNotificationDismissQueue(),
        now: @escaping () -> Date = Date.init
    ) {
        self.defaults = defaults
        self.pendingDismissQueue = pendingDismissQueue
        self.now = now
    }

    /// Whether the user has opted into phone notifications (synchronous mirror).
    public var isEnabled: Bool { defaults.bool(forKey: Self.enabledKey) }

    /// Point routing at the active store (called by the root view on appear).
    public func bind(store: CMUXMobileShellStore) {
        self.store = store
        applyPendingDeeplinkIfReady()
    }

    /// Re-apply a parked notification tap once its target can exist. Called by
    /// the root view whenever the store's workspace list changes (the list is
    /// empty until the Mac attach completes).
    public func workspacesDidChange() {
        applyPendingDeeplinkIfReady()
    }

    /// Install the notification-center delegate and register the dismiss-sync
    /// notification category. Call once at launch from the AppDelegate.
    public func configure(delegate: any UNUserNotificationCenterDelegate) {
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        // The category must carry `.customDismissAction` so a swipe/clear of a
        // cmux banner delivers `UNNotificationDismissActionIdentifier` to the
        // delegate; that is what lets us tell the Mac the user dismissed it.
        let dismissSyncCategory = UNNotificationCategory(
            identifier: Self.dismissSyncCategoryIdentifier,
            actions: [],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        center.setNotificationCategories([dismissSyncCategory])
    }

    /// Opt in: request system authorization and persist the flag. Returns
    /// whether authorization was granted.
    @discardableResult
    public func enable() async -> Bool {
        notificationLog.notice("requesting notification authorization")
        let granted: Bool
        do {
            granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            notificationLog.error("notification authorization failed: \(String(describing: error), privacy: .public)")
            granted = false
        }
        notificationLog.notice("notification authorization granted=\(granted, privacy: .public)")
        defaults.set(granted, forKey: Self.enabledKey)
        return granted
    }

    /// Opt out of agent notifications.
    public func disable() {
        defaults.set(false, forKey: Self.enabledKey)
    }

    /// Whether to show a banner while the app is foreground. Suppressed when the
    /// user is already viewing the terminal the notification is about.
    public func shouldPresentInForeground(workspaceId: String?, surfaceId: String?) -> Bool {
        shouldPresentInForeground(workspaceId: workspaceId, surfaceId: surfaceId, macDeviceId: nil)
    }

    /// Whether to show a banner while the app is foreground, scoped to the Mac
    /// that sent the notification when the payload includes it.
    public func shouldPresentInForeground(workspaceId: String?, surfaceId: String?, macDeviceId: String?) -> Bool {
        guard let store, let workspaceId,
              store.selectedWorkspaceMatches(remoteWorkspaceID: workspaceId, macDeviceID: macDeviceId) else {
            return true
        }
        if let surfaceId {
            return store.selectedTerminalID?.rawValue != surfaceId
        }
        return false
    }

    /// Deep-link to the workspace/terminal a tapped notification refers to.
    ///
    /// The tap is parked first and applied through one path: a cold launch
    /// delivers the tap before the root view has bound a store, and a
    /// warm-but-detached app has not loaded the workspace yet. Navigating
    /// immediately in those states is what stranded users on the workspaces
    /// home screen.
    public func handleTap(workspaceId: String?, surfaceId: String?) {
        handleTap(workspaceId: workspaceId, surfaceId: surfaceId, macDeviceId: nil)
    }

    /// Deep-link to the workspace/terminal a tapped notification refers to,
    /// using the sending Mac id to disambiguate duplicate Mac-local ids.
    public func handleTap(workspaceId: String?, surfaceId: String?, macDeviceId: String?) {
        pendingDeeplink = PendingDeeplink(
            workspaceId: workspaceId,
            surfaceId: surfaceId,
            macDeviceId: macDeviceId,
            createdAt: now()
        )
        applyPendingDeeplinkIfReady()
    }

    /// Apply the parked tap if its target can be navigated to right now;
    /// otherwise keep it parked for the next ``bind(store:)`` or
    /// ``workspacesDidChange()``.
    private func applyPendingDeeplinkIfReady() {
        guard let pending = pendingDeeplink else { return }
        guard now().timeIntervalSince(pending.createdAt) < Self.pendingDeeplinkLifetime else {
            pendingDeeplink = nil
            return
        }
        guard let store else { return }

        // Resolve the workspace to navigate to: the explicit target, or for a
        // surface-only tap the workspace that owns the terminal. Unresolvable
        // means "not loaded yet": stay parked for the next topology change so
        // the tap is never spent on a selection that cannot navigate.
        let workspaceTarget: MobileWorkspacePreview.ID
        if let workspaceId = pending.workspaceId {
            guard let resolved = store.workspaceID(
                matchingRemoteWorkspaceID: workspaceId,
                macDeviceID: pending.macDeviceId
            ) else { return }
            workspaceTarget = resolved
        } else if let surfaceId = pending.surfaceId {
            guard let owner = store.workspaceID(
                containingSurfaceID: surfaceId,
                macDeviceID: pending.macDeviceId
            ) else { return }
            workspaceTarget = owner
        } else {
            pendingDeeplink = nil
            return
        }

        if let surfaceId = pending.surfaceId,
           !store.workspace(workspaceTarget, containsSurfaceID: surfaceId) {
            // The workspace is here but its terminal snapshot is not (still
            // loading, or the terminal was closed). Land the user in the right
            // workspace now and keep only the surface part parked so it can
            // resolve if the terminal arrives, bounded by the same expiry.
            store.navigateToWorkspaceForDeeplink(workspaceTarget)
            pendingDeeplink = PendingDeeplink(
                workspaceId: nil,
                surfaceId: surfaceId,
                macDeviceId: pending.macDeviceId,
                createdAt: pending.createdAt
            )
            return
        }

        store.navigateToWorkspaceForDeeplink(workspaceTarget)
        if let surfaceId = pending.surfaceId {
            store.selectTerminal(MobileTerminalPreview.ID(rawValue: surfaceId))
        }
        pendingDeeplink = nil
    }

    /// Forward a phone-side notification dismissal to the paired Mac so it marks
    /// the notification read and clears its own banner. Fire-and-forget over the
    /// attach channel; carries only the opaque notification id, never content.
    ///
    /// Durable: a swipe can background-launch the app from Notification Center
    /// before any scene — and therefore any store — exists. In that case the id
    /// is parked in ``PendingNotificationDismissQueue`` and the store flushes it
    /// on its next successful (re)subscribe. With a store, the store's own
    /// enqueue-first send provides the same guarantee for a down channel.
    /// - Parameters:
    ///   - notificationId: The stable id of the dismissed notification
    ///     (`request.identifier`, with `cmux.notificationId` as a fallback).
    ///   - macDeviceId: The Mac that owns the notification, from the `cmux`
    ///     user info. Without it the dismiss routes through the foreground Mac.
    public func handleDismiss(notificationId: String?, macDeviceId: String?) async {
        guard let notificationId else { return }
        let trimmed = notificationId.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let mac = macDeviceId?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let store else {
            pendingDismissQueue.enqueue([trimmed], macDeviceID: mac?.isEmpty == false ? mac : nil)
            return
        }
        await store.dismissNotification(ids: [trimmed], macDeviceID: mac?.isEmpty == false ? mac : nil)
    }
}
#endif
