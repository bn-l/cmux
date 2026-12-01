import XCTest

/// Drives the paired iPhone from the Mac: runs the actions in
/// `CMUX_PHONE_ACTIONS` (set by `ios/scripts/phone.sh`) and attaches a
/// screenshot and the element tree wherever asked. Lets a session on the Mac
/// look at and operate the phone (Settings, Tailscale, system prompts, cmux)
/// instead of asking the person holding it.
///
/// Actions, separated by `;;`:
/// - `app:<bundle id>`: bring that app to the front (launching it if needed)
/// - `tap:<text>`: tap the element whose identifier or label is `<text>`,
///   looking in the front app and in SpringBoard (system prompts); SpringBoard
///   first while it shows an alert
/// - `tapContains:<text>`: same, label containing `<text>`
/// - `type:<text>`: type into the focused field; backspaces (`\b`) delete
///   characters before the cursor
/// - `clear:<identifier>`: empty that text field
/// - `swipeUp` / `swipeDown`: on the middle of the front app
/// - `drag:<points>`: a slow drag from the middle, down (negative: up), no flick
/// - `swipeUpOn:<identifier>` / `swipeDownOn:<identifier>`: a fast 150-point
///   flick starting on that element
/// - `wait:<seconds>`
/// - `shot:<name>`: screenshot, attached as `<name>`
/// - `tree:<name>`: the front app's element tree, attached as `<name>`
///
/// Run with no actions, it fails and says so.
final class PhoneRemoteUITests: XCTestCase {
    private var front = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    @MainActor
    func testRunPhoneActions() throws {
        guard let script = ProcessInfo.processInfo.environment["CMUX_PHONE_ACTIONS"], !script.isEmpty else {
            XCTFail("No actions: run ios/scripts/phone.sh '<actions>'.")
            return
        }
        for action in script.components(separatedBy: ";;").map({ $0.trimmingCharacters(in: .whitespaces) }) where !action.isEmpty {
            try XCTContext.runActivity(named: action) { _ in try perform(action) }
        }
    }

    @MainActor
    private func perform(_ action: String) throws {
        let (verb, argument) = Self.split(action)
        switch verb {
        case "app":
            front = XCUIApplication(bundleIdentifier: argument)
            front.activate()
            XCTAssertTrue(front.wait(for: .runningForeground, timeout: 15), "\(argument) did not come to the front")
        case "tap":
            try tap(NSPredicate(format: "identifier == %@ OR label == %@", argument, argument), describing: argument)
        case "tapContains":
            try tap(NSPredicate(format: "label CONTAINS[c] %@", argument), describing: argument)
        case "type":
            front.typeText(argument)
        case "clear":
            clear(identifier: argument)
        case "swipeUp":
            front.swipeUp()
        case "swipeDown":
            front.swipeDown()
        case "drag":
            // A slow drag from the screen's centre, `argument` points down
            // (negative: up), with no flick at the end.
            let start = front.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            let end = start.withOffset(CGVector(dx: 0, dy: Double(argument) ?? 0))
            start.press(forDuration: 0.3, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        case "swipeUpOn", "swipeDownOn":
            let element = front.descendants(matching: .any)[argument]
            guard element.waitForExistence(timeout: 5) else {
                XCTFail("No element \(argument)")
                return
            }
            // A thumb-length flick: `swipeDown()` on a small element moves only
            // a few points, which a button takes as a tap.
            let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = start.withOffset(CGVector(dx: 0, dy: verb == "swipeUpOn" ? -150 : 150))
            start.press(forDuration: 0.01, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        case "wait":
            RunLoop.current.run(until: Date().addingTimeInterval(Double(argument) ?? 1))
        case "shot":
            let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            attachment.name = argument.isEmpty ? "shot" : argument
            attachment.lifetime = .keepAlways
            add(attachment)
        case "tree":
            let attachment = XCTAttachment(string: front.debugDescription)
            attachment.name = argument.isEmpty ? "tree" : argument
            attachment.lifetime = .keepAlways
            add(attachment)
        default:
            XCTFail("Unknown action \(action)")
        }
    }

    /// Looks in SpringBoard first while it shows an alert: querying the front
    /// app under a system alert lets XCTest's own interruption handling answer
    /// the alert before this tap can.
    @MainActor
    private func tap(_ predicate: NSPredicate, describing text: String) throws {
        let order = springboard.alerts.firstMatch.exists ? [springboard, front] : [front, springboard]
        for app in order {
            let match = app.descendants(matching: .any).matching(predicate).firstMatch
            if match.waitForExistence(timeout: 5), match.isHittable {
                match.tap()
                return
            }
        }
        XCTFail("Nothing to tap matching \(text)")
    }

    /// Empties a text field or text view. A tap at the centre can leave the
    /// cursor at the start, so this taps the right end and deletes the
    /// field's length back from there.
    @MainActor
    private func clear(identifier: String) {
        let field = front.descendants(matching: .any)[identifier]
        guard field.waitForExistence(timeout: 5) else {
            XCTFail("No field \(identifier)")
            return
        }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        let length = (field.value as? String ?? "").count
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length))
        // The app updates the field's value a moment after the keystrokes.
        let emptied = NSPredicate { _, _ in
            let left = field.value as? String ?? ""
            return left.isEmpty || left == field.placeholderValue
        }
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: emptied, object: field)], timeout: 3)
        XCTAssertEqual(result, .completed, "\(identifier) still holds: \(field.value as? String ?? "")")
    }

    private static func split(_ action: String) -> (String, String) {
        guard let colon = action.firstIndex(of: ":") else { return (action, "") }
        return (String(action[..<colon]), String(action[action.index(after: colon)...]))
    }
}
