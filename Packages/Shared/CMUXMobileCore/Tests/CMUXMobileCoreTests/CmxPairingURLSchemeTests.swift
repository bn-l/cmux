import CryptoKit
import Foundation
import Testing
@testable import CMUXMobileCore

/// This build has one pairing scheme, the one the Mac's pairing offer emits.
/// It must not be the upstream App Store app's scheme, or the Camera app could
/// hand this Mac's QR to that app.
@Suite struct CmxPairingURLSchemeTests {
    @Test func theSchemeIsTheOneTheMacsOfferEmits() throws {
        let offer = CmxLocalPairingOffer(
            host: "100.64.0.5",
            port: 58465,
            code: CmxLocalPairingCode.generate(),
            hostKeyFingerprint: CmxHostKeyFingerprint.of(P256.Signing.PrivateKey().publicKey)
        )
        let url = try #require(URL(string: offer.urlString))

        #expect(CmxPairingURLScheme.current == "cmux-benp")
        #expect(url.scheme == CmxPairingURLScheme.current)
        #expect(CmxPairingURLScheme.isPairingScheme(url.scheme))
        #expect(CmxPairingURLScheme.hasPairingScheme(offer.urlString))
    }

    @Test func upstreamAppSchemesAreNotPairingSchemes() {
        for scheme in ["cmux-ios", "cmux-ios-dev"] {
            #expect(!CmxPairingURLScheme.isPairingScheme(scheme), "\(scheme)")
            #expect(!CmxPairingURLScheme.hasPairingScheme("\(scheme)://attach?v=2&r=100.64.0.5:58465"), "\(scheme)")
        }
    }

    @Test func matchingIsCaseInsensitive() {
        #expect(CmxPairingURLScheme.isPairingScheme("CMUX-BENP"))
        #expect(CmxPairingURLScheme.hasPairingScheme("CMUX-BENP://pair?v=1"))
    }

    @Test func foreignAndIncompleteInputIsRejected() {
        #expect(!CmxPairingURLScheme.isPairingScheme(nil))
        #expect(!CmxPairingURLScheme.isPairingScheme(""))
        #expect(!CmxPairingURLScheme.isPairingScheme("https"))
        #expect(!CmxPairingURLScheme.isPairingScheme("cmux-benp-staging"))
        #expect(!CmxPairingURLScheme.hasPairingScheme("https://example.com"))
        // A bare scheme name without "://" is not a link.
        #expect(!CmxPairingURLScheme.hasPairingScheme("cmux-benp"))
    }
}
