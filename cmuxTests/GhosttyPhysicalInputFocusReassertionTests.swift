import AppKit
import CmuxTerminal
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

#if DEBUG
@MainActor
@Suite(.serialized)
struct GhosttyPhysicalInputFocusReassertionTests {
    private struct HostedTerminal {
        let surface: TerminalSurface
        let hostedView: GhosttySurfaceScrollView
        let surfaceView: GhosttyNSView
        let window: NSWindow
    }

    private final class OverlayResponderView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    @Test
    func printableKeyDownReassertsGhosttyFocusWhenFirstResponderSurfaceFocusDrifted() async throws {
        let terminal = try await makeHostedTerminal()
        defer { terminal.window.orderOut(nil) }
        let hasLiveSurface = terminal.surface.hasLiveSurface

        try await focusTerminal(terminal)
        terminal.surface.recordExternalFocusState(false)
        #expect(
            !terminal.surface.debugDesiredFocusState(),
            "Regression setup should simulate Ghostty focus drifting false while AppKit first responder remains on the terminal"
        )

        let previousTextInputEventHandler = GhosttyNSView.debugTextInputEventHandler
        let previousKeyEventObserver = GhosttyNSView.debugGhosttySurfaceKeyEventObserver
        defer {
            GhosttyNSView.debugTextInputEventHandler = previousTextInputEventHandler
            GhosttyNSView.debugGhosttySurfaceKeyEventObserver = previousKeyEventObserver
        }

        GhosttyNSView.debugTextInputEventHandler = { _, _ in true }
        var forwardedText: String?
        GhosttyNSView.debugGhosttySurfaceKeyEventObserver = { keyEvent in
            previousKeyEventObserver?(keyEvent)
            guard keyEvent.action == GHOSTTY_ACTION_PRESS,
                  keyEvent.keycode == 0,
                  let text = keyEvent.text else { return }
            forwardedText = String(cString: text)
        }

        let event = try makeKeyDownEvent(
            characters: "a",
            charactersIgnoringModifiers: "a",
            keyCode: 0,
            window: terminal.window
        )
        terminal.surfaceView.keyDown(with: event)

        if hasLiveSurface {
            #expect(forwardedText == "a", "Regression setup should exercise the printable Ghostty key path")
        }
        #expect(
            terminal.surface.debugDesiredFocusState(),
            "Physical printable input should restore Ghostty focus before sending the key"
        )
    }

    @Test
    func directCommittedTextReassertsGhosttyFocusWhenFirstResponderSurfaceFocusDrifted() async throws {
        let terminal = try await makeHostedTerminal()
        defer { terminal.window.orderOut(nil) }
        let hasLiveSurface = terminal.surface.hasLiveSurface

        try await focusTerminal(terminal)
        terminal.surface.recordExternalFocusState(false)
        #expect(
            !terminal.surface.debugDesiredFocusState(),
            "Regression setup should simulate Ghostty focus drifting false while AppKit first responder remains on the terminal"
        )

        let previousKeyEventObserver = GhosttyNSView.debugGhosttySurfaceKeyEventObserver
        defer {
            GhosttyNSView.debugGhosttySurfaceKeyEventObserver = previousKeyEventObserver
        }

        var forwardedText: String?
        GhosttyNSView.debugGhosttySurfaceKeyEventObserver = { keyEvent in
            previousKeyEventObserver?(keyEvent)
            guard keyEvent.action == GHOSTTY_ACTION_PRESS,
                  keyEvent.keycode == 0,
                  let text = keyEvent.text else { return }
            forwardedText = String(cString: text)
        }

        terminal.surfaceView.insertText(
            "committed",
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )

        if hasLiveSurface {
            #expect(forwardedText == "committed", "Regression setup should exercise direct NSTextInputClient commit")
        }
        #expect(
            terminal.surface.debugDesiredFocusState(),
            "Direct committed text should restore Ghostty focus before sending text"
        )
    }

    @Test
    func directCommittedTextDoesNotReassertGhosttyFocusWhenDescendantOverlayOwnsFirstResponder() async throws {
        let terminal = try await makeHostedTerminal()
        defer { terminal.window.orderOut(nil) }

        try await focusTerminal(terminal)
        terminal.surface.recordExternalFocusState(false)

        let overlayResponder = OverlayResponderView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        terminal.surfaceView.addSubview(overlayResponder)
        defer { overlayResponder.removeFromSuperview() }

        #expect(terminal.window.makeFirstResponder(overlayResponder))
        #expect(overlayResponder.isDescendant(of: terminal.surfaceView))
        #expect(
            !terminal.surface.debugDesiredFocusState(),
            "Regression setup should simulate an overlay keeping Ghostty focus false while it owns AppKit focus"
        )

        terminal.surfaceView.insertText(
            "overlay-owned",
            replacementRange: NSRange(location: NSNotFound, length: 0)
        )

        #expect(
            !terminal.surface.debugDesiredFocusState(),
            "Input readiness should not restore Ghostty focus for descendant overlay responders"
        )
    }

    private func makeHostedTerminal() async throws -> HostedTerminal {
        _ = NSApplication.shared

        let surface = TerminalSurface(
            tabId: UUID(),
            context: GHOSTTY_SURFACE_CONTEXT_SPLIT,
            configTemplate: nil,
            workingDirectory: nil
        )
        let hostedView = surface.hostedView
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 240),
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
        hostedView.layoutSubtreeIfNeeded()
        hostedView.setVisibleInUI(true)
        hostedView.setActive(true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        // Runtime creation waits on the Claude command shim install (a detached
        // utility task plus a main-actor hop); focus only reaches Ghostty once the
        // runtime surface exists. A RunLoop spin inside this main-actor test never
        // lets that hop run, so the wait suspends through the main queue.
        let deadline = ProcessInfo.processInfo.systemUptime + 5.0
        while !surface.hasLiveSurface, ProcessInfo.processInfo.systemUptime < deadline {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        try #require(surface.hasLiveSurface, "Hosted terminal never created its runtime surface")

        return HostedTerminal(
            surface: surface,
            hostedView: hostedView,
            surfaceView: try #require(findGhosttyNSView(in: hostedView)),
            window: window
        )
    }

    private func focusTerminal(_ terminal: HostedTerminal) async throws {
        #expect(terminal.window.makeFirstResponder(terminal.surfaceView))
        // The first-responder change hands focus to Ghostty from a main-queue hop; a
        // RunLoop spin inside this main-actor test never lets it run, so the wait
        // suspends through the main queue.
        let deadline = ProcessInfo.processInfo.systemUptime + 2.0
        while !terminal.surface.debugDesiredFocusState(), ProcessInfo.processInfo.systemUptime < deadline {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        #expect(terminal.hostedView.isSurfaceViewFirstResponder())
        #expect(
            terminal.surface.debugDesiredFocusState(),
            "Focused terminal should start with desired Ghostty focus"
        )
    }

    private func makeKeyDownEvent(
        characters: String,
        charactersIgnoringModifiers: String,
        keyCode: UInt16,
        window: NSWindow
    ) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            isARepeat: false,
            keyCode: keyCode
        ))
    }
}
#endif
