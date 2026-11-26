import Foundation

/// Thrown when a test's precondition is missing (a font, a helper library, a
/// macOS API, a shell). The test fails with the reason instead of skipping: a
/// skipped test reads as passing and hides that the code went unchecked.
struct TestRequirementFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) {
        self.description = description
    }
}

/// Fails the current test with `message` when `condition` is false.
func requireTestPrecondition(
    _ condition: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String? = nil
) throws {
    guard try condition() else {
        throw TestRequirementFailure(message() ?? "test precondition not met")
    }
}
