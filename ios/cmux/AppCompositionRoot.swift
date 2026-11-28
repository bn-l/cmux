import CMUXMobileCore
import CmuxMobilePairedMac
import CmuxMobileShell
import CmuxMobileShellModel
import CmuxMobileSupport
import CmuxMobileTransport
import Foundation
import SwiftUI
import cmuxFeature

#if DEBUG
import CmuxMobileDiagnostics
#endif

/// Holds the graph the `cmuxApp` builds once at launch: the mobile runtime
/// (transport, pairing credentials), the process-wide reachability monitor,
/// the shared notification coordinator, and the mobile display settings.
/// Everything below the app shell receives these by injection instead of
/// reaching for a singleton. Nothing here talks to a server.
@MainActor
final class AppCompositionRoot {
    let runtime: CMUXMobileRuntime
    let reachability: any ReachabilityProviding
    let notificationCoordinator: MobileNotificationCoordinator
    let displaySettings: MobileDisplaySettings
    /// First-run onboarding "seen" flag, persisted to `UserDefaults.standard`.
    /// Built with `forceSeen` set when a UI-test mock harness or a dogfood
    /// auto-pair attach URL is active, so neither path is wedged behind the
    /// one-time onboarding screen.
    let onboardingStore: MobileOnboardingStore
    /// The process-wide tailnet detector behind the shell UI's read-only
    /// observing port, injected down so pairing and disconnected surfaces can
    /// explain a Tailscale-off phone.
    let tailscaleStatusMonitor: TailscaleStatusMonitorAdapter

    #if DEBUG
    /// The structured diagnostic log, built once here and injected into the
    /// shell store. DEBUG-only. Its export header is stamped with the same
    /// build identity as the string debug log.
    let diagnosticLog: DiagnosticLog
    #endif

    init(runtime: CMUXMobileRuntime, reachability: any ReachabilityProviding) {
        #if DEBUG
        // Arm the durable debug log at launch: `.shared` is lazy, and without
        // this a run that never logs would create no file or crash capture.
        MobileDebugLog.shared.append("app launch · composition root initialized")
        #endif

        #if DEBUG
        if UITestConfig.resetPairingEnabled {
            Self.forgetAllPairingsForUITests()
        }
        #endif

        self.runtime = runtime
        self.reachability = reachability
        self.notificationCoordinator = MobileNotificationCoordinator()
        self.displaySettings = MobileDisplaySettings()
        // Skip the one-time onboarding when a UI-test mock harness
        // (`CMUX_UITEST_MOCK_DATA`/XCUITest) or an auto-pair attach URL is
        // active: those launches expect to land on add-device or a live
        // workspace, not behind a manual tap-through. `forceSeen` never writes
        // the real install's persisted flag.
        let bypassOnboarding = UITestConfig.mockDataEnabled
            || UITestConfig.dogfoodAttachURL != nil
            || UITestConfig.attachURL != nil
        self.onboardingStore = MobileOnboardingStore(
            defaults: .standard,
            forceSeen: bypassOnboarding
        )
        self.tailscaleStatusMonitor = TailscaleStatusMonitorAdapter(monitor: TailscaleStatusMonitor())
        #if DEBUG
        self.diagnosticLog = DiagnosticLog(buildStamp: MobileDebugLog.buildStamp)
        #endif
    }

    #if DEBUG
    /// Deletes the paired-Mac store, the pairing credentials and the
    /// paired-before hint, before any of them is opened, so the app starts as a
    /// phone that has never paired.
    private static func forgetAllPairingsForUITests() {
        var urls = [MobilePairingCredentialStore.defaultDirectory]
        if let database = try? MobilePairedMacStore.defaultDatabaseURL() {
            urls += ["", "-wal", "-shm"].map { URL(fileURLWithPath: database.path + $0) }
        }
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                NSLog("cmux.uitest could not remove %@: %@", url.path, String(describing: error))
            }
        }
        UserDefaults.standard.removeObject(forKey: CMUXMobileShellStore.hasKnownPairedMacDefaultsKey)
        NSLog("cmux.uitest pairing state reset")
    }
    #endif
}
