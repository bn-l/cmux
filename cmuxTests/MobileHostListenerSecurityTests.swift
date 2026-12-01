import Darwin
import Foundation
import Network
import os
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The mobile host must only accept connections inside Tailscale's tunnel (or
/// on loopback for DEBUG UI tests), and must refuse every authorized verb
/// until paired-device authorization exists
/// (PLAN_ios_app_without_servers.md, phases 1 and 2). Pairing itself is
/// covered by MobileDeviceAuthenticatorTests.
@Suite(.serialized) struct MobileHostListenerSecurityTests {
    typealias Candidate = MobileRouteResolver.TailscaleAddressCandidate

    // MARK: Tailscale confirmation

    @Test func cgnatAddressOnANonTailscaleInterfaceIsNeverUsed() {
        // Arrange: a carrier-grade-NAT address on Wi-Fi, no Tailscale IPv6 anywhere.
        let wifi = Candidate(interfaceName: "en0", address: "100.72.10.5", dnsName: nil)

        // Act
        let confirmed = MobileRouteResolver.confirmedTailscaleCandidates(cgnat: [wifi], tailscaleInterfaceNames: [])

        // Assert
        #expect(confirmed.isEmpty, "an unconfirmed 100.64.0.0/10 address must not be advertised or bound")
    }

    @Test func cgnatAddressOnTheInterfaceCarryingTailscaleIPv6IsUsed() {
        // Arrange
        let tunnel = Candidate(interfaceName: "utun6", address: "100.68.23.62", dnsName: nil)

        // Act
        let confirmed = MobileRouteResolver.confirmedTailscaleCandidates(cgnat: [tunnel], tailscaleInterfaceNames: ["utun6"])

        // Assert
        #expect(confirmed.map(\.address) == ["100.68.23.62"])
    }

    @Test func onlyTheConfirmedInterfaceSurvivesWhenBothArePresent() {
        // Arrange
        let wifi = Candidate(interfaceName: "en0", address: "100.72.10.5", dnsName: nil)
        let tunnel = Candidate(interfaceName: "utun6", address: "100.68.23.62", dnsName: nil)

        // Act
        let confirmed = MobileRouteResolver.confirmedTailscaleCandidates(cgnat: [wifi, tunnel], tailscaleInterfaceNames: ["utun6"])

        // Assert
        #expect(confirmed.map(\.interfaceName) == ["utun6"])
    }

    @Test func interfaceNamedForTailscaleIsConfirmed() {
        // Arrange
        let named = Candidate(interfaceName: "tailscale0", address: "100.101.1.2", dnsName: nil)

        // Act
        let confirmed = MobileRouteResolver.confirmedTailscaleCandidates(cgnat: [named], tailscaleInterfaceNames: [])

        // Assert
        #expect(confirmed.map(\.address) == ["100.101.1.2"])
    }

    // MARK: Listener binding

    @Test func listenerParametersRequireTheBindAddress() throws {
        // Arrange / Act
        let parameters = MobileHostService.listenerParameters(bindHost: "100.68.23.62")

        // Assert
        guard case let .hostPort(host, port)? = parameters.requiredLocalEndpoint else {
            Issue.record("requiredLocalEndpoint is not a host/port: \(String(describing: parameters.requiredLocalEndpoint))")
            return
        }
        #expect(host == NWEndpoint.Host("100.68.23.62"))
        #expect(port == .any)
    }

    @Test func loopbackBindNeedsTheExplicitUITestSwitch() {
        #expect(MobileHostService.listenerBindHost(environment: ["CMUX_UI_TEST_MOBILE_LOOPBACK": "1"]) == "127.0.0.1")
        #expect(MobileHostService.listenerBindHost(environment: ["CMUX_UI_TEST_MOBILE_LOOPBACK": "0"]) != "127.0.0.1")
        #expect(MobileHostService.listenerBindHost(environment: [:]) != "127.0.0.1")
    }

    @Test func listenerBoundToOneAddressRefusesConnectionsToAnotherLocalAddress() async throws {
        // Arrange: bind the real listener parameters to loopback, then reach
        // for this machine's other IPv4 address on the same port.
        let otherAddress = try #require(
            Self.nonLoopbackIPv4Address(),
            "this machine has no non-loopback IPv4 address to test refusal against"
        )
        let listener = try NWListener(using: MobileHostService.listenerParameters(bindHost: "127.0.0.1"), on: .any)
        listener.newConnectionHandler = { connection in connection.cancel() }
        let port = try await Self.startAndWaitForPort(listener)
        defer { listener.cancel() }

        // Act
        let loopbackErrno = Self.tcpConnectErrno(host: "127.0.0.1", port: port)
        let otherErrno = Self.tcpConnectErrno(host: otherAddress, port: port)

        // Assert
        #expect(loopbackErrno == 0, "connect to the bound address failed: errno \(loopbackErrno)")
        #expect(otherErrno == ECONNREFUSED, "connect to \(otherAddress) was not refused: errno \(otherErrno)")
    }

    // MARK: Authorization gate (no authenticated connection)

    static let protectedMethods = [
        "mobile.workspace.list", "workspace.list", "workspace.create", "workspace.close",
        "workspace.action", "workspace.move", "workspace.group.action",
        "workspace.group.collapse", "workspace.group.expand",
        "mobile.terminal.create", "terminal.create", "mobile.terminal.input", "terminal.input",
        "mobile.terminal.paste", "terminal.paste", "mobile.terminal.paste_image", "terminal.paste_image",
        "mobile.terminal.replay", "terminal.replay", "mobile.terminal.viewport", "terminal.viewport",
        "mobile.terminal.scroll", "terminal.scroll", "mobile.terminal.mouse", "terminal.mouse",
        "mobile.attach_ticket.create", "notification.dismiss", "notification.reconcile",
        "mobile.events.subscribe", "an.unknown.method",
    ]

    @Test @MainActor func everyProtectedVerbIsRefusedOnAnUnauthenticatedConnection() {
        for method in Self.protectedMethods {
            // Arrange
            let request = MobileHostRPCRequest(id: 1, method: method, params: [:])

            // Act
            let result = MobileHostService.shared.debugAuthorizationError(for: request, connectionID: UUID())

            // Assert
            guard case let .failure(error)? = result else {
                Issue.record("\(method) was not refused on an unauthenticated connection")
                continue
            }
            #expect(error.code == "unauthorized", "\(method) refused with \(error.code)")
        }
    }

    @Test func onlyTheStatusProbeAndPairingVerbsSkipAuthorization() {
        let exempt = ["mobile.host.status", "mobile.pair.claim", "mobile.auth.hello", "mobile.auth.prove"]
        for method in exempt {
            #expect(!MobileHostService.requiresAuthorization(method: method), "\(method) should run before authentication")
        }
        for method in Self.protectedMethods {
            #expect(MobileHostService.requiresAuthorization(method: method), "\(method) must require authentication")
        }
    }

    @Test @MainActor func anAuthObjectSentByTheClientAuthorizesNothing() throws {
        // Arrange: July's wire shape with bearer tokens, decoded by the real envelope.
        let frame = Data(#"{"id":1,"method":"mobile.terminal.input","params":{"text":"echo owned\n"},"auth":{"attach_token":"forged","stack_access_token":"forged"}}"#.utf8)
        let request = try MobileHostRPCEnvelope.decodeRequest(frame).get()

        // Act
        let result = MobileHostService.shared.debugAuthorizationError(for: request, connectionID: UUID())

        // Assert
        guard case let .failure(error)? = result else {
            Issue.record("a client-supplied auth object authorized terminal input")
            return
        }
        #expect(error.code == "unauthorized")
    }

    @Test @MainActor func statusProbeNeedsNoAuthorization() {
        let request = MobileHostRPCRequest(id: 1, method: "mobile.host.status", params: [:])
        #expect(MobileHostService.shared.debugAuthorizationError(for: request, connectionID: UUID()) == nil)
    }

    // MARK: Helpers

    private static func startAndWaitForPort(_ listener: NWListener) async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let finish: @Sendable (Result<UInt16, Error>) -> Void = { result in
                let first = resumed.withLock { done -> Bool in defer { done = true }; return !done }
                if first { continuation.resume(with: result) }
            }
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let port = listener.port?.rawValue { finish(.success(port)) }
                case let .failed(error):
                    finish(.failure(error))
                default:
                    break
                }
            }
            listener.start(queue: DispatchQueue(label: "cmux.test.mobile-listener"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                finish(.failure(POSIXError(.ETIMEDOUT)))
            }
        }
    }

    /// Blocking IPv4 connect; returns 0 on success or the connect errno.
    private static func tcpConnectErrno(host: String, port: UInt16) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return errno }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return EINVAL }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0 ? 0 : errno
    }

    private static func nonLoopbackIPv4Address() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(interfaces) }
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            defer { pointer = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let address = current.pointee.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}
