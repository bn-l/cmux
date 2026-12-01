public import Foundation

/// One theme file found on disk, loaded or not.
public struct MarkdownThemeEntry: Equatable, Sendable {
    public enum Source: String, Sendable {
        case builtIn
        case user
    }

    public let id: String
    public let source: Source
    public let fileURL: URL
    /// `nil` when the file has errors.
    public let theme: MarkdownTheme?
    public let issues: [MarkdownThemeIssue]

    public init(id: String, source: Source, fileURL: URL, theme: MarkdownTheme?, issues: [MarkdownThemeIssue]) {
        self.id = id
        self.source = source
        self.fileURL = fileURL
        self.theme = theme
        self.issues = issues
    }

    /// The theme's name, or the id when the file did not load.
    public var displayName: String { theme?.name ?? id }

    /// ``displayName``, with the built-in default's name localized.
    public var localizedDisplayName: String {
        guard source == .builtIn, id == MarkdownThemeCatalog.defaultThemeID else { return displayName }
        return MarkdownThemeText.string("markdownTheme.builtIn.default", defaultValue: "Default")
    }
}

/// Finds and loads Markdown theme files.
///
/// Built-in themes ship in the app at `markdown-viewer/themes/`. User themes
/// live in `markdown-themes/` next to `cmux.json`. A user theme may not reuse a
/// built-in id; such a file is listed with an error instead of replacing the
/// built-in.
public enum MarkdownThemeCatalog {
    public static let defaultThemeID = "default"
    public static let userDirectoryName = "markdown-themes"

    /// `markdown-themes/` inside the directory that holds `cmux.json`.
    public static func userThemesDirectory(settingsDirectory: URL) -> URL {
        settingsDirectory.appendingPathComponent(userDirectoryName, isDirectory: true)
    }

    /// Built-in themes sorted with `default` first, then user themes sorted by
    /// id. A missing directory contributes nothing.
    public static func load(builtInDirectory: URL?, userDirectory: URL?) -> [MarkdownThemeEntry] {
        let builtIns = themeFiles(in: builtInDirectory).map { loadFile($0, source: .builtIn, reservedIDs: []) }
            .sorted { lhs, rhs in
                if lhs.id == defaultThemeID || rhs.id == defaultThemeID { return lhs.id == defaultThemeID && rhs.id != defaultThemeID }
                return lhs.id < rhs.id
            }
        let reserved = Set(builtIns.map(\.id))
        let users = themeFiles(in: userDirectory).map { loadFile($0, source: .user, reservedIDs: reserved) }
            .sorted { $0.id < $1.id }
        return builtIns + users
    }

    /// Loads one file. `reservedIDs` are ids the file may not use (the
    /// built-in ids, for user files).
    public static func loadFile(_ url: URL, source: MarkdownThemeEntry.Source, reservedIDs: Set<String>) -> MarkdownThemeEntry {
        let id = url.deletingPathExtension().lastPathComponent
        if reservedIDs.contains(id) {
            return MarkdownThemeEntry(id: id, source: source, fileURL: url, theme: nil, issues: [
                MarkdownThemeIssue(severity: .error, path: "", message: MarkdownThemeText.format(
                    "markdownTheme.issue.reservedID",
                    defaultValue: "A built-in theme already uses the id \"%@\". Rename the file.",
                    id
                )),
            ])
        }
        let data: Data
        do {
            data = try readCapped(url)
        } catch {
            return MarkdownThemeEntry(id: id, source: source, fileURL: url, theme: nil, issues: [
                MarkdownThemeIssue(severity: .error, path: "", message: MarkdownThemeText.format(
                    "markdownTheme.issue.unreadable",
                    defaultValue: "The file could not be read: %@",
                    error.localizedDescription
                )),
            ])
        }
        let result = MarkdownThemeParser.parse(data, id: id)
        return MarkdownThemeEntry(id: id, source: source, fileURL: url, theme: result.theme, issues: result.issues)
    }

    /// Reads at most one byte more than the size limit, so an oversized file
    /// is reported without reading all of it.
    private static func readCapped(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: MarkdownThemeParser.maximumFileBytes + 1) ?? Data()
    }

    /// Visible `*.json` entries that resolve to regular files. The directory
    /// itself may be a symlink (a themes folder kept with dotfiles):
    /// `contentsOfDirectory(at:)` does not follow one, so it is resolved first.
    private static func themeFiles(in directory: URL?) -> [URL] {
        guard let directory,
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: directory.resolvingSymlinksInPath(),
                  includingPropertiesForKeys: [.isRegularFileKey],
                  options: [.skipsHiddenFiles]
              ) else { return [] }
        return entries.filter { url in
            url.pathExtension.lowercased() == "json"
                && (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }
}
