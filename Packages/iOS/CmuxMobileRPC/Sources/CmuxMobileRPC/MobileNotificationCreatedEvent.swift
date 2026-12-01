public import Foundation

/// Typed decoder for a `notification.created` event: a new unread cmux
/// notification on the Mac, sent over the live connection because there is no
/// push service (PLAN_ios_app_without_servers.md, phase 5a). The Mac sends it
/// only when Settings > Mobile > Notify iPhones allows it.
public struct MobileNotificationCreatedEvent: Decodable, Equatable, Sendable {
    /// The Mac's stable notification id; dismissals and taps refer to it.
    public let notificationID: String
    public let workspaceID: String?
    public let surfaceID: String?
    public let title: String
    public let subtitle: String
    public let body: String
    /// The Mac's unread count including this notification, for the app badge.
    public let unreadCount: Int?

    private enum CodingKeys: String, CodingKey {
        case notificationID = "notification_id"
        case workspaceID = "workspace_id"
        case surfaceID = "surface_id"
        case title, subtitle, body
        case unreadCount = "unread_count"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .notificationID).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .notificationID, in: container, debugDescription: "empty notification id")
        }
        notificationID = id
        workspaceID = try container.decodeIfPresent(String.self, forKey: .workspaceID)
        surfaceID = try container.decodeIfPresent(String.self, forKey: .surfaceID)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        unreadCount = try container.decodeIfPresent(Int.self, forKey: .unreadCount)
    }

    /// Decode a `notification.created` event from a raw JSON payload.
    /// - Returns: The event, or `nil` when the payload is malformed.
    public static func decode(_ data: Data) -> MobileNotificationCreatedEvent? {
        try? JSONDecoder().decode(Self.self, from: data)
    }
}
