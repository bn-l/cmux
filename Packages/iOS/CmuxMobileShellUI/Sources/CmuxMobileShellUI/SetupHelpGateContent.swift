#if os(iOS)
import CmuxMobileSupport
import CmuxMobileWorkspace
import Foundation

/// The static guidance shown for one setup gate in ``SetupHelpView``.
struct SetupHelpGateContent {
    let systemImage: String
    let title: String
    let body: String
    let link: SetupHelpGateLink?
    let identifierSuffix: String
    let linkAccessibilityIdentifier: String

    /// Maps a setup gate to its title, icon, copy, and optional link. Pure and
    /// scoped to the content type so the gate guidance is data, separate from
    /// the view that lays it out.
    static func content(for gate: MobileSetupGuidanceState) -> SetupHelpGateContent {
        switch gate {
        case .neverPaired:
            return SetupHelpGateContent(
                systemImage: "qrcode.viewfinder",
                title: L10n.string("mobile.setupHelp.pairTitle", defaultValue: "Pair with your Mac"),
                body: L10n.string(
                    "mobile.setupHelp.pairBody",
                    defaultValue: "On the Mac, open cmux Settings > Mobile, turn on iPhone access, and click Pair…. Scan the code it shows with this phone, or type the code with the Mac's address and port."
                ),
                link: nil,
                identifierSuffix: "neverPaired",
                linkAccessibilityIdentifier: "MobileSetupHelpPairLink"
            )
        case .macUnreachable:
            return SetupHelpGateContent(
                systemImage: "wifi.exclamationmark",
                title: L10n.string("mobile.setupHelp.unreachableTitle", defaultValue: "Wake the computer"),
                body: L10n.string(
                    "mobile.setupHelp.unreachableBody.tailscale",
                    defaultValue: "You have paired this computer before but it is not reachable now. Wake it, make sure cmux is running with iPhone access on, and check that Tailscale is connected on both devices. Then reconnect."
                ),
                link: nil,
                identifierSuffix: "macUnreachable",
                linkAccessibilityIdentifier: "MobileSetupHelpUnreachableLink"
            )
        case .notAccepted:
            return SetupHelpGateContent(
                systemImage: "lock.trianglebadge.exclamationmark",
                title: L10n.string("mobile.setupHelp.notAcceptedTitle", defaultValue: "Pair again"),
                body: L10n.string(
                    "mobile.setupHelp.notAcceptedBody",
                    defaultValue: "The computer answered but no longer accepts this iPhone. It was removed in the Mac's Settings > Mobile, or the Mac's pairing data was reset. Pair again with a new code."
                ),
                link: nil,
                identifierSuffix: "notAccepted",
                linkAccessibilityIdentifier: "MobileSetupHelpNotAcceptedLink"
            )
        }
    }
}
#endif
