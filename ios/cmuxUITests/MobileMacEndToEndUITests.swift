import XCTest

/// The phone app against a real Mac: a tagged cmux build on this Mac
/// (PLAN_ios_app_without_servers.md, phase 4). No fake host and no mock data:
/// pairing, the terminal, dictation, notifications and losing access all go
/// through the Mac's real listener, authenticator and RPC handlers.
///
/// The phone drives the Mac by typing into a Mac terminal, whose `cmux` CLI
/// talks to that tagged build: `cmux notify` makes a Mac notification and the
/// DEBUG `cmux rpc debug.mobile.remove_paired_devices` removes this phone.
///
/// Run with `ios/scripts/run_e2e.sh`, which starts the Mac build on loopback,
/// issues the pairing code and records the dictation clip. Run any other way,
/// the test fails and says so.
final class MobileMacEndToEndUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testThePhoneUsesARealMacEndToEnd() throws {
        // Arrange
        let environment = ProcessInfo.processInfo.environment
        guard let pairURL = environment["CMUX_E2E_PAIR_URL"], !pairURL.isEmpty,
              let clipPath = environment["CMUX_E2E_DICTATION_CLIP"], !clipPath.isEmpty else {
            XCTFail("No Mac to test against: run ios/scripts/run_e2e.sh (it sets CMUX_E2E_PAIR_URL and CMUX_E2E_DICTATION_CLIP).")
            return
        }
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["CMUX_UITEST_MOCK_DATA"] = "0"
        app.launchEnvironment["CMUX_DOGFOOD_ATTACH_URL"] = pairURL
        app.launchEnvironment["CMUX_UITEST_DICTATION_CLIP"] = clipPath
        app.launch()

        // Act / Assert 1: the code is claimed and the Mac's workspaces listed.
        let workspaceRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "MobileWorkspaceRow-")).firstMatch
        XCTAssertTrue(workspaceRow.waitForExistence(timeout: 60), "The paired Mac's workspaces never appeared.")

        // 2: notifications on, through the real iOS permission prompt; the
        // Mac's dictation server is offered.
        enableNotificationsAndCheckDictationOffer(in: app)

        // 3: a terminal on the Mac runs what the phone types.
        workspaceRow.tap()
        let surface = app.otherElements["MobileTerminalSurface"]
        XCTAssertTrue(surface.waitForExistence(timeout: 20), "The terminal never opened.")
        typeInTerminal("echo cmux-e2e-$((6*7))\n", surface: surface, app: app)
        waitForTerminalRow(equalTo: "cmux-e2e-42", in: app, timeout: 20)

        // 4: dictation goes through the Mac to its speech server.
        dictateIntoComposer(app: app)
        waitForTerminalRow(containing: "hello from the phone", in: app, timeout: 20)

        // 5: a notification on the Mac reaches the phone. It is about another
        // workspace, so the phone shows it even while this terminal is open.
        typeInTerminal(
            "ws=$(cmux new-workspace --name e2e-other --focus false | cut -d' ' -f2); cmux notify --workspace $ws --title cmux-e2e-banner --body from-the-mac\n",
            surface: surface,
            app: app
        )
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "cmux-e2e-banner")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "The Mac's notification never showed on the phone.")

        // 6: once the Mac removes this phone, it loses access.
        typeInTerminal("cmux rpc debug.mobile.remove_paired_devices\n", surface: surface, app: app)
        let refused = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier IN %@",
            ["MobileConnectionReauthBanner", "MobileConnectionReauthRow"]
        )).firstMatch
        XCTAssertTrue(refused.waitForExistence(timeout: 45), "The phone kept access after the Mac removed it.")
    }

    // MARK: Steps

    @MainActor
    private func enableNotificationsAndCheckDictationOffer(in app: XCUIApplication) {
        let settings = app.buttons["MobileWorkspaceSettingsMenu"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()

        let dictation = app.descendants(matching: .any)["MobileSettingsDictationPicker"]
        scrollIntoView(dictation, in: app)
        let dictationText = "\(dictation.label) \(dictation.value as? String ?? "")"
        XCTAssertTrue(dictationText.contains("On My Mac"), "The Mac's dictation server was not offered: \(dictationText)")

        let notifications = app.buttons["MobileSettingsNotifications"]
        scrollIntoView(notifications, in: app)
        XCTAssertEqual(notifications.label, "Notify Me About Agents", "A fresh install must start with notifications off.")
        notifications.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        XCTAssertTrue(allow.waitForExistence(timeout: 15), "iOS never asked for notification permission.")
        allow.tap()
        let enabled = NSPredicate(format: "label CONTAINS %@", "Turn Off")
        expectation(for: enabled, evaluatedWith: notifications)
        waitForExpectations(timeout: 10)

        app.buttons["MobileSettingsDone"].tap()
    }

    /// The settings form creates rows only as they scroll into view. Waits
    /// for the scroll to stop too: on iOS a tap on a still-moving list only
    /// stops it, so the row would not get the tap.
    @MainActor
    private func scrollIntoView(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !(element.exists && element.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(element.waitForExistence(timeout: 5), "\(element) never scrolled into view.")
        var previous = element.frame
        for _ in 0..<20 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            let current = element.frame
            if current == previous { return }
            previous = current
        }
        XCTFail("\(element) kept moving after the scroll.")
    }

    @MainActor
    private func dictateIntoComposer(app: XCUIApplication) {
        let field = app.descendants(matching: .any)["MobileComposerField"]
        if !field.waitForExistence(timeout: 3) {
            app.buttons["terminal.inputAccessory.composer"].tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The message box never appeared.")
        field.tap()
        // A shell comment, so the dictated sentence runs harmlessly.
        field.typeText("#")
        let mic = app.buttons["MobileComposerMic"]
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        mic.tap()
        let status = app.descendants(matching: .any)["MobileComposerDictationStatus"]
        let recording = NSPredicate(format: "label CONTAINS %@", "Recording")
        expectation(for: recording, evaluatedWith: status)
        waitForExpectations(timeout: 10)
        mic.tap()
        let transcribed = NSPredicate { _, _ in
            (field.value as? String ?? "").localizedCaseInsensitiveContains("hello from the phone")
        }
        expectation(for: transcribed, evaluatedWith: field)
        waitForExpectations(timeout: 60)
        let error = app.descendants(matching: .any)["MobileComposerDictationError"]
        XCTAssertFalse(error.exists, "Dictation reported: \(error.label)")
        app.buttons["MobileComposerSend"].tap()
    }

    @MainActor
    private func typeInTerminal(_ text: String, surface: XCUIElement, app: XCUIApplication) {
        surface.tap()
        app.typeText(text)
    }

    // MARK: Terminal rows

    @MainActor
    private func terminalRows(in app: XCUIApplication) -> [String] {
        let surface = app.otherElements["MobileTerminalSurface"]
        guard surface.exists else { return [] }
        return surface.label
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    @MainActor
    private func waitForTerminalRow(equalTo text: String, in app: XCUIApplication, timeout: TimeInterval) {
        waitForTerminalRow(describedAs: "equal to \(text)", in: app, timeout: timeout) { $0 == text }
    }

    @MainActor
    private func waitForTerminalRow(containing text: String, in app: XCUIApplication, timeout: TimeInterval) {
        waitForTerminalRow(describedAs: "containing \(text)", in: app, timeout: timeout) {
            $0.localizedCaseInsensitiveContains(text)
        }
    }

    @MainActor
    private func waitForTerminalRow(
        describedAs description: String,
        in app: XCUIApplication,
        timeout: TimeInterval,
        _ matches: @escaping (String) -> Bool
    ) {
        let found = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in self.terminalRows(in: app).contains(where: matches) },
            object: app
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [found], timeout: timeout),
            .completed,
            "No terminal row \(description). Rows: \(terminalRows(in: app))"
        )
    }
}
