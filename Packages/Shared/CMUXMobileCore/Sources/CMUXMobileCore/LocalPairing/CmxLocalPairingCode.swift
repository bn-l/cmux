import Foundation
import Security

/// The one-time code a pairing offer carries: 130 random bits as 26 RFC 4648
/// base32 characters (A–Z, 2–7). It authorizes exactly one pairing claim.
public enum CmxLocalPairingCode {
    public static let length = 26
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    /// A fresh code from the system's cryptographic random source.
    public static func generate() -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
        return String(bytes.map { alphabet[Int($0 & 0x1F)] })
    }

    /// The canonical form of a typed or scanned code: uppercase, with spaces
    /// and hyphens (grouping) removed. `nil` unless it is exactly
    /// ``length`` base32 characters.
    public static func normalized(_ raw: String) -> String? {
        let cleaned = raw.uppercased().filter { $0 != " " && $0 != "-" }
        guard cleaned.count == length, cleaned.allSatisfy({ alphabet.contains($0) }) else {
            return nil
        }
        return cleaned
    }

    /// Compares two codes without an early exit, so response timing does not
    /// reveal how many leading characters of a guess were right.
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        var difference = UInt8(truncatingIfNeeded: left.count ^ right.count)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            difference |= a ^ b
        }
        return difference == 0
    }

    /// The code split into groups of four for display and manual entry.
    public static func grouped(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4).map { offset in
            let start = code.index(code.startIndex, offsetBy: offset)
            let end = code.index(start, offsetBy: min(4, code.count - offset))
            return String(code[start..<end])
        }.joined(separator: "-")
    }
}
