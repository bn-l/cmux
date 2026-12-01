import Foundation
import Testing
@testable import CmuxMobileRPC

@Suite struct MobileNotificationCreatedEventTests {
    @Test func decodesTheMacsPayload() throws {
        let event = try #require(MobileNotificationCreatedEvent.decode(Data("""
        {"notification_id":" n-1 ","workspace_id":"w","surface_id":null,"title":"T","subtitle":"","body":"B","created_at":1750000000,"unread_count":2}
        """.utf8)))
        #expect(event.notificationID == "n-1")
        #expect(event.workspaceID == "w")
        #expect(event.surfaceID == nil)
        #expect(event.title == "T" && event.body == "B")
        #expect(event.unreadCount == 2)
    }

    @Test func rejectsAMissingOrBlankId() {
        #expect(MobileNotificationCreatedEvent.decode(Data(#"{"title":"T"}"#.utf8)) == nil)
        #expect(MobileNotificationCreatedEvent.decode(Data(#"{"notification_id":"   "}"#.utf8)) == nil)
        #expect(MobileNotificationCreatedEvent.decode(Data("not json".utf8)) == nil)
    }

    @Test func missingTextFieldsAreEmpty() throws {
        let event = try #require(MobileNotificationCreatedEvent.decode(Data(#"{"notification_id":"n"}"#.utf8)))
        #expect(event.title.isEmpty && event.subtitle.isEmpty && event.body.isEmpty)
        #expect(event.unreadCount == nil)
    }
}
