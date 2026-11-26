import ObjectiveC
import XCTest

/// Keeps every app the UI tests launch out of the developer's real home.
///
/// XCTest creates one instance when the bundle loads (this is the bundle's
/// `NSPrincipalClass`). It swaps `XCUIApplication.launch()` and `activate()`
/// for versions that first give the app a throwaway home for the current test:
/// `CFFIXED_USER_HOME` (Foundation's home directory ignores `HOME`), `HOME`
/// (the shells in the app's terminals) and `XDG_CONFIG_HOME` (Ghostty and cmux
/// config). Without it the app under test reads and writes the real
/// `~/.config/cmux`, `~/.config/ghostty` and `~/.local/state/cmux`; a Settings
/// test once left its socket password in the developer's real state directory.
///
/// Keys a test sets itself are kept. Every launch within one test shares the
/// same home, so relaunch tests still see the state they wrote. The home is
/// deleted when the test finishes; Ghostty's crash dumps go to a shared
/// `$TMPDIR/cmux-ui-test-state` instead so they survive it.
@objc(CmuxUITestLaunchIsolation)
final class UITestLaunchIsolation: NSObject, XCTestObservation {
    fileprivate static var shared: UITestLaunchIsolation?
    private var currentHome: URL?

    override init() {
        super.init()
        Self.exchange(#selector(XCUIApplication.launch), with: #selector(XCUIApplication.cmuxIsolatedLaunch))
        Self.exchange(#selector(XCUIApplication.activate), with: #selector(XCUIApplication.cmuxIsolatedActivate))
        Self.shared = self
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    private static func exchange(_ original: Selector, with replacement: Selector) {
        guard let originalMethod = class_getInstanceMethod(XCUIApplication.self, original),
              let replacementMethod = class_getInstanceMethod(XCUIApplication.self, replacement) else {
            fatalError("XCUIApplication.\(original) not found: the UI tests would launch the app against the real home")
        }
        method_exchangeImplementations(originalMethod, replacementMethod)
    }

    fileprivate func isolate(_ app: XCUIApplication) {
        // The app recognizes a UI-test launch only by an XCTest variable or a
        // CMUX_UI_TEST_-prefixed key. A test that set no such key launched an app
        // that treated itself as a normal launch: it re-registered its bundle with
        // LaunchServices and terminated every other running app with its bundle id
        // (single-instance enforcement). The two classes that did this
        // (SidebarResizeUITests, NewBrowserWorkspaceShortcutUITests) hung in launch
        // for the full allowance in every run. This key makes the app skip that work.
        if app.launchEnvironment["CMUX_UI_TEST_UNDER_XCTEST"] == nil {
            app.launchEnvironment["CMUX_UI_TEST_UNDER_XCTEST"] = "1"
        }
        guard app.launchEnvironment["CFFIXED_USER_HOME"] == nil else { return }
        let home = currentHome ?? makeHome()
        app.launchEnvironment["CFFIXED_USER_HOME"] = home.path
        if app.launchEnvironment["HOME"] == nil {
            app.launchEnvironment["HOME"] = home.path
        }
        if app.launchEnvironment["XDG_CONFIG_HOME"] == nil {
            app.launchEnvironment["XDG_CONFIG_HOME"] = home.appendingPathComponent(".config", isDirectory: true).path
        }
        // Ghostty writes crash dumps under XDG_STATE_HOME; keep them in a shared temp
        // directory that outlives the per-test home so a crash stays diagnosable.
        if app.launchEnvironment["XDG_STATE_HOME"] == nil {
            app.launchEnvironment["XDG_STATE_HOME"] = FileManager.default.temporaryDirectory
                .appendingPathComponent("cmux-ui-test-state", isDirectory: true).path
        }
    }

    private func makeHome() -> URL {
        // As short as a real home (/Users/<name>): the app derives Unix socket paths
        // (104-byte limit) from it, so a long $TMPDIR-based home would overflow them.
        let home = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cmux-uit-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        } catch {
            fatalError("Could not create the isolated UI-test home at \(home.path): \(error)")
        }
        currentHome = home
        return home
    }

    func testCaseDidFinish(_ testCase: XCTestCase) {
        guard let home = currentHome else { return }
        currentHome = nil
        try? FileManager.default.removeItem(at: home)
    }
}

extension XCUIApplication {
    /// Exchanged with `launch()`, so the call below runs the original.
    @objc fileprivate func cmuxIsolatedLaunch() {
        UITestLaunchIsolation.shared?.isolate(self)
        cmuxIsolatedLaunch()
    }

    /// Exchanged with `activate()`, which launches the app when it isn't running.
    @objc fileprivate func cmuxIsolatedActivate() {
        UITestLaunchIsolation.shared?.isolate(self)
        cmuxIsolatedActivate()
    }
}
