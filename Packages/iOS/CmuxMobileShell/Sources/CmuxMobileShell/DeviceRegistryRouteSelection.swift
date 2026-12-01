public import CMUXMobileCore

/// Pure reconnect route-selection policy for a ``DeviceRegistryRefreshing``
/// source (kept separate from any registry client; this build has none).
///
/// lint:allow namespace-type — pure decisions with no per-instance state.
public enum DeviceRegistryRouteSelection {
    /// Choose the routes to persist for the next reconnect.
    ///
    /// The reconnect path connects on `local` routes immediately (no added
    /// latency on the common case) and only *replaces* the persisted routes when
    /// the registry returns a usable, different set, so a stale-route Mac gets
    /// rescued on the next reconnect trigger. Returns `nil` to signal "no change
    /// needed" (registry unavailable, empty, or identical), letting callers skip
    /// a redundant store write and fall back to the locally persisted routes.
    public static func selectReconnectRoutes(
        local: [CmxAttachRoute],
        registry: [CmxAttachRoute]?
    ) -> [CmxAttachRoute]? {
        guard let registry, !registry.isEmpty else { return nil }
        guard registry != local else { return nil }
        return registry
    }

    /// Whether a background registry refresh may write back into the paired-Mac
    /// store, re-evaluated *after* the network call.
    ///
    /// The refresh upserts with `markActive: true`, so it must not resurrect a
    /// pairing the user removed or deactivated while the network call was in
    /// flight. It is safe to apply only when the same user is still signed in and
    /// the Mac it refreshed is still the active paired Mac. If the user signed
    /// out, switched accounts, forgot the Mac, or switched to a different active
    /// Mac, the captured user no longer matches, or the active Mac id is now
    /// `nil`/different, so the write is rejected.
    public static func shouldApplyRegistryRefresh(
        isSignedIn: Bool,
        capturedUserID: String?,
        currentUserID: String?,
        activeMacID: String?,
        targetMacID: String
    ) -> Bool {
        guard isSignedIn else { return false }
        guard capturedUserID == currentUserID else { return false }
        return activeMacID == targetMacID
    }
}
