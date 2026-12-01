import CryptoKit
import Foundation
import Testing
@testable import CMUXMobileCore

@Suite struct CmxLocalPairingOfferTests {
    private let fingerprint = CmxHostKeyFingerprint.of(P256.Signing.PrivateKey().publicKey)

    private func offerURL(_ query: String) -> String { "cmux-benp://pair?\(query)" }

    @Test func roundTripsThroughTheQRString() throws {
        // Arrange
        let code = CmxLocalPairingCode.generate()
        let offer = CmxLocalPairingOffer(host: "100.68.23.62", port: 51_234, code: code, hostKeyFingerprint: fingerprint)

        // Act
        let decoded = try CmxLocalPairingOffer(urlString: offer.urlString)

        // Assert
        #expect(decoded == offer)
    }

    @Test func rejectsEveryMalformedOrHostileOffer() {
        let code = CmxLocalPairingCode.generate()
        let valid = "v=1&h=100.68.23.62&p=51234&c=\(code)&k=\(fingerprint)"
        let cases: [(String, CmxLocalPairingOfferError)] = [
            ("https://pair?\(valid)", .notAPairingURL),
            ("cmux-benp://attach?\(valid)", .notAPairingURL),
            ("cmux-benp://pair/extra?\(valid)", .notAPairingURL),
            (offerURL(valid) + "#frag", .notAPairingURL),
            (offerURL("v=2&h=100.68.23.62&p=51234&c=\(code)&k=\(fingerprint)"), .unsupportedVersion("2")),
            (offerURL(valid + "&r=10.0.0.1:22"), .unexpectedField("r")),
            (offerURL(valid + "&h=100.70.0.1"), .duplicateField("h")),
            (offerURL("v=1&h=100.68.23.62&p=51234&k=\(fingerprint)"), .missingField("c")),
            (offerURL("v=1&h=192.168.4.41&p=51234&c=\(code)&k=\(fingerprint)"), .invalidHost("192.168.4.41")),
            (offerURL("v=1&h=127.0.0.1&p=51234&c=\(code)&k=\(fingerprint)"), .invalidHost("127.0.0.1")),
            (offerURL("v=1&h=evil.example.com&p=51234&c=\(code)&k=\(fingerprint)"), .invalidHost("evil.example.com")),
            (offerURL("v=1&h=100.68.23.62&p=0&c=\(code)&k=\(fingerprint)"), .invalidPort("0")),
            (offerURL("v=1&h=100.68.23.62&p=70000&c=\(code)&k=\(fingerprint)"), .invalidPort("70000")),
            (offerURL("v=1&h=100.68.23.62&p=51234&c=short&k=\(fingerprint)"), .invalidCode),
            (offerURL("v=1&h=100.68.23.62&p=51234&c=\(code)&k=not-a-fingerprint"), .invalidHostKeyFingerprint),
        ]
        for (url, expected) in cases {
            #expect(throws: expected, "\(url)") { try CmxLocalPairingOffer(urlString: url) }
        }
    }

    @Test func loopbackOnlyWhenExplicitlyAllowed() throws {
        let url = offerURL("v=1&h=127.0.0.1&p=51234&c=\(CmxLocalPairingCode.generate())&k=\(fingerprint)")
        #expect(throws: CmxLocalPairingOfferError.invalidHost("127.0.0.1")) { try CmxLocalPairingOffer(urlString: url) }
        #expect(try CmxLocalPairingOffer(urlString: url, allowLoopback: true).host == "127.0.0.1")
    }
}

@Suite struct CmxLocalPairingHostTests {
    @Test func acceptsOnlyNumericTailscaleIPv4() {
        #expect(CmxLocalPairingHost.isAcceptable("100.64.0.1", allowLoopback: false))
        #expect(CmxLocalPairingHost.isAcceptable("100.127.255.254", allowLoopback: false))
        for host in ["100.63.255.255", "100.128.0.1", "10.0.0.1", "100.068.1.1", "100.68.1", "100.68.1.1.1",
                     "١٠٠.68.1.1", "100.68.1.256", "fd7a:115c:a1e0::1", "host.tail1234.ts.net", "", "127.0.0.1"] {
            #expect(!CmxLocalPairingHost.isAcceptable(host, allowLoopback: false), "\(host) was accepted")
        }
    }
}

@Suite struct CmxLocalPairingCodeTests {
    @Test func generatesDistinctCanonicalCodes() {
        let codes = (0..<200).map { _ in CmxLocalPairingCode.generate() }
        #expect(Set(codes).count == codes.count)
        #expect(codes.allSatisfy { CmxLocalPairingCode.normalized($0) == $0 })
    }

    @Test func normalizesTypedCodeAndRejectsEverythingElse() {
        let code = CmxLocalPairingCode.generate()
        #expect(CmxLocalPairingCode.normalized(CmxLocalPairingCode.grouped(code).lowercased()) == code)
        #expect(CmxLocalPairingCode.normalized(String(code.dropLast())) == nil)
        #expect(CmxLocalPairingCode.normalized(code + "A") == nil)
        #expect(CmxLocalPairingCode.normalized(String(code.dropLast()) + "1") == nil, "1 is not base32")
        #expect(CmxLocalPairingCode.normalized(String(code.dropLast()) + "Ä") == nil)
    }

    @Test func constantTimeEqualsMatchesOnlyIdenticalCodes() {
        let code = CmxLocalPairingCode.generate()
        #expect(CmxLocalPairingCode.constantTimeEquals(code, code))
        #expect(!CmxLocalPairingCode.constantTimeEquals(code, String(code.dropLast()) + (code.last == "A" ? "B" : "A")))
        #expect(!CmxLocalPairingCode.constantTimeEquals(code, String(code.dropLast())))
        #expect(!CmxLocalPairingCode.constantTimeEquals(code, ""))
    }
}

@Suite struct CmxDeviceAuthTranscriptTests {
    private let hostKey = P256.Signing.PrivateKey()
    private let deviceKey = P256.Signing.PrivateKey()

    private func sign(_ key: P256.Signing.PrivateKey, _ message: Data) throws -> String {
        CmxBase64URL.encode(try key.signature(for: message).derRepresentation)
    }

    @Test func hostHelloSignatureVerifiesOnlyForTheSignedValues() throws {
        // Arrange
        let clientNonce = CmxDeviceAuthTranscript.makeNonce()
        let serverNonce = CmxDeviceAuthTranscript.makeNonce()
        let message = CmxDeviceAuthTranscript.hostHello(clientNonce: clientNonce, serverNonce: serverNonce, deviceID: "device-1")

        // Act
        let signature = try sign(hostKey, message)

        // Assert
        #expect(CmxDeviceAuthTranscript.isValid(signature: signature, of: message, by: hostKey.publicKey))
        let otherNonce = CmxDeviceAuthTranscript.hostHello(clientNonce: CmxDeviceAuthTranscript.makeNonce(), serverNonce: serverNonce, deviceID: "device-1")
        #expect(!CmxDeviceAuthTranscript.isValid(signature: signature, of: otherNonce, by: hostKey.publicKey), "a replayed hello verified for a new client nonce")
        let otherDevice = CmxDeviceAuthTranscript.hostHello(clientNonce: clientNonce, serverNonce: serverNonce, deviceID: "device-2")
        #expect(!CmxDeviceAuthTranscript.isValid(signature: signature, of: otherDevice, by: hostKey.publicKey))
        #expect(!CmxDeviceAuthTranscript.isValid(signature: signature, of: message, by: deviceKey.publicKey), "verified under the wrong key")
    }

    @Test func aSignatureForOneStepIsNotValidForAnother() throws {
        // Arrange: the same nonces fed to two different steps.
        let a = CmxDeviceAuthTranscript.makeNonce()
        let b = CmxDeviceAuthTranscript.makeNonce()
        let hello = CmxDeviceAuthTranscript.hostHello(clientNonce: a, serverNonce: b, deviceID: "x")
        let prove = CmxDeviceAuthTranscript.deviceProve(serverNonce: a, clientNonce: b, hostKeyFingerprint: "x")

        // Act
        let signature = try sign(hostKey, hello)

        // Assert
        #expect(hello != prove)
        #expect(!CmxDeviceAuthTranscript.isValid(signature: signature, of: prove, by: hostKey.publicKey))
    }

    @Test func fieldBoundariesCannotBeShifted() {
        // "ab"+"c" and "a"+"bc" must not encode to the same bytes.
        let first = CmxDeviceAuthTranscript.hostHello(clientNonce: Data("ab".utf8), serverNonce: Data("c".utf8), deviceID: "d")
        let second = CmxDeviceAuthTranscript.hostHello(clientNonce: Data("a".utf8), serverNonce: Data("bc".utf8), deviceID: "d")
        #expect(first != second)
    }

    @Test func malformedSignaturesAndKeysAreRejected() {
        let message = Data("m".utf8)
        for signature in ["", "AAAA", "not base64!", String(repeating: "A", count: 200)] {
            #expect(!CmxDeviceAuthTranscript.isValid(signature: signature, of: message, by: hostKey.publicKey))
        }
        #expect(CmxDeviceAuthTranscript.publicKey(fromWire: "AAAA") == nil)
        let wire = CmxDeviceAuthTranscript.wire(deviceKey.publicKey)
        #expect(CmxDeviceAuthTranscript.publicKey(fromWire: wire)?.x963Representation == deviceKey.publicKey.x963Representation)
    }

    @Test func fingerprintIsStableAndWellFormed() {
        let fingerprint = CmxHostKeyFingerprint.of(hostKey.publicKey)
        #expect(fingerprint == CmxHostKeyFingerprint.of(hostKey.publicKey))
        #expect(CmxHostKeyFingerprint.isWellFormed(fingerprint))
        #expect(fingerprint != CmxHostKeyFingerprint.of(deviceKey.publicKey))
    }
}
