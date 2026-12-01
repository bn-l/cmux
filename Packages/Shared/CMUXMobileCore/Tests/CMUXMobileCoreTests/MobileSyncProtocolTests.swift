import Foundation
import Testing
@testable import CMUXMobileCore

@Test func frameCodecDecodesCompleteAndPartialFrames() throws {
    let first = try MobileSyncFrameCodec.encodeFrame(Data("one".utf8))
    let second = try MobileSyncFrameCodec.encodeFrame(Data("two".utf8))
    var buffer = Data()
    buffer.append(first)
    buffer.append(second.prefix(5))

    var frames = try MobileSyncFrameCodec.decodeFrames(from: &buffer)
    #expect(frames == [Data("one".utf8)])
    #expect(buffer == second.prefix(5))

    buffer.append(second.dropFirst(5))
    frames = try MobileSyncFrameCodec.decodeFrames(from: &buffer)
    #expect(frames == [Data("two".utf8)])
    #expect(buffer.isEmpty)
}

@Test func frameCodecRejectsOversizedFrames() throws {
    var buffer = Data([0x00, 0x00, 0x00, 0x05])
    buffer.append(Data("hello".utf8))

    do {
        _ = try MobileSyncFrameCodec.decodeFrames(from: &buffer, maximumFrameByteCount: 4)
        Issue.record("Expected oversized frame to fail")
    } catch let error as MobileSyncFrameCodecError {
        #expect(error == .frameTooLarge(5))
    }
}
