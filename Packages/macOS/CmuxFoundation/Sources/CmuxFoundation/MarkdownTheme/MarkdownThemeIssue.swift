import Foundation

/// A problem found in a Markdown theme file.
///
/// Errors stop the theme from loading. Warnings (low contrast) do not.
public struct MarkdownThemeIssue: Equatable, Sendable, CustomStringConvertible {
    public enum Severity: String, Sendable {
        case error
        case warning
    }

    public let severity: Severity
    /// Dotted key path inside the file, such as `dark.syntax.builtIn`. Empty
    /// for problems with the whole file.
    public let path: String
    /// Localized explanation.
    public let message: String

    public init(severity: Severity, path: String, message: String) {
        self.severity = severity
        self.path = path
        self.message = message
    }

    /// `error: dark.colors.link: "red" is not a hex colour …`
    public var description: String {
        let label = switch severity {
        case .error: MarkdownThemeText.string("markdownTheme.severity.error", defaultValue: "error")
        case .warning: MarkdownThemeText.string("markdownTheme.severity.warning", defaultValue: "warning")
        }
        return path.isEmpty ? "\(label): \(message)" : "\(label): \(path): \(message)"
    }
}

/// Localized theme messages. The keys live in the app's
/// `Resources/Localizable.xcstrings` (CmuxFoundation declares no resources), so
/// they resolve from the main bundle in the app and the bundled CLI.
enum MarkdownThemeText {
    static func string(_ key: StaticString, defaultValue: String) -> String {
        String(localized: key, defaultValue: String.LocalizationValue(stringLiteral: defaultValue), bundle: .main)
    }

    static func format(_ key: StaticString, defaultValue: String, _ arguments: any CVarArg...) -> String {
        String(format: string(key, defaultValue: defaultValue), locale: Locale.current, arguments: arguments)
    }
}
