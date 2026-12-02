import Observation

/// Bookkeeping for a Mac switch started from the workspace list's title picker,
/// and for row selections deferred until that switch is cancelled.
///
/// A reference type held in `@State`, so every copy of ``WorkspaceListView``
/// (including the `self` captured by switch and cancel tasks) reads and writes
/// one instance. Plain `@State` values are dropped when written from a view that
/// SwiftUI has not installed, which is how the switch logic is unit tested.
/// Only `pendingSelection` drives rendering (picker title and progress).
@MainActor
@Observable
final class WorkspaceListMacSwitchState {
    var pendingSelection: WorkspaceMacSelection?
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var taskIsCancellation = false
    @ObservationIgnored var generation: UInt64 = 0
    @ObservationIgnored var deferredWorkspaceSelectionGeneration: UInt64 = 0
}
