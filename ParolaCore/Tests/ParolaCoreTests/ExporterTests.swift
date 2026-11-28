import Foundation
import PDFKit
import Testing
@testable import ParolaCore

@Suite("Exporters")
struct ExporterTests {
    private func sample() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0.0, end: 1.5, text: "Hello world."),
                TranscriptSegment(id: 1, start: 1.5, end: 4.0, text: " This is Parola."),
                TranscriptSegment(id: 2, start: 4.0, end: 7.25, text: " Goodbye."),
            ],
            language: "en",
            modelName: "openai_whisper-tiny",
            sourceURL: URL(fileURLWithPath: "/tmp/x.wav"),
            durationSeconds: 7.25
        )
    }

    @Test("txt joins segment lines and ends the last one with a newline")
    func txt() throws {
        let out = try TxtExporter().renderText(sample())
        #expect(out == "Hello world.\nThis is Parola.\nGoodbye.\n")
    }

    @Test("txt renders nothing at all when no segment survives")
    func txtEmptyTranscript() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "  ")],
            language: "en",
            modelName: "x"
        )
        #expect(try TxtExporter().render(transcript).isEmpty)
        #expect(try TxtExporter().render(Transcript(segments: [], language: "en", modelName: "x")).isEmpty)
    }

    @Test("txt prefixes each segment with its speaker label")
    func txtIncludesSpeakerLabels() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "Alice"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: " Hi there.", speaker: "Bob"),
                TranscriptSegment(id: 2, start: 2, end: 3, text: "Anything else?", speaker: "Alice"),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try TxtExporter().renderText(transcript)
        #expect(out == "Alice: Hello.\nBob: Hi there.\nAlice: Anything else?\n")
    }

    @Test("txt leaves unlabeled segments bare and labels the rest")
    func txtMixedSpeakerLabels() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Intro.", speaker: nil),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "Over to you.", speaker: "Alice"),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try TxtExporter().renderText(transcript)
        #expect(out == "Intro.\nAlice: Over to you.\n")
    }

    @Test("txt drops a segment whose text trims to empty")
    func txtDropsEmptySegment() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello."),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "   "),
                TranscriptSegment(id: 2, start: 2, end: 3, text: " \n "),
                TranscriptSegment(id: 3, start: 3, end: 4, text: "World."),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try TxtExporter().renderText(transcript)
        #expect(out == "Hello.\nWorld.\n")
    }

    @Test("txt with timestamps prefixes each line with its start time")
    func txtTimestamps() throws {
        let out = try TxtExporter(spec: .txt(timestamps: true)).renderText(sample())
        #expect(out == "[00:00:00] Hello world.\n[00:00:01] This is Parola.\n[00:00:04] Goodbye.\n")
    }

    @Test("txt with timestamps keeps speaker labels after the stamp")
    func txtTimestampsWithSpeakers() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "Alice"),
                TranscriptSegment(id: 1, start: 61, end: 62, text: "Hi.", speaker: nil),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try TxtExporter(spec: .txt(timestamps: true)).renderText(transcript)
        #expect(out == "[00:00:00] Alice: Hello.\n[00:01:01] Hi.\n")
    }

    @Test("the txt export ships without timestamps")
    func txtOptionsDefault() {
        #expect(ExportSpec.standard(for: .txt).options.timestamps == false)
        #expect(TxtExporter().spec == .standard(for: .txt))
    }

    @Test("srt has indexed blocks with comma-millisecond timestamps")
    func srt() throws {
        let out = try SrtExporter().renderText(sample())
        #expect(out.hasPrefix("1\n00:00:00,000 --> 00:00:01,500\nHello world.\n\n"))
        #expect(out.contains("2\n00:00:01,500 --> 00:00:04,000\nThis is Parola."))
        #expect(out.contains("3\n00:00:04,000 --> 00:00:07,250\nGoodbye."))
    }

    @Test("vtt starts with WEBVTT and uses period millis")
    func vtt() throws {
        let out = try VttExporter().renderText(sample())
        #expect(out.hasPrefix("WEBVTT\n\n"))
        #expect(out.contains("00:00:00.000 --> 00:00:01.500"))
        #expect(out.contains("00:00:04.000 --> 00:00:07.250"))
    }

    @Test("json decodes as a transcript, with the source reduced to its file name")
    func json() throws {
        let original = sample()
        let rendered = try JsonExporter().renderText(original)
        let decoded = try JSONDecoder().decode(Transcript.self, from: Data(rendered.utf8))
        var expected = original
        expected.sourceURL = URL(string: "x.wav")
        #expect(decoded == expected)
        #expect(!rendered.contains("/tmp/"))
    }

    @Test("json leaves out the chat, the run timing and the language guess, and keeps the summary")
    func jsonIsAnExportShape() throws {
        var original = sample()
        original.chatHistory = [ChatMessage(role: .user, text: "a private question")]
        original.transcriptionSeconds = 12
        original.languageDetection = .assumed("en")
        original.summary = Summary(text: "Three greetings.")

        let decoded = try JSONDecoder().decode(Transcript.self, from: JsonExporter().render(original))

        #expect(decoded.chatHistory == nil)
        #expect(decoded.transcriptionSeconds == nil)
        #expect(decoded.languageDetection == nil)
        #expect(decoded.summary?.text == "Three greetings.")
    }

    @Test("json keeps a link source as the link")
    func jsonKeepsALink() throws {
        var original = sample()
        original.sourceURL = URL(string: "https://www.youtube.com/watch?v=abc123")

        let decoded = try JSONDecoder().decode(Transcript.self, from: JsonExporter().render(original))

        #expect(decoded.sourceURL == original.sourceURL)
    }

    @Test("a link's exports are headed with its site, never the link's last path component", arguments: [
        ("https://www.youtube.com/watch?v=abc123", "YouTube"),
        ("https://vimeo.com/76979871", "vimeo.com"),
    ])
    func linkHeadingNamesTheSite(link: String, heading: String) throws {
        var original = sample()
        original.sourceURL = URL(string: link)

        #expect(Format.documentTitle(for: original) == heading)
        #expect(try MarkdownExporter().renderText(original).hasPrefix("# \(heading)\n"))
        #expect(try HtmlExporter().renderText(original).contains("<title>\(heading)</title>"))
        #expect(Format.documentTitle(for: sample()) == "x")
    }

    @Test("json leaves a blank segment out")
    func jsonDropsBlankSegments() throws {
        var original = sample()
        original.segments.insert(TranscriptSegment(id: 3, start: 1.5, end: 1.6, text: ""), at: 1)

        let rendered = try JsonExporter().renderText(original)

        let decoded = try JSONDecoder().decode(Transcript.self, from: Data(rendered.utf8))
        #expect(decoded.segments == sample().segments)
    }

    @Test("srt timestamp formatting")
    func srtTimestamp() {
        #expect(SrtExporter.srtTimestamp(0) == "00:00:00,000")
        #expect(SrtExporter.srtTimestamp(3661.25) == "01:01:01,250")
        #expect(SrtExporter.srtTimestamp(-1) == "00:00:00,000")
    }

    private func sampleWithSpeakers() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0.0, end: 1.5, text: "Hello world.", speaker: "Speaker 1"),
                TranscriptSegment(id: 1, start: 1.5, end: 4.0, text: " This is Parola.", speaker: "Speaker 2"),
            ],
            language: "en",
            modelName: "openai_whisper-tiny"
        )
    }

    @Test("markdown default: paragraphs only, no timestamps, no speakers")
    func markdownDefault() throws {
        let out = try MarkdownExporter().renderText(sample())
        #expect(out == "# x\n\nHello world.\n\nThis is Parola.\n\nGoodbye.\n")
    }

    @Test("markdown opens with an H1 title taken from the source filename")
    func markdownTitleFromSource() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")],
            language: "en",
            modelName: "x",
            sourceURL: URL(fileURLWithPath: "/tmp/Kennedy Inaugural.m4a")
        )
        let out = try MarkdownExporter().renderText(transcript)
        #expect(out.hasPrefix("# Kennedy Inaugural\n\n"))
    }

    @Test("markdown falls back to a generic H1 title without a source")
    func markdownTitleFallback() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")],
            language: "en",
            modelName: "x"
        )
        let out = try MarkdownExporter().renderText(transcript)
        #expect(out.hasPrefix("# Transcript\n\n"))
    }

    @Test("markdown with timestamps adds italic [HH:MM:SS] prefix")
    func markdownTimestamps() throws {
        let exporter = MarkdownExporter(spec: .md(timestamps: true))
        let out = try exporter.renderText(sample())
        #expect(out.contains("*[00:00:00]* Hello world."))
        #expect(out.contains("*[00:00:01]* This is Parola."))
        #expect(out.contains("*[00:00:04]* Goodbye."))
    }

    @Test("markdown with speakers adds bold prefix")
    func markdownSpeakers() throws {
        let out = try MarkdownExporter().renderText(sampleWithSpeakers())
        #expect(out.contains("**Speaker 1:** Hello world."))
        #expect(out.contains("**Speaker 2:** This is Parola."))
    }

    @Test("markdown with speakers + timestamps combines both prefixes")
    func markdownBoth() throws {
        let exporter = MarkdownExporter(spec: .md(timestamps: true))
        let out = try exporter.renderText(sampleWithSpeakers())
        #expect(out.contains("**Speaker 1** *[00:00:00]*: Hello world."))
        #expect(out.contains("**Speaker 2** *[00:00:01]*: This is Parola."))
    }

    @Test("markdown treats an empty-string speaker as no speaker")
    func markdownEmptySpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "")],
            language: "en",
            modelName: "x"
        )
        let plain = try MarkdownExporter().renderText(transcript)
        #expect(plain == "# Transcript\n\nHello.\n")
        #expect(plain.contains("**:**") == false)

        let timed = try MarkdownExporter(spec: .md(timestamps: true)).renderText(transcript)
        #expect(timed == "# Transcript\n\n*[00:00:00]* Hello.\n")
        #expect(timed.contains("****") == false)
    }

    @Test("markdown drops a segment whose body trims to empty")
    func markdownDropsEmptyBodySegment() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello."),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "   "),
                TranscriptSegment(id: 2, start: 2, end: 3, text: "World."),
            ],
            language: "en",
            modelName: "x"
        )
        #expect(try MarkdownExporter().renderText(transcript) == "# Transcript\n\nHello.\n\nWorld.\n")

        let withSpeaker = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "Speaker 1"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "  ", speaker: "Speaker 2"),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try MarkdownExporter().renderText(withSpeaker)
        #expect(out == "# Transcript\n\n**Speaker 1:** Hello.\n")
        #expect(out.contains("Speaker 2") == false)
    }

    @Test("md is a recognized ExportFormat with .md extension")
    func mdFormat() {
        #expect(ExportFormat.md.fileExtension == "md")
        #expect(Exporters.exporter(for: .md) is MarkdownExporter)
    }

    @Test("html starts with doctype and has a title")
    func htmlSkeleton() throws {
        let out = try HtmlExporter().renderText(sample())
        #expect(out.hasPrefix("<!DOCTYPE html>"))
        #expect(out.contains("<title>x</title>"))
        #expect(out.hasSuffix("</html>"))
    }

    @Test("html titles the document from the source filename")
    func htmlTitleFromSource() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")],
            language: "en",
            modelName: "x",
            sourceURL: URL(fileURLWithPath: "/tmp/Kennedy Inaugural.m4a")
        )
        let out = try HtmlExporter().renderText(transcript)
        #expect(out.contains("<title>Kennedy Inaugural</title>"))
    }

    @Test("html falls back to a generic title without a source")
    func htmlTitleFallback() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")],
            language: "en",
            modelName: "x"
        )
        let out = try HtmlExporter().renderText(transcript)
        #expect(out.contains("<title>Transcript</title>"))
    }

    @Test("html escapes markup in the source-derived title")
    func htmlTitleEscaped() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hi.")],
            language: "en",
            modelName: "x",
            sourceURL: URL(fileURLWithPath: "/tmp/A <b> & C.m4a")
        )
        let out = try HtmlExporter().renderText(transcript)
        #expect(out.contains("<title>A &lt;b&gt; &amp; C</title>"))
    }

    @Test("html has one paragraph per segment with anchored timestamp")
    func htmlSegments() throws {
        let out = try HtmlExporter().renderText(sample())
        #expect(out.contains("id=\"t-0\""))
        #expect(out.contains("href=\"#t-0\""))
        #expect(out.contains("[00:00:00]"))
        #expect(out.contains("Hello world."))
        #expect(out.contains("id=\"t-2\""))
    }

    @Test("html omits timestamps when showTimestamps is off")
    func htmlNoTimestamps() throws {
        let out = try HtmlExporter(spec: .html(timestamps: false)).renderText(sample())
        #expect(!out.contains("class=\"t\""))
        #expect(!out.contains("[00:00:00]"))
        #expect(out.contains("Hello world."))
        #expect(out.contains("id=\"t-0\""))
    }

    @Test("html includes speaker prefix when present")
    func htmlSpeakers() throws {
        let out = try HtmlExporter().renderText(sampleWithSpeakers())
        #expect(out.contains("class=\"s\">Speaker 1</span>"))
        #expect(out.contains("class=\"s\">Speaker 2</span>"))
    }

    @Test("html omits the speaker span for an empty-string speaker")
    func htmlEmptySpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "")],
            language: "en",
            modelName: "x"
        )
        let out = try HtmlExporter().renderText(transcript)
        #expect(out.contains("class=\"s\"") == false)
        #expect(out.contains("</span>:") == false)
        #expect(out.contains("Hello."))
    }

    @Test("html drops a segment whose text trims to empty")
    func htmlDropsEmptySegment() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 2, text: "First"),
                TranscriptSegment(id: 1, start: 2, end: 4, text: "  \n ", speaker: "Speaker 1"),
                TranscriptSegment(id: 2, start: 4, end: 6, text: "Third"),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try HtmlExporter().renderText(transcript)
        #expect(out.contains("id=\"t-0\""))
        #expect(out.contains("id=\"t-2\""))
        #expect(out.contains("id=\"t-1\"") == false)
        #expect(out.contains("Speaker 1") == false)
    }

    @Test("html escapes special characters")
    func htmlEscapes() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "5 < 10 & \"true\"")],
            language: "en",
            modelName: "x"
        )
        let out = try HtmlExporter().renderText(transcript)
        #expect(out.contains("5 &lt; 10 &amp; &quot;true&quot;"))
    }

    @Test("html is a recognized ExportFormat")
    func htmlFormat() {
        #expect(ExportFormat.html.fileExtension == "html")
        #expect(Exporters.exporter(for: .html) is HtmlExporter)
    }

    @Test("csv has a header row")
    func csvHeader() throws {
        let out = try CsvExporter().renderText(sample())
        #expect(out.hasPrefix("start_seconds,end_seconds,speaker,text\n"))
    }

    @Test("csv emits one row per segment")
    func csvRows() throws {
        let out = try CsvExporter().renderText(sample())
        let lines = out.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count >= 4)
        #expect(out.contains("0.0,1.5,,Hello world."))
    }

    @Test("csv quotes fields containing commas, quotes, newlines")
    func csvQuoting() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "hello, world"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "she said \"hi\""),
                TranscriptSegment(id: 2, start: 2, end: 3, text: "line1\nline2"),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try CsvExporter().renderText(transcript)
        #expect(out.contains("\"hello, world\""))
        #expect(out.contains("\"she said \"\"hi\"\"\""))
        #expect(out.contains("\"line1\nline2\""))
    }

    @Test("csv quotes a field containing a fused CRLF")
    func csvQuotesFusedCRLF() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "line1\r\nline2"),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try CsvExporter().renderText(transcript)
        #expect(out.contains("\"line1\r\nline2\""))
    }

    @Test("csv trims leading/trailing newlines from the text cell")
    func csvTrimsEdgeNewlines() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "\nHello world\n")],
            language: "en",
            modelName: "x"
        )
        let out = try CsvExporter().renderText(transcript)
        #expect(out.contains("0.0,1.0,,Hello world\n"))
        #expect(out.contains("\"") == false)
    }

    @Test("csv emits empty speaker column when nil")
    func csvEmptySpeaker() throws {
        let out = try CsvExporter().renderText(sample())
        #expect(out.contains(",,"))   // empty speaker between start_seconds,end_seconds,,text
    }

    @Test("csv flattens newlines in a speaker so the row stays intact")
    func csvSpeakerNewline() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: "Alice\nBob")],
            language: "en",
            modelName: "m"
        )
        let out = try CsvExporter().renderText(transcript)
        #expect(out.contains("0.0,5.0,Alice Bob,Hello"))
        #expect(out.contains("\"") == false)
    }

    @Test("csv emits an empty speaker column for a whitespace-only speaker")
    func csvWhitespaceOnlySpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: "   ")],
            language: "en",
            modelName: "m"
        )
        let out = try CsvExporter().renderText(transcript)
        #expect(out.contains("0.0,5.0,,Hello"))
    }

    @Test("csv trims surrounding whitespace from a padded speaker label")
    func csvPaddedSpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: " Marco ")],
            language: "en",
            modelName: "m"
        )
        let out = try CsvExporter().renderText(transcript)
        #expect(out.contains("0.0,5.0,Marco,Hello"))
    }

    @Test("csv drops a segment whose text trims to empty")
    func csvDropsEmptySegment() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 2, text: "First"),
                TranscriptSegment(id: 1, start: 2, end: 4, text: "  \n ", speaker: "Speaker 1"),
                TranscriptSegment(id: 2, start: 4, end: 6, text: "Third"),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try CsvExporter().renderText(transcript)
        let rows = out.split(separator: "\n", omittingEmptySubsequences: true)
        #expect(rows.count == 3)   // header + First + Third
        #expect(out.contains("0.0,2.0,,First"))
        #expect(out.contains("4.0,6.0,,Third"))
        #expect(out.contains("2.0,4.0") == false)
        #expect(out.contains("Speaker 1") == false)
    }

    @Test("csv is a recognized ExportFormat")
    func csvFormat() {
        #expect(ExportFormat.csv.fileExtension == "csv")
        #expect(Exporters.exporter(for: .csv) is CsvExporter)
    }

    @Test("docx output starts with the PK ZIP signature")
    func docxIsZip() throws {
        let data = try DocxExporter().render(sample())
        #expect(data.count > 100)
        #expect(data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04)
    }

    @Test("docx contains the OOXML namespace and segment text")
    func docxContent() throws {
        let data = try DocxExporter().render(sample())
        let asString = String(decoding: data, as: UTF8.self)
        #expect(asString.contains("xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\""))
        #expect(asString.contains("Hello world."))
        #expect(asString.contains("Goodbye."))
        #expect(asString.contains("[Content_Types].xml"))
    }

    @Test("docx wraps speakers in a bold run")
    func docxSpeakers() throws {
        let data = try DocxExporter().render(sampleWithSpeakers())
        let asString = String(decoding: data, as: UTF8.self)
        #expect(asString.contains("<w:rPr><w:b/></w:rPr>"))
        #expect(asString.contains("Speaker 1:"))
    }

    @Test("docx omits the bold speaker run for an empty-string speaker")
    func docxEmptySpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "")],
            language: "en",
            modelName: "x"
        )
        let data = try DocxExporter().render(transcript)
        let asString = String(decoding: data, as: UTF8.self)
        #expect(asString.contains("<w:rPr><w:b/></w:rPr>") == false)
        #expect(asString.contains(": </w:t>") == false)
        #expect(asString.contains("Hello."))
    }

    @Test("docx opens with the title as a heading")
    func docxTitle() throws {
        var spec = ExportSpec.standard(for: .docx)
        spec.options.documentTitle = "Q3 review: budget/lighting & café"
        let data = try Exporters.exporter(for: spec).render(Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 2, text: "First")], language: "en", modelName: "x"
        ))
        let asString = String(decoding: data, as: UTF8.self)
        let heading = try #require(asString.range(of: "Q3 review: budget/lighting &amp; café"))
        let body = try #require(asString.range(of: "First"))
        #expect(heading.lowerBound < body.lowerBound)
        #expect(asString.contains("<w:outlineLvl w:val=\"0\"/>"))
    }

    @Test("docx drops a segment whose text trims to empty")
    func docxDropsEmptySegment() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 2, text: "First"),
                TranscriptSegment(id: 1, start: 2, end: 4, text: "  \n ", speaker: "Speaker 1"),
                TranscriptSegment(id: 2, start: 4, end: 6, text: "Third"),
            ],
            language: "en",
            modelName: "x"
        )
        let data = try DocxExporter().render(transcript)
        let asString = String(decoding: data, as: UTF8.self)
        #expect(asString.contains("First"))
        #expect(asString.contains("Third"))
        #expect(asString.contains("Speaker 1") == false)
        #expect(asString.components(separatedBy: "<w:p>").count - 1 == 3, "the title and the two segments with text")
    }

    @Test("docx escapes XML-significant characters")
    func docxEscapes() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "5 < 10 & true")],
            language: "en",
            modelName: "x"
        )
        let data = try DocxExporter().render(transcript)
        let asString = String(decoding: data, as: UTF8.self)
        #expect(asString.contains("5 &lt; 10 &amp; true"))
    }

    @Test("docx strips control characters that would corrupt the document")
    func docxStripsControlChars() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hi\u{0}there\u{1F}!")],
            language: "en",
            modelName: "x"
        )
        let data = try DocxExporter().render(transcript)
        let asString = String(decoding: data, as: UTF8.self)
        #expect(asString.contains("Hithere!"))
        #expect(asString.contains("Hi\u{0}there") == false)
    }

    @Test("docx is a recognized ExportFormat")
    func docxFormat() {
        #expect(ExportFormat.docx.fileExtension == "docx")
        #expect(Exporters.exporter(for: .docx) is DocxExporter)
    }

    @Test("renderText throws for binary docx")
    func renderTextThrowsForBinary() throws {
        #expect(throws: ParolaError.self) { _ = try DocxExporter().renderText(sample()) }
    }

    @Test("Zip.crc32 matches known values")
    func zipCrc32Known() {
        #expect(Zip.crc32(Data()) == 0)
        #expect(Zip.crc32(Data("123456789".utf8)) == 0xCBF43926)
    }

    @Test("pdf starts with the PDF magic")
    func pdfMagic() throws {
        let data = try PdfExporter().render(sample())
        let prefix = String(decoding: data.prefix(5), as: UTF8.self)
        #expect(prefix == "%PDF-")
    }

    @Test("pdf opens with PDFKit and has at least one page")
    func pdfOpens() throws {
        let data = try PdfExporter().render(sample())
        let doc = try #require(PDFDocument(data: data))
        #expect(doc.pageCount >= 1)
    }

    @Test("pdf contains the transcript text")
    func pdfContainsText() throws {
        let data = try PdfExporter().render(sample())
        let doc = try #require(PDFDocument(data: data))
        let text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: " ")
        #expect(text.contains("Hello world."))
        #expect(text.contains("Goodbye."))
    }

    @Test("pdf titles the document from the source filename")
    func pdfTitleFromSource() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")],
            language: "en",
            modelName: "x",
            sourceURL: URL(fileURLWithPath: "/tmp/Kennedy Inaugural.m4a")
        )
        let data = try PdfExporter().render(transcript)
        let doc = try #require(PDFDocument(data: data))
        let text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: " ")
        #expect(text.contains("Kennedy Inaugural"))
    }

    @Test("pdf falls back to a generic title without a source")
    func pdfTitleFallback() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.")],
            language: "en",
            modelName: "x"
        )
        let data = try PdfExporter().render(transcript)
        let doc = try #require(PDFDocument(data: data))
        let text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: " ")
        #expect(text.contains("Transcript"))
    }

    @Test("pdf omits the speaker label for an empty-string speaker")
    func pdfEmptySpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "")],
            language: "en",
            modelName: "x"
        )
        let data = try PdfExporter().render(transcript)
        let doc = try #require(PDFDocument(data: data))
        let text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: " ")
        #expect(text.contains(":") == false)
        #expect(text.contains("Hello."))
    }

    @Test("pdf drops a segment whose text trims to empty")
    func pdfDropsEmptySegment() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 2, text: "First"),
                TranscriptSegment(id: 1, start: 2, end: 4, text: "  \n ", speaker: "Speaker 1"),
                TranscriptSegment(id: 2, start: 4, end: 6, text: "Third"),
            ],
            language: "en",
            modelName: "x"
        )
        let data = try PdfExporter().render(transcript)
        let doc = try #require(PDFDocument(data: data))
        let text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined(separator: " ")
        #expect(text.contains("First"))
        #expect(text.contains("Third"))
        #expect(text.contains("Speaker 1") == false)
    }

    @Test("pdf paginates long transcripts onto multiple pages")
    func pdfPaginates() throws {
        let lines = (0..<200).map { i in
            TranscriptSegment(id: i, start: Double(i), end: Double(i) + 0.5, text: "Line number \(i) of a long transcript that should overflow a single page.")
        }
        let transcript = Transcript(segments: lines, language: "en", modelName: "x")
        let data = try PdfExporter().render(transcript)
        let doc = try #require(PDFDocument(data: data))
        #expect(doc.pageCount > 1)
    }

    @Test("pdf is a recognized ExportFormat")
    func pdfFormat() {
        #expect(ExportFormat.pdf.fileExtension == "pdf")
        #expect(Exporters.exporter(for: .pdf) is PdfExporter)
    }

    @Test("renderText throws for binary pdf")
    func renderTextThrowsForPdf() throws {
        #expect(throws: ParolaError.self) { _ = try PdfExporter().renderText(sample()) }
    }

    @Test("srt with includeSpeakers prefixes each cue")
    func srtSpeakers() throws {
        let exporter = SrtExporter(spec: .srt(speakers: true))
        let out = try exporter.renderText(sampleWithSpeakers())
        #expect(out.contains("Speaker 1: Hello world."))
        #expect(out.contains("Speaker 2: This is Parola."))
    }

    @Test("srt without includeSpeakers omits them by default")
    func srtNoSpeakersDefault() throws {
        let out = try SrtExporter().renderText(sampleWithSpeakers())
        #expect(out.contains("Speaker 1:") == false)
        #expect(out.contains("Hello world."))
    }

    @Test("vtt with includeSpeakers wraps cues in <v> tags")
    func vttSpeakers() throws {
        let exporter = VttExporter(spec: .vtt(speakers: true))
        let out = try exporter.renderText(sampleWithSpeakers())
        #expect(out.contains("<v Speaker 1>Hello world.</v>"))
        #expect(out.contains("<v Speaker 2>This is Parola.</v>"))
    }

    @Test("vtt without includeSpeakers omits them by default")
    func vttNoSpeakersDefault() throws {
        let out = try VttExporter().renderText(sampleWithSpeakers())
        #expect(out.contains("<v") == false)
    }

    @Test("vtt escapes markup in body and speaker but keeps apostrophes literal")
    func vttEscapesMarkupNotApostrophes() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1.5, text: "a < b & c > d, don't <i>x</i>", speaker: "Ann <Boss> & Co"),
            ],
            language: "en",
            modelName: "m",
            sourceURL: URL(fileURLWithPath: "/tmp/x.wav"),
            durationSeconds: 1.5
        )
        let out = try VttExporter(spec: .vtt(speakers: true)).renderText(transcript)
        #expect(out.contains("a &lt; b &amp; c &gt; d"))
        #expect(out.contains("&lt;i&gt;x&lt;/i&gt;"))
        #expect(out.contains("<v Ann &lt;Boss&gt; &amp; Co>"))
        // WebVTT players do not decode numeric refs, so apostrophes/quotes must stay literal.
        #expect(out.contains("don't"))
        #expect(out.contains("&#39;") == false)
        #expect(out.contains("&quot;") == false)
    }

    @Test("srt flattens newlines in a speaker so a blank line can't split the cue")
    func srtSpeakerNewline() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: "Alice\n\nBob"),
            ],
            language: "en",
            modelName: "m",
            sourceURL: URL(fileURLWithPath: "/tmp/x.wav"),
            durationSeconds: 5
        )
        let out = try SrtExporter(spec: .srt(speakers: true)).renderText(transcript)
        #expect(out.contains("Alice Bob: Hello"))
        let blocks = out
            .components(separatedBy: "\n\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        #expect(blocks.count == 1)
    }

    @Test("vtt flattens newlines in a speaker so the <v> tag stays valid")
    func vttSpeakerNewline() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: "Alice\nBob"),
            ],
            language: "en",
            modelName: "m",
            sourceURL: URL(fileURLWithPath: "/tmp/x.wav"),
            durationSeconds: 5
        )
        let out = try VttExporter(spec: .vtt(speakers: true)).renderText(transcript)
        #expect(out.contains("<v Alice Bob>Hello</v>"))
    }

    @Test("srt drops a whitespace-only speaker instead of prefixing a blank label")
    func srtWhitespaceOnlySpeaker() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: "   "),
            ],
            language: "en",
            modelName: "m"
        )
        let out = try SrtExporter(spec: .srt(speakers: true)).renderText(transcript)
        #expect(out.contains("Hello"))
        #expect(out.contains(": Hello") == false)
    }

    @Test("vtt drops a whitespace-only speaker instead of emitting an empty <v> tag")
    func vttWhitespaceOnlySpeaker() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: "   "),
            ],
            language: "en",
            modelName: "m"
        )
        let out = try VttExporter(spec: .vtt(speakers: true)).renderText(transcript)
        #expect(out.contains("Hello"))
        #expect(out.contains("<v") == false)
    }

    @Test("srt trims surrounding whitespace from a padded speaker label")
    func srtPaddedSpeaker() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: " Marco "),
            ],
            language: "en",
            modelName: "m"
        )
        let out = try SrtExporter(spec: .srt(speakers: true)).renderText(transcript)
        #expect(out.contains("Marco: Hello"))
    }

    @Test("html drops a whitespace-only speaker instead of rendering a blank label")
    func htmlWhitespaceOnlySpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "   ")],
            language: "en",
            modelName: "m"
        )
        let out = try HtmlExporter().renderText(transcript)
        #expect(out.contains("class=\"s\"") == false)
        #expect(out.contains("</span>:") == false)
        #expect(out.contains("Hello."))
    }

    @Test("html flattens newlines in a speaker so the label stays on one line")
    func htmlSpeakerNewline() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "Alice\nBob")],
            language: "en",
            modelName: "m"
        )
        let out = try HtmlExporter().renderText(transcript)
        #expect(out.contains("class=\"s\">Alice Bob</span>"))
    }

    @Test("html trims surrounding whitespace from a padded speaker label")
    func htmlPaddedSpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: " Marco ")],
            language: "en",
            modelName: "m"
        )
        let out = try HtmlExporter().renderText(transcript)
        #expect(out.contains("class=\"s\">Marco</span>"))
    }

    @Test("docx drops a whitespace-only speaker instead of a blank bold run")
    func docxWhitespaceOnlySpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "   ")],
            language: "en",
            modelName: "m"
        )
        let asString = String(decoding: try DocxExporter().render(transcript), as: UTF8.self)
        #expect(asString.contains("<w:rPr><w:b/></w:rPr>") == false)
        #expect(asString.contains(": </w:t>") == false)
        #expect(asString.contains("Hello."))
    }

    @Test("docx flattens newlines in a speaker so the bold run stays one line")
    func docxSpeakerNewline() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "Alice\nBob")],
            language: "en",
            modelName: "m"
        )
        let asString = String(decoding: try DocxExporter().render(transcript), as: UTF8.self)
        #expect(asString.contains("Alice Bob: "))
    }

    @Test("docx trims surrounding whitespace from a padded speaker label")
    func docxPaddedSpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: " Marco ")],
            language: "en",
            modelName: "m"
        )
        let asString = String(decoding: try DocxExporter().render(transcript), as: UTF8.self)
        #expect(asString.contains("Marco: "))
        #expect(asString.contains(" Marco : ") == false)
    }

    @Test("markdown drops a whitespace-only speaker instead of a blank bold label")
    func markdownWhitespaceOnlySpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "   ")],
            language: "en",
            modelName: "m"
        )
        let out = try MarkdownExporter().renderText(transcript)
        #expect(out == "# Transcript\n\nHello.\n")
        #expect(out.contains("**") == false)
    }

    @Test("markdown flattens newlines in a speaker so the bold label stays one line")
    func markdownSpeakerNewline() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: "Alice\nBob")],
            language: "en",
            modelName: "m"
        )
        let out = try MarkdownExporter().renderText(transcript)
        #expect(out.contains("**Alice Bob:** Hello."))
    }

    @Test("markdown trims surrounding whitespace from a padded speaker label")
    func markdownPaddedSpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "Hello.", speaker: " Marco ")],
            language: "en",
            modelName: "m"
        )
        let out = try MarkdownExporter().renderText(transcript)
        #expect(out.contains("**Marco:** Hello."))
    }

    @Test("srt drops an empty segment and keeps cue numbers contiguous")
    func srtDropsEmptyCue() throws {
        let transcript = Transcript(
            schemaVersion: 1,
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 2, text: "First"),
                TranscriptSegment(id: 1, start: 2, end: 4, text: "   ", speaker: "Speaker 1"),
                TranscriptSegment(id: 2, start: 4, end: 6, text: "Third"),
            ],
            language: "en",
            modelName: "m"
        )
        let out = try SrtExporter(spec: .srt(speakers: true)).renderText(transcript)
        let blocks = out
            .components(separatedBy: "\n\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        #expect(blocks.count == 2)
        #expect(blocks[0].hasPrefix("1\n"))
        #expect(blocks[1].hasPrefix("2\n"))
        #expect(blocks[1].contains("Third"))
        #expect(out.contains("Speaker 1:") == false)
    }

    @Test("vtt drops an empty segment")
    func vttDropsEmptyCue() throws {
        let transcript = Transcript(
            schemaVersion: 1,
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 2, text: "First"),
                TranscriptSegment(id: 1, start: 2, end: 4, text: "\n  \n"),
                TranscriptSegment(id: 2, start: 4, end: 6, text: "Third"),
            ],
            language: "en",
            modelName: "m"
        )
        let out = try VttExporter().renderText(transcript)
        let cueCount = out.components(separatedBy: " --> ").count - 1
        #expect(cueCount == 2)
        #expect(out.contains("First"))
        #expect(out.contains("Third"))
    }

    @Test("decimalSeconds avoids scientific notation and trims trailing zeros")
    func decimalSecondsFormatting() {
        #expect(Format.decimalSeconds(0.00001) == "0.00001")
        #expect(Format.decimalSeconds(1.5) == "1.5")
        #expect(Format.decimalSeconds(0.0) == "0.0")
        #expect(Format.decimalSeconds(4.0) == "4.0")
        #expect(Format.decimalSeconds(7.25) == "7.25")
        #expect(Format.decimalSeconds(0.00001).contains("e") == false)
    }

    @Test("decimalSeconds renders non-finite input as a valid number")
    func decimalSecondsNonFinite() {
        #expect(Format.decimalSeconds(.nan) == "0.0")
        #expect(Format.decimalSeconds(.infinity) == "0.0")
        #expect(Format.decimalSeconds(-.infinity) == "0.0")
    }

    @Test("csv renders a sub-millisecond start without an exponent")
    func csvSmallTimestampNoExponent() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0.00001, end: 1.5, text: "hi")],
            language: "en",
            modelName: "tiny"
        )
        let csv = try CsvExporter().renderText(transcript)
        #expect(csv.contains("0.00001,1.5,"))
        #expect(csv.contains("1e-05") == false)
    }

    @Test("csv renders a non-finite segment time as a numeric column")
    func csvNonFiniteTimestamp() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: .infinity, end: .nan, text: "hi")],
            language: "en",
            modelName: "tiny"
        )
        let csv = try CsvExporter().renderText(transcript)
        #expect(csv.contains("0.0,0.0,"))
        #expect(csv.contains("inf") == false)
        #expect(csv.contains("nan") == false)
    }

    @Test("tsv emits header and tab-separated rows")
    func tsvHeader() throws {
        let out = try TsvExporter().renderText(sample())
        #expect(out.hasPrefix("start_seconds\tend_seconds\tspeaker\ttext\n"))
        #expect(out.contains("0.0\t1.5\t\tHello world."))
    }

    @Test("tsv escapes tabs and newlines in fields")
    func tsvEscape() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "tab\there"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "line1\nline2"),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try TsvExporter().renderText(transcript)
        #expect(out.contains("tab\\there"))
        #expect(out.contains("line1\\nline2"))
        #expect(out.contains("tab\there") == false)
    }

    @Test("tsv trims leading/trailing newlines from the text field")
    func tsvTrimsEdgeNewlines() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "\nHello world\n")],
            language: "en",
            modelName: "x"
        )
        let out = try TsvExporter().renderText(transcript)
        #expect(out.contains("\tHello world\n"))
        #expect(out.contains("\\n") == false)
    }

    @Test("tsv flattens newlines in a speaker so the row stays intact")
    func tsvSpeakerNewline() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: "Alice\nBob")],
            language: "en",
            modelName: "m"
        )
        let out = try TsvExporter().renderText(transcript)
        #expect(out.contains("\tAlice Bob\tHello"))
        #expect(out.contains("\\n") == false)
    }

    @Test("tsv emits an empty speaker column for a whitespace-only speaker")
    func tsvWhitespaceOnlySpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: "   ")],
            language: "en",
            modelName: "m"
        )
        let out = try TsvExporter().renderText(transcript)
        #expect(out.contains("0.0\t5.0\t\tHello"))
    }

    @Test("tsv trims surrounding whitespace from a padded speaker label")
    func tsvPaddedSpeaker() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 5, text: "Hello", speaker: " Marco ")],
            language: "en",
            modelName: "m"
        )
        let out = try TsvExporter().renderText(transcript)
        #expect(out.contains("\tMarco\tHello"))
    }

    @Test("tsv drops a segment whose text trims to empty")
    func tsvDropsEmptySegment() throws {
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 2, text: "First"),
                TranscriptSegment(id: 1, start: 2, end: 4, text: "  \n ", speaker: "Speaker 1"),
                TranscriptSegment(id: 2, start: 4, end: 6, text: "Third"),
            ],
            language: "en",
            modelName: "x"
        )
        let out = try TsvExporter().renderText(transcript)
        let rows = out.split(separator: "\n", omittingEmptySubsequences: true)
        #expect(rows.count == 3)   // header + First + Third
        #expect(out.contains("0.0\t2.0\t\tFirst"))
        #expect(out.contains("4.0\t6.0\t\tThird"))
        #expect(out.contains("Speaker 1") == false)
    }

    @Test("tsv is a recognized ExportFormat")
    func tsvFormat() {
        #expect(ExportFormat.tsv.fileExtension == "tsv")
        #expect(Exporters.exporter(for: .tsv) is TsvExporter)
    }

    @Test("Format namespace provides shared helpers")
    func formatNamespace() {
        #expect(Format.timestampHHMMSS(0) == "00:00:00")
        #expect(Format.timestampHHMMSS(3661) == "01:01:01")
        #expect(Format.escapeHTML("a < b & c") == "a &lt; b &amp; c")
        #expect(Format.escapeXML("<x>") == "&lt;x&gt;")
    }

    @Test("pdf with non-Latin language still produces glyphs (font cascade)")
    func pdfCJK() throws {
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "你好，世界")],
            language: "zh",
            modelName: "x"
        )
        let data = try PdfExporter().render(transcript)
        let doc = try #require(PDFDocument(data: data))
        let text = (0..<doc.pageCount).compactMap { doc.page(at: $0)?.string }.joined()
        #expect(text.contains("你好"))
    }

}
