import CmuxFoundation
import Foundation
import Observation
import os

nonisolated private let markdownThemeLogger = Logger(subsystem: "com.cmuxterm.app", category: "markdown-theme")

/// The `markdown.theme` setting: the theme id new Markdown viewers start with.
enum MarkdownThemeSettings {
    /// UserDefaults / cmux.json key.
    static let key = "markdown.theme"

    static func resolvedDefault(defaults: UserDefaults = .standard) -> String {
        let stored = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? MarkdownThemeCatalog.defaultThemeID : stored
    }

    /// Persists `id` as the default for new viewers; the built-in default
    /// removes the override.
    static func setDefault(_ id: String, defaults: UserDefaults = .standard) {
        if id == MarkdownThemeCatalog.defaultThemeID {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(id, forKey: key)
        }
    }
}

/// The theme a viewer shows for a requested id, and why it differs when the
/// requested theme could not be used.
struct MarkdownThemeLookup: Equatable {
    let theme: MarkdownTheme
    /// Localized reason the built-in default is shown instead, or `nil`.
    let problem: String?
}

/// Built-in themes plus the user's `markdown-themes` folder next to
/// `cmux.json`, reloaded whenever a file in that folder changes.
@MainActor
@Observable
final class MarkdownThemeStore {
    static let shared = MarkdownThemeStore(
        userDirectory: MarkdownThemeCatalog.userThemesDirectory(
            settingsDirectory: URL(fileURLWithPath: CmuxSettingsFileStore.shared.primarySettingsFilePath)
                .deletingLastPathComponent()
        )
    )

    /// Where built-in themes ship inside the app.
    nonisolated static var builtInDirectory: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("markdown-viewer/themes", isDirectory: true)
    }

    /// The built-in `default` theme: the viewer's original look. The app ships
    /// it, so a missing or invalid copy is a broken build.
    nonisolated static let builtInDefaultTheme: MarkdownTheme = {
        guard let directory = builtInDirectory else {
            preconditionFailure("The app bundle has no resource directory for markdown-viewer/themes")
        }
        let entry = MarkdownThemeCatalog.loadFile(
            directory.appendingPathComponent("\(MarkdownThemeCatalog.defaultThemeID).json"),
            source: .builtIn,
            reservedIDs: []
        )
        guard let theme = entry.theme else {
            preconditionFailure("The built-in Markdown theme default.json did not load: \(entry.issues)")
        }
        return theme
    }()

    /// Built-in themes first (`default` leading), then user themes by id,
    /// including files that failed to load.
    private(set) var entries: [MarkdownThemeEntry] = []
    let userDirectory: URL
    private let builtInDirectory: URL?
    @ObservationIgnored private var watcher: RecursivePathWatcher?
    @ObservationIgnored private var watchTask: Task<Void, Never>?

    init(userDirectory: URL, builtInDirectory: URL? = MarkdownThemeStore.builtInDirectory, watchesUserDirectory: Bool = true) {
        self.userDirectory = userDirectory.standardizedFileURL
        self.builtInDirectory = builtInDirectory
        reload()
        if watchesUserDirectory { startWatching() }
    }

    func reload() {
        let loaded = MarkdownThemeCatalog.load(builtInDirectory: builtInDirectory, userDirectory: userDirectory)
        for entry in loaded where !entry.issues.isEmpty {
            let summary = entry.issues.map(\.description).joined(separator: "; ")
            if entry.theme == nil {
                markdownThemeLogger.error("theme \(entry.id, privacy: .public) did not load: \(summary, privacy: .public)")
            } else {
                markdownThemeLogger.notice("theme \(entry.id, privacy: .public) has warnings: \(summary, privacy: .public)")
            }
        }
        if loaded != entries { entries = loaded }
    }

    /// The theme for `id`, or the built-in default with the reason it was used.
    func lookup(_ id: String) -> MarkdownThemeLookup {
        // Built-ins come first, so a user file reusing a built-in id never wins.
        guard let entry = entries.first(where: { $0.id == id }) else {
            return MarkdownThemeLookup(theme: Self.builtInDefaultTheme, problem: String(
                format: String(
                    localized: "markdown.theme.problem.missing",
                    defaultValue: "The Markdown theme \"%@\" was not found. Showing the default theme."
                ),
                id
            ))
        }
        guard let theme = entry.theme else {
            return MarkdownThemeLookup(theme: Self.builtInDefaultTheme, problem: String(
                format: String(
                    localized: "markdown.theme.problem.invalid",
                    defaultValue: "The Markdown theme \"%@\" has errors, so the default theme is shown. %@"
                ),
                id,
                entry.issues.first(where: { $0.severity == .error })?.description ?? ""
            ))
        }
        return MarkdownThemeLookup(theme: theme, problem: nil)
    }

    /// The display name shown in pickers. The built-in default is localized.
    static func displayName(_ entry: MarkdownThemeEntry) -> String {
        guard entry.source == .builtIn, entry.id == MarkdownThemeCatalog.defaultThemeID else { return entry.displayName }
        return String(localized: "markdown.theme.builtIn.default", defaultValue: "Default")
    }

    func stopWatching() async {
        watchTask?.cancel()
        watchTask = nil
        await watcher?.stop()
        watcher = nil
    }

    /// Watches the folder that holds the themes folder (so the themes folder
    /// itself may be created or removed later) and reloads on changes inside it.
    private func startWatching() {
        let parent = userDirectory.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parent.path) else {
            markdownThemeLogger.notice("not watching Markdown themes: \(parent.path, privacy: .public) does not exist")
            return
        }
        let prefixes = Set([userDirectory.path, userDirectory.resolvingSymlinksInPath().path])
        guard let watcher = RecursivePathWatcher(paths: [parent.path], eventFilter: { change in
            change.requiresFullRescan || change.paths.contains { path in
                prefixes.contains { path == $0 || path.hasPrefix($0 + "/") }
            }
        }) else {
            markdownThemeLogger.error("could not watch Markdown themes in \(parent.path, privacy: .public)")
            return
        }
        self.watcher = watcher
        watchTask = Task { @MainActor [weak self] in
            for await _ in watcher.events {
                self?.reload()
            }
        }
    }
}
