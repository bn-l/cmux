import Foundation
import Testing
import WebKit

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// cmux never reads the keychain, so a site's request for a TLS client
/// certificate must be declined without any certificate lookup.
@MainActor
@Suite
struct BrowserClientCertificatePolicyTests {
    private final class ChallengeSenderStub: NSObject, URLAuthenticationChallengeSender {
        func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
        func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
        func cancel(_ challenge: URLAuthenticationChallenge) {}
        func performDefaultHandling(for challenge: URLAuthenticationChallenge) {}
        func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) {}
    }

    private func challenge(authenticationMethod: String) -> URLAuthenticationChallenge {
        URLAuthenticationChallenge(
            protectionSpace: URLProtectionSpace(
                host: "client-cert.example",
                port: 443,
                protocol: NSURLProtectionSpaceHTTPS,
                realm: nil,
                authenticationMethod: authenticationMethod
            ),
            proposedCredential: nil,
            previousFailureCount: 0,
            failureResponse: nil,
            error: nil,
            sender: ChallengeSenderStub()
        )
    }

    @Test func clientCertificateRequestIsDeclinedWithoutACredential() {
        // Arrange
        var answers: [(URLSession.AuthChallengeDisposition, URLCredential?)] = []

        // Act
        let handled = BrowserClientCertificatePolicy.declineIfClientCertificateRequest(
            challenge(authenticationMethod: NSURLAuthenticationMethodClientCertificate)
        ) { answers.append(($0, $1)) }

        // Assert
        #expect(handled)
        #expect(answers.count == 1)
        #expect(answers.first?.0 == .rejectProtectionSpace)
        #expect(answers.first?.1 == nil)
    }

    @Test(arguments: [
        NSURLAuthenticationMethodHTTPBasic,
        NSURLAuthenticationMethodHTTPDigest,
        NSURLAuthenticationMethodServerTrust,
        NSURLAuthenticationMethodDefault,
    ])
    func otherChallengesAreLeftForTheirOwnHandlers(method: String) {
        // Arrange
        var answerCount = 0

        // Act
        let handled = BrowserClientCertificatePolicy.declineIfClientCertificateRequest(
            challenge(authenticationMethod: method)
        ) { _, _ in answerCount += 1 }

        // Assert
        #expect(!handled)
        #expect(answerCount == 0)
    }

    @Test func browserNavigationDelegateDeclinesClientCertificateRequests() {
        // Arrange
        let delegate = BrowserNavigationDelegate()
        let webView = WKWebView(frame: .zero)
        var answers: [(URLSession.AuthChallengeDisposition, URLCredential?)] = []

        // Act
        delegate.webView(
            webView,
            didReceive: challenge(authenticationMethod: NSURLAuthenticationMethodClientCertificate)
        ) { answers.append(($0, $1)) }

        // Assert
        #expect(answers.count == 1)
        #expect(answers.first?.0 == .rejectProtectionSpace)
        #expect(answers.first?.1 == nil)
    }
}
