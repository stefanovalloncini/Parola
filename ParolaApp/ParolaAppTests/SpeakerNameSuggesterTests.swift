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
        var appleIntelligenceAvailable = true
        var summaryChoice: LanguageModelProviderChoice = .onDevice
        let aiJobs = AIJobRegistry()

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

        func isAIAvailable(for task: LanguageModelTask) -> Bool {
            resolvedLanguageModelChoice(for: task) != .onDevice || appleIntelligenceAvailable
        }

        func resolvedLanguageModelChoice(for task: LanguageModelTask) -> LanguageModelProviderChoice { summaryChoice }
        func languageModelIsLoaded(_ choice: LanguageModelProviderChoice) -> Bool { true }
        func tokenBudget(for task: LanguageModelTask) -> TokenBudget { TokenBudget(for: summaryChoice) }

        func makeLanguageModel(
            choice: LanguageModelProviderChoice, task: LanguageModelTask, instructions: String?, keyStore: (any APIKeyStore)?,
            about transcript: Transcript?
        ) async throws -> any LanguageModel {
            MockLanguageModel(response: MockLanguageModelResponse(text: "[]"), clock: ContinuousClock())
        }
    }

    nonisolated static let meeting = Transcript(
        segments: [
            TranscriptSegment(id: 0, start: 0, end: 4, text: "Morning, who have we got?", speaker: "Speaker 1"),
            TranscriptSegment(id: 1, start: 5, end: 9, text: "Hi, I'm Steve, from design.", speaker: "Speaker 2"),
            TranscriptSegment(id: 2, start: 10, end: 14, text: "Welcome, Steve.", speaker: "Speaker 1"),
        ],
        language: "en",
        modelName: "stub"
    )

    nonisolated static let steve = SpeakerNameSuggestion(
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
        _ label: String, transcript: Transcript = meeting, map: [String: UUID] = [:], callLimit: Duration = .seconds(60),
        find: @escaping @Sendable (SpeakerNameRequest, SpeakerNameSuggester.Reader, @escaping SpeakerNameFinder.Turn) async throws -> [SpeakerNameSuggestion]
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
            standIns: SpeakerNameSuggester.StandIns(find: find, idleCheck: .milliseconds(5), callLimit: callLimit)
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
        -> @Sendable (SpeakerNameRequest, SpeakerNameSuggester.Reader, @escaping SpeakerNameFinder.Turn) async throws -> [SpeakerNameSuggestion] {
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

    @Test("no run on its own with the setting off, AI off, Apple Intelligence away, a Summary model off this Mac, one speaker, or every speaker named")
    func onItsOwnOnlyAsRuled() async throws {
        let log = FinderLog()

        let off = try await alone("off", find: Self.finding(log))
        off.settings.suggestsSpeakerNames = false
        #expect(off.suggester.transcriptLanded(in: off.entry.id, transcript: Self.meeting) == nil)

        let noAI = try await alone("noai", find: Self.finding(log))
        noAI.host.features = FeatureSet(enabled: Set(ParolaFeature.allCases).subtracting([.ai]))
        #expect(noAI.suggester.transcriptLanded(in: noAI.entry.id, transcript: Self.meeting) == nil)

        let away = try await alone("away", find: Self.finding(log))
        away.host.appleIntelligenceAvailable = false
        #expect(away.suggester.transcriptLanded(in: away.entry.id, transcript: Self.meeting) == nil)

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
        withExtendedLifetime([off.host, noAI.host, away.host, remote.host, lone.host, everyone.host, read.host]) {}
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
        #expect(await log.readers.first?.choice.isRemote == true)
        #expect(setup.host.entries.first?.manifest.speakerNameSuggestions?.offered == [Self.steve])
        withExtendedLifetime(setup.host) {}
    }

    @Test("a run asked to stay on this Mac reads nothing once Summary has moved off it while the run waited")
    func localOnlyRunStops() async throws {
        let log = FinderLog()
        let setup = try await alone("local-only", find: Self.finding(log))

        let run = try #require(setup.suggester.suggestNames(in: setup.entry.id, localOnly: true))
        setup.host.summaryChoice = .cloud(provider: .openAI, model: "gpt-test")
        await run.value

        #expect(await log.requests.isEmpty)
        #expect(setup.suggester.stoppedOffThisMac == [setup.entry.id])
        withExtendedLifetime(setup.host) {}
    }

    @Test("a call with no answer in time ends the run as failed, and the next run goes on")
    func callTimeLimit() async throws {
        let log = FinderLog()
        let setup = try await alone("limit", callLimit: .milliseconds(100), find: { request, reader, turn in
            await log.record(request, reader)
            let first = await log.called() == 1
            _ = try await turn {
                if first { try? await Task.sleep(for: .seconds(30)) }
                return []
            }
            return first ? [] : [Self.steve]
        })
        setup.host.selectedEntryID = setup.entry.id
        setup.host.transcript = Self.meeting

        await setup.suggester.suggestNames(in: setup.entry.id)?.value
        #expect(setup.suggester.openEntryNote?.failed == true)
        #expect(setup.suggester.openEntryNote?.message.contains("No answer within a minute.") == true)

        await setup.suggester.suggestNames(in: setup.entry.id)?.value
        #expect(setup.suggester.openEntryNote == nil)
        #expect(setup.host.entries.first?.manifest.speakerNameSuggestions?.offered == [Self.steve])
        withExtendedLifetime(setup.host) {}
    }

    @Test("a run that finds nothing keeps the suggestions that still hold")
    func findingNothingKeepsWhatHolds() async throws {
        let log = FinderLog()
        let setup = try await alone("keep", find: { request, reader, _ in
            await log.record(request, reader)
            return await log.requests.count == 1 ? [Self.steve] : []
        })
        await setup.suggester.suggestNames(in: setup.entry.id)?.value
        await setup.suggester.suggestNames(in: setup.entry.id)?.value

        #expect(await log.requests.count == 2)
        #expect(setup.host.entries.first?.manifest.speakerNameSuggestions?.offered == [Self.steve])
        #expect(try await setup.library.load(setup.entry.id).entry.manifest.speakerNameSuggestions?.offered == [Self.steve])
        withExtendedLifetime(setup.host) {}
    }

    @Test("a run on its own waits while another AI job of the app's runs, and a call it started gives way and is made again")
    func givesWay() async throws {
        let log = FinderLog()
        let setup = try await alone("way", find: { request, reader, turn in
            await log.record(request, reader)
            _ = try await turn {
                guard await log.called() == 1 else { return [] }
                try await Task.sleep(for: .seconds(60))
                return []
            }
            return []
        })
        setup.host.aiJobs.begin()

        let run = try #require(setup.suggester.transcriptLanded(in: setup.entry.id, transcript: Self.meeting))
        try await Task.sleep(for: .milliseconds(60))
        #expect(await log.requests.isEmpty)

        setup.host.aiJobs.end()
        let called = await waitUntil(timeoutMs: 5000) { await log.calls == 1 }
        #expect(called)
        let chat = setup.host.aiJobs.counted(
            MockLanguageModel(response: MockLanguageModelResponse(text: "ok", delayMs: 300), clock: ContinuousClock())
        )
        let reply = Task { try await chat.respond(to: "hello") }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await log.calls == 1)
        _ = try await reply.value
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

    @Test("a suggestion goes when its speaker is named by voice")
    func namedByVoice() async throws {
        let model = makeModel("names-voice")
        let fake = FakeVoiceSampling()
        model.speakerVoices.sampling = fake
        model.settings.voiceRecognitionEnabled = true
        let bob = try await VoiceTestSupport.person(model, "Bob", voice: 1)
        let entry = try await VoiceTestSupport.seed(model, transcript: Self.meeting)
        try await VoiceTestSupport.open(model, entry)
        let suggester = model.peopleController.nameSuggester
        await suggester.suggestNames(in: entry.id)?.value
        #expect(suggester.suggestion(for: "Speaker 2") != nil)
        fake.hear("Speaker 2", as: VoiceTestSupport.voice(1))

        model.nameSpeakersByVoice(afterDetectingIn: entry.id)
        await model.awaitVoiceWork()
        await suggester.awaitSettled()

        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Bob", "Speaker 1"])
        #expect(model.voiceNames(inEntry: entry.id)[bob.id] != nil)
        #expect(suggester.suggestion(for: "Speaker 2") == nil)
        #expect(try await model.library.load(entry.id).entry.manifest.speakerNameSuggestions?.offered == [])
    }

    @Test("a landing starts the run on its own")
    func landingStartsARun() async throws {
        let log = FinderLog()
        let standIns = PeopleController.StandIns(nameSuggestions: SpeakerNameSuggester.StandIns(
            find: Self.finding(log), idleCheck: .milliseconds(5)
        ))
        let model = AppModel(
            skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("names-landing"), peopleStandIns: standIns
        )
        model.aiUnavailableReason = nil
        model.settings.generatesCardMetadata = false

        let entry = try await model.land(RunLanding(kind: .file, transcript: Self.meeting)).value
        await model.awaitLandingSteps()
        let ran = await waitUntil(timeoutMs: 10_000) { await log.requests.count == 1 }

        #expect(ran)
        #expect(await log.requests.first?.unnamed == ["Speaker 1", "Speaker 2"])
        let read = await waitUntil(timeoutMs: 10_000) {
            (try? await model.library.load(entry.id).entry.manifest.speakerNameSuggestions?.readTranscript) != nil
        }
        #expect(read)
    }

    @Test("the bridge reads for names only while Summary's model stays on this Mac")
    func bridgeStaysOnThisMac() async throws {
        let bootstrap = AppBootstrap(
            mode: .test, library: makeTempLibraryURL("names-bridge"), defaultsOverride: temporaryDefaults(), sideEffects: [],
            filePicker: SystemFilePicker(), enabledFeaturesOverride: Set(ParolaFeature.allCases), apiKeyStore: InMemoryAPIKeyStore(),
            peopleStandIns: PeopleController.StandIns(nameSuggestions: SpeakerNameSuggester.StandIns(find: { _, _, _ in [Self.steve] }))
        )
        let model = AppModel(bootstrap: bootstrap)
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let command = try #require(server.peopleCommands().first { $0.name == "suggestSpeakerNames" })
        let entry = try await openMeeting(model)

        let service = AIServiceConfig(kind: .openAI, name: "OpenAI", endpoint: nil, model: "gpt-4o-mini")
        model.acknowledgeRemoteAI()
        model.setAIServices(model.aiServices + [service])
        model.setLanguageModel(service.choice, for: .summary)
        let refused = await #expect(throws: AutomationError.self) {
            try await command.handler(try command.validate(AutomationArgs([:])), context)
        }
        #expect("\(String(describing: refused))".contains("this Mac"))
        #expect(model.peopleController.nameSuggester.suggestion(for: "Speaker 2") == nil)

        model.setLanguageModel(.onDevice, for: .summary)
        let reply = try await command.handler(try command.validate(AutomationArgs(["entryID": .string(entry.id)])), context)
        #expect(reply == .object(["entryID": .string(entry.id), "suggestedFor": .array([.string("Speaker 2")])]))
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

    @Test("a copy of the bundle dragged out of the app leaves the suggestions behind")
    func staysInTheApp() async throws {
        let guestSteve = SpeakerNameSuggestion(
            label: "Speaker 2", name: "Steve Rogers", heard: "Steve", quote: "Hi, I'm Steve", segmentID: 1, evidence: .introduction
        )
        let model = makeModel("names-export", found: [guestSteve])
        let entry = try await openMeeting(model, guests: [SpeakerCandidate(name: "Steve Rogers")])
        await model.peopleController.nameSuggester.suggestNames(in: entry.id)?.value
        #expect(model.peopleController.nameSuggester.suggestion(for: "Speaker 2") != nil)

        let copy = try LibraryEntryDragItem(id: entry.id, title: "Meeting", bundleURL: entry.bundleURL).writeCopy()
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        let manifest = try String(contentsOf: copy.appendingPathComponent("manifest.json"), encoding: .utf8)
        #expect(!manifest.contains("Rogers"))
        #expect(!manifest.contains("speakerNameSuggestions"))
    }
}
