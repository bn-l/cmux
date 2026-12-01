import AppKit

/// Classifies a terminal scroll event for the 2x precise-delta boost on the direct
/// (row-based) Ghostty path.
///
/// Ghostty's own app doubles every precise event (`SurfaceView_AppKit.scrollWheel`).
/// With smooth scrolling on, cmux keeps upstream's narrower rule (#6449) for the
/// direct path that TUIs use: only events with a gesture phase are doubled, so
/// high-resolution mice are not double-amplified. With smooth scrolling off, cmux
/// scrolls exactly like Ghostty and doubles every precise event.
struct GhosttyTerminalScrollBoost {
    /// Whether AppKit marked the scroll event as carrying precise deltas.
    let hasPreciseScrollingDeltas: Bool
    /// The gesture phase reported by AppKit for active scroll gestures.
    let phase: NSEvent.Phase
    /// The momentum phase reported by AppKit after a gesture ends.
    let momentumPhase: NSEvent.Phase
    /// Whether the terminal scrolls exactly like Ghostty (smooth scrolling off).
    let scrollsLikeGhostty: Bool

    /// Creates a boost classifier from the AppKit scroll attributes cmux uses.
    init(
        hasPreciseScrollingDeltas: Bool,
        phase: NSEvent.Phase,
        momentumPhase: NSEvent.Phase,
        scrollsLikeGhostty: Bool
    ) {
        self.hasPreciseScrollingDeltas = hasPreciseScrollingDeltas
        self.phase = phase
        self.momentumPhase = momentumPhase
        self.scrollsLikeGhostty = scrollsLikeGhostty
    }

    /// Creates a boost classifier from a concrete AppKit scroll event.
    init(event: NSEvent, scrollsLikeGhostty: Bool) {
        self.init(
            hasPreciseScrollingDeltas: event.hasPreciseScrollingDeltas,
            phase: event.phase,
            momentumPhase: event.momentumPhase,
            scrollsLikeGhostty: scrollsLikeGhostty
        )
    }

    /// Whether the event's precise deltas are doubled before they reach Ghostty.
    var shouldDoublePreciseScrollDelta: Bool {
        guard hasPreciseScrollingDeltas else { return false }
        return scrollsLikeGhostty || !phase.isEmpty || !momentumPhase.isEmpty
    }
}

extension GhosttyNSView {
    /// Whether a scroll event's precise deltas are doubled under the current scroll setting.
    static func shouldDoublePreciseScrollDelta(for event: NSEvent) -> Bool {
        GhosttyTerminalScrollBoost(
            event: event,
            scrollsLikeGhostty: !TerminalSmoothScrollingSettings.isEnabled()
        ).shouldDoublePreciseScrollDelta
    }
}
