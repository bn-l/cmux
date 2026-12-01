import Foundation

/// Which hosts a pairing offer may point the phone at.
public enum CmxLocalPairingHost {
    /// `true` for a numeric IPv4 address in Tailscale's 100.64.0.0/10 range,
    /// or for `127.0.0.1` when `allowLoopback` is set (simulator tests only).
    /// Names, other ranges and IPv6 are refused: the phone must only ever dial
    /// the Mac inside Tailscale's tunnel.
    public static func isAcceptable(_ host: String, allowLoopback: Bool) -> Bool {
        if allowLoopback, host == "127.0.0.1" {
            return true
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        var octets: [Int] = []
        for part in parts {
            guard (1...3).contains(part.count),
                  part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  !(part.count > 1 && part.first == "0"),
                  let value = Int(part), (0...255).contains(value) else {
                return false
            }
            octets.append(value)
        }
        return octets[0] == 100 && (64...127).contains(octets[1])
    }
}
