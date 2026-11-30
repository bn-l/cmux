#if canImport(UIKit)
import CoreGraphics
import Testing
@testable import CmuxMobileTerminal

/// The column right of the docked toolbar and the composer band (the mic). It
/// must span both rows exactly, the rows must end where it starts, and it must
/// leave the screen whenever the composer is closed or the chrome is hidden.
@Suite struct TerminalViewportSideColumnTests {
    private static let width: CGFloat = 375
    private static let toolbarHeight: CGFloat = 34

    private func snapshot(
        composerBandHeight: CGFloat,
        sideColumnWidth: CGFloat,
        keyboardHeight: CGFloat = 300,
        chromeHidden: Bool = false
    ) -> TerminalViewportSnapshot {
        TerminalViewportCoordinator().snapshot(inputs: TerminalViewportInputs(
            bounds: CGSize(width: Self.width, height: 800),
            keyboardHeight: keyboardHeight,
            composerBandHeight: composerBandHeight,
            reservedToolbarHeight: chromeHidden ? 0 : Self.toolbarHeight,
            toolbarFrameHeight: Self.toolbarHeight,
            bottomSafeAreaInset: 34,
            chromeHidden: chromeHidden,
            chromeVisible: !chromeHidden,
            toolbarFrame: nil,
            toolbarPresentationFrame: nil,
            sideColumnWidth: sideColumnWidth
        ))
    }

    @Test func withTheComposerOpenTheColumnSpansTheToolbarAndTheBand() {
        // Arrange / Act
        let s = snapshot(composerBandHeight: 52, sideColumnWidth: 74)

        // Assert
        #expect(s.sideColumnFrame == CGRect(
            x: Self.width - 74,
            y: s.toolbarFrame.minY,
            width: 74,
            height: s.composerFrame.maxY - s.toolbarFrame.minY
        ))
        #expect(s.sideColumnFrame.height == Self.toolbarHeight + 52)
        #expect(s.toolbarFrame.maxX == s.sideColumnFrame.minX)
        #expect(s.composerFrame.maxX == s.sideColumnFrame.minX)
        // The column changes no heights: the terminal above keeps its space.
        let withoutColumn = snapshot(composerBandHeight: 52, sideColumnWidth: 0)
        #expect(s.layoutViewportRect == withoutColumn.layoutViewportRect)
        #expect(s.toolbarFrame.minY == withoutColumn.toolbarFrame.minY)
    }

    @Test func withTheComposerClosedTheColumnIsOffScreenAndTheToolbarIsFullWidth() {
        // Arrange / Act
        let s = snapshot(composerBandHeight: 0, sideColumnWidth: 74)

        // Assert
        #expect(s.toolbarFrame.width == Self.width)
        #expect(s.sideColumnFrame.minX >= Self.width)
    }

    @Test func hidingTheChromeTakesTheColumnOffScreen() {
        // Arrange / Act
        let s = snapshot(composerBandHeight: 52, sideColumnWidth: 74, chromeHidden: true)

        // Assert
        #expect(s.sideColumnFrame.minX >= Self.width)
        #expect(s.composerFrame.width == Self.width)
    }

    @Test func withNothingMountedTheRowsKeepTheFullWidth() {
        // Arrange / Act
        let s = snapshot(composerBandHeight: 52, sideColumnWidth: 0)

        // Assert
        #expect(s.toolbarFrame.width == Self.width)
        #expect(s.composerFrame.width == Self.width)
        #expect(s.sideColumnFrame.width == 0)
    }

    @Test func aColumnWiderThanTheScreenIsClampedToIt() {
        // Arrange / Act
        let s = snapshot(composerBandHeight: 52, sideColumnWidth: 10_000)

        // Assert
        #expect(s.sideColumnFrame.minX == 0)
        #expect(s.sideColumnFrame.width == Self.width)
        #expect(s.toolbarFrame.width == 0)
    }
}
#endif
