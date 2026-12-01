import Testing
@testable import CmuxTerminal

struct SocketInputStartupGateTests {
    @Test func newGateDoesNotHold() {
        let gate = SocketInputStartupGate()

        #expect(!gate.isHolding)
    }

    @Test func runtimeSurfaceWithLocalShellHoldsUntilShellReports() {
        var gate = SocketInputStartupGate()

        let generation = gate.runtimeSurfaceCreated(hasLocalChildProcess: true)
        let wasHolding = gate.isHolding
        let release = gate.shellReported()

        #expect(generation == 1)
        #expect(wasHolding)
        #expect(release == .shellReported)
        #expect(!gate.isHolding)
    }

    @Test func manualIOSurfaceDoesNotHold() {
        var gate = SocketInputStartupGate()

        let generation = gate.runtimeSurfaceCreated(hasLocalChildProcess: false)

        #expect(generation == nil)
        #expect(!gate.isHolding)
    }

    @Test func onlyTheFirstShellReportReleases() {
        var gate = SocketInputStartupGate()
        _ = gate.runtimeSurfaceCreated(hasLocalChildProcess: true)

        let first = gate.shellReported()
        let second = gate.shellReported()

        #expect(first == .shellReported)
        #expect(second == nil)
    }

    @Test func fallbackReleasesWhenNoShellReports() throws {
        var gate = SocketInputStartupGate()
        let createdGeneration = gate.runtimeSurfaceCreated(hasLocalChildProcess: true)
        let generation = try #require(createdGeneration)

        let release = gate.fallbackDelayElapsed(generation: generation)

        #expect(release == .fallbackDelayElapsed)
        #expect(!gate.isHolding)
    }

    @Test func fallbackAfterShellReportDoesNothing() throws {
        var gate = SocketInputStartupGate()
        let createdGeneration = gate.runtimeSurfaceCreated(hasLocalChildProcess: true)
        let generation = try #require(createdGeneration)
        _ = gate.shellReported()

        let release = gate.fallbackDelayElapsed(generation: generation)

        #expect(release == nil)
    }

    /// A surface torn down and recreated before the first surface's timer
    /// fires: the stale timer must not release the new surface's shell early.
    @Test func staleFallbackFromEarlierSurfaceDoesNotReleaseNewHold() throws {
        var gate = SocketInputStartupGate()
        let createdStaleGeneration = gate.runtimeSurfaceCreated(hasLocalChildProcess: true)
        let staleGeneration = try #require(createdStaleGeneration)
        gate.runtimeSurfaceTornDown()
        let createdCurrentGeneration = gate.runtimeSurfaceCreated(hasLocalChildProcess: true)
        let currentGeneration = try #require(createdCurrentGeneration)

        let staleRelease = gate.fallbackDelayElapsed(generation: staleGeneration)

        #expect(staleGeneration != currentGeneration)
        #expect(staleRelease == nil)
        #expect(gate.isHolding)
        let currentRelease = gate.fallbackDelayElapsed(generation: currentGeneration)
        #expect(currentRelease == .fallbackDelayElapsed)
    }

    @Test func teardownEndsHoldWithoutRelease() throws {
        var gate = SocketInputStartupGate()
        let createdGeneration = gate.runtimeSurfaceCreated(hasLocalChildProcess: true)
        let generation = try #require(createdGeneration)

        gate.runtimeSurfaceTornDown()
        let reportRelease = gate.shellReported()
        let fallbackRelease = gate.fallbackDelayElapsed(generation: generation)

        #expect(!gate.isHolding)
        #expect(reportRelease == nil)
        #expect(fallbackRelease == nil)
    }
}
