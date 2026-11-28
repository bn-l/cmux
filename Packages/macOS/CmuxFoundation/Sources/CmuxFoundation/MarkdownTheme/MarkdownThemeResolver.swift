public import AppKit

/// Which of a theme's two versions a viewer shows.
public enum MarkdownThemeAppearance: String, CaseIterable, Sendable {
    /// Dark when the terminal background is dark, light otherwise.
    case auto
    case light
    case dark
}

/// Everything the viewer page needs to show one mode of a theme.
public struct MarkdownThemeResolution: Equatable, Sendable {
    public let isDark: Bool
    /// CSS custom property name to value, set on the content element.
    public let cssVariables: [String: String]
    /// The code-block stylesheet (highlight.js classes).
    public let syntaxCSS: String
    /// Merged into `mermaid.initialize`: `theme` and, for `base`, `themeVariables`.
    public let mermaid: [String: MarkdownThemeJSONValue]
    /// Merged into the `vegaEmbed` options: `theme` and/or `config`.
    public let vega: [String: MarkdownThemeJSONValue]
    /// The panel background, or `nil` to show the terminal's own background.
    public let panelBackground: MarkdownThemeColor?
}

public enum MarkdownThemeResolver {
    public static func resolve(
        _ theme: MarkdownTheme,
        appearance: MarkdownThemeAppearance,
        terminalBackground: NSColor
    ) -> MarkdownThemeResolution {
        let terminal = terminalBackground.markdownOpaqueSRGB
        let terminalIsDark = !terminal.isLightColor
        let isDark = switch appearance {
        case .auto: terminalIsDark
        case .light: false
        case .dark: true
        }
        let mode = theme.mode(isDark: isDark)
        let followsTerminal = mode.followTerminalBackground && terminalIsDark == isDark

        var effective: [MarkdownThemeColorRole: MarkdownThemeColor] = [:]
        var cssVariables: [String: String] = [:]
        for role in MarkdownThemeColorRole.allCases {
            cssVariables[role.cssVariable] = mode.colors[role].hex
            effective[role] = mode.colors[role]
        }
        let page: MarkdownThemeColor
        if followsTerminal {
            page = MarkdownThemeColor(terminal)
            cssVariables["--bgColor-default"] = "transparent"
            for (role, color) in terminalDerivedColors(terminal, isDark: isDark) {
                cssVariables[role.cssVariable] = color.markdownCSSColor
                effective[role] = MarkdownThemeColor(color)
            }
        } else {
            page = mode.background
            cssVariables["--bgColor-default"] = mode.background.hex
        }
        let opaque = effective.mapValues { $0.composited(over: page) }

        return MarkdownThemeResolution(
            isDark: isDark,
            cssVariables: cssVariables,
            syntaxCSS: syntaxCSS(mode.syntax),
            mermaid: mermaidOptions(mode.mermaid, colors: opaque, page: page, isDark: isDark),
            vega: vegaOptions(mode.vega, colors: opaque),
            panelBackground: followsTerminal ? nil : mode.background
        )
    }

    /// The colours a terminal-following mode computes from the terminal
    /// background: translucent white (dark) or black (light) overlays tuned to
    /// fixed contrast targets. This is the viewer's original arithmetic.
    static func terminalDerivedColors(_ terminal: NSColor, isDark: Bool) -> [MarkdownThemeColorRole: NSColor] {
        let overlay: NSColor = isDark ? .white : .black
        let muted = terminal.markdownThemeOverlay(targetContrast: isDark ? 1.09 : 1.06, of: overlay)
        let neutralMuted = terminal.markdownThemeOverlay(targetContrast: isDark ? 1.35 : 1.20, of: overlay)
        let border = terminal.markdownThemeOverlay(targetContrast: isDark ? 1.92 : 1.43, of: overlay)
        let mutedBorder = border.withAlphaComponent(border.alphaComponent * 0.70)
        return [
            .mutedBackground: muted,
            .inlineCodeBackground: neutralMuted,
            .border: border,
            .mutedBorder: mutedBorder,
            .neutralBorder: mutedBorder,
        ]
    }

    /// The highlight.js stylesheet for a syntax palette, laid out like
    /// highlight.js's GitHub theme so selector precedence matches it.
    static func syntaxCSS(_ syntax: MarkdownThemePalette<MarkdownThemeSyntaxRole>) -> String {
        func rule(_ role: MarkdownThemeSyntaxRole, extra: String = "") -> String {
            "\(role.highlightSelectors.joined(separator: ",")){color:\(syntax[role].hex)\(extra)}"
        }
        let text = syntax[.text].hex
        return [
            "pre code.hljs{display:block;overflow-x:auto;padding:1em}code.hljs{padding:3px 5px}",
            ".hljs{color:\(text)}",
            rule(.keyword), rule(.title), rule(.constant), rule(.string), rule(.builtIn), rule(.comment), rule(.tag),
            ".hljs-subst{color:\(text)}",
            rule(.section, extra: ";font-weight:700"),
            rule(.bullet),
            ".hljs-emphasis{color:\(text);font-style:italic}",
            ".hljs-strong{color:\(text);font-weight:700}",
            ".hljs-addition{color:\(syntax[.additionText].hex);background-color:\(syntax[.additionBackground].hex)}",
            ".hljs-deletion{color:\(syntax[.deletionText].hex);background-color:\(syntax[.deletionBackground].hex)}",
        ].joined(separator: "\n")
    }

    static func mermaidOptions(
        _ style: MarkdownThemeDiagramStyle?,
        colors: [MarkdownThemeColorRole: MarkdownThemeColor],
        page: MarkdownThemeColor,
        isDark: Bool
    ) -> [String: MarkdownThemeJSONValue] {
        switch style {
        case .preset(let name):
            return ["theme": .string(name)]
        case .custom(let variables):
            return ["theme": .string("base"), "themeVariables": .object(variables)]
        case nil:
            func hex(_ role: MarkdownThemeColorRole) -> MarkdownThemeJSONValue { .string(colors[role]!.hex) }
            return ["theme": .string("base"), "themeVariables": .object([
                "darkMode": .bool(isDark),
                "background": .string(page.hex),
                "primaryColor": hex(.mutedBackground),
                "primaryTextColor": hex(.text),
                "primaryBorderColor": hex(.border),
                "secondaryColor": hex(.inlineCodeBackground),
                "tertiaryColor": .string(page.hex),
                "lineColor": hex(.mutedText),
                "textColor": hex(.text),
                "mainBkg": hex(.mutedBackground),
                "nodeBorder": hex(.border),
                "clusterBkg": hex(.inlineCodeBackground),
                "clusterBorder": hex(.border),
                "titleColor": hex(.heading),
                "edgeLabelBackground": .string(page.hex),
                "noteBkgColor": hex(.markBackground),
                "noteTextColor": hex(.text),
                "noteBorderColor": hex(.attentionBorder),
            ])]
        }
    }

    static func vegaOptions(
        _ style: MarkdownThemeDiagramStyle?,
        colors: [MarkdownThemeColorRole: MarkdownThemeColor]
    ) -> [String: MarkdownThemeJSONValue] {
        switch style {
        case .preset("default"):
            return [:]
        case .preset(let name):
            return ["theme": .string(name)]
        case .custom(let config):
            return ["config": .object(config)]
        case nil:
            func hex(_ role: MarkdownThemeColorRole) -> MarkdownThemeJSONValue { .string(colors[role]!.hex) }
            let labels: [String: MarkdownThemeJSONValue] = ["labelColor": hex(.mutedText), "titleColor": hex(.text)]
            return ["config": .object([
                "background": .string("transparent"),
                "view": .object(["stroke": hex(.border)]),
                "axis": .object(labels.merging([
                    "domainColor": hex(.mutedText),
                    "tickColor": hex(.mutedText),
                    "gridColor": hex(.border),
                ]) { $1 }),
                "legend": .object(labels),
                "header": .object(labels),
                "title": .object(["color": hex(.text), "subtitleColor": hex(.mutedText)]),
                "mark": .object(["color": hex(.link)]),
                "range": .object(["category": .array([
                    hex(.link), hex(.success), hex(.attention), hex(.danger), hex(.done), hex(.mutedText),
                ])]),
            ])]
        }
    }
}

extension MarkdownThemeColor {
    /// The colour's sRGB components, rounded to 8 bits.
    public init(_ color: NSColor) {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        func byte(_ component: CGFloat) -> UInt8 { UInt8((min(1, max(0, component)) * 255).rounded()) }
        self.init(
            red: byte(srgb.redComponent),
            green: byte(srgb.greenComponent),
            blue: byte(srgb.blueComponent),
            alpha: byte(srgb.alphaComponent)
        )
    }
}

extension NSColor {
    /// The colour in sRGB with full opacity.
    public var markdownOpaqueSRGB: NSColor {
        (usingColorSpace(.sRGB) ?? self).withAlphaComponent(1)
    }

    /// `rgba(r, g, b, a)` with 8-bit channels and a three-decimal alpha.
    public var markdownCSSColor: String {
        let color = usingColorSpace(.sRGB) ?? self
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let r = min(255, max(0, Int((red * 255).rounded())))
        let g = min(255, max(0, Int((green * 255).rounded())))
        let b = min(255, max(0, Int((blue * 255).rounded())))
        let a = min(1, max(0, alpha))
        return String(format: "rgba(%d, %d, %d, %.3f)", r, g, b, Double(a))
    }

    /// `color` at the lowest opacity whose blend over this colour reaches
    /// `targetContrast`, or fully opaque when the target is unreachable.
    public func markdownThemeOverlay(targetContrast: CGFloat, of color: NSColor) -> NSColor {
        let base = markdownOpaqueSRGB
        let overlay = color.markdownOpaqueSRGB
        var low: CGFloat = 0
        var high: CGFloat = 1
        var result: CGFloat = 1

        for _ in 0..<18 {
            let mid = (low + high) / 2
            let candidate = base.blended(withFraction: mid, of: overlay) ?? base
            if candidate.markdownContrastRatio(with: base) < Double(targetContrast) {
                low = mid
            } else {
                high = mid
                result = mid
            }
        }

        return overlay.withAlphaComponent(result)
    }

    public var markdownRelativeLuminance: Double {
        let color = usingColorSpace(.sRGB) ?? self
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)

        func linear(_ component: CGFloat) -> Double {
            let value = Double(component)
            if value <= 0.04045 {
                return value / 12.92
            }
            return pow((value + 0.055) / 1.055, 2.4)
        }

        return (0.2126 * linear(red)) + (0.7152 * linear(green)) + (0.0722 * linear(blue))
    }

    public func markdownContrastRatio(with other: NSColor) -> Double {
        let first = markdownRelativeLuminance
        let second = other.markdownRelativeLuminance
        let lighter = max(first, second)
        let darker = min(first, second)
        return (lighter + 0.05) / (darker + 0.05)
    }
}
