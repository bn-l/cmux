import Foundation

#if DEBUG
struct MultiWindowNotificationUITestFixture {
    let notification1: TerminalNotification?
    let notification2: TerminalNotification?
    let workspaceTitle1: String
    let workspaceTitle2: String
}

extension AppDelegate {
    func makeMultiWindowNotificationUITestFixture(
        first: (tabManager: TabManager, tabId: UUID),
        second: (tabManager: TabManager, tabId: UUID),
        store: TerminalNotificationStore
    ) -> MultiWindowNotificationUITestFixture {
        let workspaceTitle1 = "Notification Workspace One"
        let workspaceTitle2 = "Notification Workspace Two"
        first.tabManager.setCustomTitle(
            tabId: first.tabId,
            title: workspaceTitle1,
            propagateToRemoteTmux: false
        )
        second.tabManager.setCustomTitle(
            tabId: second.tabId,
            title: workspaceTitle2,
            propagateToRemoteTmux: false
        )

        // W1 first: Cmd+Shift+U visits unread notifications oldest first
        // (AttentionQueue), so W1 in the first window is the jump target and W2
        // in the second window stays unread for the popover click.
        store.addNotification(
            tabId: first.tabId,
            surfaceId: nil,
            title: "W1",
            subtitle: "multiwindow",
            body: ""
        )

        // Ensure the second notification isn't suppressed just because its window is focused.
        let previousFocusOverride = AppFocusState.overrideIsFocused
        AppFocusState.overrideIsFocused = false
        store.addNotification(
            tabId: second.tabId,
            surfaceId: nil,
            title: "W2",
            subtitle: "multiwindow",
            body: ""
        )
        AppFocusState.overrideIsFocused = previousFocusOverride

        return MultiWindowNotificationUITestFixture(
            notification1: store.notifications.first {
                $0.tabId == first.tabId && $0.title == "W1"
            },
            notification2: store.notifications.first {
                $0.tabId == second.tabId && $0.title == "W2"
            },
            workspaceTitle1: workspaceTitle1,
            workspaceTitle2: workspaceTitle2
        )
    }
}
#endif
