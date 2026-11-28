public import Foundation

/// The outcome of reading one theme file.
public struct MarkdownThemeParseResult: Equatable, Sendable {
    /// The theme, or `nil` when the file has errors.
    public let theme: MarkdownTheme?
    /// Errors first, then warnings, each in file order.
    public let issues: [MarkdownThemeIssue]

    public init(theme: MarkdownTheme?, issues: [MarkdownThemeIssue]) {
        self.theme = theme
        self.issues = issues
    }

    public var errors: [MarkdownThemeIssue] { issues.filter { $0.severity == .error } }
    public var warnings: [MarkdownThemeIssue] { issues.filter { $0.severity == .warning } }
}

/// Reads and checks Markdown theme files.
///
/// A theme file is a JSON object with `name`, `light` and `dark`; each mode has
/// `background`, optional `followTerminalBackground`, complete `colors` and
/// `syntax` objects, and optional `mermaid` and `vega` objects. Colours are hex
/// only. Unknown keys are errors so typos are caught. No string anywhere may
/// contain `url(`, `@import`, `expression(` or `://`: theme values reach CSS
/// and diagram styles, where those would let the viewer load remote content.
public enum MarkdownThemeParser {
    public static let maximumFileBytes = 256 * 1024
    /// WCAG AA for normal text. Lower ratios are reported as warnings.
    public static let minimumContrast = 4.5
    public static let maximumNameLength = 80
    static let maximumVegaDepth = 12
    static let forbiddenFragments = ["url(", "@import", "expression(", "://"]

    /// Theme ids are file names without `.json`: lowercase letters, digits and
    /// hyphens, 1–64 characters, not starting with a hyphen.
    public static func isValidID(_ id: String) -> Bool {
        guard (1...64).contains(id.count), id.first != "-" else { return false }
        return id.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    public static func parse(_ data: Data, id: String) -> MarkdownThemeParseResult {
        var walker = Walker()
        if data.count > maximumFileBytes {
            walker.error("", MarkdownThemeText.format(
                "markdownTheme.issue.fileTooLarge",
                defaultValue: "The file is larger than %d KB.",
                maximumFileBytes / 1024
            ))
            return walker.result(theme: nil)
        }
        if !isValidID(id) {
            walker.error("", MarkdownThemeText.format(
                "markdownTheme.issue.invalidID",
                defaultValue: "\"%@\" is not a valid theme id. Name the file with lowercase letters, digits and hyphens (up to 64, not starting with a hyphen), ending in .json.",
                id
            ))
        }
        let root: MarkdownThemeJSONValue
        do {
            root = MarkdownThemeJSONValue(foundation: try JSONSerialization.jsonObject(with: data))
        } catch {
            let detail = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription
            walker.error("", MarkdownThemeText.format(
                "markdownTheme.issue.invalidJSON",
                defaultValue: "The file is not valid JSON: %@",
                detail
            ))
            return walker.result(theme: nil)
        }
        walker.scanForbiddenText(root, path: "")
        let theme = walker.theme(root, id: id)
        guard walker.issues.isEmpty, let theme else { return walker.result(theme: nil) }
        walker.issues = contrastWarnings(theme)
        return walker.result(theme: theme)
    }

    /// Text/background pairs below ``minimumContrast``, for both modes.
    ///
    /// Checked pairs: `text`, `mutedText`, `link`, `heading` and the status
    /// colours (`success`, `attention`, `danger`, `done`) on `background`;
    /// `text` on `inlineCodeBackground`; `link` on `mutedBackground` (striped
    /// table rows); each syntax text colour on `mutedBackground` (the code
    /// block); `additionText` and `deletionText` on their own backgrounds.
    /// Transparent colours are painted over what they sit on first.
    public static func contrastWarnings(_ theme: MarkdownTheme) -> [MarkdownThemeIssue] {
        var warnings: [MarkdownThemeIssue] = []
        for (modeName, mode) in [("light", theme.light), ("dark", theme.dark)] {
            let page = mode.background
            let codeBlock = mode.colors[.mutedBackground].composited(over: page)
            func check(_ path: String, _ foreground: MarkdownThemeColor, on background: MarkdownThemeColor, named backgroundName: String) {
                let ratio = foreground.composited(over: background).contrastRatio(with: background)
                guard ratio < minimumContrast else { return }
                warnings.append(MarkdownThemeIssue(
                    severity: .warning,
                    path: "\(modeName).\(path)",
                    message: MarkdownThemeText.format(
                        "markdownTheme.issue.lowContrast",
                        defaultValue: "Contrast %.2f:1 against %@ is below %.1f:1.",
                        ratio, backgroundName, minimumContrast
                    )
                ))
            }
            for role: MarkdownThemeColorRole in [.text, .mutedText, .link, .heading, .success, .attention, .danger, .done] {
                check("colors.\(role.rawValue)", mode.colors[role], on: page, named: "background")
            }
            check("colors.link", mode.colors[.link], on: codeBlock, named: "colors.mutedBackground")
            check(
                "colors.text",
                mode.colors[.text],
                on: mode.colors[.inlineCodeBackground].composited(over: page),
                named: "colors.inlineCodeBackground"
            )
            for role in MarkdownThemeSyntaxRole.allCases where !role.isBackground {
                switch role {
                case .additionText:
                    check("syntax.additionText", mode.syntax[role],
                          on: mode.syntax[.additionBackground].composited(over: codeBlock), named: "syntax.additionBackground")
                case .deletionText:
                    check("syntax.deletionText", mode.syntax[role],
                          on: mode.syntax[.deletionBackground].composited(over: codeBlock), named: "syntax.deletionBackground")
                default:
                    check("syntax.\(role.rawValue)", mode.syntax[role], on: codeBlock, named: "colors.mutedBackground")
                }
            }
        }
        return warnings
    }
}

/// Collects issues while walking a decoded theme file.
private struct Walker {
    var issues: [MarkdownThemeIssue] = []

    mutating func error(_ path: String, _ message: String) {
        issues.append(MarkdownThemeIssue(severity: .error, path: path, message: message))
    }

    func result(theme: MarkdownTheme?) -> MarkdownThemeParseResult {
        MarkdownThemeParseResult(
            theme: theme,
            issues: issues.filter { $0.severity == .error } + issues.filter { $0.severity == .warning }
        )
    }

    private static func join(_ path: String, _ key: String) -> String {
        path.isEmpty ? key : "\(path).\(key)"
    }

    mutating func scanForbiddenText(_ value: MarkdownThemeJSONValue, path: String) {
        func isForbidden(_ text: String) -> Bool {
            let lowered = text.lowercased()
            return MarkdownThemeParser.forbiddenFragments.contains { lowered.contains($0) }
        }
        let message = MarkdownThemeText.string(
            "markdownTheme.issue.forbiddenText",
            defaultValue: "Text containing url(, @import, expression( or :// is not allowed in a theme."
        )
        switch value {
        case .string(let text) where isForbidden(text):
            error(path, message)
        case .array(let values):
            for (index, element) in values.enumerated() {
                scanForbiddenText(element, path: "\(path)[\(index)]")
            }
        case .object(let members):
            for key in members.keys.sorted() {
                let childPath = Self.join(path, key)
                if isForbidden(key) { error(childPath, message) }
                scanForbiddenText(members[key]!, path: childPath)
            }
        default:
            break
        }
    }

    /// Returns the object's members after reporting unknown keys and missing
    /// required keys, or `nil` (with an error) when `value` is not an object.
    mutating func object(
        _ value: MarkdownThemeJSONValue?,
        at path: String,
        required: [String],
        optional: [String] = []
    ) -> [String: MarkdownThemeJSONValue]? {
        guard case .object(let members)? = value else {
            error(path, MarkdownThemeText.string("markdownTheme.issue.expectedObject", defaultValue: "Expected an object."))
            return nil
        }
        let allowed = Set(required + optional)
        for key in members.keys.sorted() where !allowed.contains(key) {
            error(Self.join(path, key), MarkdownThemeText.string("markdownTheme.issue.unknownKey", defaultValue: "Unknown key."))
        }
        for key in required where members[key] == nil {
            error(Self.join(path, key), MarkdownThemeText.string("markdownTheme.issue.missingKey", defaultValue: "Missing required key."))
        }
        return members
    }

    mutating func color(_ value: MarkdownThemeJSONValue?, at path: String) -> MarkdownThemeColor? {
        guard let value else { return nil }
        guard case .string(let text) = value, let color = MarkdownThemeColor(hex: text) else {
            let shown: String = if case .string(let text) = value { text } else { String(describing: value.foundationObject) }
            error(path, MarkdownThemeText.format(
                "markdownTheme.issue.invalidColor",
                defaultValue: "\"%@\" is not a hex colour (#rgb, #rrggbb or #rrggbbaa).",
                String(shown.prefix(80))
            ))
            return nil
        }
        return color
    }

    mutating func theme(_ root: MarkdownThemeJSONValue, id: String) -> MarkdownTheme? {
        guard let members = object(root, at: "", required: ["name", "light", "dark"]) else { return nil }
        let name = self.name(members["name"])
        let light = members["light"].flatMap { mode($0, at: "light") }
        let dark = members["dark"].flatMap { mode($0, at: "dark") }
        guard let name, let light, let dark else { return nil }
        return MarkdownTheme(id: id, name: name, light: light, dark: dark)
    }

    private mutating func name(_ value: MarkdownThemeJSONValue?) -> String? {
        guard let value else { return nil }
        let trimmed: String? = if case .string(let text) = value { text.trimmingCharacters(in: .whitespacesAndNewlines) } else { nil }
        guard let trimmed,
              (1...MarkdownThemeParser.maximumNameLength).contains(trimmed.count),
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            error("name", MarkdownThemeText.format(
                "markdownTheme.issue.invalidName",
                defaultValue: "The name must be text of 1 to %d characters with no control characters.",
                MarkdownThemeParser.maximumNameLength
            ))
            return nil
        }
        return trimmed
    }

    private mutating func mode(_ value: MarkdownThemeJSONValue, at path: String) -> MarkdownThemeMode? {
        guard let members = object(
            value,
            at: path,
            required: ["background", "colors", "syntax"],
            optional: ["followTerminalBackground", "mermaid", "vega"]
        ) else { return nil }

        let backgroundPath = Self.join(path, "background")
        var background = color(members["background"], at: backgroundPath)
        if let opaque = background, !opaque.isOpaque {
            error(backgroundPath, MarkdownThemeText.string(
                "markdownTheme.issue.backgroundNotOpaque",
                defaultValue: "The background must be opaque."
            ))
            background = nil
        }

        var followTerminalBackground = false
        if let follow = members["followTerminalBackground"] {
            if case .bool(let flag) = follow {
                followTerminalBackground = flag
            } else {
                error(Self.join(path, "followTerminalBackground"), MarkdownThemeText.string(
                    "markdownTheme.issue.expectedBool",
                    defaultValue: "Expected true or false."
                ))
            }
        }

        let colors: MarkdownThemePalette<MarkdownThemeColorRole>? = palette(members["colors"], at: Self.join(path, "colors"))
        let syntax: MarkdownThemePalette<MarkdownThemeSyntaxRole>? = palette(members["syntax"], at: Self.join(path, "syntax"))
        let mermaid = members["mermaid"].map { diagram($0, at: Self.join(path, "mermaid"), isMermaid: true) }
        let vega = members["vega"].map { diagram($0, at: Self.join(path, "vega"), isMermaid: false) }

        guard let background, let colors, let syntax,
              mermaid.map({ $0 != nil }) ?? true,
              vega.map({ $0 != nil }) ?? true else { return nil }
        return MarkdownThemeMode(
            background: background,
            followTerminalBackground: followTerminalBackground,
            colors: colors,
            syntax: syntax,
            mermaid: mermaid ?? nil,
            vega: vega ?? nil
        )
    }

    private mutating func palette<Role: RawRepresentable & Hashable & CaseIterable & Sendable>(
        _ value: MarkdownThemeJSONValue?,
        at path: String
    ) -> MarkdownThemePalette<Role>? where Role.RawValue == String {
        guard let value else { return nil }
        guard let members = object(value, at: path, required: Role.allCases.map(\.rawValue)) else { return nil }
        var colors: [Role: MarkdownThemeColor] = [:]
        for role in Role.allCases {
            if let parsed = color(members[role.rawValue], at: Self.join(path, role.rawValue)) {
                colors[role] = parsed
            }
        }
        return MarkdownThemePalette(colors)
    }

    private mutating func diagram(
        _ value: MarkdownThemeJSONValue,
        at path: String,
        isMermaid: Bool
    ) -> MarkdownThemeDiagramStyle? {
        let customKey = isMermaid ? "variables" : "config"
        guard let members = object(value, at: path, required: [], optional: ["preset", customKey]) else { return nil }
        guard (members["preset"] == nil) != (members[customKey] == nil) else {
            error(path, MarkdownThemeText.format(
                "markdownTheme.issue.diagramStyleExclusive",
                defaultValue: "Set exactly one of \"preset\" or \"%@\".",
                customKey
            ))
            return nil
        }
        if let preset = members["preset"] {
            let presets = isMermaid ? MarkdownThemeDiagramStyle.mermaidPresets : MarkdownThemeDiagramStyle.vegaPresets
            guard case .string(let name) = preset, presets.contains(name) else {
                error(Self.join(path, "preset"), MarkdownThemeText.format(
                    "markdownTheme.issue.unknownPreset",
                    defaultValue: "Unknown preset. Use one of: %@.",
                    presets.sorted().joined(separator: ", ")
                ))
                return nil
            }
            return .preset(name)
        }
        let customPath = Self.join(path, customKey)
        guard case .object(let custom)? = members[customKey] else {
            error(customPath, MarkdownThemeText.string("markdownTheme.issue.expectedObject", defaultValue: "Expected an object."))
            return nil
        }
        let before = issues.count
        if isMermaid {
            checkMermaidVariables(custom, at: customPath)
        } else {
            checkVegaConfig(.object(custom), at: customPath, depth: 0)
        }
        return issues.count == before ? .custom(custom) : nil
    }

    private mutating func checkMermaidVariables(_ variables: [String: MarkdownThemeJSONValue], at path: String) {
        for key in variables.keys.sorted() {
            let childPath = Self.join(path, key)
            let isIdentifier = key.first?.isLetter == true && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            switch variables[key]! {
            case .bool where isIdentifier:
                continue
            case .string(let text) where isIdentifier && MarkdownThemeColor(hex: text) != nil:
                continue
            default:
                error(childPath, MarkdownThemeText.string(
                    "markdownTheme.issue.mermaidVariable",
                    defaultValue: "Mermaid variables must be named with letters and digits and set to a hex colour or true/false."
                ))
            }
        }
    }

    private mutating func checkVegaConfig(_ value: MarkdownThemeJSONValue, at path: String, depth: Int) {
        guard depth <= MarkdownThemeParser.maximumVegaDepth else {
            error(path, MarkdownThemeText.format(
                "markdownTheme.issue.vegaTooDeep",
                defaultValue: "The Vega config is nested more than %d levels deep.",
                MarkdownThemeParser.maximumVegaDepth
            ))
            return
        }
        switch value {
        case .array(let values):
            for (index, element) in values.enumerated() {
                checkVegaConfig(element, at: "\(path)[\(index)]", depth: depth + 1)
            }
        case .object(let members):
            for key in members.keys.sorted() {
                let childPath = Self.join(path, key)
                if ["url", "href", "src"].contains(key.lowercased()) {
                    error(childPath, MarkdownThemeText.string(
                        "markdownTheme.issue.vegaReference",
                        defaultValue: "Keys named url, href or src are not allowed in a Vega config."
                    ))
                    continue
                }
                checkVegaConfig(members[key]!, at: childPath, depth: depth + 1)
            }
        default:
            break
        }
    }
}

extension MarkdownThemeJSONValue {
    /// Converts a `JSONSerialization` result, telling booleans from numbers.
    init(foundation value: Any) {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            self = .bool(number.boolValue)
        case let number as NSNumber:
            self = .number(number.doubleValue)
        case let text as String:
            self = .string(text)
        case let array as [Any]:
            self = .array(array.map(MarkdownThemeJSONValue.init(foundation:)))
        case let object as [String: Any]:
            self = .object(object.mapValues(MarkdownThemeJSONValue.init(foundation:)))
        default:
            self = .null
        }
    }
}
