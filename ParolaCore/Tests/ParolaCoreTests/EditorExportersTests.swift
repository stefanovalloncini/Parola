import Foundation
import Testing
@testable import ParolaCore

@Suite("DOTE and Avid caption exports")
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

    private func avid(_ mutate: (inout ExportOptions) -> Void = { _ in }) throws -> String {
        var spec = ExportSpec.standard(for: .avid)
        mutate(&spec.options)
        return try Exporters.exporter(for: spec).renderText(sample())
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

    @Test("an Avid caption file has its header, its markers and a timecode pair per caption")
    func avidShape() throws {
        let text = try avid { $0.frameRate = 25 }

        #expect(text == """
        @ This file written with the Avid Caption plugin, version 1

        <begin subtitles>
        00:00:00:00 00:00:01:08
        Hello there.

        00:00:01:08 00:01:01:01
        A long answer.

        <end subtitles>

        """)
    }

    @Test("a caption ends where the next one starts, so none overlap")
    func avidNoOverlap() throws {
        let text = try avid { $0.frameRate = 25 }

        #expect(text.contains("00:00:00:00 00:00:01:08\n"))
        #expect(!text.contains("00:00:01:12"))
    }

    @Test("frames count at the chosen rate, and 29.97 labels its frames like 30")
    func avidFrameRates() throws {
        let film = try avid { $0.frameRate = 24 }
        let ntsc = try avid { $0.frameRate = 29.97 }
        let thirty = try avid { $0.frameRate = 30 }

        #expect(film.contains("00:00:01:07 00:01:01:01"))
        #expect(ntsc.contains("00:00:01:09 00:01:01:01"))
        #expect(thirty == ntsc)
    }

    @Test("Avid captions take the speaker and the translation on request, like the other caption files")
    func avidSpeakersAndTranslation() throws {
        let text = try avid {
            $0.speakers = true
            $0.content = .both
        }

        #expect(text.contains("Ada: Hello there.\nCiao.\n"))
        #expect(text.contains("A long answer.\nUna lunga risposta.\n"))
    }

    @Test("the two formats keep their names, extensions and styles")
    func formatsAreListed() {
        #expect(ExportFormat(rawValue: "dote") == .dote)
        #expect(ExportFormat.dote.fileExtension == "dote")
        #expect(ExportFormat(rawValue: "avid") == .avid)
        #expect(ExportFormat.avid.fileExtension == "txt")
        #expect(ExportStyle.style(for: .dote) == .transcript)
        #expect(ExportStyle.style(for: .avid) == .subtitles)
        #expect(!ExportSpec.standard(for: .avid).options.speakers)
    }
}
