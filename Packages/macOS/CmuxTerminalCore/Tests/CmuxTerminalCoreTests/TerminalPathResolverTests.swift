import Foundation
import Testing
import CmuxTerminalCore

private func existsIn(_ existingPaths: Set<String>) -> @Sendable (String) -> Bool {
    { path in existingPaths.contains((path as NSString).standardizingPath) }
}

@Suite struct TerminalPathTrailingPunctuationTests {
    @Test func trimsTrailingPeriodAfterMarkdownFile() {
        #expect(
            "~/ClaudeCode/feature-spec-template.md.".trimmingTrailingTerminalPunctuation()
                == "~/ClaudeCode/feature-spec-template.md"
        )
    }

    @Test func trimsTrailingCommaInList() {
        #expect(
            "/tmp/fixtures/first.txt,".trimmingTrailingTerminalPunctuation()
                == "/tmp/fixtures/first.txt"
        )
    }

    @Test func trimsTrailingCloseParenWhenNoBalancedOpenParen() {
        #expect(
            "/tmp/fixtures/notes.txt)".trimmingTrailingTerminalPunctuation()
                == "/tmp/fixtures/notes.txt"
        )
    }

    @Test func preservesBalancedParensInMiddleOfPath() {
        #expect(
            "/tmp/fixtures/report (draft)/notes.txt".trimmingTrailingTerminalPunctuation()
                == "/tmp/fixtures/report (draft)/notes.txt"
        )
    }

    @Test func stripsMultipleTrailingPunctuationCharacters() {
        #expect(
            "/tmp/fixtures/report (draft).md).,!?\"".trimmingTrailingTerminalPunctuation()
                == "/tmp/fixtures/report (draft).md"
        )
    }

    @Test func trimsTrailingClosingQuote() {
        #expect(
            "/tmp/fixtures/notes.txt\"".trimmingTrailingTerminalPunctuation()
                == "/tmp/fixtures/notes.txt"
        )
    }
}

@Suite struct TerminalQuicklookPathResolutionTests {
    @Test func fallsBackToStrippedPathWhenLiteralPathIsMissing() {
        let strippedPath = "/tmp/cmux-cmdclick-path.md"
        #expect(
            TerminalPathResolver(fileExists: existsIn([strippedPath])).resolveQuicklookPath(
                "\(strippedPath).",
                cwd: "/tmp"
            ) == strippedPath
        )
    }

    @Test func prefersLiteralPathThatReallyEndsWithDot() {
        let literalPath = "/tmp/cmux-cmdclick-literal-dot.md."
        let strippedPath = "/tmp/cmux-cmdclick-literal-dot.md"
        #expect(
            TerminalPathResolver(fileExists: existsIn([literalPath, strippedPath])).resolveQuicklookPath(
                literalPath,
                cwd: "/tmp"
            ) == literalPath
        )
    }

    @Test func prefersLiteralPathThatReallyEndsWithParen() {
        let literalPath = "/tmp/cmux-cmdclick-literal-paren)"
        let strippedPath = "/tmp/cmux-cmdclick-literal-paren"
        #expect(
            TerminalPathResolver(fileExists: existsIn([literalPath, strippedPath])).resolveQuicklookPath(
                literalPath,
                cwd: "/tmp"
            ) == literalPath
        )
    }

    @Test func resolvesRelativeMarkdownPathWithTrailingDot() {
        let cwd = "/Users/dev/project"
        let existingFile = "/Users/dev/project/docs/specs/2026-05-22-test.md"
        #expect(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveQuicklookPath(
                "docs/specs/2026-05-22-test.md.",
                cwd: cwd
            ) == existingFile
        )
    }

    @Test func resolvesRelativePathWithTrailingComma() {
        let cwd = "/Users/dev/project"
        let existingFile = "/Users/dev/project/src/main.swift"
        #expect(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveQuicklookPath(
                "src/main.swift,",
                cwd: cwd
            ) == existingFile
        )
    }

    @Test func returnsNilForRelativePathThatDoesNotExist() {
        #expect(
            TerminalPathResolver(fileExists: existsIn([])).resolveQuicklookPath(
                "docs/nonexistent.md.",
                cwd: "/Users/dev/project"
            ) == nil
        )
    }

    @Test func relativeCandidateWithoutCwdIsSkipped() {
        #expect(
            TerminalPathResolver(fileExists: { _ in true }).resolveQuicklookPath(
                "src/main.swift",
                cwd: nil
            ) == nil
        )
    }

    @Test func unquotesShellQuotedToken() {
        let existingFile = "/tmp/cmux quicklook spaced.md"
        #expect(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveQuicklookPath(
                "\"\(existingFile)\"",
                cwd: "/tmp"
            ) == existingFile
        )
    }

    @Test func unescapesBackslashEscapedSpaces() {
        let existingFile = "/tmp/cmux quicklook escaped.md"
        #expect(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveQuicklookPath(
                "/tmp/cmux\\ quicklook\\ escaped.md",
                cwd: "/tmp"
            ) == existingFile
        )
    }
}

@Suite struct TerminalOpenURLFilePathTests {
    @Test func resolvesAbsoluteMarkdownPathWithTrailingDot() {
        let existingFile = "/Users/dev/project/skills/marketing/data/lawrencecchen-tweets.md"
        #expect(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveOpenURLFilePath(
                "\(existingFile).",
                cwd: "/Users/dev/project"
            ) == existingFile
        )
    }

    @Test func resolvesQuotedAbsoluteMarkdownPathWithTrailingDot() {
        let existingFile = "/Users/dev/project/skills/marketing/data/lawrencecchen-tweets.md"
        #expect(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveOpenURLFilePath(
                "\"\(existingFile).\"",
                cwd: "/Users/dev/project"
            ) == existingFile
        )
    }

    @Test func textWithURLSchemeIsNeverTreatedAsFilePath() {
        #expect(
            TerminalPathResolver(fileExists: { _ in true }).resolveOpenURLFilePath(
                "file:///tmp/test.md",
                cwd: "/tmp"
            ) == nil
        )
        #expect(
            TerminalPathResolver(fileExists: { _ in true }).resolveOpenURLFilePath(
                "mailto:test@example.com",
                cwd: "/tmp"
            ) == nil
        )
    }

    @Test func schemelessRelativeAndAbsoluteTextStaysEligible() {
        let relative = "/Users/dev/project/docs/specs/2026-05-22-test.md"
        #expect(
            TerminalPathResolver(fileExists: existsIn([relative])).resolveOpenURLFilePath(
                "docs/specs/2026-05-22-test.md.",
                cwd: "/Users/dev/project"
            ) == relative
        )
    }
}

@Suite struct TerminalVisibleLineResolutionTests {
    @Test func visibleLinesKeepsTrailingRowsOnly() {
        let text = "one\ntwo\nthree\nfour"
        #expect(text.visibleLines(rows: 2) == ["three", "four"])
        #expect(text.visibleLines(rows: 10) == ["one", "two", "three", "four"])
    }

    @Test func visibleLinesPreservesEmptyLines() {
        #expect("a\n\nb".visibleLines(rows: 3) == ["a", "", "b"])
    }

    @Test func resolvesRawSegmentUnderColumn() throws {
        let existingFile = "/tmp/cmux-visible-line.md"
        let line = "open /tmp/cmux-visible-line.md now"
        let resolution = try #require(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveVisibleLinePath(
                line,
                column: 8,
                cwd: "/tmp"
            )
        )
        #expect(resolution.path == existingFile)
        #expect(resolution.rawToken == "/tmp/cmux-visible-line.md")
    }

    @Test func resolvesShellEscapedTokenSpanningSpaces() throws {
        let existingFile = "/tmp/cmux visible escaped.md"
        let line = "cat /tmp/cmux\\ visible\\ escaped.md"
        let resolution = try #require(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveVisibleLinePath(
                line,
                column: 6,
                cwd: "/tmp"
            )
        )
        #expect(resolution.path == existingFile)
    }

    @Test func returnsNilWhenColumnSitsOnHardDelimiter() {
        #expect(
            TerminalPathResolver(fileExists: { _ in true }).resolveVisibleLinePath(
                "a\tb",
                column: 1,
                cwd: "/tmp"
            ) == nil
        )
    }

    @Test func resolvesDashBulletPrefixedSpacedPathUnderColumn() throws {
        let existingFile = "/tmp/fixture/Standard - Consultant Agreement.docx"
        let line = "- Standard - Consultant Agreement.docx"
        let resolution = try #require(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveVisibleLinePath(
                line,
                column: 4,
                cwd: "/tmp/fixture"
            )
        )
        #expect(resolution.path == existingFile)
        #expect(resolution.rawToken == "Standard - Consultant Agreement.docx")
    }

    @Test func prefersLiteralBulletNamedFileOverStrippedVariant() throws {
        let bulletNamedFile = "/tmp/fixture/- notes.md"
        let resolution = try #require(
            TerminalPathResolver(fileExists: existsIn([bulletNamedFile])).resolveVisibleLinePath(
                "- notes.md",
                column: 3,
                cwd: "/tmp/fixture"
            )
        )
        #expect(resolution.path == bulletNamedFile)
        #expect(resolution.rawToken == "- notes.md")
    }

    @Test func asteriskBulletStripsToExistingPath() throws {
        let existingFile = "/tmp/fixture/todo list.txt"
        let resolution = try #require(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveVisibleLinePath(
                "* todo list.txt",
                column: 4,
                cwd: "/tmp/fixture"
            )
        )
        #expect(resolution.path == existingFile)
        #expect(resolution.rawToken == "todo list.txt")
    }

    @Test func interiorDashesSurviveBulletStripping() throws {
        let existingFile = "/tmp/fixture/a - b - c.txt"
        let resolution = try #require(
            TerminalPathResolver(fileExists: existsIn([existingFile])).resolveVisibleLinePath(
                "- a - b - c.txt",
                column: 6,
                cwd: "/tmp/fixture"
            )
        )
        #expect(resolution.path == existingFile)
        #expect(resolution.rawToken == "a - b - c.txt")
    }
}

@Suite struct TerminalFileReferenceResolutionTests {
    private let cwd = "/Users/dev/project"
    private let notes = "/Users/dev/project/docs/notes.md"

    @Test func relativeMarkdownPathWithLineKeepsTheLine() {
        let reference = TerminalPathResolver(fileExists: existsIn([notes]))
            .resolveOpenURLFileReference("docs/notes.md:12", cwd: cwd)
        #expect(reference == TerminalFileReference(path: notes, line: 12))
    }

    @Test func lineAndColumnAreBothKept() {
        let reference = TerminalPathResolver(fileExists: existsIn([notes]))
            .resolveOpenURLFileReference("docs/notes.md:12:4", cwd: cwd)
        #expect(reference == TerminalFileReference(path: notes, line: 12, column: 4))
    }

    @Test func trailingSentencePunctuationAfterTheLineIsTrimmed() {
        let reference = TerminalPathResolver(fileExists: existsIn([notes]))
            .resolveOpenURLFileReference("docs/notes.md:12.", cwd: cwd)
        #expect(reference == TerminalFileReference(path: notes, line: 12))
    }

    @Test func bareNameWithLineResolvesEvenThoughItParsesAsAURLScheme() {
        let bare = "/Users/dev/project/notes.md"
        let reference = TerminalPathResolver(fileExists: existsIn([bare]))
            .resolveOpenURLFileReference("notes.md:12", cwd: cwd)
        #expect(reference == TerminalFileReference(path: bare, line: 12))
    }

    @Test func literalFileNameWithColonNumberWinsOverTheLineReading() {
        let literal = "/Users/dev/project/report:42"
        let reference = TerminalPathResolver(fileExists: existsIn([literal, "/Users/dev/project/report"]))
            .resolveOpenURLFileReference("report:42", cwd: cwd)
        #expect(reference == TerminalFileReference(path: literal))
    }

    @Test func pathWithoutLineResolvesWithoutLine() {
        let reference = TerminalPathResolver(fileExists: existsIn([notes]))
            .resolveOpenURLFileReference("docs/notes.md", cwd: cwd)
        #expect(reference == TerminalFileReference(path: notes))
    }

    @Test func missingFileWithLineResolvesToNothing() {
        #expect(
            TerminalPathResolver(fileExists: existsIn([notes]))
                .resolveOpenURLFileReference("docs/missing.md:12", cwd: cwd) == nil
        )
    }

    @Test func zeroAndNegativeLinesAreNotLocations() {
        let resolver = TerminalPathResolver(fileExists: existsIn([notes]))
        #expect(resolver.resolveOpenURLFileReference("docs/notes.md:0", cwd: cwd) == nil)
        #expect(resolver.resolveOpenURLFileReference("docs/notes.md:-3", cwd: cwd) == nil)
    }

    /// A bare trailing colon is sentence punctuation ("see docs/notes.md:"), so
    /// the existing trailing-punctuation trimming opens the file without a line.
    @Test func trailingColonWithoutNumberOpensTheFileWithoutALine() {
        let reference = TerminalPathResolver(fileExists: existsIn([notes]))
            .resolveOpenURLFileReference("docs/notes.md:", cwd: cwd)
        #expect(reference == TerminalFileReference(path: notes))
    }

    @Test func webURLWithPortIsNeverAFileLocation() {
        let resolver = TerminalPathResolver(fileExists: { _ in true })
        #expect(resolver.resolveOpenURLFileReference("https://example.com:443", cwd: cwd) == nil)
        #expect(resolver.resolveOpenURLFileReference("http://localhost:3000", cwd: cwd) == nil)
        #expect(resolver.resolveOpenURLFileReference("mailto:test@example.com", cwd: cwd) == nil)
    }

    @Test func localFileURLWithLineResolves() {
        let reference = TerminalPathResolver(fileExists: existsIn([notes]))
            .resolveOpenURLFileReference("file://\(notes):7", cwd: nil)
        #expect(reference == TerminalFileReference(path: notes, line: 7))
    }

    @Test func remoteFileURLIsRejected() {
        #expect(
            TerminalPathResolver(fileExists: { _ in true })
                .resolveOpenURLFileReference("file://build-host/tmp/notes.md:7", cwd: cwd) == nil
        )
    }

    @Test func relativeLocationWithoutCwdIsSkipped() {
        #expect(
            TerminalPathResolver(fileExists: { _ in true })
                .resolveOpenURLFileReference("docs/notes.md:12", cwd: nil) == nil
        )
    }

    @Test func existingOpenURLFilePathContractIsUnchanged() {
        let resolver = TerminalPathResolver(fileExists: existsIn([notes]))
        #expect(resolver.resolveOpenURLFilePath("docs/notes.md:12", cwd: cwd) == nil)
        #expect(resolver.resolveOpenURLFilePath("docs/notes.md", cwd: cwd) == notes)
    }
}
