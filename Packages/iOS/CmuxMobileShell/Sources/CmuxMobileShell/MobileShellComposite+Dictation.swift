import CmuxMobileRPC
import CmuxMobileSupport
public import Foundation
import os

private let dictationLog = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "dev.cmux.ios",
    category: "dictation"
)

/// Dictation through the paired Mac (PLAN_ios_app_without_servers.md,
/// "Dictation"). The phone sends its recording over the authenticated
/// connection; the Mac forwards it to the speech-to-text server set in its
/// Settings > Mobile > Dictation Server and answers with the text. The phone never
/// learns where that server is.
extension MobileShellComposite {
    /// Long enough for the Mac's own 120 s server timeout plus the upload of a
    /// five-minute clip over a slow tailnet link.
    static let dictationTimeoutNanoseconds: UInt64 = 150_000_000_000

    /// Sends a recording to the foreground Mac and returns its transcript.
    ///
    /// - Throws: ``MacDictationError`` with a message for the composer.
    public func transcribeDictationOnMac(_ audio: Data, format: String) async throws -> String {
        guard let client = remoteClient, connectionState == .connected else {
            throw MacDictationError.notConnected
        }
        let data: Data
        do {
            data = try await client.sendRequest(
                MobileCoreRPCClient.requestData(
                    method: "mobile.dictation.transcribe",
                    params: ["format": format, "audio": audio.base64EncodedString()]
                ),
                timeoutNanoseconds: Self.dictationTimeoutNanoseconds
            )
        } catch {
            dictationLog.error("dictation request failed: \(String(describing: error), privacy: .public)")
            throw MacDictationError(error)
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let text = object["text"] as? String else {
            throw MacDictationError.invalidResponse
        }
        return text
    }

    /// Asks the foreground Mac whether it transcribes dictation, for a Mac
    /// whose dictation setting changed after the phone connected.
    public func refreshMacDictationModel() async {
        guard let client = remoteClient, connectionState == .connected else { return }
        do {
            let data = try await client.sendRequest(
                MobileCoreRPCClient.requestData(method: "mobile.host.status", params: [:])
            )
            guard remoteClient === client, let status = try? MobileHostStatusResponse.decode(data) else { return }
            macDictationModel = status.dictationModel
        } catch {
            dictationLog.error("dictation status refresh failed: \(String(describing: error), privacy: .public)")
        }
    }
}

/// Why the Mac produced no transcript, worded for the composer.
public enum MacDictationError: LocalizedError, Equatable {
    case notConnected
    /// The Mac has no transcription server set.
    case notConfigured
    /// The Mac could not reach its server. The detail is the Mac's.
    case serverUnreachable(String)
    case timedOut
    /// The server answered with an error. The detail is the Mac's.
    case serverError(String)
    case tooLong
    case invalidResponse
    /// Anything else the Mac said.
    case other(String)

    init(_ error: any Error) {
        guard let connectionError = error as? MobileShellConnectionError else {
            self = .other(error.localizedDescription)
            return
        }
        switch connectionError {
        case .requestTimedOut:
            self = .timedOut
        case .connectionClosed:
            self = .notConnected
        case .invalidResponse:
            self = .invalidResponse
        case let .rpcError(code, message):
            switch code {
            case "dictation_not_configured": self = .notConfigured
            case "dictation_unreachable": self = .serverUnreachable(message)
            case "dictation_timeout": self = .timedOut
            case "dictation_http_error": self = .serverError(message)
            case "dictation_too_large": self = .tooLong
            default: self = .other(message)
            }
        case let .authorizationFailed(message):
            self = .other(message)
        case .insecureManualRoute:
            self = .other(connectionError.localizedDescription)
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            L10n.string("mobile.dictation.mac.notConnected", defaultValue: "Connect to your Mac to dictate through it.")
        case .notConfigured:
            L10n.string(
                "mobile.dictation.mac.notConfigured",
                defaultValue: "Your Mac has no dictation server. Set one in the Mac's Settings > Mobile > Dictation Server."
            )
        case let .serverUnreachable(detail):
            L10n.string("mobile.dictation.mac.unreachable", defaultValue: "Your Mac couldn't reach its dictation server. \(detail)")
        case .timedOut:
            L10n.string("mobile.dictation.mac.timedOut", defaultValue: "The dictation server took too long to answer.")
        case let .serverError(detail):
            L10n.string("mobile.dictation.mac.serverError", defaultValue: "The dictation server failed. \(detail)")
        case .tooLong:
            L10n.string("mobile.dictation.mac.tooLong", defaultValue: "The recording is too long to send.")
        case .invalidResponse:
            L10n.string("mobile.dictation.mac.invalidResponse", defaultValue: "Your Mac's answer had no text.")
        case let .other(message):
            message
        }
    }
}
