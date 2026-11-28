import Testing
@testable import CmuxMobileWorkspace

/// The pairing scanner accepts only this build's pairing scheme (`cmux-benp://`,
/// what the Mac's pairing window shows). This guards the predicate the UI
/// hands to the camera service so a generic QR code (a URL, a Wi-Fi join
/// code), or a code meant for the upstream App Store app, is never taken for a
/// pairing link.
@Suite struct MobilePairingScannerPolicyTests {
    @Test(arguments: [
        ("cmux-benp://pair?v=1&h=100.64.0.5&p=58465&c=ABCD&k=xyz", true),
        ("CMUX-BENP://pair", true),
        ("cmux-ios://attach?ticket=abc", false),
        ("cmux-ios-dev://attach?v=2&r=100.64.0.5:58465", false),
        ("https://example.com", false),
        ("WIFI:S:net;;", false),
        ("", false),
    ])
    func acceptsOnlyPairingLinks(code: String, expected: Bool) {
        #expect(MobilePairingScannerPolicy.acceptsCode(code) == expected)
    }
}
