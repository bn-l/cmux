import CMUXMobileCore
import CmuxMobilePairedMac
import CmuxMobileTransport
import SwiftUI
import UIKit
import cmuxFeature

@main
struct cmuxApp: App {
    @UIApplicationDelegateAdaptor(CmuxAppDelegate.self) private var appDelegate

    /// The composition root: built once, injected down.
    @MainActor
    private static let root: AppCompositionRoot = {
        // `debugLoopback` (127.0.0.1) is the Mac itself in the simulator
        // (simulator end-to-end tests) and the UI-test mock host. Release
        // device builds keep only Tailscale.
        #if targetEnvironment(simulator) || DEBUG
        let supportedKinds: [CmxAttachTransportKind] = [.debugLoopback, .tailscale]
        #else
        let supportedKinds: [CmxAttachTransportKind] = [.tailscale]
        #endif
        let networkFactory = CmxNetworkByteTransportFactory(supportedKinds: supportedKinds)
        let registrations = supportedKinds.map { kind in
            CmxRouteTransportFactoryRegistration(kind: kind, factory: networkFactory)
        }
        let transportFactory: CmxRouteTransportFactory
        do {
            transportFactory = try CmxRouteTransportFactory(registrations)
        } catch {
            preconditionFailure("Invalid mobile transport registrations: \(error)")
        }

        let runtime = CMUXMobileRuntime(
            transportFactory: transportFactory,
            pairingCredentials: MobilePairingCredentialStore(
                directory: MobilePairingCredentialStore.defaultDirectory,
                deviceName: UIDevice.current.name
            )
        )
        return AppCompositionRoot(runtime: runtime, reachability: ReachabilityService())
    }()

    init() {
        Self.root.notificationCoordinator.configure(delegate: appDelegate)
        appDelegate.notificationCoordinator = Self.root.notificationCoordinator
    }

    var body: some Scene {
        WindowGroup {
            rootScene
        }
    }

    @ViewBuilder
    private var rootScene: some View {
        #if DEBUG
        CMUXMobileRootScene(
            runtime: Self.root.runtime,
            reachability: Self.root.reachability,
            notificationCoordinator: Self.root.notificationCoordinator,
            displaySettings: Self.root.displaySettings,
            onboardingStore: Self.root.onboardingStore,
            tailscaleStatusMonitor: Self.root.tailscaleStatusMonitor,
            diagnosticLog: Self.root.diagnosticLog
        )
        #else
        CMUXMobileRootScene(
            runtime: Self.root.runtime,
            reachability: Self.root.reachability,
            notificationCoordinator: Self.root.notificationCoordinator,
            displaySettings: Self.root.displaySettings,
            onboardingStore: Self.root.onboardingStore,
            tailscaleStatusMonitor: Self.root.tailscaleStatusMonitor
        )
        #endif
    }
}
