import AppKit
import SwiftUI

/// Owns the single iPhone pairing window. Opening it issues a one-time code;
/// closing it withdraws the code, so a code never outlives the window.
@MainActor
final class MobilePairingWindowController: ReleasingWindowController {
    static let shared = MobilePairingWindowController()

    /// Listed in `cmuxAuxiliaryWindowIdentifiers` (cmuxApp.swift) so Cmd+W
    /// closes this window instead of a terminal tab behind it.
    static let windowIdentifier = "cmux.mobilePairingWindow"

    private var model: MobilePairingWindowModel?

    private override init() {
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Brings the pairing window to the front, creating it (and a fresh code)
    /// if needed.
    func show() {
        let window = managedWindow()
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        showManagedWindow(activateApplication: true, orderFrontRegardless: true)
    }

    override func makeWindow() -> NSWindow {
        let model = MobilePairingWindowModel()
        self.model = model
        model.start()
        let appearanceMode = UserDefaults.standard.string(forKey: AppearanceSettings.appearanceModeKey)
        let root = MobilePairingView(model: model)
            .cmuxAppearanceColorScheme(appearanceMode)
        // The window is as big as the view, and follows it when the content
        // changes (the QR code, then "Paired with …").
        let host = NSHostingController(rootView: root)
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.title = String(localized: "mobile.pairing.window.title", defaultValue: "Pair iPhone")
        window.identifier = NSUserInterfaceItemIdentifier(Self.windowIdentifier)
        window.styleMask = [.titled, .closable, .miniaturizable]
        return window
    }

    override func managedWindowWillClose(_ window: NSWindow) {
        model?.stop()
        model = nil
    }
}
