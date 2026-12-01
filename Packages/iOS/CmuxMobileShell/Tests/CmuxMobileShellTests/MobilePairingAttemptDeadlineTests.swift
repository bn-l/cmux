import CMUXMobileCore
import CmuxMobileRPC
import Foundation
import Testing
@testable import CmuxMobileShell

@MainActor
@Suite struct MobilePairingAttemptDeadlineTests {
    @Test func qrPairingURLTimesOutWithoutWaitingForStuckTransport() async throws {
        let store = makeStore()

        let result = await store.connectPairingURLResult(Self.qrURL)

        #expect(result == .failed)
        #expect(store.connectionState == .disconnected)
        #expect(store.connectionError?.isEmpty == false)
        #expect(store.connectionError?.contains("100.64.0.5") == true)
    }

    @Test func scannedOrPastedPairingInputUsesSameDeadline() async throws {
        let store = makeStore(pairingCode: Self.qrURL)

        await store.connectPairingInput()

        #expect(store.connectionState == .disconnected)
        #expect(store.connectionError?.isEmpty == false)
        #expect(store.connectionError?.contains("100.64.0.5") == true)
    }

    @Test func immediatePairingRetryDoesNotStartSecondStuckConnect() async throws {
        let transport = CountingSlowIgnoringCancellationTransport()
        let runtime = PairingDeadlineRuntime(
            transportFactory: CountingSlowIgnoringCancellationTransportFactory(transport: transport)
        )
        let store = makeStore(runtime: runtime)

        let first = await store.connectPairingURLResult(Self.qrURL)
        let second = await store.connectPairingURLResult(Self.qrURL)
        let connectCount = await transport.connectCount()
        await transport.releaseStuckConnects()

        #expect(first == .failed)
        #expect(second == .failed)
        #expect(connectCount == 1)
        #expect(store.connectionState == .disconnected)
    }

    /// The phone only ever dials a Mac inside Tailscale's tunnel: an offer for
    /// any other address is refused before a connection is made.
    @Test func anOfferForAHostOutsideTailscaleIsRefusedWithoutDialing() async throws {
        let transport = CountingSlowIgnoringCancellationTransport()
        let store = makeStore(runtime: PairingDeadlineRuntime(
            transportFactory: CountingSlowIgnoringCancellationTransportFactory(transport: transport)
        ))

        for host in ["203.0.113.10", "192.168.1.20", "mac.example.com"] {
            let result = await store.connectPairingURLResult(TestPairedMac.shared.offerURL(host: host, port: 58_465))
            #expect(result == .failed, "\(host)")
        }

        #expect(await transport.connectCount() == 0)
        #expect(store.connectionState == .disconnected)
        #expect(store.connectionError?.isEmpty == false)
    }

    private static let qrURL = TestPairedMac.shared.offerURL(host: "100.64.0.5", port: 58_465)

    private func makeStore(
        runtime: any MobileSyncRuntime = PairingDeadlineRuntime(),
        pairingCode: String = ""
    ) -> MobileShellComposite {
        MobileShellComposite(
            runtime: runtime,
            isSignedIn: true,
            pairingCode: pairingCode,
            reachability: AlwaysOnlineReachability(),
            pairingHintDefaults: UserDefaults(suiteName: "pairing-deadline-\(UUID().uuidString)")!
        )
    }
}
