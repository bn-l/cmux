import AppKit
import CmuxFoundation
import SwiftUI
import WebKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// A theme with a distinct colour for every role, so a test can tell which
/// role coloured an element. `seed` shifts every colour.
enum MarkdownThemeFixture {
    static func json(name: String = "Fixture", seed: Int = 0, followTerminal: Bool = false) -> [String: Any] {
        func mode(isDark: Bool) -> [String: Any] {
            func colour(_ index: Int) -> String {
                let base = (index * 37 + seed * 11 + (isDark ? 90 : 10)) % 200 + 20
                return String(format: "#%02x%02x%02x", base, (base * 3) % 220 + 20, (base * 7) % 220 + 20)
            }
            var colors: [String: String] = [:]
            for (index, role) in MarkdownThemeColorRole.allCases.enumerated() { colors[role.rawValue] = colour(index) }
            var syntax: [String: String] = [:]
            for (index, role) in MarkdownThemeSyntaxRole.allCases.enumerated() { syntax[role.rawValue] = colour(index + 40) }
            return [
                "background": isDark ? String(format: "#%02x1010", 16 + seed) : String(format: "#f%01xf0e8", seed % 16),
                "followTerminalBackground": followTerminal,
                "colors": colors,
                "syntax": syntax,
            ]
        }
        return ["name": name, "light": mode(isDark: false), "dark": mode(isDark: true)]
    }

    static func theme(id: String = "fixture", seed: Int = 0, followTerminal: Bool = false) throws -> MarkdownTheme {
        let data = try JSONSerialization.data(withJSONObject: json(seed: seed, followTerminal: followTerminal))
        let result = MarkdownThemeParser.parse(data, id: id)
        guard let theme = result.theme else { throw MarkdownThemeLookProbeError.timedOut("fixture theme failed to parse: \(result.errors)") }
        return theme
    }

    /// `rgb(r, g, b)` as WebKit reports an opaque computed colour.
    static func computed(_ color: MarkdownThemeColor) -> String {
        color.isOpaque
            ? "rgb(\(color.red), \(color.green), \(color.blue))"
            : "rgba(\(color.red), \(color.green), \(color.blue), \(String(format: "%g", (Double(color.alpha) / 255 * 1000).rounded() / 1000)))"
    }
}

/// A real Markdown viewer (SwiftUI view, renderer coordinator and page) in a
/// window, whose theme can be changed while it stays open.
@MainActor
final class MarkdownViewerHarness {
    private let session = MarkdownRendererSession()
    private let window: NSWindow
    private let hostingView: NSHostingView<AnyView>
    private let markdown: String
    private let filePath: String
    private let panelId = UUID()
    private let workspaceId = UUID()

    init(markdown: String = MarkdownThemeLookProbe.document, theme: MarkdownWebTheme, terminalBackground: NSColor) async throws {
        self.markdown = markdown
        filePath = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-markdown-theme-harness-\(UUID().uuidString).md").path
        let frame = NSRect(x: 0, y: 0, width: 900, height: 2_400)
        hostingView = NSHostingView(rootView: AnyView(EmptyView()))
        hostingView.frame = frame
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        show(theme: theme, terminalBackground: terminalBackground)
        try await waitUntil("the document and both diagrams rendered", """
        !!(document.querySelector('#content h1')
          && document.querySelector('.cmux-mermaid svg .node rect')
          && document.querySelector('.cmux-vega svg .mark-rect path'))
        """)
    }

    func show(theme: MarkdownWebTheme, terminalBackground: NSColor) {
        hostingView.rootView = AnyView(MarkdownWebRenderer(
            markdown: markdown,
            theme: theme,
            backgroundColor: theme.panelBackground(terminalContentBackground: terminalBackground),
            isVisibleInUI: true,
            panelId: panelId,
            workspaceId: workspaceId,
            filePath: filePath,
            fontSize: MarkdownFontSizeSettings.defaultPointSize,
            fontFamily: "",
            maxContentWidth: MarkdownMaxWidthSettings.defaultCSSPixels,
            session: session,
            onRequestPanelFocus: {}
        ).frame(width: 900, height: 2_400))
        hostingView.layoutSubtreeIfNeeded()
    }

    var webView: WKWebView {
        get throws {
            guard let webView = session.webView else { throw MarkdownThemeLookProbeError.timedOut("no web view") }
            return webView
        }
    }

    func evaluate(_ script: String) async throws -> Any? {
        try await webView.evaluateJavaScript(script)
    }

    /// Computed values for `MarkdownThemeLookProbe.probes`.
    func computedStyles() async throws -> [String: String] {
        let probeData = try JSONSerialization.data(withJSONObject: MarkdownThemeLookProbe.probes)
        let probeJSON = String(decoding: probeData, as: UTF8.self)
        let raw = try await evaluate("""
        (function(probes) {
          var out = {};
          Object.keys(probes).forEach(function(name) {
            var el = document.querySelector(probes[name][0]);
            if (el) { out[name] = getComputedStyle(el, probes[name][2] || null).getPropertyValue(probes[name][1]); }
          });
          return out;
        })(\(probeJSON));
        """)
        guard var values = raw as? [String: String] else {
            throw MarkdownThemeLookProbeError.timedOut("probe script returned \(String(describing: raw))")
        }
        let webView = try webView
        values["webView.appearance"] = webView.appearance?.name.rawValue ?? "nil"
        values["webView.underPageBackground"] = webView.underPageBackgroundColor.hexString(includeAlpha: true)
        return values
    }

    func waitUntil(_ description: String, _ script: String) async throws {
        for _ in 0..<400 {
            if let webView = session.webView, (try? await webView.evaluateJavaScript(script)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw MarkdownThemeLookProbeError.timedOut(description)
    }

    func close() {
        session.close()
        window.close()
    }
}
