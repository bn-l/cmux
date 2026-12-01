import Foundation
import Testing
import CmuxTerminalCore

@Suite struct TerminalOpenURLFileRoutingPolicyTests {
    private let policy = TerminalOpenURLFileRoutingPolicy()

    // A program's OSC 8 hyperlink to a local file (agy prints
    // `file:///abs/path` links) follows the same cmux file-routing settings
    // as a bare path. Upstream #7122 sent every explicit file URL to the OS;
    // this fork routes local ones into cmux on purpose.
    @Test func explicitLocalFileSchemeCanUseCmuxFileRouting() throws {
        let url = try #require(URL(string: "file:///Users/dev/out/ab_cosyvoice_emo.wav"))
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: url.absoluteString,
                target: .external(url)
            )
        )
    }

    @Test func localhostFileSchemeCanUseCmuxFileRouting() throws {
        let url = try #require(URL(string: "file://localhost/Users/dev/out/ab_cosyvoice_emo.wav"))
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: url.absoluteString,
                target: .external(url)
            )
        )
    }

    @Test func uppercaseLocalhostFileSchemeCanUseCmuxFileRouting() throws {
        let url = try #require(URL(string: "FILE://LOCALHOST/Users/dev/notes.md"))
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: url.absoluteString,
                target: .external(url)
            )
        )
    }

    @Test func explicitHostedFileSchemeBypassesCmuxFileRouting() throws {
        let url = try #require(URL(string: "file://remote-host/Users/dev/notes.md"))
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: url.absoluteString,
                target: .external(url)
            ) == false
        )
    }

    @Test func relativeFileSchemeBypassesCmuxFileRouting() throws {
        // `file:notes.md` names no absolute path; resolving it against the
        // app's own working directory would open an unrelated file.
        let url = try #require(URL(string: "file:notes.md"))
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: url.absoluteString,
                target: .external(url)
            ) == false
        )
    }

    @Test func percentEncodedFileURLWithFragmentRoutesItsDecodedPath() throws {
        let url = try #require(URL(string: "file:///Users/dev/My%20Notes/plan.md?view=1#L42"))
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: url.absoluteString,
                target: .external(url)
            )
        )
        #expect(url.path == "/Users/dev/My Notes/plan.md")
    }

    @Test func nonFileSchemeWithFilePathBypassesCmuxFileRouting() throws {
        let url = try #require(URL(string: "vscode://file/Users/dev/project/README.md"))
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: url.absoluteString,
                target: .external(url)
            ) == false
        )
    }

    @Test func hostedFileTargetBypassesCmuxFileRoutingEvenWithoutRawScheme() throws {
        let url = try #require(URL(string: "file://remote-host/Users/dev/out/ab_cosyvoice_emo.wav"))
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: "/Users/dev/out/ab_cosyvoice_emo.wav",
                target: .external(url)
            ) == false
        )
    }

    @Test func absolutePathCanStillUseCmuxFileRouting() {
        let url = URL(fileURLWithPath: "/Users/dev/project/README.md")
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: "/Users/dev/project/README.md",
                target: .external(url)
            )
        )
    }

    @Test func nonFileTargetsBypassCmuxFileRouting() throws {
        let url = try #require(URL(string: "https://example.com/audio.wav"))
        #expect(
            policy.shouldAttemptCmuxFileRouting(
                rawOpenURLValue: url.absoluteString,
                target: .embeddedBrowser(url)
            ) == false
        )
    }
}
