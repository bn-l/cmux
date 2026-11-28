import CmuxMobileShell
import SwiftUI

private struct MobileConnectionRecoveryOverlay: ViewModifier {
    @Bindable var store: CMUXMobileShellStore
    var pairAgain: (() -> Void)?

    func body(content: Content) -> some View {
        content.overlay(alignment: .top) {
            MobileConnectionRecoveryBanner(
                connectionRequiresReauth: store.connectionRequiresReauth,
                connectionRecoveryFailed: store.connectionRecoveryFailed,
                isRecoveringConnection: store.isRecoveringConnection,
                connectionError: store.connectionError,
                retry: { store.retryMobileConnection() },
                pairAgain: pairAgain
            )
        }
    }
}

extension View {
    func mobileConnectionRecoveryOverlay(
        store: CMUXMobileShellStore,
        pairAgain: (() -> Void)?
    ) -> some View {
        modifier(MobileConnectionRecoveryOverlay(store: store, pairAgain: pairAgain))
    }
}
