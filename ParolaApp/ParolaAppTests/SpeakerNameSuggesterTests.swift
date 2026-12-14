import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// What each run handed the finder, and how many calls it made.
private actor FinderLog {
    private(set) var requests: [SpeakerNameRequest] = []
    private(set) var readers: [SpeakerNameSuggester.Reader] = []
    private(set) var calls = 0

    func record(_ request: SpeakerNameRequest, _ reader: SpeakerNameSuggester.Reader) {
        requests.append(request)
        readers.append(reader)
    }

    func called() -> Int {
        calls += 1
        return calls
    }
}

@MainActor
@Suite("Speaker name suggestions")
struct SpeakerNameSuggesterTests {

    // MARK: - The feature alone

    @MainActor
    final class FakeHost: SpeakerNameSuggesterHost {
        var selectedEntryID: LibraryEntry.ID?
        var entries: [LibraryEntry] = []
        var transcript: Transcript?
        let peopleController: PeopleController
        var meetingMeLabel = "Me"
        var features = FeatureSet.all
        var aiUnavailableReason: String?
        var summaryChoice: LanguageModelProviderChoice = .onDevice
        var cardJobsPending = 0
        let aiJobs = AIJobRegistry()
        let autoTranslation = AutoTranslationQueue()

        init(peopleController: PeopleController) {
            self.peopleController = peopleController
        }

        func libraryEntry(id: LibraryEntry.ID) -> LibraryEntry? {
            entries.first { $0.id == id }
        }

        func patchLibraryEntry(id: LibraryEntry.ID, _ edit: (inout ParolaDocument.Manifest) -> Void) {
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
            var manifest = entries[index].manifest
            edit(&manifest)
            entries[index] = LibraryEntry(id: id, bundleURL: entries[index].bundleURL, manifest: manifest)
        }

        func isAIAvailable(for task: LanguageModelTask) -> Bool { true }
        func resolvedLanguageModelChoice(for task: LanguageModelTask) -> LanguageModelProviderChoice { summaryChoice }
        func tokenBudget(for task: LanguageModelTask) -> TokenBudget { TokenBudget(for: summaryChoice) }

        func summaryModelMaker(for task: LanguageModelTask) -> (@Sendable (String?) async throws -> any LanguageModel)? {
            guard summaryChoice != .onDevice else { return nil }
            return { _ in MockLanguageModel(response: MockLanguageModelResponse(text: "[]"), clock: ContinuousClock()) }
        }
    }

    static let meeting = Transcript(
        segments: [
            TranscriptSegment(id: 0, start: 0, end: 4, text: "Morning, who have we got?", speaker: "Speaker 1"),
            TranscriptSegment(id: 1, start: 5, end: 9, text: "Hi, I'm Steve, from design.", speaker: "Speaker 2"),
            TranscriptSegment(id: 2, start: 10, end: 14, text: "Welcome, Steve.", speaker: "Speaker 1"),
        ],
        language: "en",
        modelName: "stub"
    )

    static let steve = SpeakerNameSuggestion(
        label: "Speaker 2", name: "Steve", heard: "Steve", quote: "Hi, I'm Steve", segmentID: 1, evidence: .introduction
    )

    private struct Alone {
        let suggester: SpeakerNameSuggester
        let host: FakeHost
        let library: LibraryStore
        let settings: UserSettings
        let entry: LibraryEntry
    }

    private func alone(
        _ label: String, transcript: Transcript = meeting, map: [String: UUID] = [:],
        find: @escaping @Sendable (SpeakerNameRequest, SpeakerNameSuggester.Reader, SpeakerNameFinder.Turn?) async throws -> [SpeakerNameSuggestion]
    ) async throws -> Alone {
        let folder = makeTempLibraryURL("names-\(label)")
        let library = LibraryStore(libraryURL: folder, mirrorsToSpotlight: false)
        let settings = UserSettings(defaults: temporaryDefaults())
        let people = PeopleController(
            peopleStore: PeopleStore(storageURL: folder.appendingPathComponent("People.json")),
            library: library, filePicker: TestFilePicker(), playback: TranscriptPlayback(),
            nameSuggester: SpeakerNameSuggester(library: library, settings: settings, clock: ContinuousClock())
        )
        let suggester = SpeakerNameSuggester(
            library: library, settings: settings, clock: ContinuousClock(),
            standIns: SpeakerNameSuggester.StandIns(find: find, idleCheck: .milliseconds(5))
        )
        let host = FakeHost(peopleController: people)
        suggester.connect(to: host)
        let added = try await library.add(transcript: transcript, audioSource: nil, source: .file)
        if !map.isEmpty { _ = try await library.mutateSpeakerAssignments(for: added.id) { $0 = map } }
        let entry = try await library.load(added.id).entry
        host.entries = [entry]
        return Alone(suggester: suggester, host: host, library: library, settings: settings, entry: entry)
    }

    private static func finding(_ log: FinderLog, _ found: [SpeakerNameSuggestion] = [steve])
        -> @Sendable (SpeakerNameRequest, SpeakerNameSuggester.Reader, SpeakerNameFinder.Turn?) async throws -> [SpeakerNameSuggestion] {
        { request, reader, _ in
            await log.record(request, reader)
            return found
        }
    }

    @Test("a landing reads the entry on its own, and keeps what it found with the entry")
    func runsOnItsOwn() async throws {
        let log = FinderLog()
        let setup = try await alone("own", find: Self.finding(log))

        let run = try #require(setup.suggester.transcriptLanded(in: setup.entry.id, transcript: Self.meeting))
        await run.value

        #expect(await log.requests.map(\.unnamed) == [["Speaker 1", "Speaker 2"]])
        #expect(await log.readers.first?.makeModel == nil)
        let stored = try await setup.library.load(setup.entry.id).entry.manifest.speakerNameSuggestions
        #expect(stored?.offered == [Self.steve])
        #expect(stored?.readTranscript == SpeakerNameSuggestions.key(of: Self.meeting))
        withExtendedLifetime(setup.host) {}
    }

    @Test("no run on its own with the setting off, a Summary model off this Mac, one speaker, or every speaker named")
    func onItsOwnOnlyAsRuled() async throws {
        let log = FinderLog()

        let off = try await alone("off", find: Self.finding(log))
        off.settings.suggestsSpeakerNames = false
        #expect(off.suggester.transcriptLanded(in: off.entry.id, transcript: Self.meeting) == nil)

        let remote = try await alone("remote", find: Self.finding(log))
        remote.host.summaryChoice = .cloud(provider: .openAI, model: "gpt-test")
        #expect(remote.suggester.transcriptLanded(in: remote.entry.id, transcript: Self.meeting) == nil)

        var single = Self.meeting
        for index in single.segments.indices { single.segments[index].speaker = "Speaker 1" }
        let lone = try await alone("single", transcript: single, find: Self.finding(log))
        #expect(lone.suggester.transcriptLanded(in: lone.entry.id, transcript: single) == nil)

        let named = Self.meeting.renamingSpeakers(["Speaker 1": "Ada", "Speaker 2": "Bruno"])
        let everyone = try await alone("named", transcript: named, map: ["Ada": UUID(), "Bruno": UUID()], find: Self.finding(log))
        await everyone.suggester.transcriptLanded(in: everyone.entry.id, transcript: named)?.value

        let read = try await alone("read", find: Self.finding(log))
        let key = SpeakerNameSuggestions.key(of: Self.meeting)
        _ = try await read.library.mutateSpeakerNameSuggestions(for: read.entry.id) { $0.readTranscript = key }
        read.host.entries = [try await read.library.load(read.entry.id).entry]
        await read.suggester.transcriptLanded(in: read.entry.id, transcript: Self.meeting)?.value

        #expect(await log.requests.isEmpty)
        withExtendedLifetime([off.host, remote.host, lone.host, everyone.host, read.host]) {}
    }

    @Test("Suggest Names reads on the model Summary uses, one off this Mac included")
    func askedRunsAnywhere() async throws {
        let log = FinderLog()
        let setup = try await alone("asked", find: Self.finding(log))
        setup.host.summaryChoice = .cloud(provider: .openAI, model: "gpt-test")
        setup.settings.suggestsSpeakerNames = false

        await setup.suggester.suggestNames(in: setup.entry.id)?.value

        #expect(await log.requests.count == 1)
        #expect(await log.readers.first?.makeModel != nil)
        #expect(setup.host.entries.first?.manifest.speakerNameSuggestions?.offered == [Self.steve])
        withExtendedLifetime(setup.host) {}
    }

    @Test("a run on its own waits while a card is being written, and a call it started gives way and is made again")
    func givesWay() async throws {
        let log = FinderLog()
        let setup = try await alone("way", find: { request, reader, turn in
            await log.record(request, reader)
            let turn = try #require(turn)
            _ = try await turn {
                guard await log.called() == 1 else { return [] }
                try await Task.sleep(for: .seconds(60))
                return []
            }
            return []
        })
        setup.host.cardJobsPending = 1

        let run = try #require(setup.suggester.transcriptLanded(in: setup.entry.id, transcript: Self.meeting))
        try await Task.sleep(for: .milliseconds(60))
        #expect(await log.requests.isEmpty)

        setup.host.cardJobsPending = 0
        let called = await waitUntil(timeoutMs: 5000) { await log.calls == 1 }
        #expect(called)
        setup.host.cardJobsPending = 1
        try await Task.sleep(for: .milliseconds(60))
        #expect(await log.calls == 1)
        setup.host.cardJobsPending = 0
        await run.value

        #expect(await log.calls == 2)
        #expect(await log.requests.count == 1)
        withExtendedLifetime(setup.host) {}
    }

    // MARK: - In the app

    private func makeModel(_ label: String, found: [SpeakerNameSuggestion] = [steve]) -> AppModel {
        let standIns = PeopleController.StandIns(nameSuggestions: SpeakerNameSuggester.StandIns(find: { _, _, _ in found }))
        return AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label), peopleStandIns: standIns)
    }

    private func openMeeting(_ model: AppModel, guests: [SpeakerCandidate]? = nil) async throws -> LibraryEntry {
        let store = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        let entry = try await store.add(transcript: Self.meeting, audioSource: nil, speakerCandidates: guests)
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        try await PeopleTestSupport.open(model, entry: entry)
        return entry
    }

    @Test("nothing is named before Use; Use names the speaker as a hand pick does, and Undo takes it back")
    func useAndUndo() async throws {
        let model = makeModel("names-use")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let entry = try await openMeeting(model)
        let suggester = model.peopleController.nameSuggester

        await suggester.suggestNames(in: entry.id)?.value
        let suggestion = try #require(suggester.suggestion(for: "Speaker 2"))
        #expect(model.peopleController.people.isEmpty)
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"])

        await suggester.use(suggestion)
        await suggester.awaitSettled()

        let steve = try #require(model.peopleController.person(named: "Steve"))
        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Steve", "Speaker 1"])
        #expect(model.peopleController.speakerAssignments == ["Steve": steve.id])
        #expect(undo.undoActionName == "Assign Speaker")
        #expect(suggester.suggestion(for: "Speaker 2") == nil)
        #expect(model.libraryEntry(id: entry.id)?.manifest.speakerNameSuggestions?.offered == [])

        undo.undo()
        await model.peopleController.awaitSpeakerAssignmentWrites()
        await suggester.awaitSettled()

        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"])
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(suggester.suggestion(for: "Speaker 2") == suggestion)
    }

    @Test("Use on a guest's name names the speaker after the guest, with the guest's email")
    func useAGuest() async throws {
        let guestSteve = SpeakerNameSuggestion(
            label: "Speaker 2", name: "Steve Rogers", heard: "Steve", quote: "Hi, I'm Steve", segmentID: 1, evidence: .introduction
        )
        let model = makeModel("names-guest", found: [guestSteve])
        let entry = try await openMeeting(model, guests: [SpeakerCandidate(name: "Steve Rogers", email: "steve@example.com")])
        let suggester = model.peopleController.nameSuggester

        await suggester.suggestNames(in: entry.id)?.value
        await suggester.use(try #require(suggester.suggestion(for: "Speaker 2")))

        let person = try #require(model.peopleController.person(named: "Steve Rogers"))
        #expect(person.emails == ["steve@example.com"])
        #expect(model.peopleController.speakerAssignments == ["Steve Rogers": person.id])
    }

    @Test("Dismiss takes the suggestion away for good, across a reopen and another run")
    func dismissStays() async throws {
        let model = makeModel("names-dismiss")
        let entry = try await openMeeting(model)
        let suggester = model.peopleController.nameSuggester
        await suggester.suggestNames(in: entry.id)?.value

        await suggester.dismiss(try #require(suggester.suggestion(for: "Speaker 2")))?.value
        #expect(suggester.suggestion(for: "Speaker 2") == nil)

        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        try await PeopleTestSupport.open(model, entry: entry)
        await suggester.suggestNames(in: entry.id)?.value

        #expect(suggester.suggestion(for: "Speaker 2") == nil)
        let stored = try await LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil).load(entry.id)
        #expect(stored.entry.manifest.speakerNameSuggestions?.dismissed == [DismissedSpeakerName(label: "Speaker 2", name: "Steve")])
        #expect(stored.entry.manifest.speakerNameSuggestions?.offered == [])
    }

    @Test("a suggestion goes when its speaker is named by hand")
    func namedByHand() async throws {
        let model = makeModel("names-hand")
        let entry = try await openMeeting(model)
        let suggester = model.peopleController.nameSuggester
        await suggester.suggestNames(in: entry.id)?.value

        await model.peopleController.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Bob")
        await suggester.awaitSettled()

        #expect(suggester.suggestion(for: "Speaker 2") == nil)
        #expect(suggester.suggestion(for: "Bob") == nil)
        #expect(try await model.library.load(entry.id).entry.manifest.speakerNameSuggestions?.offered == [])
    }

    @Test("a suggestion goes when its speaker is named by voice, which renames without an undo step")
    func namedByVoice() async throws {
        let model = makeModel("names-voice")
        let entry = try await openMeeting(model)
        let suggester = model.peopleController.nameSuggester
        await suggester.suggestNames(in: entry.id)?.value
        let bob = UUID()
        let current = try #require(model.transcript)

        model.applyTranscriptEdit(
            current.renamingSpeakers(["Speaker 2": "Bob"]), actionName: "Assign Speaker",
            assignments: SpeakerAssignmentEdit(assign: ["Bob": bob]), undoable: false
        )
        await model.peopleController.awaitSpeakerAssignmentWrites()
        await suggester.awaitSettled()

        #expect(suggester.suggestion(for: "Speaker 2") == nil)
        #expect(try await model.library.load(entry.id).entry.manifest.speakerNameSuggestions?.offered == [])
    }

    @Test("an entry whose manifest has no suggestions, or one this build can't read, opens as before")
    func oldManifestOpens() async throws {
        let model = makeModel("names-old")
        let entry = try await openMeeting(model)
        #expect(model.peopleController.nameSuggester.suggestion(for: "Speaker 2") == nil)

        let manifestURL = entry.bundleURL.appendingPathComponent("manifest.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        object["speakerNameSuggestions"] = "written by a newer Parola"
        try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        try await PeopleTestSupport.open(model, entry: entry)

        #expect(model.transcript?.segments.count == 3)
        #expect(model.libraryEntry(id: entry.id)?.manifest.speakerNameSuggestions == nil)
    }

    @Test("a suggestion reaches no export and no copy of the bundle")
    func staysInTheApp() async throws {
        let guestSteve = SpeakerNameSuggestion(
            label: "Speaker 2", name: "Steve Rogers", heard: "Steve", quote: "Hi, I'm Steve", segmentID: 1, evidence: .introduction
        )
        let model = makeModel("names-export", found: [guestSteve])
        let entry = try await openMeeting(model, guests: [SpeakerCandidate(name: "Steve Rogers")])
        await model.peopleController.nameSuggester.suggestNames(in: entry.id)?.value
        #expect(model.peopleController.nameSuggester.suggestion(for: "Speaker 2") != nil)

        for format in [ExportFormat.txt, .md, .srt, .json] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("names-\(UUID().uuidString).\(format.rawValue)")
            defer { try? FileManager.default.removeItem(at: url) }
            try await model.exportTranscript(spec: .standard(for: format), to: url)
            let written = try String(contentsOf: url, encoding: .utf8)
            #expect(written.contains("I'm Steve"))
            #expect(!written.contains("Rogers"))
        }

        let copy = try LibraryEntryDragItem(id: entry.id, title: "Meeting", bundleURL: entry.bundleURL).writeCopy()
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let manifest = try String(contentsOf: copy.appendingPathComponent("manifest.json"), encoding: .utf8)
        #expect(!manifest.contains("Rogers"))
        #expect(!manifest.contains("speakerNameSuggestions"))
    }
}
