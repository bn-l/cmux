#if canImport(UIKit)
import CoreGraphics

struct TerminalViewportInputs {
    let bounds: CGSize
    let keyboardHeight: CGFloat
    let composerBandHeight: CGFloat
    let reservedToolbarHeight: CGFloat
    let toolbarFrameHeight: CGFloat
    let bottomSafeAreaInset: CGFloat
    let chromeHidden: Bool
    let chromeVisible: Bool
    let toolbarFrame: CGRect?
    let toolbarPresentationFrame: CGRect?
    /// Width of the column on the right that spans the toolbar and the open
    /// composer band (the mic). 0 when nothing is mounted in it.
    var sideColumnWidth: CGFloat = 0
}
#endif

