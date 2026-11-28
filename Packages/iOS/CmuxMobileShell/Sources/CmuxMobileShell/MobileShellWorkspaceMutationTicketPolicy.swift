internal import CMUXMobileCore
internal import Foundation

/// Authorizes Mac-scoped workspace mutations from the route bundle's scope and
/// expiry. Every paired connection is authenticated, so a whole-Mac bundle
/// (no workspace scope) may mutate.
struct MobileShellWorkspaceMutationTicketPolicy {
    let now: Date

    func allowsMacScopedWorkspaceMutations(_ ticket: CmxAttachTicket?) -> Bool {
        guard let ticket, !ticket.isExpired(at: now) else {
            return false
        }
        return ticket.workspaceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
