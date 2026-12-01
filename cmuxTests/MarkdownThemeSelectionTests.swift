import CmuxFoundation
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// How a theme is chosen: `cmux.json`, the store's lookups and folder
/// watching, and viewers following or overriding the default.
@MainActor
@Suite(.serialized)
struct MarkdownThemeSelectionTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-theme-selection-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func writeTheme(_ id: String, seed: Int = 0, name: String = "Fixture", in directory: URL) throws {
        try JSONSerialization.data(withJSONObject: MarkdownThemeFixture.json(name: name, seed: seed))
            .write(to: directory.appendingPathComponent("\(id).json"))
    }

    /// The Markdown defaults these tests write, plus the settings file store's
    /// bookkeeping, restored after each test.
    private static let preservedKeys = [
        MarkdownThemeSettings.key,
        MarkdownFontSizeSettings.key,
        MarkdownFontFamily.key,
        MarkdownMaxWidthSettings.key,
        "cmux.settingsFile.backups.v1",
        "cmux.settingsFile.importedManagedDefaults.v1",
    ]

    private func preservingThemeDefault(_ body: () async throws -> Void) async rethrows {
        let defaults = UserDefaults.standard
        let saved = Self.preservedKeys.map { ($0, defaults.object(forKey: $0)) }
        defer {
            for (key, value) in saved {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
        }
        defaults.removeObject(forKey: MarkdownThemeSettings.key)
        try await body()
    }

    private func waitFor(_ description: String, _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("timed out after 10 s waiting for \(description)")
    }

    // MARK: - cmux.json

    @Test
    func settingsFileSetsTheThemeDefaultAndRejectsInvalidIDs() async throws {
        try await preservingThemeDefault {
            let directory = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let settingsFile = directory.appendingPathComponent("cmux.json")
            for (value, expected) in [("\"solarized-dark\"", "solarized-dark"), ("\"Bad Name\"", nil), ("42", nil), ("\"-x\"", nil)] as [(String, String?)] {
                UserDefaults.standard.removeObject(forKey: MarkdownThemeSettings.key)
                try Data("{ \"markdown\": { \"theme\": \(value) } }".utf8).write(to: settingsFile)

                let store = KeyboardShortcutSettingsFileStore(
                    primaryPath: settingsFile.path,
                    fallbackPath: nil,
                    additionalFallbackPaths: [],
                    startWatching: false
                )

                withExtendedLifetime(store) {
                    #expect(UserDefaults.standard.string(forKey: MarkdownThemeSettings.key) == expected, "cmux.json theme \(value)")
                }
            }
        }
    }

    // MARK: - Store

    @Test
    func lookupFallsBackToTheDefaultAndSaysWhy() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try writeTheme("mine", in: directory)
        try Data("{ broken".utf8).write(to: directory.appendingPathComponent("broken.json"))
        try writeTheme("default", seed: 3, in: directory)
        let store = MarkdownThemeStore(userDirectory: directory, watchesUserDirectory: false)

        #expect(store.lookup("default") == MarkdownThemeLookup(theme: MarkdownThemeStore.builtInDefaultTheme, problem: nil),
                "a user default.json must not replace the built-in theme")
        #expect(store.lookup("mine").problem == nil)
        #expect(store.lookup("mine").theme.name == "Fixture")
        let missing = store.lookup("nope")
        #expect(missing.theme == MarkdownThemeStore.builtInDefaultTheme)
        #expect(missing.problem?.contains("\"nope\"") == true)
        let broken = store.lookup("broken")
        #expect(broken.theme == MarkdownThemeStore.builtInDefaultTheme)
        #expect(broken.problem?.contains("JSON") == true, "\(broken.problem ?? "nil")")

        #expect(store.reasonThemeCannotOpen("mine") == nil)
        #expect(store.reasonThemeCannotOpen("default") == nil)
        #expect(store.reasonThemeCannotOpen("nope")?.contains("default, mine") == true, "\(store.reasonThemeCannotOpen("nope") ?? "")")
        #expect(store.reasonThemeCannotOpen("broken")?.contains("errors") == true)
    }

    @Test
    func storeFollowsTheThemesFolderAsFilesAppearChangeAndDisappear() async throws {
        let parent = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: parent) }
        // The themes folder does not exist yet when the store starts.
        let themes = parent.appendingPathComponent("markdown-themes", isDirectory: true)
        let store = MarkdownThemeStore(userDirectory: themes, watchesUserDirectory: true)

        try FileManager.default.createDirectory(at: themes, withIntermediateDirectories: true)
        try writeTheme("live", name: "First", in: themes)
        try await waitFor("the new theme to load") { store.entries.contains { $0.id == "live" && $0.theme?.name == "First" } }

        // Rewrite in place (not an atomic rename), as editors and `>` do.
        let handle = try FileHandle(forWritingTo: themes.appendingPathComponent("live.json"))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: JSONSerialization.data(withJSONObject: MarkdownThemeFixture.json(name: "Second")))
        try handle.close()
        try await waitFor("the edited theme to reload") { store.entries.contains { $0.id == "live" && $0.theme?.name == "Second" } }

        try FileManager.default.removeItem(at: themes.appendingPathComponent("live.json"))
        try await waitFor("the deleted theme to go") { !store.entries.contains { $0.id == "live" } }
        #expect(store.lookup("live").problem != nil)

        await store.stopWatching()
    }

    @Test
    func storeFollowsAThemesFolderThatIsASymlinkElsewhere() async throws {
        // Arrange: ~/.config/cmux/markdown-themes -> a dotfiles checkout.
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = root.appendingPathComponent("config", isDirectory: true)
        let dotfiles = root.appendingPathComponent("dotfiles/themes", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        let themes = config.appendingPathComponent("markdown-themes")
        try FileManager.default.createSymbolicLink(at: themes, withDestinationURL: dotfiles)
        let store = MarkdownThemeStore(userDirectory: themes, watchesUserDirectory: true)

        // Act: edit the file where it really lives.
        try writeTheme("linked", name: "Through the link", in: dotfiles)

        // Assert
        try await waitFor("the theme written behind the symlink to load") {
            store.entries.contains { $0.id == "linked" && $0.theme?.name == "Through the link" }
        }
        await store.stopWatching()
    }

    // MARK: - Viewers

    @Test
    func viewersFollowTheDefaultUntilGivenTheirOwnTheme() async throws {
        try await preservingThemeDefault {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-theme-follow-\(UUID().uuidString).md")
            try Data("# Follow\n".utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let following = MarkdownPanel(workspaceId: UUID(), filePath: file.path)
            let customised = MarkdownPanel(workspaceId: UUID(), filePath: file.path)
            let opened = MarkdownPanel(workspaceId: UUID(), filePath: file.path, themeID: "from-cli", themeAppearance: .dark)
            defer { following.close(); customised.close(); opened.close() }
            #expect(following.themeID == "default")
            #expect(opened.themeID == "from-cli")
            #expect(opened.themeAppearance == .dark)
            #expect(customised.setThemeID("mine"))

            MarkdownThemeSettings.setDefault("other")
            try await waitFor("the following viewer to adopt the new default") { following.themeID == "other" }

            #expect(customised.themeID == "mine")
            #expect(opened.themeID == "from-cli")
            MarkdownThemeSettings.setDefault("default")
            #expect(UserDefaults.standard.object(forKey: MarkdownThemeSettings.key) == nil,
                    "choosing the built-in default removes the override")
        }
    }

    @Test
    func setAsDefaultAndResetIncludeTheTheme() async throws {
        try await preservingThemeDefault {
            MarkdownTypographyDefaults.setDefault(fontSize: 15, fontFamily: "", maxContentWidth: 980, themeID: "chosen")
            #expect(MarkdownThemeSettings.resolvedDefault() == "chosen")
            MarkdownTypographyDefaults.resetToBuiltInDefaults()
            #expect(MarkdownThemeSettings.resolvedDefault() == "default")
        }
    }
}
