import AppKit
import CmuxTerminal
import CmuxTerminalCore
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// How far a terminal scrolls for a given wheel distance, measured end to end: a
/// real Ghostty surface with deep scrollback, a synthesized precise wheel event
/// delivered to the surface view (where AppKit delivers wheel events), and the
/// viewport Ghostty itself reports back, checked against the rows it shows.
///
/// Ghostty reports its cell size in backing pixels while AppKit geometry is in
/// points. On a 2x display a mix-up between the two makes each row twice as tall
/// in the smooth-scroll document, so the text moves half the gesture distance.
/// That is why these tests require a 2x display.
///
/// The waits suspend (`Task.sleep`) instead of spinning the run loop: a Swift
/// Testing `@MainActor` test body runs as a main-queue job, so a nested run loop
/// cannot drain the main queue and the surface's startup work would never run.
@MainActor
@Suite(.serialized)
struct TerminalScrollDistanceTests {
    private let harness = LiveTerminalHarness()

    @Test
    func smoothScrollbackMovesTheSameDistanceAsAPreciseWheel() async throws {
        try await harness.withScrollSettings(smoothScrolling: true) {
            // Arrange
            let terminal = try await harness.makeTerminalWithScrollback()
            defer { terminal.window.orderOut(nil) }
            let rowPoints = try harness.rowHeightInPoints(terminal)
            let before = try #require(terminal.surfaceView.scrollbar)
            let topRowBefore = try harness.topVisibleRowNumber(terminal)

            // Act: one precise wheel event worth exactly ten rows, towards history.
            try await harness.deliverWheel(points: rowPoints * 10, phase: nil, to: terminal)
            let after = try await harness.waitForViewportToSettle(terminal, from: before.offset)

            // Assert
            #expect(
                Int(before.offset) - Int(after.offset) == 10,
                "A wheel distance of 10 rows (\(rowPoints * 10) pt) must move Ghostty's viewport 10 rows; it moved \(Int(before.offset) - Int(after.offset))"
            )
            #expect(
                try topRowBefore - harness.topVisibleRowNumber(terminal) == 10,
                "The rows on screen must move by the same 10 rows the viewport reports"
            )
        }
    }

    @Test
    func smoothScrollbackFollowsATrackpadGestureOneToOne() async throws {
        try await harness.withScrollSettings(smoothScrolling: true) {
            // Arrange
            let terminal = try await harness.makeTerminalWithScrollback()
            defer { terminal.window.orderOut(nil) }
            let rowPoints = try harness.rowHeightInPoints(terminal)
            let before = try #require(terminal.surfaceView.scrollbar)

            // Act: a trackpad gesture that travels 12 rows in four steps, no momentum.
            try await harness.deliverWheel(points: 0, phase: .began, to: terminal)
            for _ in 0..<4 {
                try await harness.deliverWheel(points: rowPoints * 3, phase: .changed, to: terminal)
            }
            try await harness.deliverWheel(points: 0, phase: .ended, to: terminal)
            let after = try await harness.waitForViewportToSettle(terminal, from: before.offset)

            // Assert
            #expect(
                Int(before.offset) - Int(after.offset) == 12,
                "A trackpad gesture of 12 rows must move Ghostty's viewport 12 rows; it moved \(Int(before.offset) - Int(after.offset))"
            )
        }
    }

    @Test
    func scrollbarKnobShowsTheVisibleShareOfScrollback() async throws {
        try await harness.withScrollSettings(smoothScrolling: true) {
            // Arrange
            let terminal = try await harness.makeTerminalWithScrollback()
            defer { terminal.window.orderOut(nil) }
            let scrollbar = try #require(terminal.surfaceView.scrollbar)
            let scroller = try #require(terminal.scrollView.verticalScroller)

            // Act
            let visibleShare = Double(scrollbar.len) / Double(scrollbar.total)

            // Assert
            #expect(
                abs(scroller.knobProportion - visibleShare) <= visibleShare * 0.15,
                "The knob must cover the visible share of scrollback (\(scrollbar.len)/\(scrollbar.total) = \(visibleShare)); it covers \(scroller.knobProportion)"
            )
        }
    }

    // MARK: - Smooth scrolling off: scroll exactly like Ghostty

    /// Ghostty doubles every precise delta (`SurfaceView_AppKit.scrollWheel`) and divides
    /// by the row height in pixels, so on a 2x display a wheel distance of N rows moves N
    /// rows. A precise event without a gesture phase is what high-resolution wheels and
    /// LinearMouse's pixel scrolling send.
    @Test
    func ghosttyModeMovesAPhaselessPreciseWheelAsFarAsGhostty() async throws {
        try await harness.withScrollSettings(smoothScrolling: false) {
            // Arrange
            let terminal = try await harness.makeTerminalWithScrollback()
            defer { terminal.window.orderOut(nil) }
            let rowPoints = try harness.rowHeightInPoints(terminal)
            let before = try #require(terminal.surfaceView.scrollbar)

            // Act
            try await harness.deliverWheel(points: rowPoints * 10, phase: nil, to: terminal)
            let after = try await harness.waitForViewportToSettle(terminal, from: before.offset)

            // Assert
            #expect(
                Int(before.offset) - Int(after.offset) == 10,
                "Ghostty moves a 10-row precise wheel distance 10 rows; cmux moved \(Int(before.offset) - Int(after.offset))"
            )
        }
    }

    @Test
    func ghosttyModeMovesATrackpadGestureAsFarAsGhostty() async throws {
        try await harness.withScrollSettings(smoothScrolling: false) {
            // Arrange
            let terminal = try await harness.makeTerminalWithScrollback()
            defer { terminal.window.orderOut(nil) }
            let rowPoints = try harness.rowHeightInPoints(terminal)
            let before = try #require(terminal.surfaceView.scrollbar)

            // Act
            try await harness.deliverWheel(points: 0, phase: .began, to: terminal)
            for _ in 0..<4 {
                try await harness.deliverWheel(points: rowPoints * 3, phase: .changed, to: terminal)
            }
            try await harness.deliverWheel(points: 0, phase: .ended, to: terminal)
            let after = try await harness.waitForViewportToSettle(terminal, from: before.offset)

            // Assert
            #expect(
                Int(before.offset) - Int(after.offset) == 12,
                "Ghostty moves a 12-row trackpad gesture 12 rows; cmux moved \(Int(before.offset) - Int(after.offset))"
            )
        }
    }

    /// Ghostty moves the viewport in whole rows and carries the remainder to the next
    /// event, so the clip view never sits between rows the way smooth scrolling does.
    @Test
    func ghosttyModeScrollsInWholeRows() async throws {
        try await harness.withScrollSettings(smoothScrolling: false) {
            // Arrange
            let terminal = try await harness.makeTerminalWithScrollback()
            defer { terminal.window.orderOut(nil) }
            let rowPoints = try harness.rowHeightInPoints(terminal)
            let before = try #require(terminal.surfaceView.scrollbar)
            let topRowBefore = try harness.topVisibleRowNumber(terminal)
            let clipOriginBefore = terminal.scrollView.contentView.bounds.origin.y
            // More than half a row, less than a whole one.
            let partialRow = (rowPoints * 0.6).rounded(.up)

            // Act 1: one partial row.
            try await harness.deliverWheel(points: partialRow, phase: nil, to: terminal)
            try await Task.sleep(for: .milliseconds(300))

            // Assert 1
            #expect(
                terminal.surfaceView.scrollbar?.offset == before.offset,
                "Less than a row (\(partialRow) of \(rowPoints) pt) must not move Ghostty's viewport"
            )
            #expect(
                terminal.scrollView.contentView.bounds.origin.y == clipOriginBefore,
                "Less than a row must not move the clip view by a fraction of a row"
            )

            // Act 2: the second partial row completes one row, with a remainder carried.
            try await harness.deliverWheel(points: partialRow, phase: nil, to: terminal)
            let after = try await harness.waitForViewportToSettle(terminal, from: before.offset)

            // Assert 2
            #expect(Int(before.offset) - Int(after.offset) == 1, "Two partial rows must add up to one row")
            #expect(try topRowBefore - harness.topVisibleRowNumber(terminal) == 1, "The rows on screen must move one row")
        }
    }
}

/// Other places where Ghostty's pixel cell size meets AppKit points: the keyboard
/// copy-mode cursor and the text-input rectangle macOS uses to place IME and
/// dictation UI. Both are measured against Ghostty's own cursor cell, which
/// `ghostty_surface_ime_point` reports in points (y is the cell's bottom edge,
/// measured from the top).
@MainActor
@Suite(.serialized)
struct TerminalCellSizeUnitTests {
    private let harness = LiveTerminalHarness()

    @Test
    func copyModeCursorStartsOnTheTerminalCursorAndIsOneCellTall() async throws {
        try await harness.withScrollSettings(smoothScrolling: true) {
            // Arrange
            let terminal = try await harness.makeTerminalWithScrollback()
            defer { terminal.window.orderOut(nil) }
            let rowPoints = try harness.rowHeightInPoints(terminal)
            let cursor = try harness.ghosttyCursorCell(terminal)

            // Act
            #expect(terminal.surfaceView.toggleKeyboardCopyMode(), "Copy mode must start on a live surface")
            defer { _ = terminal.surfaceView.toggleKeyboardCopyMode() }
            let overlay = try #require(
                terminal.surfaceView.debugKeyboardCopyModeCursorFrame,
                "Copy mode showed no cursor"
            )

            // Assert
            #expect(
                abs(overlay.height - rowPoints) < 0.5,
                "The copy-mode cursor must be one row tall (\(rowPoints) pt); it is \(overlay.height) pt"
            )
            #expect(
                abs(overlay.minY - cursor.minY) < rowPoints / 2,
                "The copy-mode cursor must start on Ghostty's cursor row (bottom at \(cursor.minY) pt); its bottom is at \(overlay.minY) pt"
            )
            #expect(
                overlay.minX <= cursor.minX && cursor.minX <= overlay.maxX,
                "The copy-mode cursor must cover Ghostty's cursor column (midpoint at \(cursor.minX) pt); it spans \(overlay.minX)–\(overlay.maxX) pt"
            )
        }
    }

    @Test
    func textInputRectIsOneCellTall() async throws {
        try await harness.withScrollSettings(smoothScrolling: true) {
            // Arrange
            let terminal = try await harness.makeTerminalWithScrollback()
            defer { terminal.window.orderOut(nil) }
            let rowPoints = try harness.rowHeightInPoints(terminal)

            // Act: the rectangle macOS asks for to place IME candidates and dictation.
            let rect = terminal.surfaceView.firstRect(
                forCharacterRange: NSRange(location: 0, length: 0),
                actualRange: nil
            )

            // Assert
            #expect(
                abs(rect.height - rowPoints) < 0.5,
                "The text-input rect must be one row tall (\(rowPoints) pt); it is \(rect.height) pt"
            )
        }
    }
}

/// Reading history must not be interrupted: output arriving and pane resizes leave
/// the rows on screen where they are, and the scroll view keeps agreeing with the
/// viewport Ghostty reports. Measured against a live terminal in both scroll modes.
@MainActor
@Suite(.serialized)
struct TerminalScrollbackPinningTests {
    private let harness = LiveTerminalHarness()

    @Test(arguments: [true, false])
    func outputArrivingWhileReadingHistoryLeavesTheRowsInPlace(smoothScrolling: Bool) async throws {
        try await harness.withScrollSettings(smoothScrolling: smoothScrolling) {
            // Arrange: scroll 10 rows into history before the program prints 50 more rows.
            let terminal = try await harness.makeTerminalWithScrollback(laterRows: 50, laterDelay: 2)
            defer { terminal.window.orderOut(nil) }
            let rowPoints = try harness.rowHeightInPoints(terminal)
            let atBottom = try #require(terminal.surfaceView.scrollbar)
            try await harness.deliverWheel(points: rowPoints * 10, phase: nil, to: terminal)
            let reviewing = try await harness.waitForViewportToSettle(terminal, from: atBottom.offset)
            let topRow = try harness.topVisibleRowNumber(terminal)

            // Act: wait for the later output to land below.
            let grew = await harness.waitUntil(timeout: 6) {
                (terminal.surfaceView.scrollbar?.total ?? 0) >= reviewing.total + 50
            }
            try #require(grew, "The later output never arrived")
            try await Task.sleep(for: .milliseconds(300))

            // Assert
            let after = try #require(terminal.surfaceView.scrollbar)
            #expect(
                try harness.topVisibleRowNumber(terminal) == topRow,
                "New output must not move the rows being read (top row was ROW\(topRow))"
            )
            #expect(
                after.offset + after.len < after.total,
                "New output must not send the reader to the bottom (offset \(after.offset), len \(after.len), total \(after.total))"
            )
            #expect(
                abs(try harness.clipRowOffset(terminal) - Double(after.offset)) < 0.5,
                "The scroll view must agree with Ghostty's viewport row \(after.offset); it is at row \((try? harness.clipRowOffset(terminal)) ?? -1)"
            )
        }
    }

    @Test(arguments: [true, false])
    func resizingThePaneWhileReadingHistoryKeepsTheRowsInPlace(smoothScrolling: Bool) async throws {
        try await harness.withScrollSettings(smoothScrolling: smoothScrolling) {
            // Arrange
            let terminal = try await harness.makeTerminalWithScrollback()
            defer { terminal.window.orderOut(nil) }
            let rowPoints = try harness.rowHeightInPoints(terminal)
            let atBottom = try #require(terminal.surfaceView.scrollbar)
            try await harness.deliverWheel(points: rowPoints * 10, phase: nil, to: terminal)
            _ = try await harness.waitForViewportToSettle(terminal, from: atBottom.offset)
            let topRow = try harness.topVisibleRowNumber(terminal)

            // Act: shrink the pane by three rows, then restore it (layout passes and reflow).
            var frame = terminal.window.frame
            frame.size.height -= rowPoints * 3
            terminal.window.setFrame(frame, display: true)
            try await Task.sleep(for: .milliseconds(400))
            frame.size.height += rowPoints * 3
            terminal.window.setFrame(frame, display: true)
            try await Task.sleep(for: .milliseconds(400))

            // Assert
            let after = try #require(terminal.surfaceView.scrollbar)
            #expect(
                try harness.topVisibleRowNumber(terminal) == topRow,
                "A resize must not move the rows being read (top row was ROW\(topRow))"
            )
            #expect(
                after.offset + after.len < after.total,
                "A resize must not send the reader to the bottom (offset \(after.offset), len \(after.len), total \(after.total))"
            )
            #expect(
                abs(try harness.clipRowOffset(terminal) - Double(after.offset)) < 0.5,
                "The scroll view must agree with Ghostty's viewport row \(after.offset); it is at row \((try? harness.clipRowOffset(terminal)) ?? -1)"
            )
        }
    }
}

/// A real Ghostty surface in its own window, running a program that prints
/// numbered rows and then waits, so there is deep scrollback and no mouse reporting.
struct LiveHostedTerminal {
    let surface: TerminalSurface
    let window: NSWindow
    let hostedView: GhosttySurfaceScrollView
    let surfaceView: GhosttyNSView
    let scrollView: NSScrollView
}

@MainActor
struct LiveTerminalHarness {
    static let printedRows = 400

    func withScrollSettings(
        smoothScrolling: Bool,
        _ body: () async throws -> Void
    ) async throws {
        let defaults = UserDefaults.standard
        let keys = [TerminalSmoothScrollingSettings.enabledKey, TerminalScrollSpeedSettings.multiplierKey]
        let saved = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, saved) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            TerminalSmoothScrollingSettings.notifyDidChange()
        }
        defaults.set(smoothScrolling, forKey: TerminalSmoothScrollingSettings.enabledKey)
        defaults.removeObject(forKey: TerminalScrollSpeedSettings.multiplierKey)
        TerminalSmoothScrollingSettings.notifyDidChange()
        try await body()
    }

    /// - Parameters:
    ///   - laterRows: Rows (`MORE0001`...) the program prints `laterDelay` seconds after
    ///     it reports ready, to model output arriving while someone reads history.
    func makeTerminalWithScrollback(
        laterRows: Int = 0,
        laterDelay: Double = 0
    ) async throws -> LiveHostedTerminal {
        _ = NSApplication.shared
        let readyMarker = "CMUX_SCROLL_READY_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        // A plain program on the main screen that never enables mouse reporting, so
        // the wheel goes to cmux's own scrollback handling and not to the program.
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-scroll-distance-\(UUID().uuidString).py")
        try """
        import sys
        import time
        for i in range(1, \(Self.printedRows + 1)):
            sys.stdout.write("ROW%04d\\n" % i)
        sys.stdout.write("\(readyMarker)\\n")
        sys.stdout.flush()
        time.sleep(\(laterDelay))
        for i in range(1, \(laterRows + 1)):
            sys.stdout.write("MORE%04d\\n" % i)
        sys.stdout.flush()
        time.sleep(120)
        """.write(to: scriptURL, atomically: true, encoding: .utf8)

        let surface = TerminalSurface(
            tabId: UUID(),
            context: GHOSTTY_SURFACE_CONTEXT_SPLIT,
            configTemplate: nil,
            workingDirectory: nil,
            initialCommand: "/usr/bin/python3 '\(scriptURL.path)'"
        )
        let hostedView = surface.hostedView
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let contentView = try #require(window.contentView)
        hostedView.frame = contentView.bounds
        hostedView.autoresizingMask = [.width, .height]
        contentView.addSubview(hostedView)
        window.makeKeyAndOrderFront(nil)
        window.displayIfNeeded()
        contentView.layoutSubtreeIfNeeded()
        hostedView.setVisibleInUI(true)
        hostedView.setActive(true)

        let terminal = LiveHostedTerminal(
            surface: surface,
            window: window,
            hostedView: hostedView,
            surfaceView: try #require(findGhosttyNSView(in: hostedView)),
            scrollView: try #require(hostedView.subviews.first { $0 is NSScrollView } as? NSScrollView)
        )
        try #require(
            await waitUntil(timeout: 10) { surface.hasLiveSurface },
            "Needs a live Ghostty surface (a Metal device); without one nothing scrolls"
        )
        let ready = await waitUntil(timeout: 10) {
            (try? readViewportText(terminal).contains(readyMarker)) == true
                && terminal.surfaceView.scrollbar.map { $0.total >= UInt64(Self.printedRows) && $0.offset + $0.len == $0.total } == true
        }
        try #require(ready, "The scrollback program never finished printing; viewport: \((try? readViewportText(terminal)) ?? "<unreadable>")")
        // Let the scroll view take the final scrollbar packet before measuring.
        try await Task.sleep(for: .milliseconds(200))
        return terminal
    }

    func rowHeightInPoints(_ terminal: LiveHostedTerminal) throws -> CGFloat {
        let scale = terminal.window.backingScaleFactor
        try #require(
            scale >= 2,
            "Needs a 2x (Retina) display: at 1x Ghostty's pixels equal points, so the unit mix-up this suite guards cannot show (backing scale \(scale))"
        )
        let cellPixels = terminal.surfaceView.cellSize.height
        try #require(cellPixels > 0, "Ghostty never reported a cell size")
        return cellPixels / scale
    }

    func deliverWheel(points: CGFloat, phase: CGScrollPhase?, to terminal: LiveHostedTerminal) async throws {
        try #require(
            abs(points - points.rounded()) < 0.001,
            "The wheel distance must be a whole number of points (\(points)); pick a row count that makes it one"
        )
        let cgEvent = try #require(CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: Int32(points.rounded()),
            wheel2: 0,
            wheel3: 0
        ))
        if let phase {
            cgEvent.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        }
        let event = try #require(NSEvent(cgEvent: cgEvent))
        try #require(event.hasPreciseScrollingDeltas, "A pixel-unit wheel event must carry precise deltas")
        terminal.surfaceView.scrollWheel(with: event)
        try await Task.sleep(for: .milliseconds(20))
    }

    /// Waits for Ghostty's reported viewport to leave `offset` and then hold still.
    func waitForViewportToSettle(
        _ terminal: LiveHostedTerminal,
        from offset: UInt64
    ) async throws -> GhosttyScrollbar {
        let moved = await waitUntil(timeout: 3) { terminal.surfaceView.scrollbar?.offset != offset }
        try #require(moved, "Ghostty's viewport never moved from row \(offset)")
        var last = try #require(terminal.surfaceView.scrollbar)
        var stableSince = Date()
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, Date().timeIntervalSince(stableSince) < 0.3 {
            try await Task.sleep(for: .milliseconds(20))
            let current = try #require(terminal.surfaceView.scrollbar)
            if current.offset != last.offset {
                last = current
                stableSince = Date()
            }
        }
        return last
    }

    /// Ghostty's cursor cell in the surface view's AppKit coordinates (bottom-left origin).
    func ghosttyCursorCell(_ terminal: LiveHostedTerminal) throws -> NSRect {
        let runtimeSurface = try #require(terminal.surface.surface)
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(runtimeSurface, &x, &y, &width, &height)
        try #require(height > 0, "Ghostty reported no cursor cell")
        return NSRect(x: x, y: terminal.surfaceView.bounds.height - y, width: 0, height: height)
    }

    /// The scroll view's own idea of the viewport row (from the top of scrollback),
    /// from its clip and document geometry. It must agree with Ghostty's.
    func clipRowOffset(_ terminal: LiveHostedTerminal) throws -> Double {
        let rowPoints = try rowHeightInPoints(terminal)
        let documentHeight = try #require(terminal.scrollView.documentView).frame.height
        let visible = terminal.scrollView.contentView.documentVisibleRect
        return Double((documentHeight - visible.origin.y - visible.height) / rowPoints)
    }

    func topVisibleRowNumber(_ terminal: LiveHostedTerminal) throws -> Int {
        let text = try readViewportText(terminal)
        let match = try #require(
            text.firstMatch(of: #/ROW(\d{4})/#),
            "No numbered row in the viewport: \(text)"
        )
        return try #require(Int(match.1))
    }

    func readViewportText(_ terminal: LiveHostedTerminal) throws -> String {
        let runtimeSurface = try #require(terminal.surface.surface)
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false
        )
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(runtimeSurface, selection, &text) else { return "" }
        defer { ghostty_surface_free_text(runtimeSurface, &text) }
        guard let pointer = text.text, text.text_len > 0 else { return "" }
        return String(decoding: Data(bytes: pointer, count: Int(text.text_len)), as: UTF8.self)
    }

    func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
