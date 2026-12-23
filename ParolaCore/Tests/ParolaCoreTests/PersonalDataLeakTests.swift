import Foundation
import PDFKit
import Testing
@testable import ParolaCore
import ParolaTestSupport

/// With hiding on, the whole result of every way out is searched for each hidden word. The people, numbers and addresses are made up.
@Suite("Personal data leaks", .tags(.fileSystem))
final class PersonalDataLeakTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("parola-personal-data-\(UUID().uuidString)", isDirectory: true)

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Parts as well as wholes, so a first name left alone or half a number counts.
    private static let secrets = [
        "Giulia", "Ferri", "Tunde", "Oyelaran", "347 55", "555 0123", "50 123", "giulia.ferri", "example.com", "Garibaldi", "25121", "4242", "X054",
        "IT60", "RSSMRA", "Falcon", "Studio Aurora",
    ]

    private static let transcript: Transcript = {
        func words(_ text: String, _ id: Int, _ speaker: String) -> [WordTiming] {
            text.split(separator: " ").enumerated().map { index, word in
                WordTiming(
                    id: "\(id)-\(index)", word: String(word), start: Double(id * 5) + Double(index) / 10,
                    end: Double(id * 5) + Double(index + 1) / 10, probability: 1, speaker: speaker
                )
            }
        }
        let lines: [(String, String)] = [
            ("Giulia Ferri", "Ciao Tunde, sono Giulia. Il mio numero è 347 55"),
            ("Giulia Ferri", "50 123 e la mail è giulia.ferri@example.com."),
            ("Tunde Oyelaran", "Abito in via Giuseppe Garibaldi 12, 25121 Brescia, dillo a Giulia Ferri."),
            ("Tunde Oyelaran", "La carta è 4242 4242 4242 4242 e l'IBAN IT60 X054 2811 1010 0000 0123 456."),
            ("Giulia Ferri", "Codice fiscale RSSMRA85T10A562S, per il progetto Falcon di Studio Aurora."),
            // Edited after it was heard: the words still hold what the line no longer says.
            ("Speaker 3", "Va bene, a domani."),
        ]
        var segments = lines.enumerated().map { index, line in
            TranscriptSegment(
                id: index, start: Double(index * 5), end: Double(index * 5) + 4, text: line.1, speaker: line.0, words: words(line.1, index, line.0)
            )
        }
        segments[5].words = words("Va bene Giulia, a domani.", 5, "Tunde Oyelaran")
        var transcript = Transcript(
            segments: segments, language: "it", modelName: "test-model",
            sourceURL: URL(fileURLWithPath: "/Users/giulia/Desktop/Chiamata GiuliaFerri 3475550123.m4a"), durationSeconds: 30
        )
        transcript.summary = Summary(
            text: "Giulia chiama Tunde al 3475550123 per Falcon.", chapters: [Chapter(title: "Giulia si presenta", start: 0)],
            actionItems: ["Tunde Oyelaran: scrivere a giulia.ferri@example.com"]
        )
        transcript.chapters = [Chapter(title: "Giulia si presenta", start: 0), Chapter(title: "Via Garibaldi", start: 10)]
        transcript.actionItems = [ActionItem(assignee: "Giulia Ferri", task: "Passare da Tunde in via Garibaldi", dueDate: "da Giulia")]
        transcript.chatHistory = [ChatMessage(role: .user, text: "Dove abita Tunde Oyelaran?")]
        transcript.translation = TranscriptTranslation(
            targetLanguage: "en",
            segments: [
                0: "Hi Tunde, this is Giulia. My number is 347 55", 1: "50 123 and my mail is giulia.ferri@example.com.",
                2: "I live in via Giuseppe Garibaldi 12, 25121 Brescia, tell Giulia Ferri.",
                3: "The card is 4242 4242 4242 4242 and the IBAN IT60 X054 2811 1010 0000 0123 456.",
                4: "Tax code RSSMRA85T10A562S, for Studio Aurora's Falcon project.", 5: "Fine, see you tomorrow.",
            ],
            createdAt: Date(timeIntervalSince1970: 0), provider: "test"
        )
        transcript.otherTranslations = [
            TranscriptTranslation(targetLanguage: "fr", segments: [0: "Salut Tunde, ici Giulia."], createdAt: Date(timeIntervalSince1970: 0), provider: "test")
        ]
        return transcript
    }()

    private static let title = "Chiamata con giulia ferri su Falcon"
    private static let notes = [TakeNote(time: 3, text: "Richiamare Giulia al 347 5550123")]
    private static let finder = PersonalDataFinderTests.finder(words: ["Falcon", "Studio Aurora"])

    private static func readable(_ data: Data, _ format: ExportFormat) -> String {
        format == .pdf ? PDFDocument(data: data)?.string ?? "" : String(decoding: data, as: UTF8.self)
    }

    /// Spaces and line breaks aside, so a caption's wrapping hides nothing from the test.
    private static func leaks(in text: String) -> [String] {
        func squeezed(_ text: String) -> String { PersonalDataNames.folded(text).filter { !$0.isWhitespace } }
        let text = squeezed(text)
        return secrets.filter { text.contains(squeezed($0)) }
    }

    private static func attributes(of url: URL) -> String {
        url.lastPathComponent + " " + (OutputMarker.owner(of: url) ?? "")
    }

    @Test("the test's own transcript holds every secret, so a search that finds none means something")
    func theOriginalLeaks() throws {
        var spec = ExportSpec.standard(for: .json)
        spec.options.content = .both
        let text = Self.readable(try Exporters.exporter(for: spec).render(Self.transcript), .json)
        #expect(Self.leaks(in: text).count == Self.secrets.count)
    }

    @Test("no export format, in either language or both and however it is grouped, holds a hidden word", arguments: ExportFormat.allCases)
    func exports(_ format: ExportFormat) async throws {
        for content in format.contentChoices {
            for grouping in ExportGrouping.allCases {
                for length in [CaptionLength.none, CaptionLength.allCases.last ?? .none] {
                    var spec = ExportSpec.standard(for: format)
                    spec.options.content = content
                    spec.options.grouping = grouping
                    spec.options.captionLength = length
                    spec.options.speakers = true
                    spec.options.documentTitle = Self.title
                    spec.options.takeNotes = Self.notes
                    let hidden = await spec.hidingPersonalData(in: Self.transcript, with: Self.finder)
                    let text = Self.readable(try Exporters.exporter(for: hidden.spec).render(hidden.transcript), format)
                    #expect(Self.leaks(in: text) == [], "\(content) by \(grouping), \(length)")
                    #expect(text.contains("domani") || text.contains("tomorrow") || grouping == .words, "the rest of the text is there")
                }
            }
        }
    }

    @Test("without a title of its own an export is headed by its source's name, which is hidden too")
    func untitledExport() async throws {
        let hidden = await ExportSpec.standard(for: .md).hidingPersonalData(in: Self.transcript, with: Self.finder)
        let text = Self.readable(try Exporters.exporter(for: hidden.spec).render(hidden.transcript), .md)
        #expect(text.hasPrefix("# Chiamata [NAME 1]"))
        #expect(Self.leaks(in: text) == [])
    }

    @Test("automatic exports hide the text, the files' names and the mark each file carries, and a later run replaces them")
    func sidecars() async throws {
        let source = SidecarSource(besideFile: folder.appendingPathComponent("Chiamata Giulia Ferri.m4a"))
        let jobs = SidecarExportPlanner.plan(presets: ExportPreset.builtIns, source: source)
        for _ in 0..<2 {
            let results = await ExportRunner.run(jobs, transcript: Self.transcript, hidingWith: Self.finder)
            #expect(results.allSatisfy { $0.error == nil })
        }
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(files.count == Set(jobs.map(\.target)).count)
        for file in files {
            let format = ExportFormat(rawValue: file.pathExtension) ?? .txt
            #expect(Self.leaks(in: Self.attributes(of: file) + " " + Self.readable(try Data(contentsOf: file), format)) == [], "\(file.lastPathComponent)")
        }
    }

    private static var payload: DeliveryPayload {
        get throws {
            var spec = ExportSpec.standard(for: .md)
            spec.options.documentTitle = title
            return DeliveryPayload(
                entryID: "20261223T100000-00000000-0000-0000-0000-000000000000", title: title, aiTitle: "Giulia e Tunde", shortSummary: "Giulia dà il suo numero.",
                createdAt: Date(timeIntervalSince1970: 0), duration: 30, language: "it", modelName: "test-model", sourceURL: transcript.sourceURL,
                speakers: transcript.uniqueSpeakers, labels: ["Studio Aurora", "giulia"], transcript: transcript, summary: transcript.summary,
                favorites: [0, 2], takeNotes: notes, markdown: try Exporters.exporter(for: spec).renderText(transcript)
            )
        }
    }

    @Test("no field of what Send To hands a destination holds a hidden word")
    func payloads() async throws {
        let (payload, count) = try await Self.payload.hidingPersonalData(with: Self.finder)
        #expect(Self.leaks(in: String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)) == [])
        #expect(count.byKind[.name] == 2)

        var everything = ObsidianFrontmatterOptions()
        (everything.source, everything.speakers, everything.tags, everything.summary) = (true, true, true, true)
        let body = ObsidianBodyOptions(notes: true, timestamps: true)
        for format in TitleFormat.allCases {
            let note = ObsidianNoteRenderer.render(
                payload, options: ObsidianNoteOptions(frontmatter: everything, body: body, wikilinks: true), title: format.title(for: payload)
            )
            #expect(Self.leaks(in: note + ObsidianNoteRenderer.filename(template: "{title} {date}", payload: payload)) == [])
        }
        let bear = BearDestination(name: "Bear", body: body).createURL(for: payload).absoluteString
        #expect(Self.leaks(in: bear.removingPercentEncoding ?? bear) == [])
        let note = AppleNotesDestination(name: "Notes", body: body).note(for: payload)
        #expect(Self.leaks(in: note.html + note.script) == [])
    }

    @Test("what a webhook and Notion receive holds no hidden word")
    func requests() async throws {
        let hidden = try await Self.payload.hidingPersonalData(with: Self.finder).payload
        let hook = StubTransport()
        _ = try await WebhookDestination(
            name: "Hook", urlText: "https://hooks.example.org/in", includeNotes: true, environment: NetworkTestRig.environment(transport: hook)
        ).deliver(hidden)
        #expect(Self.leaks(in: await hook.bodyText(at: 0)) == [])

        let pages = StubTransport(fallback: NetworkTestRig.json(["id": "page-1", "url": "https://www.notion.so/page-1"]))
        _ = try await NotionDestination(
            name: "Notes", parentPageID: "aaaaaaaa-89ab-cdef-aaaa-456789abcdef", secretRef: "ref", includeNotes: true,
            environment: NetworkTestRig.environment(transport: pages, secrets: InMemorySecretStore(values: ["ref": "secret"]))
        ).deliver(hidden)
        let sent = await pages.requests.indices.asyncMap { await pages.bodyText(at: $0) }.joined()
        #expect(sent.contains("[NAME 1]"))
        #expect(Self.leaks(in: sent) == [])
    }

    @Test("a send that waits for its destination still hides once the setting is off, and one that can't be hidden never goes")
    func queuedSends() async throws {
        let recorder = MockDeliveryRecorder()
        let destination = MockDestination(name: "Vault", recorder: recorder)
        await recorder.setFailures(1, for: destination.id)
        let clock = TestClock()
        let isOn = Flag(true)
        let fails = Flag(false)
        let engine = DeliveryEngine(
            destinations: { [.mock(destination)] }, payload: { _ in try Self.payload }, store: DeliveryQueueStore(directory: folder), clock: clock,
            hiding: DeliveryHiding(isOn: { isOn.value }, copy: { payload in
                if fails.value { throw CancellationError() }
                return try await payload.hidingPersonalData(with: Self.finder).payload
            })
        )
        let id = try Self.payload.entryID
        let first = await engine.send(entryID: id, to: destination.id)
        #expect(first.queuedDate != nil)
        isOn.value = false
        await clock.waitForSleeper()
        let retry = await engine.timerTask(for: id, destinationID: destination.id)
        clock.advance(by: DeliveryEngine.delay(forAttempt: 1))
        await retry?.value

        let delivered = await recorder.recorded()
        #expect(delivered.count == 1)
        for payload in delivered { #expect(Self.leaks(in: String(decoding: try JSONEncoder().encode(payload), as: UTF8.self)) == []) }

        isOn.value = true
        fails.value = true
        let refused = await engine.send(entryID: id, to: destination.id)
        #expect(!refused.isDelivered)
        #expect(await recorder.recorded().count == 1)
    }

    @Test("two recordings whose hidden titles read the same never replace each other's note, and one sent again replaces its own")
    func hiddenTitlesStayApart() async throws {
        func name(_ title: String, _ id: String) async throws -> String {
            var payload = try Self.payload
            (payload.title, payload.entryID) = (title, id)
            let hidden = try await payload.hidingPersonalData(with: Self.finder).payload
            #expect(ObsidianNoteRenderer.filename(template: "{title}", payload: hidden) == "Call with [NAME 3]")
            return ObsidianNoteRenderer.filename(template: "{title}", payload: hidden, replacesNotes: true)
        }
        let first = try await name("Call with Laura Bennett", "one")
        #expect(try await name("Call with Marco Bianchi", "two") != first)
        #expect(try await name("Call with Laura Bennett", "one") == first)
        #expect(ObsidianNoteRenderer.filename(template: "{title}", payload: try Self.payload, replacesNotes: true) == Self.title)
    }

    @Test("a library CSV hides every column, and a person keeps one number from row to row")
    func csv() async throws {
        let record = MeetingRecord(
            id: "Giulia Ferri 1", title: Self.title, createdAt: Date(timeIntervalSince1970: 0), summary: Self.transcript.summary?.page(),
            transcript: Self.transcript, notes: ["0": "Giulia sembra stanca"], labels: ["Studio Aurora"], takeNotes: Self.notes
        )
        let first = await record.hidingPersonalData(with: Self.finder, after: nil)
        let second = await record.hidingPersonalData(with: Self.finder, after: first.mask)
        #expect(Self.leaks(in: MeetingCSV.write([first.record, second.record])) == [])
        #expect(first.record.transcript.segments.map(\.speaker) == second.record.transcript.segments.map(\.speaker))
    }
}

private final class Flag: @unchecked Sendable { // Written only between the engine's own awaits.
    var value: Bool
    init(_ value: Bool) { self.value = value }
}

private extension Sequence where Element: Sendable {
    func asyncMap<T: Sendable>(_ transform: (Element) async -> T) async -> [T] {
        var out: [T] = []
        for element in self { out.append(await transform(element)) }
        return out
    }
}
