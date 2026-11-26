import CmuxCore
import Darwin
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite(.serialized)
struct SSHStartupManualReconnectTests {
    @MainActor
    @Test func reconnectRejectsUnendedTerminalSurfaceId() throws {
        let workspace = Workspace()
        let initialPanelId = try #require(workspace.focusedTerminalPanel?.id)
        let configuration = WorkspaceRemoteConfiguration(
            destination: "cmux-macmini",
            port: nil,
            identityFile: nil,
            sshOptions: [],
            localProxyPort: nil,
            relayPort: 64007,
            relayID: String(repeating: "a", count: 16),
            relayToken: String(repeating: "b", count: 64),
            localSocketPath: "/tmp/cmux-debug-test.sock",
            terminalStartupCommand: "ssh cmux-macmini"
        )
        workspace.configureRemoteConnection(configuration, autoConnect: false)
        workspace.applyRemoteConnectionStateUpdate(
            .connected,
            detail: "Connected to cmux-macmini via shared local proxy 127.0.0.1:64007",
            target: "cmux-macmini"
        )

        let unrelatedPanel = TerminalPanel(workspaceId: workspace.id)
        workspace.panels[unrelatedPanel.id] = unrelatedPanel

        #expect(workspace.isRemoteTerminalSurface(initialPanelId))
        #expect(!workspace.isRemoteTerminalSurface(unrelatedPanel.id))
        let sessionCountBefore = workspace.activeRemoteTerminalSessionCount

        workspace.reconnectRemoteConnection(surfaceId: unrelatedPanel.id)

        #expect(workspace.activeRemoteTerminalSessionCount == sessionCountBefore)
        #expect(!workspace.isRemoteTerminalSurface(unrelatedPanel.id))
        #expect(workspace.remoteConnectionState == .connected)
    }

    @MainActor
    @Test func reconnectKeepsConnectedWorkspaceForEndedPaneRetry() {
        let workspace = Workspace()
        let configuration = Self.makeRemoteConfiguration()
        workspace.configureRemoteConnection(configuration, autoConnect: false)
        workspace.applyRemoteConnectionStateUpdate(
            .connected,
            detail: "Connected to cmux-macmini via shared local proxy 127.0.0.1:64007",
            target: "cmux-macmini"
        )

        let panel = TerminalPanel(workspaceId: workspace.id)
        workspace.panels[panel.id] = panel
        workspace.pendingRemoteTerminalChildExitSurfaceIds.insert(panel.id)

        #expect(!workspace.isRemoteTerminalSurface(panel.id))
        #expect(workspace.remoteConnectionState == .connected)

        workspace.reconnectRemoteConnection(surfaceId: panel.id)

        #expect(workspace.isRemoteTerminalSurface(panel.id))
        #expect(!workspace.pendingRemoteTerminalChildExitSurfaceIds.contains(panel.id))
        #expect(workspace.remoteConnectionState == .connected)
    }

    @MainActor
    @Test func reconnectDefersToInFlightReconnectForEndedPaneRetry() {
        let workspace = Workspace()
        let configuration = Self.makeRemoteConfiguration()
        workspace.configureRemoteConnection(configuration, autoConnect: false)
        workspace.applyRemoteConnectionStateUpdate(
            .reconnecting,
            detail: "Reconnecting to cmux-macmini via shared local proxy 127.0.0.1:64007",
            target: "cmux-macmini"
        )

        let panel = TerminalPanel(workspaceId: workspace.id)
        workspace.panels[panel.id] = panel
        workspace.pendingRemoteTerminalChildExitSurfaceIds.insert(panel.id)

        #expect(!workspace.isRemoteTerminalSurface(panel.id))
        #expect(workspace.remoteConnectionState == .reconnecting)

        workspace.reconnectRemoteConnection(surfaceId: panel.id)

        #expect(workspace.isRemoteTerminalSurface(panel.id))
        #expect(!workspace.pendingRemoteTerminalChildExitSurfaceIds.contains(panel.id))
        #expect(workspace.remoteConnectionState == .reconnecting)
    }

    private static func makeRemoteConfiguration() -> WorkspaceRemoteConfiguration {
        WorkspaceRemoteConfiguration(
            destination: "cmux-macmini",
            port: nil,
            identityFile: nil,
            sshOptions: [],
            localProxyPort: nil,
            relayPort: 64007,
            relayID: String(repeating: "a", count: 16),
            relayToken: String(repeating: "b", count: 64),
            localSocketPath: "/tmp/cmux-debug-test.sock",
            terminalStartupCommand: "ssh cmux-macmini"
        )
    }

    static func makeSocketPath(_ name: String) -> String {
        let shortID = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)
        return "/tmp/cli-\(name.prefix(3))-\(shortID).sock"
    }

    static func bindUnixSocket(at path: String) throws -> Int32 {
        unlink(path)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw testError("failed to create unix socket")
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxPathLength = MemoryLayout.size(ofValue: addr.sun_path)
        let utf8 = Array(path.utf8)
        guard utf8.count < maxPathLength else {
            Darwin.close(fd)
            throw testError("socket path too long")
        }
        _ = withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: maxPathLength) { buffer in
                for index in 0..<utf8.count {
                    buffer[index] = CChar(bitPattern: utf8[index])
                }
                buffer[utf8.count] = 0
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                Darwin.bind(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(fd, 1) == 0 else {
            Darwin.close(fd)
            throw testError("failed to bind unix socket")
        }
        return fd
    }

    private static func testError(_ message: String) -> NSError {
        NSError(domain: "cmux.tests", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
