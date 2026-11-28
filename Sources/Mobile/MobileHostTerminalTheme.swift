import CMUXMobileCore
import Foundation

extension TerminalTheme {
    /// The JSON object the `mobile.host.status` payload carries under the
    /// `theme` key. Keys match ``TerminalTheme``'s synthesized `Codable`
    /// `CodingKeys` so the iOS side decodes it straight back into a
    /// ``TerminalTheme`` via ``MobileHostStatusResponse``. The theme itself is
    /// built by `init(ghosttyConfig:)` in TerminalTheme+GhosttyConfig.swift.
    var mobileHostJSONObject: [String: Any] {
        var object: [String: Any] = [
            "background": background,
            "foreground": foreground,
            "cursor": cursor,
            "selectionBackground": selectionBackground,
            "selectionForeground": selectionForeground,
            "palette": palette,
        ]
        if let cursorText {
            object["cursorText"] = cursorText
        }
        return object
    }
}
