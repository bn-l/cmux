import CmuxSettings
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Cmd-click on `notes.md:12` (a Markdown file cited with a line, as agents
/// print them) opens the Markdown viewer instead of failing to resolve.
@Suite(.serialized)
struct CommandClickMarkdownFileLocationTests {
    private struct Fixture {
        let root: URL
        let notes: URL
        let source: URL
        let defaults: UserDefaults
        let suiteName: String

        init(markdownRoute: Bool) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("cmux-md-location-\(UUID().uuidString)", isDirectory: true)
                .resolvingSymlinksInPath()
            let docs = root.appendingPathComponent("docs", isDirectory: true)
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            notes = docs.appendingPathComponent("notes.md")
            source = docs.appendingPathComponent("main.swift")
            try "# Notes\n".write(to: notes, atomically: true, encoding: .utf8)
            try "print(1)\n".write(to: source, atomically: true, encoding: .utf8)
            suiteName = "cmux-md-location-\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suiteName))
            FileRouteSettingsStore(defaults: defaults).setMarkdownRouteEnabled(markdownRoute)
        }

        func tearDown() {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func relativeMarkdownPathWithLineOpensTheViewer() throws {
        // Arrange
        let fixture = try Fixture(markdownRoute: true)
        defer { fixture.tearDown() }

        // Act
        let path = CommandClickFileOpenRouter.markdownPathForFileLocation(
            "docs/notes.md:12", cwd: fixture.root.path, defaults: fixture.defaults
        )

        // Assert
        #expect(path == fixture.notes.path)
    }

    @Test func absoluteMarkdownPathWithLineAndColumnOpensTheViewer() throws {
        // Arrange
        let fixture = try Fixture(markdownRoute: true)
        defer { fixture.tearDown() }

        // Act
        let path = CommandClickFileOpenRouter.markdownPathForFileLocation(
            "\(fixture.notes.path):12:4", cwd: nil, defaults: fixture.defaults
        )

        // Assert
        #expect(path == fixture.notes.path)
    }

    @Test func markdownRouteOffLeavesTheLinkAlone() throws {
        // Arrange
        let fixture = try Fixture(markdownRoute: false)
        defer { fixture.tearDown() }

        // Act
        let path = CommandClickFileOpenRouter.markdownPathForFileLocation(
            "docs/notes.md:12", cwd: fixture.root.path, defaults: fixture.defaults
        )

        // Assert
        #expect(path == nil)
    }

    @Test func nonMarkdownFileWithLineIsNotRouted() throws {
        // Arrange
        let fixture = try Fixture(markdownRoute: true)
        defer { fixture.tearDown() }

        // Act
        let path = CommandClickFileOpenRouter.markdownPathForFileLocation(
            "docs/main.swift:3", cwd: fixture.root.path, defaults: fixture.defaults
        )

        // Assert
        #expect(path == nil)
    }

    @Test func markdownPathWithoutLineIsLeftToThePlainPathRoute() throws {
        // Arrange
        let fixture = try Fixture(markdownRoute: true)
        defer { fixture.tearDown() }

        // Act
        let path = CommandClickFileOpenRouter.markdownPathForFileLocation(
            "docs/notes.md", cwd: fixture.root.path, defaults: fixture.defaults
        )

        // Assert
        #expect(path == nil)
    }

    @Test func missingMarkdownFileWithLineIsNotRouted() throws {
        // Arrange
        let fixture = try Fixture(markdownRoute: true)
        defer { fixture.tearDown() }

        // Act
        let path = CommandClickFileOpenRouter.markdownPathForFileLocation(
            "docs/missing.md:12", cwd: fixture.root.path, defaults: fixture.defaults
        )

        // Assert
        #expect(path == nil)
    }

    @Test func webURLWithPortIsNotAMarkdownLocation() throws {
        // Arrange
        let fixture = try Fixture(markdownRoute: true)
        defer { fixture.tearDown() }

        // Act
        let path = CommandClickFileOpenRouter.markdownPathForFileLocation(
            "https://example.com/notes.md:443", cwd: fixture.root.path, defaults: fixture.defaults
        )

        // Assert
        #expect(path == nil)
    }
}
