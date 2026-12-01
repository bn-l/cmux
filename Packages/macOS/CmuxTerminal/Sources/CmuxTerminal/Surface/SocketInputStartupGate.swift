/// Decides when socket input (`cmux send`, `cmux send-key`, ...) may reach a
/// terminal whose runtime surface was just created.
///
/// Ghostty spawns the shell as `login -> bash -c "exec -l zsh"` the moment the
/// runtime surface exists. Input written before the shell is interactive goes
/// to that startup chain: a Ctrl-C (or any signal key) kills it, the child
/// exits and the tab closes. The gate holds socket input from runtime creation
/// until the shell integration reports its first prompt or command, or until
/// ``fallbackDelay`` passes for programs that never report (a respawned
/// command, a shell without cmux integration).
struct SocketInputStartupGate: Equatable, Sendable {
    /// How long input waits for a shell report before it is delivered anyway.
    static let fallbackDelay: Duration = .seconds(5)

    /// Why held input was released.
    enum Release: String, Equatable, Sendable {
        case shellReported = "shell-reported"
        case fallbackDelayElapsed = "fallback-delay"
    }

    /// Whether socket input must be queued instead of written.
    private(set) var isHolding = false
    /// Identifies the runtime surface the current hold belongs to, so a
    /// fallback timer armed for an earlier surface cannot release a later one.
    private(set) var generation = 0

    init() {}

    /// Starts a hold for a newly created runtime surface.
    ///
    /// - Parameter hasLocalChildProcess: `false` for manual-I/O surfaces
    ///   (remote tmux mirrors), which have no local startup to protect.
    /// - Returns: The generation to arm the fallback timer with, or `nil` when
    ///   nothing is held and queued input can be delivered now.
    mutating func runtimeSurfaceCreated(hasLocalChildProcess: Bool) -> Int? {
        generation += 1
        isHolding = hasLocalChildProcess
        return isHolding ? generation : nil
    }

    /// Records a shell-integration report for the surface.
    ///
    /// - Returns: The release reason when this report ended a hold.
    mutating func shellReported() -> Release? {
        guard isHolding else { return nil }
        isHolding = false
        return .shellReported
    }

    /// Records that the fallback timer armed for `generation` fired.
    ///
    /// - Returns: The release reason when the timer ended the current hold.
    mutating func fallbackDelayElapsed(generation: Int) -> Release? {
        guard isHolding, generation == self.generation else { return nil }
        isHolding = false
        return .fallbackDelayElapsed
    }

    /// Ends any hold because the runtime surface was torn down.
    mutating func runtimeSurfaceTornDown() {
        isHolding = false
    }
}
