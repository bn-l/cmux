#if DEBUG
import Foundation
import WebKit

/// The answer to one script run in a Markdown viewer, handed from the main
/// actor to the waiting socket worker. The semaphore orders the writes before
/// the read.
private final class MarkdownEvalOutcome: @unchecked Sendable {
    var json: String?
    var error: String?
    var themeID = ""
    var mode = ""
    var problem: String?
}

extension TerminalController {
    /// `debug.markdown.eval {surface_id, script}`: runs `script` in a Markdown
    /// viewer's page and returns its result as JSON text, with the viewer's
    /// theme id, mode and theme problem. Lets socket tests read the colours a
    /// real viewer renders. Runs on the socket worker because it waits on
    /// WebKit (see ControlCommandExecutionPolicy).
    nonisolated func v2DebugMarkdownEval(params: [String: Any]) -> V2CallResult {
        guard let surfaceID = v2UUID(params, "surface_id") else {
            return .err(code: "invalid_params", message: "Missing or invalid surface_id", data: nil)
        }
        guard let script = v2String(params, "script") else {
            return .err(code: "invalid_params", message: "Missing script", data: nil)
        }
        let outcome = MarkdownEvalOutcome()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let panel = AppDelegate.shared?
                    .workspaceContainingPanel(panelId: surfaceID)?
                    .workspace.panels[surfaceID] as? MarkdownPanel else {
                    outcome.error = "No Markdown viewer with surface_id \(surfaceID.uuidString)"
                    done.signal()
                    return
                }
                outcome.themeID = panel.themeID
                outcome.mode = panel.themeAppearance.rawValue
                outcome.problem = MarkdownThemeStore.shared.lookup(panel.themeID).problem
                guard let webView = panel.rendererSession.webView else {
                    outcome.error = "The Markdown viewer has no web view yet"
                    done.signal()
                    return
                }
                webView.evaluateJavaScript("JSON.stringify((function() { return \(script); })())") { value, error in
                    if let error {
                        outcome.error = error.localizedDescription
                    } else {
                        outcome.json = value as? String
                    }
                    done.signal()
                }
            }
        }
        guard done.wait(timeout: .now() + 10) == .success else {
            return .err(code: "timeout", message: "debug.markdown.eval timed out after 10 s", data: nil)
        }
        if let error = outcome.error {
            return .err(code: "js_error", message: error, data: nil)
        }
        let payload: [String: Any] = [
            "surface_id": surfaceID.uuidString,
            "json": outcome.json ?? "null",
            "theme_id": outcome.themeID,
            "mode": outcome.mode,
            "theme_problem": outcome.problem.map { $0 as Any } ?? NSNull(),
        ]
        return .ok(payload)
    }
}
#endif
