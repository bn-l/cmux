import Foundation

extension PullRequestProbeService {
    /// Resolves the API auth header from `GH_TOKEN`/`GITHUB_TOKEN`, else `nil`
    /// (unauthenticated requests). cmux never runs `gh auth token`: the GitHub
    /// CLI keeps its token in the login keychain, and cmux must not cause
    /// keychain reads.
    nonisolated func authHeaderValue() async -> String? {
        let environment = ProcessInfo.processInfo.environment
        guard let envToken = environment["GH_TOKEN"] ?? environment["GITHUB_TOKEN"] else {
            return nil
        }
        let trimmed = envToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : "Bearer \(trimmed)"
    }
}
