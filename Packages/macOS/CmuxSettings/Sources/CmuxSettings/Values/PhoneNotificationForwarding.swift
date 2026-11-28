import Foundation

/// When this Mac sends its cmux notifications to paired iPhones, over each
/// phone's live connection (there is no push service).
public enum PhoneNotificationForwarding: String, CaseIterable, Sendable, SettingCodable {
    /// Never send notifications to iPhones.
    case never
    /// Only while the user is away from this Mac: the screen is locked or the
    /// display asleep, the screensaver is running, or there has been no
    /// keyboard or mouse input for two minutes.
    case whenAway
    /// Send every notification.
    case always
}
