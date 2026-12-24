import Foundation
import Testing
@testable import ParolaCore

@Suite("Flags and chapters")
struct FlagsAndChaptersTests {
    private let segments = [
        TranscriptSegment(id: 0, start: 0, end: 4, text: "Hello and welcome"),
        TranscriptSegment(id: 1, start: 4, end: 9, text: "  "),
        TranscriptSegment(id: 2, start: 9, end: 15, text: "The budget comes first"),
        TranscriptSegment(id: 3, start: 20, end: 26, text: "Then the launch"),
    ]

    private static func decode(_ json: String) throws -> ParolaDocument.Manifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ParolaDocument.Manifest.self, from: Data(json.utf8))
    }

    private static func roundTrip(_ manifest: ParolaDocument.Manifest) throws -> ParolaDocument.Manifest {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ParolaDocument.Manifest.self, from: try encoder.encode(manifest))
    }

    private static let markedTake = """
    {"version": 2, "createdAt": "2026-05-18T00:00:00Z", "originalAudioName": "take.m4a",
     "modelName": "m", "language": "en", "category": "transcription", "source": "microphone",
     "takeMarkers": [12.5, 3], "favoriteSegments": [0, 2]}
    """

    @Test("flags and their labels survive a round trip, and a manifest without them writes no key")
    func roundTrip() throws {
        var manifest = ParolaDocument.Manifest(originalAudioName: "a.wav", modelName: "m", language: "en")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        #expect(!String(decoding: try encoder.encode(manifest), as: UTF8.self).contains("flags"))

        manifest.flags = [EntryFlag(time: 61.25, label: "Budget"), EntryFlag(time: 4)]
        #expect(try Self.roundTrip(manifest).flags == manifest.flags)
    }

    @Test("a take's markers read as flags with ids that hold between reads, and its markers and favorites stay")
    func markersMigrate() throws {
        let first = try Self.decode(Self.markedTake)
        let second = try Self.decode(Self.markedTake)

        #expect(first.flags?.map(\.time) == [12.5, 3])
        #expect(first.flags?.map(\.id) == second.flags?.map(\.id))
        #expect(Set(first.flags?.map(\.id) ?? []).count == 2)
        #expect(first.takeMarkers == [12.5, 3])
        #expect(first.favoriteSegments == [0, 2])
        #expect(try Self.roundTrip(first) == first)
    }

    @Test("deleting every migrated flag sticks: the markers don't come back as flags")
    func emptiedFlagsStayEmpty() throws {
        var manifest = try Self.decode(Self.markedTake)
        manifest.flags = []
        let read = try Self.roundTrip(manifest)
        #expect(read.flags == [])
        #expect(read.takeMarkers == [12.5, 3])
    }

    @Test("a new take writes its markers as flags too, and the store keeps the flags it is given, earliest first")
    func storeWritesFlags() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-flags-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(libraryURL: folder, extraIndexer: nil)
        let transcript = Transcript(segments: segments, language: "en", modelName: "tiny")

        let entry = try await store.add(transcript: transcript, audioSource: nil, takeMarkers: [10, 2])
        #expect(entry.flags.map(\.time) == [2, 10])
        let raw = try String(contentsOf: entry.bundleURL.appendingPathComponent("manifest.json"), encoding: .utf8)
        #expect(raw.contains("\"flags\""))

        let late = EntryFlag(time: 30, label: "Decision")
        let updated = try await store.setFlags([late] + entry.flags, for: entry.id)
        #expect(updated.flags.map(\.time) == [2, 10, 30])
        #expect(try await store.load(entry.id).entry.flags.last == late)
        #expect(updated.favoriteSegments == entry.favoriteSegments)
    }

    @Test("a take's labelled markers become flags under those names; a plain or blank one stays unnamed, and the lines copied use the name")
    func labelledMarkersNameTheirFlags() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-flag-labels-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LibraryStore(libraryURL: folder, extraIndexer: nil)
        let transcript = Transcript(segments: segments, language: "en", modelName: "tiny")

        let entry = try await store.add(
            transcript: transcript, audioSource: nil, takeMarkers: [10, 2, 21], takeMarkerLabels: ["Decision", nil, "  "]
        )
        #expect(entry.flags.map(\.time) == [2, 10, 21])
        #expect(entry.flags.map(\.label) == [nil, "Decision", nil])
        #expect(try await store.load(entry.id).entry.flags.map(\.label) == [nil, "Decision", nil])
        #expect(entry.manifest.takeMarkers == [10, 2, 21])
        let lines = FlagTimestamps.text(for: entry.flags, chapters: [], segments: segments)
        #expect(lines == "00:02 Hello and welcome\n00:10 Decision\n00:21 Then the launch")

        let unlabelled = try await store.add(transcript: transcript, audioSource: nil, takeMarkers: [3])
        #expect(unlabelled.flags.map(\.label) == [nil])
    }

    @Test("an entry whose chapters sit only on its summary reads them as its list; its own list wins once written")
    func chapterListFallsBackToTheSummary() {
        let ai = [Chapter(title: "Later", start: 20), Chapter(title: "Intro", start: 0)]
        var transcript = Transcript(segments: segments, language: "en", modelName: "m", summary: Summary(text: "s", chapters: ai))
        #expect(transcript.chapterList.map(\.title) == ["Intro", "Later"])

        transcript.chapters = [Chapter(title: "Mine", start: 9)]
        #expect(transcript.chapterList.map(\.title) == ["Mine"])
        transcript.chapters = []
        #expect(transcript.chapterList.isEmpty)
    }

    @Test("a chapter whose time was copied in whole seconds opens the line that begins in that second, not the one still being said")
    func copiedTimeOpensItsLine() {
        let segments = [
            TranscriptSegment(id: 0, start: 17.2, end: 29.4, text: "Mostly from surfaces."),
            TranscriptSegment(id: 1, start: 29.4, end: 41, text: "Is it the same in every street?"),
            TranscriptSegment(id: 2, start: 41, end: 52, text: "No, up to three degrees apart.")
        ]
        let chapters = [
            Chapter(id: "a", title: "Local differences", start: 29), Chapter(id: "b", title: "By hand", start: 29.1),
            Chapter(id: "c", title: "Inside a line", start: 45)
        ]

        let openings = ChapterPlacement.openings(chapters: chapters, segments: segments)

        #expect(openings == [1: ["a"], 0: ["b"], 2: ["c"]])
    }

    @Test("a chapter opens at the line that holds its start, else the next spoken one; one past the end goes nowhere")
    func placement() {
        let chapters = [
            Chapter(id: "a", title: "A", start: 0),
            Chapter(id: "b", title: "B", start: 5),
            Chapter(id: "c", title: "C", start: 17),
            Chapter(id: "d", title: "D", start: 21),
            Chapter(id: "e", title: "E", start: 99),
        ]
        let openings = ChapterPlacement.openings(chapters: chapters, segments: segments)
        #expect(openings[0] == ["a"])
        #expect(openings[1] == nil)
        #expect(openings[2] == ["b"])
        #expect(openings[3] == ["c", "d"])
        #expect(openings.values.flatMap { $0 }.contains("e") == false)
    }

    @Test("the next and previous flag step past the one being played")
    func stepping() {
        let flags = [EntryFlag(time: 30), EntryFlag(time: 10), EntryFlag(time: 50)]
        #expect(flags.next(after: 10)?.time == 30)
        #expect(flags.next(after: 50) == nil)
        #expect(flags.previous(before: 30.5)?.time == 10)
        #expect(flags.previous(before: 32)?.time == 30)
        #expect(flags.previous(before: 10) == nil)
    }

    @Test("CLI and MCP marks read chapters and flags in time order, as text and as JSON")
    func entryMarks() throws {
        let marks = EntryMarks(
            chapters: [Chapter(id: "late", title: "Launch", start: 20), Chapter(id: "early", title: "Budget", start: 9)],
            flags: [EntryFlag(time: 75, label: "Owner"), EntryFlag(time: 3)]
        )
        #expect(marks.text == "Chapters:\n00:09  Budget\n00:20  Launch\n\nFlags:\n00:03\n01:15  Owner")
        let json = try #require(try JSONSerialization.jsonObject(with: Data(marks.json.utf8)) as? [String: Any])
        let chapters = try #require(json["chapters"] as? [[String: Any]])
        let flags = try #require(json["flags"] as? [[String: Any]])
        #expect(chapters.map { $0["title"] as? String } == ["Budget", "Launch"])
        #expect(flags.map { $0["time"] as? Double } == [3, 75])
        #expect(flags.last?["label"] as? String == "Owner")
        #expect(EntryMarks(chapters: [], flags: []).text == "No chapters or flags.")
    }

    @Test("exports carry the transcript's own chapters: Markdown headings, a JSON list, Final Cut chapter markers, YouTube lines")
    func exports() throws {
        var transcript = Transcript(segments: segments, language: "en", modelName: "m", summary: Summary(text: "s", chapters: [Chapter(title: "Stale", start: 0)]))
        transcript.chapters = [Chapter(id: "x", title: "Budget", start: 9), Chapter(id: "y", title: "Launch", start: 20)]

        let markdown = try MarkdownExporter().renderText(transcript)
        let budget = try #require(markdown.range(of: "## Budget\n\n"))
        let launch = try #require(markdown.range(of: "## Launch\n\n"))
        #expect(markdown.range(of: "Hello and welcome")!.lowerBound < budget.lowerBound)
        #expect(budget.upperBound <= markdown.range(of: "The budget comes first")!.lowerBound)
        #expect(markdown.range(of: "The budget comes first")!.upperBound < launch.lowerBound)
        #expect(launch.upperBound <= markdown.range(of: "Then the launch")!.lowerBound)
        #expect(!markdown.contains("Stale"))

        let json = try #require(try JSONSerialization.jsonObject(with: JsonExporter().render(transcript)) as? [String: Any])
        #expect((json["chapters"] as? [[String: Any]])?.map { $0["title"] as? String } == ["Budget", "Launch"])

        let fcpxml = try FcpxmlExporter().renderText(transcript)
        #expect(fcpxml.contains("<chapter-marker start=\"270000/30000s\" duration=\"1/30000s\" value=\"Budget\" posterOffset=\"0s\"/>"))

        #expect(YouTubeChapters.lines(from: transcript.chapterList) == "00:00 Budget\n00:20 Launch")
    }
}
