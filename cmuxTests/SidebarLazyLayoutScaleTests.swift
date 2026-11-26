import Testing
import AppKit
import CmuxSidebar
import CmuxUpdater
import SwiftUI

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Behavioral gate for the workspace sidebar's lazy-layout contract: layout
/// and diff work must stay O(visible rows) no matter how many workspaces are
/// open, and updates must converge (no self-sustaining invalidation).
///
/// The contract has regressed five times through five different mechanisms —
/// per-row anchorPreference aggregation (#5323), per-row String ids (#5764),
/// animated row-height interpolation (#5845), a force-measuring custom Layout
/// (#6210), and GeometryReader → @State row-height feedback (#6556) — and each
/// shipped to stable before being detected, because nothing exercised the
/// sidebar at the 100+ workspace scale where O(N) per pass becomes a
/// main-thread livelock (issue #2586). These tests mount the real
/// `VerticalTabsSidebar` at that scale and count actual row body evaluations
/// through `SidebarLazyContractProbe`, so ANY future mechanism that realizes
/// the whole list or loops the AttributeGraph fails here instead of on a
/// user's machine. `scripts/check-sidebar-lazy-layout.py` bans the known
/// source shapes; this is the mechanism-independent backstop.
@Suite(.serialized)
final class SidebarLazyLayoutScaleTests {
    static let workspaceCount = 300
    /// Generous ceiling for "how many rows may be realized for one viewport".
    /// A 640pt window shows ~20 rows; LazyVStack prefetch and a second layout
    /// pass can multiply that, but a virtualization defeat realizes all 300.
    private static let realizedRowCeiling = 150

    final class InjectableMouseLocationWindow: NSWindow {
        var injectedMouseLocation = NSPoint.zero

        override var mouseLocationOutsideOfEventStream: NSPoint {
            injectedMouseLocation
        }
    }

    // Plain class (not @MainActor) so the probe's nonisolated `() -> Void`
    // closures can mutate it; bodies only run on the main thread. Same shape
    // as MinimalModeBodyProbeCounts in WorkspaceContentViewVisibilityTests.
    final class RowBodyCounter {
        var workspaceRowBodies = 0
        var groupHeaderBodies = 0
        var workspaceSnapshotBuilds = 0
        var workspaceRowInputProjections = 0
        // Snapshot builds bracketed by workspaceRowBody/workspaceRowBodyEnd,
        // i.e. synchronous work inside a single TabItemView.body evaluation.
        // Builds outside the bracket (onAppear refresh, observation publishers)
        // are legitimate and not counted here.
        var insideWorkspaceRowBody = false
        var snapshotBuildsInCurrentRowBody = 0
        var maxSnapshotBuildsInOneRowBody = 0
        func reset() {
            workspaceRowBodies = 0
            groupHeaderBodies = 0
            workspaceSnapshotBuilds = 0
            workspaceRowInputProjections = 0
            insideWorkspaceRowBody = false
            snapshotBuildsInCurrentRowBody = 0
            maxSnapshotBuildsInOneRowBody = 0
        }
    }

    @MainActor
    struct Harness {
        let tabManager: TabManager
        let unread: SidebarUnreadModel
        let counter: RowBodyCounter
        let window: InjectableMouseLocationWindow
        let defaultsSuiteName: String

        func tearDown() {
            window.contentView = nil
            window.close()
            UserDefaults(suiteName: defaultsSuiteName)?
                .removePersistentDomain(forName: defaultsSuiteName)
        }
    }

    @MainActor
    static func mountSidebar(
        workspaceCount: Int,
        groupsEnabled: Bool = true,
        windowHeight: CGFloat = 640,
        showPullRequests: Bool = true
    ) async throws -> Harness {
        _ = NSApplication.shared

        // Hermetic defaults: VerticalTabsSidebar picks between the workspace
        // list and extension/built-in sidebars via
        // @AppStorage(CmuxExtensionSidebarSelection.defaultsKey). A persisted
        // non-default provider on the host would mount the wrong sidebar and
        // the probes would never fire. Same pattern as
        // WorkspaceContentViewVisibilityTests.
        let defaultsSuiteName = "SidebarLazyLayoutScaleTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsSuiteName))
        defaults.removePersistentDomain(forName: defaultsSuiteName)
        defaults.set(
            CmuxExtensionSidebarSelection.defaultProviderId,
            forKey: CmuxExtensionSidebarSelection.defaultsKey
        )
        // `sidebarShowPullRequest` (SidebarWorkspaceDetailDefaults.showPullRequestsKey)
        // defaults to true; the incident had it off. Set it explicitly so the
        // incident-shape test can match.
        defaults.set(showPullRequests, forKey: "sidebarShowPullRequest")

        let tabManager = TabManager()
        while tabManager.tabs.count < workspaceCount {
            // Per-iteration pool + periodic run-loop turns: the app creates
            // workspaces one per event-loop turn, with AppKit popping the
            // autorelease pool between turns. Creating hundreds inside one
            // main-actor job accumulates every autoreleased object from the
            // O(N) per-add snapshot work into a single pool, and the final
            // objc_autoreleasePoolPop then hangs or crashes the test host
            // (observed as Signal 11 in AutoreleasePoolPage::releaseUntil).
            autoreleasepool {
                _ = tabManager.addWorkspace(
                    select: false,
                    autoWelcomeIfNeeded: false,
                    autoRefreshMetadata: false
                )
            }
            if tabManager.tabs.count % 20 == 0 {
                Self.turnMainRunLoopOnce(layingOut: nil)
                await Task.yield()
            }
        }

        // Group the first workspaces (top of the list, inside the viewport) so
        // group-header rows — assembled by sidebarWorkspaceGroupRow(...) in
        // VerticalTabsSidebar+WorkspaceGroups.swift, a historical regression
        // site (#4385) — are exercised by the same realization bounds. The
        // incident session had no groups, so the scroll-convergence test mounts
        // with groupsEnabled == false to match its shape.
        if groupsEnabled {
            let groupCandidates = Array(tabManager.tabs.prefix(20).map(\.id))
            for chunkStart in stride(from: 0, to: groupCandidates.count, by: 4) {
                let children = Array(groupCandidates[chunkStart..<min(chunkStart + 4, groupCandidates.count)])
                _ = tabManager.createWorkspaceGroup(
                    name: "Group \(chunkStart / 4)",
                    childWorkspaceIds: children,
                    selectAnchor: false,
                    collapseSidebarSelection: false
                )
            }
        }
        Self.turnMainRunLoopOnce(layingOut: nil)

        let unread = SidebarUnreadModel()
        let counter = RowBodyCounter()

        let root = VerticalTabsSidebar(
            updateViewModel: UpdateStateModel(),
            windowId: UUID(),
            onToggleSidebar: {},
            onNewTab: {},
            observedWindowReference: WeakWindowReference(),
            selection: .constant(.tabs),
            selectedTabIds: .constant([]),
            lastSidebarSelectionIndex: .constant(nil),
            sidebarRenderWorkerClient: .constant(nil)
        )
        .frame(width: 280)
        .environmentObject(tabManager)
        .environmentObject(unread)
        .environmentObject(CmuxConfigStore())
        .environmentObject(TerminalNotificationStore.shared)
        .environmentObject(SidebarState())
        .environmentObject(SidebarSelectionState())
        .environment(
            \.sidebarLazyContractProbe,
            SidebarLazyContractProbe(
                workspaceRowBody: {
                    counter.workspaceRowBodies += 1
                    counter.insideWorkspaceRowBody = true
                    counter.snapshotBuildsInCurrentRowBody = 0
                },
                workspaceRowBodyEnd: {
                    counter.insideWorkspaceRowBody = false
                },
                groupHeaderRowBody: { counter.groupHeaderBodies += 1 },
                workspaceSnapshotBuild: {
                    counter.workspaceSnapshotBuilds += 1
                    guard counter.insideWorkspaceRowBody else { return }
                    counter.snapshotBuildsInCurrentRowBody += 1
                    counter.maxSnapshotBuildsInOneRowBody = max(
                        counter.maxSnapshotBuildsInOneRowBody,
                        counter.snapshotBuildsInCurrentRowBody
                    )
                },
                workspaceRowInputProjection: {
                    counter.workspaceRowInputProjections += 1
                }
            )
        )
        .defaultAppStorage(defaults)

        let window = InjectableMouseLocationWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: windowHeight),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        // ARC owns this window; without this, close() performs AppKit's own
        // release on top of ARC's and the double-release SEGVs the test host
        // at the next autorelease-pool pop (zombies: "-[NSKVONotifying_NSWindow
        // release]: message sent to deallocated instance"). That crash killed
        // the host before the pass was recorded, and CI masked it (#5641).
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: root)

        return Harness(
            tabManager: tabManager,
            unread: unread,
            counter: counter,
            window: window,
            defaultsSuiteName: defaultsSuiteName
        )
    }

    /// One synchronous run-loop turn. Kept out of the async context so the
    /// `RunLoop.run(_:before:)` call is legal under Swift 6, and wrapped in its
    /// own autorelease pool so drained main-queue work cannot pile objects
    /// into the enclosing job's pool.
    @MainActor
    static func turnMainRunLoopOnce(layingOut window: NSWindow?) {
        autoreleasepool {
            window?.contentView?.layoutSubtreeIfNeeded()
            _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.001))
        }
    }

    @MainActor
    static func drainMainRunLoop(for window: NSWindow, iterations: Int = 25) async {
        for _ in 0..<iterations {
            Self.turnMainRunLoopOnce(layingOut: window)
            await Task.yield()
        }
    }


    /// Mounting the sidebar with 300 workspaces must realize only the rows a
    /// single viewport needs. Realizing all of them is the #5323/#6210 defeat:
    /// at scale, every subsequent update pays an O(N) layout pass and the main
    /// thread livelocks.
    @Test
    @MainActor
    func testMountRealizesOnlyViewportRowsAt300Workspaces() async throws {
        let harness = try await Self.mountSidebar(workspaceCount: Self.workspaceCount)
        defer { harness.tearDown() }

        await Self.drainMainRunLoop(for: harness.window)

        let realized = harness.counter.workspaceRowBodies
        #expect(realized > 0, "Sidebar mounted but no workspace row body ran; harness is broken.")
        #expect(
            realized < Self.realizedRowCeiling,
            """
            \(realized) workspace row bodies evaluated for a single ~20-row viewport with \
            \(Self.workspaceCount) workspaces. The LazyVStack is being defeated (all rows \
            realized per pass) — the #2586 sidebar livelock class. Look for per-row geometry \
            feedback (GeometryReader/@State height, anchorPreference aggregation) or a \
            force-measuring Layout; see scripts/check-sidebar-lazy-layout.py.
            """
        )

        let headerRealized = harness.counter.groupHeaderBodies
        #expect(
            headerRealized > 0,
            """
            Groups were created at the top of the list but no group-header body ran; the \
            grouped-workspace coverage is broken.
            """
        )
        #expect(
            headerRealized < Self.realizedRowCeiling,
            """
            \(headerRealized) group-header bodies evaluated for 5 groups in one viewport. \
            The group-header row wrapper (sidebarWorkspaceGroupRow) is defeating \
            virtualization or re-evaluating without bound — the #4385 regression site.
            """
        )
    }

    /// TabItemView.body must never build a workspace snapshot. The parent owns
    /// the full per-workspace projection (bonsplit tree walk, git summaries,
    /// PR rows) and passes the resulting value across the LazyVStack boundary.
    /// Building it while a row is being realized would read the live workspace
    /// graph from inside SwiftUI layout and recreate the #6707 reentry path.
    @Test
    @MainActor
    func testRowBodyEvaluationNeverBuildsWorkspaceSnapshot() async throws {
        let harness = try await Self.mountSidebar(workspaceCount: Self.workspaceCount)
        defer { harness.tearDown() }

        await Self.drainMainRunLoop(for: harness.window)

        #expect(
            harness.counter.workspaceSnapshotBuilds > 0,
            "Sidebar mounted but no workspace snapshot was built; the probe wiring is broken."
        )
        let worstBody = harness.counter.maxSnapshotBuildsInOneRowBody
        #expect(
            worstBody == 0,
            """
            A single TabItemView.body evaluation built the workspace snapshot \(worstBody) \
            times. Workspace snapshots must be built by VerticalTabsSidebar before the \
            LazyVStack realization closure and passed to rows as immutable values.
            """
        )
    }

    /// A simultaneous workspace-publisher burst must cross the parent snapshot
    /// boundary once per batch. Re-projecting all 300 row inputs once per
    /// emitting workspace is O(N²) main-actor work even though LazyVStack only
    /// realizes the viewport rows.
    @Test
    @MainActor
    func testWorkspacePublisherBatchProjectsParentListLinearly() async throws {
        let harness = try await Self.mountSidebar(workspaceCount: Self.workspaceCount)
        defer { harness.tearDown() }

        await Self.drainMainRunLoop(for: harness.window)

        // The default sidebar intentionally accepts the initial value from
        // both workspace publisher families. Wait for those known initial
        // projections before isolating the operation count for this burst.
        // Initial mount builds fallback + owner snapshots, then each of the
        // two keyed publisher families delivers its accepted initial value.
        let initialObservationBuildFloor = Self.workspaceCount * 4
        let initialDeadline = ProcessInfo.processInfo.systemUptime + 3
        while harness.counter.workspaceSnapshotBuilds < initialObservationBuildFloor,
              ProcessInfo.processInfo.systemUptime < initialDeadline {
            Self.turnMainRunLoopOnce(layingOut: harness.window)
            await Task.yield()
        }
        #expect(
            harness.counter.workspaceSnapshotBuilds >= initialObservationBuildFloor,
            "Initial keyed workspace publisher values did not reach the snapshot owner."
        )

        harness.counter.reset()
        let targets = Array(harness.tabManager.tabs.suffix(80))
        for (index, workspace) in targets.enumerated() {
            workspace.statusEntries["issue-6707.batch"] = SidebarStatusEntry(
                key: "issue-6707.batch",
                value: "batch update \(index)",
                icon: "bolt.fill"
            )
        }

        let refreshDeadline = ProcessInfo.processInfo.systemUptime + 3
        while harness.counter.workspaceSnapshotBuilds < targets.count,
              ProcessInfo.processInfo.systemUptime < refreshDeadline {
            Self.turnMainRunLoopOnce(layingOut: harness.window)
            await Task.yield()
        }
        #expect(
            harness.counter.workspaceSnapshotBuilds >= targets.count,
            "The \(targets.count)-workspace publisher batch did not reach the snapshot owner."
        )
        await Self.drainMainRunLoop(for: harness.window)

        let projections = harness.counter.workspaceRowInputProjections
        #expect(projections > 0, "The parent row-input projection probe did not run.")
        #expect(
            projections <= Self.workspaceCount * 4,
            """
            \(projections) parent row-input projections ran for one \(targets.count)-workspace \
            event batch at \(Self.workspaceCount) workspaces. The batch must cause O(N) parent \
            projection work, not O(N²) work from one parent invalidation per emitter.
            """
        )
    }

    /// A burst of unread-model updates (the agent-notification churn path,
    /// the sidebar's highest-frequency whole-body invalidation) must cost
    /// O(changed rows), and the sidebar must go quiet when the burst stops.
    /// Unbounded or non-converging row re-evaluation here is the exact
    /// signature of the #6556 GeometryReader → @State feedback livelock.
    @Test
    @MainActor
    func testUnreadStormStaysRowScopedAndConverges() async throws {
        let harness = try await Self.mountSidebar(workspaceCount: Self.workspaceCount)
        defer { harness.tearDown() }

        await Self.drainMainRunLoop(for: harness.window)
        harness.counter.reset()

        let stormTargets = Array(harness.tabManager.tabs.prefix(3).map(\.id))
        let storms = 40
        for i in 1...storms {
            let target = stormTargets[i % stormTargets.count]
            harness.unread.apply(
                totalUnreadCount: i,
                summaries: [
                    target: SidebarWorkspaceUnreadSummary(
                        unreadCount: i,
                        latestNotificationText: "agent update \(i)"
                    )
                ],
                unreadSurfaceKeys: [],
                focusedReadIndicatorByWorkspaceId: [:],
                manualUnreadWorkspaceIds: []
            )
            await Self.drainMainRunLoop(for: harness.window, iterations: 2)
        }
        await Self.drainMainRunLoop(for: harness.window)

        let stormEvals = harness.counter.workspaceRowBodies
        #expect(
            stormEvals < storms * 10,
            """
            \(stormEvals) workspace row bodies evaluated for \(storms) single-workspace unread \
            updates. Updates must invalidate only the changed rows (TabItemView.== + \
            .equatable()), not re-evaluate the list. \(Self.workspaceCount) workspaces × \
            \(storms) updates re-realizing per pass is the #2586 livelock at scale.
            """
        )

        harness.counter.reset()
        await Self.drainMainRunLoop(for: harness.window, iterations: 30)
        let quietEvals = harness.counter.workspaceRowBodies + harness.counter.groupHeaderBodies
        #expect(
            quietEvals < 20,
            """
            \(quietEvals) row bodies (workspace + group header) evaluated with no state \
            changes at all. The sidebar is re-invalidating itself — a layout/state feedback \
            loop (the #6556 signature). This livelocks the main thread at scale.
            """
        )
    }


    /// Harness self-test: prove the drain loop + body counter actually detect
    /// a layout feedback loop. This fixture reproduces the historical
    /// GeometryReader → @State row-height shape (#6556) in divergent form; if
    /// the harness cannot flag THIS, the two tests above are vacuous.
    @Test
    @MainActor
    func testHarnessDetectsGeometryFeedbackLoopCanary() async throws {
        _ = NSApplication.shared

        let counter = RowBodyCounter()
        let rows = 8
        // The rows sit in a ScrollView, as real sidebar rows do, so their
        // divergent height stays inside the scroll content. Without it the
        // growing VStack drove the hosting view's min content size, and
        // NSHostingView.updateConstraints resized the window on every pass.
        // On macOS 26 AppKit then threw NSGenericException ("more Update
        // Constraints in Window passes than there are views") from the display
        // cycle and took down the test host before the counter was read.
        // (Port of upstream 03d3759f0c4.)
        let root = ScrollView {
            VStack(spacing: 2) {
                ForEach(0..<rows, id: \.self) { _ in
                    DivergentGeometryFeedbackRowFixture(onBody: { counter.workspaceRowBodies += 1 })
                }
            }
        }
        .frame(width: 200, height: 400)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 400),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        let hostingView = NSHostingView(rootView: root)
        // Belt and braces: the loop must never reach window sizing, whatever
        // the root's ideal size does.
        hostingView.sizingOptions = []
        window.contentView = hostingView

        await Self.drainMainRunLoop(for: window, iterations: 40)

        #expect(
            counter.workspaceRowBodies > rows * 3,
            """
            The divergent GeometryReader → @State fixture only produced \
            \(counter.workspaceRowBodies) body evaluations for \(rows) rows; the harness \
            can no longer observe layout feedback loops, so the lazy-contract tests above \
            are not protecting anything. Fix the harness before trusting them.
            """
        )
    }

    /// Scroll-convergence check on a **synthetic approximation** of the incident
    /// (`ISSUE_sidebar_scroll_livelock.md` §6.1) — not the incident state, and
    /// not yet a full class guard. The 2026-08-29 freeze was a non-converging
    /// lazy-layout cycle in the workspace `LazyVStack`, triggered on the first
    /// scroll away from the top (§2). The persisted incident session was 21
    /// workspaces, no groups, title wrapping and the PR line off, four rows with
    /// custom-metadata status pills, and notification subtitles. This mounts an
    /// approximation of that (known gaps in §6.1: synthetic titles, no 80-panel
    /// topology, an every-other-row subtitle pattern, a non-reserved status key,
    /// and `clipView.scroll` instead of the trackpad path), then scrolls the
    /// real `NSScrollView` off the top in steps and checks the sidebar goes
    /// quiet three ways over the following idle window:
    ///   - row-body evaluations stop (catches a body-churning loop — the §2.1
    ///     `TabItemView` init/destroy signature);
    ///   - no row/container size keeps *changing* (catches the §4.2
    ///     alternating-size hypothesis specifically — but NOT a loop that
    ///     recomputes at constant sizes, because `onGeometryChange` fires on
    ///     value change, not per pass; see §6.2);
    ///   - main-thread CPU stays a small fraction of wall time — the general
    ///     oracle, and the incident's measured symptom (94% CPU), which does not
    ///     depend on sizes changing.
    ///
    /// A *returning* oscillation fails these. A true reproduction — a single
    /// observer callout that never returns (§2.2) — would instead HANG the drain
    /// and surface as a job timeout, because `turnMainRunLoopOnce`'s 1 ms
    /// deadline bounds each wait but cannot interrupt a non-returning callout.
    /// (A watchdog dumping the main-thread backtrace after N seconds would turn
    /// that hang into a diagnosable failure; deferred.)
    @Test(arguments: [CGFloat(320), CGFloat(480)])
    @MainActor
    func testIncidentShapeScrollConverges(windowHeight: CGFloat) async throws {
        // Route the §6.2 geometry instrumentation into a counter so we can also
        // watch for the alternating-size hypothesis. Set before mount so the
        // row/container observers attach during initial layout.
        let sizeChanges = GeometrySignalCounter()
        SidebarGeometryDebugLog.testSink = { sizeChanges.count += 1 }
        defer { SidebarGeometryDebugLog.testSink = nil }

        let harness = try await Self.mountSidebar(
            workspaceCount: 21,
            groupsEnabled: false,
            windowHeight: windowHeight,
            showPullRequests: false
        )
        defer { harness.tearDown() }

        // Non-uniform heights, matching the incident: every other row gets a
        // two-line notification subtitle (`showNotificationMessage` defaults to
        // true so it renders), and four rows carry a status-pill metadata row
        // (`showCustomMetadata` defaults to true). The status key must be
        // NON-reserved: reserved structured-agent keys (claude_code, codex, …)
        // are hidden by sidebarStatusEntriesVisibleForDisplay() unless the
        // workspace has an agent/PID mapping the harness never creates, so those
        // rows would not render (review 3).
        var summaries: [UUID: SidebarWorkspaceUnreadSummary] = [:]
        for (offset, id) in harness.tabManager.tabs.map(\.id).enumerated() where offset.isMultiple(of: 2) {
            summaries[id] = SidebarWorkspaceUnreadSummary(
                unreadCount: 1,
                latestNotificationText:
                    "agent finished a long-running task and is waiting for your review \(offset)"
            )
        }
        harness.unread.apply(
            totalUnreadCount: summaries.count,
            summaries: summaries,
            unreadSurfaceKeys: [],
            focusedReadIndicatorByWorkspaceId: [:],
            manualUnreadWorkspaceIds: []
        )
        for tab in harness.tabManager.tabs.prefix(4) {
            tab.statusEntries["ci_build"] = SidebarStatusEntry(
                key: "ci_build",
                value: "Idle",
                icon: "pause.circle.fill",
                color: "#8E8E93"
            )
        }
        await Self.drainMainRunLoop(for: harness.window)

        let contentView = try #require(harness.window.contentView)
        let scrollView = try #require(
            Self.findScrollView(in: contentView),
            "No NSScrollView under the hosted sidebar; the scroll harness is broken."
        )
        Self.turnMainRunLoopOnce(layingOut: harness.window)

        let clip = scrollView.contentView
        let documentHeight = scrollView.documentView?.frame.height ?? 0
        let viewportHeight = clip.bounds.height
        let overflow = documentHeight - viewportHeight
        #expect(
            overflow > 1,
            """
            Sidebar content (\(documentHeight)pt) does not overflow the \
            \(viewportHeight)pt viewport at windowHeight \(windowHeight), so \
            scrolling is a no-op and this repro attempt is vacuous. Shrink the \
            window or add row height.
            """
        )

        // Control measurement: with nothing scrolling yet, the main thread is
        // idle. This is the calibration baseline for the CPU oracle.
        let idle = await Self.cpuFractionPumpingRunLoop(for: harness.window, seconds: 0.4)

        // Scroll off the top in steps, mimicking a gesture. Snapshot the row-body
        // count and the size-change count first: if the programmatic scroll
        // drives SwiftUI at all it must realize rows that were off-screen and
        // change their sizes, so both counters must advance. Without that proof
        // a scroll SwiftUI silently ignored would make the checks below vacuous.
        let bodiesBeforeScroll = harness.counter.workspaceRowBodies
        let sizeChangesBeforeScroll = sizeChanges.count
        let initialVisibleY = scrollView.documentVisibleRect.origin.y
        for step in 1...8 {
            let y = overflow * CGFloat(step) / 8
            clip.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(clip)
            await Self.drainMainRunLoop(for: harness.window, iterations: 3)
        }
        #expect(
            abs(scrollView.documentVisibleRect.origin.y - initialVisibleY) > 1,
            "The clip view did not move; the programmatic scroll had no effect."
        )
        #expect(
            harness.counter.workspaceRowBodies > bodiesBeforeScroll,
            """
            Scrolling realized no new row bodies (before=\(bodiesBeforeScroll), \
            after=\(harness.counter.workspaceRowBodies)) at windowHeight \(windowHeight). \
            The programmatic scroll is not driving SwiftUI's lazy realization, so a green \
            convergence result below would be vacuous — fix the scroll driver first.
            """
        )
        #expect(
            sizeChanges.count > sizeChangesBeforeScroll,
            """
            The §6.2 geometry sink fired no size changes during scrolling \
            (before=\(sizeChangesBeforeScroll), after=\(sizeChanges.count)), so the \
            alternating-size check below would be vacuous. The observers did not attach \
            (check SidebarGeometryDebugLog.isActive / testSink wiring).
            """
        )

        // Let the post-scroll relayout settle before measuring steady state. The
        // final scroll position realizes its row set once (a bounded pass, up to
        // one body per workspace) — that is convergence completing, not a loop, so
        // it must not count against the quiet window.
        _ = await Self.cpuFractionPumpingRunLoop(for: harness.window, seconds: 0.3)

        // Quiet window: nothing changes. Measure convergence three ways over the
        // same idle drain — see the doc comment for what each does and does not
        // catch.
        harness.counter.reset()
        let sizeChangesBeforeQuiet = sizeChanges.count
        let quiet = await Self.cpuFractionPumpingRunLoop(for: harness.window, seconds: 0.4)
        let quietBodyEvals = harness.counter.workspaceRowBodies + harness.counter.groupHeaderBodies
        let quietSizeChanges = sizeChanges.count - sizeChangesBeforeQuiet
        // Calibration line (visible in the test log); the CPU ceiling below was
        // set from the observed green fractions.
        print("[cpu-oracle] windowHeight=\(windowHeight) idleFraction=\(idle.fraction) quietFraction=\(quiet.fraction) quietCPU=\(quiet.cpu)s quietWall=\(quiet.wall)s bodies=\(quietBodyEvals) sizeChanges=\(quietSizeChanges)")

        #expect(
            quietBodyEvals < 20,
            """
            \(quietBodyEvals) row bodies evaluated after scrolling settled with no \
            input, at windowHeight \(windowHeight). The sidebar is re-invalidating \
            itself after a scroll — the non-converging lazy-layout cycle from \
            ISSUE_sidebar_scroll_livelock.md §2, which livelocks the main thread.
            """
        )
        #expect(
            quietSizeChanges < 20,
            """
            \(quietSizeChanges) row/container size CHANGES after scrolling settled with \
            no input, at windowHeight \(windowHeight). Sizes are still alternating every \
            pass — the §4.2 alternating-size oscillation. (A constant-size recompute loop \
            would not show here; the CPU oracle covers that.)
            """
        )
        // Relative to the pre-scroll idle baseline so the run-loop-pump overhead
        // (observed ~0.1–0.3 of wall on this harness, machine-dependent) cancels
        // out: a converged sidebar's quiet window ≈ the idle baseline, while the
        // incident's 94%-CPU spin lands +0.6–0.9 above any reasonable baseline.
        #expect(
            quiet.fraction < idle.fraction + 0.5,
            """
            Main thread burned \(quiet.fraction) of wall time (\(quiet.cpu)s CPU / \
            \(quiet.wall)s wall) after scrolling settled with no input, at windowHeight \
            \(windowHeight) — \(quiet.fraction - idle.fraction) above the pre-scroll idle \
            baseline \(idle.fraction). A returning lazy-layout oscillation burns most of a \
            core; this is the incident's 94%-CPU symptom (§1, §2). An idle sidebar burns \
            about the same as the baseline.
            """
        )
    }

    /// Recursive first-`NSScrollView` finder, mirroring the resolver walk the
    /// sidebar itself uses (`SidebarScrollViewResolver`) and the pattern in
    /// `FilePreviewPDFThumbnailSidebarTests`.
    @MainActor
    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        for subview in view.subviews {
            if let scrollView = findScrollView(in: subview) { return scrollView }
        }
        return nil
    }

    /// Pumps the main run loop for ~`seconds` of wall time and returns the main
    /// thread's CPU consumption over that window as a fraction of wall. A
    /// converged sidebar leaves the thread mostly idle (small fraction); a
    /// returning oscillation burns most of a core (fraction → 1) — the incident's
    /// measured symptom (94% CPU). Layout-agnostic: unlike the geometry sink it
    /// does not depend on any observed size changing (§6.2).
    @MainActor
    private static func cpuFractionPumpingRunLoop(
        for window: NSWindow,
        seconds: Double
    ) async -> (fraction: Double, cpu: Double, wall: Double) {
        let cpuStart = Self.mainThreadCPUSeconds()
        let wallStart = Date()
        while Date().timeIntervalSince(wallStart) < seconds {
            Self.turnMainRunLoopOnce(layingOut: window)
            await Task.yield()
        }
        let wall = Date().timeIntervalSince(wallStart)
        let cpu = Self.mainThreadCPUSeconds() - cpuStart
        return (wall > 0 ? cpu / wall : 0, cpu, wall)
    }

    /// Current-thread (called on main) CPU time in seconds via `thread_info`.
    private static func mainThreadCPUSeconds() -> Double {
        let thread = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, thread) }
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { infoPtr -> kern_return_t in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        let user = Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000
        let system = Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000
        return user + system
    }

    /// Counts §6.2 geometry callbacks routed through `SidebarGeometryDebugLog`
    /// `.testSink`. Plain class so the sink's `() -> Void` can mutate it; the
    /// callbacks fire on the main thread.
    private final class GeometrySignalCounter {
        var count = 0
    }
}

/// Reproduces the #6556 anti-pattern in deliberately divergent form: a
/// GeometryReader writes measured height back into `@State` that feeds the
/// row's own frame, so every layout pass invalidates the next. Test fixture
/// only — this shape is banned in real sidebar rows by
/// `scripts/check-sidebar-lazy-layout.py`.
private struct DivergentGeometryFeedbackRowFixture: View {
    let onBody: () -> Void
    @State private var rowHeight: CGFloat = 20

    var body: some View {
        let _ = { onBody() }()
        Color.gray
            .frame(height: rowHeight)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { rowHeight = proxy.size.height + 1 }
                        .onChange(of: proxy.size.height) { _, newHeight in
                            rowHeight = newHeight + 1
                        }
                }
            }
    }
}
