import Foundation
import CMUXMobileCore
import CmuxMobileShell
import CmuxMobileShellModel
import CmuxMobileSupport
import CmuxMobileWorkspace
import SwiftUI
#if os(iOS)
@preconcurrency import UIKit
#elseif os(macOS)
import AppKit
#endif

/// The app's root: onboarding once, then the pairing flow until a Mac is
/// paired, then the workspace list. There is no account and no sign-in; the
/// paired Macs are the only state (PLAN_ios_app_without_servers.md).
struct CMUXMobileRootView: View {
    @Bindable var store: CMUXMobileShellStore
    @Environment(\.scenePhase) private var scenePhase
    #if os(iOS)
    @Environment(MobileNotificationCoordinator.self) private var notificationCoordinator
    /// The persisted first-run onboarding "seen" flag store. The one-time
    /// onboarding screen gates ahead of the never-paired add-device state.
    private let onboardingStore: MobileOnboardingStore
    /// Mirrors ``MobileOnboardingStore/hasSeenOnboarding`` so completing
    /// onboarding (which calls `markSeen()` in the button action) re-renders the
    /// root and falls through to the pairing flow. Seeded synchronously from the
    /// store so the very first frame already reflects a prior install's state and
    /// never flashes onboarding for a returning user.
    @State private var hasSeenOnboarding: Bool
    #endif
    @State private var didConsumeUITestAttachURL = false
    @State private var isShowingAddDeviceSheet = false
    #if os(iOS)
    @State private var addDeviceSheetDetent: PresentationDetent = .large
    #endif
    /// The app's one tailnet detector, built at the composition root and
    /// injected through the environment so pairing, the disconnected shell,
    /// and future setup-help surfaces share the same signal. Re-evaluates on
    /// connectivity changes by itself; the scene-phase handler below covers
    /// foreground returns. `nil` when unwired (previews), which shows no
    /// Tailscale guidance.
    @Environment(\.tailscaleStatusMonitor) private var tailscaleStatusMonitor

    #if os(iOS)
    init(store: CMUXMobileShellStore, onboardingStore: MobileOnboardingStore) {
        self.store = store
        self.onboardingStore = onboardingStore
        _hasSeenOnboarding = State(initialValue: onboardingStore.hasSeenOnboarding)
    }
    #else
    init(store: CMUXMobileShellStore) {
        self.store = store
    }
    #endif

    private var shouldShowTerminalLayoutPreview: Bool {
        #if os(iOS) && DEBUG
        return UITestConfig.terminalLayoutPreviewEnabled
        #else
        return false
        #endif
    }

    private var shouldShowWorkspaceListLayoutPreview: Bool {
        #if os(iOS) && DEBUG
        return UITestConfig.workspaceListLayoutPreviewEnabled
        #else
        return false
        #endif
    }

    private var shouldShowStreamingChatPreview: Bool {
        #if os(iOS) && DEBUG
        return UITestConfig.streamingChatPreviewEnabled
        #else
        return false
        #endif
    }

    @ViewBuilder private var streamingChatPreview: some View {
        #if os(iOS) && DEBUG
        StreamingChatPreviewView()
        #else
        EmptyView()
        #endif
    }

    @ViewBuilder private var terminalLayoutPreview: some View {
        #if os(iOS) && DEBUG
        TerminalLayoutPreviewView()
        #else
        EmptyView()
        #endif
    }

    @ViewBuilder private var workspaceListLayoutPreview: some View {
        #if os(iOS) && DEBUG
        WorkspaceListLayoutPreviewView()
        #else
        EmptyView()
        #endif
    }

    var body: some View {
        rootContent
        .sheet(isPresented: addDeviceSheetBinding) {
            pairingSheet
        }
        .animation(.snappy(duration: 0.18), value: store.phase)
        .onAppear {
            store.resumeForegroundRefresh()
            #if os(iOS)
            notificationCoordinator.bind(store: store)
            #endif
            reconnectStoredMacIfNeeded()
        }
        #if os(iOS)
        // A notification tap can arrive before the workspace (or terminal) it
        // targets is loaded (cold launch, or attach still in flight); re-apply
        // the parked deep link as the lists fill in. The version counter is a
        // cheap change signal: it bumps on any workspace or terminal list
        // mutation without allocating ID arrays on every body evaluation.
        .onChange(of: store.workspaceTopologyVersion) { _, _ in
            notificationCoordinator.workspacesDidChange()
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { store.suspendForegroundRefresh(); return }
            store.resumeForegroundRefresh()
            // The user may have toggled Tailscale while we were backgrounded.
            tailscaleStatusMonitor?.refresh()
        }
        .onOpenURL { url in
            // The Camera app hands a scanned pairing QR to the app as a link.
            guard CmxPairingURLScheme.isPairingScheme(url.scheme) else { return }
            Task {
                if await store.connectPairingURLResult(url.absoluteString) == .failed {
                    showAddDevice()
                }
            }
        }
        .onChange(of: store.connectionState) { _, connectionState in
            if connectionState == .connected {
                isShowingAddDeviceSheet = false
            }
        }
    }

    @ViewBuilder
    private var rootContent: some View {
        if shouldShowDeleteComputersVerifier {
            deleteComputersVerifier
        } else if shouldShowAgentChatDemoPreview {
            agentChatDemoPreview
        } else if shouldShowTerminalLayoutPreview {
            terminalLayoutPreview
        } else if shouldShowWorkspaceListLayoutPreview {
            workspaceListLayoutPreview
        } else if shouldShowStreamingChatPreview {
            streamingChatPreview
        } else if store.connectionState != .connected && shouldShowRestoringStoredMac {
            RestoringStoredMacWorkspaceShell(
                store: store,
                showAddDevice: showAddDevice,
                reconnectStoredMac: reconnectStoredMacIfNeeded
            )
        } else if shouldShowOnboarding {
            // Show the one-time explainer before the add-device flow. This is
            // keyed only by onboarding completion so auto-pairing cannot defer
            // onboarding until the user later removes every computer.
            onboardingFlow
        } else if store.connectionState != .connected && !store.hasKnownPairedMac {
            // ONLY when there are no saved Macs at all: the add-device flow (it
            // auto-presents the pairing sheet since there is nothing to list).
            DisconnectedWorkspaceShellView(
                hasKnownPairedMac: store.hasKnownPairedMac,
                showAddDevice: showAddDevice,
                setupHelpHighlight: disconnectedSetupHelpHighlight,
                store: store
            )
        } else {
            // Connected, OR we have saved Macs and are auto-connecting in the
            // background: always show the integrated cross-Mac workspace list, so
            // the user never sees a "Your Macs" picker screen. The list renders
            // whatever workspaces have aggregated (foreground + live secondary
            // subscriptions); the foreground connection is established without any
            // tap. Opening a workspace attaches its Mac on demand.
            WorkspaceShellView(store: store, showAddDevice: showAddDevice)
        }
    }

    private var addDeviceSheetBinding: Binding<Bool> {
        Binding(
            get: { isShowingAddDeviceSheet },
            set: { isPresented in
                if isPresented {
                    showAddDevice()
                } else {
                    isShowingAddDeviceSheet = false
                }
            }
        )
    }

    @ViewBuilder
    private var pairingSheet: some View {
        PairingView(
            pairingCode: $store.pairingCode,
            connectionError: store.connectionError,
            connectionErrorGuidance: store.connectionErrorGuidance,
            connectPairingCode: {
                await store.connectPairingInput()
            },
            connectManualHost: { name, host, port, code in
                await store.connectManualHost(name: name, host: host, port: port, pairingCode: code)
            },
            cancelPairing: store.cancelPairing,
            cancel: { isShowingAddDeviceSheet = false }
        )
        #if os(iOS)
        .presentationDetents([.medium, .large], selection: $addDeviceSheetDetent)
        .presentationDragIndicator(.visible)
        #endif
    }

    /// Which setup gate the disconnected screen's "Trouble connecting?" help
    /// marks as the user's current step: a refusal by the Mac wins, since
    /// retrying cannot fix it; otherwise a returning device needs to reach its
    /// Mac, and a new one needs to pair.
    private var disconnectedSetupHelpHighlight: MobileSetupGuidanceState {
        MobileSetupGuidancePolicy.state(
            hasKnownPairedMac: store.hasKnownPairedMac,
            wasRefused: store.connectionRequiresReauth
        )
    }

    /// Whether the one-time first-run onboarding should be presented. Always
    /// `false` off iOS (onboarding is iOS-only).
    private var shouldShowOnboarding: Bool {
        #if os(iOS)
        return MobileOnboardingGate.shouldShowOnboarding(
            hasSeenOnboarding: hasSeenOnboarding
        )
        #else
        return false
        #endif
    }

    @ViewBuilder
    private var onboardingFlow: some View {
        #if os(iOS)
        OnboardingFlowView(onComplete: completeOnboarding)
        #else
        EmptyView()
        #endif
    }

    #if os(iOS)
    /// Persists the onboarding "seen" flag and re-renders so the root falls
    /// through to the pairing flow. Called from the onboarding button actions
    /// (Skip / Get started), not a view-lifecycle callback.
    private func completeOnboarding() {
        onboardingStore.markSeen()
        hasSeenOnboarding = true
    }
    #endif

    private var shouldShowRestoringStoredMac: Bool {
        store.workspaceListConnectionStatus != .connected && MobileRootGate.shouldShowRestoringStoredMac(
            connectionState: store.connectionState,
            isReconnectingStoredMac: store.isReconnectingStoredMac,
            hasKnownPairedMac: store.hasKnownPairedMac,
            pairedMacHintUndetermined: store.pairedMacHintUndetermined,
            didFinishStoredMacReconnectAttempt: store.didFinishStoredMacReconnectAttempt
        )
    }

    /// Starts the stored-Mac reconnect, unless a UI-test attach URL took over.
    /// Called on appear and from the restoring screen's retry.
    private func reconnectStoredMacIfNeeded() {
        guard !connectUITestAttachURLIfNeeded(), store.connectionState != .connected else { return }
        Task {
            await store.reconnectActiveMacIfAvailable(stackUserID: nil)
        }
    }

    private func showAddDevice() {
        #if os(iOS)
        addDeviceSheetDetent = .large
        #endif
        isShowingAddDeviceSheet = true
    }

    @discardableResult
    private func connectUITestAttachURLIfNeeded() -> Bool {
        #if DEBUG
        // Auto-pair when a pairing URL is supplied at launch
        // (CMUX_DOGFOOD_ATTACH_URL or, with mock data, CMUX_UITEST_ATTACH_URL):
        // the simulator end-to-end tests launch the phone with the tagged Mac
        // build's pairing offer. No-op unless one of them is set.
        guard !didConsumeUITestAttachURL,
              let attachURL = UITestConfig.dogfoodAttachURL ?? UITestConfig.attachURL else {
            return false
        }
        didConsumeUITestAttachURL = true
        Task {
            await store.connectPairingURL(attachURL)
        }
        return true
        #else
        return false
        #endif
    }
}
