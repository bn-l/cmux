import CMUXMobileCore
import CmuxMobilePairedMac
import CmuxMobileRPC
@testable import CmuxMobileShell
@testable import CmuxMobileShellUI
import CmuxMobileShellModel
import CmuxMobileTransport
import CmuxMobileWorkspace
import Foundation
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import cmuxFeature

// Every scripted Mac below answers the device handshake through
// `TestHandshakeResponder` and refuses any other request until a connection
// has authenticated, like the real Mac. Pairing goes through the Mac's
// one-time code (`TestPairedMac.offerURL` or `connectManualHost(pairingCode:)`).

/// Test collector that mounts a surface's ``CMUXMobileShellStore`` output stream
/// and accumulates each chunk's UTF-8 text, mirroring what a mounted
/// `GhosttySurfaceView` would feed into libghostty.
@MainActor
final class TerminalOutputCollector {
    private(set) var lines: [String] = []
    private var task: Task<Void, Never>?

    /// Begin consuming the surface's output stream into ``lines``.
    func mount(store: CMUXMobileShellStore, surfaceID: String) {
        task = Task { @MainActor [weak self] in
            for await chunk in store.terminalOutputStream(surfaceID: surfaceID) {
                guard let self else { break }
                self.lines.append(String(data: chunk.data, encoding: .utf8) ?? "")
                store.terminalOutputDidProcess(
                    surfaceID: surfaceID,
                    streamToken: chunk.streamToken
                )
            }
        }
    }

    /// Stop consuming the stream, unregistering the surface from the store.
    func unmount() {
        task?.cancel()
        task = nil
    }
}

/// What the phone says when a new Mac's address is not a Tailscale address.
private let tailscaleHostRequiredMessage = "Enter the Mac's Tailscale address (100.x.y.z). The Mac only accepts phones over Tailscale."

@Test func mobileRuntimeDefaultsToThirtySecondRPCTimeout() throws {
    let runtime = CMUXMobileRuntime(
        transportFactory: try CmxRouteTransportFactory([
            CmxRouteTransportFactoryRegistration(
                kind: .debugLoopback,
                factory: ScriptedTransportFactory(responses: ScriptedTransportResponses([]))
            ),
        ]),
        pairingCredentials: TestPairingCredentials()
    )

    #expect(runtime.rpcRequestTimeoutNanoseconds == 30 * 1_000_000_000)
    #expect(runtime.pairingRequestTimeoutNanoseconds == 8 * 1_000_000_000)
    #expect(runtime.supportedRouteKinds == [.debugLoopback])
}

@MainActor
@Test func activeMacReconnectRouteSkipsUnsupportedLoopbackRoute() throws {
    let loopback = try hostPortRoute(kind: .debugLoopback, host: "127.0.0.1", port: CmxMobileDefaults.defaultHostPort)
    let tailscale = try hostPortRoute(kind: .tailscale, host: "100.71.210.41", port: CmxMobileDefaults.defaultHostPort)

    let route = CMUXMobileShellStore.firstReconnectHostPortRoute(
        [loopback, tailscale],
        supportedKinds: [.tailscale]
    )

    #expect(route?.0 == "100.71.210.41")
    #expect(route?.1 == CmxMobileDefaults.defaultHostPort)
}

@MainActor
@Test func macConnectionStatusMarksUnavailableWhenEventStreamCloses() async throws {
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(
            workspaceID: "live-workspace",
            title: "Live Workspace",
            terminalID: "live-terminal"
        ),
        try rpcHostStatusFrame(renderGrid: true),
        try rpcResultFrame(result: ["stream_id": "events"]),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses),
        supportsServerPushEvents: true
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: CmxMobileDefaults.defaultHostPort))

    for _ in 0..<200 {
        if store.macConnectionStatus == .unavailable {
            break
        }
        try await Task.sleep(nanoseconds: 1_000_000)
    }

    let requests = try await responses.sentRequests()
    #expect(requests.contains { $0.method == "mobile.events.subscribe" })
    #expect(store.connectionState == .connected)
    #expect(store.macConnectionStatus == .unavailable)
    #expect(store.connectionRecoveryFailed)
}

@MainActor
@Test func connectPreviewHostIgnoresPairingURLsForTrackedAsyncPath() async {
    let store = CMUXMobileShellStore.preview()

    store.signIn()
    store.pairingCode = "cmux-benp://pair?v=1&payload=invalid"
    store.connectPreviewHost()
    await Task.yield()

    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    #expect(store.connectionError == nil)
}

@MainActor
@Test func wrappedPairingURLWhitespaceIsAccepted() async throws {
    let url = TestPairedMac.shared.offerURL(port: 56577)
    let wrappedURL = String(url.prefix(72)) + "\n  " + String(url.dropFirst(72))
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(
            workspaceID: "live-workspace",
            title: "Live Workspace",
            terminalID: "live-terminal"
        ),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(wrappedURL)

    #expect(store.phase == .workspaces)
    #expect(store.connectionError == nil)
    // An offer names no Mac; its host stands in until the Mac reports a name.
    #expect(store.connectedHostName == "127.0.0.1")
    #expect(store.activeRoute?.kind == .debugLoopback)
    #expect(store.activeTicket?.macDeviceID == TestPairedMac.shared.macDeviceID)
    #expect(store.selectedWorkspace?.id.rawValue == "live-workspace")
}

@MainActor
@Test func supersededPairingURLReportsSupersededWithoutClearingNewerConnection() async throws {
    let firstMac = TestPairedMac.shared
    let secondMac = TestPairedMac.anotherMac()
    let router = SupersededPairingRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(
            router: router,
            macsByPort: [56577: firstMac, 56578: secondMac]
        )
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)
    let firstURL = firstMac.offerURL(port: 56577)
    let secondURL = secondMac.offerURL(port: 56578)

    store.signIn()
    let firstTask = Task { @MainActor in
        await store.connectPairingURLResult(firstURL)
    }
    await router.waitForFirstWorkspaceListRequest()

    let secondResult = await store.connectPairingURLResult(secondURL)
    await router.releaseFirstWorkspaceListResponse()
    let firstResult = await firstTask.value

    #expect(secondResult == .connected)
    #expect(firstResult == .superseded)
    #expect(store.connectionState == .connected)
    #expect(store.activeRoute?.endpoint == .hostPort(host: "127.0.0.1", port: 56578))
    #expect(store.selectedWorkspace?.id.rawValue == "second-workspace")
    #expect(store.activeTicket?.macDeviceID == secondMac.macDeviceID)
}

@MainActor
@Test func pairingURLWithoutPathStillConnects() async throws {
    let route = try CmxAttachRoute(
        id: "tailscale",
        kind: .tailscale,
        endpoint: .hostPort(host: "100.71.210.41", port: 15432)
    )
    let rawURL = TestPairedMac.shared.offerURL(host: "100.71.210.41", port: 15432)
    let url = try #require(URL(string: rawURL))
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(workspaceID: "live-workspace", title: "Live Workspace"),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    #expect(url.host == "pair")
    #expect(url.path.isEmpty)

    store.signIn()
    await store.connectPairingURL(rawURL)

    #expect(store.phase == .workspaces)
    #expect(store.connectionError == nil)
    // The paired Mac's route bundle: keyed by its host key fingerprint, named
    // by the offer's host, and naming no workspace.
    let expectedTicket = try CmxAttachTicket(
        workspaceID: "",
        terminalID: nil,
        macDeviceID: TestPairedMac.shared.macDeviceID,
        macDisplayName: "100.71.210.41",
        routes: [route]
    )
    #expect(store.activeTicket == expectedTicket)
    #expect(store.activeRoute == route)
}

@MainActor
@Test func remoteWorkspaceListAcceptsMacSnakeCasePayload() async throws {
    let responses = ScriptedTransportResponses([
        try rpcResultFrame(
            result: [
                "workspaces": [
                    [
                        "id": "live-workspace",
                        "title": "Live Workspace",
                        "current_directory": "/Users/test/project",
                        "is_selected": true,
                        "terminals": [],
                    ],
                ],
            ]
        ),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))

    #expect(store.phase == .workspaces)
    #expect(store.connectionError == nil)
    #expect(store.connectedHostName == "127.0.0.1")
    #expect(store.selectedWorkspace?.id.rawValue == "live-workspace")
    #expect(store.selectedWorkspace?.name == "Live Workspace")
    #expect(store.selectedTerminalID == nil)
}

@MainActor
@Test func manualHostPairingRefusesTailscaleMagicDNSHostWithoutDialing() async throws {
    // A new Mac is only ever dialled at a numeric Tailscale address (the same
    // rule as a scanned code): a MagicDNS name is refused before any
    // connection, even with a valid code.
    let dials = TransportDialRecorder()
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: RecordingNeverConnectTransportFactory(dials: dials)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "Work Mac",
        host: "work-mac.tailnet.ts.net",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    #expect(store.activeTicket == nil)
    #expect(store.activeRoute == nil)
    #expect(store.connectionError == tailscaleHostRequiredMessage)
    #expect(dials.count == 0)
}

@MainActor
@Test func manualHostPairingRejectsPrivateLANIPWithoutDialing() async throws {
    // Only Tailscale addresses may be paired: a private-LAN host (padded with
    // whitespace) fails before anything, even the one-time code, leaves the
    // device.
    let responses = ScriptedTransportResponses([])
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "Studio LAN",
        host: " 192.168.1.77 ",
        port: 15432,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    #expect(store.activeTicket == nil)
    #expect(store.activeRoute == nil)
    #expect(store.connectionError == tailscaleHostRequiredMessage)
    #expect(try await responses.sentRequests().isEmpty)
}

@MainActor
@Test func manualHostPairingRejectsLocalDNSNameWithoutDialing() async throws {
    // `.local`/Bonjour hosts are outside Tailscale: refused before anything,
    // even the one-time code, leaves the device.
    let responses = ScriptedTransportResponses([])
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "",
        host: "devbox.local",
        port: 61234,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    #expect(store.activeTicket == nil)
    #expect(store.activeRoute == nil)
    #expect(store.connectionError == tailscaleHostRequiredMessage)
    #expect(try await responses.sentRequests().isEmpty)
}

@MainActor
@Test func manualHostPairingTimesOutWrongHostWithoutStayingConnected() async throws {
    let route = try CmxAttachRoute(
        id: "tailscale",
        kind: .tailscale,
        endpoint: .hostPort(host: "100.71.210.41", port: CmxMobileDefaults.defaultHostPort)
    )
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: HangingTransportFactory(),
        pairingRequestTimeoutNanoseconds: 1_000_000
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "Slow Mac",
        host: "100.71.210.41",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(route.kind == .tailscale)
    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    // A claim that gets no answer from a Tailscale host points the user at
    // the real cause (Mac asleep / off Tailscale) and carries an actionable
    // guidance line.
    #expect(store.connectionError == "No response from 100.71.210.41:58465. Your Mac may be asleep or off Tailscale. Make sure it's awake and on the same Tailscale network.")
    #expect(store.connectionErrorGuidance != nil)
}

@MainActor
@Test func manualHostPairingWhileOfflineFailsFastWithGuidanceAndNoDial() async throws {
    // Reachability preflight: a phone with no network path must fail the pair
    // immediately with the offline category and never dial a transport, instead
    // of letting the connect sit in NWConnection's `.waiting` state and stack
    // the per-route timeouts into the opaque ~60s wait the reporter saw.
    let dials = TransportDialRecorder()
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: RecordingNeverConnectTransportFactory(dials: dials)
    )
    let store = CMUXMobileShellStore(
        runtime: runtime,
        reachability: OfflineReachability()
    )

    store.signIn()
    await store.connectManualHost(
        name: "Work Mac",
        host: "100.71.210.41",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    // Non-empty, offline-specific headline: the spinner can no longer revert
    // silently, and the message names the real problem (the phone is offline).
    #expect(store.connectionError == "This device looks offline. Connect to Wi-Fi or cellular, then try again.")
    // The offline headline carries the actionable guidance inline (connect to
    // Wi-Fi or cellular), so no separate guidance line is shown for it.
    #expect(store.connectionErrorGuidance == nil)
    // The preflight short-circuited before any transport was created.
    #expect(dials.count == 0)
}

@MainActor
@Test func qrPairingWhileOfflineFailsFastWithoutDial() async throws {
    let dials = TransportDialRecorder()
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: RecordingNeverConnectTransportFactory(dials: dials)
    )
    let store = CMUXMobileShellStore(
        runtime: runtime,
        reachability: OfflineReachability()
    )

    store.signIn()
    let result = await store.connectPairingURLResult(
        TestPairedMac.shared.offerURL(host: "100.71.210.41", port: CmxMobileDefaults.defaultHostPort)
    )

    #expect(result == .failed)
    #expect(store.connectionState == .disconnected)
    #expect(store.connectionError == "This device looks offline. Connect to Wi-Fi or cellular, then try again.")
    #expect(store.connectionErrorGuidance == nil)
    #expect(dials.count == 0)
}

@MainActor
@Test func cancelManualHostPairingDoesNotApplyDelayedPairing() async throws {
    let router = DelayedPairingClaimRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    let connectTask = Task { @MainActor in
        await store.connectManualHost(
            name: "Slow Mac",
            host: "127.0.0.1",
            port: CmxMobileDefaults.defaultHostPort,
            pairingCode: TestPairedMac.shared.pairingCode
        )
    }

    await router.waitForPairingClaim()
    store.cancelPairing()
    await router.releasePairingClaim()
    await connectTask.value

    let requests = await router.sentRequests()
    #expect(requests.map(\.method) == ["mobile.pair.claim"])
    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    #expect(store.connectionError == nil)
    #expect(store.activeTicket == nil)
    #expect(store.activeRoute == nil)
}

@MainActor
@Test func manualHostPairingUsesLoopbackRouteForLocalhost() async throws {
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(workspaceID: "local-workspace", title: "Local Workspace"),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "",
        host: "127.0.0.1",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    let route = try #require(store.activeRoute)
    #expect(store.phase == .workspaces)
    #expect(store.connectedHostName == "127.0.0.1")
    #expect(route.kind == .debugLoopback)
    if case let .hostPort(host, port) = route.endpoint {
        #expect(host == "127.0.0.1")
        #expect(port == CmxMobileDefaults.defaultHostPort)
    } else {
        Issue.record("manual loopback route should use host/port")
    }
}

@MainActor
@Test func manualHostPairingToLoopbackStillDialsWhileOffline() async throws {
    // Loopback needs no external network path (simulator/dev pairing to
    // 127.0.0.1), so the offline reachability preflight must not block it.
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(workspaceID: "local-workspace", title: "Local Workspace"),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore(
        runtime: runtime,
        reachability: OfflineReachability()
    )

    store.signIn()
    await store.connectManualHost(
        name: "",
        host: "127.0.0.1",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(store.phase == .workspaces)
    #expect(store.connectionState == .connected)
    #expect(store.connectionError == nil)
    #expect(store.activeRoute?.kind == .debugLoopback)
}

@MainActor
@Test func pairingURLWithPublicHostIsRejectedBeforeDialing() async throws {
    // A scanned code may only point at a Tailscale address (or the simulator's
    // loopback): an offer for a public address fails to decode, so nothing is
    // sent to that host.
    let responses = ScriptedTransportResponses([])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(
        TestPairedMac.shared.offerURL(host: "203.0.113.9", port: CmxMobileDefaults.defaultHostPort)
    )

    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    #expect(store.activeTicket == nil)
    #expect(store.activeRoute == nil)
    #expect(store.connectionError == MobilePairingFailureCategory.invalidCode.message)
    #expect(try await responses.sentRequests().isEmpty)
}

@MainActor
@Test func unsupportedPairingRouteClearsPreviousRemoteClient() async throws {
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(
            workspaceID: "live-workspace",
            title: "Live Workspace",
            terminalID: "live-terminal"
        ),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: CmxMobileDefaults.defaultHostPort))
    #expect(store.phase == .workspaces)

    // A Tailscale offer on a build that can only dial loopback.
    await store.connectPairingURL(
        TestPairedMac.shared.offerURL(host: "100.71.210.41", port: CmxMobileDefaults.defaultHostPort)
    )

    #expect(store.connectionState == .disconnected)
    #expect(store.connectionError == "This pairing code is not supported.")

    store.terminalInputText = "echo should-not-hit-old-host"
    await store.submitTerminalInput()

    let requests = try await responses.sentRequests()
    #expect(requests.contains { $0.method == "workspace.list" })
    #expect(!requests.contains { $0.method == "terminal.input" })
}

@MainActor
@Test func storedMacReconnectFallsBackToNextRouteWhenPreferredRouteFails() async throws {
    // Arrange: a paired Mac remembered with two Tailscale routes, the
    // preferred of which is down. Its credential is already on the phone.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pairedMacStore = try MobilePairedMacStore(databaseURL: directory.appendingPathComponent("paired-macs.sqlite3"))
    let workspaceID = UUID().uuidString
    let preferredRoute = try CmxAttachRoute(
        id: "preferred",
        kind: .tailscale,
        endpoint: .hostPort(host: "100.71.210.41", port: CmxMobileDefaults.defaultHostPort),
        priority: 10
    )
    let fallbackRoute = try CmxAttachRoute(
        id: "fallback",
        kind: .tailscale,
        endpoint: .hostPort(host: "100.101.5.6", port: CmxMobileDefaults.defaultHostPort),
        priority: 20
    )
    try await pairedMacStore.upsert(
        macDeviceID: TestPairedMac.shared.macDeviceID,
        displayName: "Test Mac",
        routes: [fallbackRoute, preferredRoute],
        markActive: true,
        stackUserID: MobileLocalIdentity.userID
    )
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(workspaceID: workspaceID, title: "Fallback Workspace"),
    ])
    let attempts = RouteAttemptRecorder()
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: FailingRouteTransportFactory(
            failingHosts: ["100.71.210.41"],
            responses: responses,
            attempts: attempts
        ),
        pairingCredentials: TestPairingCredentials(pairedWithEveryMac: true)
    )
    let store = CMUXMobileShellStore(
        runtime: runtime,
        isSignedIn: true,
        workspaces: PreviewMobileHost.workspaces,
        pairedMacStore: pairedMacStore,
        identityProvider: MobileLocalIdentity(),
        pairingHintDefaults: try #require(UserDefaults(suiteName: "cmux-feature-\(UUID().uuidString)"))
    )

    // Act
    let reconnected = await store.reconnectActiveMacIfAvailable(stackUserID: MobileLocalIdentity.userID)

    // Assert: one dial per route (a paired Mac needs no ticket round trip).
    #expect(reconnected)
    #expect(await attempts.hosts() == ["100.71.210.41", "100.101.5.6"])
    #expect(store.connectionState == .connected)
    #expect(store.activeRoute?.endpoint == fallbackRoute.endpoint)
    #expect(store.activeTicket?.macDeviceID == TestPairedMac.shared.macDeviceID)
    #expect(store.selectedWorkspace?.id.rawValue == workspaceID)
}

@MainActor
@Test func failedPairingDoesNotPersistActivePairedMac() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pairedMacStore = try MobilePairedMacStore(databaseURL: directory.appendingPathComponent("paired-macs.sqlite3"))
    let credentials = TestPairingCredentials(pairedWithEveryMac: false)
    let responses = ScriptedTransportResponses([])
    let attempts = RouteAttemptRecorder()
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: FailingRouteTransportFactory(
            failingHosts: ["100.71.210.41"],
            responses: responses,
            attempts: attempts
        ),
        pairingCredentials: credentials
    )
    let store = CMUXMobileShellStore(
        runtime: runtime,
        workspaces: PreviewMobileHost.workspaces,
        pairedMacStore: pairedMacStore
    )

    store.signIn()
    await store.connectPairingURL(
        TestPairedMac.shared.offerURL(host: "100.71.210.41", port: CmxMobileDefaults.defaultHostPort)
    )

    #expect(store.connectionState == .disconnected)
    #expect(try await pairedMacStore.activeMac() == nil)
    #expect(try await pairedMacStore.loadAll().isEmpty)
    #expect(await credentials.savedClaims().isEmpty)
}

@MainActor
@Test func qrPairingAdoptsHostReportedNameButKeepsHostKeyIdentity() async throws {
    // The Mac's `mobile.host.status` report names it, but the Mac's id on the
    // phone is the fingerprint of the key it proved: a reported
    // `mac_device_id` must not replace it.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pairedMacStore = try MobilePairedMacStore(databaseURL: directory.appendingPathComponent("paired-macs.sqlite3"))
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(workspaceID: "qr-workspace", title: "QR Workspace"),
        try rpcHostStatusFrame(
            renderGrid: true,
            macDeviceID: "status-reported-mac",
            macDisplayName: "Status Mac"
        ),
        try rpcResultFrame(result: ["stream_id": "events"]),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: ScriptedTransportFactory(responses: responses),
        supportsServerPushEvents: true
    )
    let store = CMUXMobileShellStore(
        runtime: runtime,
        workspaces: PreviewMobileHost.workspaces,
        pairedMacStore: pairedMacStore
    )

    store.signIn()
    await store.connectPairingURL(
        TestPairedMac.shared.offerURL(host: "100.71.210.41", port: CmxMobileDefaults.defaultHostPort)
    )

    #expect(store.connectionState == .connected)
    // The status read runs on the event-listener task and the name lands in
    // the store on the serialized write chain, so poll for the LAST durable
    // write (the persisted display name).
    for _ in 0..<400 {
        if store.connectedHostName == "Status Mac",
           let saved = try? await pairedMacStore.activeMac(),
           saved.displayName == "Status Mac" { break }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(store.connectedHostName == "Status Mac")
    #expect(store.activeTicket?.macDeviceID == TestPairedMac.shared.macDeviceID)
    let savedMac = try #require(try await pairedMacStore.activeMac())
    #expect(savedMac.macDeviceID == TestPairedMac.shared.macDeviceID)
    #expect(savedMac.displayName == "Status Mac")
    #expect(try await pairedMacStore.loadAll().map(\.macDeviceID) == [TestPairedMac.shared.macDeviceID])
    #expect(savedMac.routes.contains { $0.hostPort?.host == "100.71.210.41" })
    #expect(store.hasKnownPairedMac)
}

@MainActor
@Test func qrPairingPersistsPairedMacWithoutServerPushEvents() async throws {
    // Persisting the paired Mac must not depend on the push-event listener:
    // on a runtime without server-push events that listener never starts,
    // and the Mac must still be stored for reconnect-on-launch and the host
    // switcher.
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pairedMacStore = try MobilePairedMacStore(databaseURL: directory.appendingPathComponent("paired-macs.sqlite3"))
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(workspaceID: "qr-workspace", title: "QR Workspace"),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: ScriptedTransportFactory(responses: responses),
        supportsServerPushEvents: false
    )
    let store = CMUXMobileShellStore(
        runtime: runtime,
        workspaces: PreviewMobileHost.workspaces,
        pairedMacStore: pairedMacStore
    )

    store.signIn()
    await store.connectPairingURL(
        TestPairedMac.shared.offerURL(host: "100.71.210.41", port: CmxMobileDefaults.defaultHostPort)
    )

    #expect(store.connectionState == .connected)
    // The write runs on the serialized paired-Mac chain; poll briefly for it.
    for _ in 0..<400 {
        if (try? await pairedMacStore.activeMac()) != nil, store.hasKnownPairedMac { break }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    #expect(store.activeTicket?.macDeviceID == TestPairedMac.shared.macDeviceID)
    #expect(store.connectedHostName == "100.71.210.41")
    let savedMac = try #require(try await pairedMacStore.activeMac())
    #expect(savedMac.macDeviceID == TestPairedMac.shared.macDeviceID)
    #expect(savedMac.displayName == "100.71.210.41")
    #expect(savedMac.routes.contains { $0.hostPort?.host == "100.71.210.41" })
    #expect(store.hasKnownPairedMac)
}

@MainActor
@Test func pairingURLWithArbitraryHostNameIsRejectedBeforeDialing() async throws {
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(workspaceID: UUID().uuidString, title: "Untrusted Workspace"),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(
        TestPairedMac.shared.offerURL(host: "attacker.example", port: CmxMobileDefaults.defaultHostPort)
    )

    let requests = try await responses.sentRequests()
    #expect(requests.isEmpty)
    #expect(store.connectionState == .disconnected)
    #expect(store.connectionError == MobilePairingFailureCategory.invalidCode.message)
}

@MainActor
@Test func manualHostPairingUsesNetworkRouteForTailscaleIP() async throws {
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(workspaceID: "tailscale-ip-workspace", title: "Tailscale IP Workspace"),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "Work Mac",
        host: "100.71.210.41",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    let route = try #require(store.activeRoute)
    #expect(store.phase == .workspaces)
    #expect(store.connectionState == .connected)
    #expect(store.connectionError == nil)
    #expect(store.connectedHostName == "Work Mac")
    #expect(store.activeTicket?.macDeviceID == TestPairedMac.shared.macDeviceID)
    #expect(route.kind == .tailscale)
    if case let .hostPort(host, port) = route.endpoint {
        #expect(host == "100.71.210.41")
        #expect(port == CmxMobileDefaults.defaultHostPort)
    } else {
        Issue.record("manual Tailscale IP route should use host/port")
    }
    // The code travels only in the claim; the connection after it proves the
    // pairing before it asks for anything.
    let requests = try await responses.sentRequests()
    #expect(requests.map(\.method) == ["mobile.pair.claim", "mobile.auth.hello", "mobile.auth.prove", "workspace.list"])
    #expect(requests.first?.pairingCode == TestPairedMac.shared.pairingCode)
    #expect(requests.dropFirst().allSatisfy { $0.pairingCode == nil })
}

@MainActor
@Test func manualHostPairingRejectsDefaultPortLANHostWithoutDialing() async throws {
    // Same Tailscale-only contract as the explicit-port LAN test, on the
    // default host port.
    let responses = ScriptedTransportResponses([])
    let runtime = try testRuntime(
        supportedRouteKinds: [.tailscale],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "Work Mac",
        host: "192.168.1.77",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    #expect(store.activeTicket == nil)
    #expect(store.activeRoute == nil)
    #expect(store.connectionError == tailscaleHostRequiredMessage)
    #expect(try await responses.sentRequests().isEmpty)
}

@MainActor
@Test func manualHostPairingRejectsInvalidHost() async {
    let store = CMUXMobileShellStore.preview()

    store.signIn()
    await store.connectManualHost(name: "Bad Host", host: "dev box.local", port: CmxMobileDefaults.defaultHostPort)

    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    #expect(store.activeTicket == nil)
    #expect(store.activeRoute == nil)
    #expect(store.connectionError == "Enter a host or IP address, without spaces or URL paths.")
}

@MainActor
@Test func manualHostPairingRejectsInvalidPort() async {
    let store = CMUXMobileShellStore.preview()

    store.signIn()
    await store.connectManualHost(name: "Bad Port", host: "devbox.local", port: 70_000)

    #expect(store.phase == .pairing)
    #expect(store.connectionState == .disconnected)
    #expect(store.activeTicket == nil)
    #expect(store.activeRoute == nil)
    #expect(store.connectionError == "Enter a port from 1 to 65535.")
}

@MainActor
@Test func terminalSurfaceNotReadyReplacesPlaceholderWithoutPairingError() async throws {
    let responses = ScriptedTransportResponses([
        try rpcResultFrame(
            result: [
                "workspaces": [
                    [
                        "id": "local-workspace",
                        "title": "Local Workspace",
                        "current_directory": "/Users/test/project",
                        "is_selected": true,
                        "terminals": [
                            [
                                "id": "local-terminal",
                                "title": "Local Terminal",
                                "current_directory": "/Users/test/project",
                                "is_focused": true,
                            ],
                        ],
                    ],
                ],
            ]
        ),
        try rpcErrorFrame(message: "Terminal surface is not ready"),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "",
        host: "127.0.0.1",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(store.connectionError == nil)
    #expect(store.selectedWorkspace?.id.rawValue == "local-workspace")
    #expect(store.selectedTerminalID?.rawValue == "local-terminal")
}

@MainActor
@Test func workspaceListPrefersReadyTerminalBeforeSnapshotRefresh() async throws {
    let responses = ScriptedTransportResponses([
        try rpcResultFrame(
            result: [
                "workspaces": [
                    [
                        "id": "local-workspace",
                        "title": "Local Workspace",
                        "current_directory": "/Users/test/project",
                        "is_selected": true,
                        "terminals": [
                            [
                                "id": "stale-terminal",
                                "title": "Stale Terminal",
                                "current_directory": "/Users/test/project",
                                "is_ready": false,
                                "is_focused": true,
                            ],
                            [
                                "id": "ready-terminal",
                                "title": "Ready Terminal",
                                "current_directory": "/Users/test/project",
                                "is_ready": true,
                                "is_focused": false,
                            ],
                        ],
                    ],
                ],
            ]
        ),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "",
        host: "127.0.0.1",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(store.connectionError == nil)
    #expect(store.selectedWorkspace?.id.rawValue == "local-workspace")
    #expect(store.selectedTerminalID?.rawValue == "ready-terminal")
}

@MainActor
@Test func notReadySelectedTerminalDoesNotFallbackToReadyTerminalInAnotherWorkspace() async throws {
    let responses = ScriptedTransportResponses([
        try rpcResultFrame(
            result: [
                "workspaces": [
                    [
                        "id": "stale-workspace",
                        "title": "Stale Workspace",
                        "current_directory": "/Users/test/stale",
                        "is_selected": true,
                        "terminals": [
                            [
                                "id": "stale-terminal",
                                "title": "Stale Terminal",
                                "current_directory": "/Users/test/stale",
                                "is_ready": false,
                                "is_focused": true,
                            ],
                        ],
                    ],
                    [
                        "id": "ready-workspace",
                        "title": "Ready Workspace",
                        "current_directory": "/Users/test/ready",
                        "is_selected": false,
                        "terminals": [
                            [
                                "id": "ready-terminal",
                                "title": "Ready Terminal",
                                "current_directory": "/Users/test/ready",
                                "is_ready": true,
                                "is_focused": true,
                            ],
                        ],
                    ],
                ],
            ]
        ),
        try rpcErrorFrame(message: "Terminal surface is not ready"),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectManualHost(
        name: "",
        host: "127.0.0.1",
        port: CmxMobileDefaults.defaultHostPort,
        pairingCode: TestPairedMac.shared.pairingCode
    )

    #expect(store.connectionError == nil)
    #expect(store.selectedWorkspace?.id.rawValue == "stale-workspace")
    #expect(store.selectedTerminalID?.rawValue == "stale-terminal")
}

@MainActor
@Test func createWorkspaceSelectsNewWorkspaceAndTerminal() {
    let store = CMUXMobileShellStore.preview()
    store.signIn()
    store.pairingCode = "debug"
    store.connectPreviewHost()

    store.createWorkspace()

    #expect(store.workspaces.count == 3)
    #expect(store.selectedWorkspace?.id.rawValue == "workspace-3")
    #expect(store.selectedTerminalID?.rawValue == "workspace-3-terminal-1")
}

@MainActor
@Test func remoteCreateWorkspaceKeepsCreatedWorkspaceSelectedAfterPairing() async throws {
    let router = RemoteCreateWorkspaceRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    store.createWorkspace()

    for _ in 0..<200 where store.selectedWorkspace?.id.rawValue != "workspace-3" {
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(store.selectedWorkspace?.id.rawValue == "workspace-3")
    #expect(store.selectedTerminalID?.rawValue == "workspace-3-terminal-1")
    #expect(store.workspaces.map(\.id.rawValue) == ["workspace-main", "workspace-3"])
}

@MainActor
@Test func createTerminalAddsTerminalToSelectedWorkspace() {
    let store = CMUXMobileShellStore.preview()
    store.signIn()
    store.pairingCode = "debug"
    store.connectPreviewHost()

    store.createTerminal()

    #expect(store.selectedWorkspace?.id.rawValue == "workspace-main")
    #expect(store.selectedWorkspace?.terminals.count == 4)
    #expect(store.selectedTerminalID?.rawValue == "workspace-main-terminal-4")
}

@MainActor
@Test func remoteCreateTerminalKeepsOtherWorkspacesWhenMacReturnsScopedList() async throws {
    let router = RemoteCreateTerminalRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    #expect(store.workspaces.map(\.id.rawValue) == ["workspace-main", "workspace-docs"])

    store.createTerminal()

    for _ in 0..<200 where store.selectedTerminalID?.rawValue != "workspace-main-terminal-2" {
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    #expect(store.workspaces.map(\.id.rawValue) == ["workspace-main", "workspace-docs"])
    #expect(store.selectedWorkspace?.id.rawValue == "workspace-main")
    #expect(store.selectedTerminalID?.rawValue == "workspace-main-terminal-2")
    #expect(store.workspaces.first { $0.id.rawValue == "workspace-docs" }?.terminals.first?.id.rawValue == "terminal-notes")
}

@MainActor
@Test func remoteCreateTerminalDoesNotStealSelectionAfterWorkspaceSwitch() async throws {
    let router = DelayedRemoteCreateTerminalRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    store.createTerminal()

    await router.waitForTerminalCreateRequest()
    await store.openWorkspace(.init(rawValue: "workspace-docs"))
    await router.releaseTerminalCreateResponse()

    for _ in 0..<200 where store.selectedTerminalID?.rawValue != "terminal-notes" {
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    let requests = await router.sentRequests()
    #expect(store.connectionError == nil)
    #expect(store.selectedWorkspace?.id.rawValue == "workspace-docs")
    #expect(store.selectedTerminalID?.rawValue == "terminal-notes")
    #expect(!requests.contains { $0.workspaceID == "workspace-docs" && $0.terminalID == "workspace-main-terminal-2" })
}

@MainActor
@Test func selectingWorkspaceReconcilesTerminalSelection() {
    let store = CMUXMobileShellStore.preview()
    store.signIn()
    store.pairingCode = "debug"
    store.connectPreviewHost()
    store.selectTerminal("terminal-agent")

    store.selectedWorkspaceID = "workspace-docs"

    #expect(store.selectedWorkspace?.id.rawValue == "workspace-docs")
    #expect(store.selectedTerminalID?.rawValue == "terminal-notes")
}

@Suite(.serialized)
struct TerminalStreamTests {
@MainActor
@Test func submittedTerminalInputIncludesClientViewportAndCarriageReturn() async throws {
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(
            workspaceID: "live-workspace",
            title: "Live Workspace",
            terminalID: "live-terminal"
        ),
        try rpcResultFrame(result: ["accepted": true]),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.reportTerminalViewport(
        workspaceID: MobileWorkspacePreview.ID(rawValue: "live-workspace"),
        terminalID: MobileTerminalPreview.ID(rawValue: "live-terminal"),
        viewportSize: MobileTerminalViewportSize(columns: 52, rows: 24)
    )
    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    store.terminalInputText = "echo hi"
    await store.submitTerminalInput()

    let inputRequest = try #require(await responses.sentRequests().first { $0.method == "terminal.input" })
    #expect(inputRequest.text == "echo hi\r")
    #expect(inputRequest.viewportColumns == 52)
    #expect(inputRequest.viewportRows == 24)
    #expect(inputRequest.clientID?.isEmpty == false)
    #expect(store.terminalInputText.isEmpty)
}

@MainActor
@Test func rawTerminalInputDoesNotAppendCarriageReturn() async throws {
    let responses = ScriptedTransportResponses([
        try rpcWorkspaceListFrame(
            workspaceID: "live-workspace",
            title: "Live Workspace",
            terminalID: "live-terminal"
        ),
        try rpcResultFrame(result: ["accepted": true]),
    ])
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: ScriptedTransportFactory(responses: responses)
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    await store.submitTerminalRawInput("\u{1B}[A")

    let inputRequest = try #require(await responses.sentRequests().first { $0.method == "terminal.input" })
    #expect(inputRequest.text == "\u{1B}[A")
}

@MainActor
@Test func terminalInputResyncsOutputWhenMacSequenceIsAhead() async throws {
    let router = TerminalOutputSelfHealingRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router),
        supportsServerPushEvents: true
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)
    let collector = TerminalOutputCollector()

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    collector.mount(store: store, surfaceID: "live-terminal")
    let oldGridText = try terminalRenderGridReplacementText(seq: 4, text: "old")
    let currentGridText = try terminalRenderGridReplacementText(seq: 12, text: "current")

    _ = try await waitForRequestCount("mobile.terminal.replay", count: 1, router: router)

    await store.submitTerminalRawInput(Data("x".utf8), surfaceID: "live-terminal")

    _ = try await waitForRequestCount("mobile.terminal.replay", count: 2, router: router)
    _ = try await waitForRequestCount("mobile.events.subscribe", count: 2, router: router)
    // The request-count waits only prove the second replay was REQUESTED; its
    // response still has to round-trip and deliver. The slower CI iPad leg
    // regularly needs more than the file's usual 200ms here.
    for _ in 0..<4000 where !collector.lines.contains(currentGridText) {
        try await Task.sleep(nanoseconds: 1_000_000)
    }

    #expect(collector.lines.last == currentGridText)
    #expect(Set(collector.lines).isSubset(of: [oldGridText, currentGridText]))
    #expect(collector.lines.count <= 2)
    collector.unmount()
}

@MainActor
@Test func renderGridTerminalInputWaitsForLiveEventBeforeReplay() async throws {
    let router = TerminalOutputSelfHealingRouter(renderGrid: true)
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router),
        supportsServerPushEvents: true
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)
    let collector = TerminalOutputCollector()

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    _ = try await waitForRequestCount("mobile.events.subscribe", count: 1, router: router)
    collector.mount(store: store, surfaceID: "live-terminal")
    _ = try await waitForRequestCount("mobile.terminal.replay", count: 1, router: router)

    await store.submitTerminalRawInput(Data("x".utf8), surfaceID: "live-terminal")
    let afterFirstInput = await router.sentRequests()
    #expect(afterFirstInput.filter { $0.method == "mobile.terminal.replay" }.count == 1)

    await store.submitTerminalRawInput(Data("y".utf8), surfaceID: "live-terminal")
    _ = try await waitForRequestCount("mobile.terminal.replay", count: 2, router: router)
    // The request-count wait only proves the second replay REQUEST was sent;
    // its response still flows back through the transport asynchronously.
    // Poll for delivery like the sibling tests do, then assert content.
    for _ in 0..<200 where collector.lines.count < 2 {
        try await Task.sleep(nanoseconds: 1_000_000)
    }

    let oldGridText = try terminalRenderGridReplacementText(seq: 4, text: "old")
    let currentGridText = try terminalRenderGridReplacementText(seq: 12, text: "current")
    #expect(collector.lines == [
        oldGridText,
        currentGridText,
    ])
    collector.unmount()
}

@MainActor
@Test func terminalRenderGridEventsDriveMountedSink() async throws {
    let router = TerminalRenderGridEventRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router),
        supportsServerPushEvents: true
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)
    let collector = TerminalOutputCollector()

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))

    let subscribeRequests = try await waitForRequestCount("mobile.events.subscribe", count: 1, router: router)
    #expect(subscribeRequests.first?.topics == ["workspace.updated", "terminal.render_grid", "terminal.set_font", "notification.created", "notification.dismissed", "notification.badge"])

    collector.mount(store: store, surfaceID: "live-terminal")
    _ = try await waitForRequestCount("mobile.terminal.replay", count: 1, router: router)
    let liveText = try terminalRenderGridStyledReplacementText(seq: 2, text: "live")
    for _ in 0..<200 where !collector.lines.contains(liveText) {
        try await Task.sleep(nanoseconds: 1_000_000)
    }

    #expect(collector.lines.contains(liveText))
    #expect(collector.lines.last == liveText)
    #expect(liveText.contains("\u{1B}[0;1;4;38;2;255;0;0;48;2;0;0;255mlive"))
    #expect(liveText.contains("\u{1B}[6 q\u{1B}[?25h\u{1B}[2;3H"))
    collector.unmount()
}

@MainActor
@Test func coldTerminalAttachWaitsForReplayBeforePaintingLiveRenderGrid() async throws {
    let router = ColdAttachFirstPaintRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router),
        supportsServerPushEvents: true
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)
    let collector = TerminalOutputCollector()

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    _ = try await waitForRequestCount("mobile.events.subscribe", count: 1, router: router)

    collector.mount(store: store, surfaceID: "live-terminal")
    _ = try await waitForRequestCount("mobile.terminal.replay", count: 1, router: router)

    // Same 10ms-slice, 3-second-ceiling cadence as waitForRequestCount, so the
    // first-paint wait has the explicit CI budget the shared helpers use.
    for _ in 0..<300 {
        guard collector.lines.isEmpty else { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    let initialText = try terminalRenderGridReplacementText(seq: 1, text: "initial")
    #expect(collector.lines.first == initialText)
    collector.unmount()
}

@MainActor
@Test func coldTerminalAttachReplayIncludesReportedViewport() async throws {
    let router = TerminalRenderGridEventRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router),
        supportsServerPushEvents: true
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)
    let collector = TerminalOutputCollector()

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    let effectiveGrid = await store.updateTerminalViewport(
        surfaceID: "live-terminal",
        columns: 52,
        rows: 24
    )
    #expect(effectiveGrid?.columns == 52)
    #expect(effectiveGrid?.rows == 24)

    collector.mount(store: store, surfaceID: "live-terminal")
    let replayRequests = try await waitForRequestCount("mobile.terminal.replay", count: 1, router: router)
    let replayRequest = try #require(replayRequests.first)

    #expect(replayRequest.viewportColumns == 52)
    #expect(replayRequest.viewportRows == 24)
    #expect(replayRequest.clientID?.isEmpty == false)
    collector.unmount()
}
}

@MainActor
@Test func pullToRefreshAwaitsRealWorkspaceListRoundTrip() async throws {
    let router = PullToRefreshWorkspaceListRouter()
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router),
        supportsServerPushEvents: true
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    _ = try await waitForWorkspaceIDs(in: store, matching: ["before-workspace"])

    // A pull re-fetches `mobile.workspace.list` and only resolves once the
    // round-trip has applied the new authoritative list.
    await store.refreshWorkspaces()

    #expect(store.workspaces.map(\.id.rawValue) == ["after-workspace"])
    let refreshRequests = await router.sentRequests().filter { $0.method == "mobile.workspace.list" }
    #expect(refreshRequests.count == 1)
}

@MainActor
@Test func pullToRefreshWhileDisconnectedReturnsWithoutHangingOrClearingList() async throws {
    // Not connected: the pull must return promptly (no transport round-trip to
    // hang on) and leave the existing list intact.
    let store = MobileShellComposite.preview()
    let before = store.workspaces.map(\.id.rawValue)

    await store.refreshWorkspaces()

    #expect(store.connectionState == .disconnected)
    #expect(store.workspaces.map(\.id.rawValue) == before)
}

@MainActor
@Test func rapidPullToRefreshesCoalesceOntoOneRoundTrip() async throws {
    let router = PullToRefreshWorkspaceListRouter(refreshResponseDelayNanoseconds: 50_000_000)
    let runtime = try testRuntime(
        supportedRouteKinds: [.debugLoopback],
        transportFactory: RequestAwareTransportFactory(router: router),
        supportsServerPushEvents: true
    )
    let store = CMUXMobileShellStore.preview(runtime: runtime)

    store.signIn()
    await store.connectPairingURL(TestPairedMac.shared.offerURL(port: 56584))
    _ = try await waitForWorkspaceIDs(in: store, matching: ["before-workspace"])

    // Two overlapping pulls (the second starts while the first is still in flight)
    // must coalesce onto a single `mobile.workspace.list` round-trip, not stack
    // two fetches.
    async let first: Void = store.refreshWorkspaces()
    async let second: Void = store.refreshWorkspaces()
    _ = await (first, second)

    #expect(store.workspaces.map(\.id.rawValue) == ["after-workspace"])
    let refreshRequests = await router.sentRequests().filter { $0.method == "mobile.workspace.list" }
    #expect(refreshRequests.count == 1)
}

/// A runtime built like the app's: the transport factory is a
/// ``CmxRouteTransportFactory`` with `transportFactory` registered for each
/// supported kind, so a route of any other kind is refused before a transport
/// exists, as on the phone. The credentials start empty by default, so only a
/// successful pairing claim lets the phone in.
private func testRuntime(
    supportedRouteKinds: [CmxAttachTransportKind] = [.tailscale, .debugLoopback, .websocket],
    transportFactory: any CmxByteTransportFactory,
    pairingCredentials: any CmxPairingCredentialProviding = TestPairingCredentials(pairedWithEveryMac: false),
    rpcRequestTimeoutNanoseconds: UInt64 = CMUXMobileRuntime.defaultRPCRequestTimeoutNanoseconds,
    pairingRequestTimeoutNanoseconds: UInt64 = CMUXMobileRuntime.defaultPairingRequestTimeoutNanoseconds,
    now: @escaping @Sendable () -> Date = Date.init,
    supportsServerPushEvents: Bool = false
) throws -> CMUXMobileRuntime {
    // Tests script every response and assert on exact request order, so by
    // default they opt out of background subscribe/poll refreshes. New tests
    // that exercise the event path should pass `supportsServerPushEvents: true`.
    CMUXMobileRuntime(
        transportFactory: try CmxRouteTransportFactory(supportedRouteKinds.map {
            CmxRouteTransportFactoryRegistration(kind: $0, factory: transportFactory)
        }),
        pairingCredentials: pairingCredentials,
        rpcRequestTimeoutNanoseconds: rpcRequestTimeoutNanoseconds,
        pairingRequestTimeoutNanoseconds: pairingRequestTimeoutNanoseconds,
        now: now,
        supportsServerPushEvents: supportsServerPushEvents
    )
}

private extension CmxAttachRoute {
    /// The host and port this route dials, when it has them.
    var hostPort: (host: String, port: Int)? {
        guard case let .hostPort(host, port) = endpoint else { return nil }
        return (host, port)
    }
}

private func waitForRequestCount(
    _ method: String,
    count: Int,
    router: any RequestAwareTransportRouter
) async throws -> [RecordedRPCRequest] {
    var matches: [RecordedRPCRequest] = []
    for _ in 0..<300 {
        matches = await router.sentRequests().filter { $0.method == method }
        if matches.count >= count {
            return matches
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    return matches
}

@MainActor
private func waitForWorkspaceIDs(
    in store: CMUXMobileShellStore,
    matching expectedIDs: [String]
) async throws -> [String] {
    var workspaceIDs: [String] = []
    for _ in 0..<200 {
        workspaceIDs = store.workspaces.map(\.id.rawValue)
        if workspaceIDs == expectedIDs {
            return workspaceIDs
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    return workspaceIDs
}

private func rpcWorkspaceListFrame(
    workspaceID: String,
    title: String,
    terminalID: String? = nil
) throws -> Data {
    let terminals: [[String: Any]]
    if let terminalID {
        terminals = [
            [
                "id": terminalID,
                "title": "Terminal",
                "current_directory": "/Users/test/project",
                "is_ready": true,
                "is_focused": true,
            ],
        ]
    } else {
        terminals = []
    }
    return try rpcResultFrame(
        result: [
            "workspaces": [
                [
                    "id": workspaceID,
                    "title": title,
                    "current_directory": "/Users/test/project",
                    "is_selected": true,
                    "terminals": terminals,
                ],
            ],
        ]
    )
}

private func terminalRenderGridReplacementText(seq: UInt64, text: String) throws -> String {
    let frame = try MobileTerminalRenderGridFrame.fromPlainRows(
        surfaceID: "live-terminal",
        stateSeq: seq,
        columns: 16,
        rows: 4,
        text: text
    )
    return try #require(String(data: frame.vtReplacementBytes(), encoding: .utf8))
}

private func terminalRenderGridStyledReplacementText(seq: UInt64, text: String) throws -> String {
    let frame = try terminalRenderGridStyledFrame(seq: seq, text: text)
    return try #require(String(data: frame.vtReplacementBytes(), encoding: .utf8))
}

private func terminalRenderGridStyledFrame(seq: UInt64, text: String) throws -> MobileTerminalRenderGridFrame {
    try MobileTerminalRenderGridFrame(
        surfaceID: "live-terminal",
        stateSeq: seq,
        columns: 16,
        rows: 4,
        cursor: .init(row: 1, column: 2, style: .bar),
        styles: [
            .init(id: 0, foreground: "#C0C0C0", background: "#101010"),
            .init(id: 1, foreground: "#FF0000", background: "#0000FF", bold: true, underline: true),
        ],
        rowSpans: [
            .init(row: 0, column: 0, styleID: 1, text: text),
        ]
    )
}

private func rpcHostStatusFrame(
    renderGrid: Bool,
    terminalBytes: Bool = true,
    macDeviceID: String? = nil,
    macDisplayName: String? = nil
) throws -> Data {
    var capabilities = ["events.v1", "terminal.replay.v1"]
    if terminalBytes {
        capabilities.append("terminal.bytes.v1")
    }
    if renderGrid {
        capabilities.append("terminal.render_grid.v1")
    }
    var result: [String: Any] = [
        "terminal_fidelity": renderGrid ? "render_grid" : "ghostty_bytes",
        "capabilities": capabilities,
    ]
    if let macDeviceID {
        result["mac_device_id"] = macDeviceID
    }
    if let macDisplayName {
        result["mac_display_name"] = macDisplayName
    }
    return try rpcResultFrame(result: result)
}

private func terminalRenderGridEventFrame(
    seq: UInt64,
    text: String,
    styled: Bool = false,
    full: Bool = true,
    changedRows: Set<Int>? = nil
) throws -> Data {
    let frame = if styled {
        try terminalRenderGridStyledFrame(seq: seq, text: text)
    } else {
        try MobileTerminalRenderGridFrame.fromPlainRows(
            surfaceID: "live-terminal",
            stateSeq: seq,
            columns: 16,
            rows: 4,
            text: text,
            full: full,
            changedRows: changedRows
        )
    }
    let envelope: [String: Any] = [
        "kind": "event",
        "topic": "terminal.render_grid",
        "payload": try frame.jsonObject(),
    ]
    let envelopeData = try JSONSerialization.data(withJSONObject: envelope)
    return try MobileSyncFrameCodec.encodeFrame(envelopeData)
}

private func rpcTerminalReplayFrame(
    seq: UInt64,
    rawText: String,
    snapshotText: String? = nil,
    renderGridText: String? = nil,
    renderGridStyled: Bool = false
) throws -> Data {
    var result: [String: Any] = [
        "workspace_id": "live-workspace",
        "surface_id": "live-terminal",
        "seq": NSNumber(value: seq),
        "data_b64": Data(rawText.utf8).base64EncodedString(),
        "columns": 16,
        "rows": 4,
    ]
    if let snapshotText {
        result["snapshot_format"] = "ghostty.active.vt"
        result["snapshot_data_b64"] = Data(snapshotText.utf8).base64EncodedString()
    }
    if let renderGridText {
        let frame = if renderGridStyled {
            try terminalRenderGridStyledFrame(seq: seq, text: renderGridText)
        } else {
            try MobileTerminalRenderGridFrame.fromPlainRows(
                surfaceID: "live-terminal",
                stateSeq: seq,
                columns: 16,
                rows: 4,
                text: renderGridText
            )
        }
        result["render_grid"] = try frame.jsonObject()
    }
    return try rpcResultFrame(
        result: result
    )
}

private func rpcWorkspaceCreateFrame() throws -> Data {
    try rpcResultFrame(
        result: [
            "created_workspace_id": "workspace-3",
            "workspaces": [
                [
                    "id": "workspace-3",
                    "title": "Workspace 3",
                    "current_directory": "/Users/test/workspace-3",
                    "is_selected": true,
                    "terminals": [
                        [
                            "id": "workspace-3-terminal-1",
                            "title": "Terminal 1",
                            "current_directory": "/Users/test/workspace-3",
                            "is_ready": true,
                            "is_focused": true,
                        ],
                    ],
                ],
            ],
        ]
    )
}

private func rpcTwoWorkspaceListFrame() throws -> Data {
    try rpcResultFrame(
        result: [
            "workspaces": [
                [
                    "id": "workspace-main",
                    "title": "cmux",
                    "current_directory": "/Users/test/project",
                    "is_selected": true,
                    "terminals": [
                        [
                            "id": "terminal-build",
                            "title": "Build",
                            "current_directory": "/Users/test/project",
                            "is_ready": true,
                            "is_focused": true,
                        ],
                    ],
                ],
                [
                    "id": "workspace-docs",
                    "title": "Docs",
                    "current_directory": "/Users/test/docs",
                    "is_selected": false,
                    "terminals": [
                        [
                            "id": "terminal-notes",
                            "title": "Notes",
                            "current_directory": "/Users/test/docs",
                            "is_ready": true,
                            "is_focused": true,
                        ],
                    ],
                ],
            ],
        ]
    )
}

private func rpcTerminalCreateScopedFrame() throws -> Data {
    try rpcResultFrame(
        result: [
            "created_terminal_id": "workspace-main-terminal-2",
            "workspaces": [
                [
                    "id": "workspace-main",
                    "title": "cmux",
                    "current_directory": "/Users/test/project",
                    "is_selected": true,
                    "terminals": [
                        [
                            "id": "terminal-build",
                            "title": "Build",
                            "current_directory": "/Users/test/project",
                            "is_ready": true,
                            "is_focused": false,
                        ],
                        [
                            "id": "workspace-main-terminal-2",
                            "title": "Terminal 2",
                            "current_directory": "/Users/test/project",
                            "is_ready": true,
                            "is_focused": true,
                        ],
                    ],
                ],
            ],
        ]
    )
}

private func hostPortRoute(
    kind: CmxAttachTransportKind,
    host: String,
    port: Int,
    priority: Int = 0
) throws -> CmxAttachRoute {
    try CmxAttachRoute(
        id: kind.rawValue,
        kind: kind,
        endpoint: .hostPort(host: host, port: port),
        priority: priority
    )
}

private struct ScriptedTransportFactory: CmxByteTransportFactory {
    let responses: ScriptedTransportResponses

    func makeTransport(for route: CmxAttachRoute) throws -> any CmxByteTransport {
        ScriptedTransport(responses: responses)
    }
}

/// Scripted transports that fail to connect to the hosts in `failingHosts`,
/// recording the host of every connection attempt.
private struct FailingRouteTransportFactory: CmxByteTransportFactory {
    let failingHosts: Set<String>
    let responses: ScriptedTransportResponses
    let attempts: RouteAttemptRecorder

    func makeTransport(for route: CmxAttachRoute) throws -> any CmxByteTransport {
        let host = route.hostPort?.host ?? ""
        return ScriptedTransport(responses: responses) { [attempts, failingHosts] in
            await attempts.record(host)
            if failingHosts.contains(host) {
                throw FailingRouteTransportError.connectFailed
            }
        }
    }
}

private protocol RequestAwareTransportRouter: Actor {
    func record(_ request: RecordedRPCRequest)
    func sentRequests() -> [RecordedRPCRequest]
    func response(for request: RecordedRPCRequest) async throws -> Data?
    /// Runs before the scripted Mac answers a handshake step; a router may
    /// hold the answer here.
    func willAnswerHandshake(_ request: RecordedRPCRequest) async
}

extension RequestAwareTransportRouter {
    func willAnswerHandshake(_ request: RecordedRPCRequest) async {}
}

private struct RequestAwareTransportFactory: CmxByteTransportFactory {
    let router: any RequestAwareTransportRouter
    /// The scripted Mac answering on each port; ``TestPairedMac/shared`` on
    /// any other.
    var macsByPort: [Int: TestPairedMac] = [:]

    func makeTransport(for route: CmxAttachRoute) throws -> any CmxByteTransport {
        RequestAwareTransport(
            router: router,
            mac: route.hostPort.flatMap { macsByPort[$0.port] } ?? .shared
        )
    }
}

/// Holds the scripted Mac's answer to the pairing claim until the test
/// releases it.
private actor DelayedPairingClaimRouter: RequestAwareTransportRouter {
    private var claimRequested = false
    private var claimReleased = false
    private var claimRequestWaiters: [CheckedContinuation<Void, Never>] = []
    private var claimReleaseContinuation: CheckedContinuation<Void, Never>?
    private var requests: [RecordedRPCRequest] = []

    func record(_ request: RecordedRPCRequest) {
        requests.append(request)
    }

    func sentRequests() -> [RecordedRPCRequest] {
        requests
    }

    func waitForPairingClaim() async {
        guard !claimRequested else { return }
        await withCheckedContinuation { continuation in
            claimRequestWaiters.append(continuation)
        }
    }

    func releasePairingClaim() {
        claimReleased = true
        claimReleaseContinuation?.resume()
        claimReleaseContinuation = nil
    }

    func willAnswerHandshake(_ request: RecordedRPCRequest) async {
        guard request.method == "mobile.pair.claim" else { return }
        markClaimRequested()
        await waitForClaimRelease()
    }

    func response(for request: RecordedRPCRequest) async throws -> Data? {
        switch request.method {
        case "workspace.list":
            return try rpcWorkspaceListFrame(workspaceID: "delayed-workspace", title: "Delayed Workspace")
        default:
            return try rpcErrorFrame(message: "Unexpected method \(request.method ?? "nil")")
        }
    }

    private func markClaimRequested() {
        claimRequested = true
        let waiters = claimRequestWaiters
        claimRequestWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForClaimRelease() async {
        guard !claimReleased else { return }
        await withCheckedContinuation { continuation in
            claimReleaseContinuation = continuation
        }
    }
}

private actor SupersededPairingRouter: RequestAwareTransportRouter {
    private var workspaceListRequestCount = 0
    private var firstWorkspaceListRequested = false
    private var firstWorkspaceListReleased = false
    private var firstWorkspaceListRequestWaiters: [CheckedContinuation<Void, Never>] = []
    private var firstWorkspaceListReleaseContinuation: CheckedContinuation<Void, Never>?
    private var requests: [RecordedRPCRequest] = []

    func record(_ request: RecordedRPCRequest) {
        requests.append(request)
    }

    func sentRequests() -> [RecordedRPCRequest] {
        requests
    }

    func waitForFirstWorkspaceListRequest() async {
        guard !firstWorkspaceListRequested else { return }
        await withCheckedContinuation { continuation in
            firstWorkspaceListRequestWaiters.append(continuation)
        }
    }

    func releaseFirstWorkspaceListResponse() {
        firstWorkspaceListReleased = true
        firstWorkspaceListReleaseContinuation?.resume()
        firstWorkspaceListReleaseContinuation = nil
    }

    func response(for request: RecordedRPCRequest) async throws -> Data? {
        switch request.method {
        case "workspace.list":
            workspaceListRequestCount += 1
            if workspaceListRequestCount == 1 {
                markFirstWorkspaceListRequested()
                await waitForFirstWorkspaceListRelease()
                return try rpcWorkspaceListFrame(
                    workspaceID: "first-workspace",
                    title: "First Workspace",
                    terminalID: "first-terminal"
                )
            }
            return try rpcWorkspaceListFrame(
                workspaceID: "second-workspace",
                title: "Second Workspace",
                terminalID: "second-terminal"
            )
        default:
            return try rpcErrorFrame(message: "Unexpected method \(request.method ?? "nil")")
        }
    }

    private func markFirstWorkspaceListRequested() {
        firstWorkspaceListRequested = true
        let waiters = firstWorkspaceListRequestWaiters
        firstWorkspaceListRequestWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForFirstWorkspaceListRelease() async {
        guard !firstWorkspaceListReleased else { return }
        await withCheckedContinuation { continuation in
            firstWorkspaceListReleaseContinuation = continuation
        }
    }
}

private actor RemoteCreateTerminalRouter: RequestAwareTransportRouter {
    private var requests: [RecordedRPCRequest] = []

    func record(_ request: RecordedRPCRequest) {
        requests.append(request)
    }

    func sentRequests() -> [RecordedRPCRequest] {
        requests
    }

    func response(for request: RecordedRPCRequest) async throws -> Data? {
        switch request.method {
        case "workspace.list":
            return try rpcTwoWorkspaceListFrame()
        case "terminal.create":
            return try rpcTerminalCreateScopedFrame()
        default:
            return try rpcErrorFrame(message: "Unexpected method \(request.method ?? "nil")")
        }
    }
}

private actor DelayedRemoteCreateTerminalRouter: RequestAwareTransportRouter {
    private var terminalCreateRequested = false
    private var terminalCreateReleased = false
    private var terminalCreateRequestWaiters: [CheckedContinuation<Void, Never>] = []
    private var terminalCreateReleaseContinuation: CheckedContinuation<Void, Never>?
    private var requests: [RecordedRPCRequest] = []

    func record(_ request: RecordedRPCRequest) {
        requests.append(request)
    }

    func sentRequests() -> [RecordedRPCRequest] {
        requests
    }

    func waitForTerminalCreateRequest() async {
        guard !terminalCreateRequested else { return }
        await withCheckedContinuation { continuation in
            terminalCreateRequestWaiters.append(continuation)
        }
    }

    func releaseTerminalCreateResponse() {
        terminalCreateReleased = true
        terminalCreateReleaseContinuation?.resume()
        terminalCreateReleaseContinuation = nil
    }

    func response(for request: RecordedRPCRequest) async throws -> Data? {
        switch request.method {
        case "workspace.list":
            return try rpcTwoWorkspaceListFrame()
        case "terminal.create":
            markTerminalCreateRequested()
            await waitForTerminalCreateRelease()
            return try rpcTerminalCreateScopedFrame()
        default:
            return try rpcErrorFrame(message: "Unexpected method \(request.method ?? "nil")")
        }
    }

    private func markTerminalCreateRequested() {
        terminalCreateRequested = true
        let waiters = terminalCreateRequestWaiters
        terminalCreateRequestWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForTerminalCreateRelease() async {
        guard !terminalCreateReleased else { return }
        await withCheckedContinuation { continuation in
            terminalCreateReleaseContinuation = continuation
        }
    }
}

private actor RemoteCreateWorkspaceRouter: RequestAwareTransportRouter {
    private var requests: [RecordedRPCRequest] = []

    func record(_ request: RecordedRPCRequest) {
        requests.append(request)
    }

    func sentRequests() -> [RecordedRPCRequest] {
        requests
    }

    func response(for request: RecordedRPCRequest) async throws -> Data? {
        switch request.method {
        case "workspace.list":
            return try rpcWorkspaceListFrame(
                workspaceID: "workspace-main",
                title: "cmux",
                terminalID: "terminal-build"
            )
        case "workspace.create":
            return try rpcWorkspaceCreateFrame()
        default:
            return try rpcErrorFrame(message: "Unexpected method \(request.method ?? "nil")")
        }
    }
}

private actor TerminalOutputSelfHealingRouter: RequestAwareTransportRouter {
    private let renderGrid: Bool
    private var requests: [RecordedRPCRequest] = []
    private var replayCount = 0

    init(renderGrid: Bool = false) {
        self.renderGrid = renderGrid
    }

    func record(_ request: RecordedRPCRequest) {
        requests.append(request)
    }

    func sentRequests() -> [RecordedRPCRequest] {
        requests
    }

    func response(for request: RecordedRPCRequest) async throws -> Data? {
        switch request.method {
        case "workspace.list":
            return try rpcWorkspaceListFrame(
                workspaceID: "live-workspace",
                title: "Live Workspace",
                terminalID: "live-terminal"
            )
        case "mobile.host.status":
            return try rpcHostStatusFrame(renderGrid: renderGrid)
        case "mobile.events.subscribe":
            return try rpcResultFrame(result: ["stream_id": "events"])
        case "mobile.terminal.replay":
            replayCount += 1
            if replayCount == 1 {
                return try rpcTerminalReplayFrame(
                    seq: 4,
                    rawText: "stale-old-tail",
                    snapshotText: "old",
                    renderGridText: "old"
                )
            }
            return try rpcTerminalReplayFrame(
                seq: 12,
                rawText: "stale-current-tail",
                snapshotText: "current",
                renderGridText: "current"
            )
        case "terminal.input":
            return try rpcResultFrame(
                result: [
                    "workspace_id": "live-workspace",
                    "surface_id": "live-terminal",
                    "queued": false,
                    "terminal_seq": 12,
                ]
            )
        default:
            return try rpcErrorFrame(message: "Unexpected method \(request.method ?? "nil")")
        }
    }
}

private actor TerminalRenderGridEventRouter: RequestAwareTransportRouter {
    private var requests: [RecordedRPCRequest] = []
    private var replayRequestCount = 0

    func record(_ request: RecordedRPCRequest) {
        requests.append(request)
    }

    func sentRequests() -> [RecordedRPCRequest] {
        requests
    }

    func response(for request: RecordedRPCRequest) async throws -> Data? {
        switch request.method {
        case "workspace.list":
            return try rpcWorkspaceListFrame(
                workspaceID: "live-workspace",
                title: "Live Workspace",
                terminalID: "live-terminal"
            )
        case "mobile.host.status":
            return try rpcHostStatusFrame(renderGrid: true, terminalBytes: false)
        case "mobile.events.subscribe":
            return try rpcResultFrame(result: ["stream_id": "events"])
        case "mobile.terminal.viewport":
            return try rpcResultFrame(result: [
                "columns": request.viewportColumns ?? 80,
                "rows": request.viewportRows ?? 24,
            ])
        case "mobile.terminal.replay":
            replayRequestCount += 1
            if replayRequestCount == 1 {
                return try combinedFrames([
                    rpcTerminalReplayFrame(
                        seq: 1,
                        rawText: "unused-tail",
                        renderGridText: "initial"
                    ),
                    terminalRenderGridEventFrame(seq: 2, text: "live", styled: true),
                ])
            }
            // The live event races the cold-attach replay barrier: when it
            // lands inside the barrier window it is dropped and recovered by
            // the follow-up catch-up replay instead. An honest host serves
            // its LATEST grid on that follow-up, so this router must too —
            // re-serving the stale seq-1 base would model a host that never
            // converges.
            return try rpcTerminalReplayFrame(
                seq: 2,
                rawText: "unused-tail",
                renderGridText: "live",
                renderGridStyled: true
            )
        default:
            return try rpcErrorFrame(message: "Unexpected method \(request.method ?? "nil")")
        }
    }
}

private actor ColdAttachFirstPaintRouter: RequestAwareTransportRouter {
    private var requests: [RecordedRPCRequest] = []
    private var replayCount = 0

    func record(_ request: RecordedRPCRequest) {
        requests.append(request)
    }

    func sentRequests() -> [RecordedRPCRequest] {
        requests
    }

    func response(for request: RecordedRPCRequest) async throws -> Data? {
        switch request.method {
        case "workspace.list":
            return try rpcWorkspaceListFrame(
                workspaceID: "live-workspace",
                title: "Live Workspace",
                terminalID: "live-terminal"
            )
        case "mobile.host.status":
            return try rpcHostStatusFrame(renderGrid: true, terminalBytes: false)
        case "mobile.events.subscribe":
            return try rpcResultFrame(result: ["stream_id": "events"])
        case "mobile.terminal.replay":
            replayCount += 1
            if replayCount == 1 {
                return try combinedFrames([
                    terminalRenderGridEventFrame(
                        seq: 2,
                        text: "stray",
                        full: false,
                        changedRows: [1]
                    ),
                    rpcTerminalReplayFrame(
                        seq: 1,
                        rawText: "unused-tail",
                        renderGridText: "initial"
                    ),
                ])
            }
            return try rpcTerminalReplayFrame(
                seq: 3,
                rawText: "unused-tail",
                renderGridText: "settled"
            )
        default:
            return try rpcErrorFrame(message: "Unexpected method \(request.method ?? "nil")")
        }
    }
}

/// Router for the pull-to-refresh tests: the connect-time `workspace.list`
/// returns `before-workspace`; the pull-driven `mobile.workspace.list` returns a
/// different `after-workspace`, so the test can prove the pull re-fetched and
/// applied authoritative data. An optional response delay lets a second
/// overlapping pull start while the first is still in flight, exercising the
/// in-flight coalescing guard.
private actor PullToRefreshWorkspaceListRouter: RequestAwareTransportRouter {
    private let refreshResponseDelayNanoseconds: UInt64
    private var requests: [RecordedRPCRequest] = []

    init(refreshResponseDelayNanoseconds: UInt64 = 0) {
        self.refreshResponseDelayNanoseconds = refreshResponseDelayNanoseconds
    }

    func record(_ request: RecordedRPCRequest) {
        requests.append(request)
    }

    func sentRequests() -> [RecordedRPCRequest] {
        requests
    }

    func response(for request: RecordedRPCRequest) async throws -> Data? {
        switch request.method {
        case "workspace.list":
            return try rpcWorkspaceListFrame(workspaceID: "before-workspace", title: "Before Workspace")
        case "mobile.workspace.list":
            if refreshResponseDelayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: refreshResponseDelayNanoseconds)
            }
            return try rpcWorkspaceListFrame(workspaceID: "after-workspace", title: "After Workspace")
        case "mobile.host.status":
            return try rpcHostStatusFrame(renderGrid: true)
        case "mobile.events.subscribe":
            return try rpcResultFrame(result: ["stream_id": "events"])
        case "mobile.terminal.replay":
            return try rpcResultFrame(result: [:])
        default:
            return try rpcErrorFrame(message: "Unexpected method \(request.method ?? "nil")")
        }
    }
}

/// A scripted Mac connection routed through a ``RequestAwareTransportRouter``.
/// Every frame the phone sends is recorded with the router; the handshake is
/// answered by ``TestHandshakeResponder`` and anything else is refused with
/// `unauthorized` until the connection has authenticated.
private actor RequestAwareTransport: CmxByteTransport {
    private let router: any RequestAwareTransportRouter
    private var handshake: TestHandshakeResponder
    private var pendingResponses: [Data] = []
    private var receiveWaiters: [CheckedContinuation<Data?, Never>] = []
    private var isClosed = false

    init(router: any RequestAwareTransportRouter, mac: TestPairedMac = .shared) {
        self.router = router
        self.handshake = TestHandshakeResponder(mac: mac)
    }

    func connect() async throws {}

    func receive() async throws -> Data? {
        if !pendingResponses.isEmpty {
            return pendingResponses.removeFirst()
        }
        if isClosed {
            return nil
        }
        return await withCheckedContinuation { continuation in
            receiveWaiters.append(continuation)
        }
    }

    func send(_ data: Data) async throws {
        var buffer = data
        let payloads = try MobileSyncFrameCodec.decodeFrames(from: &buffer)
        for payload in payloads {
            let request = try recordedRPCRequest(from: payload)
            let envelope = try JSONSerialization.jsonObject(with: payload) as? [String: Any]
            if let reply = handshake.reply(to: envelope) {
                await router.record(request)
                Task { [router, weak self] in
                    await router.willAnswerHandshake(request)
                    await self?.deliver(reply)
                }
                continue
            }
            await router.record(request)
            guard handshake.isAuthenticated else {
                deliver(TestHandshakeResponder.unauthorizedFrame(for: envelope))
                continue
            }
            // Process each request concurrently so a router that blocks one
            // request (e.g. a delayed terminal.create) doesn't head-of-line
            // block subsequent RPCs the persistent transport sends. Matches
            // the Mac-side semantics we'd want once respond() goes
            // concurrent on a single connection.
            Task { [router, weak self] in
                guard let response = try? await router.response(for: request) else {
                    return
                }
                guard let stamped = try? responseFrame(response, matching: request) else {
                    return
                }
                await self?.deliver(stamped)
            }
        }
    }

    func close() async {
        isClosed = true
        let waiters = receiveWaiters
        receiveWaiters = []
        for waiter in waiters {
            waiter.resume(returning: nil)
        }
    }

    private func deliver(_ response: Data) {
        if let waiter = receiveWaiters.first {
            receiveWaiters.removeFirst()
            waiter.resume(returning: response)
        } else {
            pendingResponses.append(response)
        }
    }
}

private actor RouteAttemptRecorder {
    private var recordedHosts: [String] = []

    func record(_ host: String) {
        recordedHosts.append(host)
    }

    func hosts() -> [String] {
        recordedHosts
    }
}

/// The scripted Mac's answers, shared by every connection a test opens: each
/// authenticated request consumes the next frame. Records every frame the
/// phone sent, the handshake included.
private actor ScriptedTransportResponses {
    private var frames: [Data]
    private var sentPayloads: [Data] = []

    init(_ frames: [Data]) {
        self.frames = frames
    }

    /// Records a frame the connection answers itself (the handshake, or the
    /// refusal of a request sent before it).
    func record(_ payload: Data) {
        sentPayloads.append(payload)
    }

    /// Records an authenticated request and answers it with the next scripted
    /// frame, if any is left.
    func answer(_ payload: Data) throws -> Data? {
        sentPayloads.append(payload)
        guard !frames.isEmpty else {
            return nil
        }
        return try responseFrame(frames.removeFirst(), matching: recordedRPCRequest(from: payload))
    }

    func hasRemainingFrames() -> Bool {
        !frames.isEmpty
    }

    func sentRequests() throws -> [RecordedRPCRequest] {
        try sentPayloads.map(recordedRPCRequest(from:))
    }
}

private struct RecordedRPCRequest: Sendable {
    var id: String?
    var method: String?
    var workspaceID: String?
    var terminalID: String?
    var viewportColumns: Int?
    var viewportRows: Int?
    var maxScrollbackRows: Int?
    var clientID: String?
    var text: String?
    var topics: [String]?
    /// The one-time code a pairing claim carries.
    var pairingCode: String?
}

private func recordedRPCRequest(from payload: Data) throws -> RecordedRPCRequest {
    let request = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
    let params = request["params"] as? [String: Any] ?? [:]
    return RecordedRPCRequest(
        id: request["id"] as? String,
        method: request["method"] as? String,
        workspaceID: params["workspace_id"] as? String,
        terminalID: params["terminal_id"] as? String ??
            params["surface_id"] as? String ??
            params["tab_id"] as? String,
        viewportColumns: params["viewport_columns"] as? Int,
        viewportRows: params["viewport_rows"] as? Int,
        maxScrollbackRows: params["max_scrollback_rows"] as? Int,
        clientID: params["client_id"] as? String,
        text: params["text"] as? String,
        topics: params["topics"] as? [String],
        pairingCode: params["code"] as? String
    )
}

/// A scripted Mac connection: the handshake is answered by
/// ``TestHandshakeResponder``, anything else before it is refused with
/// `unauthorized`, and authenticated requests are answered from the shared
/// script. Once the script is exhausted and nothing is in flight, receives
/// return `nil` (the Mac closed the connection).
private actor ScriptedTransport: CmxByteTransport {
    private let responses: ScriptedTransportResponses
    private let onConnect: @Sendable () async throws -> Void
    private var handshake = TestHandshakeResponder()
    private var pendingResponses: [Data] = []
    private var receiveWaiters: [CheckedContinuation<Data?, Never>] = []
    private var inFlightSends = 0
    private var isClosed = false

    init(
        responses: ScriptedTransportResponses,
        onConnect: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.responses = responses
        self.onConnect = onConnect
    }

    func connect() async throws {
        try await onConnect()
    }

    func receive() async throws -> Data? {
        await nextResponse()
    }

    func send(_ data: Data) async throws {
        inFlightSends += 1
        let responseFrames: [Data]
        do {
            responseFrames = try await replies(to: data)
        } catch {
            inFlightSends -= 1
            await finishExhaustedReceiversIfIdle()
            throw error
        }
        for frame in responseFrames {
            enqueue(frame)
        }
        inFlightSends -= 1
        await finishExhaustedReceiversIfIdle()
    }

    func close() async {
        closeLocal()
    }

    private func replies(to data: Data) async throws -> [Data] {
        var buffer = data
        var replies: [Data] = []
        for payload in try MobileSyncFrameCodec.decodeFrames(from: &buffer) {
            let envelope = try JSONSerialization.jsonObject(with: payload) as? [String: Any]
            if let reply = handshake.reply(to: envelope) {
                await responses.record(payload)
                replies.append(reply)
            } else if !handshake.isAuthenticated {
                await responses.record(payload)
                replies.append(TestHandshakeResponder.unauthorizedFrame(for: envelope))
            } else if let reply = try await responses.answer(payload) {
                replies.append(reply)
            }
        }
        return replies
    }

    private func nextResponse() async -> Data? {
        if !pendingResponses.isEmpty {
            return pendingResponses.removeFirst()
        }
        if isClosed {
            return nil
        }
        if inFlightSends > 0 {
            return await waitForResponse()
        }
        guard await responses.hasRemainingFrames() else {
            return nil
        }
        return await waitForResponse()
    }

    private func waitForResponse() async -> Data? {
        await withCheckedContinuation { continuation in
            receiveWaiters.append(continuation)
        }
    }

    private func enqueue(_ response: Data) {
        if receiveWaiters.isEmpty {
            pendingResponses.append(response)
        } else {
            let waiter = receiveWaiters.removeFirst()
            waiter.resume(returning: response)
        }
    }

    private func finishExhaustedReceiversIfIdle() async {
        guard inFlightSends == 0, pendingResponses.isEmpty, !(await responses.hasRemainingFrames()) else {
            return
        }
        let waiters = receiveWaiters
        receiveWaiters = []
        for waiter in waiters {
            waiter.resume(returning: nil)
        }
    }

    private func closeLocal() {
        isClosed = true
        let waiters = receiveWaiters
        receiveWaiters = []
        for waiter in waiters {
            waiter.resume(returning: nil)
        }
    }
}

private enum FailingRouteTransportError: Error {
    case connectFailed
}

private func responseFrame(_ data: Data, matching request: RecordedRPCRequest) throws -> Data {
    guard let requestID = request.id else {
        return data
    }
    var buffer = data
    let frames = try MobileSyncFrameCodec.decodeFrames(from: &buffer)
    guard !frames.isEmpty else {
        return data
    }
    var encoded = Data()
    for frame in frames {
        guard var envelope = try JSONSerialization.jsonObject(with: frame) as? [String: Any] else {
            encoded.append(try MobileSyncFrameCodec.encodeFrame(frame))
            continue
        }
        envelope["id"] = requestID
        let envelopeData = try JSONSerialization.data(withJSONObject: envelope)
        encoded.append(try MobileSyncFrameCodec.encodeFrame(envelopeData))
    }
    return encoded
}

private func combinedFrames(_ frames: [Data]) -> Data {
    frames.reduce(into: Data()) { output, frame in
        output.append(frame)
    }
}

private struct HangingTransportFactory: CmxByteTransportFactory {
    func makeTransport(for route: CmxAttachRoute) throws -> any CmxByteTransport {
        HangingTransport()
    }
}

/// A ``ReachabilityProviding`` double reporting a permanently-offline device, so
/// the pairing reachability preflight short-circuits before any connect.
private struct OfflineReachability: ReachabilityProviding {
    var isOnline: Bool { false }
    func pathChanges() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
}

/// Counts how many times a transport was created (dialed), synchronously, so
/// the "zero transports created" assertion cannot race a fire-and-forget task.
/// Used to prove the offline preflight returns before any transport is made.
private final class TransportDialRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var dialCount = 0
    var count: Int {
        lock.withLock { dialCount }
    }

    func record() {
        lock.withLock { dialCount += 1 }
    }
}

/// A transport factory whose product would never connect; it records each
/// `makeTransport` synchronously so a test can assert the offline preflight
/// never dialed.
private struct RecordingNeverConnectTransportFactory: CmxByteTransportFactory {
    let dials: TransportDialRecorder
    func makeTransport(for route: CmxAttachRoute) throws -> any CmxByteTransport {
        dials.record()
        return HangingTransport()
    }
}

/// A host that accepts the connection and never answers.
private actor HangingTransport: CmxByteTransport {
    func connect() async throws {}

    func receive() async throws -> Data? {
        try await Task.sleep(nanoseconds: 60 * 1_000_000_000)
        return nil
    }

    func send(_ data: Data) async throws {}

    func close() async {}
}

private func rpcResultFrame(result: [String: Any]) throws -> Data {
    let envelope: [String: Any] = [
        "id": UUID().uuidString,
        "ok": true,
        "result": result,
    ]
    let envelopeData = try JSONSerialization.data(withJSONObject: envelope)
    return try MobileSyncFrameCodec.encodeFrame(envelopeData)
}

private func rpcErrorFrame(code: String? = nil, message: String) throws -> Data {
    var error: [String: Any] = [
        "message": message,
    ]
    if let code {
        error["code"] = code
    }
    let envelope: [String: Any] = [
        "id": UUID().uuidString,
        "ok": false,
        "error": error,
    ]
    let envelopeData = try JSONSerialization.data(withJSONObject: envelope)
    return try MobileSyncFrameCodec.encodeFrame(envelopeData)
}

// MARK: - Notification deep-link

@MainActor private func deeplinkTestStore() throws -> CMUXMobileShellStore {
    CMUXMobileShellStore(
        runtime: try testRuntime(
            transportFactory: RecordingNeverConnectTransportFactory(dials: TransportDialRecorder())
        ),
        reachability: OfflineReachability()
    )
}

/// Cold launch from a notification tap: `didReceive` fires before the root
/// view has mounted, so no store is bound yet. The tap must survive until the
/// store binds and its workspace list loads, then navigate. Pre-fix the tap
/// was dropped (`reason: no_store`) and the user landed on the workspaces
/// home screen.
@Test @MainActor func notificationTapBeforeStoreBindsNavigatesOnceWorkspacesLoad() async throws {
    let coordinator = MobileNotificationCoordinator()

    // Tap arrives first: nothing is bound.
    coordinator.handleTap(workspaceId: "workspace-docs", surfaceId: "terminal-notes")

    // Root view mounts: store binds already carrying the attached list.
    let store = try deeplinkTestStore()
    store.replaceForegroundWorkspaceState(PreviewMobileHost.workspaces)
    coordinator.bind(store: store)

    #expect(store.selectedWorkspaceID == MobileWorkspacePreview.ID(rawValue: "workspace-docs"))
    #expect(store.selectedTerminalID == MobileTerminalPreview.ID(rawValue: "terminal-notes"))
}

/// Tap lands while the store is bound but the Mac attach has not delivered
/// the workspace list yet: the deep link applies when the list fills in,
/// driven by the root view's workspace-list change hook.
@Test @MainActor func notificationTapBeforeAttachAppliesWhenWorkspaceArrives() async throws {
    let coordinator = MobileNotificationCoordinator()
    let store = try deeplinkTestStore()
    coordinator.bind(store: store)

    coordinator.handleTap(workspaceId: "workspace-docs", surfaceId: "terminal-notes")
    // Target not loaded yet: no navigation to an absent workspace.
    #expect(store.selectedWorkspaceID == nil)

    store.replaceForegroundWorkspaceState(PreviewMobileHost.workspaces)
    coordinator.workspacesDidChange()

    #expect(store.selectedWorkspaceID == MobileWorkspacePreview.ID(rawValue: "workspace-docs"))
    #expect(store.selectedTerminalID == MobileTerminalPreview.ID(rawValue: "terminal-notes"))
}

/// A parked tap expires: navigating minutes later would yank the user out of
/// whatever they moved on to.
@Test @MainActor func notificationTapExpiresInsteadOfNavigatingLate() async throws {
    nonisolated(unsafe) var currentTime = Date(timeIntervalSince1970: 1_000_000)
    let coordinator = MobileNotificationCoordinator(now: { currentTime })
    coordinator.handleTap(workspaceId: "workspace-docs", surfaceId: "terminal-notes")

    currentTime = currentTime.addingTimeInterval(121)
    let store = try deeplinkTestStore()
    store.replaceForegroundWorkspaceState(PreviewMobileHost.workspaces)
    coordinator.bind(store: store)

    #expect(store.selectedWorkspaceID == nil)
    #expect(store.selectedTerminalID == nil)
}

/// A surface-only tap (no workspaceId in the payload) must wait for the
/// terminal's owning workspace to load, then navigate to that workspace and
/// select the terminal. Pre-fix it bypassed the membership gate: the terminal
/// was selected against an empty store and the tap was discarded with no
/// retry, stranding the user on the home screen.
@Test @MainActor func surfaceOnlyNotificationTapWaitsForOwningWorkspace() async throws {
    let coordinator = MobileNotificationCoordinator()
    let store = try deeplinkTestStore()
    coordinator.bind(store: store)

    coordinator.handleTap(workspaceId: nil, surfaceId: "terminal-notes")
    // Nothing loaded yet: the tap must stay parked, not be spent.
    #expect(store.selectedTerminalID == nil)

    store.replaceForegroundWorkspaceState(PreviewMobileHost.workspaces)
    coordinator.workspacesDidChange()

    #expect(store.selectedWorkspaceID == MobileWorkspacePreview.ID(rawValue: "workspace-docs"))
    #expect(store.selectedTerminalID == MobileTerminalPreview.ID(rawValue: "terminal-notes"))
}

/// The workspace snapshot can arrive before its terminal list fills in. The
/// tap lands the user in the right workspace immediately and keeps the
/// terminal part parked, selecting it when its snapshot arrives instead of
/// pointing the store at a non-existent surface.
@Test @MainActor func notificationTapKeepsTerminalParkedUntilItsSnapshotArrives() async throws {
    let coordinator = MobileNotificationCoordinator()
    let store = try deeplinkTestStore()
    coordinator.bind(store: store)

    coordinator.handleTap(workspaceId: "workspace-docs", surfaceId: "terminal-notes")
    store.replaceForegroundWorkspaceState([
        MobileWorkspacePreview(id: "workspace-docs", name: "Docs", terminals: [])
    ])
    coordinator.workspacesDidChange()

    // Workspace navigation happens now; the absent terminal is not selected.
    #expect(store.selectedWorkspaceID == MobileWorkspacePreview.ID(rawValue: "workspace-docs"))
    #expect(store.selectedTerminalID == nil)

    store.replaceForegroundWorkspaceState(PreviewMobileHost.workspaces)
    coordinator.workspacesDidChange()

    #expect(store.selectedTerminalID == MobileTerminalPreview.ID(rawValue: "terminal-notes"))
}

/// A resolved tap must emit the one-shot navigation intent the compact
/// (iPhone) shell consumes to push its `NavigationStack`: selection alone
/// leaves an empty path untouched by design, which is what stranded
/// cold-launch taps on the workspaces home screen.
@Test @MainActor func notificationTapEmitsConsumableCompactNavigationIntent() async throws {
    let coordinator = MobileNotificationCoordinator()
    let store = try deeplinkTestStore()
    store.replaceForegroundWorkspaceState(PreviewMobileHost.workspaces)
    coordinator.bind(store: store)

    coordinator.handleTap(workspaceId: "workspace-docs", surfaceId: nil)

    let target = MobileWorkspacePreview.ID(rawValue: "workspace-docs")
    #expect(store.deeplinkWorkspaceNavigationRequest?.workspaceID == target)
    #expect(store.consumeDeeplinkWorkspaceNavigationRequest() == target)
    // One-shot: a later layout remount cannot replay a stale push.
    #expect(store.deeplinkWorkspaceNavigationRequest == nil)
    #expect(store.consumeDeeplinkWorkspaceNavigationRequest() == nil)
}
