import CmuxMobileRPC
import Foundation
import Testing
@testable import CmuxMobileShell

/// Dictation through the Mac, end to end against the scripted Mac
/// (``LivenessHostRouter``): the phone learns whether its Mac transcribes from
/// the status reply, sends the clip over the authenticated connection, and
/// gets each of the Mac's refusals as a message for the composer.
@MainActor
@Suite struct MobileShellDictationTests {
    private let clock = TestClock()
    private let router = LivenessHostRouter()
    private let box = TransportBox()

    private func connectedStore() async throws -> MobileShellComposite {
        let store = MobileShellComposite(
            runtime: LivenessTestRuntime(
                transportFactory: LivenessTransportFactory(router: router, box: box),
                pairingCredentials: TestShellPairingCredentials(pairedWithEveryMac: false),
                now: { [clock] in clock.now }
            ),
            isSignedIn: true,
            identityProvider: StaticIdentityProvider(userID: "local"),
            reachability: AlwaysOnlineReachability(),
            pairingHintDefaults: UserDefaults(suiteName: "dictation-\(UUID().uuidString)")!
        )
        let result = await store.connectPairingURLResult(TestPairedMac.shared.offerURL(port: 56_584))
        #expect(result == .connected)
        _ = try await pollUntil { await router.count(of: "mobile.host.status") >= 1 }
        return store
    }

    @Test func thePhoneLearnsTheMacsDictationModelFromItsStatus() async throws {
        // Arrange
        await router.setDictationModel("whisper-1")

        // Act
        let store = try await connectedStore()

        // Assert
        let learned = try await pollUntil { store.macDictationModel == "whisper-1" }
        #expect(learned, "\(store.macDictationModel ?? "nil")")
    }

    @Test func aMacWithoutAServerOffersNoDictationUntilItSetsOne() async throws {
        // Arrange
        let store = try await connectedStore()
        _ = try await pollUntil { await router.count(of: "mobile.host.status") >= 1 }
        #expect(store.macDictationModel == nil)

        // Act: the user sets a server on the Mac while the phone is connected.
        await router.setDictationModel("fluid_parakeet-v3")
        await store.refreshMacDictationModel()

        // Assert
        #expect(store.macDictationModel == "fluid_parakeet-v3")
    }

    @Test func aRecordingGoesToTheMacAndItsTextComesBack() async throws {
        // Arrange
        await router.setDictationModel("whisper-1")
        await router.setDictationReply(.success("git status"))
        let store = try await connectedStore()

        // Act
        let text = try await store.transcribeDictationOnMac(Data([1, 2, 3]), format: "m4a")

        // Assert
        #expect(text == "git status")
        #expect(await router.dictationRequests == [LivenessDictationRequest(format: "m4a", audioBase64: "AQID")])
    }

    @Test func eachMacRefusalBecomesAComposerMessage() async throws {
        // Arrange
        let store = try await connectedStore()
        let cases: [(LivenessRPCFailure, MacDictationError)] = [
            (.init(code: "dictation_not_configured", message: "No server."), .notConfigured),
            (.init(code: "dictation_unreachable", message: "Connection refused."), .serverUnreachable("Connection refused.")),
            (.init(code: "dictation_timeout", message: "Too slow."), .timedOut),
            (.init(code: "dictation_http_error", message: "HTTP 500: model not loaded"), .serverError("HTTP 500: model not loaded")),
            (.init(code: "dictation_too_large", message: "Too large."), .tooLong),
            (.init(code: "invalid_params", message: "audio must be base64"), .other("audio must be base64")),
        ]

        for (reply, expected) in cases {
            // Act
            await router.setDictationReply(.failure(reply))
            let error = await #expect(throws: MacDictationError.self) {
                _ = try await store.transcribeDictationOnMac(Data([1]), format: "m4a")
            }

            // Assert
            #expect(error == expected, "\(reply.code)")
            #expect(error?.errorDescription?.isEmpty == false)
        }
        #expect(
            MacDictationError.serverUnreachable("Connection refused.").errorDescription?.contains("Connection refused.") == true,
            "the Mac's own reason must reach the user"
        )
    }

    @Test func nothingIsSentWithoutAConnectedMac() async throws {
        let store = MobileShellComposite(
            runtime: LivenessTestRuntime(
                transportFactory: LivenessTransportFactory(router: router, box: box),
                pairingCredentials: TestShellPairingCredentials(pairedWithEveryMac: false),
                now: { [clock] in clock.now }
            ),
            isSignedIn: true,
            identityProvider: StaticIdentityProvider(userID: "local"),
            reachability: AlwaysOnlineReachability(),
            pairingHintDefaults: UserDefaults(suiteName: "dictation-\(UUID().uuidString)")!
        )

        let error = await #expect(throws: MacDictationError.self) {
            _ = try await store.transcribeDictationOnMac(Data([1]), format: "m4a")
        }

        #expect(error == .notConnected)
        #expect(await router.dictationRequests.isEmpty)
    }
}
