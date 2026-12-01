import CmuxSettings
import Foundation
import Network
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The Mac's half of dictation through the Mac (PLAN_ios_app_without_servers.md,
/// "Dictation"): the exact request it sends a transcription server and how each
/// way that can go wrong reaches the phone. Every test talks to a real HTTP
/// server on loopback, so the bytes on the wire are what is checked.
@Suite(.serialized) struct MobileDictationTranscriberTests {
    private let clip = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    @Test func aClipIsPostedAsTheMultipartFormTheServerExpects() async throws {
        // Arrange
        let server = try await CannedHTTPServer(json: #"{"text":"  Echo hello from the phone. \n"}"#)
        defer { server.stop() }
        let target = MobileDictationTranscriber.Server(baseURL: server.url(path: "/v1"), model: "whisper-1")

        // Act
        let text = try await MobileDictationTranscriber().transcribe(clip, format: "m4a", server: target)

        // Assert
        #expect(text == "Echo hello from the phone.")
        let request = try #require(server.requests.first)
        #expect(server.requests.count == 1)
        #expect(request.method == "POST")
        #expect(request.path == "/v1/audio/transcriptions")
        let contentType = try #require(request.headers["content-type"])
        let boundary = try #require(contentType.components(separatedBy: "boundary=").last)
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let parts = try MultipartParts(body: request.body, boundary: boundary)
        #expect(parts.names == ["model", "response_format", "file"])
        #expect(parts["model"]?.text == "whisper-1")
        #expect(parts["response_format"]?.text == "json")
        let file = try #require(parts["file"])
        #expect(file.fileName == "dictation.m4a")
        #expect(file.contentType == "audio/mp4")
        #expect(file.data == clip, "the audio must reach the server byte for byte")
    }

    @Test func aTrailingSlashOnTheServerURLDoesNotChangeThePath() async throws {
        let server = try await CannedHTTPServer(json: #"{"text":"ok"}"#)
        defer { server.stop() }
        let target = MobileDictationTranscriber.Server(baseURL: server.url(path: "/v1/"), model: "whisper-1")

        _ = try await MobileDictationTranscriber().transcribe(clip, format: "wav", server: target)

        #expect(server.requests.first?.path == "/v1/audio/transcriptions")
    }

    @Test func anHTTPErrorCarriesTheServersOwnMessage() async throws {
        let server = try await CannedHTTPServer(status: 500, json: #"{"error":{"message":"model whisper-9 is not loaded"}}"#)
        defer { server.stop() }
        let target = MobileDictationTranscriber.Server(baseURL: server.url(path: "/v1"), model: "whisper-9")

        let failure = await failure { try await MobileDictationTranscriber().transcribe(clip, format: "m4a", server: target) }

        #expect(failure == .httpStatus(500, detail: "model whisper-9 is not loaded"))
        let rpc = MobileDictationTranscriber.rpcError(try #require(failure))
        #expect(rpc.code == "dictation_http_error")
        #expect(rpc.message.contains("HTTP 500") && rpc.message.contains("not loaded"))
    }

    @Test func anAnswerWithoutTextIsMalformed() async throws {
        for body in [#"{"transcript":"hi"}"#, "not json", #"{"text":42}"#] {
            let server = try await CannedHTTPServer(json: body)
            defer { server.stop() }
            let target = MobileDictationTranscriber.Server(baseURL: server.url(path: "/v1"), model: "whisper-1")

            let failure = await failure { try await MobileDictationTranscriber().transcribe(clip, format: "m4a", server: target) }

            #expect(failure == .malformedResponse, "\(body)")
        }
    }

    @Test func aServerThatIsNotListeningIsUnreachable() async throws {
        // Arrange: bind, note the port, then close it again.
        let server = try await CannedHTTPServer(json: "{}")
        let url = server.url(path: "/v1")
        server.stop()
        try await Task.sleep(for: .milliseconds(100))

        // Act
        let failure = await failure {
            try await MobileDictationTranscriber().transcribe(clip, format: "m4a", server: .init(baseURL: url, model: "whisper-1"))
        }

        // Assert
        guard case .unreachable = failure else {
            Issue.record("expected unreachable, got \(String(describing: failure))")
            return
        }
        #expect(MobileDictationTranscriber.rpcError(try #require(failure)).code == "dictation_unreachable")
    }

    @Test func aServerThatNeverAnswersTimesOut() async throws {
        let server = try await CannedHTTPServer(json: #"{"text":"late"}"#, delay: 5)
        defer { server.stop() }
        var transcriber = MobileDictationTranscriber()
        transcriber.timeout = 0.5

        let failure = await failure {
            try await transcriber.transcribe(clip, format: "m4a", server: .init(baseURL: server.url(path: "/v1"), model: "whisper-1"))
        }

        #expect(failure == .timedOut)
        #expect(MobileDictationTranscriber.rpcError(.timedOut).code == "dictation_timeout")
    }

    @Test func clipsThatCannotBeSentAreRefusedWithoutARequest() async throws {
        // Arrange
        let server = try await CannedHTTPServer(json: #"{"text":"no"}"#)
        defer { server.stop() }
        let target = MobileDictationTranscriber.Server(baseURL: server.url(path: "/v1"), model: "whisper-1")
        let oversized = Data(count: MobileDictationTranscriber.maximumAudioByteCount + 1)
        let transcriber = MobileDictationTranscriber()

        // Act
        let tooLarge = await failure { try await transcriber.transcribe(oversized, format: "m4a", server: target) }
        let empty = await failure { try await transcriber.transcribe(Data(), format: "m4a", server: target) }
        let unsupported = await failure { try await transcriber.transcribe(clip, format: "mp3", server: target) }
        let unset = await failure { try await transcriber.transcribe(clip, format: "m4a", server: nil) }

        // Assert
        #expect(tooLarge == .tooLarge(byteCount: oversized.count))
        #expect(empty == .emptyAudio)
        #expect(unsupported == .unsupportedFormat("mp3"))
        #expect(unset == .notConfigured)
        #expect(server.requests.isEmpty, "nothing may be sent for a clip that is refused")
    }

    @Test func onlyAnHTTPURLWithAHostConfiguresAServer() throws {
        // Arrange
        let suite = "MobileDictationTranscriberTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let mobile = SettingCatalog().mobile

        // Act / Assert
        for refused in ["", "   ", "127.0.0.1:9477/v1", "ftp://127.0.0.1/v1", "http://", "file:///tmp/x"] {
            mobile.dictationServerURL.set(refused, in: defaults)
            #expect(MobileDictationTranscriber.server(defaults: defaults) == nil, "\(refused)")
        }
        mobile.dictationServerURL.set("  http://127.0.0.1:9477/v1 ", in: defaults)
        #expect(MobileDictationTranscriber.server(defaults: defaults)?.baseURL.absoluteString == "http://127.0.0.1:9477/v1")
        #expect(MobileDictationTranscriber.server(defaults: defaults)?.model == "whisper-1", "the default model")
        mobile.dictationModel.set("  ", in: defaults)
        #expect(MobileDictationTranscriber.server(defaults: defaults)?.model == "whisper-1", "a blank model falls back to whisper-1")
        mobile.dictationModel.set("fluid_parakeet-v3", in: defaults)
        #expect(MobileDictationTranscriber.server(defaults: defaults)?.model == "fluid_parakeet-v3")
    }

    @Test func theRPCAnswersWithTheTextAndRefusesBadParams() async throws {
        // Arrange
        let server = try await CannedHTTPServer(json: #"{"text":"ls -la"}"#)
        defer { server.stop() }
        let target = MobileDictationTranscriber.Server(baseURL: server.url(path: "/v1"), model: "whisper-1")
        let transcriber = MobileDictationTranscriber()

        // Act
        let ok = await transcriber.handle(params: ["format": "m4a", "audio": clip.base64EncodedString()], server: target)
        let notBase64 = await transcriber.handle(params: ["format": "m4a", "audio": "%%%"], server: target)
        let noFormat = await transcriber.handle(params: ["audio": clip.base64EncodedString()], server: target)
        let unset = await transcriber.handle(params: ["format": "m4a", "audio": clip.base64EncodedString()], server: nil)

        // Assert
        guard case let .ok(payload) = ok, let object = payload as? [String: Any] else {
            Issue.record("expected ok, got \(ok)")
            return
        }
        #expect(object["text"] as? String == "ls -la")
        #expect(object["model"] as? String == "whisper-1")
        #expect(Self.code(notBase64) == "invalid_params")
        #expect(Self.code(noFormat) == "invalid_params")
        #expect(Self.code(unset) == "dictation_not_configured")
        #expect(server.requests.count == 1, "only the valid request reaches the server")
    }

    @Test func dictationNeedsAnAuthenticatedPairedPhone() {
        #expect(MobileHostService.requiresAuthorization(method: MobileDictationTranscriber.method))
    }

    @Test func thePairedPhoneLearnsTheModelOnlyWhileAServerIsSet() throws {
        // Arrange
        let suite = "MobileDictationTranscriberTests.status.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Act
        let unset = MobileHostService.identityStatusPayload(routesPayload: [], macDeviceID: "mac", defaults: defaults)
        SettingCatalog().mobile.dictationServerURL.set("http://127.0.0.1:9477/v1", in: defaults)
        let set = MobileHostService.identityStatusPayload(routesPayload: [], macDeviceID: "mac", defaults: defaults)

        // Assert
        #expect(unset["dictation"] == nil)
        #expect((set["dictation"] as? [String: Any])?["model"] as? String == "whisper-1")
        #expect((set["dictation"] as? [String: Any])?["url"] == nil, "the phone never learns where the server is")
    }

    @Test func theModelListIsReadFromTheServer() async throws {
        let server = try await CannedHTTPServer(json: #"{"object":"list","data":[{"id":"whisper-1","object":"model"},{"id":"fluid_parakeet-v3","object":"model"}]}"#)
        defer { server.stop() }

        let models = try await MobileDictationTranscriber().models(at: server.url(path: "/v1"))

        #expect(models == ["whisper-1", "fluid_parakeet-v3"])
        #expect(server.requests.first?.method == "GET")
        #expect(server.requests.first?.path == "/v1/models")
    }

    // MARK: Helpers

    private func failure(_ body: () async throws -> some Any) async -> MobileDictationTranscriber.Failure? {
        do {
            _ = try await body()
            return nil
        } catch let failure as MobileDictationTranscriber.Failure {
            return failure
        } catch {
            Issue.record("expected a MobileDictationTranscriber.Failure, got \(error)")
            return nil
        }
    }

    private static func code(_ result: MobileHostRPCResult) -> String? {
        if case let .failure(error) = result { return error.code }
        return nil
    }
}

/// A one-shot-per-connection HTTP/1.1 server on 127.0.0.1 that records each
/// request and answers every one with the same canned JSON.
final class CannedHTTPServer: @unchecked Sendable {
    struct Request {
        var method: String
        var path: String
        /// Lowercased header names.
        var headers: [String: String]
        var body: Data
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "cmux-main10-canned-http")
    private let lock = NSLock()
    private var recorded: [Request] = []
    private let status: Int
    private let responseBody: Data
    private let delay: TimeInterval
    let port: UInt16

    var requests: [Request] { lock.withLock { recorded } }

    init(status: Int = 200, json: String, delay: TimeInterval = 0) async throws {
        self.status = status
        self.responseBody = Data(json.utf8)
        self.delay = delay
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let ready = ReadyLatch()
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.resume(true)
            case .failed, .cancelled: ready.resume(false)
            default: break
            }
        }
        // Nobody knows the port until `init` returns, so no request can arrive
        // before `owner` is set.
        let owner = Owner()
        listener.newConnectionHandler = { connection in
            connection.start(queue: DispatchQueue(label: "cmux-main10-canned-http-connection"))
            Self.receive(on: connection, buffer: Data(), server: { owner.server })
        }
        listener.start(queue: queue)
        guard await ready.wait(), let port = listener.port?.rawValue else {
            throw URLError(.cannotConnectToHost)
        }
        self.port = port
        owner.server = self
    }

    private final class Owner: @unchecked Sendable {
        weak var server: CannedHTTPServer?
    }

    func url(path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    func stop() {
        listener.cancel()
    }

    private static func receive(on connection: NWConnection, buffer: Data, server: @escaping @Sendable () -> CannedHTTPServer?) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                server()?.answer(request, on: connection)
            } else if error == nil, !isComplete {
                receive(on: connection, buffer: buffer, server: server)
            } else {
                connection.cancel()
            }
        }
    }

    private func answer(_ request: Request, on connection: NWConnection) {
        lock.withLock { recorded.append(request) }
        let head = "HTTP/1.1 \(status) Canned\r\nContent-Type: application/json\r\nContent-Length: \(responseBody.count)\r\nConnection: close\r\n\r\n"
        let response = Data(head.utf8) + responseBody
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    /// The request once its headers and `Content-Length` body have all arrived.
    private static func parse(_ data: Data) -> Request? {
        guard let headerEnd = data.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<headerEnd.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let requestLine = (lines.first ?? "").split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = data[headerEnd.upperBound...]
        guard body.count >= length else { return nil }
        return Request(method: String(requestLine[0]), path: String(requestLine[1]), headers: headers, body: Data(body.prefix(length)))
    }
}

/// Resumes one waiter with the first value it is given.
private final class ReadyLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Bool, Never>?
    private var value: Bool?

    func resume(_ result: Bool) {
        let waiter: CheckedContinuation<Bool, Never>? = lock.withLock {
            guard value == nil else { return nil }
            value = result
            defer { continuation = nil }
            return continuation
        }
        waiter?.resume(returning: result)
    }

    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            let ready: Bool? = lock.withLock {
                if let value { return value }
                self.continuation = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
    }
}

/// The parts of a `multipart/form-data` body, in order.
struct MultipartParts {
    struct Part {
        var name: String
        var fileName: String?
        var contentType: String?
        var data: Data
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    var parts: [Part]
    var names: [String] { parts.map(\.name) }
    subscript(name: String) -> Part? { parts.first { $0.name == name } }

    init(body: Data, boundary: String) throws {
        let delimiter = Data("--\(boundary)".utf8)
        var parts: [Part] = []
        var cursor = body.startIndex
        guard let first = body.firstRange(of: delimiter, in: cursor..<body.endIndex) else { throw URLError(.cannotParseResponse) }
        cursor = first.upperBound
        while body[cursor...].starts(with: Data("\r\n".utf8)) {
            let partStart = cursor + 2
            guard let next = body.firstRange(of: delimiter, in: partStart..<body.endIndex),
                  let headerEnd = body.firstRange(of: Data("\r\n\r\n".utf8), in: partStart..<next.lowerBound) else {
                throw URLError(.cannotParseResponse)
            }
            let headerText = String(decoding: body[partStart..<headerEnd.lowerBound], as: UTF8.self)
            // The part's content ends with the CRLF that precedes the next delimiter.
            let content = body[headerEnd.upperBound..<(next.lowerBound - 2)]
            parts.append(Part(
                name: Self.attribute("name", in: headerText) ?? "",
                fileName: Self.attribute("filename", in: headerText),
                contentType: headerText.components(separatedBy: "\r\n")
                    .first { $0.lowercased().hasPrefix("content-type:") }
                    .map { String($0.dropFirst("content-type:".count)).trimmingCharacters(in: .whitespaces) },
                data: Data(content)
            ))
            cursor = next.upperBound
        }
        guard body[cursor...].starts(with: Data("--\r\n".utf8)) else { throw URLError(.cannotParseResponse) }
        self.parts = parts
    }

    private static func attribute(_ name: String, in header: String) -> String? {
        guard let range = header.range(of: "\(name)=\"") else { return nil }
        let rest = header[range.upperBound...]
        return rest.firstIndex(of: "\"").map { String(rest[..<$0]) }
    }
}

/// Dictation through the Mac against the real transcription server this Mac
/// runs (ectoboy, an OpenAI-compatible API on 127.0.0.1:9477). Hard-fails when
/// the server is not running: start it to run this test.
@Suite struct MobileDictationLiveServerTests {
    private static let serverURL = URL(string: "http://127.0.0.1:9477/v1")!

    @Test func theMacsTranscriptionServerTurnsASpokenClipIntoText() async throws {
        // Arrange
        let transcriber = MobileDictationTranscriber()
        let models: [String]
        do {
            models = try await transcriber.models(at: Self.serverURL)
        } catch {
            Issue.record("ectoboy not running on 127.0.0.1:9477 (\(error)). Start it to run this live test.")
            return
        }
        #expect(models.contains("whisper-1"), "\(models)")
        let clip = try Self.spokenClip("Echo hello from the phone")

        // Act
        let text = try await transcriber.transcribe(clip, format: "m4a", server: .init(baseURL: Self.serverURL, model: "whisper-1"))

        // Assert
        #expect(text.lowercased().contains("hello"), "\(text)")
        #expect(text.lowercased().contains("phone"), "\(text)")
    }

    /// `phrase` spoken by the system voice, as 16 kHz mono AAC in an `.m4a`:
    /// the format the phone's recorder produces.
    private static func spokenClip(_ phrase: String) throws -> Data {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-main10-dictation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let aiff = directory.appendingPathComponent("phrase.aiff")
        let m4a = directory.appendingPathComponent("phrase.m4a")
        try run("/usr/bin/say", ["-o", aiff.path, phrase])
        try run("/usr/bin/afconvert", ["-f", "m4af", "-d", "aac@16000", "-c", "1", aiff.path, m4a.path])
        return try Data(contentsOf: m4a)
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: "\(executable) exited \(process.terminationStatus)"])
        }
    }
}
