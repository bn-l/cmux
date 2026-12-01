import CMUXMobileCore
import CmuxMobilePairedMac
import CryptoKit
import Foundation
import Testing
@testable import CmuxMobileShell

/// Pairing with a Mac's one-time code and reconnecting with the stored
/// credential, end to end against the scripted Mac (``TestPairedMac``), whose
/// fake transport refuses every request until a connection has authenticated.
/// The credentials start empty: only a successful claim lets the phone in.
@MainActor
@Suite struct MobileShellLocalPairingTests {
    private let clock = TestClock()
    private let router = LivenessHostRouter()
    private let box = TransportBox()
    private let credentials = TestShellPairingCredentials(pairedWithEveryMac: false)

    private func makeStore(pairedMacStore: (any MobilePairedMacStoring)? = nil) -> MobileShellComposite {
        let store = MobileShellComposite(
            runtime: LivenessTestRuntime(
                transportFactory: LivenessTransportFactory(router: router, box: box),
                pairingCredentials: credentials,
                now: { [clock] in clock.now }
            ),
            isSignedIn: true,
            pairedMacStore: pairedMacStore,
            identityProvider: StaticIdentityProvider(userID: "local"),
            reachability: AlwaysOnlineReachability(),
            pairingHintDefaults: UserDefaults(suiteName: "local-pairing-\(UUID().uuidString)")!
        )
        return store
    }

    @Test func scanningTheMacsCodePairsAndConnectsAsThatMac() async throws {
        // Arrange
        let store = makeStore()

        // Act
        let result = await store.connectPairingURLResult(TestPairedMac.shared.offerURL(port: 56_584))

        // Assert
        #expect(result == .connected)
        #expect(store.connectionState == .connected)
        #expect(store.activeTicket?.macDeviceID == TestPairedMac.shared.macDeviceID)
        let saved = await credentials.savedClaims()
        #expect(saved.map(\.hostKeyFingerprint) == [TestPairedMac.shared.macDeviceID])
        #expect(saved.first?.deviceID == TestPairedMac.shared.deviceID)
        #expect(await router.count(of: "workspace.list") >= 1, "the connect after pairing must reach the authenticated RPCs")
    }

    @Test func aWrongCodeIsRefusedAndNothingIsStored() async throws {
        // Arrange
        let store = makeStore()
        let wrongCode = CmxLocalPairingCode.generate()

        // Act
        let result = await store.connectPairingURLResult(TestPairedMac.shared.offerURL(port: 56_584, code: wrongCode))

        // Assert
        #expect(result == .failed)
        #expect(store.connectionState == .disconnected)
        #expect(store.connectionError?.contains("not valid") == true, "\(store.connectionError ?? "nil")")
        #expect(await credentials.savedClaims().isEmpty)
        #expect(await router.count(of: "workspace.list") == 0)
    }

    @Test func aHostWhoseKeyIsNotTheOneInTheCodeIsNotTrusted() async throws {
        // Arrange: the QR names another Mac's key; the scripted host answers with its own.
        let store = makeStore()
        let otherMacFingerprint = CmxHostKeyFingerprint.of(P256.Signing.PrivateKey().publicKey)

        // Act
        let result = await store.connectPairingURLResult(
            TestPairedMac.shared.offerURL(port: 56_584, fingerprint: otherMacFingerprint)
        )

        // Assert
        #expect(result == .failed)
        #expect(store.connectionError?.contains("not the Mac that showed this pairing code") == true, "\(store.connectionError ?? "nil")")
        #expect(await credentials.savedClaims().isEmpty)
        #expect(await router.count(of: "workspace.list") == 0)
    }

    @Test func aCodeTypedByHandPinsTheKeyTheMacPresents() async throws {
        // Arrange
        let store = makeStore()

        // Act
        await store.connectManualHost(
            name: "Desk Mac",
            host: "127.0.0.1",
            port: 56_584,
            pairingCode: CmxLocalPairingCode.grouped(TestPairedMac.shared.pairingCode).lowercased()
        )

        // Assert
        #expect(store.connectionState == .connected, "\(store.connectionError ?? "nil")")
        #expect(store.activeTicket?.macDeviceID == TestPairedMac.shared.macDeviceID)
        #expect(await credentials.savedClaims().map(\.hostKeyFingerprint) == [TestPairedMac.shared.macDeviceID])
    }

    @Test func aNewMacWithoutACodeIsNotDialled() async throws {
        // Arrange
        let store = makeStore()

        // Act
        await store.connectManualHost(name: "Desk Mac", host: "127.0.0.1", port: 56_584)

        // Assert
        #expect(store.connectionState == .disconnected)
        #expect(store.connectionError?.contains("pairing code") == true, "\(store.connectionError ?? "nil")")
        #expect(!store.connectionRequiresReauth, "a missing code is an input problem, not the Mac refusing this phone")
        #expect(box.get() == nil, "no connection may be opened without a code or a stored pairing")
    }

    @Test func aCodeTypedForAHostOutsideTailscaleIsNotDialled() async throws {
        // Arrange
        let store = makeStore()

        // Act
        for host in ["192.168.1.20", "mac.tail1234.ts.net", "203.0.113.10"] {
            await store.connectManualHost(
                name: "Desk Mac",
                host: host,
                port: 56_584,
                pairingCode: TestPairedMac.shared.pairingCode
            )
            // Assert
            #expect(store.connectionState == .disconnected, "\(host)")
            #expect(store.connectionError?.contains("Tailscale") == true, "\(host): \(store.connectionError ?? "nil")")
            #expect(!store.connectionRequiresReauth, "\(host): a wrong address is an input problem, not the Mac refusing this phone")
        }
        #expect(box.get() == nil, "no connection may be opened to a non-Tailscale host")
        #expect(await credentials.savedClaims().isEmpty)
    }

    @Test func aCodeForARouteThisBuildCannotDialIsNotClaimed() async throws {
        // Arrange: the test runtime dials loopback only; 100.64.0.5 is a Tailscale route.
        let store = makeStore()

        // Act
        await store.connectManualHost(
            name: "Desk Mac",
            host: "100.64.0.5",
            port: 56_584,
            pairingCode: TestPairedMac.shared.pairingCode
        )

        // Assert
        #expect(store.connectionState == .disconnected)
        #expect(store.connectionError == MobilePairingFailureCategory.noSupportedRoute.message)
        #expect(!store.connectionRequiresReauth)
        #expect(box.get() == nil, "the code must not be claimed over a route the phone cannot use")
        #expect(await credentials.savedClaims().isEmpty)
    }

    @Test func aKnownMacWithoutAStoredCredentialIsRefused() async throws {
        // Arrange: the phone remembers the Mac but holds no credential for it.
        let store = makeStore()

        // Act
        await store.connectManualHost(
            name: "Desk Mac",
            host: "127.0.0.1",
            port: 56_584,
            pairedMacDeviceID: TestPairedMac.shared.macDeviceID
        )

        // Assert
        #expect(store.connectionState == .disconnected)
        #expect(await router.count(of: "workspace.list") == 0)
    }

    @Test func forgettingAMacDropsItsCredential() async throws {
        // Arrange
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-main10-forget-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pairedMacStore = try MobilePairedMacStore(databaseURL: directory.appendingPathComponent("paired-macs.sqlite3"))
        let store = makeStore(pairedMacStore: pairedMacStore)
        #expect(await store.connectPairingURLResult(TestPairedMac.shared.offerURL(port: 56_584)) == .connected)
        let macID = TestPairedMac.shared.macDeviceID
        let persisted = try await pollUntil {
            await store.loadPairedMacs()
            return store.pairedMacs.contains { $0.macDeviceID == macID }
        }
        #expect(persisted, "pairing must persist the Mac")

        // Act
        await store.forgetMac(macDeviceID: macID)

        // Assert
        #expect(await credentials.credential(forMac: macID) == nil)
        #expect(!store.pairedMacs.contains { $0.macDeviceID == macID })
    }
}
