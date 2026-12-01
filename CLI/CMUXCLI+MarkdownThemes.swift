import CmuxFoundation
import Foundation

/// `cmux markdown theme …`: finds, prints and checks Markdown viewer theme
/// files. Runs without the app.
extension CMUXCLI {
    func runMarkdownThemeCommand(commandArgs: [String], jsonOutput: Bool) throws {
        let wantsJSON = jsonOutput || commandArgs.contains("--json")
        let strict = commandArgs.contains("--strict")
        let arguments = commandArgs.filter { $0 != "--json" && $0 != "--strict" }
        guard let subcommand = arguments.first else {
            throw CLIError(message: themeText("cli.markdownTheme.usage", "Usage: cmux markdown theme <path|list|show <id>|validate [--strict] <file>>"), exitCode: 2)
        }
        let operands = Array(arguments.dropFirst())
        if strict && subcommand != "validate" {
            throw CLIError(message: themeText("cli.markdownTheme.strictOnlyValidate", "--strict only applies to 'cmux markdown theme validate'."), exitCode: 2)
        }
        switch subcommand {
        case "path":
            try requireThemeOperands(operands, count: 0)
            print(userMarkdownThemesDirectory.path)
        case "list":
            try requireThemeOperands(operands, count: 0)
            printMarkdownThemeList(loadMarkdownThemeEntries(), json: wantsJSON)
        case "show":
            try requireThemeOperands(operands, count: 1)
            let entries = loadMarkdownThemeEntries()
            guard let entry = entries.first(where: { $0.id == operands[0] }) else {
                throw CLIError(message: String(
                    format: themeText("cli.markdownTheme.unknownTheme", "No Markdown theme '%@'. Available: %@"),
                    operands[0],
                    entries.map(\.id).joined(separator: ", ")
                ))
            }
            FileHandle.standardOutput.write(try Data(contentsOf: entry.fileURL))
        case "validate":
            try requireThemeOperands(operands, count: 1)
            try validateMarkdownTheme(at: operands[0], strict: strict, json: wantsJSON)
        default:
            throw CLIError(
                message: String(
                    format: themeText("cli.markdownTheme.unknownSubcommand", "Unknown 'markdown theme' subcommand '%@'. Run 'cmux markdown --help'."),
                    subcommand
                ),
                exitCode: 2
            )
        }
    }

    /// `~/.config/cmux/markdown-themes`, next to `cmux.json`.
    var userMarkdownThemesDirectory: URL {
        MarkdownThemeCatalog.userThemesDirectory(
            settingsDirectory: FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/cmux", isDirectory: true)
        )
    }

    private func loadMarkdownThemeEntries() -> [MarkdownThemeEntry] {
        MarkdownThemeCatalog.load(
            builtInDirectory: bundledResourceDirectory("markdown-viewer/themes"),
            userDirectory: userMarkdownThemesDirectory
        )
    }

    private func printMarkdownThemeList(_ entries: [MarkdownThemeEntry], json: Bool) {
        if json {
            print(jsonString(entries.map { entry -> [String: Any] in
                [
                    "id": entry.id,
                    "name": entry.displayName,
                    "source": entry.source.rawValue,
                    "path": entry.fileURL.path,
                    "loaded": entry.theme != nil,
                    "errors": entry.issues.filter { $0.severity == .error }.map(Self.issueObject),
                    "warnings": entry.issues.filter { $0.severity == .warning }.map(Self.issueObject),
                ]
            }))
            return
        }
        let width = entries.map(\.id.count).max() ?? 0
        let builtInLabel = themeText("cli.markdownTheme.source.builtIn", "built-in")
        let userLabel = themeText("cli.markdownTheme.source.user", "user")
        let sourceWidth = max(builtInLabel.count, userLabel.count)
        for entry in entries {
            let errors = entry.issues.filter { $0.severity == .error }.count
            let warnings = entry.issues.filter { $0.severity == .warning }.count
            let status = entry.theme == nil
                ? String(format: themeText("cli.markdownTheme.status.errors", "errors: %d"), errors)
                : warnings > 0
                    ? String(format: themeText("cli.markdownTheme.status.warnings", "warnings: %d"), warnings)
                    : themeText("cli.markdownTheme.status.ok", "ok")
            let source = (entry.source == .builtIn ? builtInLabel : userLabel)
                .padding(toLength: sourceWidth, withPad: " ", startingAt: 0)
            print([entry.id.padding(toLength: width, withPad: " ", startingAt: 0), source, status, entry.displayName].joined(separator: "  "))
        }
    }

    /// Prints every problem in a theme file. Exits 1 on errors, or with
    /// `strict` also on warnings. `-` reads standard input (id `stdin`).
    private func validateMarkdownTheme(at path: String, strict: Bool, json: Bool) throws {
        let fromStdin = path == "-"
        let fileURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        let id = fromStdin ? "stdin" : fileURL.deletingPathExtension().lastPathComponent
        let result: MarkdownThemeParseResult
        if fromStdin {
            result = MarkdownThemeParser.parse(FileHandle.standardInput.readDataToEndOfFile(), id: id)
        } else {
            guard FileManager.default.isReadableFile(atPath: fileURL.path) else {
                throw CLIError(message: String(format: themeText("cli.markdownTheme.unreadable", "Cannot read '%@'."), fileURL.path))
            }
            // Files in the user themes folder may not reuse a built-in id.
            let inUserFolder = fileURL.deletingLastPathComponent().resolvingSymlinksInPath().path
                == userMarkdownThemesDirectory.resolvingSymlinksInPath().path
            let reserved = inUserFolder
                ? Set(MarkdownThemeCatalog.load(builtInDirectory: bundledResourceDirectory("markdown-viewer/themes"), userDirectory: nil).map(\.id))
                : []
            let entry = MarkdownThemeCatalog.loadFile(fileURL, source: .user, reservedIDs: reserved)
            result = MarkdownThemeParseResult(theme: entry.theme, issues: entry.issues)
        }
        let failed = !result.errors.isEmpty || (strict && !result.warnings.isEmpty)
        if json {
            print(jsonString([
                "file": fromStdin ? "-" : fileURL.path,
                "id": id,
                "valid": result.errors.isEmpty,
                // Contrast needs a complete theme, so it is only checked once there are no errors.
                "contrast_checked": result.errors.isEmpty,
                "errors": result.errors.map(Self.issueObject),
                "warnings": result.warnings.map(Self.issueObject),
            ] as [String: Any]))
        } else {
            result.issues.forEach { print($0.description) }
            if !result.errors.isEmpty {
                print(themeText("cli.markdownTheme.contrastSkipped", "Contrast is not checked until the errors are fixed."))
            }
            print(String(
                format: themeText("cli.markdownTheme.summary", "%@: %d errors, %d warnings"),
                fromStdin ? "-" : fileURL.path,
                result.errors.count,
                result.warnings.count
            ))
        }
        if failed {
            throw CLIError(message: themeText("cli.markdownTheme.validateFailed", "The theme did not pass validation."))
        }
    }

    private static func issueObject(_ issue: MarkdownThemeIssue) -> [String: String] {
        ["path": issue.path, "message": issue.message]
    }

    private func requireThemeOperands(_ operands: [String], count: Int) throws {
        guard operands.count == count else {
            throw CLIError(message: themeText("cli.markdownTheme.usage", "Usage: cmux markdown theme <path|list|show <id>|validate [--strict] <file>>"), exitCode: 2)
        }
    }

    private func themeText(_ key: StaticString, _ defaultValue: String) -> String {
        String(localized: key, defaultValue: String.LocalizationValue(stringLiteral: defaultValue))
    }
}
