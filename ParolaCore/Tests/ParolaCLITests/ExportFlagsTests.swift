import Foundation
import Testing
import ParolaTestSupport
@testable import ParolaCore
@testable import parola

@Suite("transcribe export flags")
struct ExportFlagsTests {
    private static let transcript = Transcript(
        segments: [
            TranscriptSegment(id: 0, start: 1, end: 2.5, text: "Good morning.", speaker: "Anna"),
            TranscriptSegment(id: 1, start: 3, end: 4.25, text: "Shall we start?", speaker: "Anna"),
            TranscriptSegment(id: 2, start: 5, end: 6, text: "Yes, go ahead.", speaker: "Marco"),
        ],
        language: "en",
        modelName: "openai_whisper-tiny"
    )

    private static func rendered(_ arguments: [String], of given: Transcript? = nil) throws -> String {
        let command = try Transcribe.parse(["clip.wav"] + arguments)
        let transcript = given ?? Self.transcript
        let spec = command.exportSpec(translated: transcript.translation != nil)
        return try Exporters.exporter(for: spec).renderText(transcript)
    }

    /// The message a parse is refused with, only when the command's own checks refuse it.
    private static func refusal(_ arguments: [String]) -> String? {
        do {
            _ = try Transcribe.parse(["clip.wav"] + arguments)
            return nil
        } catch {
            let message = Transcribe.message(for: error)
            return message.contains("Unknown option") || message.contains("Unexpected argument") ? nil : message
        }
    }

    @Test("no export flag writes what each format always wrote")
    func noFlagKeepsTheStandardExport() throws {
        for format in ExportFormat.allCases {
            let command = try Transcribe.parse(["clip.wav", "-f", format.rawValue])
            #expect(command.format == format)
            #expect(command.exportSpec(translated: false) == ExportSpec.standard(for: format))
        }
        #expect(try Transcribe.parse(["clip.wav"]).format == .txt)
    }

    @Test("--style picks its first format, and a --format of another style is refused")
    func styleChoosesTheFormat() throws {
        #expect(try Transcribe.parse(["clip.wav", "--style", "subtitles"]).format == .srt)
        #expect(try Transcribe.parse(["clip.wav", "--style", "segments"]).format == .json)
        #expect(try Transcribe.parse(["clip.wav", "--style", "segments", "-f", "csv"]).format == .csv)
        #expect(Self.refusal(["--style", "transcript", "-f", "srt"])?.contains("--style transcript") == true)
    }

    @Test("--timestamps, --end-timestamps and --milliseconds stamp each line; the last two turn timestamps on")
    func timestamps() throws {
        #expect(try Self.rendered(["--timestamps"]).hasPrefix("[00:00:01] Anna: Good morning.\n"))
        #expect(try Self.rendered(["--end-timestamps"]).hasPrefix("[00:00:01 → 00:00:02] Anna: Good morning.\n"))
        #expect(try Self.rendered(["--milliseconds"]).hasPrefix("[00:00:01.000] Anna: Good morning.\n"))
        #expect(try !Self.rendered(["-f", "html", "--no-timestamps"]).contains("00:00:01"))
        #expect(Self.refusal(["--no-timestamps", "--end-timestamps"])?.contains("--end-timestamps") == true)
    }

    @Test("--no-speaker-names leaves the names out, --speaker-names puts them in a subtitle cue")
    func speakerNames() throws {
        #expect(try Self.rendered(["--no-speaker-names"]).hasPrefix("Good morning.\n"))
        #expect(try Self.rendered(["-f", "srt"]).contains("Anna") == false)
        #expect(try Self.rendered(["-f", "srt", "--speaker-names"]).contains("Anna"))
    }

    @Test("--caption-length wraps subtitle cues, --html-theme colours the page, --grouping merges a speaker's lines")
    func formatOptions() throws {
        let long = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 6, text: "This sentence is long enough to need a second line in a short cue.")],
            language: "en", modelName: "openai_whisper-tiny"
        )
        let wrapped = try Exporters.exporter(for: Transcribe.parse(["clip.wav", "-f", "srt", "--caption-length", "short"])
            .exportSpec(translated: false)).renderText(long)
        let asIs = try Exporters.exporter(for: .srt).renderText(long)
        #expect(wrapped != asIs)
        #expect(try Self.rendered(["-f", "html", "--html-theme", "dark"]).contains(HtmlExportTheme.dark.background))
        #expect(try Self.rendered(["--grouping", "speaker-paragraphs"]) == "Anna: Good morning. Shall we start?\nMarco: Yes, go ahead.\n")
        #expect(try Self.rendered(["--grouping", "speakerParagraphs"]) == "Anna: Good morning. Shall we start?\nMarco: Yes, go ahead.\n")
    }

    @Test("--content picks the language of a translated transcript; without it both are written where they fit")
    func content() throws {
        var translated = Self.transcript
        translated.translation = TranscriptTranslation(
            targetLanguage: "it", segments: [0: "Buongiorno.", 1: "Cominciamo?", 2: "Sì, vai pure."],
            createdAt: Date(timeIntervalSince1970: 0), provider: "test"
        )
        #expect(try Self.rendered([], of: translated).hasPrefix("Anna: Good morning.\nBuongiorno.\n"))
        #expect(try Self.rendered(["--content", "translation"], of: translated).hasPrefix("Anna: Buongiorno.\n"))
        #expect(try Self.rendered(["--content", "original"], of: translated).hasPrefix("Anna: Good morning.\nAnna: Shall"))
    }

    @Test("--start-offset and --media-timecode move every time written and turn a text format's timestamps on; --frame-rate sets an avid file's")
    func timecodeOptions() throws {
        #expect(try Self.rendered(["--start-offset", "3600"]).hasPrefix("[01:00:01] Anna: Good morning.\n"))
        #expect(try Self.rendered(["--start-offset", "01:00:00"]).hasPrefix("[01:00:01] Anna: Good morning.\n"))
        var filmed = Self.transcript
        filmed.mediaTimecode = 7200
        #expect(try Self.rendered(["--media-timecode"], of: filmed).hasPrefix("[02:00:01] Anna: Good morning.\n"))
        let avid = try Transcribe.parse(["clip.wav", "-f", "avid", "--frame-rate", "25"])
        #expect(avid.exportSpec(translated: false).options.frameRate == 25)

        let refusals: [([String], String)] = [
            (["-f", "avid", "--frame-rate", "26"], "23.976"),
            (["-f", "srt", "--frame-rate", "25"], "avid"),
            (["--start-offset", "soon"], "hours:minutes:seconds"),
            (["--no-timestamps", "--start-offset", "5"], "--start-offset"),
            (["-f", "fcpxml", "--media-timecode"], "--media-timecode"),
        ]
        for (arguments, reason) in refusals {
            #expect(Self.refusal(arguments)?.contains(reason) == true, "\(arguments) was not refused for \(reason)")
        }
    }

    @Test("an option the format doesn't read is refused, naming the formats that do")
    func refusesWhatTheFormatIgnores() {
        let refusals: [([String], String)] = [
            (["-f", "srt", "--timestamps"], "--timestamps"),
            (["-f", "json", "--no-speaker-names"], "--no-speaker-names"),
            (["--caption-length", "short"], "srt"),
            (["-f", "md", "--html-theme", "dark"], "html"),
        ]
        for (arguments, reason) in refusals {
            #expect(Self.refusal(arguments)?.contains(reason) == true, "\(arguments) was not refused for \(reason)")
        }
    }
}
