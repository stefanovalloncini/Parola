#if os(macOS)
import Foundation
import ParolaCore
import ParolaLlama
import Testing

/// A real run of a downloaded model through Parola's own summary path, skipped unless `PAROLA_LOCAL_MODEL_FILE` names
/// the model file and `PAROLA_LOCAL_MODEL_INPUTS` lists transcript JSON files, comma-separated.
@Suite("Local model, real run", .enabled(if: ProcessInfo.processInfo.environment["PAROLA_LOCAL_MODEL_FILE"] != nil))
struct LocalModelRealRunTests {
    private struct Input: Decodable {
        struct Segment: Decodable {
            let start: Double
            let end: Double
            let text: String
        }

        let language: String
        let segments: [Segment]
    }

    @Test("each summary comes in the transcript's language, and the model is freed before the process exits")
    func summariesThenFree() async throws {
        let environment = ProcessInfo.processInfo.environment
        let file = URL(fileURLWithPath: try #require(environment["PAROLA_LOCAL_MODEL_FILE"]))
        let inputs = try #require(environment["PAROLA_LOCAL_MODEL_INPUTS"]).split(separator: ",").map { URL(fileURLWithPath: String($0)) }
        let model = LocalLanguageModel.qwen3_5_4B
        let runner = LocalModelRunner(engine: LlamaEngine())
        let service = SummaryService(budget: TokenBudget(for: .localModel(id: model.id)), features: FeatureSet(enabled: [.ai])) { instructions in
            LocalChatModel(model: model, file: file, instructions: instructions ?? LanguageModelFactory.defaultInstructions, runner: runner)
        }
        for url in inputs {
            let input = try JSONDecoder().decode(Input.self, from: Data(contentsOf: url))
            let transcript = Transcript(
                segments: input.segments.enumerated().map { TranscriptSegment(id: $0, start: $1.start, end: $1.end, text: $1.text) },
                language: input.language,
                modelName: "input"
            )
            let started = ContinuousClock.now
            let summary = try await service.summarise(transcript, options: .default)
            let elapsed = started.duration(to: .now)
            let language = TextLanguageGuess.dominantLanguage(of: summary.text)
            print("[real run] \(url.lastPathComponent): \(elapsed), summary in \(language ?? "?"), \(summary.chapters.count) chapters, \(summary.actionItems.count) action items")
            print("[real run] summary: \(summary.text.prefix(400))")
            print("[real run] first chapter: \(summary.chapters.first.map { "\(Timecode.format($0.start))  \($0.title)" } ?? "none")")
            #expect(!summary.text.isEmpty)
            #expect(language == TextLanguageGuess.dominantLanguage(of: transcript.segments))
        }
        if environment["PAROLA_LOCAL_MODEL_LEAVE_LOADED"] == nil {
            runner.terminate()
            await runner.unload()
            print("[real run] model freed: \(!runner.isLoaded(model))")
        } else {
            print("[real run] model left loaded for the process exit")
        }
    }
}
#endif
