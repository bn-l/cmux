import CMUXMobileCore
import CmuxMobileShellModel
import Foundation
import Testing
@testable import CmuxMobileShell

@MainActor
@Suite struct MobileShellWorkspaceCapabilityTests {
    /// A paired connection reaches the whole Mac, so the Mac's capabilities
    /// alone decide which workspace actions the phone offers.
    @Test func workspaceMutationCapabilitiesFollowTheMacsVersion() async throws {
        let oldMac = try await connectedStore(capabilities: [
            "events.v1",
            "terminal.render_grid.v1",
            "terminal.replay.v1",
            "workspace.actions.v1",
        ])
        #expect(oldMac.store.supportsWorkspaceActions)
        #expect(!oldMac.store.supportsWorkspaceReadStateActions && !oldMac.store.supportsWorkspaceCloseActions)
        #expect(!oldMac.store.supportsWorkspaceMoveActions && !oldMac.store.supportsWorkspaceGroupActions)
        #expect(!oldMac.store.supportsWorkspaceCreateInGroup)

        let currentMac = try await connectedStore(capabilities: [
            "events.v1",
            "terminal.render_grid.v1",
            "terminal.replay.v1",
            "workspace.actions.v1",
            "workspace.read_state.v1",
            "workspace.close.v1",
            "workspace.move.v1",
            "workspace.group_actions.v1",
            "workspace.create_in_group.v1",
        ])
        #expect(currentMac.store.supportsWorkspaceReadStateActions && currentMac.store.supportsWorkspaceCloseActions)
        #expect(currentMac.store.supportsWorkspaceMoveActions && currentMac.store.supportsWorkspaceGroupActions)
        #expect(currentMac.store.supportsWorkspaceCreateInGroup)
        #expect(currentMac.store.activeTicket?.macDeviceID == TestPairedMac.shared.macDeviceID)
    }

    /// Route bundles scoped to one workspace, or past their expiry, must not
    /// mutate the Mac's workspace layout. Pairing never produces them today;
    /// the rule stays fail-closed if anything does.
    @Test func macScopedMutationsNeedAWholeMacUnexpiredBundle() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let policy = MobileShellWorkspaceMutationTicketPolicy(now: now)
        let route = try CmxAttachRoute(id: "tailscale", kind: .tailscale, endpoint: .hostPort(host: "100.64.0.5", port: 58_465))
        func bundle(workspaceID: String = "", expiresAt: Date? = nil) throws -> CmxAttachTicket {
            try CmxAttachTicket(workspaceID: workspaceID, terminalID: nil, macDeviceID: "mac", macDisplayName: nil, routes: [route], expiresAt: expiresAt)
        }

        #expect(policy.allowsMacScopedWorkspaceMutations(try bundle()))
        #expect(policy.allowsMacScopedWorkspaceMutations(try bundle(expiresAt: now.addingTimeInterval(1))))
        #expect(!policy.allowsMacScopedWorkspaceMutations(try bundle(workspaceID: "live-workspace")))
        #expect(!policy.allowsMacScopedWorkspaceMutations(try bundle(expiresAt: now)))
        #expect(!policy.allowsMacScopedWorkspaceMutations(nil))
    }

    private func connectedStore(
        capabilities: [String]
    ) async throws -> (store: MobileShellComposite, router: LivenessHostRouter, clock: TestClock) {
        let clock = TestClock()
        let router = LivenessHostRouter()
        let box = TransportBox()
        await router.setCapabilities(capabilities)
        let runtime = LivenessTestRuntime(
            transportFactory: LivenessTransportFactory(router: router, box: box),
            now: { clock.now }
        )
        let store = MobileShellComposite.preview(runtime: runtime)
        store.signIn()
        let connected = await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
        #expect(connected, "scripted connect must succeed")
        let resolved = try await pollUntil { await router.count(of: "mobile.host.status") >= 1 }
        #expect(resolved, "scripted connect must resolve host capabilities")
        return (store, router, clock)
    }
}
