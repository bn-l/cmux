import CmuxSettings
import Foundation
import os

private let dictationLog = Logger(subsystem: "com.cmuxterm.app", category: "mobile-dictation")

/// Transcribes a paired phone's dictation clip with the OpenAI-compatible
/// speech-to-text server set in Settings > Mobile > Dictation Server
/// (PLAN_ios_app_without_servers.md, "Dictation").
///
/// The phone never contacts the server. It sends the clip over its
/// authenticated connection (`mobile.dictation.transcribe`) and this Mac makes
/// the request, so:
/// - a server that listens only on this Mac's loopback works;
/// - only paired phones can use it;
/// - only this Mac's settings choose where audio goes.
///
/// Logs size, format, model, HTTP status and latency, never audio or text.
struct MobileDictationTranscriber: Sendable {
    /// Where clips go.
    struct Server: Equatable, Sendable {
        /// The API base, e.g. `http://127.0.0.1:9477/v1`.
        var baseURL: URL
        var model: String
    }

    enum Failure: Error, Equatable, Sendable {
        case notConfigured
        case invalidRequest(String)
        case unsupportedFormat(String)
        case emptyAudio
        case tooLarge(byteCount: Int)
        case unreachable(String)
        case timedOut
        case httpStatus(Int, detail: String)
        case malformedResponse
    }

    static let method = "mobile.dictation.transcribe"

    /// Clip formats the phone may send: the file name and content type the
    /// server sees for each.
    static let formats: [String: (fileName: String, contentType: String)] = [
        "m4a": ("dictation.m4a", "audio/mp4"),
        "wav": ("dictation.wav", "audio/wav"),
    ]

    /// The connection's frame limit is 8 MB and the clip travels base64-encoded
    /// (4/3 larger), so 6 MB of audio is the most one request can carry. Five
    /// minutes of the phone's 16 kHz mono AAC is about 2.6 MB.
    static let maximumAudioByteCount = 6 * 1024 * 1024

    static let defaultModel = "whisper-1"

    var session: URLSession = .shared
    var timeout: TimeInterval = 120

    // MARK: Settings

    /// The configured server, or `nil` when the URL is empty or not an
    /// `http`/`https` URL with a host.
    static func server(defaults: UserDefaults) -> Server? {
        let mobile = SettingCatalog().mobile
        guard let baseURL = serverURL(mobile.dictationServerURL.value(in: defaults)) else { return nil }
        let model = mobile.dictationModel.value(in: defaults).trimmingCharacters(in: .whitespacesAndNewlines)
        return Server(baseURL: baseURL, model: model.isEmpty ? defaultModel : model)
    }

    static func serverURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.host(percentEncoded: false)?.isEmpty == false else { return nil }
        return url
    }

    // MARK: RPC

    /// Answers `mobile.dictation.transcribe {format, audio}` with
    /// `{text, model}`. `audio` is base64.
    func handle(params: [String: Any], server: Server?) async -> MobileHostRPCResult {
        guard let format = params["format"] as? String else {
            return .failure(Self.rpcError(.invalidRequest("format is required")))
        }
        guard let encoded = params["audio"] as? String, let audio = Data(base64Encoded: encoded) else {
            return .failure(Self.rpcError(.invalidRequest("audio must be base64")))
        }
        do {
            let text = try await transcribe(audio, format: format, server: server)
            return .ok(["text": text, "model": server?.model ?? Self.defaultModel])
        } catch {
            return .failure(Self.rpcError(error))
        }
    }

    static func rpcError(_ failure: Failure) -> MobileHostRPCError {
        switch failure {
        case .notConfigured:
            MobileHostRPCError(code: "dictation_not_configured", message: "No transcription server is set in this Mac's Settings > Mobile > Dictation Server.")
        case let .invalidRequest(detail):
            MobileHostRPCError(code: "invalid_params", message: detail)
        case let .unsupportedFormat(format):
            MobileHostRPCError(code: "dictation_unsupported_format", message: "Audio format \(format) is not supported.")
        case .emptyAudio:
            MobileHostRPCError(code: "dictation_empty", message: "The recording is empty.")
        case let .tooLarge(byteCount):
            MobileHostRPCError(code: "dictation_too_large", message: "The recording is too large (\(byteCount) bytes).")
        case let .unreachable(detail):
            MobileHostRPCError(code: "dictation_unreachable", message: "The Mac could not reach its transcription server: \(detail)")
        case .timedOut:
            MobileHostRPCError(code: "dictation_timeout", message: "The transcription server did not answer in time.")
        case let .httpStatus(status, detail):
            MobileHostRPCError(
                code: "dictation_http_error",
                message: detail.isEmpty ? "The transcription server answered HTTP \(status)." : "The transcription server answered HTTP \(status): \(detail)",
                data: ["status": status]
            )
        case .malformedResponse:
            MobileHostRPCError(code: "dictation_bad_response", message: "The transcription server's answer had no text.")
        }
    }

    // MARK: Requests

    /// Posts `audio` to `<base>/audio/transcriptions` as `multipart/form-data`
    /// with `file`, `model` and `response_format=json`, and returns the
    /// trimmed `text` of the answer.
    func transcribe(_ audio: Data, format: String, server: Server?) async throws(Failure) -> String {
        guard let server else { throw .notConfigured }
        guard let file = Self.formats[format] else { throw .unsupportedFormat(format) }
        guard !audio.isEmpty else { throw .emptyAudio }
        guard audio.count <= Self.maximumAudioByteCount else { throw .tooLarge(byteCount: audio.count) }

        let boundary = "cmux-dictation-\(UUID().uuidString)"
        var request = URLRequest(url: server.baseURL.appending(path: "audio/transcriptions"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.multipartBody(
            fields: [("model", server.model), ("response_format", "json")],
            file: (name: "file", fileName: file.fileName, contentType: file.contentType, data: audio),
            boundary: boundary
        )

        let started = ContinuousClock.now
        let (data, status) = try await send(request)
        let elapsed = started.duration(to: .now)
        dictationLog.info("transcription bytes=\(audio.count, privacy: .public) format=\(format, privacy: .public) model=\(server.model, privacy: .public) status=\(status, privacy: .public) latency=\(elapsed.formatted(.units(allowed: [.seconds, .milliseconds])), privacy: .public)")
        guard (200..<300).contains(status) else {
            throw .httpStatus(status, detail: Self.errorDetail(data))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["text"] as? String else {
            throw .malformedResponse
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The model ids `GET <base>/models` lists, for the Settings picker.
    func models(at baseURL: URL) async throws(Failure) -> [String] {
        var request = URLRequest(url: baseURL.appending(path: "models"), timeoutInterval: min(timeout, 10))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, status) = try await send(request)
        guard (200..<300).contains(status) else {
            throw .httpStatus(status, detail: Self.errorDetail(data))
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = object["data"] as? [[String: Any]] else {
            throw .malformedResponse
        }
        return entries.compactMap { $0["id"] as? String }
    }

    private func send(_ request: URLRequest) async throws(Failure) -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.malformedResponse }
            return (data, http.statusCode)
        } catch let failure as Failure {
            throw failure
        } catch let error as URLError {
            dictationLog.error("transcription server request failed: \(error.code.rawValue, privacy: .public) \(error.localizedDescription, privacy: .public)")
            throw error.code == .timedOut ? .timedOut : .unreachable(error.localizedDescription)
        } catch {
            dictationLog.error("transcription server request failed: \(String(describing: error), privacy: .public)")
            throw .unreachable(error.localizedDescription)
        }
    }

    static func multipartBody(
        fields: [(String, String)],
        file: (name: String, fileName: String, contentType: String, data: Data),
        boundary: String
    ) -> Data {
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(file.name)\"; filename=\"\(file.fileName)\"\r\nContent-Type: \(file.contentType)\r\n\r\n".utf8))
        body.append(file.data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    /// An OpenAI-style `{"error": {"message": …}}` or `{"detail": …}` message,
    /// else the start of the body.
    static func errorDetail(_ data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String { return message }
            if let message = object["error"] as? String { return message }
            if let detail = object["detail"] as? String { return detail }
        }
        return String(decoding: data.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
