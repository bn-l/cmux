import Foundation

/// Decides whether a terminal open-URL target may be handled by cmux's file UI.
public struct TerminalOpenURLFileRoutingPolicy: Sendable {
    /// Creates the file-routing policy.
    public init() {}

    /// Returns whether cmux may attempt to open the target in its file preview UI.
    ///
    /// The caller still owns settings, file existence, workspace locality, and
    /// split creation checks. This policy only answers whether the open-URL
    /// payload names a file on this Mac that cmux is allowed to intercept
    /// before the normal URL routing decision.
    ///
    /// Bare paths and explicit `file:` URLs are treated alike, so a program's
    /// OSC 8 link to `file:///abs/path.md` follows the same cmux file-routing
    /// settings as the printed path. (Upstream #7122 sends every explicit
    /// `file:` URL to the OS; this fork routes local ones into cmux.) A `file:`
    /// URL naming another host, or one without an absolute path, stays on the
    /// URL route.
    ///
    /// - Parameters:
    ///   - rawOpenURLValue: The raw open-URL payload from the terminal runtime.
    ///   - target: The parsed terminal link target.
    public func shouldAttemptCmuxFileRouting(
        rawOpenURLValue _: String,
        target: TerminalOpenURLTarget
    ) -> Bool {
        let url = target.url
        guard url.isFileURL, url.path.hasPrefix("/") else { return false }
        return isLocalHost(url.host)
    }

    private func isLocalHost(_ host: String?) -> Bool {
        guard let host, !host.isEmpty else { return true }
        return host.caseInsensitiveCompare("localhost") == .orderedSame
    }
}
