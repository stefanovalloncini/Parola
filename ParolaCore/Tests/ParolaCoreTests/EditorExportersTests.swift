import Foundation
import Testing
@testable import ParolaCore

@Suite("DOTE exports")
struct EditorExportersTests {

    private func sample() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1.48, text: "Hello there.", speaker: "Ada"),
                TranscriptSegment(id: 1, start: 1.2, end: 3, text: "  ", speaker: "Ada"),
                TranscriptSegment(id: 2, start: 1.3, end: 61.04, text: "A long answer.", speaker: nil),
            ],
            language: "en",
            modelName: "openai_whisper-tiny",
            translation: TranscriptTranslation(
                targetLanguage: "it", segments: [0: "Ciao.", 2: "Una lunga risposta."],
                createdAt: Date(timeIntervalSince1970: 0), provider: "test"
            )
        )
    }

    private struct Dote: Decodable, Equatable {
        struct Line: Decodable, Equatable {
            let startTime: String
            let endTime: String
            let speakerDesignation: String
            let text: String
        }

        let lines: [Line]
    }

    private func dote(_ mutate: (inout ExportOptions) -> Void = { _ in }) throws -> Dote {
        var spec = ExportSpec.standard(for: .dote)
        mutate(&spec.options)
        return try JSONDecoder().decode(Dote.self, from: Exporters.exporter(for: spec).render(sample()))
    }

    @Test("a DOTE file holds one line per spoken segment, timed to the millisecond, each with a speaker")
    func doteLines() throws {
        #expect(try dote() == Dote(lines: [
            .init(startTime: "00:00:00.000", endTime: "00:00:01.480", speakerDesignation: "Ada", text: "Hello there."),
            .init(startTime: "00:00:01.300", endTime: "00:01:01.040", speakerDesignation: "Speaker 1", text: "A long answer."),
        ]))
    }

    @Test("a DOTE line carries one text, so asking for both languages writes the translation")
    func doteTranslation() throws {
        let both = try dote { $0.content = .both }

        #expect(both.lines.map(\.text) == ["Ciao.", "Una lunga risposta."])
        #expect(!ExportFormat.dote.contentChoices.contains(.both))
    }

    @Test("the format keeps its name, extension and style")
    func formatsAreListed() {
        #expect(ExportFormat(rawValue: "dote") == .dote)
        #expect(ExportFormat.dote.fileExtension == "dote")
        #expect(ExportStyle.style(for: .dote) == .transcript)
    }
}
