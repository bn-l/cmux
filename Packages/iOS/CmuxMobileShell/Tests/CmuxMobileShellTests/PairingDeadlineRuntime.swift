import CMUXMobileCore
import CmuxMobileRPC
import CmuxMobileTransport
import Foundation
@testable import CmuxMobileShell

struct PairingDeadlineRuntime: MobileSyncRuntime {
    var transportFactory: any CmxByteTransportFactory = SlowIgnoringCancellationTransportFactory()
    var pairingCredentials: any CmxPairingCredentialProviding = TestShellPairingCredentials()
    var rpcRequestTimeoutNanoseconds: UInt64 = 30 * 1_000_000_000
    var now: @Sendable () -> Date = { Date() }
    var supportedRouteKinds: [CmxAttachTransportKind] = [.tailscale]
    var pairingRequestTimeoutNanoseconds: UInt64 = 30 * 1_000_000_000
    var pairingAttemptTimeoutNanoseconds: UInt64 = 1_000_000
    var supportsServerPushEvents: Bool = false
}
