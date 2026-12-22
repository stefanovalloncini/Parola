import Foundation
import Testing
@testable import ParolaCore

@Suite("Meeting CSV", .tags(.fileSystem))
struct MeetingCSVTests {
    private let now = Date(timeIntervalSince1970: 1_797_300_000)

    private func makeLibrary() throws -> LibraryStore {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-meeting-csv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return LibraryStore(libraryURL: folder, extraIndexer: nil)
    }

    private struct Turn: Equatable {
        let start: Int
        let speaker: String?
        let text: String
    }

    private func turns(_ transcript: Transcript) -> [Turn] {
        transcript.segments.map { Turn(start: Int($0.start), speaker: $0.speaker, text: $0.text) }
    }

    private func notesByStart(_ entry: LibraryEntry, _ transcript: Transcript) -> [Int: String] {
        var notes: [Int: String] = [:]
        for segment in transcript.segments {
            if let note = entry.note(forSegment: segment.id) { notes[Int(segment.start)] = note }
        }
        return notes
    }

    @Test("a library exported and imported into another one keeps its titles, dates, turns, notes and labels")
    func roundTrip() async throws {
        let source = try makeLibrary()
        let first = try await source.add(
            transcript: Transcript(
                segments: [
                    TranscriptSegment(id: 0, start: 0.4, end: 4, text: "Morning, all.", speaker: "Ada"),
                    TranscriptSegment(id: 1, start: 4.2, end: 9, text: "Budget first, then \"the roadmap\".", speaker: "Grace"),
                    TranscriptSegment(id: 2, start: 3_725.8, end: 3_730, text: "That's time.", speaker: "Ada"),
                ],
                language: "en", modelName: "stub", durationSeconds: 3_730
            ),
            audioSource: nil, title: "Planning, part 2"
        )
        try await source.setSegmentNote("Ask about Q3,\nand the hire", segmentID: 1, for: first.id)
        try await source.setSegmentNote("Ends late", segmentID: 2, for: first.id)
        try await source.setLabels(["Work", "Q3, budget"], for: first.id)
        _ = try await source.add(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 2, end: 5, text: "Just me talking.")],
                language: "en", modelName: "stub"
            ),
            audioSource: nil, title: "Voice memo"
        )

        var records: [MeetingRecord] = []
        for entry in await source.list() {
            records.append(MeetingRecord(try await source.load(entry.id), title: entry.title))
        }
        let reading = try MeetingCSV.read(Data(MeetingCSV.write(records).utf8))
        #expect(reading.skippedCount == 0)

        let target = try makeLibrary()
        for record in reading.records {
            _ = try await target.add(
                transcript: record.transcript, audioSource: nil, title: record.title, imported: record.imported
            )
        }
        let originals = await source.list()
        let copies = await target.list()
        #expect(copies.map(\.title).sorted() == originals.map(\.title).sorted())
        for original in originals {
            let copy = try #require(copies.first { $0.title == original.title })
            #expect(Int(copy.createdAt.timeIntervalSince1970) == Int(original.createdAt.timeIntervalSince1970))
            #expect(copy.manifest.audioFilename == nil)
            #expect(copy.labels == original.labels)
            let before = try await source.load(original.id).document.transcript
            let after = try await target.load(copy.id).document.transcript
            #expect(turns(after) == turns(before))
            #expect(notesByStart(copy, after) == notesByStart(original, before))
        }
        let known = await target.knownRows()
        #expect(reading.records.allSatisfy(known.contains))
    }

    @Test("a messy export: aliased and spaced headers, quoted line breaks, and each bad row skipped for its reason")
    func messyFile() throws {
        let csv = """
        \u{FEFF}Document_ID, Document Title ,DOCUMENT_CREATED,Owner,Transcript,Notes\r
        a1,"Standup, Monday",2026-12-14T09:00:00Z,me,"[0:00] Ana: Hi all.\r
        [0:05] Ben: Shipping today,
        after the ""review"".",[0:05] check the review\r
        a2,Retro,2026-12-14T16:30:00.250+01:00,me,Plain text with no stamps,\r
        a3,Missing date,,me,,\r
        a4,Bad date,next tuesday,me,,\r
        a1,"Standup, Monday",1797238800,me,,\r
        a5,Too few fields,2026-12-15\r
        a6,Epoch millis,1797300000000,me,"[1:02:03] Cara\nLate words",\r
        a8,Notes only,2026-12-13,me,,[0:30] Bring slides\r
        a9,Too early,1985-06-01,me,,\r
        \r
        ,,,,,\r
        a7,Bare day,2026-12-15,me,,
        """
        let reading = try MeetingCSV.read(Data(csv.utf8), known: MeetingCSV.KnownRows(entryIDs: ["a7"]), now: now)

        #expect(reading.records.map(\.id) == ["a1", "a2", "a6", "a8"])
        #expect(reading.skipped == [.missingField: 1, .badDate: 1, .dateOutOfRange: 1, .duplicate: 2, .wrongFieldCount: 1])

        let standup = reading.records[0]
        #expect(standup.title == "Standup, Monday")
        #expect(standup.createdAt == Date(timeIntervalSince1970: 1_797_238_800))
        #expect(standup.transcript.segments.map(\.speaker) == ["Ana", "Ben"])
        #expect(standup.transcript.segments.map(\.text) == ["Hi all.", "Shipping today, after the \"review\"."])
        #expect(standup.notes == ["1": "check the review"])

        let retro = reading.records[1]
        #expect(retro.createdAt == Date(timeIntervalSince1970: 1_797_262_200.25))
        #expect(retro.transcript.segments.map(\.text) == ["Plain text with no stamps"])
        #expect(retro.transcript.segments.map(\.speaker) == [nil])
        #expect(retro.transcript.segments.first?.start == 0)

        let late = reading.records[2]
        #expect(late.createdAt == Date(timeIntervalSince1970: 1_797_300_000))
        #expect(late.transcript.segments.map(\.start) == [3_723])
        #expect(late.transcript.segments.map(\.speaker) == ["Cara"])

        let notesOnly = reading.records[3]
        #expect(notesOnly.transcript.segments.map(\.text) == ["[0:30] Bring slides"])
        #expect(notesOnly.notes.isEmpty)

        #expect(throws: MeetingCSV.Refusal.missingColumns) { try MeetingCSV.read(Data("name,date\nx,y\n".utf8)) }
        #expect(throws: MeetingCSV.Refusal.noHeader) { try MeetingCSV.read(Data("\n\n".utf8)) }
        #expect(throws: MeetingCSV.Refusal.notText) { try MeetingCSV.read(Data([0xFF, 0xFE, 0x00, 0x41])) }
        #expect(throws: MeetingCSV.Refusal.unclosedQuote(line: 3)) {
            try MeetingCSV.read(Data("id,title,created\n1,ok,2026-12-01\n2,\"broken,2026-12-01\n3,x,2026-12-01\n".utf8))
        }
    }

    @Test("a row comes in once after a rename, from its own file and from an export, and so does another library's entry renamed there")
    func renamedRowsStayKnown() async throws {
        func reading(_ text: String, into library: LibraryStore) async throws -> MeetingCSV.Reading {
            try MeetingCSV.read(Data(text.utf8), known: await library.knownRows())
        }
        func export(_ library: LibraryStore) async throws -> String {
            var records: [MeetingRecord] = []
            for entry in await library.list() {
                records.append(MeetingRecord(try await library.load(entry.id), title: entry.title))
            }
            return MeetingCSV.write(records)
        }
        func add(_ records: [MeetingRecord], to library: LibraryStore) async throws {
            for record in records {
                _ = try await library.add(
                    transcript: record.transcript, audioSource: nil, title: record.title, imported: record.imported
                )
            }
        }
        let source = "id,title,created,transcript\n1,Kickoff,2026-12-01T10:30:00.700Z,Hi\n2,Review,2026-12-02,Hello\n"
        let first = try makeLibrary()
        try await add(try await reading(source, into: first).records, to: first)
        let own = try await first.add(
            transcript: Transcript(segments: [], language: "en", modelName: "stub"), audioSource: nil, title: "Voice memo"
        )
        #expect(try await reading(try await export(first), into: first).records.isEmpty)

        let second = try makeLibrary()
        try await add(try await reading(try await export(first), into: second).records, to: second)
        for entry in await first.list() { try await first.renameEntry(entry.id, to: entry.title + ", renamed") }

        #expect(try await reading(source, into: first).skipped == [.duplicate: 2])
        #expect(try await reading(try await export(first), into: first).skipped == [.duplicate: 3])
        let again = try await reading(try await export(first), into: second)
        #expect(!again.records.map(\.id).contains(own.id))
    }

    @Test("notes written about a recording with no words come back as its notes, not as its transcript")
    func notesWithoutWords() throws {
        let written = [TakeNote(time: 5, text: "Call back Ana"), TakeNote(time: 80, text: "Ask for the slides\nand the budget")]
        let record = MeetingRecord(
            id: "1", title: "Site visit", createdAt: now,
            transcript: Transcript(segments: [], language: "en", modelName: "stub"), takeNotes: written
        )
        let read = try #require(try MeetingCSV.read(Data(MeetingCSV.write([record]).utf8), now: now).records.first)
        #expect(read.transcript.segments.isEmpty)
        #expect(read.takeNotes.map(\.time) == written.map(\.time))
        #expect(read.takeNotes.map(\.text) == written.map(\.text))
    }

    @Test("a stamped line's words before a colon are its speaker only when they read as a name")
    func speakerBeforeAColon() {
        func turn(_ line: String) -> Turn? {
            MeetingCSV.segments(fromTurns: line, duration: nil).first.map { Turn(start: Int($0.start), speaker: $0.speaker, text: $0.text) }
        }
        #expect(turn("[0:12] So the plan is simple: ship on Friday") == Turn(start: 12, speaker: nil, text: "So the plan is simple: ship on Friday"))
        #expect(turn("[0:12] Perfect. Next item: the budget") == Turn(start: 12, speaker: nil, text: "Perfect. Next item: the budget"))
        #expect(turn("[0:12] Prof. Maria De Luca: Good morning") == Turn(start: 12, speaker: "Prof. Maria De Luca", text: "Good morning"))
        #expect(turn("[0:12] Maria José de la Cruz: Good morning") == Turn(start: 12, speaker: "Maria José de la Cruz", text: "Good morning"))
        #expect(turn("[0:12] maria.rossi@example.com: Good morning") == Turn(start: 12, speaker: "maria.rossi@example.com", text: "Good morning"))
        #expect(turn("[0:12] Speaker 2: Good morning") == Turn(start: 12, speaker: "Speaker 2", text: "Good morning"))
    }

    @Test("notes on two turns of one second come back on their own turns, and other stamps stay whole")
    func notesInOneSecond() throws {
        let record = MeetingRecord(
            id: "1", title: "Standup", createdAt: now,
            transcript: Transcript(
                segments: [
                    TranscriptSegment(id: 0, start: 2.7, end: 5, text: "Morning.", speaker: "Ana"),
                    TranscriptSegment(id: 1, start: 5.1, end: 5.7, text: "Ready?", speaker: "Ana"),
                    TranscriptSegment(id: 2, start: 5.8, end: 9, text: "Ready.", speaker: "Ben"),
                ],
                language: "en", modelName: "stub"
            ),
            notes: ["1": "asked twice", "2": "sounds tired"], takeNotes: [TakeNote(time: 5.4, text: "Ask Ben later")]
        )
        let text = MeetingCSV.write([record])
        let read = try #require(try MeetingCSV.read(Data(text.utf8), now: now).records.first)
        #expect(read.transcript.segments.map(\.speaker) == ["Ana", "Ana", "Ben"])
        #expect(read.notes == ["1": "asked twice\nAsk Ben later", "2": "sounds tired"])
        #expect(text.contains("[0:02] Ana\n"))
    }

    @Test("no field starts as a spreadsheet formula, and each reads back as it was")
    func formulaFields() throws {
        let texts = ["=HYPERLINK(\"https://example.com/?d=\"&G2,\"Agenda\")", "+39 340 1234567", "- ship it\n- tell Ana", "@ana", "'=1+1", "'quoted'"]
        let records = texts.map { text in
            MeetingRecord(
                id: text.replacingOccurrences(of: "\n", with: " "), title: text.replacingOccurrences(of: "\n", with: " "), createdAt: now,
                summary: text, transcript: Transcript(segments: [], language: "en", modelName: "stub"), labels: ["-1", "ok"]
            )
        }
        let written = MeetingCSV.write(records)
        for row in CSVText.records(in: written).records {
            #expect(!row.contains { field in field.first.map { "=+-@".contains($0) } ?? false }, "\(row)")
        }
        let read = try MeetingCSV.read(Data(written.utf8), now: now)
        #expect(read.records.map(\.id) == records.map(\.id))
        #expect(read.records.map(\.title) == records.map(\.title))
        #expect(read.records.map(\.summary) == records.map(\.summary))
        #expect(read.records.allSatisfy { $0.labels == ["-1", "ok"] })
    }

    @Test("a bare date is the same row in another time zone")
    func bareDateKey() throws {
        let record = try #require(try MeetingCSV.read(Data("id,title,created\n2,Review,2026-12-02\n".utf8), now: now).records.first)
        var elsewhere = record
        elsewhere.createdAt += 5 * 3600
        #expect(MeetingCSV.KnownRows(importKeys: [record.importKey]).contains(elsewhere))
    }

    @Test("a created date keeps its time of day with no zone, a space or a short offset, and text after a date is no date")
    func createdDates() throws {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        let halfTen = try #require(local.date(from: DateComponents(year: 2025, month: 12, day: 15, hour: 10, minute: 30)))
        let expected: [String: Date] = [
            "2025-12-15 10:30:00": halfTen,
            "2025-12-15T10:30:00": halfTen,
            "2025-12-15T10:30": halfTen,
            "2025-12-15": local.startOfDay(for: halfTen),
            "2025-12-15 23:30:00+00": Date(timeIntervalSince1970: 1_765_841_400),
            "2025-12-15 10:30:00 -0330": Date(timeIntervalSince1970: 1_765_807_200),
        ]
        for (text, date) in expected {
            let records = try MeetingCSV.read(Data("id,title,created\n1,Standup,\(text)\n".utf8), now: now).records
            #expect(records.map(\.createdAt) == [date], "\(text)")
        }
        for text in ["2025-12-15 garbage", "2025-02-30", "2025-12-15 25:00"] {
            let reading = try MeetingCSV.read(Data("id,title,created\n1,Standup,\(text)\n".utf8), now: now)
            #expect(reading.skipped == [.badDate: 1], "\(text)")
        }
    }

    @Test("a file saved with semicolons or tabs between fields reads as one with commas does")
    func otherSeparators() throws {
        let semicolons = "id;title;created;transcript\r\n1;\"Budget; Q3\";2026-12-01;\"[0:00] Ana\nHello, all\"\r\n"
        let tabs = "id\ttitle\tcreated\ttranscript\n1\t\"Budget; Q3\"\t2026-12-01\t\"[0:00] Ana\nHello, all\"\n"
        for text in [semicolons, tabs] {
            let records = try MeetingCSV.read(Data(text.utf8), now: now).records
            #expect(records.map(\.title) == ["Budget; Q3"])
            #expect(records.first?.transcript.segments.map(\.speaker) == ["Ana"])
            #expect(records.first?.transcript.segments.map(\.text) == ["Hello, all"])
        }
    }
}
