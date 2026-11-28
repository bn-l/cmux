import Foundation

/// An sRGB colour from a Markdown theme file, written as `#rgb`, `#rrggbb` or
/// `#rrggbbaa`.
///
/// Theme files accept hex colours only, so every value can be checked, compared
/// for contrast, and passed to CSS and the diagram libraries without escaping.
public struct MarkdownThemeColor: Hashable, Sendable, CustomStringConvertible {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    /// Opacity, 0 (transparent) to 255 (opaque).
    public let alpha: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// Parses `#rgb`, `#rrggbb` or `#rrggbbaa`, case-insensitively. Anything
    /// else, including surrounding whitespace, returns `nil`.
    public init?(hex: String) {
        guard hex.first == "#" else { return nil }
        let digits = Array(hex.dropFirst())
        guard [3, 6, 8].contains(digits.count),
              // ASCII only: `Character.isHexDigit` also accepts full-width digits,
              // which `UInt8(_:radix:)` cannot read.
              digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let pairs: [String] = digits.count == 3
            ? digits.map { String([$0, $0]) }
            : stride(from: 0, to: digits.count, by: 2).map { String(digits[$0...$0 + 1]) }
        let bytes = pairs.compactMap { UInt8($0, radix: 16) }
        self.init(red: bytes[0], green: bytes[1], blue: bytes[2], alpha: bytes.count == 4 ? bytes[3] : 255)
    }

    /// Lowercase `#rrggbb`, or `#rrggbbaa` when the colour is not opaque. Valid
    /// as a CSS colour and as a theme file value.
    public var hex: String {
        let rgb = String(format: "#%02x%02x%02x", red, green, blue)
        return isOpaque ? rgb : rgb + String(format: "%02x", alpha)
    }

    public var description: String { hex }

    public var isOpaque: Bool { alpha == 255 }

    /// This colour painted over `background` (whose own opacity is ignored),
    /// as an opaque colour.
    public func composited(over background: MarkdownThemeColor) -> MarkdownThemeColor {
        let opacity = Double(alpha) / 255
        func blend(_ top: UInt8, _ bottom: UInt8) -> UInt8 {
            UInt8((Double(top) * opacity + Double(bottom) * (1 - opacity)).rounded())
        }
        return MarkdownThemeColor(
            red: blend(red, background.red),
            green: blend(green, background.green),
            blue: blend(blue, background.blue)
        )
    }

    /// WCAG 2 relative luminance of the colour's RGB channels (opacity ignored).
    public var relativeLuminance: Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio between the RGB channels of two colours, 1 to 21.
    public func contrastRatio(with other: MarkdownThemeColor) -> Double {
        let lighter = max(relativeLuminance, other.relativeLuminance)
        let darker = min(relativeLuminance, other.relativeLuminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}
