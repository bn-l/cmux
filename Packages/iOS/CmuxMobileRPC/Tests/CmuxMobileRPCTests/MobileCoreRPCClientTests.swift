import CMUXMobileCore
import CmuxMobileShellModel
import Foundation
import Testing
@testable import CmuxMobileRPC

@Suite struct MobileCoreRPCClientTests {
    @Test func cancelledQueuedRPCIsNotWrittenAfterEarlierSendCompletes() async throws {
        let transport = QueuedCancellationProbeTransport()
        let route = try hostPortRoute(kind: .debugLoopback, host: "127.0.0.1", port: 59123)
        let runtime = TestMobileSyncRuntime(
            transportFactory: QueuedCancellationProbeTransportFactory(transport: transport),
            rpcRequestTimeoutNanoseconds: 60 * 1_000_000_000
        )
        let ticket = try CmxAttachTicket(
            workspaceID: "workspace-main",
            terminalID: "terminal-main",
            macDeviceID: "test-mac",
            macDisplayName: "Test Mac",
            routes: [route],
            expiresAt: Date().addingTimeInterval(60),
            authToken: "ticket-secret"
        )
        // A transport queue/cancellation test: the scripted transport does not
        // speak the pairing handshake, so connections skip it here
        // (MobileCoreRPCPairingHandshakeTests covers the handshake itself).
        let client = MobileCoreRPCClient(
            runtime: runtime,
            route: route,
            ticket: ticket,
            connectionAuthentication: .custom { _ in }
        )
        let firstRequest = try MobileCoreRPCClient.requestData(
            method: "terminal.input",
            params: [
                "workspace_id": "workspace-main",
                "terminal_id": "terminal-main",
                "text": "first",
            ],
            id: "first-input"
        )
        let queuedRequest = try MobileCoreRPCClient.requestData(
            method: "workspace.create",
            params: ["title": "queued-workspace"],
            id: "queued-create"
        )

        let firstTask = Task {
            try await client.sendRequest(firstRequest)
        }
        let firstSent = try await transport.waitForSentRequestCount(1)
        #expect(firstSent.map(\.method) == ["terminal.input"])

        let queuedTask = Task {
            try await client.sendRequest(queuedRequest)
        }
        // Wait until the queued request has actually reached the session's writer
        // gate (registered in the write queue) before cancelling. The first
        // request was already drained into the blocked `transport.send`, so the
        // only outstanding queued entry is this one. Spinning a fixed number of
        // `Task.yield()`s is a race: under scheduler load the queued task's
        // await-chain may not have reached the gate yet, so cancellation would
        // fire before `session.send` registers it and the cancelled-while-queued
        // invariant would never be exercised (false pass).
        // Observe the session's writer-queue state directly through @testable
        // import (no debug/test hook in production source). A request lands in
        // `queuedRequestIDs` once its `send` reaches the serialization gate.
        var queuedReachedGate = false
        for _ in 0..<1000 {
            if await client.session.queuedRequestIDs.count >= 1 {
                queuedReachedGate = true
                break
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(queuedReachedGate)
        queuedTask.cancel()
        do {
            _ = try await queuedTask.value
            Issue.record("Expected queued RPC cancellation to throw")
        } catch is CancellationError {
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
        #expect(!(await transport.closed()))

        await transport.releaseFirstSend()
        for _ in 0..<100 {
            if try await transport.sentRequests().count > 1 {
                break
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }

        let sent = try await transport.sentRequests()
        #expect(sent.map(\.method) == ["terminal.input"])
        firstTask.cancel()
        _ = try? await firstTask.value
    }

    @Test func workspaceListResponseDecodesSnakeCaseWireShape() throws {
        let json = Data("""
        {
          "workspaces": [
            {
              "id": "ws-1",
              "window_id": "window-1",
              "title": "cmux",
              "current_directory": "/Users/test/project",
              "is_selected": true,
              "terminals": [
                {
                  "id": "t-1",
                  "title": "Build",
                  "current_directory": "/Users/test/project",
                  "is_focused": true,
                  "is_ready": true
                }
              ]
            }
          ],
          "created_workspace_id": "ws-1",
          "created_terminal_id": "t-1"
        }
        """.utf8)

        let response = try MobileSyncWorkspaceListResponse.decode(json)
        #expect(response.workspaces.count == 1)
        #expect(response.createdWorkspaceID == "ws-1")
        #expect(response.createdTerminalID == "t-1")
        let workspace = try #require(response.workspaces.first)
        #expect(workspace.windowID == "window-1")
        #expect(workspace.isSelected)
        #expect(workspace.terminals.first?.isFocused == true)
        #expect(workspace.terminals.first?.isReady == true)
        let mapped = MobileWorkspacePreview(remote: workspace)
        #expect(mapped.windowID == "window-1")
    }

    /// The Mac emits an optional per-workspace `preview` + `preview_at` (latest
    /// notification text + epoch seconds) for the iMessage-style row preview.
    /// Both must decode when present and stay `nil` when an older Mac omits them.
    @Test func workspaceListResponseDecodesOptionalActivityPreview() throws {
        let json = Data("""
        {
          "workspaces": [
            {
              "id": "ws-1",
              "title": "cmux",
              "is_selected": true,
              "preview": "Build finished in 12s",
              "preview_at": 1765000000.5,
              "terminals": []
            },
            {
              "id": "ws-2",
              "title": "older-mac",
              "is_selected": false,
              "terminals": []
            }
          ]
        }
        """.utf8)

        let response = try MobileSyncWorkspaceListResponse.decode(json)
        #expect(response.workspaces.count == 2)
        let withPreview = try #require(response.workspaces.first)
        #expect(withPreview.preview == "Build finished in 12s")
        #expect(withPreview.previewAt == 1765000000.5)
        let withoutPreview = try #require(response.workspaces.last)
        #expect(withoutPreview.preview == nil)
        #expect(withoutPreview.previewAt == nil)
    }

    /// The Mac stamps `last_activity_at` on every workspace (falling back to
    /// creation time when there is no notification) and emits `has_unread` for
    /// the row's unread dot. Both must decode when present and degrade safely
    /// (nil timestamp, read state) when an older Mac omits them.
    @Test func workspaceListResponseDecodesLastActivityAndUnread() throws {
        let json = Data("""
        {
          "workspaces": [
            {
              "id": "ws-1",
              "title": "cmux",
              "is_selected": true,
              "last_activity_at": 1765000100.25,
              "has_unread": true,
              "terminals": []
            },
            {
              "id": "ws-2",
              "title": "older-mac",
              "is_selected": false,
              "terminals": []
            }
          ]
        }
        """.utf8)

        let response = try MobileSyncWorkspaceListResponse.decode(json)
        let stamped = try #require(response.workspaces.first)
        #expect(stamped.lastActivityAt == 1765000100.25)
        #expect(stamped.hasUnread == true)
        let olderMac = try #require(response.workspaces.last)
        #expect(olderMac.lastActivityAt == nil)
        #expect(olderMac.hasUnread == nil)

        // The mapped model treats a missing unread flag as read and carries the
        // optional timestamp through for the row's relative time.
        let mappedStamped = MobileWorkspacePreview(remote: stamped)
        #expect(mappedStamped.hasUnread)
        #expect(mappedStamped.lastActivityAt == Date(timeIntervalSince1970: 1765000100.25))
        let mappedOlder = MobileWorkspacePreview(remote: olderMac)
        #expect(!mappedOlder.hasUnread)
        #expect(mappedOlder.lastActivityAt == nil)
    }

    @Test func workspaceMoveRequestEncodesGroupAndBeforeWorkspace() throws {
        let data = try MobileCoreRPCClient.requestData(
            method: "workspace.move",
            params: [
                "workspace_id": "workspace-dragged",
                "group_id": "group-target",
                "before_workspace_id": "workspace-before",
                "client_id": "client-1",
            ],
            id: "move-request"
        )
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        #expect(request["id"] as? String == "move-request")
        #expect(request["method"] as? String == "workspace.move")
        #expect(params["workspace_id"] as? String == "workspace-dragged")
        #expect(params["group_id"] as? String == "group-target")
        #expect(params["before_workspace_id"] as? String == "workspace-before")
        #expect(params["client_id"] as? String == "client-1")
    }

    @Test func workspaceCreateRequestEncodesGroupID() throws {
        let data = try MobileCoreRPCClient.requestData(
            method: "workspace.create",
            params: [
                "group_id": "group-target",
            ],
            id: "create-request"
        )
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        #expect(request["id"] as? String == "create-request")
        #expect(request["method"] as? String == "workspace.create")
        #expect(params["group_id"] as? String == "group-target")
    }

    @Test func workspaceGroupActionRequestEncodesActionAndTitle() throws {
        let data = try MobileCoreRPCClient.requestData(
            method: "workspace.group.action",
            params: [
                "group_id": "group-target",
                "action": "rename",
                "title": "Project Alpha",
            ],
            id: "group-action-request"
        )
        let request = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let params = try #require(request["params"] as? [String: Any])
        #expect(request["id"] as? String == "group-action-request")
        #expect(request["method"] as? String == "workspace.group.action")
        #expect(params["group_id"] as? String == "group-target")
        #expect(params["action"] as? String == "rename")
        #expect(params["title"] as? String == "Project Alpha")
    }

    @Test func attachTicketInputDecodesAttachURL() throws {
        let route = try CmxAttachRoute(
            id: "tailscale",
            kind: .tailscale,
            endpoint: .hostPort(host: "100.64.0.5", port: 8443)
        )
        let ticket = try CmxAttachTicket(
            workspaceID: "workspace-main",
            terminalID: nil,
            macDeviceID: "mac-1",
            macDisplayName: "Mac",
            routes: [route],
            expiresAt: Date().addingTimeInterval(600),
            authToken: "tok"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(ticket).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = "cmux-ios://attach?v=\(ticket.version)&payload=\(payload)"

        let decoded = try CmxAttachTicketInput.decode(url)
        #expect(decoded.macDeviceID == "mac-1")
        #expect(decoded.routes.first?.kind == .tailscale)
    }

}
