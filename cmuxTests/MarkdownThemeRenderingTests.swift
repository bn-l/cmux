import AppKit
import CmuxFoundation
import Testing
import WebKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Custom themes rendered by the real viewer: every role reaches the element
/// it should, themes switch on an open viewer without reloading the page, and
/// forced modes use the theme file's own background.
@MainActor
@Suite(.serialized)
struct MarkdownThemeRenderingTests {
    /// Exact in 8 bits, so comparisons through the web view's colour are not
    /// thrown off by rounding.
    private let darkTerminal = NSColor(srgbRed: 28 / 255, green: 31 / 255, blue: 33 / 255, alpha: 1)

    @Test(arguments: [MarkdownThemeAppearance.light, .dark])
    func fixedThemeColoursEveryElementItNames(appearance: MarkdownThemeAppearance) async throws {
        // Arrange
        let theme = try MarkdownThemeFixture.theme()
        let mode = theme.mode(isDark: appearance == .dark)
        let harness = try await MarkdownViewerHarness(
            theme: .resolve(theme: theme, appearance: appearance, backgroundColor: darkTerminal),
            terminalBackground: darkTerminal
        )
        defer { harness.close() }

        // Act
        let styles = try await harness.computedStyles()

        // Assert
        func expect(_ probe: String, _ color: MarkdownThemeColor, sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(styles[probe] == MarkdownThemeFixture.computed(color), "\(probe)", sourceLocation: sourceLocation)
        }
        expect("content.color", mode.colors[.text])
        expect("link.color", mode.colors[.link])
        expect("h1.color", mode.colors[.heading])
        expect("h3.color", mode.colors[.heading])
        expect("h6.color", mode.colors[.mutedText])
        expect("quote.color", mode.colors[.mutedText])
        expect("quote.border", mode.colors[.border])
        expect("h1.border", mode.colors[.mutedBorder])
        expect("inlineCode.background", mode.colors[.inlineCodeBackground])
        expect("kbd.border", mode.colors[.neutralBorder])
        expect("mark.background", mode.colors[.markBackground])
        expect("pre.background", mode.colors[.mutedBackground])
        expect("tableStripe.background", mode.colors[.mutedBackground])
        expect("tableRow.background", mode.background)
        expect("selection.background", mode.colors[.selection])
        expect("codeBlock.color", mode.syntax[.text])
        expect("syntax.keyword", mode.syntax[.keyword])
        expect("syntax.title", mode.syntax[.title])
        expect("syntax.number", mode.syntax[.constant])
        expect("syntax.attr", mode.syntax[.constant])
        expect("syntax.string", mode.syntax[.string])
        expect("syntax.builtIn", mode.syntax[.builtIn])
        expect("syntax.comment", mode.syntax[.comment])
        expect("syntax.name", mode.syntax[.tag])
        expect("syntax.section", mode.syntax[.section])
        expect("syntax.bullet", mode.syntax[.bullet])
        expect("syntax.addition", mode.syntax[.additionText])
        expect("syntax.additionBackground", mode.syntax[.additionBackground])
        expect("syntax.deletion", mode.syntax[.deletionText])
        expect("syntax.deletionBackground", mode.syntax[.deletionBackground])
        // Diagrams left out of the file take the prose colours.
        expect("mermaid.nodeFill", mode.colors[.mutedBackground].composited(over: mode.background))
        expect("mermaid.nodeStroke", mode.colors[.border].composited(over: mode.background))
        expect("vega.axisLabel", mode.colors[.mutedText].composited(over: mode.background))
        #expect(styles["webView.underPageBackground"] == mode.background.hex.uppercased() + "FF")
        #expect(styles["webView.appearance"] == (appearance == .dark ? "NSAppearanceNameDarkAqua" : "NSAppearanceNameAqua"))
    }

    @Test
    func switchingThemesRecoloursAnOpenViewerWithoutReloadingThePage() async throws {
        // Arrange
        let first = try MarkdownThemeFixture.theme(seed: 0)
        let second = try MarkdownThemeFixture.theme(seed: 5)
        let harness = try await MarkdownViewerHarness(
            theme: .resolve(theme: first, appearance: .dark, backgroundColor: darkTerminal),
            terminalBackground: darkTerminal
        )
        defer { harness.close() }
        let before = try await harness.computedStyles()
        _ = try await harness.evaluate("window.__cmuxThemeSwitchMarker = 'same page'; true")

        // Act
        harness.show(
            theme: .resolve(theme: second, appearance: .dark, backgroundColor: darkTerminal),
            terminalBackground: darkTerminal
        )
        let expectedText = MarkdownThemeFixture.computed(second.dark.colors[.text])
        let expectedNode = MarkdownThemeFixture.computed(second.dark.colors[.mutedBackground].composited(over: second.dark.background))
        try await harness.waitUntil("the second theme's text and Mermaid colours", """
        getComputedStyle(document.querySelector('#content')).color === '\(expectedText)'
          && !!document.querySelector('.cmux-mermaid svg .node rect')
          && getComputedStyle(document.querySelector('.cmux-mermaid svg .node rect')).fill === '\(expectedNode)'
        """)
        let after = try await harness.computedStyles()

        // Assert
        #expect(try await harness.evaluate("window.__cmuxThemeSwitchMarker") as? String == "same page")
        #expect(before["content.color"] != after["content.color"])
        #expect(after["syntax.keyword"] == MarkdownThemeFixture.computed(second.dark.syntax[.keyword]))
        #expect(after["webView.underPageBackground"] == second.dark.background.hex.uppercased() + "FF")
    }

    @Test
    func terminalFollowingThemeForcedToTheOtherModeUsesItsOwnBackground() async throws {
        // Arrange: a dark terminal, the light version forced.
        let theme = try MarkdownThemeFixture.theme(followTerminal: true)
        let harness = try await MarkdownViewerHarness(
            theme: .resolve(theme: theme, appearance: .light, backgroundColor: darkTerminal),
            terminalBackground: darkTerminal
        )
        defer { harness.close() }

        // Act
        let styles = try await harness.computedStyles()

        // Assert
        #expect(styles["webView.underPageBackground"] == theme.light.background.hex.uppercased() + "FF")
        #expect(styles["tableRow.background"] == MarkdownThemeFixture.computed(theme.light.background))
        #expect(styles["pre.background"] == MarkdownThemeFixture.computed(theme.light.colors[.mutedBackground]))
        #expect(styles["webView.appearance"] == "NSAppearanceNameAqua")
    }

    @Test
    func terminalFollowingThemeOnAMatchingTerminalShowsTheTerminal() async throws {
        // Arrange: a dark terminal and the dark version.
        let theme = try MarkdownThemeFixture.theme(followTerminal: true)
        let harness = try await MarkdownViewerHarness(
            theme: .resolve(theme: theme, appearance: .auto, backgroundColor: darkTerminal),
            terminalBackground: darkTerminal
        )
        defer { harness.close() }

        // Act
        let styles = try await harness.computedStyles()

        // Assert
        #expect(styles["webView.underPageBackground"] == darkTerminal.hexString(includeAlpha: true))
        #expect(styles["tableRow.background"] == "rgba(0, 0, 0, 0)")
        #expect(styles["pre.background"]?.hasPrefix("rgba(255, 255, 255, ") == true)
        #expect(styles["content.color"] == MarkdownThemeFixture.computed(theme.dark.colors[.text]))
    }

    @Test
    func themedPageLoadsNoImagesFromStyles() async throws {
        let harness = try await MarkdownViewerHarness(
            theme: .resolve(theme: try MarkdownThemeFixture.theme(), appearance: .dark, backgroundColor: darkTerminal),
            terminalBackground: darkTerminal
        )
        defer { harness.close() }

        let styled = try await harness.evaluate("""
        Array.prototype.filter.call(document.querySelectorAll('*'), function(el) {
          var style = getComputedStyle(el);
          return style.backgroundImage !== 'none' || style.listStyleImage !== 'none' || style.borderImageSource !== 'none';
        }).map(function(el) { return el.tagName + '.' + el.className; })
        """) as? [String]
        #expect(styled == [], "elements with style images: \(styled ?? [])")
    }
}
