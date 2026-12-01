import Foundation

/// cmux never reads the keychain, so the browser has no client certificates
/// (identities) to offer. A TLS client-certificate request is declined: the
/// handshake continues without a certificate and the server decides whether the
/// page loads.
enum BrowserClientCertificatePolicy {
    /// Declines `challenge` when it asks for a client certificate.
    /// - Returns: `true` when `challenge` was a client-certificate request and has been answered.
    static func declineIfClientCertificateRequest(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) -> Bool {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodClientCertificate else {
            return false
        }
        completionHandler(.rejectProtectionSpace, nil)
        return true
    }
}
