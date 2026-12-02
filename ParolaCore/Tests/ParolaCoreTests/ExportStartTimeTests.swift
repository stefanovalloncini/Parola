import Foundation
import Testing
@testable import ParolaCore

@Suite("Export start time")
struct ExportStartTimeTests {

    private func sample(timecode: Double? = nil) -> Transcript {
        var transcript = Transcript(
            segments: [
                TranscriptSegment(
                    id: 0, start: 0, end: 1.5, text: "Hello world.", speaker: "Ada",
                    words: [
                        WordTiming(id: "0-0", word: "Hello", start: 0, end: 0.5, probability: 1),
                        WordTiming(id: "0-1", word: "world.", start: 0.5, end: 1.5, probability: 1),
                    ]
                ),
                TranscriptSegment(id: 1, start: 61.25, end: 64, text: "Goodbye.", speaker: "Grace"),
            ],
            language: "en",
            modelName: "openai_whisper-tiny",
            sourceURL: URL(fileURLWithPath: "/tmp/x.mov"),
            durationSeconds: 64,
            chapters: [Chapter(title: "Close", start: 61.25)]
        )
        transcript.mediaTimecode = timecode
        return transcript
    }

    private func render(_ format: ExportFormat, timecode: Double? = nil, _ mutate: (inout ExportOptions) -> Void) throws -> String {
        var spec = ExportSpec.standard(for: format)
        mutate(&spec.options)
        return try Exporters.exporter(for: spec).renderText(sample(timecode: timecode))
    }

    @Test("an offset moves every cue of a subtitle file")
    func offsetMovesCues() throws {
        let srt = try render(.srt) { $0.startOffset = 3600 }

        #expect(srt.contains("01:00:00,000 --> 01:00:01,500"))
        #expect(srt.contains("01:01:01,250 --> 01:01:04,000"))
    }

    @Test("the media's timecode starts the times only when asked, and the offset adds to it")
    func mediaTimecodeIsOptIn() throws {
        let ignored = try render(.vtt, timecode: 36_000) { _ in }
        let asked = try render(.vtt, timecode: 36_000) { $0.startsAtMediaTimecode = true }
        let both = try render(.vtt, timecode: 36_000) {
            $0.startsAtMediaTimecode = true
            $0.startOffset = 2
        }
        let noTimecode = try render(.vtt) { $0.startsAtMediaTimecode = true }

        #expect(ignored.contains("00:00:00.000 --> 00:00:01.500"))
        #expect(asked.contains("10:00:00.000 --> 10:00:01.500"))
        #expect(both.contains("10:00:02.000 --> 10:00:03.500"))
        #expect(noTimecode.contains("00:00:00.000 --> 00:00:01.500"))
    }

    @Test("word timings and chapters move with the segments, and the length of the media does not")
    func everyTimeMoves() throws {
        var spec = ExportSpec.standard(for: .json)
        spec.options.startOffset = 10
        let moved = spec.prepared(sample())

        #expect(moved.segments.map(\.start) == [10, 71.25])
        #expect(moved.segments[0].words?.map(\.end) == [10.5, 11.5])
        #expect(moved.chapters?.map(\.start) == [71.25])
        #expect(moved.durationSeconds == 64)
    }

    @Test("timestamps in a text export read the moved time")
    func textTimestampsMove() throws {
        let txt = try render(.txt) {
            $0.timestamps = true
            $0.startOffset = 60
        }

        #expect(txt.contains("[00:01:00]"))
        #expect(txt.contains("[00:02:01]"))
    }

    @Test("formats without times, and the Final Cut project, take neither option")
    func timelessFormatsTakeNeither() {
        for format in [ExportFormat.docx, .pdf, .fcpxml] {
            #expect(!format.optionFields.contains(.startOffset))
            #expect(!format.optionFields.contains(.mediaTimecode))
            var options = ExportOptions()
            options.startOffset = 5
            options.startsAtMediaTimecode = true
            let masked = options.masked(to: format)
            #expect(masked.startOffset == 0)
            #expect(!masked.startsAtMediaTimecode)
        }
        for format in [ExportFormat.txt, .md, .html, .srt, .vtt, .lrc, .json, .jsonl, .csv, .tsv] {
            #expect(format.optionFields.contains(.startOffset))
            #expect(format.optionFields.contains(.mediaTimecode))
        }
    }

    @Test("both options are saved, and a preset saved before them reads as no shift")
    func optionsRoundTrip() throws {
        var options = ExportOptions()
        options.startOffset = 12.5
        options.startsAtMediaTimecode = true

        let decoded = try JSONDecoder().decode(ExportOptions.self, from: JSONEncoder().encode(options))
        let older = try JSONDecoder().decode(ExportOptions.self, from: Data(#"{"timestamps":true}"#.utf8))

        #expect(decoded == options)
        #expect(older.startOffset == 0)
        #expect(!older.startsAtMediaTimecode)
    }

    @Test("a transcript keeps its media timecode through a save, and one saved before it has none")
    func transcriptKeepsTheTimecode() throws {
        let decoded = try JSONDecoder().decode(Transcript.self, from: JSONEncoder().encode(sample(timecode: 3600)))
        let older = try JSONDecoder().decode(
            Transcript.self, from: Data(#"{"segments":[],"language":"en","modelName":"m"}"#.utf8)
        )

        #expect(decoded.mediaTimecode == 3600)
        #expect(older.mediaTimecode == nil)
    }
}
