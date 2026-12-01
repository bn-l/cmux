import Foundation

/// A Markdown viewer theme: a light and a dark set of colours.
///
/// Built only by ``MarkdownThemeParser``, which guarantees both modes exist and
/// every colour and syntax role is present.
public struct MarkdownTheme: Equatable, Sendable {
    /// The file name without `.json`. Unique across built-in and user themes.
    public let id: String
    /// The display name from the file's `name` key.
    public let name: String
    public let light: MarkdownThemeMode
    public let dark: MarkdownThemeMode

    public init(id: String, name: String, light: MarkdownThemeMode, dark: MarkdownThemeMode) {
        self.id = id
        self.name = name
        self.light = light
        self.dark = dark
    }

    public func mode(isDark: Bool) -> MarkdownThemeMode {
        isDark ? dark : light
    }
}

/// One of a theme's two versions.
public struct MarkdownThemeMode: Equatable, Sendable {
    /// The page background. Always opaque.
    public let background: MarkdownThemeColor
    /// When true and the terminal's brightness matches this mode, the viewer
    /// shows the terminal background and computes
    /// ``MarkdownThemeColorRole/followedTerminalRoles`` from it.
    public let followTerminalBackground: Bool
    public let colors: MarkdownThemePalette<MarkdownThemeColorRole>
    public let syntax: MarkdownThemePalette<MarkdownThemeSyntaxRole>
    /// `nil` means: derive diagram colours from ``colors``.
    public let mermaid: MarkdownThemeDiagramStyle?
    /// `nil` means: derive chart colours from ``colors``.
    public let vega: MarkdownThemeDiagramStyle?

    public init(
        background: MarkdownThemeColor,
        followTerminalBackground: Bool,
        colors: MarkdownThemePalette<MarkdownThemeColorRole>,
        syntax: MarkdownThemePalette<MarkdownThemeSyntaxRole>,
        mermaid: MarkdownThemeDiagramStyle?,
        vega: MarkdownThemeDiagramStyle?
    ) {
        self.background = background
        self.followTerminalBackground = followTerminalBackground
        self.colors = colors
        self.syntax = syntax
        self.mermaid = mermaid
        self.vega = vega
    }
}

/// A complete set of colours, one for every case of `Role`.
public struct MarkdownThemePalette<Role: Hashable & CaseIterable & Sendable>: Equatable, Sendable {
    private let values: [Role: MarkdownThemeColor]

    /// Fails unless `values` has a colour for every role.
    public init?(_ values: [Role: MarkdownThemeColor]) {
        guard Role.allCases.allSatisfy({ values[$0] != nil }) else { return nil }
        self.values = values
    }

    /// Always present: the initializer rejects incomplete palettes.
    public subscript(role: Role) -> MarkdownThemeColor {
        values[role]!
    }
}

/// How a mode colours Mermaid diagrams or Vega charts.
public enum MarkdownThemeDiagramStyle: Equatable, Sendable {
    /// One of the library's own themes, by name. For Vega, `default` means
    /// Vega's look with no theme applied.
    case preset(String)
    /// Mermaid `themeVariables` (with Mermaid's `base` theme) or a Vega config
    /// object, passed to the library as is.
    case custom([String: MarkdownThemeJSONValue])

    public static let mermaidPresets: Set<String> = ["default", "neutral", "dark", "forest", "base"]
    public static let vegaPresets: Set<String> = [
        "default", "dark", "excel", "fivethirtyeight", "ggplot2", "googlecharts", "latimes", "powerbi",
        "quartz", "urbaninstitute", "vox", "carbonwhite", "carbong10", "carbong90", "carbong100",
    ]
}

/// A JSON value from a theme file, kept for passing to the page.
public enum MarkdownThemeJSONValue: Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([MarkdownThemeJSONValue])
    case object([String: MarkdownThemeJSONValue])
    case null

    /// The value as a Foundation object for `JSONSerialization`.
    public var foundationObject: Any {
        switch self {
        case .string(let value): value
        case .number(let value): value
        case .bool(let value): value
        case .array(let values): values.map(\.foundationObject)
        case .object(let values): values.mapValues(\.foundationObject)
        case .null: NSNull()
        }
    }
}
