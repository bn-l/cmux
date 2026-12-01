import AppKit
import Foundation
import Testing
@testable import CmuxFoundation

/// A complete, valid theme as a JSON object, for tests to break one piece at a time.
private func validThemeObject() -> [String: Any] {
    func mode(background: String, text: String) -> [String: Any] {
        [
            "background": background,
            "colors": Dictionary(uniqueKeysWithValues: MarkdownThemeColorRole.allCases.map { ($0.rawValue, text) }),
            "syntax": Dictionary(uniqueKeysWithValues: MarkdownThemeSyntaxRole.allCases.map {
                ($0.rawValue, $0.isBackground ? background : text)
            }),
        ]
    }
    return [
        "name": "Test Theme",
        "light": mode(background: "#ffffff", text: "#111111"),
        "dark": mode(background: "#101010", text: "#eeeeee"),
    ]
}

private func parse(_ object: Any, id: String = "test-theme") throws -> MarkdownThemeParseResult {
    MarkdownThemeParser.parse(try JSONSerialization.data(withJSONObject: object), id: id)
}

/// Sets `value` at a dotted path inside a JSON object (`nil` removes the key).
private func setting(_ path: String, to value: Any?, in object: [String: Any]) -> [String: Any] {
    var keys = path.split(separator: ".").map(String.init)
    let last = keys.removeLast()
    func update(_ current: [String: Any], _ remaining: ArraySlice<String>) -> [String: Any] {
        var copy = current
        if let key = remaining.first {
            copy[key] = update(current[key] as? [String: Any] ?? [:], remaining.dropFirst())
        } else {
            copy[last] = value
        }
        return copy
    }
    return update(object, keys[...])
}

private func errorPaths(_ result: MarkdownThemeParseResult) -> [String] {
    result.errors.map(\.path)
}

/// The repository's built-in default theme file.
private let defaultThemeURL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // this file
    .deletingLastPathComponent() // CmuxFoundationTests
    .deletingLastPathComponent() // Tests
    .deletingLastPathComponent() // CmuxFoundation
    .deletingLastPathComponent() // macOS
    .deletingLastPathComponent() // Packages
    .appendingPathComponent("Resources/markdown-viewer/themes/default.json")

@Suite("Markdown theme colours")
struct MarkdownThemeColorTests {
    @Test(arguments: [
        ("#abc", MarkdownThemeColor(red: 0xaa, green: 0xbb, blue: 0xcc)),
        ("#A1B2C3", MarkdownThemeColor(red: 0xa1, green: 0xb2, blue: 0xc3)),
        ("#11223344", MarkdownThemeColor(red: 0x11, green: 0x22, blue: 0x33, alpha: 0x44)),
    ])
    func parsesHexForms(text: String, expected: MarkdownThemeColor) {
        #expect(MarkdownThemeColor(hex: text) == expected)
    }

    @Test(arguments: [
        "", "#", "red", "fff", "#12", "#1234", "#12345", "#1234567", "#123456789", "#ggg",
        " #fff", "#fff ", "#fff;", "rgb(1, 2, 3)", "#fff; background: url(x)", "#ｆｆｆ", "#٣٣٣",
    ])
    func rejectsAnythingElse(text: String) {
        #expect(MarkdownThemeColor(hex: text) == nil)
    }

    @Test
    func writesLowercaseHexAndOmitsOpaqueAlpha() {
        #expect(MarkdownThemeColor(hex: "#ABCDEF")?.hex == "#abcdef")
        #expect(MarkdownThemeColor(hex: "#ABCDEFFF")?.hex == "#abcdef")
        #expect(MarkdownThemeColor(hex: "#ABCDEF80")?.hex == "#abcdef80")
    }

    @Test
    func contrastMatchesWCAGReferenceValues() throws {
        let white = try #require(MarkdownThemeColor(hex: "#ffffff"))
        let black = try #require(MarkdownThemeColor(hex: "#000000"))
        let grey = try #require(MarkdownThemeColor(hex: "#767676"))
        #expect(abs(white.contrastRatio(with: black) - 21) < 0.001)
        #expect(abs(grey.contrastRatio(with: white) - 4.54) < 0.01)
        #expect(white.contrastRatio(with: white) == 1)
    }

    @Test
    func compositingBlendsByAlpha() throws {
        let halfBlack = try #require(MarkdownThemeColor(hex: "#00000080"))
        let white = try #require(MarkdownThemeColor(hex: "#ffffff"))
        #expect(halfBlack.composited(over: white) == MarkdownThemeColor(red: 127, green: 127, blue: 127))
        #expect(white.composited(over: halfBlack).isOpaque)
    }
}

@Suite("Markdown theme parsing")
struct MarkdownThemeParserTests {
    @Test
    func validThemeParsesWithEveryRole() throws {
        let result = try parse(validThemeObject())
        #expect(result.errors.isEmpty, "\(result.errors)")
        let theme = try #require(result.theme)
        #expect(theme.id == "test-theme")
        #expect(theme.name == "Test Theme")
        #expect(theme.light.colors[.link].hex == "#111111")
        #expect(theme.dark.syntax[.additionBackground].hex == "#101010")
        #expect(theme.light.followTerminalBackground == false)
        #expect(theme.light.mermaid == nil)
        #expect(theme.dark.vega == nil)
    }

    @Test
    func missingModeIsAnError() throws {
        let result = try parse(setting("dark", to: nil, in: validThemeObject()))
        #expect(result.theme == nil)
        #expect(errorPaths(result) == ["dark"])
    }

    @Test
    func everyMissingColourIsNamed() throws {
        var object = validThemeObject()
        object = setting("light.colors.link", to: nil, in: object)
        object = setting("dark.syntax.comment", to: nil, in: object)
        let result = try parse(object)
        #expect(result.theme == nil)
        #expect(Set(errorPaths(result)) == ["light.colors.link", "dark.syntax.comment"])
    }

    @Test
    func typoIsReportedAsUnknownAndMissing() throws {
        var object = setting("light.syntax.keyword", to: nil, in: validThemeObject())
        object = setting("light.syntax.keywrod", to: "#111111", in: object)
        let result = try parse(object)
        #expect(Set(errorPaths(result)) == ["light.syntax.keywrod", "light.syntax.keyword"])
    }

    @Test(arguments: ["red", "#12345", "", "rgb(0,0,0)", "#fff; color: red", "transparent", "var(--x)"])
    func nonHexColourIsRejected(value: String) throws {
        let result = try parse(setting("dark.colors.text", to: value, in: validThemeObject()))
        #expect(errorPaths(result) == ["dark.colors.text"])
        #expect(result.theme == nil)
    }

    @Test
    func nonStringColourIsRejected() throws {
        let result = try parse(setting("light.colors.text", to: 123, in: validThemeObject()))
        #expect(errorPaths(result) == ["light.colors.text"])
    }

    @Test
    func translucentBackgroundIsRejected() throws {
        let result = try parse(setting("light.background", to: "#ffffff80", in: validThemeObject()))
        #expect(errorPaths(result) == ["light.background"])
    }

    @Test(arguments: [
        ("name", ##""Theme url(https://evil.example/x.png)""##),
        ("light.mermaid", ##"{"variables": {"primaryColor": "#fff", "fontFamily": "x://y"}}"##),
        ("dark.vega", ##"{"config": {"title": {"font": "@import evil"}}}"##),
        ("dark.vega", ##"{"config": {"background": "expression(alert(1))"}}"##),
    ])
    func textThatCouldLoadRemoteContentIsRejectedAnywhere(path: String, json: String) throws {
        let value = try JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])
        let result = try parse(setting(path, to: value, in: validThemeObject()))
        #expect(result.theme == nil)
        #expect(result.errors.contains { $0.message.contains("url(") }, "\(result.errors)")
    }

    @Test
    func forbiddenTextInAKeyIsRejected() throws {
        let result = try parse(setting("dark.vega", to: ["config": ["https://x": 1]], in: validThemeObject()))
        #expect(errorPaths(result).contains("dark.vega.config.https://x"))
    }

    @Test
    func followTerminalBackgroundMustBeABoolean() throws {
        let result = try parse(setting("light.followTerminalBackground", to: "yes", in: validThemeObject()))
        #expect(errorPaths(result) == ["light.followTerminalBackground"])
    }

    @Test
    func diagramStylesAcceptAPresetOrCustomValues() throws {
        var object = setting("light.mermaid", to: ["preset": "forest"], in: validThemeObject())
        object = setting("dark.mermaid", to: ["variables": ["primaryColor": "#123456", "darkMode": true]], in: object)
        object = setting("light.vega", to: ["preset": "default"], in: object)
        object = setting("dark.vega", to: ["config": ["axis": ["labelColor": "#abcdef", "labelFontSize": 11]]], in: object)
        let result = try parse(object)
        #expect(result.errors.isEmpty, "\(result.errors)")
        let theme = try #require(result.theme)
        #expect(theme.light.mermaid == .preset("forest"))
        #expect(theme.dark.mermaid == .custom(["primaryColor": .string("#123456"), "darkMode": .bool(true)]))
        #expect(theme.light.vega == .preset("default"))
    }

    @Test(arguments: [
        ("light.mermaid", ##"{"preset": "dark", "variables": {}}"##),
        ("light.mermaid", ##"{}"##),
        ("light.mermaid", ##"{"preset": "solarized"}"##),
        ("light.mermaid", ##"{"variables": {"fontFamily": "Helvetica"}}"##),
        ("light.mermaid", ##"{"variables": {"primary-color": "#fff"}}"##),
        ("light.mermaid", ##"{"variables": {"primaryColor": 3}}"##),
        ("dark.vega", ##"{"preset": "nord"}"##),
        ("dark.vega", ##"{"config": "dark"}"##),
        ("dark.vega", ##"{"config": {"mark": {"URL": "local.png"}}}"##),
        ("dark.vega", ##"{"config": {"range": {"category": [{"href": "x.png"}]}}}"##),
        ("dark.vega", ##"{"theme": "dark"}"##),
    ])
    func malformedDiagramStylesAreErrors(path: String, json: String) throws {
        let value = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let result = try parse(setting(path, to: value, in: validThemeObject()))
        #expect(result.theme == nil)
        #expect(errorPaths(result).allSatisfy { $0.hasPrefix(path) }, "\(result.errors)")
        #expect(!result.errors.isEmpty)
    }

    @Test
    func deeplyNestedVegaConfigIsRejected() throws {
        var nested: Any = ["labelColor": "#ffffff"]
        for _ in 0..<13 { nested = ["level": nested] }
        let result = try parse(setting("dark.vega", to: ["config": nested], in: validThemeObject()))
        #expect(result.theme == nil)
        #expect(result.errors.count == 1)
    }

    @Test(arguments: ["Default", "-dark", "my theme", "dark.v2", "über", String(repeating: "a", count: 65), ""])
    func invalidIDsAreErrors(id: String) throws {
        let result = try parse(validThemeObject(), id: id)
        #expect(result.theme == nil)
        #expect(errorPaths(result) == [""])
    }

    @Test(arguments: ["a", "my-theme-2", "0x", String(repeating: "z", count: 64)])
    func validIDsAreAccepted(id: String) throws {
        #expect(try parse(validThemeObject(), id: id).errors.isEmpty)
    }

    @Test(arguments: ["", "   ", String(repeating: "n", count: 81), "Line\nbreak", "Tab\tname"])
    func invalidNamesAreErrors(name: String) throws {
        let result = try parse(setting("name", to: name, in: validThemeObject()))
        #expect(errorPaths(result) == ["name"])
    }

    @Test
    func oversizedFileIsRejectedBeforeParsing() {
        let data = Data(repeating: UInt8(ascii: " "), count: MarkdownThemeParser.maximumFileBytes + 1)
        let result = MarkdownThemeParser.parse(data, id: "big")
        #expect(result.errors.count == 1)
        #expect(result.errors.first?.message.contains("256") == true)
    }

    @Test(arguments: ["{", "[]", "\"theme\"", "{\"name\": \"x\" \"light\": {}}", "{\"name\": \"x\" // comment\n}", ""])
    func nonObjectOrInvalidJSONIsOneError(text: String) {
        let result = MarkdownThemeParser.parse(Data(text.utf8), id: "broken")
        #expect(result.theme == nil)
        #expect(result.errors.count == 1, "\(result.errors)")
    }

    @Test
    func textMatchingItsBackgroundIsAContrastWarningNotAnError() throws {
        let result = try parse(setting("light.colors.link", to: "#ffffff", in: validThemeObject()))
        #expect(result.errors.isEmpty)
        #expect(result.theme != nil)
        let warning = try #require(result.warnings.first { $0.path == "light.colors.link" })
        #expect(warning.message.contains("1.00:1"))
    }

    @Test
    func statusColoursAndLinksInStripedRowsAreContrastChecked() throws {
        var object = setting("dark.colors.danger", to: "#151515", in: validThemeObject())
        object = setting("light.colors.mutedBackground", to: "#111111", in: object)
        object = setting("light.colors.link", to: "#222222", in: object)
        let result = try parse(object)
        #expect(result.errors.isEmpty)
        let paths = result.warnings.map { "\($0.path) \($0.message)" }
        #expect(paths.contains { $0.hasPrefix("dark.colors.danger ") && $0.contains("background") }, "\(paths)")
        #expect(paths.contains { $0.hasPrefix("light.colors.link ") && $0.contains("colors.mutedBackground") }, "\(paths)")
    }

    @Test
    func builtInDefaultThemeHasNoErrorsAndExactlyTheKnownContrastWarnings() throws {
        let data = try Data(contentsOf: defaultThemeURL)
        let result = MarkdownThemeParser.parse(data, id: "default")
        #expect(result.errors.isEmpty, "\(result.errors)")
        // Worked out independently of this code from GitHub's palette. The default
        // theme keeps these colours on purpose: it must match the viewer's original look.
        let expected = [
            "light.syntax.keyword": "4.30:1",
            "light.syntax.builtIn": "3.28:1",
            "light.syntax.tag": "4.35:1",
            "light.syntax.additionText": "4.48:1",
            "dark.syntax.section": "3.73:1",
        ]
        #expect(Set(result.warnings.map(\.path)) == Set(expected.keys))
        for warning in result.warnings {
            #expect(warning.message.contains(expected[warning.path] ?? "?"), "\(warning)")
        }
    }
}

@Suite("Markdown theme catalog")
struct MarkdownThemeCatalogTests {
    private func makeDirectories() throws -> (root: URL, builtIn: URL, user: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cmux-theme-catalog-\(UUID().uuidString)")
        let builtIn = root.appendingPathComponent("builtin", isDirectory: true)
        let user = root.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: builtIn, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        return (root, builtIn, user)
    }

    private func write(_ object: Any, to url: URL) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    @Test
    func loadsGoodFilesNextToBrokenOnesAndKeepsDefaultFirst() throws {
        let dirs = try makeDirectories()
        defer { try? FileManager.default.removeItem(at: dirs.root) }
        try write(validThemeObject(), to: dirs.builtIn.appendingPathComponent("aaa.json"))
        try write(validThemeObject(), to: dirs.builtIn.appendingPathComponent("default.json"))
        try write(validThemeObject(), to: dirs.user.appendingPathComponent("mine.json"))
        try Data("{ not json".utf8).write(to: dirs.user.appendingPathComponent("broken.json"))
        try write(validThemeObject(), to: dirs.user.appendingPathComponent("default.json"))
        try write(validThemeObject(), to: dirs.user.appendingPathComponent(".hidden.json"))
        try Data("ignored".utf8).write(to: dirs.user.appendingPathComponent("notes.txt"))
        try FileManager.default.createDirectory(
            at: dirs.user.appendingPathComponent("folder.json", isDirectory: true),
            withIntermediateDirectories: true
        )
        let outside = dirs.root.appendingPathComponent("outside.json")
        try write(validThemeObject(), to: outside)
        try FileManager.default.createSymbolicLink(
            at: dirs.user.appendingPathComponent("linked.json"),
            withDestinationURL: outside
        )

        let entries = MarkdownThemeCatalog.load(builtInDirectory: dirs.builtIn, userDirectory: dirs.user)

        #expect(entries.map(\.id) == ["default", "aaa", "broken", "default", "linked", "mine"])
        #expect(entries.map(\.source) == [.builtIn, .builtIn, .user, .user, .user, .user])
        #expect(entries[2].theme == nil && entries[2].issues.count == 1)
        #expect(entries[3].theme == nil, "a user file must not replace the built-in default")
        #expect(entries[3].issues.first?.message.contains("built-in") == true)
        #expect(entries[4].theme != nil, "a symlinked user theme loads")
        #expect(entries[5].theme?.name == "Test Theme")
    }

    @Test
    func userDirectoryThatIsASymlinkIsListed() throws {
        let dirs = try makeDirectories()
        defer { try? FileManager.default.removeItem(at: dirs.root) }
        try write(validThemeObject(), to: dirs.user.appendingPathComponent("kept-in-dotfiles.json"))
        let link = dirs.root.appendingPathComponent("markdown-themes")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dirs.user)

        let entries = MarkdownThemeCatalog.load(builtInDirectory: nil, userDirectory: link)

        #expect(entries.map(\.id) == ["kept-in-dotfiles"])
        #expect(entries.first?.theme != nil)
    }

    @Test
    func missingDirectoriesGiveNoEntries() {
        let missing = URL(fileURLWithPath: "/nonexistent-cmux-\(UUID().uuidString)")
        #expect(MarkdownThemeCatalog.load(builtInDirectory: missing, userDirectory: nil).isEmpty)
    }

    @Test
    func userThemesLiveNextToCmuxJSON() {
        let directory = MarkdownThemeCatalog.userThemesDirectory(settingsDirectory: URL(fileURLWithPath: "/x/.config/cmux"))
        #expect(directory.path == "/x/.config/cmux/markdown-themes")
    }
}

@Suite("Markdown theme resolution")
struct MarkdownThemeResolverTests {
    private func theme(follow: Bool = false, mutate: (inout [String: Any]) -> Void = { _ in }) throws -> MarkdownTheme {
        var object = setting("light.followTerminalBackground", to: follow, in: validThemeObject())
        object = setting("dark.followTerminalBackground", to: follow, in: object)
        mutate(&object)
        return try #require(try parse(object).theme)
    }

    @Test(arguments: [("#808080", false), ("#7f7f7f", true), ("#fafafa", false), ("#1d1f21", true)])
    func autoPicksTheModeFromTerminalBrightness(background: String, expectDark: Bool) throws {
        let resolution = MarkdownThemeResolver.resolve(
            try theme(),
            appearance: .auto,
            terminalBackground: try #require(NSColor(hex: background))
        )
        #expect(resolution.isDark == expectDark)
    }

    @Test
    func fixedBackgroundThemeSetsItsOwnBackgroundAndEveryColour() throws {
        let resolution = MarkdownThemeResolver.resolve(try theme(), appearance: .dark, terminalBackground: .white)
        #expect(resolution.isDark)
        #expect(resolution.panelBackground?.hex == "#101010")
        #expect(resolution.cssVariables["--bgColor-default"] == "#101010")
        for role in MarkdownThemeColorRole.allCases {
            #expect(resolution.cssVariables[role.cssVariable] == "#eeeeee", "\(role)")
        }
        #expect(resolution.cssVariables.count == MarkdownThemeColorRole.allCases.count + 1)
    }

    @Test
    func followingThemeUsesTheTerminalWhenBrightnessMatches() throws {
        let terminal = try #require(NSColor(hex: "#1d1f21"))
        let resolution = MarkdownThemeResolver.resolve(try theme(follow: true), appearance: .auto, terminalBackground: terminal)
        #expect(resolution.panelBackground == nil)
        #expect(resolution.cssVariables["--bgColor-default"] == "transparent")
        let derived = MarkdownThemeResolver.terminalDerivedColors(terminal.markdownOpaqueSRGB, isDark: true)
        for role in MarkdownThemeColorRole.followedTerminalRoles {
            #expect(resolution.cssVariables[role.cssVariable] == derived[role]?.markdownCSSColor, "\(role)")
            #expect(resolution.cssVariables[role.cssVariable]?.hasPrefix("rgba(255, 255, 255, ") == true)
        }
        #expect(resolution.cssVariables["--fgColor-default"] == "#eeeeee")
    }

    @Test
    func followingThemeForcedToTheOtherModeUsesTheFileBackground() throws {
        let terminal = try #require(NSColor(hex: "#1d1f21"))
        let resolution = MarkdownThemeResolver.resolve(try theme(follow: true), appearance: .light, terminalBackground: terminal)
        #expect(!resolution.isDark)
        #expect(resolution.panelBackground?.hex == "#ffffff")
        #expect(resolution.cssVariables["--bgColor-default"] == "#ffffff")
        #expect(resolution.cssVariables["--bgColor-muted"] == "#111111")
    }

    @Test
    func derivedDiagramColoursAreOpaqueAndComeFromTheProsePalette() throws {
        let customised = try theme(follow: true) { object in
            object = setting("dark.colors.link", to: "#3366ff", in: object)
            object = setting("dark.colors.mutedBackground", to: "#ffffff20", in: object)
        }
        let resolution = MarkdownThemeResolver.resolve(customised, appearance: .dark, terminalBackground: .white)
        guard case .object(let variables)? = resolution.mermaid["themeVariables"] else {
            Issue.record("no derived Mermaid variables: \(resolution.mermaid)")
            return
        }
        #expect(resolution.mermaid["theme"] == .string("base"))
        #expect(variables["darkMode"] == .bool(true))
        #expect(variables["primaryColor"] == .string("#2e2e2e"), "translucent colours are painted over the background")
        for (key, value) in variables where key != "darkMode" {
            guard case .string(let hex) = value else { Issue.record("\(key) is not a string"); continue }
            #expect(MarkdownThemeColor(hex: hex)?.isOpaque == true, "\(key)=\(hex)")
        }
        guard case .object(let config)? = resolution.vega["config"],
              case .object(let range)? = config["range"],
              case .array(let category)? = range["category"] else {
            Issue.record("no derived Vega config: \(resolution.vega)")
            return
        }
        #expect(category.first == .string("#3366ff"))
    }

    @Test
    func presetsPassThroughAndVegaDefaultMeansNoTheme() throws {
        let customised = try theme { object in
            object = setting("light.mermaid", to: ["preset": "neutral"], in: object)
            object = setting("light.vega", to: ["preset": "default"], in: object)
            object = setting("dark.vega", to: ["preset": "dark"], in: object)
        }
        let light = MarkdownThemeResolver.resolve(customised, appearance: .light, terminalBackground: .white)
        let dark = MarkdownThemeResolver.resolve(customised, appearance: .dark, terminalBackground: .white)
        #expect(light.mermaid == ["theme": .string("neutral")])
        #expect(light.vega.isEmpty)
        #expect(dark.vega == ["theme": .string("dark")])
    }

    @Test
    func syntaxCSSKeepsGitHubRuleOrderAndUsesEveryColour() throws {
        let colours = Dictionary(uniqueKeysWithValues: MarkdownThemeSyntaxRole.allCases.enumerated().map { index, role in
            (role, MarkdownThemeColor(red: UInt8(index + 1), green: 0, blue: 0))
        })
        let css = MarkdownThemeResolver.syntaxCSS(try #require(MarkdownThemePalette(colours)))
        for role in MarkdownThemeSyntaxRole.allCases {
            #expect(css.contains(colours[role]!.hex), "\(role)")
        }
        let keyword = try #require(css.range(of: ".hljs-keyword"))
        let constant = try #require(css.range(of: ".hljs-literal"))
        #expect(keyword.lowerBound < constant.lowerBound, "keyword rules must precede the constant rules they outrank")
        #expect(css.contains(".hljs-section{color:#090000;font-weight:700}"))
        #expect(!css.lowercased().contains("url("))
    }
}
