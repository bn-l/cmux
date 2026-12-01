import CMUXMobileCore
import CmuxMobilePairedMac
import CmuxMobileShell
import CmuxMobileShellModel
import CmuxMobileSupport
@_exported import CmuxMobileShellUI
import CmuxMobileTransport
import Foundation
import OSLog
import SwiftUI

#if canImport(UIKit) && DEBUG
import CmuxMobileTerminal
#endif

private let mobileRootSceneLog = Logger(subsystem: "dev.cmux.ios", category: "mobile-root-scene")

/// Top-level mobile scene root.
///
/// Renders the live cmux mobile UI: a ``CMUXMobileAppView`` backed by a fresh
/// ``CMUXMobileShellStore``. There is no account: the store starts signed in
/// under ``MobileLocalIdentity``, and the paired Macs (and the pairing
/// credentials in the runtime) are the only state. In DEBUG builds, setting
/// `CMUX_ZOOM_STRESS=1` instead mounts the terminal zoom-stress repro harness
/// (`MobileZoomStressView`).
public struct CMUXMobileRootScene: View {
    private let runtime: CMUXMobileRuntime
    private let reachability: any ReachabilityProviding
    #if os(iOS)
    private let notificationCoordinator: MobileNotificationCoordinator
    private let displaySettings: MobileDisplaySettings
    /// The first-run onboarding "seen" flag store, injected into the root view so
    /// it gates the one-time onboarding screen ahead of the never-paired
    /// add-device state.
    private let onboardingStore: MobileOnboardingStore
    #endif
    /// The app-root tailnet detector (behind the shell UI's read-only
    /// observing port), injected into the environment so pairing and
    /// disconnected surfaces can explain a Tailscale-off phone. `nil` on
    /// non-iOS roots, which simply shows no Tailscale guidance.
    private let tailscaleStatusMonitor: (any TailscaleStatusObserving)?
    private let pairedMacStore: (any MobilePairedMacStoring)?
    /// Per-terminal composer drafts for the app session, so an unsent message
    /// survives keyboard dismiss and terminal switches. In-memory only.
    private let draftStore: any TerminalDraftStoring
    #if DEBUG
    /// The structured diagnostic log injected into the shell store. DEBUG-only.
    private let diagnosticLog: DiagnosticLog?
    #endif

    #if os(iOS)
    /// Creates the root scene.
    /// - Parameters:
    ///   - runtime: The mobile runtime that backs the shell store.
    ///   - reachability: The process-wide reachability monitor.
    ///   - notificationCoordinator: The app-root notification coordinator
    ///     (shared with the app delegate) injected into the environment.
    ///   - displaySettings: The app-root mobile display settings.
    ///   - onboardingStore: The first-run onboarding "seen" flag store.
    ///   - tailscaleStatusMonitor: The app-root tailnet detector.
    ///   - diagnosticLog: The structured diagnostic log (DEBUG builds only).
    public init(
        runtime: CMUXMobileRuntime,
        reachability: any ReachabilityProviding,
        notificationCoordinator: MobileNotificationCoordinator,
        displaySettings: MobileDisplaySettings,
        onboardingStore: MobileOnboardingStore,
        tailscaleStatusMonitor: any TailscaleStatusObserving,
        diagnosticLog: DiagnosticLog? = nil
    ) {
        self.runtime = runtime
        self.reachability = reachability
        self.notificationCoordinator = notificationCoordinator
        self.displaySettings = displaySettings
        self.onboardingStore = onboardingStore
        self.tailscaleStatusMonitor = tailscaleStatusMonitor
        self.pairedMacStore = Self.openPairedMacStore()
        self.draftStore = InMemoryTerminalDraftStore()
        #if DEBUG
        self.diagnosticLog = diagnosticLog
        #endif
    }
    #else
    /// Creates the root scene (non-iOS: no notifications).
    public init(runtime: CMUXMobileRuntime, reachability: any ReachabilityProviding) {
        self.runtime = runtime
        self.reachability = reachability
        self.tailscaleStatusMonitor = nil
        self.pairedMacStore = Self.openPairedMacStore()
        self.draftStore = InMemoryTerminalDraftStore()
        #if DEBUG
        self.diagnosticLog = nil
        #endif
    }
    #endif

    private static func openPairedMacStore() -> (any MobilePairedMacStoring)? {
        do {
            return try MobilePairedMacStore()
        } catch {
            mobileRootSceneLog.error(
                "failed to open paired mac store: \(String(describing: error), privacy: .public)"
            )
            return nil
        }
    }

    public var body: some View {
        content
            .tailscaleStatusMonitor(tailscaleStatusMonitor)
            #if os(iOS)
            .environment(notificationCoordinator)
            .environment(displaySettings)
            #endif
    }

    @ViewBuilder
    private var content: some View {
        #if os(iOS)
        #if DEBUG
        if UITestConfig.workspaceListLayoutPreviewEnabled {
            WorkspaceListLayoutPreviewView()
        } else if let recoveryStress = MobileRecoveryStressConfiguration.parse(arguments: ProcessInfo.processInfo.arguments) {
            MobileRecoveryStressView(configuration: recoveryStress)
        } else if ProcessInfo.processInfo.environment["CMUX_ZOOM_STRESS"] == "1" {
            MobileZoomStressView()
        } else if ProcessInfo.processInfo.environment["CMUX_BOTTOM_SCROLL_STRESS"] == "1" {
            MobileBottomScrollStressView()
        } else {
            CMUXMobileAppView(store: makeStore(), onboardingStore: onboardingStore)
        }
        #else
        CMUXMobileAppView(store: makeStore(), onboardingStore: onboardingStore)
        #endif
        #else
        CMUXMobileAppView(store: makeStore())
        #endif
    }

    @MainActor
    private func makeStore() -> CMUXMobileShellStore {
        #if DEBUG
        return CMUXMobileShellStore(
            runtime: runtime,
            isSignedIn: true,
            pairedMacStore: pairedMacStore,
            identityProvider: MobileLocalIdentity(),
            reachability: reachability,
            forgottenMacStore: UserDefaultsPairedMacForgottenStore(),
            diagnosticLog: diagnosticLog,
            draftStore: draftStore
        )
        #else
        return CMUXMobileShellStore(
            runtime: runtime,
            isSignedIn: true,
            pairedMacStore: pairedMacStore,
            identityProvider: MobileLocalIdentity(),
            reachability: reachability,
            forgottenMacStore: UserDefaultsPairedMacForgottenStore(),
            draftStore: draftStore
        )
        #endif
    }
}
