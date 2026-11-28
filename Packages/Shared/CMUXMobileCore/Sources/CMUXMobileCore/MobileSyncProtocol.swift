import Foundation

/// Shared default constants for the mobile sync protocol.
public struct CmxMobileDefaults {
    private init() {}

    /// The default daemon host port mobile clients dial when none is supplied.
    public static let defaultHostPort = 58_465
}

public enum CmxAttachTransportKind: String, Codable, Sendable {
    case tailscale
    case iroh
    case websocket
    case debugLoopback = "debug_loopback"
}

public typealias MobileSyncTransportKind = CmxAttachTransportKind

public enum MobileSyncFrameCodecError: Error, Equatable, Sendable {
    case frameTooLarge(Int)
}

/// Length-prefixed frame codec for the mobile sync wire protocol.
public struct MobileSyncFrameCodec {
    private init() {}

    public static let headerByteCount = 4
    public static let defaultMaximumFrameByteCount = 8 * 1024 * 1024

    public static func encodeFrame(_ payload: Data) throws -> Data {
        guard payload.count <= defaultMaximumFrameByteCount else {
            throw MobileSyncFrameCodecError.frameTooLarge(payload.count)
        }
        var length = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &length, count: headerByteCount)
        frame.append(payload)
        return frame
    }

    public static func decodeFrames(
        from buffer: inout Data,
        maximumFrameByteCount: Int = defaultMaximumFrameByteCount
    ) throws -> [Data] {
        var frames: [Data] = []
        while buffer.count >= headerByteCount {
            let length = buffer.prefix(headerByteCount).reduce(UInt32(0)) { partial, byte in
                (partial << 8) | UInt32(byte)
            }
            let payloadLength = Int(length)
            guard payloadLength <= maximumFrameByteCount else {
                throw MobileSyncFrameCodecError.frameTooLarge(payloadLength)
            }
            guard buffer.count >= headerByteCount + payloadLength else {
                break
            }
            let payloadStart = headerByteCount
            let payloadEnd = payloadStart + payloadLength
            frames.append(buffer.subdata(in: payloadStart..<payloadEnd))
            buffer.removeSubrange(0..<payloadEnd)
        }
        return frames
    }
}
