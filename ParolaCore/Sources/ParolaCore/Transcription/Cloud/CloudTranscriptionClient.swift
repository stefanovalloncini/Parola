import Foundation
import WhisperKit

/// Sends one request and hands back the answer; the seam tests answer from a script.
protocol CloudHTTPTransport: Sendable {
    func send(_ request: URLRequest, body: Data) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionCloudTransport: CloudHTTPTransport {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 900
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    func send(_ request: URLRequest, body: Data) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await Self.session.upload(for: request, from: body)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// One part of a file sent to an OpenAI-compatible `audio/transcriptions` endpoint, and its answer read back.
struct CloudTranscriptionClient: Sendable {
    struct Asked: Sendable {
        var language: String?
        var prompt: String?
        var translates: Bool
        var wantsWords: Bool
    }

    /// Times are the part's own, from its first sample.
    struct Answer: Sendable, Equatable {
        var segments: [TranscriptSegment]
        var language: String?
    }

    let service: CloudTranscriptionService
    let apiKey: String
    let transport: any CloudHTTPTransport
    let clock: any Clock<Duration>

    static let retryDelay = Duration.seconds(2)

    func transcribe(_ part: URL, seconds: Double, _ asked: Asked, part index: Int, of count: Int) async throws -> Answer {
        let audio = try Data(contentsOf: part)
        let (request, body) = request(for: audio, named: part.lastPathComponent, asked)
        let (data, response) = try await sendRetryingOnce(request, body: body, part: index, of: count)
        let status = response.statusCode
        guard (200..<300).contains(status) else {
            ParolaLog.error(.models, "online transcription of part \(index) of \(count) failed with HTTP \(status)")
            if status == 401 || status == 403 { throw CloudTranscriptionError.refusedKey(service: service.name) }
            let message = ServerErrorBody.message(in: String(decoding: data, as: UTF8.self))
            throw CloudTranscriptionError.rejected(service: service.name, part: index, of: count, status: status, message: message)
        }
        guard let answer = Self.answer(from: data, partSeconds: seconds) else {
            ParolaLog.error(.models, "online transcription of part \(index) of \(count) came back unreadable")
            throw CloudTranscriptionError.unreadableAnswer(service: service.name, part: index, of: count)
        }
        return answer
    }

    /// A dropped connection gets one more try after a short wait; an answer from the server, whatever it says, is final.
    private func sendRetryingOnce(
        _ request: URLRequest, body: Data, part index: Int, of count: Int
    ) async throws -> (Data, HTTPURLResponse) {
        var attempt = 1
        while true {
            do {
                return try await transport.send(request, body: body)
            } catch {
                if isCancellation(error) || Task.isCancelled { throw CancellationError() }
                ParolaLog.notice(
                    .models, "online transcription of part \(index) of \(count) didn't get through",
                    [.attempt: .int(attempt), .error: .error(error)]
                )
                guard attempt == 1, error is URLError else {
                    throw CloudTranscriptionError.unreachable(service: service.name, part: index, of: count)
                }
                attempt += 1
                try await clock.sleep(for: Self.retryDelay)
            }
        }
    }

    func request(for audio: Data, named fileName: String, _ asked: Asked) -> (URLRequest, Data) {
        let path = asked.translates ? "audio/translations" : "audio/transcriptions"
        var request = URLRequest(url: service.baseURL.appending(path: path))
        request.httpMethod = "POST"
        let boundary = "parola-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        var form = MultipartForm(boundary: boundary)
        form.add("model", service.model)
        form.add("response_format", "verbose_json")
        if !asked.translates {
            form.add("timestamp_granularities[]", "segment")
            if asked.wantsWords { form.add("timestamp_granularities[]", "word") }
            if let language = asked.language { form.add("language", language) }
            if let prompt = asked.prompt, !prompt.isEmpty { form.add("prompt", prompt) }
        }
        form.addFile("file", named: fileName, type: "audio/mp4", data: audio)
        return (request, form.finished())
    }

    /// The segments of a `verbose_json` answer, or one segment over the part when the server sent only text; nil
    /// when it is neither.
    static func answer(from data: Data, partSeconds: Double) -> Answer? {
        struct Body: Decodable {
            struct Segment: Decodable {
                let start: Double
                let end: Double
                let text: String
            }
            struct Word: Decodable {
                let word: String
                let start: Double
                let end: Double
            }
            let language: String?
            let text: String?
            let segments: [Segment]?
            let words: [Word]?
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: data) else { return nil }
        let language = body.language.flatMap(languageCode)
        guard let raw = body.segments, !raw.isEmpty else {
            guard let text = body.text else { return nil }
            let spoken = SpokenText.normalized(text)
            let segments = spoken.isEmpty ? [] : [TranscriptSegment(id: 0, start: 0, end: partSeconds, text: spoken)]
            return Answer(segments: segments, language: language)
        }
        var segments = raw.enumerated().map { index, segment in
            TranscriptSegment(id: index, start: segment.start, end: segment.end, text: SpokenText.normalized(segment.text))
        }
        if let words = body.words, !words.isEmpty {
            var grouped = [[Body.Word]](repeating: [], count: segments.count)
            var index = 0
            for word in words {
                let middle = (word.start + word.end) / 2
                while index + 1 < segments.count, middle >= segments[index + 1].start { index += 1 }
                grouped[index].append(word)
            }
            for (position, list) in grouped.enumerated() where !list.isEmpty {
                let id = segments[position].id
                segments[position].words = list.enumerated().map { offset, word in
                    WordTiming(
                        id: "\(id)-\(offset)", word: word.word.trimmingCharacters(in: .whitespaces),
                        start: word.start, end: word.end, probability: 1
                    )
                }
            }
        }
        return Answer(segments: segments.filter { !$0.text.isEmpty }, language: language)
    }

    /// The answer names the language in English ("english"); Whisper's codes are what the transcript keeps.
    static func languageCode(_ name: String) -> String? {
        let lowered = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Constants.languages[lowered] ?? WhisperLanguages.code(for: lowered)
    }
}

private struct MultipartForm {
    let boundary: String
    private var body = Data()

    init(boundary: String) {
        self.boundary = boundary
    }

    mutating func add(_ name: String, _ value: String) {
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }

    mutating func addFile(_ name: String, named fileName: String, type: String, data: Data) {
        body.append(Data(
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\r\nContent-Type: \(type)\r\n\r\n".utf8
        ))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    func finished() -> Data {
        body + Data("--\(boundary)--\r\n".utf8)
    }
}
