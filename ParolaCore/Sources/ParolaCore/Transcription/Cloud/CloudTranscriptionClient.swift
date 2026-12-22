import Foundation
import NaturalLanguage
import os
import WhisperKit

/// Sends one request and hands back the answer; the seam tests answer from a script. A request the service can't have
/// had whole fails as ``CloudRequestNotReceived``.
protocol CloudHTTPTransport: Sendable {
    func send(_ request: URLRequest, body: Data) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionCloudTransport: CloudHTTPTransport {
    static let defaultSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 900
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    let session: URLSession

    init(session: URLSession = Self.defaultSession) {
        self.session = session
    }

    func send(_ request: URLRequest, body: Data) async throws -> (Data, HTTPURLResponse) {
        let redirects = SameHostRedirects()
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.upload(for: request, from: body, delegate: redirects)
        } catch let error as URLError where error.code != .timedOut && error.code != .cancelled && !redirects.sentWholeBody {
            throw CloudRequestNotReceived(cause: error)
        }
        if let refused = redirects.refused { throw refused }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// The connection failed before the whole request had gone out, so the service can't have worked on it.
struct CloudRequestNotReceived: Error {
    let cause: URLError
}

/// Follows a redirect only within the host the request went to, and never from https down to http, so a server can't pass what it was sent on to a place the person was never shown.
/// It also notes when the whole body has gone out.
final class SameHostRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    private let refusal = OSAllocatedUnfairLock<CloudRedirectRefused?>(initialState: nil)
    private let bodySent = OSAllocatedUnfairLock(initialState: false)

    var refused: CloudRedirectRefused? { refusal.withLock { $0 } }
    var sentWholeBody: Bool { bodySent.withLock { $0 } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        if totalBytesSent >= totalBytesExpectedToSend { bodySent.withLock { $0 = true } }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        let original = task.originalRequest?.url
        let from = original?.host()?.lowercased() ?? ""
        let to = request.url?.host()?.lowercased() ?? ""
        let downgrades = original?.scheme?.lowercased() == "https" && request.url?.scheme?.lowercased() == "http"
        guard from == to, !downgrades else {
            let named = from == to ? (from: "https://\(from)", to: "http://\(to)") : (from: from, to: to)
            refusal.withLock { $0 = CloudRedirectRefused(from: named.from, to: named.to) }
            return nil
        }
        return request
    }
}

/// A server answered an upload with a redirect to a host other than the one the audio was sent to.
struct CloudRedirectRefused: Error, Equatable {
    let from: String
    let to: String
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
    /// Nil sends no `Authorization` header, for a server that takes none.
    let apiKey: String?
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
            if status == 401 || status == 403 {
                throw apiKey == nil ? CloudTranscriptionError.missingKey(service: service.name) : .refusedKey(service: service.name)
            }
            let message = ServerErrorBody.message(in: String(decoding: data, as: UTF8.self))
            throw CloudTranscriptionError.rejected(service: service.name, part: index, of: count, status: status, message: message)
        }
        guard let answer = Self.answer(from: data, partSeconds: seconds, mimeType: response.mimeType) else {
            ParolaLog.error(.models, "online transcription of part \(index) of \(count) came back unreadable")
            throw CloudTranscriptionError.unreadableAnswer(service: service.name, part: index, of: count)
        }
        return answer
    }

    /// A request the service can't have had whole gets one more try after a short wait. After a timeout, or a connection
    /// lost once everything was sent, the service may be at work on it, and sending it again could be paid twice.
    private func sendRetryingOnce(
        _ request: URLRequest, body: Data, part index: Int, of count: Int
    ) async throws -> (Data, HTTPURLResponse) {
        var attempt = 1
        while true {
            do {
                return try await transport.send(request, body: body)
            } catch let refused as CloudRedirectRefused {
                ParolaLog.error(.models, "online transcription of part \(index) of \(count) was redirected to another host")
                throw CloudTranscriptionError.redirected(service: service.name, from: refused.from, to: refused.to)
            } catch {
                if isCancellation(error) || Task.isCancelled { throw CancellationError() }
                let notReceived = error as? CloudRequestNotReceived
                ParolaLog.notice(
                    .models, "online transcription of part \(index) of \(count) didn't get through",
                    [.attempt: .int(attempt), .error: .error(notReceived?.cause ?? error)]
                )
                if (error as? URLError)?.code == .timedOut { throw CloudTranscriptionError.timedOut(service: service.name) }
                guard attempt == 1, notReceived != nil else {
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
        if let apiKey { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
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

    /// The segments of a `verbose_json` answer in order and inside the part, with the words that came timed. A server
    /// that sent text without times (as JSON, or as a `text/plain` body) gets ``untimed(_:partSeconds:)``. Nil when the
    /// answer is neither.
    static func answer(from data: Data, partSeconds: Double, mimeType: String? = nil) -> Answer? {
        struct Body: Decodable {
            struct Segment: Decodable {
                let start: Double?
                let end: Double?
                let text: String?
            }
            struct Word: Decodable {
                let word: String?
                let start: Double?
                let end: Double?
            }
            let language: String?
            let text: String?
            let segments: [Segment]?
            let words: [Word]?
        }
        guard let body = try? JSONDecoder().decode(Body.self, from: data) else {
            guard mimeType?.lowercased() == "text/plain" else { return nil }
            return Answer(segments: untimed(String(decoding: data, as: UTF8.self), partSeconds: partSeconds), language: nil)
        }
        let language = body.language.flatMap(languageCode)
        let raw = body.segments ?? []
        let timed = raw.compactMap { segment -> (start: Double, end: Double, text: String)? in
            guard let start = segment.start, let end = segment.end else { return nil }
            let span = clamped(start, end, within: partSeconds)
            return (span.start, span.end, SpokenText.normalized(segment.text ?? ""))
        }
        guard !raw.isEmpty, timed.count == raw.count else {
            let texts = raw.compactMap(\.text)
            guard let text = body.text ?? (texts.isEmpty ? nil : texts.joined(separator: " ")) else { return nil }
            return Answer(segments: untimed(text, partSeconds: partSeconds), language: language)
        }
        var segments = timed.sorted { $0.start < $1.start }.enumerated().map { index, segment in
            TranscriptSegment(id: index, start: segment.start, end: segment.end, text: segment.text)
        }
        let words = (body.words ?? []).compactMap { word -> (word: String, start: Double, end: Double)? in
            guard let text = word.word, let start = word.start, let end = word.end else { return nil }
            let span = clamped(start, end, within: partSeconds)
            return (text, span.start, span.end)
        }.sorted { $0.start < $1.start }
        if !words.isEmpty, !segments.isEmpty {
            var grouped = [[(word: String, start: Double, end: Double)]](repeating: [], count: segments.count)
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

    private static func clamped(_ start: Double, _ end: Double, within length: Double) -> (start: Double, end: Double) {
        let from = min(max(start, 0), length)
        return (from, min(max(end, from), length))
    }

    /// Text that came back without times: a line per sentence (at most ``untimedLineWords`` words), each given its
    /// share of the part by length, its words timed the same way and marked estimated.
    static func untimed(_ text: String, partSeconds: Double) -> [TranscriptSegment] {
        let lines = untimedLines(SpokenText.normalized(text))
        let total = Double(lines.reduce(0) { $0 + $1.count })
        var segments: [TranscriptSegment] = []
        var cursor = 0.0
        for (index, line) in lines.enumerated() {
            let end = index == lines.count - 1 ? partSeconds : cursor + partSeconds * Double(line.count) / max(total, 1)
            segments.append(TranscriptSegment(
                id: index, start: cursor, end: end, text: line,
                words: WordRealign.sharedOut(line, from: cursor, to: end, segmentID: index)
            ))
            cursor = end
        }
        return segments
    }

    static let untimedLineWords = 30

    private static func untimedLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        let sentences = tokenizer.tokens(for: text.startIndex..<text.endIndex)
            .map { text[$0].trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return (sentences.isEmpty ? [text] : sentences).flatMap { sentence -> [String] in
            let words = sentence.split(whereSeparator: \.isWhitespace)
            guard words.count > untimedLineWords else { return [sentence] }
            return stride(from: 0, to: words.count, by: untimedLineWords).map {
                words[$0..<min($0 + untimedLineWords, words.count)].joined(separator: " ")
            }
        }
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
