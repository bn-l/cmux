import Foundation
import Testing
@testable import CmuxControlSocket

#if DEBUG
/// A ``ControlDebugContext`` whose pairing offer is scripted.
@MainActor
private final class FakeMobilePairingOfferContext: ControlCommandContext {
    var offer: (url: String?, unavailableReason: String?) = (nil, nil)

    func controlDebugMobilePairingOffer() -> (url: String?, unavailableReason: String?) {
        offer
    }
}

/// `debug.mobile.pairing_offer` hands simulator end-to-end tests the pairing
/// URL the Mac's pairing window would show, or says why there is none.
@MainActor
@Suite struct ControlCommandCoordinatorDebugMobilePairingOfferTests {
    private func call(_ context: FakeMobilePairingOfferContext) -> ControlCallResult? {
        ControlCommandCoordinator(context: context)
            .handleDebug(ControlRequest(id: nil, method: "debug.mobile.pairing_offer", params: [:]))
    }

    @Test func returnsTheOfferURL() {
        // Arrange
        let context = FakeMobilePairingOfferContext()
        context.offer = ("cmux-benp://pair?v=1&h=127.0.0.1&p=58465&c=CODE&k=KEY", nil)

        // Act
        let result = call(context)

        // Assert
        #expect(result == .ok(.object(["url": .string("cmux-benp://pair?v=1&h=127.0.0.1&p=58465&c=CODE&k=KEY")])))
    }

    @Test func saysWhyThereIsNoOffer() {
        // Arrange
        let context = FakeMobilePairingOfferContext()
        context.offer = (nil, "pairingDisabled")

        // Act
        let result = call(context)

        // Assert
        #expect(result == .err(code: "unavailable", message: "pairingDisabled", data: nil))
    }
}
#endif

#if DEBUG
@MainActor
private final class FakeMobileRemovalContext: ControlCommandContext {
    var removedCount = 0
    private(set) var calls = 0

    func controlDebugMobileRemovePairedDevices() -> Int {
        calls += 1
        return removedCount
    }
}

/// `debug.mobile.remove_paired_devices` lets an end-to-end test remove the
/// phone it is driving and watch it lose access.
@MainActor
@Suite struct ControlCommandCoordinatorDebugMobileRemovalTests {
    @Test func reportsHowManyPhonesWereRemoved() {
        // Arrange
        let context = FakeMobileRemovalContext()
        context.removedCount = 2

        // Act
        let result = ControlCommandCoordinator(context: context)
            .handleDebug(ControlRequest(id: nil, method: "debug.mobile.remove_paired_devices", params: [:]))

        // Assert
        #expect(result == .ok(.object(["removed": .int(2)])))
        #expect(context.calls == 1)
    }
}
#endif
