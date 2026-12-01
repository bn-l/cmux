import AppKit
import CmuxFoundation
import SwiftUI
import Testing
import WebKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Pins the Markdown viewer's look as it was before themes existed.
///
/// The expected colours in `MarkdownThemeDefaultLookGolden` were recorded from
/// the viewer before the theme work started. The built-in `default` theme must
/// keep reproducing them exactly, on light, dark and near-threshold terminal
/// backgrounds, through the real SwiftUI view, renderer coordinator and page.
@MainActor
@Suite(.serialized)
struct MarkdownThemeDefaultLookTests {
    @Test(arguments: MarkdownThemeDefaultLookGolden.terminalBackgrounds)
    func defaultThemeRendersTheRecordedLook(terminalBackground: String) async throws {
        // Arrange
        let expected = try #require(
            MarkdownThemeDefaultLookGolden.colors[terminalBackground],
            "no recorded colours for terminal background \(terminalBackground)"
        )
        let background = try #require(NSColor(hex: terminalBackground))

        // Act
        let actual = try await MarkdownThemeLookProbe.render(
            MarkdownThemeLookProbe.document,
            terminalBackground: background
        )

        // Assert
        let missing = expected.keys.filter { actual[$0] == nil }.sorted()
        #expect(missing.isEmpty, "probes missing from the render: \(missing)")
        let changed = expected.keys.sorted().compactMap { key -> String? in
            guard let value = actual[key], value != expected[key] else { return nil }
            return "\(key): expected \(expected[key] ?? "nil"), got \(value)"
        }
        #expect(changed.isEmpty, "colours changed:\n\(changed.joined(separator: "\n"))")
        let unexpected = actual.keys.filter { expected[$0] == nil }.sorted().map { "\($0)=\(actual[$0] ?? "")" }
        #expect(unexpected.isEmpty, "probes without a recorded value:\n\(unexpected.joined(separator: "\n"))")
    }
}

/// Renders Markdown through the real viewer stack and reads computed colours.
@MainActor
enum MarkdownThemeLookProbe {
    /// A fixed document covering every element a theme colours. Never edit it:
    /// the golden colours were recorded from exactly this text.
    static let document = #"""
    ---
    title: Theme probe
    tags:
      - colours
    ---

    # Heading one

    ## Heading two

    ### Heading three

    ###### Heading six

    Body text with a [link](https://example.com/docs) and `inline code`, <kbd>Cmd</kbd>, <mark>marked text</mark>, **bold** and *italic*.

    > A quoted line.

    - First item
    - Second item

    | Name | Value |
    | --- | --- |
    | alpha | 1 |
    | beta | 2 |
    | gamma | 3 |

    ---

    ```swift
    // A comment
    func greet(name: String) -> Int {
        let count = 42
        print("Hello, \(name)")
        return count
    }
    ```

    ```html
    <div class="box">Text</div>
    ```

    ```markdown
    # Section title
    - bullet item
    ```

    ```diff
    - removed line
    + added line
    ```

    ```mermaid
    flowchart LR
      A[Start] --> B[End]
    ```

    ```vega-lite
    {"data":{"values":[{"a":"A","b":3},{"a":"B","b":5}]},"mark":"bar","encoding":{"x":{"field":"a","type":"nominal"},"y":{"field":"b","type":"quantitative"}}}
    ```
    """#

    /// `[probe name: [selector, CSS property, optional pseudo-element]]`. Each
    /// probe reads the computed value of one property on the first element
    /// matching the selector.
    static let probes: [String: [String]] = [
        "content.color": ["#content", "color"],
        "content.background": ["#content", "background-color"],
        "h1.color": ["#content h1", "color"],
        "h1.border": ["#content h1", "border-bottom-color"],
        "h2.color": ["#content h2", "color"],
        "h2.border": ["#content h2", "border-bottom-color"],
        "h3.color": ["#content h3", "color"],
        "h6.color": ["#content h6", "color"],
        "link.color": ["#content p a", "color"],
        "quote.color": ["#content blockquote", "color"],
        "quote.border": ["#content blockquote", "border-left-color"],
        "inlineCode.color": ["#content p code", "color"],
        "inlineCode.background": ["#content p code", "background-color"],
        "kbd.color": ["#content kbd", "color"],
        "kbd.background": ["#content kbd", "background-color"],
        "kbd.border": ["#content kbd", "border-bottom-color"],
        "kbd.shadow": ["#content kbd", "box-shadow"],
        "mark.color": ["#content mark", "color"],
        "mark.background": ["#content mark", "background-color"],
        "hr.background": ["#content hr", "background-color"],
        "th.border": ["#content table th", "border-top-color"],
        "tableRow.background": ["#content table tbody tr:nth-child(1)", "background-color"],
        "tableRow.border": ["#content table tbody tr:nth-child(1)", "border-top-color"],
        "tableStripe.background": ["#content table tbody tr:nth-child(2)", "background-color"],
        "pre.background": [".cmux-code-block pre", "background-color"],
        "codeBlock.color": [".cmux-code-block pre code.hljs", "color"],
        "codeBlock.background": [".cmux-code-block pre code.hljs", "background-color"],
        "copyButton.color": [".cmux-code-copy-button", "color"],
        "copyButton.background": [".cmux-code-copy-button", "background-color"],
        "copyButton.border": [".cmux-code-copy-button", "border-top-color"],
        "frontmatter.color": [".cmux-frontmatter", "color"],
        "frontmatter.background": [".cmux-frontmatter", "background-color"],
        "frontmatter.border": [".cmux-frontmatter", "border-top-color"],
        "frontmatterCode.color": [".cmux-frontmatter pre code.hljs", "color"],
        "selection.background": ["#content p", "background-color", "::selection"],
        "syntax.keyword": [".hljs-keyword", "color"],
        "syntax.title": [".hljs-title", "color"],
        "syntax.number": [".hljs-number", "color"],
        "syntax.string": [".hljs-string", "color"],
        "syntax.builtIn": [".hljs-built_in", "color"],
        "syntax.comment": [".hljs-comment", "color"],
        "syntax.name": [".hljs-name", "color"],
        "syntax.attr": [".hljs-attr", "color"],
        "syntax.section": [".hljs-section", "color"],
        "syntax.bullet": [".hljs-bullet", "color"],
        "syntax.addition": [".hljs-addition", "color"],
        "syntax.additionBackground": [".hljs-addition", "background-color"],
        "syntax.deletion": [".hljs-deletion", "color"],
        "syntax.deletionBackground": [".hljs-deletion", "background-color"],
        "mermaid.nodeFill": [".cmux-mermaid svg .node rect", "fill"],
        "mermaid.nodeStroke": [".cmux-mermaid svg .node rect", "stroke"],
        "mermaid.edgeStroke": [".cmux-mermaid svg .flowchart-link", "stroke"],
        "mermaid.labelColor": [".cmux-mermaid svg .nodeLabel", "color"],
        "vega.background": [".cmux-vega svg .background", "fill"],
        "vega.barFill": [".cmux-vega svg .mark-rect path", "fill"],
        "vega.axisLabel": [".cmux-vega svg .role-axis-label text", "fill"],
        "vega.axisDomain": [".cmux-vega svg .role-axis-domain line", "stroke"],
    ]

    /// Renders `markdown` in a real `MarkdownWebRenderer` hosted in a window and
    /// returns `[probe name: computed value]` plus the web view's appearance and
    /// background. Probes whose element is absent are left out, so a vanished
    /// element shows up as a missing key.
    static func render(_ markdown: String, terminalBackground: NSColor) async throws -> [String: String] {
        let session = MarkdownRendererSession()
        let frame = NSRect(x: 0, y: 0, width: 900, height: 2_400)
        let filePath = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-markdown-theme-look-\(UUID().uuidString).md")
            .path
        let renderer = MarkdownWebRenderer(
            markdown: markdown,
            theme: MarkdownWebTheme.resolve(backgroundColor: terminalBackground),
            backgroundColor: terminalBackground,
            isVisibleInUI: true,
            panelId: UUID(),
            workspaceId: UUID(),
            filePath: filePath,
            fontSize: MarkdownFontSizeSettings.defaultPointSize,
            fontFamily: "",
            maxContentWidth: MarkdownMaxWidthSettings.defaultCSSPixels,
            session: session,
            onRequestPanelFocus: {}
        )
        let hostingView = NSHostingView(rootView: renderer.frame(width: frame.width, height: frame.height))
        hostingView.frame = frame
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        defer {
            session.close()
            window.close()
        }

        let webView = try await waitForWebView(in: session)
        try await waitUntil(
            "the document, the Mermaid diagram and the Vega chart rendered",
            in: webView,
            script: """
            !!(document.querySelector('#content h1')
              && document.querySelector('.cmux-mermaid svg .node rect')
              && document.querySelector('.cmux-vega svg .mark-rect path'))
            """
        )

        let probeData = try JSONSerialization.data(withJSONObject: probes)
        let probeJSON = try #require(String(data: probeData, encoding: .utf8))
        let raw = try await webView.evaluateJavaScript("""
        (function(probes) {
          var out = {};
          Object.keys(probes).forEach(function(name) {
            var el = document.querySelector(probes[name][0]);
            if (el) { out[name] = getComputedStyle(el, probes[name][2] || null).getPropertyValue(probes[name][1]); }
          });
          return out;
        })(\(probeJSON));
        """)
        var values = try #require(raw as? [String: String], "probe script returned \(String(describing: raw))")
        values["webView.appearance"] = webView.appearance?.name.rawValue ?? "nil"
        values["webView.underPageBackground"] = webView.underPageBackgroundColor.hexString(includeAlpha: true)
        return values
    }

    private static func waitForWebView(in session: MarkdownRendererSession) async throws -> WKWebView {
        for _ in 0..<200 {
            if let webView = session.webView { return webView }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw MarkdownThemeLookProbeError.timedOut("the renderer never created its web view")
    }

    private static func waitUntil(_ description: String, in webView: WKWebView, script: String) async throws {
        for _ in 0..<400 {
            if (try? await webView.evaluateJavaScript(script)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw MarkdownThemeLookProbeError.timedOut(description)
    }
}

enum MarkdownThemeLookProbeError: Error, CustomStringConvertible {
    case timedOut(String)

    var description: String {
        switch self {
        case .timedOut(let what): return "timed out after 20 s waiting for: \(what)"
        }
    }
}
