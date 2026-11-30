#if canImport(UIKit) && DEBUG
import CMUXMobileCore
import Foundation
import Testing
import UIKit
@testable import CmuxMobileTerminal

/// On the shell screen the phone reports its natural grid and the Mac answers
/// with the grid it took, which its own pane can cap (fewer rows). The phone
/// must then use the Mac's rows, at the user's font, or the Mac's output lands
/// on the wrong lines (seen on the iPhone: the last lines and the prompt
/// blanked after lowering the keyboard). Real Ghostty surface on a simulator.
@MainActor
@Suite("Natural grid capped by the Mac", .serialized)
struct GhosttySurfaceNaturalGridCapTests {
    private final class ReportingDelegate: GhosttySurfaceViewDelegate {
        var reports: [(size: TerminalGridSize, id: UInt64)] = []
        func ghosttySurfaceView(_ surfaceView: GhosttySurfaceView, didProduceInput data: Data) {}
        func ghosttySurfaceView(_ surfaceView: GhosttySurfaceView, didResize size: TerminalGridSize, reportID: UInt64) {
            reports.append((size, reportID))
        }
    }

    private func makeHostedSurface() throws -> (UIWindow, GhosttySurfaceView, ReportingDelegate) {
        let runtime = try GhosttyRuntime.shared()
        let delegate = ReportingDelegate()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let view = GhosttySurfaceView(runtime: runtime, delegate: delegate)
        view.frame = window.bounds
        window.addSubview(view)
        window.makeKeyAndVisible()
        return (window, view, delegate)
    }

    /// The surface's first natural-grid report (sent once its size settles).
    private func firstReport(_ delegate: ReportingDelegate) async throws -> (size: TerminalGridSize, id: UInt64) {
        for _ in 0..<100 where delegate.reports.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
        }
        return try #require(delegate.reports.last, "the surface never reported its natural grid")
    }

    @Test("A smaller Mac grid is used at the user's font, and output chunks keep it")
    func aSmallerMacGridIsUsedAtTheUsersFont() async throws {
        // Arrange
        let (window, view, delegate) = try makeHostedSurface()
        defer { window.isHidden = true }
        let report = try await firstReport(delegate)
        try #require(report.size.rows > 12, "natural grid too small to cap: \(report.size)")
        let cappedRows = report.size.rows - 8

        // Act: the Mac's echo, then a shell output chunk (natural policy).
        let changed = view.applyNaturalGridEcho(
            cols: report.size.columns,
            rows: cappedRows,
            reportID: report.id,
            reportedColumns: report.size.columns,
            reportedRows: report.size.rows
        )
        let applied = await view.useNaturalViewSizeAndWait()
        // A font fit would follow a few frames later; give it time to show.
        try await Task.sleep(for: .milliseconds(1500))
        _ = await view.useNaturalViewSizeAndWait()

        // Assert
        #expect(changed)
        #expect(applied)
        let geometry = view.debugGeometrySnapshotForTesting()
        #expect(geometry.renderedSize?.rows == cappedRows, "rendered \(String(describing: geometry.renderedSize))")
        #expect(geometry.renderedSize?.columns == report.size.columns)
        #expect(geometry.liveFontSize == geometry.baseFontSize, "the font was stretched to fill the capped rows")
    }

    @Test("A cap stops applying once the phone's natural grid changes")
    func aCapStopsApplyingOnceTheNaturalGridChanges() async throws {
        // Arrange
        let (window, view, delegate) = try makeHostedSurface()
        defer { window.isHidden = true }
        let report = try await firstReport(delegate)
        view.applyNaturalGridEcho(
            cols: report.size.columns,
            rows: report.size.rows - 8,
            reportID: report.id,
            reportedColumns: report.size.columns,
            reportedRows: report.size.rows
        )
        _ = await view.useNaturalViewSizeAndWait()

        // Act: the keyboard comes up, so the phone has far fewer rows.
        view.setKeyboardHeightForTesting(340)
        _ = await view.useNaturalViewSizeAndWait()
        try await Task.sleep(for: .milliseconds(500))
        _ = await view.useNaturalViewSizeAndWait()

        // Assert
        let geometry = view.debugGeometrySnapshotForTesting()
        let rows = try #require(geometry.renderedSize?.rows)
        #expect(geometry.effectiveGrid == nil, "the old cap still pins \(String(describing: geometry.effectiveGrid))")
        #expect(rows < report.size.rows - 8, "still \(rows) rows with the keyboard up")
    }

    @Test("An echo for an older report changes nothing")
    func anEchoForAnOlderReportChangesNothing() async throws {
        // Arrange
        let (window, view, delegate) = try makeHostedSurface()
        defer { window.isHidden = true }
        let report = try await firstReport(delegate)

        // Act
        let changed = view.applyNaturalGridEcho(
            cols: report.size.columns,
            rows: report.size.rows - 8,
            reportID: report.id &- 1,
            reportedColumns: report.size.columns,
            reportedRows: report.size.rows
        )
        _ = await view.useNaturalViewSizeAndWait()

        // Assert
        #expect(!changed)
        #expect(view.debugGeometrySnapshotForTesting().renderedSize?.rows == report.size.rows)
    }

    @Test("An echo matching the report returns to the natural grid")
    func anEchoMatchingTheReportReturnsToTheNaturalGrid() async throws {
        // Arrange
        let (window, view, delegate) = try makeHostedSurface()
        defer { window.isHidden = true }
        let report = try await firstReport(delegate)
        view.applyNaturalGridEcho(
            cols: report.size.columns,
            rows: report.size.rows - 8,
            reportID: report.id,
            reportedColumns: report.size.columns,
            reportedRows: report.size.rows
        )
        _ = await view.useNaturalViewSizeAndWait()

        // Act
        let changed = view.applyNaturalGridEcho(
            cols: report.size.columns,
            rows: report.size.rows,
            reportID: report.id,
            reportedColumns: report.size.columns,
            reportedRows: report.size.rows
        )
        _ = await view.useNaturalViewSizeAndWait()

        // Assert
        #expect(changed)
        let geometry = view.debugGeometrySnapshotForTesting()
        #expect(geometry.effectiveGrid == nil)
        #expect(geometry.renderedSize?.rows == report.size.rows)
    }
}
#endif
