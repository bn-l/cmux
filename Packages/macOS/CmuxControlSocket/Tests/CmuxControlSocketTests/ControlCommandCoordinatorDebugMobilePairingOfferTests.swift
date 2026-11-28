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
