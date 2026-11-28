import CMUXMobileCore
import Foundation

/// The one-time code behind the pairing window's QR code.
///
/// At most one code is live. It pairs exactly one phone, expires after
/// ``lifetime``, and is burned after ``maximumFailedAttempts`` wrong guesses,
/// so a network peer gets a handful of tries at a 130-bit code, not a search.
struct MobilePairingCodeIssuer {
    static let lifetime: TimeInterval = 5 * 60
    static let maximumFailedAttempts = 5

    enum ClaimOutcome: Equatable {
        case accepted
        /// No code is live (never issued, expired, used, burned, or withdrawn).
        case noActiveCode
        case wrongCode(attemptsLeft: Int)
    }

    private(set) var code: String?
    private(set) var expiresAt: Date?
    private var failedAttempts = 0

    /// Issues a fresh code, replacing any live one.
    mutating func issue(now: Date = Date()) -> (code: String, expiresAt: Date) {
        let code = CmxLocalPairingCode.generate()
        let expiresAt = now.addingTimeInterval(Self.lifetime)
        self.code = code
        self.expiresAt = expiresAt
        failedAttempts = 0
        return (code, expiresAt)
    }

    /// Withdraws the live code (the pairing window closed).
    mutating func withdraw() {
        code = nil
        expiresAt = nil
        failedAttempts = 0
    }

    /// Checks a claimed code. A correct code is consumed; wrong codes count
    /// towards burning the live one.
    mutating func claim(_ rawCode: String, now: Date = Date()) -> ClaimOutcome {
        guard let code, let expiresAt, now < expiresAt else {
            withdraw()
            return .noActiveCode
        }
        if let candidate = CmxLocalPairingCode.normalized(rawCode),
           CmxLocalPairingCode.constantTimeEquals(candidate, code) {
            withdraw()
            return .accepted
        }
        failedAttempts += 1
        let attemptsLeft = Self.maximumFailedAttempts - failedAttempts
        if attemptsLeft <= 0 {
            withdraw()
            return .noActiveCode
        }
        return .wrongCode(attemptsLeft: attemptsLeft)
    }

    func isLive(now: Date = Date()) -> Bool {
        guard code != nil, let expiresAt else { return false }
        return now < expiresAt
    }
}
