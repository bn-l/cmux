#if canImport(UIKit) && DEBUG
import CMUXMobileCore
import Foundation
import Testing
import UIKit
@testable import CmuxMobileTerminal

/// End-to-end check that the iOS build of libghostty (the `mobile` GhosttyKit
/// variant, Ghostty 1.4) creates a real surface and applies terminal output the
/// way the Mac's PTY bytes arrive: through `processOutputAndWait`, then read
/// back from the surface's own screen via `ghostty_surface_read_text`.
@MainActor
@Suite("Ghostty iOS surface output", .serialized)
struct GhosttyIOSSurfaceOutputTests {
    private final class RecordingDelegate: GhosttySurfaceViewDelegate {
        var producedInput: [Data] = []
        func ghosttySurfaceView(_ surfaceView: GhosttySurfaceView, didProduceInput data: Data) {
            producedInput.append(data)
        }
        func ghosttySurfaceView(_ surfaceView: GhosttySurfaceView, didResize size: TerminalGridSize, reportID: UInt64) {}
    }

    private func makeHostedSurface() throws -> (UIWindow, GhosttySurfaceView, RecordingDelegate) {
        let runtime = try GhosttyRuntime.shared()
        let delegate = RecordingDelegate()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 402, height: 700))
        let view = GhosttySurfaceView(runtime: runtime, delegate: delegate)
        window.addSubview(view)
        window.makeKeyAndVisible()
        return (window, view, delegate)
    }

    @Test("SGR colours, wide characters and line breaks reach the screen")
    func appliesMacOutputToTheScreen() async throws {
        // Arrange
        let (window, view, _) = try makeHostedSurface()
        defer { window.isHidden = true }
        let output = Data("plain \u{1b}[1;31mbold-red\u{1b}[0m 世界 done\r\nsecond line\r\n".utf8)

        // Act
        let applied = await view.processOutputAndWait(output)

        // Assert
        #expect(applied, "libghostty did not apply the output to the current surface")
        let text = try #require(view.accessibilityRenderedTextForTesting(), "ghostty_surface_read_text returned nothing")
        #expect(text.contains("plain bold-red 世界 done"), "screen text was: \(text)")
        #expect(text.contains("second line"), "screen text was: \(text)")
        #expect(!text.contains("\u{1b}["), "escape sequences leaked into the screen text: \(text)")
    }

    @Test("An OSC 52 clipboard read from the Mac never reads or returns the iPhone pasteboard")
    func deniesOSC52ClipboardReads() async throws {
        // Arrange
        let secret = "cmux-phone-clipboard-secret"
        final class ReadCounter: @unchecked Sendable { var reads = 0 }
        let counter = ReadCounter()
        GhosttyRuntime.setClipboardHandlersForTesting(
            reader: { counter.reads += 1; return secret },
            writer: { _ in }
        )
        defer { GhosttyRuntime.resetClipboardHandlersForTesting() }
        let (window, view, delegate) = try makeHostedSurface()
        defer { window.isHidden = true }

        // Act: the query a Mac program sends to read the clipboard (BEL and ST forms),
        // followed by a marker line so we know the stream was processed past it.
        let applied = await view.processOutputAndWait(
            Data("\u{1b}]52;c;?\u{07}\u{1b}]52;c;?\u{1b}\\after-query\r\n".utf8)
        )
        try await Task.sleep(for: .milliseconds(300))

        // Assert
        #expect(applied)
        let text = try #require(view.accessibilityRenderedTextForTesting())
        #expect(text.contains("after-query"), "output after the OSC 52 query was not applied: \(text)")
        #expect(counter.reads == 0, "the iPhone pasteboard was read \(counter.reads) time(s) for an OSC 52 query")
        let replies = delegate.producedInput.map { String(decoding: $0, as: UTF8.self) }.joined()
        let encodedSecret = Data(secret.utf8).base64EncodedString()
        #expect(!replies.contains(encodedSecret), "the pasteboard contents were sent back towards the Mac: \(replies)")
        #expect(!replies.contains("]52;"), "an OSC 52 reply was produced: \(replies)")
    }

    @Test("Cursor movement and erase sequences are interpreted, not printed")
    func interpretsCursorAndEraseSequences() async throws {
        // Arrange
        let (window, view, _) = try makeHostedSurface()
        defer { window.isHidden = true }
        // Write a line, move to column 1, erase it, write a replacement.
        let output = Data("old text\r\u{1b}[2Knew text\r\n".utf8)

        // Act
        let applied = await view.processOutputAndWait(output)

        // Assert
        #expect(applied)
        let text = try #require(view.accessibilityRenderedTextForTesting())
        #expect(text.contains("new text"), "screen text was: \(text)")
        #expect(!text.contains("old text"), "erase-line did not clear the old text: \(text)")
    }

    /// A drag sends a fraction of a line per display frame. Each fraction must
    /// add up, so the text follows the finger; it must not be rounded up to a
    /// whole wheel tick (3 lines) per frame, which made scrolling run away.
    @Test("A slow drag scrolls the screen as far as the finger moves")
    func aSlowDragScrollsAsFarAsTheFingerMoves() async throws {
        // Arrange
        let (window, view, _) = try makeHostedSurface()
        defer { window.isHidden = true }
        let rows = (1...300).map { String(format: "row-%03d", $0) }.joined(separator: "\r\n") + "\r\n"
        #expect(await view.processOutputAndWait(Data(rows.utf8)))
        let before = try #require(Self.topRowNumber(view), "no numbered row on screen")

        // Act: eight frames of a slow drag into the history, a quarter line each.
        for _ in 0..<8 {
            view.applyLocalScrollbackScroll(lines: 0.25, col: 0, row: 0)
        }

        // Assert
        let after = try #require(Self.topRowNumber(view), "no numbered row on screen")
        #expect(before - after == 2, "2 lines of drag moved the screen \(before - after) lines (top row \(before) → \(after))")
    }

    /// The number of the first `row-NNN` line in the visible screen.
    private static func topRowNumber(_ view: GhosttySurfaceView) -> Int? {
        guard let text = view.renderedTextForTesting() else { return nil }
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("row-"), let number = Int(trimmed.dropFirst(4)) {
                return number
            }
        }
        return nil
    }
}
#endif
