import XCTest
import Foundation

final class TerminalCmdClickUITests: XCTestCase {
    private enum DisplayMode: String {
        case escaped
        case raw
    }

    private enum LineFormat: String {
        case grid
        case log
        case altScreenLog = "alt_screen_log"
        case osc8
        /// Target row with decoy rows above and below it, stopping short of the
        /// last row so the viewport keeps blank rows under the prompt.
        case blankTail = "blank_tail"
        /// Same, with a soft-wrapped header line above the decoy block.
        case wrappedBlankTail = "wrapped_blank_tail"
        /// A bare GitHub reference cmux itself must recognize.
        case githubReference = "reference"
    }

    private struct SetupData {
        let expectedPath: String
        let payload: [String: Any]
    }

    private var hoverDiagnosticsPath = ""
    private var openCapturePath = ""
    private var openURLCapturePath = ""
    private var setupDataPath = ""
    private var commandPath = ""
    private var fixtureDirectoryURL: URL!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false

        fixtureDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-ui-test-terminal-cmd-click-\(UUID().uuidString)", isDirectory: true)
        hoverDiagnosticsPath = fixtureDirectoryURL.appendingPathComponent("hover.json").path
        openCapturePath = fixtureDirectoryURL.appendingPathComponent("open.log").path
        openURLCapturePath = fixtureDirectoryURL.appendingPathComponent("open-url.log").path
        setupDataPath = fixtureDirectoryURL.appendingPathComponent("setup.json").path
        commandPath = fixtureDirectoryURL.appendingPathComponent("command.json").path

        try? FileManager.default.removeItem(atPath: hoverDiagnosticsPath)
        try? FileManager.default.removeItem(atPath: openCapturePath)
        try? FileManager.default.removeItem(atPath: openURLCapturePath)
        try? FileManager.default.removeItem(atPath: setupDataPath)
        try? FileManager.default.removeItem(atPath: commandPath)
        try? FileManager.default.createDirectory(at: fixtureDirectoryURL, withIntermediateDirectories: true)
        XCTAssertTrue(
            FileManager.default.createFile(
                atPath: commandPath,
                contents: Data("{}".utf8)
            ),
            "Expected shared command file to be writable at \(commandPath)"
        )
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: hoverDiagnosticsPath)
        try? FileManager.default.removeItem(atPath: openCapturePath)
        try? FileManager.default.removeItem(atPath: openURLCapturePath)
        try? FileManager.default.removeItem(atPath: setupDataPath)
        try? FileManager.default.removeItem(atPath: commandPath)
        try? FileManager.default.removeItem(at: fixtureDirectoryURL)
        super.tearDown()
    }

    func testHoldingCommandAfterSelectionSuppresssCommandHoverDispatch() throws {
        let app = launchApp(captureOpenPaths: false, captureHoverDiagnostics: true)
        defer { app.terminate() }

        _ = try waitForReadySetup()
        let result = try runCommand(action: "select_token_and_hold_command")

        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected setup harness to create a selection and suppress cmd-hover. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandSelectionActive"] as? String,
            "1",
            "Expected a real Ghostty selection before holding Command. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandHoverSuppressed"] as? String,
            "1",
            "Expected cmd-hover suppression to trigger while selection stayed active. result=\(result)"
        )

        guard let diagnostics = waitForHoverDiagnostics(timeout: 5.0) else {
            XCTFail("Expected hover diagnostics after holding Command with an active selection. result=\(result)")
            return
        }

        let suppressedCount = diagnostics["suppressed_command_hover_count"] as? Int ?? 0
        let forwardedCount = diagnostics["forwarded_command_hover_count"] as? Int ?? 0
        XCTAssertGreaterThanOrEqual(
            suppressedCount,
            1,
            "Expected holding Command after selecting text to suppress command hover dispatch. diagnostics=\(diagnostics)"
        )
        XCTAssertEqual(
            forwardedCount,
            0,
            "Expected no command-modified hover dispatch to reach Ghostty while selection is active. diagnostics=\(diagnostics)"
        )
    }

    func testCmdClickEscapedPathWithSpacesOpensResolvedFile() throws {
        let app = launchApp(
            displayMode: .escaped,
            captureOpenPaths: true,
            captureHoverDiagnostics: false
        )
        defer { app.terminate() }

        let fileName = "Cmd Click Fixture.txt"
        let setup = try waitForReadySetup()
        let expectedPath = fixtureDirectoryURL.appendingPathComponent(fileName).path

        XCTAssertEqual(setup.expectedPath, expectedPath)

        let result = try runCommand(action: "cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-click harness to open the escaped-space path. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedPath"] as? String,
            expectedPath,
            "Expected cmd-click to resolve the escaped-space path to the real file. result=\(result)"
        )

        let openedPaths = waitForCapturedOpenPaths(timeout: 5.0)
        guard !openedPaths.isEmpty else {
            XCTFail("Expected cmd-click capture log after running the command harness. result=\(result)")
            return
        }

        XCTAssertTrue(
            openedPaths.contains(expectedPath),
            "Expected cmd-click to resolve the escaped-space path to the real file. opened=\(openedPaths) expected=\(expectedPath)"
        )
    }

    func testCmdClickRawLsStylePathWithSpacesOpensResolvedFile() throws {
        let app = launchApp(
            displayMode: .raw,
            captureOpenPaths: true,
            captureHoverDiagnostics: false
        )
        defer { app.terminate() }

        let fileName = "Cmd Click Fixture.txt"
        let setup = try waitForReadySetup()
        let expectedPath = fixtureDirectoryURL.appendingPathComponent(fileName).path

        XCTAssertEqual(setup.expectedPath, expectedPath)

        let result = try runCommand(action: "cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-click harness to open the raw-space path. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedPath"] as? String,
            expectedPath,
            "Expected cmd-click to resolve the raw-space path to the real file. result=\(result)"
        )

        let openedPaths = waitForCapturedOpenPaths(timeout: 5.0)
        guard !openedPaths.isEmpty else {
            XCTFail("Expected cmd-click capture log after running the raw-space command harness. result=\(result)")
            return
        }

        XCTAssertTrue(
            openedPaths.contains(expectedPath),
            "Expected cmd-click to resolve the raw-space path to the real file. opened=\(openedPaths) expected=\(expectedPath)"
        )
    }

    // With both cmux file routes off, a program's OSC 8 `file://` link goes
    // to the URL route (macOS opens it) and nothing else acts on the click.
    // The fixture shell sits in the fixture directory, so the link's visible
    // text also resolves to the same file: before click routing became
    // exclusive, the path fallback opened it a second time in the preferred
    // editor.
    func testStationaryCmdClickOsc8FileHyperlinkOpensURLOnlyWhenCmuxRoutesAreOff() throws {
        let fileName = "Issue 3557 Link.md"
        let app = launchApp(
            displayMode: .raw,
            lineFormat: .osc8,
            fileName: fileName,
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            openSupportedFilesInCmux: false,
            openMarkdownInCmuxViewer: false
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedURL = URL(fileURLWithPath: expectedPath(for: fileName)).absoluteString
        XCTAssertEqual(URL(fileURLWithPath: setup.expectedPath).absoluteString, expectedURL)

        let result = try runCommand(action: "stationary_cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected stationary cmd-click on an OSC 8 file hyperlink to open the URL. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedURL"] as? String,
            expectedURL,
            "Expected OSC 8 cmd-click to route through Ghostty's open-url action. result=\(result)"
        )

        let openedURLs = waitForCapturedOpenPaths(timeout: 5.0, path: openURLCapturePath)
        guard !openedURLs.isEmpty else {
            XCTFail("Expected open capture after stationary OSC 8 cmd-click. result=\(result)")
            return
        }
        XCTAssertEqual(
            openedURLs,
            [expectedURL],
            "Expected stationary OSC 8 cmd-click to open \(expectedURL) exactly once. opened=\(openedURLs)"
        )
        XCTAssertTrue(
            waitForOpenCountToStay(0, timeout: 1.0),
            "Expected no second opener (preferred editor) for the same click. opened=\(loadCapturedOpenPaths())"
        )
        let panels = try openPanels()
        XCTAssertEqual(panels.markdown, [], "Expected no cmux Markdown viewer with routes off. panels=\(panels)")
        XCTAssertEqual(panels.filePreview, [], "Expected no cmux file preview with routes off. panels=\(panels)")
    }

    // agy prints `file:///abs/path.md` OSC 8 links. With the Markdown route
    // on, the click opens the cmux Markdown viewer and nothing else: not the
    // macOS default app (the URL route) and not the preferred editor.
    func testStationaryCmdClickOsc8MarkdownFileHyperlinkOpensOnlyInMarkdownViewer() throws {
        let fileName = "Agy Assessment.md"
        let app = launchApp(
            displayMode: .raw,
            lineFormat: .osc8,
            fileName: fileName,
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            openSupportedFilesInCmux: false,
            openMarkdownInCmuxViewer: true
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = canonicalPath(expectedPath(for: fileName))
        XCTAssertEqual(canonicalPath(setup.expectedPath), expectedResolvedPath)

        _ = try runCommand(action: "stationary_cmd_click_token")

        let panels = try waitForOpenPanels(timeout: 5.0) { !$0.markdown.isEmpty }
        XCTAssertEqual(
            panels.markdown,
            [expectedResolvedPath],
            "Expected the OSC 8 file link to open once in the cmux Markdown viewer. panels=\(panels)"
        )
        XCTAssertEqual(panels.filePreview, [], "Expected no generic file preview. panels=\(panels)")
        XCTAssertEqual(
            loadCapturedOpenPaths(path: openURLCapturePath),
            [],
            "Expected the OSC 8 file link not to reach the URL route (macOS default app)."
        )
        XCTAssertTrue(
            waitForOpenCountToStay(0, timeout: 1.0),
            "Expected no preferred-editor open for the same click. opened=\(loadCapturedOpenPaths())"
        )
    }

    func testStationaryCmdClickOsc8PngFileHyperlinkOpensOnlyInFilePreview() throws {
        let fileName = "Agy Screenshot.png"
        let app = launchApp(
            displayMode: .raw,
            lineFormat: .osc8,
            fileName: fileName,
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            openSupportedFilesInCmux: true,
            openMarkdownInCmuxViewer: false
        )
        defer { app.terminate() }

        _ = try waitForReadySetup()
        let expectedResolvedPath = canonicalPath(expectedPath(for: fileName))

        _ = try runCommand(action: "stationary_cmd_click_token")

        let panels = try waitForOpenPanels(timeout: 5.0) { !$0.filePreview.isEmpty }
        XCTAssertEqual(
            panels.filePreview,
            [expectedResolvedPath],
            "Expected the OSC 8 file link to open once in the cmux file preview. panels=\(panels)"
        )
        XCTAssertEqual(panels.markdown, [], "Expected no Markdown viewer for a PNG. panels=\(panels)")
        XCTAssertEqual(
            loadCapturedOpenPaths(path: openURLCapturePath),
            [],
            "Expected the OSC 8 file link not to reach the URL route (macOS default app)."
        )
        XCTAssertTrue(
            waitForOpenCountToStay(0, timeout: 1.0),
            "Expected no preferred-editor open for the same click. opened=\(loadCapturedOpenPaths())"
        )
    }

    // A link to a folder is not a file cmux can show, so it stays on the URL
    // route (Finder) even with both cmux routes on.
    func testStationaryCmdClickOsc8FolderHyperlinkStaysOnURLRoute() throws {
        let folderName = "Agy Output Folder"
        let app = launchApp(
            displayMode: .raw,
            lineFormat: .osc8,
            fileName: folderName,
            fixtureIsDirectory: true,
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            openSupportedFilesInCmux: true,
            openMarkdownInCmuxViewer: true
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = canonicalPath(expectedPath(for: folderName))
        XCTAssertEqual(canonicalPath(setup.expectedPath), expectedResolvedPath)

        let result = try runCommand(action: "stationary_cmd_click_token")
        let openedURL = (result["lastCommandOpenedURL"] as? String).flatMap(URL.init(string:))
        XCTAssertEqual(
            openedURL.map { canonicalPath($0.path) },
            expectedResolvedPath,
            "Expected the folder link to stay on the URL route. result=\(result)"
        )
        XCTAssertTrue(
            waitForOpenCountToStay(0, timeout: 1.0),
            "Expected no preferred-editor open for the folder. opened=\(loadCapturedOpenPaths())"
        )
        let panels = try openPanels()
        XCTAssertEqual(panels.markdown + panels.filePreview, [], "Expected no cmux panel for a folder. panels=\(panels)")
    }

    func testCmdClickRawLsStylePathPrefersSnapshotWhenQuicklookDisagrees() throws {
        let app = launchApp(
            displayMode: .raw,
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            quicklookOverride: "OtherFile"
        )
        defer { app.terminate() }

        let fileName = "Cmd Click Fixture.txt"
        let setup = try waitForReadySetup()
        let expectedPath = fixtureDirectoryURL.appendingPathComponent(fileName).path
        let wrongQuicklookPath = fixtureDirectoryURL.appendingPathComponent("OtherFile").path

        XCTAssertEqual(setup.expectedPath, expectedPath)

        let result = try runCommand(action: "cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-click to prefer the snapshot-expanded raw-space path when quicklook disagrees. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedPath"] as? String,
            expectedPath,
            "Expected cmd-click to prefer the snapshot-expanded raw-space path when quicklook disagrees. result=\(result)"
        )
        if let lastCommandResult = result["lastCommandResult"] as? [String: Any] {
            XCTAssertEqual(
                lastCommandResult["resolutionSource"] as? String,
                "snapshot",
                "Expected disagreement cases to resolve through the snapshot path expander. result=\(result)"
            )
        }

        let openedPaths = waitForCapturedOpenPaths(timeout: 5.0)
        guard !openedPaths.isEmpty else {
            XCTFail("Expected cmd-click capture log after forcing a quicklook mismatch. result=\(result)")
            return
        }

        XCTAssertTrue(
            openedPaths.contains(expectedPath),
            "Expected cmd-click to open the intended raw-space path. opened=\(openedPaths) expected=\(expectedPath)"
        )
        XCTAssertFalse(
            openedPaths.contains(wrongQuicklookPath),
            "Expected cmd-click to reject the mismatched quicklook path. opened=\(openedPaths) wrong=\(wrongQuicklookPath)"
        )
    }

    func testCmdClickRawLsStylePathPrefersPointSnapshotWhenViewportOffsetDisagrees() throws {
        let app = launchApp(
            displayMode: .raw,
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            viewportOffsetDelta: 24
        )
        defer { app.terminate() }

        let fileName = "Cmd Click Fixture.txt"
        let setup = try waitForReadySetup()
        let expectedPath = fixtureDirectoryURL.appendingPathComponent(fileName).path
        let wrongViewportPath = fixtureDirectoryURL.appendingPathComponent("OtherFile").path

        XCTAssertEqual(setup.expectedPath, expectedPath)

        let result = try runCommand(action: "cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-click to prefer the click-point snapshot when viewport offsets disagree. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedPath"] as? String,
            expectedPath,
            "Expected cmd-click to keep the clicked raw-space path when viewport offsets disagree. result=\(result)"
        )
        if let lastCommandResult = result["lastCommandResult"] as? [String: Any] {
            XCTAssertEqual(
                lastCommandResult["resolutionSource"] as? String,
                "snapshot",
                "Expected disagreement cases to resolve through the click-point snapshot. result=\(result)"
            )
            XCTAssertEqual(
                lastCommandResult["rawToken"] as? String,
                fileName,
                "Expected disagreement cases to keep the clicked raw token. result=\(result)"
            )
        }

        let openedPaths = waitForCapturedOpenPaths(timeout: 5.0)
        guard !openedPaths.isEmpty else {
            XCTFail("Expected cmd-click capture log after forcing a viewport mismatch. result=\(result)")
            return
        }

        XCTAssertTrue(
            openedPaths.contains(expectedPath),
            "Expected cmd-click to open the clicked raw-space path. opened=\(openedPaths) expected=\(expectedPath)"
        )
        XCTAssertFalse(
            openedPaths.contains(wrongViewportPath),
            "Expected cmd-click to reject the mismatched viewport path. opened=\(openedPaths) wrong=\(wrongViewportPath)"
        )
    }

    func testCmdClickResolvesClickedRowWhenViewportEndsInBlankRows() throws {
        try assertBlankTailCmdClickOpensClickedRow(
            lineFormat: .blankTail,
            reason: "Blank rows below the prompt are dropped from the viewport dump, " +
                "so a row index taken from that dump must not be shifted to compensate."
        )
    }

    func testCmdClickResolvesClickedRowBelowSoftWrappedLine() throws {
        try assertBlankTailCmdClickOpensClickedRow(
            lineFormat: .wrappedBlankTail,
            reason: "A soft-wrapped line collapses to one line in the viewport dump, " +
                "so rows below it must still resolve against the row under the pointer."
        )
    }

    func testCmdClickViewportOffsetResolvesClickedRowWhenViewportEndsInBlankRows() throws {
        try assertBlankTailCmdClickOpensClickedRow(
            lineFormat: .blankTail,
            disablePointSnapshot: true,
            reason: "The viewport-offset resolution carries the same row index as the pointer, " +
                "so it must resolve the clicked row when the pointer snapshot is unavailable."
        )
    }

    private func assertBlankTailCmdClickOpensClickedRow(
        lineFormat: LineFormat,
        disablePointSnapshot: Bool = false,
        reason: String
    ) throws {
        let targetFileName = "cmd-click-target.txt"
        let decoyFileName = "cmd-click-decoy.txt"
        let app = launchApp(
            displayMode: .raw,
            lineFormat: lineFormat,
            fileName: targetFileName,
            extraFileNames: [decoyFileName],
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            disablePointSnapshot: disablePointSnapshot
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = expectedPath(for: targetFileName)
        let decoyPath = expectedPath(for: decoyFileName)
        XCTAssertEqual(setup.expectedPath, expectedResolvedPath)

        let result = try runCommand(action: "cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-click to resolve the clicked row. \(reason) result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedPath"] as? String,
            expectedResolvedPath,
            "Expected cmd-click to open the clicked row's file. \(reason) result=\(result)"
        )

        let openedPaths = waitForCapturedOpenPaths(timeout: 5.0)
        guard !openedPaths.isEmpty else {
            XCTFail("Expected open capture after cmd-clicking the target row. result=\(result)")
            return
        }

        XCTAssertTrue(
            openedPaths.contains(expectedResolvedPath),
            "Expected cmd-click to open the clicked row's file. \(reason) opened=\(openedPaths) expected=\(expectedResolvedPath)"
        )
        XCTAssertFalse(
            openedPaths.contains(decoyPath),
            "Expected cmd-click to reject the decoy rows around the clicked row. \(reason) opened=\(openedPaths) decoy=\(decoyPath)"
        )
    }

    func testCmdHoverLsStylePathResolvesFullConsultantAgreementDocx() throws {
        try assertCommandHoverResolves(
            fileName: "Standard - Consultant Agreement - Form of Consulting Agreement.docx",
            lineFormat: .grid,
            linePrefix: "",
            extraFileNames: ["Agreement.docx"],
            disallowedFileName: "Agreement.docx"
        )
    }

    func testCmdClickLsStylePathOpensFullConsultantAgreementDocx() throws {
        try assertCommandClickOpensAcrossEveryCharacter(
            fileName: "Standard - Consultant Agreement - Form of Consulting Agreement.docx",
            lineFormat: .grid,
            linePrefix: "",
            extraFileNames: ["Agreement.docx"],
            disallowedFileName: "Agreement.docx"
        )
    }

    func testCmdHoverLsStylePathResolvesFullNintendoMkv() throws {
        try assertCommandHoverResolves(
            fileName: "(NINTENDO) BOTW Guardian Sound Effect.mkv",
            lineFormat: .grid,
            linePrefix: ""
        )
    }

    func testCmdClickLsStylePathOpensFullNintendoMkv() throws {
        try assertCommandClickOpensAcrossEveryCharacter(
            fileName: "(NINTENDO) BOTW Guardian Sound Effect.mkv",
            lineFormat: .grid,
            linePrefix: ""
        )
    }

    func testCmdClickPngOpensInCmuxFilePreviewWhenEnabled() throws {
        let app = launchApp(
            displayMode: .raw,
            fileName: "Command Click Fixture.png",
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            openSupportedFilesInCmux: true
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = expectedPath(for: "Command Click Fixture.png")
        XCTAssertEqual(setup.expectedPath, expectedResolvedPath)

        let result = try runCommand(action: "cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-click to open the PNG path. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedPath"] as? String,
            expectedResolvedPath,
            "Expected cmd-click to resolve the PNG path. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedInFilePreview"] as? String,
            "1",
            "Expected supported-file routing to create a cmux file preview. result=\(result)"
        )
        XCTAssertTrue(
            waitForOpenCountToStay(0, timeout: 0.75),
            "Expected cmux file preview routing to avoid the external opener. opened=\(loadCapturedOpenPaths())"
        )
    }

    func testCmdClickMarketingSkillMarkdownPathWithTrailingPeriodOpensMarkdownViewer() throws {
        let fileName = "skills/marketing/data/lawrencecchen-tweets.md"
        let app = launchApp(
            displayMode: .raw,
            lineFormat: .log,
            fileName: fileName,
            displaySuffix: ".",
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            openMarkdownInCmuxViewer: true
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = expectedPath(for: fileName)
        XCTAssertEqual(setup.expectedPath, expectedResolvedPath)

        let result = try runCommand(action: "cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-click to open the Markdown path without the trailing period. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedPath"] as? String,
            expectedResolvedPath,
            "Expected cmd-click to trim the prose period from the Markdown path. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedInMarkdownViewer"] as? String,
            "1",
            "Expected Markdown paths to open in the cmux Markdown viewer. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedInFilePreview"] as? String,
            "0",
            "Expected Markdown paths not to fall through to the generic file preview. result=\(result)"
        )
        XCTAssertTrue(
            waitForOpenCountToStay(0, timeout: 0.75),
            "Expected cmux Markdown routing to avoid the external opener. opened=\(loadCapturedOpenPaths())"
        )
    }

    func testCmdClickQuotedAbsoluteMarkdownPathWithTrailingPeriodOpensMarkdownViewer() throws {
        let fileName = "skills/marketing/data/lawrencecchen-tweets.md"
        let app = launchApp(
            displayMode: .raw,
            lineFormat: .log,
            fileName: fileName,
            linePrefix: "\"",
            displaySuffix: ".\"",
            displayAsAbsolutePath: true,
            captureOpenPaths: true,
            captureHoverDiagnostics: false,
            openMarkdownInCmuxViewer: true
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = expectedPath(for: fileName)
        XCTAssertEqual(setup.expectedPath, expectedResolvedPath)

        let result = try runCommand(action: "cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-click to open the quoted absolute Markdown path without the trailing period. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedPath"] as? String,
            expectedResolvedPath,
            "Expected cmd-click to trim the prose period from the absolute Markdown path. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedInMarkdownViewer"] as? String,
            "1",
            "Expected absolute Markdown paths to open in the cmux Markdown viewer. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedInFilePreview"] as? String,
            "0",
            "Expected Markdown routing, not generic file preview. result=\(result)"
        )
        XCTAssertTrue(
            waitForOpenCountToStay(0, timeout: 0.75),
            "Expected cmux Markdown routing to avoid the external opener. opened=\(loadCapturedOpenPaths())"
        )
    }

    func testCmdClickLsStyleInvalidCellsDoNothingForConsultantAgreementDocx() throws {
        try assertCommandClickDoesNothingAtInvalidOffsets(
            fileName: "Standard - Consultant Agreement - Form of Consulting Agreement.docx",
            lineFormat: .grid,
            linePrefix: "",
            extraFileNames: ["Agreement.docx"]
        )
    }

    func testCmdClickLsStyleInvalidCellsDoNothingForNintendoMkv() throws {
        try assertCommandClickDoesNothingAtInvalidOffsets(
            fileName: "(NINTENDO) BOTW Guardian Sound Effect.mkv",
            lineFormat: .grid,
            linePrefix: ""
        )
    }

    func testCmdHoverDashPrefixedLogPathResolvesFullConsultantAgreementDocx() throws {
        try assertCommandHoverResolves(
            fileName: "Standard - Consultant Agreement - Form of Consulting Agreement.docx",
            lineFormat: .log,
            linePrefix: "- ",
            extraFileNames: ["Agreement.docx"],
            disallowedFileName: "Agreement.docx"
        )
    }

    func testCmdClickDashPrefixedLogPathOpensFullConsultantAgreementDocx() throws {
        try assertCommandClickOpens(
            fileName: "Standard - Consultant Agreement - Form of Consulting Agreement.docx",
            lineFormat: .log,
            linePrefix: "- ",
            extraFileNames: ["Agreement.docx"],
            disallowedFileName: "Agreement.docx"
        )
    }

    func testCmdHoverDashPrefixedLogPathResolvesFullNintendoMkv() throws {
        try assertCommandHoverResolves(
            fileName: "(NINTENDO) BOTW Guardian Sound Effect.mkv",
            lineFormat: .log,
            linePrefix: "- "
        )
    }

    func testCmdClickDashPrefixedLogPathOpensFullNintendoMkv() throws {
        try assertCommandClickOpens(
            fileName: "(NINTENDO) BOTW Guardian Sound Effect.mkv",
            lineFormat: .log,
            linePrefix: "- "
        )
    }

    func testCmdHoverAltScreenDashPrefixedLogPathResolvesFullConsultantAgreementDocx() throws {
        try assertCommandHoverResolves(
            fileName: "Standard - Consultant Agreement - Form of Consulting Agreement.docx",
            lineFormat: .altScreenLog,
            linePrefix: "- ",
            extraFileNames: ["Agreement.docx"],
            disallowedFileName: "Agreement.docx"
        )
    }

    func testCmdClickAltScreenDashPrefixedLogPathOpensFullConsultantAgreementDocx() throws {
        try assertCommandClickOpens(
            fileName: "Standard - Consultant Agreement - Form of Consulting Agreement.docx",
            lineFormat: .altScreenLog,
            linePrefix: "- ",
            extraFileNames: ["Agreement.docx"],
            disallowedFileName: "Agreement.docx"
        )
    }

    func testCmdHoverAltScreenDashPrefixedLogPathResolvesFullNintendoMkv() throws {
        try assertCommandHoverResolves(
            fileName: "(NINTENDO) BOTW Guardian Sound Effect.mkv",
            lineFormat: .altScreenLog,
            linePrefix: "- "
        )
    }

    func testCmdClickAltScreenDashPrefixedLogPathOpensFullNintendoMkv() throws {
        try assertCommandClickOpens(
            fileName: "(NINTENDO) BOTW Guardian Sound Effect.mkv",
            lineFormat: .altScreenLog,
            linePrefix: "- "
        )
    }

    func testStationaryCmdClickBareIssueReferenceOpensItAgainstThePaneRepository() throws {
        // The fixture names a repository that does not exist and is not the one
        // CI is running from. If the pane ever resolved to the cmux checkout
        // instead of this fixture, the opened URL would say `cmux`, and the
        // assertion below would fail rather than pass for the wrong reason.
        try makeFixtureAGitRepository(remote: "https://github.com/manaflow-ai/cmux-reference-fixture.git")

        let app = launchApp(
            displayMode: .raw,
            lineFormat: .githubReference,
            captureOpenPaths: false,
            captureHoverDiagnostics: false,
            referenceToken: "#847"
        )
        defer { app.terminate() }

        _ = try waitForReadySetup()
        let result = try runCommand(action: "stationary_cmd_click_token")

        // The bare form has to read the pane's remote before it knows where to
        // go, so the URL lands after the click returns. The capture file, not
        // the command result, is what says it happened.
        let openedURLs = waitForCapturedOpenPaths(timeout: 15.0, path: openURLCapturePath)
        XCTAssertTrue(
            openedURLs.contains("https://github.com/manaflow-ai/cmux-reference-fixture/issues/847"),
            "Expected cmd-click on #847 to open the pane repository's issue 847. opened=\(openedURLs) result=\(result)"
        )
    }

    func testStationaryCmdClickSlugQualifiedReferenceNeedsNoRepository() throws {
        // No git repository here on purpose: the token names its own.
        let app = launchApp(
            displayMode: .raw,
            lineFormat: .githubReference,
            captureOpenPaths: false,
            captureHoverDiagnostics: false,
            referenceToken: "manaflow-ai/cmux#847"
        )
        defer { app.terminate() }

        _ = try waitForReadySetup()
        let result = try runCommand(action: "stationary_cmd_click_token")

        let openedURLs = waitForCapturedOpenPaths(timeout: 10.0, path: openURLCapturePath)
        XCTAssertTrue(
            openedURLs.contains("https://github.com/manaflow-ai/cmux/issues/847"),
            "Expected cmd-click on manaflow-ai/cmux#847 to open that issue without a remote. opened=\(openedURLs) result=\(result)"
        )
    }

    func testStationaryCmdClickCommitShaOpensThatCommit() throws {
        try makeFixtureAGitRepository(remote: "git@github.com:manaflow-ai/cmux-reference-fixture.git")

        let app = launchApp(
            displayMode: .raw,
            lineFormat: .githubReference,
            captureOpenPaths: false,
            captureHoverDiagnostics: false,
            referenceToken: "73396e624a9"
        )
        defer { app.terminate() }

        _ = try waitForReadySetup()
        let result = try runCommand(action: "stationary_cmd_click_token")

        let openedURLs = waitForCapturedOpenPaths(timeout: 15.0, path: openURLCapturePath)
        XCTAssertTrue(
            openedURLs.contains("https://github.com/manaflow-ai/cmux-reference-fixture/commit/73396e624a9"),
            "Expected cmd-click on an abbreviated SHA to open that commit, including from an ssh remote. opened=\(openedURLs) result=\(result)"
        )
    }

    func testStationaryCmdClickOrdinaryWordOpensNothingInARepository() throws {
        try makeFixtureAGitRepository(remote: "https://github.com/manaflow-ai/cmux-reference-fixture.git")

        let app = launchApp(
            displayMode: .raw,
            lineFormat: .githubReference,
            captureOpenPaths: false,
            captureHoverDiagnostics: false,
            referenceToken: "nothing-at-all"
        )
        defer { app.terminate() }

        _ = try waitForReadySetup()
        let result = try runCommand(action: "stationary_cmd_click_token")

        // This is the false-positive guard: a word that is not a reference must
        // never become one. The detector rejects it outright, so no repository
        // lookup is started and there is nothing late to wait for.
        //
        // An absence assertion passes when nothing happened at all, so first
        // prove the click ran and found a point. Without this the test would
        // stay green with the whole feature deleted.
        XCTAssertEqual(
            result["lastCommandAction"] as? String,
            "stationary_cmd_click_token",
            "The click harness did not run, so an empty capture proves nothing. result=\(result)"
        )
        XCTAssertNotEqual(
            result["lastCommandError"] as? String,
            "Missing command point",
            "The click never resolved a point on the token. result=\(result)"
        )
        XCTAssertNotNil(
            result["lastCommandResult"],
            "The click never reached the terminal view. result=\(result)"
        )

        let openedURLs = waitForCapturedOpenPaths(timeout: 6.0, path: openURLCapturePath)
        XCTAssertTrue(
            openedURLs.isEmpty,
            "Expected cmd-click on an ordinary word to open nothing. opened=\(openedURLs) result=\(result)"
        )
    }

    func testStationaryCmdClickBareReferenceOpensNothingWhenTheRemoteIsNotGitHub() throws {
        // The discriminating negative. `#847` is a reference, so unlike an
        // ordinary word it does take the resolve-the-repository path: the click
        // returns, the slug lookup runs, and it comes back with nothing because
        // the remote is not GitHub. Opening must not happen afterwards. This is
        // the late-lookup case, and it is the one an over-eager fallback (say,
        // defaulting to some hardcoded slug) would break.
        try makeFixtureAGitRepository(remote: "git@gitlab.com:manaflow-ai/cmux-reference-fixture.git")

        let app = launchApp(
            displayMode: .raw,
            lineFormat: .githubReference,
            captureOpenPaths: false,
            captureHoverDiagnostics: false,
            referenceToken: "#847"
        )
        defer { app.terminate() }

        _ = try waitForReadySetup()
        let result = try runCommand(action: "stationary_cmd_click_token")

        XCTAssertEqual(
            result["lastCommandAction"] as? String,
            "stationary_cmd_click_token",
            "The click harness did not run, so an empty capture proves nothing. result=\(result)"
        )
        XCTAssertNotEqual(
            result["lastCommandError"] as? String,
            "Missing command point",
            "The click never resolved a point on the token. result=\(result)"
        )

        // Long enough that the asynchronous slug lookup has certainly finished.
        let openedURLs = waitForCapturedOpenPaths(timeout: 10.0, path: openURLCapturePath)
        XCTAssertTrue(
            openedURLs.isEmpty,
            "Expected #847 to open nothing when the pane's remote is not GitHub. opened=\(openedURLs) result=\(result)"
        )
    }

    /// Makes the fixture directory a git repository with one GitHub remote, so
    /// a bare `#847` in that pane has a repository to resolve against.
    ///
    /// Writes `.git` by hand rather than running `git init`. The UI test runner
    /// is sandboxed, and `git` there resolves to the xcrun shim, which refuses
    /// with "xcrun: error: cannot be used within an App Sandbox".
    ///
    /// Writing the files is also closer to what is under test. cmux never
    /// shells out to git for this: `GitMetadataService.resolveGitRepository`
    /// walks up for a `.git` directory and the config readers parse
    /// `<gitDirectory>/config` themselves. A fixture built out of files
    /// exercises exactly that, and does not depend on a `git` binary, on a
    /// global `user.name`, or on whatever `init.defaultBranch` is set to.
    private func makeFixtureAGitRepository(remote: String) throws {
        let gitDirectoryURL = fixtureDirectoryURL.appendingPathComponent(".git")
        try FileManager.default.createDirectory(
            at: gitDirectoryURL,
            withIntermediateDirectories: true
        )
        let config = """
            [core]
            \trepositoryformatversion = 0
            \tbare = false
            [remote "origin"]
            \turl = \(remote)
            \tfetch = +refs/heads/*:refs/remotes/origin/*

            """
        try config.write(
            to: gitDirectoryURL.appendingPathComponent("config"),
            atomically: true,
            encoding: .utf8
        )
        try "ref: refs/heads/main\n".write(
            to: gitDirectoryURL.appendingPathComponent("HEAD"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func assertCommandHoverResolves(
        fileName: String,
        lineFormat: LineFormat,
        linePrefix: String,
        extraFileNames: [String] = [],
        disallowedFileName: String? = nil
    ) throws {
        let app = launchApp(
            displayMode: .raw,
            lineFormat: lineFormat,
            fileName: fileName,
            linePrefix: linePrefix,
            extraFileNames: extraFileNames,
            captureOpenPaths: false,
            captureHoverDiagnostics: false
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = expectedPath(for: fileName)
        XCTAssertEqual(setup.expectedPath, expectedResolvedPath)

        let result = try runCommand(action: "hover_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-hover to resolve the full spaced path. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandHoverActive"] as? String,
            "1",
            "Expected cmd-hover to activate the pointing cursor for the full spaced path. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandResolvedPath"] as? String,
            expectedResolvedPath,
            "Expected cmd-hover to resolve the full spaced path, not a suffix token. result=\(result)"
        )

        if let disallowedFileName {
            XCTAssertNotEqual(
                result["lastCommandResolvedPath"] as? String,
                expectedPath(for: disallowedFileName),
                "Expected cmd-hover to reject suffix-token decoys. result=\(result)"
            )
        }
    }

    private func assertCommandClickOpens(
        fileName: String,
        lineFormat: LineFormat,
        linePrefix: String,
        extraFileNames: [String] = [],
        disallowedFileName: String? = nil
    ) throws {
        let app = launchApp(
            displayMode: .raw,
            lineFormat: lineFormat,
            fileName: fileName,
            linePrefix: linePrefix,
            extraFileNames: extraFileNames,
            captureOpenPaths: true,
            captureHoverDiagnostics: false
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = expectedPath(for: fileName)
        XCTAssertEqual(setup.expectedPath, expectedResolvedPath)

        let result = try runCommand(action: "cmd_click_token")
        XCTAssertEqual(
            result["lastCommandSucceeded"] as? String,
            "1",
            "Expected cmd-click to open the full spaced path. result=\(result)"
        )
        XCTAssertEqual(
            result["lastCommandOpenedPath"] as? String,
            expectedResolvedPath,
            "Expected cmd-click to open the full spaced path, not a suffix token. result=\(result)"
        )

        let openedPaths = waitForCapturedOpenPaths(timeout: 5.0)
        guard !openedPaths.isEmpty else {
            XCTFail("Expected open capture after cmd-clicking the spaced path. result=\(result)")
            return
        }

        XCTAssertTrue(
            openedPaths.contains(expectedResolvedPath),
            "Expected cmd-click to open the intended spaced path. opened=\(openedPaths) expected=\(expectedResolvedPath)"
        )

        if let disallowedFileName {
            let disallowedPath = expectedPath(for: disallowedFileName)
            XCTAssertFalse(
                openedPaths.contains(disallowedPath),
                "Expected cmd-click to reject suffix-token decoys. opened=\(openedPaths) wrong=\(disallowedPath)"
            )
        }
    }

    private func assertCommandClickOpensAcrossEveryCharacter(
        fileName: String,
        lineFormat: LineFormat,
        linePrefix: String,
        extraFileNames: [String] = [],
        disallowedFileName: String? = nil
    ) throws {
        let app = launchApp(
            displayMode: .raw,
            lineFormat: lineFormat,
            fileName: fileName,
            linePrefix: linePrefix,
            extraFileNames: extraFileNames,
            captureOpenPaths: true,
            captureHoverDiagnostics: false
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = expectedPath(for: fileName)
        XCTAssertEqual(setup.expectedPath, expectedResolvedPath)

        var previousOpenCount = loadCapturedOpenPaths().count
        for tokenColumnOffset in 0..<fileName.count {
            let result = try runCommand(
                action: "cmd_click_token",
                additionalPayload: ["tokenColumnOffset": tokenColumnOffset]
            )
            XCTAssertEqual(
                result["lastCommandSucceeded"] as? String,
                "1",
                "Expected cmd-click to open the full spaced path from token column \(tokenColumnOffset). result=\(result)"
            )
            XCTAssertEqual(
                result["lastCommandOpenedPath"] as? String,
                expectedResolvedPath,
                "Expected cmd-click at token column \(tokenColumnOffset) to open the full spaced path. result=\(result)"
            )

            let openedPaths = try waitForOpenCount(previousOpenCount + 1, timeout: 5.0)
            XCTAssertEqual(
                openedPaths.last,
                expectedResolvedPath,
                "Expected cmd-click at token column \(tokenColumnOffset) to open the intended spaced path. opened=\(openedPaths)"
            )

            if let disallowedFileName {
                XCTAssertNotEqual(
                    openedPaths.last,
                    expectedPath(for: disallowedFileName),
                    "Expected cmd-click at token column \(tokenColumnOffset) to reject suffix-token decoys. opened=\(openedPaths)"
                )
            }

            previousOpenCount = openedPaths.count
        }
    }

    private func assertCommandClickDoesNothingAtInvalidOffsets(
        fileName: String,
        lineFormat: LineFormat,
        linePrefix: String,
        extraFileNames: [String] = []
    ) throws {
        let app = launchApp(
            displayMode: .raw,
            lineFormat: lineFormat,
            fileName: fileName,
            linePrefix: linePrefix,
            extraFileNames: extraFileNames,
            captureOpenPaths: true,
            captureHoverDiagnostics: false
        )
        defer { app.terminate() }

        let setup = try waitForReadySetup()
        let expectedResolvedPath = expectedPath(for: fileName)
        XCTAssertEqual(setup.expectedPath, expectedResolvedPath)

        let invalidOffsets = invalidTokenColumnOffsets(for: fileName)
        let previousOpenCount = loadCapturedOpenPaths().count
        for tokenColumnOffset in invalidOffsets {
            let result = try runCommand(
                action: "cmd_click_token",
                additionalPayload: ["tokenColumnOffset": tokenColumnOffset]
            )
            XCTAssertNil(
                result["lastCommandOpenedPath"] as? String,
                "Expected cmd-click on invalid token column \(tokenColumnOffset) to open nothing. result=\(result)"
            )
            XCTAssertEqual(
                result["lastCommandSucceeded"] as? String,
                "0",
                "Expected cmd-click on invalid token column \(tokenColumnOffset) to stay unresolved. result=\(result)"
            )
            XCTAssertTrue(
                waitForOpenCountToStay(previousOpenCount, timeout: 0.75),
                "Expected cmd-click on invalid token column \(tokenColumnOffset) to leave open count unchanged. opened=\(loadCapturedOpenPaths())"
            )
        }
    }

    private func expectedPath(for fileName: String) -> String {
        fixtureDirectoryURL.appendingPathComponent(fileName).path
    }

    private func invalidTokenColumnOffsets(for fileName: String) -> [Int] {
        let separatorStart = fileName.count
        let separatorOffsets = Array(separatorStart..<(separatorStart + 4))
        let trailingBlankOffset = separatorStart + 4 + "OtherFile".count + 2
        return separatorOffsets + [trailingBlankOffset]
    }

    private func launchApp(
        displayMode: DisplayMode = .escaped,
        lineFormat: LineFormat = .grid,
        fileName: String = "Cmd Click Fixture.txt",
        fixtureIsDirectory: Bool = false,
        linePrefix: String = "",
        displaySuffix: String = "",
        displayAsAbsolutePath: Bool = false,
        extraFileNames: [String] = [],
        captureOpenPaths: Bool,
        captureHoverDiagnostics: Bool,
        openSupportedFilesInCmux: Bool = false,
        openMarkdownInCmuxViewer: Bool? = nil,
        referenceToken: String? = nil,
        quicklookOverride: String? = nil,
        viewportOffsetDelta: Int? = nil,
        disablePointSnapshot: Bool = false
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["CMUX_TAG"] = "ui-test-terminal-cmd-click"
        app.launchEnvironment["CMUX_UI_TEST_MODE"] = "1"
        app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_SETUP"] = "1"
        app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_PATH"] = setupDataPath
        app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_COMMAND_PATH"] = commandPath
        app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_FIXTURE_DIR"] = fixtureDirectoryURL.path
        app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_FILE_NAME"] = fileName
        if fixtureIsDirectory {
            app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_FILE_IS_DIRECTORY"] = "1"
        }
        app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_DISPLAY_MODE"] = displayMode.rawValue
        app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_LINE_FORMAT"] = lineFormat.rawValue
        app.launchEnvironment["CMUX_UI_TEST_OPEN_SUPPORTED_FILES_IN_CMUX"] = openSupportedFilesInCmux ? "1" : "0"
        if !displaySuffix.isEmpty {
            app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_DISPLAY_SUFFIX"] = displaySuffix
        }
        if displayAsAbsolutePath {
            app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_DISPLAY_AS_ABSOLUTE_PATH"] = "1"
        }
        if let openMarkdownInCmuxViewer {
            app.launchEnvironment["CMUX_UI_TEST_OPEN_MARKDOWN_IN_CMUX_VIEWER"] = openMarkdownInCmuxViewer ? "1" : "0"
        }
        if !linePrefix.isEmpty {
            app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_LINE_PREFIX"] = linePrefix
        }
        if !extraFileNames.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: extraFileNames, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_EXTRA_FILE_NAMES_JSON"] = json
        }
        if captureOpenPaths {
            app.launchEnvironment["CMUX_UI_TEST_CAPTURE_OPEN_PATH"] = openCapturePath
        }
        if lineFormat == .osc8 || lineFormat == .githubReference {
            app.launchEnvironment["CMUX_UI_TEST_CAPTURE_OPEN_URL_PATH"] = openURLCapturePath
        }
        if let referenceToken {
            app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_REFERENCE_TOKEN"] = referenceToken
        }
        if captureHoverDiagnostics {
            app.launchEnvironment["CMUX_UI_TEST_CMD_HOVER_DIAGNOSTICS_PATH"] = hoverDiagnosticsPath
        }
        if let quicklookOverride {
            app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_QUICKLOOK_OVERRIDE"] = quicklookOverride
        }
        if let viewportOffsetDelta {
            app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_VIEWPORT_OFFSET_DELTA"] = String(viewportOffsetDelta)
        }
        if disablePointSnapshot {
            app.launchEnvironment["CMUX_UI_TEST_TERMINAL_CMD_CLICK_DISABLE_POINT_SNAPSHOT"] = "1"
        }
        launchAndEnsureForeground(app)
        return app
    }

    private func waitForCapturedOpenPaths(timeout: TimeInterval, path: String? = nil) -> [String] {
        var openedPaths: [String] = []
        let matched = waitForCondition(timeout: timeout) {
            let lines = self.loadCapturedOpenPaths(path: path)
            guard !lines.isEmpty else { return false }
            openedPaths = lines
            return true
        }
        return matched ? openedPaths : []
    }

    private func loadCapturedOpenPaths(path: String? = nil) -> [String] {
        let capturePath = path ?? openCapturePath
        guard let contents = try? String(contentsOfFile: capturePath, encoding: .utf8) else {
            return []
        }

        return contents
            .split(separator: "\n")
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private func waitForOpenCount(_ expectedCount: Int, timeout: TimeInterval) throws -> [String] {
        var openedPaths: [String] = []
        let matched = waitForCondition(timeout: timeout) {
            let lines = self.loadCapturedOpenPaths()
            guard lines.count >= expectedCount else { return false }
            openedPaths = lines
            return true
        }

        guard matched else {
            throw NSError(domain: "TerminalCmdClickUITests", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Expected at least \(expectedCount) opened paths. opened=\(loadCapturedOpenPaths())"
            ])
        }

        return openedPaths
    }

    private func waitForOpenCountToStay(_ expectedCount: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if loadCapturedOpenPaths().count != expectedCount {
                return false
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return loadCapturedOpenPaths().count == expectedCount
    }

    private func waitForHoverDiagnostics(timeout: TimeInterval) -> [String: Any]? {
        var diagnostics: [String: Any]?
        let matched = waitForCondition(timeout: timeout) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: self.hoverDiagnosticsPath)),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (object["suppressed_command_hover_count"] as? Int ?? 0) > 0 else {
                return false
            }
            diagnostics = object
            return true
        }
        return matched ? diagnostics : nil
    }

    private func waitForReadySetup(timeout: TimeInterval = 15.0) throws -> SetupData {
        var setup: SetupData?
        let matched = waitForCondition(timeout: timeout) {
            guard let payload = self.loadSetupData(),
                  payload["ready"] as? String == "1",
                  let expectedPath = payload["expectedPath"] as? String else {
                return false
            }
            setup = SetupData(expectedPath: expectedPath, payload: payload)
            return true
        }

        guard matched, let setup else {
            throw NSError(domain: "TerminalCmdClickUITests", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Expected terminal cmd-click setup data. payload=\(loadSetupData() ?? [:])"
            ])
        }
        return setup
    }

    private func runCommand(
        action: String,
        additionalPayload: [String: Any] = [:],
        timeout: TimeInterval = 10.0
    ) throws -> [String: Any] {
        var request: [String: Any] = [
            "id": UUID().uuidString,
            "action": action,
        ]
        for (key, value) in additionalPayload {
            request[key] = value
        }
        let commandID = request["id"] as! String
        let data = try JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])
        try data.write(to: URL(fileURLWithPath: commandPath))

        var result: [String: Any]?
        let matched = waitForCondition(timeout: timeout) {
            guard let payload = self.loadSetupData(),
                  payload["lastCommandId"] as? String == commandID else {
                return false
            }
            result = payload
            return true
        }

        guard matched, let result else {
            throw NSError(domain: "TerminalCmdClickUITests", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Expected command result for \(action). payload=\(loadSetupData() ?? [:])"
            ])
        }
        return result
    }

    private struct OpenPanels: CustomStringConvertible {
        let markdown: [String]
        let filePreview: [String]

        var description: String { "markdown=\(markdown) filePreview=\(filePreview)" }
    }

    private func canonicalPath(_ path: String) -> String {
        (path as NSString).resolvingSymlinksInPath
    }

    private func openPanels() throws -> OpenPanels {
        let result = try runCommand(action: "report_open_panels")
        guard result["lastCommandSucceeded"] as? String == "1",
              let markdown = result["lastCommandMarkdownPanelPaths"] as? [String],
              let filePreview = result["lastCommandFilePreviewPanelPaths"] as? [String] else {
            throw NSError(domain: "TerminalCmdClickUITests", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Expected open panel report. result=\(result)"
            ])
        }
        return OpenPanels(markdown: markdown, filePreview: filePreview)
    }

    private func waitForOpenPanels(
        timeout: TimeInterval,
        until predicate: (OpenPanels) -> Bool
    ) throws -> OpenPanels {
        let deadline = Date().addingTimeInterval(timeout)
        var panels = try openPanels()
        while !predicate(panels), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            panels = try openPanels()
        }
        return panels
    }

    private func loadSetupData() -> [String: Any]? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: setupDataPath)),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object
    }

    private func launchAndEnsureForeground(_ app: XCUIApplication, timeout: TimeInterval = 12.0) {
        app.launch()

        guard app.state == .runningForeground || app.state == .runningBackground else {
            XCTFail("App failed to start. state=\(app.state.rawValue)")
            return
        }

        app.activate()
        let foregrounded = waitForCondition(timeout: timeout) {
            app.state == .runningForeground || app.windows.firstMatch.exists
        }
        XCTAssertTrue(
            foregrounded,
            "Expected app activation before driving cmd-key harness. state=\(app.state.rawValue)"
        )
    }

    private func waitForCondition(
        timeout: TimeInterval,
        pollInterval: TimeInterval = 0.05,
        predicate: @escaping () -> Bool
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(pollInterval))
        }
        return predicate()
    }
}
