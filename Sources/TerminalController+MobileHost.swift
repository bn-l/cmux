// Extracted verbatim from the TerminalController class body at 637dab02c03^
// (upstream July snapshot), where the fork removed it in 7d4c316a6ab.
import AppKit
import CMUXMobileCore
import Foundation

extension TerminalController {
    // MARK: - Mobile Host V2 Methods

    @MainActor
    func mobileHostHandleRPC(_ request: MobileHostRPCRequest) async -> MobileHostRPCResult {
        // The mobile data-plane RPC speaks `MobileHostRPCRequest` /
        // `MobileHostRPCResult` and dispatches directly to the app-side
        // `v2Mobile*` bodies. It deliberately does NOT route through the v2
        // control-socket `ControlCommandCoordinator` (whose native result type is
        // `ControlCallResult`): doing so would force a
        // `MobileHostRPCRequest → ControlRequest → ControlCallResult →
        // MobileHostRPCResult` type round-trip with no behavior change. The v2
        // control socket shares the same bodies through `handleMobileHost`, so the
        // wire bytes stay identical across both entrypoints without a bridge here.
        let result: V2CallResult
        switch request.method {
        case "mobile.host.status":
            result = v2MobileHostStatus(params: request.params, includePrivateMetadata: false)
        case "mobile.attach_ticket.create":
            result = await v2MobileAttachTicketCreate(params: request.params)
        case "mobile.workspace.list", "workspace.list":
            result = v2MobileWorkspaceList(params: request.params)
        case "workspace.create":
            result = v2MobileWorkspaceCreate(params: request.params)
        case "mobile.terminal.create", "terminal.create":
            result = v2MobileTerminalCreate(params: request.params)
        case "mobile.terminal.input", "terminal.input":
            result = v2MobileTerminalInput(params: request.params)
        case "mobile.terminal.paste", "terminal.paste":
            result = v2MobileTerminalPaste(params: request.params)
        case "mobile.terminal.paste_image", "terminal.paste_image":
            result = v2MobileTerminalPasteImage(params: request.params)
        case "mobile.terminal.replay", "terminal.replay":
            result = v2MobileTerminalReplay(params: request.params)
        case "mobile.terminal.viewport", "terminal.viewport":
            result = v2MobileTerminalViewport(params: request.params)
        case "mobile.terminal.scroll", "terminal.scroll":
            result = v2MobileTerminalScroll(params: request.params)
        case "mobile.terminal.mouse", "terminal.mouse":
            result = v2MobileTerminalMouse(params: request.params)
        case "workspace.action":
            result = v2MobileWorkspaceAction(params: request.params)
        case "workspace.move":
            result = v2MobileWorkspaceMove(params: request.params)
        case "workspace.group.action":
            result = v2MobileWorkspaceGroupAction(params: request.params)
        case let method where method.hasPrefix("mobile.chat."):
            result = await v2MobileChatDispatch(method: method, params: request.params)
        case "workspace.close":
            result = v2MobileWorkspaceClose(params: request.params)
        case "workspace.group.collapse":
            result = v2MobileWorkspaceGroupSetCollapsed(params: request.params, isCollapsed: true)
        case "workspace.group.expand":
            result = v2MobileWorkspaceGroupSetCollapsed(params: request.params, isCollapsed: false)
        case "notification.dismiss":
            result = v2MobileNotificationDismiss(params: request.params)
        case "notification.reconcile":
            result = v2MobileNotificationReconcile(params: request.params)
        case "dogfood.feedback.submit":
            result = await v2MobileDogfoodFeedbackSubmit(params: request.params)
        default:
            result = .err(code: "method_not_found", message: "Unknown mobile method", data: [
                "method": request.method
            ])
        }
        return mobileHostResult(result)
    }

    /// Former privileged agent feedback sink (the Mac↔phone feedback loop).
    ///
    /// The local dogfood feedback bundle writer lived in the removed feedback
    /// package, so this fork no longer persists submissions. The
    /// `dogfood.feedback.submit` verb stays registered for mobile-plane protocol
    /// stability but now reports the sink as unavailable.
    func v2MobileDogfoodFeedbackSubmit(params: [String: Any]) async -> V2CallResult {
        .err(
            code: "unsupported",
            message: "Dogfood feedback sink was removed from this build",
            data: nil
        )
    }

    /// Publish a `terminal.set_font` event to connected iOS device(s) so the
    /// mirrored terminal live-zooms its font (the grid reflows automatically on
    /// the phone). Drives the same iOS apply path as a pinch/zoom step, just
    /// initiated from the Mac for automation (`cmux mobile set-font <size>`).
    ///
    /// Params: `{ "font_size": Number, optional "surface_id": String,
    /// optional "workspace_id": String }`. When `surface_id` is omitted the
    /// phone applies the size to every mounted surface. `nonisolated` because it
    /// only touches the Sendable connection registry via
    /// ``MobileHostService/emitEvent(topic:payload:)``.
    nonisolated func v2MobileTerminalSetFont(params: [String: Any]) -> V2CallResult {
        guard let fontSize = v2Double(params, "font_size") else {
            return .err(
                code: "invalid_params",
                message: "Missing or invalid font_size",
                data: nil
            )
        }
        guard fontSize.isFinite, fontSize > 0 else {
            return .err(
                code: "invalid_params",
                message: "font_size must be a positive number of points",
                data: ["font_size": fontSize]
            )
        }
        var payload: [String: Any] = ["font_size": fontSize]
        if let surfaceID = v2RawString(params, "surface_id") {
            payload["surface_id"] = surfaceID
        }
        if let workspaceID = v2RawString(params, "workspace_id") {
            payload["workspace_id"] = workspaceID
        }
        let hasSubscribers = MobileHostService.hasEventSubscribers(topic: "terminal.set_font")
        MobileHostService.emitEvent(topic: "terminal.set_font", payload: payload)
        return .ok([
            "ok": true,
            "font_size": fontSize,
            "delivered": hasSubscribers,
        ])
    }

    /// Mobile-gated wrapper over ``v2WorkspaceAction(params:)``.
    func v2MobileWorkspaceAction(params: [String: Any]) -> V2CallResult {
        let rawAction = v2RawString(params, "action")
        guard Self.mobileAllowsWorkspaceAction(rawAction) else {
            return .err(
                code: "method_not_found",
                message: "Unsupported workspace action for mobile",
                data: ["action": v2OrNull(rawAction)]
            )
        }
        // Reject a present-but-malformed workspace_id like the other mobile
        // handlers, then require it to actually be present and resolvable: this
        // is a mutating action, so it must target an explicit workspace and never
        // fall back to the Mac's currently selected workspace (which
        // v2WorkspaceAction would otherwise do for a missing workspace_id).
        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        guard v2UUID(params, "workspace_id") != nil else {
            return .err(code: "invalid_params", message: "Missing or invalid workspace_id", data: nil)
        }
        return v2WorkspaceAction(params: params)
    }
    private func mobileHostResult(_ result: V2CallResult) -> MobileHostRPCResult {
        switch result {
        case let .ok(payload):
            return .ok(payload)
        case let .err(code, message, data):
            let safeMessage = code == "internal_error" ? "Mobile host operation failed" : message
            let safeData = code == "internal_error" ? nil : data
            return .failure(MobileHostRPCError(code: code, message: safeMessage, data: safeData))
        }
    }
    func v2MobileHostStatus(
        params: [String: Any],
        includePrivateMetadata: Bool = true
    ) -> V2CallResult {
        let status = MobileHostService.shared.statusSnapshot()
        // Single source of truth shared with the mobile listener's public-status
        // paths, so the advertised capabilities can never drift. Includes
        // workspace.actions.v1 (the mobile-gated pin/unpin/rename handler), which
        // the iOS client uses to show or hide rename/pin.
        let capabilities = MobileHostService.mobileHostCapabilities
        guard includePrivateMetadata else {
            return .ok(MobileHostService.publicStatusPayload(
                routesPayload: status.routes.map(\.mobileHostJSONObject)
            ))
        }

        let tabManager = v2ResolveTabManager(params: params)
        let workspaceCount = tabManager?.tabs.count ?? 0

        return .ok([
            "mac_device_id": MobileHostIdentity.deviceID(),
            "mac_display_name": v2OrNull(MobileHostIdentity.displayName()),
            "host_service": status.payload,
            "workspace_count": workspaceCount,
            "terminal_fidelity": "render_grid",
            "capabilities": capabilities,
        ])
    }

    #if DEBUG
    #endif

    @MainActor
    func v2MobileAttachTicketCreate(params: [String: Any]) async -> V2CallResult {
        let ttl = TimeInterval(max(30, min(v2Int(params, "ttl_seconds") ?? 600, 3600)))
        let routeID = v2OptionalTrimmedRawString(params, "route_id")
            ?? v2OptionalTrimmedRawString(params, "routeID")
        let routeKind = v2OptionalTrimmedRawString(params, "route_kind")
            ?? v2OptionalTrimmedRawString(params, "routeKind")
        let scope = v2OptionalTrimmedRawString(params, "scope")
        // scope=mac mints a Mac-wide ticket that grants access to every
        // workspace on the host. Without this, the ticket gets pinned to
        // the workspace selected at QR-generation time, and tapping any
        // other workspace from the paired iPhone falls back to Stack
        // Auth verification, which is brittle on real-world networks.
        let isMacScope = scope?.lowercased() == "mac"

        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        if let error = mobileTerminalAliasValidationError(params: params) {
            return error
        }

        let resolvedWorkspaceID: String
        let resolvedTerminalID: String?
        if isMacScope {
            resolvedWorkspaceID = ""
            resolvedTerminalID = nil
        } else {
            guard let resolved = mobileResolveWorkspaceAndSurface(params: params, requireTerminal: false) else {
                return .err(code: "not_found", message: "Workspace not found", data: nil)
            }
            let terminalPanel: TerminalPanel?
            if let surfaceId = resolved.surfaceId {
                guard let panel = resolved.workspace.terminalPanel(for: surfaceId) else {
                    return .err(
                        code: "invalid_request",
                        message: "terminal_id does not reference a terminal",
                        data: nil
                    )
                }
                terminalPanel = panel
            } else {
                terminalPanel = nil
            }
            resolvedWorkspaceID = resolved.workspace.id.uuidString
            resolvedTerminalID = terminalPanel?.id.uuidString
        }

        do {
            let payload = try await MobileHostService.shared.createAttachTicket(
                workspaceID: resolvedWorkspaceID,
                terminalID: resolvedTerminalID,
                ttl: ttl,
                routeID: routeID,
                routeKind: routeKind
            )
            return .ok(payload)
        } catch MobileAttachTicketStoreError.noRoutes {
            return .err(
                code: "unavailable",
                message: "Mobile host routes are not available yet",
                data: nil
            )
        } catch MobileAttachTicketStoreError.routeUnavailable {
            var data: [String: Any] = [:]
            if let routeID {
                data["route_id"] = routeID
            }
            if let routeKind {
                data["route_kind"] = routeKind
            }
            return .err(
                code: "unavailable",
                message: "Requested mobile host route is not available",
                data: data.isEmpty ? nil : data
            )
        } catch {
            return .err(
                code: "internal_error",
                message: "Failed to create mobile attach ticket",
                data: ["error": String(describing: error)]
            )
        }
    }

    enum MobileTerminalAliasUUID {
        case missing
        case value(UUID)
        case invalid
        case conflict
    }

    func mobileTerminalAliasUUID(params: [String: Any]) -> MobileTerminalAliasUUID {
        var selected: UUID?
        var sawAlias = false
        for key in ["surface_id", "terminal_id", "tab_id"] {
            guard v2HasNonNullParam(params, key) else {
                continue
            }
            sawAlias = true
            guard let candidate = v2UUID(params, key) else {
                return .invalid
            }
            if let selected, selected != candidate {
                return .conflict
            }
            selected = selected ?? candidate
        }
        if let selected {
            return .value(selected)
        }
        return sawAlias ? .invalid : .missing
    }

    private func mobileTerminalAliasValidationError(params: [String: Any]) -> V2CallResult? {
        switch mobileTerminalAliasUUID(params: params) {
        case .missing, .value:
            return nil
        case .invalid:
            return .err(code: "invalid_params", message: "Missing or invalid terminal_id", data: nil)
        case .conflict:
            return .err(code: "invalid_params", message: "Conflicting terminal identifiers", data: nil)
        }
    }

    func mobileWorkspaceIDValidationError(params: [String: Any]) -> V2CallResult? {
        guard v2HasNonNullParam(params, "workspace_id"),
              v2UUID(params, "workspace_id") == nil else {
            return nil
        }
        return .err(code: "invalid_params", message: "Missing or invalid workspace_id", data: nil)
    }

    func clearAllMobileViewportReports(reason: String) {
        guard !mobileViewportReportsBySurfaceID.isEmpty || !mobileViewportGenerationsBySurfaceID.isEmpty || !mobileViewportReportCleanupTimersBySurfaceID.isEmpty else { return }

        for timer in mobileViewportReportCleanupTimersBySurfaceID.values {
            timer.cancel()
        }
        let surfaceIDs = Array(Set(mobileViewportReportsBySurfaceID.keys).union(mobileViewportGenerationsBySurfaceID.keys))
        mobileViewportReportsBySurfaceID.removeAll(); mobileViewportGenerationsBySurfaceID.removeAll()
        mobileViewportReportCleanupTimersBySurfaceID.removeAll()

        for surfaceID in surfaceIDs {
            terminalPanel(surfaceID: surfaceID)?.surface.clearMobileViewportLimit(reason: reason)
        }
    }

    #if DEBUG
    func debugResetMobileViewportReportsForTesting() {
        clearAllMobileViewportReports(reason: "mobile.viewport.testReset")
    }

    func debugSetMobileViewportReportForTesting(
        surfaceID: UUID,
        clientID: String,
        columns: Int,
        rows: Int,
        updatedAt: Date = Date()
    ) {
        var reports = mobileViewportReportsBySurfaceID[surfaceID] ?? [:]
        reports[clientID] = MobileViewportReport(
            columns: columns,
            rows: rows,
            updatedAt: updatedAt
        )
        mobileViewportReportsBySurfaceID[surfaceID] = reports
    }

    func debugMobileViewportReportClientIDsForTesting(surfaceID: UUID) -> Set<String>? {
        guard let reports = mobileViewportReportsBySurfaceID[surfaceID] else {
            return nil
        }
        return Set(reports.keys)
    }
    #endif

    private func terminalPanel(surfaceID: UUID) -> TerminalPanel? {
        guard let located = AppDelegate.shared?.locateSurface(surfaceId: surfaceID),
              let workspace = located.tabManager.tabs.first(where: { $0.id == located.workspaceId }) else {
            return nil
        }
        return workspace.terminalPanel(for: surfaceID)
    }

    // Restored: still used by the v1 close-workspace path (its v2
    // counterpart moved to ControlCommandCoordinator).
    private func workspaceCloseProtectedMessage() -> String {
        String(
            localized: "workspace.closeProtected.message",
            defaultValue: "Pinned workspaces can't be closed while pinned. Unpin the workspace first."
        )
    }

    func v2MobileTerminalCreate(params: [String: Any]) -> V2CallResult {
        guard let tabManager = v2ResolveTabManager(params: params) else {
            return .err(code: "unavailable", message: "Workspace context is unavailable", data: nil)
        }
        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        guard let workspace = v2ResolveWorkspace(params: params, tabManager: tabManager) else {
            return .err(code: "not_found", message: "Workspace not found", data: nil)
        }
        guard let paneId = workspace.bonsplitController.focusedPaneId ?? workspace.bonsplitController.allPaneIds.first else {
            return .err(code: "not_found", message: "Pane not found", data: nil)
        }
        guard let terminal = workspace.newTerminalSurface(
            inPane: paneId,
            focus: false,
            autoRefreshMetadata: false,
            preserveFocusWhenUnfocused: false,
            inheritWorkingDirectoryFallback: true,
            allowTextBoxFocusDefault: false
        ) else {
            return .err(code: "internal_error", message: "Failed to create terminal", data: nil)
        }
        // workspace.updated emit is handled by MobileWorkspaceListObserver.
        return v2MobileWorkspaceList(
            params: params,
            tabManager: tabManager,
            createdTerminalID: terminal.id.uuidString
        )
    }

    func v2MobileTerminalReplay(params: [String: Any]) -> V2CallResult {
        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        if let error = mobileTerminalAliasValidationError(params: params) {
            return error
        }
        guard let resolved = mobileResolveWorkspaceAndSurface(params: params, requireTerminal: true),
              let surfaceId = resolved.surfaceId,
              let terminalPanel = resolved.workspace.terminalPanel(for: surfaceId) else {
            #if DEBUG
            cmuxDebugLog("mobile.terminal.replay NOT_FOUND surface=\(v2RawString(params, "surface_id") ?? "nil")")
            #endif
            return .err(code: "not_found", message: "Terminal surface not found", data: nil)
        }
        let hasViewportReportFields = params["client_id"] != nil || params["viewport_columns"] != nil || params["viewport_rows"] != nil
        if hasViewportReportFields, v2String(params, "client_id") == nil || v2Int(params, "viewport_columns") == nil || v2Int(params, "viewport_rows") == nil {
            return .err(code: "invalid_params", message: "Invalid mobile viewport report", data: nil)
        }
        _ = applyMobileViewportReport(params: params, terminalPanel: terminalPanel, reason: "mobile.terminal.replay")
        let state = MobileTerminalByteTee.shared.replayState(surfaceID: surfaceId)
        let seq = state?.seq ?? 0
        let renderGrid = mobileTerminalRenderGridFrame(
            terminalPanel: terminalPanel,
            surfaceID: surfaceId,
            seq: seq
        )
        #if DEBUG
        cmuxDebugLog("mobile.terminal.replay surface=\(surfaceId.uuidString.prefix(8)) renderGrid=\(renderGrid != nil) seq=\(seq) hasState=\(state != nil)")
        #endif
        var payload: [String: Any] = [
            "workspace_id": resolved.workspace.id.uuidString,
            "surface_id": surfaceId.uuidString,
            "seq": seq,
        ]
        if let renderGrid,
           let renderGridObject = try? renderGrid.jsonObject() {
            payload["columns"] = renderGrid.columns
            payload["rows"] = renderGrid.rows
            payload["render_grid"] = renderGridObject
        } else {
            let snapshotData = readTerminalTextFromVTExportForSnapshot(
                terminalPanel: terminalPanel,
                bindingAction: "write_active_file:copy,vt",
                lineLimit: nil,
                normalizeLineEndings: false
            )?.data(using: .utf8) ?? Data()
            let data = state?.data ?? Data()
            if let surface = terminalPanel.surface.liveSurfaceForGhosttyAccess(reason: "mobileTerminalReplay") {
                let size = ghostty_surface_size(surface)
                payload["columns"] = max(Int(size.columns), 1)
                payload["rows"] = max(Int(size.rows), 1)
            }
            if !snapshotData.isEmpty {
                payload["snapshot_format"] = "ghostty.active.vt"
                payload["snapshot_data_b64"] = snapshotData.base64EncodedString()
            } else if !data.isEmpty {
                payload["data_b64"] = data.base64EncodedString()
            }
        }
        return .ok(payload)
    }

    /// Record (or clear) a paired device's reported terminal grid, recompute
    /// the smallest grid across all attached devices, cap this surface to it
    /// (drawing the macOS viewport border when the pane is larger), and return
    /// the resulting effective grid so the device can pin + letterbox its own
    /// render to match. This is the iOS/macOS half of the tmux-style shared
    /// resize: the smallest attached viewport wins and every device shows the
    /// same cols×rows with a clear border around the live area.
    func v2MobileTerminalViewport(params: [String: Any]) -> V2CallResult {
        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        if let error = mobileTerminalAliasValidationError(params: params) {
            return error
        }
        guard let resolved = mobileResolveWorkspaceAndSurface(params: params, requireTerminal: true),
              let surfaceId = resolved.surfaceId,
              let terminalPanel = resolved.workspace.terminalPanel(for: surfaceId) else {
            return .err(code: "not_found", message: "Terminal surface not found", data: nil)
        }

        let reportedGrid: (columns: Int, rows: Int)?
        let allowLiveSurfaceFallback: Bool
        if v2Bool(params, "clear") == true {
            if let clientID = v2String(params, "client_id") {
                reportedGrid = clearMobileViewportReport(
                    surfaceID: terminalPanel.id,
                    clientID: clientID, generation: v2Int(params, "viewport_generation").flatMap { $0 >= 0 ? UInt64($0) : nil }, requireGeneration: true,
                    reason: "mobile.terminal.viewport.clear"
                )
            } else {
                reportedGrid = nil
            }
            allowLiveSurfaceFallback = false
        } else {
            reportedGrid = applyMobileViewportReport(
                params: params,
                terminalPanel: terminalPanel,
                sticky: true,
                reason: "mobile.terminal.viewport"
            )
            allowLiveSurfaceFallback = true
        }

        var payload: [String: Any] = [
            "workspace_id": resolved.workspace.id.uuidString,
            "surface_id": surfaceId.uuidString,
        ]
        if let reportedGrid {
            payload["columns"] = reportedGrid.columns
            payload["rows"] = reportedGrid.rows
        } else if allowLiveSurfaceFallback,
                  let surface = terminalPanel.surface.liveSurfaceForGhosttyAccess(reason: "mobileTerminalViewport") {
            let size = ghostty_surface_size(surface)
            payload["columns"] = max(Int(size.columns), 1)
            payload["rows"] = max(Int(size.rows), 1)
        }
        return .ok(payload)
    }

    /// Forward a phone scroll gesture to the real surface so libghostty handles
    /// it per-mode (scrollback in the normal screen, mouse-wheel to the program
    /// in the alt screen). The producer already exports the live `vp_top`, so
    /// the resulting viewport mirrors back to the phone; nudge an emit since a
    /// pure scroll with no PTY output may not fire a render/tick on its own.
    func v2MobileTerminalScroll(params: [String: Any]) -> V2CallResult {
        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        if let error = mobileTerminalAliasValidationError(params: params) {
            return error
        }
        guard let resolved = mobileResolveWorkspaceAndSurface(params: params, requireTerminal: true),
              let surfaceId = resolved.surfaceId,
              let terminalPanel = resolved.workspace.terminalPanel(for: surfaceId) else {
            return .err(code: "not_found", message: "Terminal surface not found", data: nil)
        }
        let deltaLines = (params["delta_lines"] as? NSNumber)?.doubleValue ?? 0
        let col = (params["col"] as? NSNumber)?.intValue ?? 0
        let row = (params["row"] as? NSNumber)?.intValue ?? 0
        if deltaLines != 0 {
            terminalPanel.surface.mobileScroll(deltaLines: deltaLines, col: max(0, col), row: max(0, row))
            MobileTerminalRenderObserver.shared.noteTerminalBytes(surfaceID: terminalPanel.id)
        }
        return .ok(mobileTerminalScrollResponsePayload(
            workspaceID: resolved.workspace.id,
            terminalPanel: terminalPanel,
            surfaceID: surfaceId,
            params: params
        ))
    }

    func v2MobileTerminalMouse(params: [String: Any]) -> V2CallResult {
        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        if let error = mobileTerminalAliasValidationError(params: params) {
            return error
        }
        guard let resolved = mobileResolveWorkspaceAndSurface(params: params, requireTerminal: true),
              let surfaceId = resolved.surfaceId,
              let terminalPanel = resolved.workspace.terminalPanel(for: surfaceId) else {
            return .err(code: "not_found", message: "Terminal surface not found", data: nil)
        }
        let col = (params["col"] as? NSNumber)?.intValue ?? 0
        let row = (params["row"] as? NSNumber)?.intValue ?? 0
        terminalPanel.surface.mobileClick(col: max(0, col), row: max(0, row))
        MobileTerminalRenderObserver.shared.noteTerminalBytes(surfaceID: terminalPanel.id)
        return .ok([
            "workspace_id": resolved.workspace.id.uuidString,
            "surface_id": surfaceId.uuidString,
        ])
    }

    func v2MobileTerminalInput(params: [String: Any]) -> V2CallResult {
        guard let text = v2RawString(params, "text"), !text.isEmpty else {
            return .err(code: "invalid_params", message: "Missing text", data: nil)
        }
        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        if let error = mobileTerminalAliasValidationError(params: params) {
            return error
        }
        guard let resolved = mobileResolveWorkspaceAndSurface(params: params, requireTerminal: true),
              let surfaceId = resolved.surfaceId,
              let terminalPanel = resolved.workspace.terminalPanel(for: surfaceId) else {
            return .err(code: "not_found", message: "Terminal surface not found", data: nil)
        }

        _ = applyMobileViewportReport(params: params, terminalPanel: terminalPanel)

        #if DEBUG
        let sendStart = ProcessInfo.processInfo.systemUptime
        #endif
        let sendResult = terminalPanel.surface.sendInputResult(text)
        switch sendResult {
        case .sent:
            terminalPanel.surface.forceRefresh(reason: "mobileHost.terminalInput")
        case .queued:
            break
        case .inputQueueFull:
            return .err(code: "input_queue_full", message: Self.terminalInputQueueFullMessage, data: ["surface_id": surfaceId.uuidString])
        case .surfaceUnavailable:
            return .err(code: "surface_unavailable", message: Self.terminalSurfaceUnavailableMessage, data: ["surface_id": surfaceId.uuidString])
        case .processExited:
            return .err(code: "process_exited", message: Self.terminalProcessExitedMessage, data: ["surface_id": surfaceId.uuidString])
        }
        #if DEBUG
        let sendMs = (ProcessInfo.processInfo.systemUptime - sendStart) * 1000.0
        cmuxDebugLog(
            "mobile.terminal.input workspace=\(resolved.workspace.id.uuidString.prefix(8)) surface=\(surfaceId.uuidString.prefix(8)) queued=\(sendResult == .queued ? 1 : 0) chars=\(text.count) ms=\(String(format: "%.2f", sendMs))"
        )
        #endif
        var payload: [String: Any] = [
            "workspace_id": resolved.workspace.id.uuidString,
            "surface_id": terminalPanel.id.uuidString,
            "queued": sendResult == .queued,
        ]
        if let seq = MobileTerminalByteTee.shared.currentSequence(surfaceID: surfaceId) {
            payload["terminal_seq"] = seq
        }
        return .ok(payload)
    }

    /// Handle `terminal.paste_image`: a paired client (the iOS app) forwards an
    /// image it pasted as base64 bytes. We materialize it to a temp file on the
    /// Mac and inject the shell-escaped path as terminal input, exactly the way a
    /// local clipboard-image paste does, so the running TUI (e.g. Claude Code)
    /// attaches the image from the path.
    func v2MobileTerminalPasteImage(params: [String: Any]) -> V2CallResult {
        guard let base64 = v2RawString(params, "image_base64"),
              let imageData = Data(base64Encoded: base64), !imageData.isEmpty else {
            return .err(code: "invalid_params", message: "Missing or invalid image_base64", data: nil)
        }
        let format = v2RawString(params, "image_format") ?? "png"
        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        if let error = mobileTerminalAliasValidationError(params: params) {
            return error
        }
        guard let resolved = mobileResolveWorkspaceAndSurface(params: params, requireTerminal: true),
              let surfaceId = resolved.surfaceId,
              let terminalPanel = resolved.workspace.terminalPanel(for: surfaceId) else {
            return .err(code: "not_found", message: "Terminal surface not found", data: nil)
        }

        _ = applyMobileViewportReport(params: params, terminalPanel: terminalPanel)

        guard let escapedPath = GhosttyApp.terminalPasteboard.saveImageData(imageData, fileExtension: format) else {
            return .err(code: "invalid_params", message: "Image payload was empty or exceeded the size limit", data: nil)
        }

        let sendResult = terminalPanel.surface.sendInputResult(escapedPath)
        switch sendResult {
        case .sent:
            terminalPanel.surface.forceRefresh(reason: "mobileHost.terminalPasteImage")
        case .queued:
            break
        case .inputQueueFull:
            return .err(code: "input_queue_full", message: Self.terminalInputQueueFullMessage, data: ["surface_id": surfaceId.uuidString])
        case .surfaceUnavailable:
            return .err(code: "surface_unavailable", message: Self.terminalSurfaceUnavailableMessage, data: ["surface_id": surfaceId.uuidString])
        case .processExited:
            return .err(code: "process_exited", message: Self.terminalProcessExitedMessage, data: ["surface_id": surfaceId.uuidString])
        }
        #if DEBUG
        cmuxDebugLog(
            "mobile.terminal.paste_image workspace=\(resolved.workspace.id.uuidString.prefix(8)) surface=\(surfaceId.uuidString.prefix(8)) bytes=\(imageData.count) format=\(format)"
        )
        #endif
        return .ok([
            "workspace_id": resolved.workspace.id.uuidString,
            "surface_id": terminalPanel.id.uuidString,
            "queued": sendResult == .queued,
        ])
    }

    /// Deliver a composed block from the mobile composer as a bracketed paste
    /// followed by an optional single submit key.
    ///
    /// This mirrors the macOS TextBox composer dispatch
    /// (`[.pasteText(payload), .namedKey(submitKey)]`): the text goes through
    /// `sendText` (libghostty `ghostty_surface_text`), which bracketed-pastes it
    /// (`ESC[200~ … ESC[201~` when DECSET 2004 is active) so the agent's line
    /// editor inserts the whole, possibly multi-line, block as literal text
    /// instead of treating every interior newline as a submit. A single named
    /// submit key then commits it once. The `terminal.input` path is wrong for a
    /// composed block: `parsedSocketInputEvents` rewrites every `\n`/`\r` to a
    /// raw CR, so an N-line message fragments into N submissions.
    ///
    /// `submit_key` is optional: `return`/`enter` (default) or `ctrl+enter`
    /// submit; `none` pastes without submitting so the composer can keep editing.
    func v2MobileTerminalPaste(params: [String: Any]) -> V2CallResult {
        guard let text = v2RawString(params, "text"), !text.isEmpty else {
            return .err(code: "invalid_params", message: "Missing text", data: nil)
        }
        // Resolve the optional submit key up front so an unsupported value fails
        // before any text is pasted (no partial application). The phone sends
        // `return` as the default submit *intent*; the agent-aware upgrade to
        // `ctrl+enter` happens below once the surface (and its agent context) is
        // resolved, because only the Mac knows which agent is running.
        let submitKeyRaw = (v2String(params, "submit_key") ?? "return").lowercased()
        var submitKeyName: String?
        var submitKeyWasReturnIntent = false
        switch submitKeyRaw {
        case "", "return", "enter":
            submitKeyName = "return"
            submitKeyWasReturnIntent = true
        case "ctrl+enter":
            submitKeyName = "ctrl+enter"
        case "none":
            submitKeyName = nil
        default:
            return .err(code: "invalid_params", message: "Unsupported submit_key", data: ["submit_key": submitKeyRaw])
        }
        if let error = mobileWorkspaceIDValidationError(params: params) {
            return error
        }
        if let error = mobileTerminalAliasValidationError(params: params) {
            return error
        }
        guard let resolved = mobileResolveWorkspaceAndSurface(params: params, requireTerminal: true),
              let surfaceId = resolved.surfaceId,
              let terminalPanel = resolved.workspace.terminalPanel(for: surfaceId) else {
            return .err(code: "not_found", message: "Terminal surface not found", data: nil)
        }

        // Mirror the macOS TextBox composer's submit-key selection
        // (`TextBoxInput.dispatchEvents`): Claude Code needs `ctrl+enter` to
        // submit a multi-line block, while plain `return` submits a newline mid
        // prompt. The phone cannot know the running agent, so it always asks for
        // `return`; upgrade that intent here when the surface is Claude and the
        // composed text spans multiple lines. Explicit `ctrl+enter`/`none` from
        // the client are honored as-is.
        if submitKeyWasReturnIntent,
           text.contains("\n") || text.contains("\r"),
           TextBoxAgentDetection.isClaudeCode(
               context: WorkspaceContentView.terminalAgentContext(panel: terminalPanel, workspace: resolved.workspace)
           ) {
            submitKeyName = "ctrl+enter"
        }

        _ = applyMobileViewportReport(params: params, terminalPanel: terminalPanel)

        // Send through the TerminalPanel explicit-input wrappers (not the raw
        // surface): they run `resumeForExplicitInputIfNeeded()` first, waking a
        // hibernated agent terminal the same way local typing does, so a mobile
        // composer submit cannot write into a cold surface.
        guard terminalPanel.sendText(text) else {
            return .err(code: "surface_unavailable", message: Self.terminalSurfaceUnavailableMessage, data: ["surface_id": surfaceId.uuidString])
        }

        // The paste text is already accepted by the surface above. From here on a
        // submit-key failure must NOT surface as an RPC error: the client treats
        // any error as "nothing was sent" and keeps the composer draft, so a
        // retry would paste the whole block a second time. Report partial
        // success instead — `submitted: false` plus `submit_error` — so the
        // client clears the draft (the text is sitting at the prompt) and can
        // tell the user the submit keypress is still needed.
        var submitted = false
        var submitError: String?
        if let submitKeyName {
            let keyResult = terminalPanel.sendNamedKeyResult(submitKeyName)
            if keyResult.accepted {
                submitted = true
            } else {
                switch keyResult {
                case .inputQueueFull:
                    submitError = "input_queue_full"
                case .surfaceUnavailable:
                    submitError = "surface_unavailable"
                case .processExited:
                    submitError = "process_exited"
                case .unknownKey, .sent, .queued:
                    // .sent / .queued are accepted results and unreachable in this
                    // else-branch; grouped here only to keep the switch exhaustive.
                    submitError = "unknown_key"
                }
            }
        }

        terminalPanel.surface.forceRefresh(reason: "mobileHost.terminalPaste")

        #if DEBUG
        cmuxDebugLog(
            "mobile.terminal.paste workspace=\(resolved.workspace.id.uuidString.prefix(8)) surface=\(surfaceId.uuidString.prefix(8)) chars=\(text.count) submitted=\(submitted ? 1 : 0)"
        )
        #endif

        var payload: [String: Any] = [
            "workspace_id": resolved.workspace.id.uuidString,
            "surface_id": terminalPanel.id.uuidString,
            "submitted": submitted,
        ]
        if let submitError {
            payload["submit_error"] = submitError
        }
        if let seq = MobileTerminalByteTee.shared.currentSequence(surfaceID: surfaceId) {
            payload["terminal_seq"] = seq
        }
        return .ok(payload)
    }

    private func applyMobileViewportReport(
        params: [String: Any],
        terminalPanel: TerminalPanel,
        sticky: Bool = false,
        reason: String = "mobile.terminal.input"
    ) -> (columns: Int, rows: Int)? {
        guard let clientID = v2String(params, "client_id"),
              let rawColumns = v2Int(params, "viewport_columns"),
              let rawRows = v2Int(params, "viewport_rows") else {
            return nil
        }
        let columns = min(max(rawColumns, 20), 300)
        let rows = min(max(rawRows, 5), 120); let generation = v2Int(params, "viewport_generation").flatMap { $0 >= 0 ? UInt64($0) : nil }
        let now = Date()
        var reports = mobileViewportReportsBySurfaceID[terminalPanel.id] ?? [:]
        reports = reports.filter { _, report in
            report.sticky || now.timeIntervalSince(report.updatedAt) <= Self.mobileViewportReportTTL
        }
        // The generation fence orders only the dedicated viewport reports
        // (which carry viewport_generation) against each other and against
        // generation-carrying clears. Generationless piggybacks from
        // terminal.input / terminal.paste / scroll / mobile.terminal.replay
        // stay accepted: they ride live requests, so their dimensions are
        // current by construction, and they remain the recovery path when a
        // dedicated report fails or exhausts its retries. The separate fence
        // map survives their overwrites, so a later stale dedicated report is
        // still rejected.
        if let generation {
            if let existingGeneration = reports[clientID]?.generation
                ?? mobileViewportGenerationsBySurfaceID[terminalPanel.id]?[clientID],
               existingGeneration > generation { return nil }
            mobileViewportGenerationsBySurfaceID[terminalPanel.id, default: [:]][clientID] = generation
        } else if reports[clientID] == nil,
                  mobileViewportGenerationsBySurfaceID[terminalPanel.id]?[clientID] != nil {
            // A generation-carrying clear tombstoned this client (fence entry
            // recorded, report removed) and no newer dedicated report has
            // re-pinned it, so a generationless report arriving now was sent
            // before the detach. Reject it: a detached device must not
            // resurrect its viewport pin. Attached clients keep a sticky
            // dedicated report, so their piggyback recovery path is
            // unaffected.
            return nil
        } else if reports[clientID]?.generation != nil {
            // A generationless report cannot supersede a generation-carrying
            // pin: modern clients attach generations to every dims-carrying
            // request once a dedicated report exists, so a generationless
            // arrival here is a stale pre-fence report (for example cached
            // dimensions surviving a reconnect) that must not overwrite newer
            // geometry. Legacy clients never record a generation, so their
            // reports keep replacing each other freely.
            return nil
        }
        let reportIsSticky = sticky || (reports[clientID]?.sticky ?? false)
        reports[clientID] = MobileViewportReport(
            columns: columns,
            rows: rows,
            updatedAt: now, generation: generation,
            sticky: reportIsSticky
        )
        mobileViewportReportsBySurfaceID[terminalPanel.id] = reports
        scheduleMobileViewportReportCleanup(surfaceID: terminalPanel.id, reports: reports)

        guard let minColumns = reports.values.map(\.columns).min(),
              let minRows = reports.values.map(\.rows).min() else {
            return nil
        }
        return terminalPanel.surface.applyMobileViewportLimit(
            columns: minColumns,
            rows: minRows,
            reason: reason
        )
    }

    /// Remove a single client's viewport report for a surface (dedicated
    /// `mobile.terminal.viewport` clear, or a disconnect), then recompute the
    /// remaining min and re-apply or clear the surface's viewport limit so the
    /// macOS border reflects only the devices still attached.
    private func clearMobileViewportReport(
        surfaceID: UUID,
        clientID: String, generation: UInt64? = nil, requireGeneration: Bool = false,
        reason: String
    ) -> (columns: Int, rows: Int)? {
        if requireGeneration, let generation { if let existingGeneration = mobileViewportReportsBySurfaceID[surfaceID]?[clientID]?.generation ?? mobileViewportGenerationsBySurfaceID[surfaceID]?[clientID], existingGeneration > generation { return nil }; mobileViewportGenerationsBySurfaceID[surfaceID, default: [:]][clientID] = generation }
        else if requireGeneration, (mobileViewportReportsBySurfaceID[surfaceID]?[clientID]?.generation ?? mobileViewportGenerationsBySurfaceID[surfaceID]?[clientID]) != nil { return nil }
        else if var generations = mobileViewportGenerationsBySurfaceID[surfaceID] { generations.removeValue(forKey: clientID); mobileViewportGenerationsBySurfaceID[surfaceID] = generations.isEmpty ? nil : generations }
        guard var reports = mobileViewportReportsBySurfaceID[surfaceID], reports[clientID] != nil else { return nil }
        reports.removeValue(forKey: clientID)
        if reports.isEmpty {
            mobileViewportReportsBySurfaceID[surfaceID] = nil
            mobileViewportReportCleanupTimersBySurfaceID[surfaceID]?.cancel()
            mobileViewportReportCleanupTimersBySurfaceID[surfaceID] = nil
            terminalPanel(surfaceID: surfaceID)?.surface.clearMobileViewportLimit(reason: reason)
            return nil
        }
        mobileViewportReportsBySurfaceID[surfaceID] = reports
        scheduleMobileViewportReportCleanup(surfaceID: surfaceID, reports: reports)
        if let minColumns = reports.values.map(\.columns).min(),
           let minRows = reports.values.map(\.rows).min() {
            return terminalPanel(surfaceID: surfaceID)?.surface.applyMobileViewportLimit(
                columns: minColumns,
                rows: minRows,
                reason: reason
            )
        }
        return nil
    }

    /// Drop every viewport report owned by the given client IDs across all
    /// surfaces. Called when a mobile connection closes so a disconnected
    /// device stops pinning the grid even though it never sent an explicit
    /// clear. Sticky reports rely on this signal instead of the TTL.
    func clearMobileViewportReports(clientIDs: Set<String>, reason: String) {
        guard !clientIDs.isEmpty else { return }
        for surfaceID in Set(mobileViewportReportsBySurfaceID.keys).union(mobileViewportGenerationsBySurfaceID.keys) {
            for clientID in clientIDs {
                _ = clearMobileViewportReport(surfaceID: surfaceID, clientID: clientID, reason: reason)
            }
        }
    }

    private func scheduleMobileViewportReportCleanup(
        surfaceID: UUID,
        reports: [String: MobileViewportReport]
    ) {
        mobileViewportReportCleanupTimersBySurfaceID[surfaceID]?.cancel()
        // Sticky reports live for the connection lifetime, so they never drive
        // a TTL timer; only non-sticky (input-piggyback) reports expire.
        guard let nextExpiry = reports.values
            .filter({ !$0.sticky })
            .map({ $0.updatedAt.addingTimeInterval(Self.mobileViewportReportTTL) })
            .min() else {
            mobileViewportReportCleanupTimersBySurfaceID[surfaceID] = nil
            return
        }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        let millisecondsUntilExpiry = max(1, Int((nextExpiry.timeIntervalSinceNow + 1) * 1000))
        timer.schedule(deadline: .now() + .milliseconds(millisecondsUntilExpiry))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.pruneMobileViewportReports(surfaceID: surfaceID, reason: "mobile.viewport.reportsExpired")
            }
        }
        mobileViewportReportCleanupTimersBySurfaceID[surfaceID] = timer
        timer.resume()
    }

    private func pruneMobileViewportReports(surfaceID: UUID, reason: String) {
        let now = Date()
        guard var reports = mobileViewportReportsBySurfaceID[surfaceID] else {
            mobileViewportReportCleanupTimersBySurfaceID[surfaceID]?.cancel()
            mobileViewportReportCleanupTimersBySurfaceID[surfaceID] = nil
            return
        }

        reports = reports.filter { _, report in
            report.sticky || now.timeIntervalSince(report.updatedAt) <= Self.mobileViewportReportTTL
        }

        guard !reports.isEmpty else {
            mobileViewportReportsBySurfaceID[surfaceID] = nil
            mobileViewportReportCleanupTimersBySurfaceID[surfaceID]?.cancel()
            mobileViewportReportCleanupTimersBySurfaceID[surfaceID] = nil
            terminalPanel(surfaceID: surfaceID)?.surface.clearMobileViewportLimit(reason: reason)
            return
        }

        mobileViewportReportsBySurfaceID[surfaceID] = reports
        if let minColumns = reports.values.map(\.columns).min(),
           let minRows = reports.values.map(\.rows).min() {
            _ = terminalPanel(surfaceID: surfaceID)?.surface.applyMobileViewportLimit(
                columns: minColumns,
                rows: minRows,
                reason: reason
            )
        }
        scheduleMobileViewportReportCleanup(surfaceID: surfaceID, reports: reports)
    }

    func mobileResolveWorkspaceAndSurface(
        params: [String: Any],
        requireTerminal: Bool
    ) -> (tabManager: TabManager, workspace: Workspace, surfaceId: UUID?)? {
        guard let tabManager = v2ResolveTabManager(params: params),
              let workspace = v2ResolveWorkspace(params: params, tabManager: tabManager) else {
            return nil
        }

        let requestedSurfaceId = v2UUID(params, "surface_id")
            ?? v2UUID(params, "terminal_id")
            ?? v2UUID(params, "tab_id")

        let surfaceId: UUID?
        if let requestedSurfaceId {
            guard workspace.panels[requestedSurfaceId] != nil else {
                return nil
            }
            surfaceId = requestedSurfaceId
        } else if requireTerminal {
            surfaceId = workspace.focusedTerminalPanel?.id
                ?? mobileTerminalPanels(in: workspace).first?.id
        } else {
            surfaceId = nil
        }

        // A session-restored / never-foregrounded terminal has its libghostty
        // surface created lazily — today only on the first keystroke (via the
        // input path's `requestBackgroundSurfaceStartIfNeeded`). The mobile
        // render-grid producer only reads a *live* surface, so such a terminal
        // shows blank on the phone until the user types. When a mobile client
        // resolves a terminal to read or drive, materialize the surface
        // headlessly so attaching alone loads it. Idempotent and a no-op once
        // the surface exists.
        if requireTerminal,
           let surfaceId,
           let panel = workspace.terminalPanel(for: surfaceId) {
            panel.surface.requestBackgroundSurfaceStartIfNeeded()
        }

        return (tabManager, workspace, surfaceId)
    }

    func mobileTerminalPanels(in workspace: Workspace) -> [TerminalPanel] {
        // Use the workspace's spatial (left-to-right, top-to-bottom) panel order
        // so the phone's terminal dropdown matches the on-screen bonsplit layout,
        // rather than focused-first/UUID order. `is_focused` in the payload still
        // tells the phone which terminal is active.
        orderedPanels(in: workspace).compactMap { $0 as? TerminalPanel }
    }

    func mobileNonEmpty(_ raw: String?) -> String? {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

}
