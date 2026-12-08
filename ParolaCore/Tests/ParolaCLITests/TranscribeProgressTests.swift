import Foundation
import os
import Testing
import ParolaTestSupport
@testable import ParolaCore
@testable import parola

@Suite("transcribe progress on stderr")
struct TranscribeProgressTests {
    private final class Written: Sendable {
        private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])
        func append(_ line: String) { lines.withLock { $0.append(line) } }
        var all: [String] { lines.withLock { $0 } }
        var joined: String { all.joined() }
    }

    private static func output(_ written: Written, terminal: Bool) -> ProgressOutput {
        ProgressOutput(isTerminal: terminal) { written.append($0) }
    }

    private static func tenths(_ label: String) -> [String] {
        stride(from: 0, through: 100, by: 10).map { "\(label) \($0)%\n" }
    }

    /// A ten-second file the mock engine decodes in half-second steps.
    private static func decodeTenSeconds(
        arguments: [String], bars: ProgressOutput, emitter: MCPProgressEmitter
    ) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cli-progress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = try TestAudio.tone(seconds: 10, hz: 220, amplitude: 0.3, at: folder.appendingPathComponent("talk.wav"))
        let mocks = MockTranscriberRegistry()
        await mocks.install(engineID: nil, response: MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 10, text: "Ten seconds of talk.")],
            progressSeconds: Array(stride(from: 0.5, through: 10, by: 0.5))
        ))
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: folder.appendingPathComponent("models")),
            registry: EngineRegistry(mocks: mocks),
            idleTimeout: 5
        )
        let command = try Transcribe.parse([clip.path, "-m", "openai_whisper-tiny"] + arguments)
        _ = try await command.decode(
            FileAudioSource(url: clip), options: TranscriptionOptions(model: "openai_whisper-tiny"), session: session,
            emitter: emitter, live: nil, bars: bars
        )
    }

    @Test("a log or a pipe gets a whole line at each 10 % of the decode")
    func linesWhenNotATerminal() async throws {
        let written = Written()
        try await Self.decodeTenSeconds(arguments: [], bars: Self.output(written, terminal: false), emitter: MCPProgressEmitter(enabled: false))
        #expect(written.all == Self.tenths("transcribing"))
    }

    @Test("a terminal gets one bar redrawn at each whole percent, ended by a newline")
    func barOnATerminal() {
        let written = Written()
        let progress = StageProgress(duration: 60, bars: Self.output(written, terminal: true), emitter: MCPProgressEmitter(enabled: false))
        progress.entered(.preparingAudio)
        progress.entered(.transcribing)
        for second in [0.0, 0.3, 15, 15.2, 30, 60] { progress.reached(second) }
        progress.entered(nil)
        #expect(written.all == [
            "\rtranscribing [····················] 0%",
            "\rtranscribing [█████···············] 25%",
            "\rtranscribing [██████████··········] 50%",
            "\rtranscribing [████████████████████] 100%",
            "\n",
        ])
    }

    @Test("each check after the decode gets its own bar, from zero")
    func checksGetBarsOfTheirOwn() {
        let written = Written()
        let progress = StageProgress(duration: 10, bars: Self.output(written, terminal: false), emitter: MCPProgressEmitter(enabled: false))
        progress.entered(.transcribing)
        progress.reached(10)
        progress.entered(.checkingLanguages)
        progress.reached(5)
        progress.entered(nil)
        #expect(written.all == ["transcribing 100%\n", "checking for other languages 50%\n"])
    }

    @Test("a file of unknown length shows no percentage at all")
    func nothingWithoutADuration() {
        let written = Written()
        let events = Written()
        let emitter = MCPProgressEmitter(enabled: true) { events.append(String(decoding: $0, as: UTF8.self)) }
        let progress = StageProgress(duration: nil, bars: Self.output(written, terminal: true), emitter: emitter)
        progress.entered(.transcribing)
        for second in [1.0, 5, 9] { progress.reached(second) }
        progress.entered(nil)
        #expect(written.all.isEmpty)
        #expect(events.all.isEmpty)
    }

    @Test("--mcp sends the decode's fraction on the transcribing events and draws no bar")
    func fractionUnderMCP() async throws {
        let written = Written()
        let events = Written()
        let emitter = MCPProgressEmitter(enabled: true) { events.append(String(decoding: $0, as: UTF8.self)) }
        try await Self.decodeTenSeconds(arguments: ["--mcp"], bars: Self.output(written, terminal: true), emitter: emitter)
        #expect(written.all.isEmpty)
        let decoded = try events.all.map { line -> [String: Any] in
            #expect(line.hasSuffix("\n") && !line.dropLast().contains("\n"))
            return try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
        let fractions = decoded.filter { $0["stage"] as? String == "transcribing" }.compactMap { $0["fraction"] as? Double }
        #expect(fractions.count == 20)
        #expect(fractions.first == 0.05)
        #expect(fractions.last == 1)
        #expect(fractions == fractions.sorted())
    }

    @Test("a download bar off a terminal prints a line at each 10 % and nothing twice")
    func downloadLines() {
        let written = Written()
        let bar = ProgressReporter(label: "downloading tiny", output: Self.output(written, terminal: false))
        for fraction in stride(from: 0.0, through: 1.0, by: 0.01) { bar.update(fraction) }
        bar.update(0.5)
        bar.finish()
        #expect(written.all == Self.tenths("downloading tiny"))
    }

    @Test("each file of a folder gets its own lines while it is decoded")
    func batchFilesGetLines() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("parola-cli-batch-progress-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let talks = root.appendingPathComponent("Talks", isDirectory: true)
        try FileManager.default.createDirectory(at: talks, withIntermediateDirectories: true)
        for name in ["a.wav", "b.wav"] {
            _ = try TestAudio.tone(seconds: 10, hz: 220, amplitude: 0.3, at: talks.appendingPathComponent(name))
        }
        let mocks = MockTranscriberRegistry()
        await mocks.install(engineID: nil, response: MockTranscriberResponse(
            segments: [TranscriptSegmentSeed(start: 0, end: 10, text: "Words from the folder.")],
            progressSeconds: [2.5, 5, 10]
        ))
        let session = TranscriptionSession(
            modelStore: ModelStore(modelsDirectory: root.appendingPathComponent("models")),
            registry: EngineRegistry(mocks: mocks),
            idleTimeout: 5
        )
        let written = Written()
        let command = try Transcribe.parse([talks.path, "-m", "openai_whisper-tiny", "--output-dir", root.appendingPathComponent("out").path])
        try await command.transcribeBatch(
            try command.batchFiles(), options: TranscriptionOptions(model: "openai_whisper-tiny"),
            queue: BatchQueue(session: session, features: .all), bars: Self.output(written, terminal: false)
        )
        let once = ["transcribing 20%\n", "transcribing 50%\n", "transcribing 100%\n"]
        #expect(written.all == once + once)
    }
}
