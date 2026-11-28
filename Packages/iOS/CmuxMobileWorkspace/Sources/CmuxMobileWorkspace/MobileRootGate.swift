public import CmuxMobileShellModel

/// Pure gating policy for the mobile root scene, testable without a store.
///
/// lint:allow namespace-type — pure decisions with no per-instance state.
public struct MobileRootGate {
    private init() {}

    /// Whether the restoring-session UI should be shown while reconnecting a known
    /// paired Mac.
    ///
    /// A returning user (previously paired) should see the
    /// existing "Restoring session…" state during the reconnect window instead of
    /// the empty add-device sheet. A genuinely never-paired user still falls
    /// through to add-device immediately. The persisted ``hasKnownPairedMac`` hint
    /// covers the very first rendered frame before the async paired-Mac read runs.
    /// ``pairedMacHintUndetermined`` covers installs that predate the hint (the key
    /// was never written but a Mac may already exist in the paired-Mac store): they
    /// are treated as "may have a paired Mac" until the first reconnect attempt
    /// resolves and writes the hint, so they do not flash add-device on the first
    /// launch after updating. ``didFinishStoredMacReconnectAttempt`` lets a failed or
    /// offline attempt fall through to the disconnected view instead of spinning.
    /// - Parameters:
    ///   - connectionState: The current connection state.
    ///   - isReconnectingStoredMac: Whether a found stored Mac is actively mid-reconnect.
    ///   - hasKnownPairedMac: The persisted hint that this device has paired a Mac before.
    ///   - pairedMacHintUndetermined: Whether the hint has never been written on this install (key absent).
    ///   - didFinishStoredMacReconnectAttempt: Whether the first launch reconnect attempt has resolved.
    /// - Returns: `true` while not yet connected, and either actively
    ///   reconnecting a stored Mac or — before the first attempt resolves — holding
    ///   the paired-Mac hint or an undetermined hint.
    public static func shouldShowRestoringStoredMac(
        connectionState: MobileConnectionState,
        isReconnectingStoredMac: Bool,
        hasKnownPairedMac: Bool,
        pairedMacHintUndetermined: Bool,
        didFinishStoredMacReconnectAttempt: Bool
    ) -> Bool {
        guard connectionState != .connected else { return false }
        if isReconnectingStoredMac { return true }
        guard !didFinishStoredMacReconnectAttempt else { return false }
        return hasKnownPairedMac || pairedMacHintUndetermined
    }
}
