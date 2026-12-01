import Foundation

/// Why a scanned or typed pairing offer was rejected.
public enum CmxLocalPairingOfferError: Error, Equatable, Sendable {
    case notAPairingURL
    case unsupportedVersion(String?)
    case unexpectedField(String)
    case missingField(String)
    case duplicateField(String)
    case invalidHost(String)
    case invalidPort(String)
    case invalidCode
    case invalidHostKeyFingerprint
}

/// What the Mac's pairing window shows as a QR code, and what the phone needs
/// to pair: where to connect, a one-time pairing code, and the fingerprint of
/// the Mac's host key so the phone can tell it reached this Mac.
///
/// Grammar (no other fields, each exactly once):
/// `cmux-benp://pair?v=1&h=<host>&p=<port>&c=<code>&k=<host-key-fingerprint>`
///
/// - `h`: a numeric Tailscale IPv4 address (100.64.0.0/10). Loopback is
///   accepted only when `allowLoopback` is set (simulator tests).
/// - `c`: the one-time code (``CmxLocalPairingCode``). It authorizes exactly
///   one pairing claim and expires; it is not a long-term secret.
/// - `k`: ``CmxHostKeyFingerprint`` of the Mac's P-256 host key.
public struct CmxLocalPairingOffer: Equatable, Sendable {
    public static let scheme = "cmux-benp"
    public static let action = "pair"
    public static let version = "1"

    public let host: String
    public let port: Int
    public let code: String
    public let hostKeyFingerprint: String

    public init(host: String, port: Int, code: String, hostKeyFingerprint: String) {
        self.host = host
        self.port = port
        self.code = code
        self.hostKeyFingerprint = hostKeyFingerprint
    }

    /// The URL string encoded into the pairing QR code.
    public var urlString: String {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.action
        components.queryItems = [
            URLQueryItem(name: "v", value: Self.version),
            URLQueryItem(name: "h", value: host),
            URLQueryItem(name: "p", value: String(port)),
            URLQueryItem(name: "c", value: code),
            URLQueryItem(name: "k", value: hostKeyFingerprint),
        ]
        return components.string ?? ""
    }

    /// Strictly decodes a pairing URL. Unknown, missing or repeated fields are
    /// errors rather than ignored, so a crafted code can't smuggle extra
    /// routes or parameters past the parser.
    public init(urlString: String, allowLoopback: Bool = false) throws {
        guard let components = URLComponents(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == Self.scheme,
              components.host?.lowercased() == Self.action,
              components.path.isEmpty || components.path == "/",
              components.user == nil, components.password == nil, components.port == nil, components.fragment == nil
        else {
            throw CmxLocalPairingOfferError.notAPairingURL
        }
        var fields: [String: String] = [:]
        for item in components.queryItems ?? [] {
            guard ["v", "h", "p", "c", "k"].contains(item.name) else {
                throw CmxLocalPairingOfferError.unexpectedField(item.name)
            }
            guard fields[item.name] == nil else {
                throw CmxLocalPairingOfferError.duplicateField(item.name)
            }
            fields[item.name] = item.value ?? ""
        }
        guard fields["v"] == Self.version else {
            throw CmxLocalPairingOfferError.unsupportedVersion(fields["v"])
        }
        for name in ["h", "p", "c", "k"] where fields[name] == nil {
            throw CmxLocalPairingOfferError.missingField(name)
        }
        let host = fields["h"]!
        guard CmxLocalPairingHost.isAcceptable(host, allowLoopback: allowLoopback) else {
            throw CmxLocalPairingOfferError.invalidHost(host)
        }
        let rawPort = fields["p"]!
        guard rawPort.allSatisfy(\.isASCII), let port = Int(rawPort), (1...65_535).contains(port) else {
            throw CmxLocalPairingOfferError.invalidPort(rawPort)
        }
        guard let code = CmxLocalPairingCode.normalized(fields["c"]!) else {
            throw CmxLocalPairingOfferError.invalidCode
        }
        let fingerprint = fields["k"]!
        guard CmxHostKeyFingerprint.isWellFormed(fingerprint) else {
            throw CmxLocalPairingOfferError.invalidHostKeyFingerprint
        }
        self.init(host: host, port: port, code: code, hostKeyFingerprint: fingerprint)
    }
}
