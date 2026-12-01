/// The prose colours a Markdown theme sets, one per JSON key under `colors`.
///
/// Every role maps to one CSS custom property that the viewer page reads. The
/// first 19 are the variables in `github-markdown.css`. `heading` and
/// `selection` are cmux's own, read by `markdown-theme.css`.
public enum MarkdownThemeColorRole: String, CaseIterable, Sendable {
    case text
    case mutedText
    case link
    case success
    case attention
    case danger
    case done
    case mutedBackground
    case inlineCodeBackground
    case markBackground
    case border
    case mutedBorder
    case neutralBorder
    case accentBorder
    case successBorder
    case attentionBorder
    case dangerBorder
    case doneBorder
    case focusOutline
    case heading
    case selection

    /// The CSS custom property the viewer page reads for this role.
    public var cssVariable: String {
        switch self {
        case .text: "--fgColor-default"
        case .mutedText: "--fgColor-muted"
        case .link: "--fgColor-accent"
        case .success: "--fgColor-success"
        case .attention: "--fgColor-attention"
        case .danger: "--fgColor-danger"
        case .done: "--fgColor-done"
        case .mutedBackground: "--bgColor-muted"
        case .inlineCodeBackground: "--bgColor-neutral-muted"
        case .markBackground: "--bgColor-attention-muted"
        case .border: "--borderColor-default"
        case .mutedBorder: "--borderColor-muted"
        case .neutralBorder: "--borderColor-neutral-muted"
        case .accentBorder: "--borderColor-accent-emphasis"
        case .successBorder: "--borderColor-success-emphasis"
        case .attentionBorder: "--borderColor-attention-emphasis"
        case .dangerBorder: "--borderColor-danger-emphasis"
        case .doneBorder: "--borderColor-done-emphasis"
        case .focusOutline: "--focus-outlineColor"
        case .heading: "--cmux-heading"
        case .selection: "--cmux-selection"
        }
    }

    /// Roles a `followTerminalBackground` mode computes from the terminal
    /// background instead of reading from the file, when the terminal's
    /// brightness matches the mode.
    public static let followedTerminalRoles: Set<MarkdownThemeColorRole> = [
        .mutedBackground, .inlineCodeBackground, .border, .mutedBorder, .neutralBorder,
    ]
}

/// The code-block syntax colours a Markdown theme sets, one per JSON key under
/// `syntax`. The groups follow highlight.js's GitHub theme.
public enum MarkdownThemeSyntaxRole: String, CaseIterable, Sendable {
    case text
    case keyword
    case title
    case constant
    case string
    case builtIn
    case comment
    case tag
    case section
    case bullet
    case additionText
    case additionBackground
    case deletionText
    case deletionBackground

    /// The highlight.js selectors this role colours. `text` also colours the
    /// code block's base text and `subst`, `emphasis` and `strong` tokens.
    public var highlightSelectors: [String] {
        switch self {
        case .text: [".hljs", ".hljs-subst", ".hljs-emphasis", ".hljs-strong"]
        case .keyword:
            [".hljs-doctag", ".hljs-keyword", ".hljs-meta .hljs-keyword", ".hljs-template-tag",
             ".hljs-template-variable", ".hljs-type", ".hljs-variable.language_"]
        case .title: [".hljs-title", ".hljs-title.class_", ".hljs-title.class_.inherited__", ".hljs-title.function_"]
        case .constant:
            [".hljs-attr", ".hljs-attribute", ".hljs-literal", ".hljs-meta", ".hljs-number", ".hljs-operator",
             ".hljs-selector-attr", ".hljs-selector-class", ".hljs-selector-id", ".hljs-variable"]
        case .string: [".hljs-meta .hljs-string", ".hljs-regexp", ".hljs-string"]
        case .builtIn: [".hljs-built_in", ".hljs-symbol"]
        case .comment: [".hljs-code", ".hljs-comment", ".hljs-formula"]
        case .tag: [".hljs-name", ".hljs-quote", ".hljs-selector-pseudo", ".hljs-selector-tag"]
        case .section: [".hljs-section"]
        case .bullet: [".hljs-bullet"]
        case .additionText, .additionBackground: [".hljs-addition"]
        case .deletionText, .deletionBackground: [".hljs-deletion"]
        }
    }

    /// Whether the role is a background rather than a text colour.
    public var isBackground: Bool {
        self == .additionBackground || self == .deletionBackground
    }
}
