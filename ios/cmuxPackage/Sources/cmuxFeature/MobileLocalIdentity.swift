import CmuxMobileShellModel

/// The phone's one local identity. There are no accounts; the shell still
/// keys its paired-Mac records by a user id, so every record uses this one.
struct MobileLocalIdentity: MobileIdentityProviding {
    static let userID = "local"

    var currentUserID: String? { Self.userID }
}
