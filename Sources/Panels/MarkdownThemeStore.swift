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

    /// The canonical path of an existing file, with every symlink resolved.
    private nonisolated static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Why `cmux markdown open --theme <id>` cannot use `id`, or `nil` when it
    /// can: an unknown id, or a theme file with errors.
    func reasonThemeCannotOpen(_ id: String) -> String? {
        guard let entry = entries.first(where: { $0.id == id }) else {
            return String(
                format: String(localized: "markdown.theme.open.unknown", defaultValue: "Unknown Markdown theme '%@'. Available: %@"),
                id,
                entries.filter { $0.theme != nil }.map(\.id).joined(separator: ", ")
            )
        }
        guard entry.theme == nil else { return nil }
        return String(
            format: String(localized: "markdown.theme.open.invalid", defaultValue: "The Markdown theme '%@' has errors: %@"),
            id,
            entry.issues.filter { $0.severity == .error }.map(\.description).joined(separator: "; ")
        )
    }

    func stopWatching() async {
        watchTask?.cancel()
        watchTask = nil
        await watcher?.stop()
        watcher = nil
    }

    /// Watches the folder that holds the themes folder (so the themes folder
    /// itself may be created or removed later) and reloads on changes inside
    /// it. File events report resolved paths, so the filter matches the
    /// resolved parent plus the folder name; a themes folder that is itself a
    /// symlink (dotfiles) is also watched at its target.
    private func startWatching() {
        let parent = userDirectory.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parent.path) else {
            markdownThemeLogger.notice("not watching Markdown themes: \(parent.path, privacy: .public) does not exist")
            return
        }
        // `realpath`, not `URL.resolvingSymlinksInPath()`: the latter strips
        // `/private`, while file events report `/private/var/…`.
        let resolvedParent = Self.realPath(parent.path) ?? parent.path
        let target = Self.realPath(userDirectory.path)
        let prefixes = Set([userDirectory.path, resolvedParent + "/" + userDirectory.lastPathComponent] + [target].compactMap { $0 })
        var watchedPaths = [resolvedParent]
        if let target, !target.hasPrefix(resolvedParent + "/") {
            watchedPaths.append(target)
        }
        guard let watcher = RecursivePathWatcher(paths: watchedPaths, eventFilter: { change in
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
