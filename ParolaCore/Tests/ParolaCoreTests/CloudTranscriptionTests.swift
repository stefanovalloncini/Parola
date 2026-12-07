import Clocks
import Foundation
import Testing
@testable import ParolaCore
import ParolaTestSupport

/// Answers each request from a script and keeps what was sent; nothing here reaches the network.
actor ScriptedCloudTransport: CloudHTTPTransport {
    enum Reply: Sendable {
        case answer(String)
        case status(Int, String)
        case offline(URLError.Code)
        case hang
    }

    private var replies: [Reply]
    private(set) var sent: [(request: URLRequest, body: Data)] = []

    init(_ replies: [Reply]) {
        self.replies = replies
    }

    func send(_ request: URLRequest, body: Data) async throws -> (Data, HTTPURLResponse) {
        sent.append((request, body))
        let reply = replies.isEmpty ? .status(500, "") : replies.removeFirst()
        switch reply {
        case .answer(let json):
            return (Data(json.utf8), Self.response(request, status: 200))
        case .status(let status, let body):
            return (Data(body.utf8), Self.response(request, status: status))
        case .offline(let code):
            throw URLError(code)
        case .hang:
            try await Task.sleep(for: .seconds(600))
            throw CancellationError()
        }
    }

    var count: Int { sent.count }

    private static func response(_ request: URLRequest, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
    }
}

private func testService(limit: Int = 25_000_000) -> CloudTranscriptionService {
    CloudTranscriptionService(
        provider: .openAI, name: "Work OpenAI", baseURL: URL(string: "https://api.openai.com/v1")!,
        model: "whisper-1", uploadLimitBytes: limit
    )
}

@Suite("Cloud transcription services")
struct CloudTranscriptionServiceTests {
    @Test("OpenAI and Groq offer transcription under the row's name; the others offer none")
    func offeredKinds() {
        let openAI = CloudTranscriptionService.offered(by: .openAI, named: "Work")
        #expect(openAI?.name == "Work")
        #expect(openAI?.baseURL.absoluteString == "https://api.openai.com/v1")
        #expect(openAI?.model == "whisper-1")
        #expect(openAI?.uploadLimitBytes == 25_000_000)
        let groq = CloudTranscriptionService.offered(by: .groq)
        #expect(groq?.name == "Groq")
        #expect(groq?.baseURL.absoluteString == "https://api.groq.com/openai/v1")
        #expect(groq?.model == "whisper-large-v3")
        #expect(CloudTranscriptionService.offered(by: .anthropic) == nil)
        #expect(CloudTranscriptionService.offered(by: .cerebras) == nil)
        #expect(CloudTranscriptionService.offered(by: .custom) == nil)
    }
}

@Suite("Cloud transcription request")
struct CloudTranscriptionRequestTests {
    private func client(key: String = "sk-test") -> CloudTranscriptionClient {
        CloudTranscriptionClient(service: testService(), apiKey: key, transport: ScriptedCloudTransport([]), clock: ImmediateClock())
    }

    @Test("a part goes to the transcriptions endpoint as a multipart upload, the key only in its header")
    func transcriptionRequest() throws {
        let audio = Data("AUDIO-BYTES".utf8)
        let asked = CloudTranscriptionClient.Asked(language: "it", prompt: "Parola, Valloncini", translates: false, wantsWords: true)
        let (request, body) = client().request(for: audio, named: "part-1.m4a", asked)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/audio/transcriptions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test")
        let contentType = try #require(request.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("name=\"model\"\r\n\r\nwhisper-1\r\n"))
        #expect(text.contains("name=\"response_format\"\r\n\r\nverbose_json\r\n"))
        #expect(text.contains("name=\"timestamp_granularities[]\"\r\n\r\nsegment\r\n"))
        #expect(text.contains("name=\"timestamp_granularities[]\"\r\n\r\nword\r\n"))
        #expect(text.contains("name=\"language\"\r\n\r\nit\r\n"))
        #expect(text.contains("name=\"prompt\"\r\n\r\nParola, Valloncini\r\n"))
        #expect(text.contains("filename=\"part-1.m4a\"\r\nContent-Type: audio/mp4\r\n\r\nAUDIO-BYTES\r\n"))
        #expect(!text.contains("sk-test"))
    }

    @Test("translating goes to the translations endpoint with no language and no word timings")
    func translationRequest() {
        let asked = CloudTranscriptionClient.Asked(language: "it", prompt: nil, translates: true, wantsWords: true)
        let (request, body) = client().request(for: Data(), named: "part-1.m4a", asked)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/audio/translations")
        let text = String(decoding: body, as: UTF8.self)
        #expect(!text.contains("name=\"language\""))
        #expect(!text.contains("name=\"prompt\""))
        #expect(!text.contains("timestamp_granularities"))
        #expect(text.contains("name=\"response_format\"\r\n\r\nverbose_json\r\n"))
    }
}

@Suite("Cloud transcription answer")
struct CloudTranscriptionAnswerTests {
    @Test("segments keep their times, words land in the segment they fall in, the language comes back as a code")
    func verboseAnswer() throws {
        let json = """
        {"language":"english","duration":4.2,"text":"Hello there. Second line.",
         "segments":[{"id":0,"start":0.0,"end":1.5,"text":" Hello there."},{"id":1,"start":1.6,"end":4.0,"text":" Second line."}],
         "words":[{"word":"Hello","start":0.0,"end":0.5},{"word":"there.","start":0.6,"end":1.4},
                  {"word":"Second","start":1.7,"end":2.2},{"word":"line.","start":2.3,"end":3.9}]}
        """
        let answer = try #require(CloudTranscriptionClient.answer(from: Data(json.utf8), partSeconds: 4.2))
        #expect(answer.language == "en")
        #expect(answer.segments.map(\.text) == ["Hello there.", "Second line."])
        #expect(answer.segments.map(\.start) == [0.0, 1.6])
        #expect(answer.segments[0].words?.map(\.word) == ["Hello", "there."])
        #expect(answer.segments[1].words?.map(\.word) == ["Second", "line."])
        #expect(answer.segments[1].words?.first?.id == "1-0")
    }

    @Test("an answer with text but no segments becomes one segment over the part")
    func textOnlyAnswer() throws {
        let answer = try #require(CloudTranscriptionClient.answer(from: Data(#"{"text":" Just this."}"#.utf8), partSeconds: 3))
        #expect(answer.segments.count == 1)
        #expect(answer.segments.first?.text == "Just this.")
        #expect(answer.segments.first?.end == 3)
        #expect(answer.language == nil)
    }

    @Test("an answer in no shape Parola reads is nil")
    func unreadableAnswer() {
        #expect(CloudTranscriptionClient.answer(from: Data("<html>".utf8), partSeconds: 3) == nil)
        #expect(CloudTranscriptionClient.answer(from: Data(#"{"error":{"message":"x"}}"#.utf8), partSeconds: 3) == nil)
    }
}

@Suite("Cloud audio parts")
struct CloudAudioPartsTests {
    @Test("audio that fits in one part is not cut")
    func shortAudioIsNotCut() {
        let levels = [Float](repeating: -20, count: 100)
        #expect(CloudAudioParts.cuts(levels: levels, longestFrames: 100, searchFrames: 20).isEmpty)
    }

    @Test("each cut falls on the quietest stretch shortly before the part would be too long")
    func cutsAtThePause() {
        var levels = [Float](repeating: -20, count: 250)
        for frame in 85..<92 { levels[frame] = -70 }
        for frame in 175..<182 { levels[frame] = -70 }
        let cuts = CloudAudioParts.cuts(levels: levels, longestFrames: 100, searchFrames: 30)
        #expect(cuts.count == 2)
        #expect((85..<92).contains(cuts[0]))
        #expect((175..<182).contains(cuts[1]))
    }

    @Test("parts fit the service's limit, start where the audio was cut and hold encoded audio")
    func writesParts() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cloud-parts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try speechWithPause(at: folder.appendingPathComponent("source.wav"))
        let parts = try CloudAudioParts.write(source, longestSeconds: 4, searchSeconds: 0.8, uploadLimitBytes: 40_000, into: folder)
        #expect(parts.count == 2)
        #expect(parts[0].start == 0)
        #expect(parts[1].start > 3.5 && parts[1].start < 4.0)
        #expect(abs(parts[0].seconds + parts[1].seconds - 6) < 0.05)
        for part in parts {
            let size = try #require(try FileManager.default.attributesOfItem(atPath: part.url.path)[.size] as? Int)
            #expect(size > 0 && size <= 40_000)
            #expect(part.url.pathExtension == "m4a")
        }
    }
}

/// Six seconds of tone with half a second of silence from 3.5 s, at 16 kHz.
func speechWithPause(at url: URL) throws -> URL {
    let rate = 16_000.0
    var samples = TestAudio.sine(seconds: 6, hz: 330, amplitude: 0.4, sampleRate: rate)
    for index in Int(3.5 * rate)..<Int(4.0 * rate) { samples[index] = 0 }
    return try TestAudio.write(channels: [samples], sampleRate: rate, to: url)
}

@Suite("Cloud transcription run", .serialized)
struct CloudTranscriptionRunTests {
    private static let firstPart = """
    {"language":"english","segments":[{"start":0.0,"end":1.5,"text":" Hello there."}],
     "words":[{"word":"Hello","start":0.0,"end":0.5},{"word":"there.","start":0.6,"end":1.4}]}
    """
    private static let secondPart = """
    {"language":"english","segments":[{"start":0.5,"end":1.8,"text":" Second part."}]}
    """

    private func makeSession(
        _ transport: ScriptedCloudTransport
    ) async throws -> (session: TranscriptionSession, audio: URL, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cloud-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let audio = try speechWithPause(at: folder.appendingPathComponent("talk.wav"))
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: folder.appendingPathComponent("models")),
            registry: EngineRegistry(),
            managedConfiguration: ManagedConfiguration(plistOverride: [:]),
            observesMemoryPressure: false
        )
        await session.useCloudTransport(transport, clock: ImmediateClock())
        return (session, audio, folder)
    }

    private func waitUntil(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(120)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    private func options(key: String? = "sk-test", wordTimestamps: Bool = true) -> TranscriptionOptions {
        let keys = InMemoryAPIKeyStore(keys: key.map { [.openAI: $0] } ?? [:])
        return TranscriptionOptions(
            model: "openai_whisper-large-v3_turbo",
            wordTimestamps: wordTimestamps,
            cloud: CloudTranscriptionTarget(service: testService(limit: 30_000), keys: keys)
        )
    }

    @Test("a file cut in two comes back as one transcript in file time, named for the service and its model")
    func stitchesParts() async throws {
        let transport = ScriptedCloudTransport([.answer(Self.firstPart), .answer(Self.secondPart)])
        let (session, audio, folder) = try await makeSession(transport)
        defer { try? FileManager.default.removeItem(at: folder) }

        let transcript = try await session.transcribe(source: FileAudioSource(url: audio), options: options())

        #expect(await transport.count == 2)
        #expect(transcript.modelName == "Work OpenAI · whisper-1")
        #expect(transcript.language == "en")
        #expect(transcript.languageDetection == .detected("en"))
        #expect(transcript.segments.map(\.text) == ["Hello there.", "Second part."])
        #expect(transcript.segments.map(\.id) == [0, 1])
        let second = try #require(transcript.segments.last)
        #expect(second.start > 4.0 && second.start < 4.5)
        #expect(transcript.segments.first?.words?.map(\.word) == ["Hello", "there."])
        let models = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("models").path)
        #expect(models.isEmpty, "nothing was downloaded for the run")
    }

    @Test("a failed part fails the run, names the service and sends nothing after it")
    func failedPartFailsTheRun() async throws {
        let transport = ScriptedCloudTransport([
            .status(500, #"{"error":{"message":"The server had an error"}}"#), .answer(Self.secondPart),
        ])
        let (session, audio, folder) = try await makeSession(transport)
        defer { try? FileManager.default.removeItem(at: folder) }

        let error = await #expect(throws: CloudTranscriptionError.self) {
            _ = try await session.transcribe(source: FileAudioSource(url: audio), options: options())
        }
        #expect(error == .rejected(service: "Work OpenAI", part: 1, of: 2, status: 500, message: "The server had an error"))
        #expect(error?.errorDescription?.hasPrefix("Work OpenAI couldn't transcribe part 1 of 2") == true)
        #expect(await transport.count == 1)
    }

    @Test("a dropped connection is tried once more, then the run fails as unreachable")
    func networkErrorRetriesOnce() async throws {
        let transport = ScriptedCloudTransport([.offline(.networkConnectionLost), .offline(.networkConnectionLost)])
        let (session, audio, folder) = try await makeSession(transport)
        defer { try? FileManager.default.removeItem(at: folder) }

        let error = await #expect(throws: CloudTranscriptionError.self) {
            _ = try await session.transcribe(source: FileAudioSource(url: audio), options: options())
        }
        #expect(error == .unreachable(service: "Work OpenAI", part: 1, of: 2))
        #expect(await transport.count == 2)
    }

    @Test("with no key the run fails before anything is sent")
    func missingKeySendsNothing() async throws {
        let transport = ScriptedCloudTransport([.answer(Self.firstPart)])
        let (session, audio, folder) = try await makeSession(transport)
        defer { try? FileManager.default.removeItem(at: folder) }

        let error = await #expect(throws: CloudTranscriptionError.self) {
            _ = try await session.transcribe(source: FileAudioSource(url: audio), options: options(key: nil))
        }
        #expect(error == .missingKey(service: "Work OpenAI"))
        #expect(await transport.count == 0)
    }

    @Test("a refused key fails the run without trying the other parts")
    func refusedKey() async throws {
        let transport = ScriptedCloudTransport([.status(401, #"{"error":{"message":"Incorrect API key provided: sk-te***"}}"#)])
        let (session, audio, folder) = try await makeSession(transport)
        defer { try? FileManager.default.removeItem(at: folder) }

        let error = await #expect(throws: CloudTranscriptionError.self) {
            _ = try await session.transcribe(source: FileAudioSource(url: audio), options: options())
        }
        #expect(error == .refusedKey(service: "Work OpenAI"))
        #expect(await transport.count == 1)
    }

    @Test("cancelling during a part stops the run and sends no further part")
    func cancelStops() async throws {
        let transport = ScriptedCloudTransport([.hang, .answer(Self.secondPart)])
        let (session, audio, folder) = try await makeSession(transport)
        defer { try? FileManager.default.removeItem(at: folder) }
        let opts = options()

        let run = Task { try await session.transcribe(source: FileAudioSource(url: audio), options: opts) }
        let started = await waitUntil { await transport.count == 1 }
        #expect(started)
        run.cancel()
        let outcome = await run.result
        #expect(throws: CancellationError.self) { try outcome.get() }
        #expect(await transport.count == 1)
    }

    @Test("the log names the engine and the outcome, never the key, the words or the server's text")
    func logsStayClean() async throws {
        let transport = ScriptedCloudTransport([.answer(Self.firstPart), .status(503, #"{"error":{"message":"Hello there overloaded"}}"#)])
        let (session, audio, folder) = try await makeSession(transport)
        defer { try? FileManager.default.removeItem(at: folder) }
        let opts = options()

        let sink = CapturingDiagnosticsSink()
        await ParolaLog.withSink(sink) {
            _ = try? await session.transcribe(source: FileAudioSource(url: audio), options: opts)
        }
        let text = sink.records.map(\.formattedLine).joined(separator: "\n")
        #expect(text.contains("HTTP 503"))
        #expect(!text.contains("sk-test"))
        #expect(!text.contains("Hello"))
        #expect(!text.contains("overloaded"))
    }

    @Test("in a queue, a job the service fails is sent once and the job after it still goes")
    func queueGoesOnAfterAFailedJob() async throws {
        let transport = ScriptedCloudTransport([
            .status(500, #"{"error":{"message":"The server had an error"}}"#), .answer(Self.firstPart), .answer(Self.secondPart),
        ])
        let (session, audio, folder) = try await makeSession(transport)
        defer { try? FileManager.default.removeItem(at: folder) }
        let jobs = [BatchJob(url: audio), BatchJob(url: audio)]

        var failed: [UUID] = []
        var failure: (any Error)?
        var completed: [UUID] = []
        for await event in await BatchQueue(session: session).process(jobs: jobs, options: options()) {
            switch event {
            case .failed(let id, _, let error):
                failed.append(id)
                failure = error
            case .completed(let id, _):
                completed.append(id)
            default:
                break
            }
        }

        #expect(failed == [jobs[0].id])
        #expect(failure as? CloudTranscriptionError == .rejected(service: "Work OpenAI", part: 1, of: 2, status: 500, message: "The server had an error"))
        #expect(completed == [jobs[1].id])
        #expect(await transport.count == 3)
    }

    @Test("a transcript made through a service names the service and its model")
    func transcriptModelName() {
        #expect(testService().transcriptModelName == "Work OpenAI · whisper-1")
    }

    @Test("a forbidden choice never reaches the service")
    func managedPolicyForbids() async throws {
        let transport = ScriptedCloudTransport([.answer(Self.firstPart)])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cloud-policy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = try speechWithPause(at: folder.appendingPathComponent("talk.wav"))
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: folder.appendingPathComponent("models")),
            registry: EngineRegistry(),
            managedConfiguration: ManagedConfiguration(plistOverride: ["disableCloudTranscription": true]),
            observesMemoryPressure: false
        )
        await session.useCloudTransport(transport, clock: ImmediateClock())

        await #expect(throws: ParolaError.self) {
            _ = try await session.transcribe(source: FileAudioSource(url: audio), options: options())
        }
        #expect(await transport.count == 0)
    }
}
