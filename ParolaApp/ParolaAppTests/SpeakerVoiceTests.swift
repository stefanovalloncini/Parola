import AVFoundation
import Foundation
import os
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

/// Hears each speaker label as a fixed voice and records every call.
final class FakeVoiceSampling: SpeakerVoiceSampling {
    struct Call: Equatable, Sendable {
        let speaker: String
        let entryID: String
        let channel: VoiceChannel
        let source: VoiceSource
    }

    struct Refused: Error {}

    private struct State {
        var voices: [String: [Float]] = [:]
        var calls: [Call] = []
        var batches = 0
        var holding = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var installed = true
        var refusesDownload = false
        var downloads = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func hear(_ speaker: String, as voice: [Float]) {
        state.withLock { $0.voices[speaker] = voice }
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var batches: Int { state.withLock { $0.batches } }
    var downloads: Int { state.withLock { $0.downloads } }

    func removeModel(refusingDownload: Bool = false) {
        state.withLock { state in
            state.installed = false
            state.refusesDownload = refusingDownload
        }
    }

    func hold() {
        state.withLock { $0.holding = true }
    }

    func release() {
        let waiting = state.withLock { state in
            state.holding = false
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }

    func sample(
        speaker: String, in transcript: Transcript, audioURL: URL, channel: VoiceChannel, entryID: String,
        source: VoiceSource
    ) async -> VoiceSample? {
        state.withLock { $0.calls.append(Call(speaker: speaker, entryID: entryID, channel: channel, source: source)) }
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                guard state.holding else { return true }
                state.waiting.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
        guard let voice = state.withLock({ $0.voices[speaker] }) else { return nil }
        return VoiceSample(embedding: voice, seconds: 30, entryID: entryID, speaker: speaker, source: source)
    }

    @MainActor func withBatch(_ body: @MainActor () async -> Void) async {
        state.withLock { $0.batches += 1 }
        await body()
    }

    func modelInstalled() -> Bool { state.withLock { $0.installed } }

    func downloadModel() async throws {
        let refused = state.withLock { state in
            state.downloads += 1
            if !state.refusesDownload { state.installed = true }
            return state.refusesDownload
        }
        if refused { throw Refused() }
    }
}

/// Holds whatever waits on it until it is opened.
final class VoiceTestLatch: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (open: false, waiting: [CheckedContinuation<Void, Never>]()))

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state in
                guard !state.open else { return true }
                state.waiting.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func open() {
        let waiting = state.withLock { state in
            state.open = true
            defer { state.waiting = [] }
            return state.waiting
        }
        for continuation in waiting { continuation.resume() }
    }
}

@MainActor
enum VoiceTestSupport {
    static func voice(_ index: Int) -> [Float] {
        (0..<VoiceSample.dimension).map { $0 == index ? 1 : 0 }
    }

    static func makeModel(_ label: String) -> (AppModel, FakeVoiceSampling) {
        let model = PeopleTestSupport.makeModel("voices-\(label)")
        let fake = FakeVoiceSampling()
        model.speakerVoices.sampling = fake
        model.settings.voiceRecognitionEnabled = true
        return (model, fake)
    }

    static func transcript(_ speakers: [String] = ["Speaker 1", "Speaker 2", "Speaker 1"]) -> Transcript {
        Transcript(
            segments: speakers.enumerated().map { index, speaker in
                TranscriptSegment(id: index, start: Double(index * 10), end: Double(index * 10 + 9), text: "line \(index)", speaker: speaker)
            },
            language: "en",
            modelName: "stub",
            durationSeconds: Double(speakers.count * 10)
        )
    }

    static func audioFile(stereo: Bool = false) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-voices-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("take.wav")
        if stereo {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2))
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600))
            buffer.frameLength = 1_600
            try file.write(from: buffer)
        } else {
            try Data("RIFFfakeaudio".utf8).write(to: url)
        }
        return url
    }

    static func seed(
        _ model: AppModel, transcript: Transcript = transcript(), audio: Bool = true, stereo: Bool = false,
        source: EntrySource = .file
    ) async throws -> LibraryEntry {
        let entry = try await model.library.add(
            transcript: transcript, audioSource: audio ? try audioFile(stereo: stereo) : nil, source: source
        )
        await model.refreshLibraryAndWait()
        return entry
    }

    static func open(_ model: AppModel, _ entry: LibraryEntry) async throws {
        try await PeopleTestSupport.open(model, entry: entry)
    }

    static func person(_ model: AppModel, _ name: String, voice: Int? = nil) async throws -> Person {
        await model.peopleController.addPerson(named: name)
        let person = try #require(model.peopleController.person(named: name))
        if let voice {
            let sample = VoiceSample(
                embedding: Self.voice(voice), seconds: 30, entryID: "elsewhere-\(name)", speaker: name, source: .file
            )
            await model.withVoiceStore { await $0.add(sample, for: person.id) }
            await model.refreshVoiceMirrors()
        }
        return person
    }

    static func entriesWithSample(of person: UUID, in model: AppModel) async -> [String] {
        await model.withVoiceStore { await $0.samples(for: person).map(\.entryID) }.filter { !$0.hasPrefix("elsewhere-") }
    }
}

@MainActor
@Suite("Speaker voices: learning", .serialized)
struct SpeakerVoiceLearningTests {

    @Test("naming a speaker stores one sample for that person from this entry, and undo takes it away")
    func namingLearnsAndUndoForgets() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-undo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        fake.hear("Anna", as: VoiceTestSupport.voice(2))
        let entry = try await VoiceTestSupport.seed(model)
        try await VoiceTestSupport.open(model, entry)

        await model.peopleController.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Anna")
        await model.awaitVoiceWork()
        let anna = try #require(model.peopleController.person(named: "Anna"))
        let learned = await VoiceTestSupport.entriesWithSample(of: anna.id, in: model)
        #expect(learned == [entry.id])
        #expect(fake.calls.map(\.speaker) == ["Anna"])
        #expect(model.peopleWithVoice == [anna.id])

        undo.undo()
        await model.awaitVoiceWork()
        let afterUndo = await VoiceTestSupport.entriesWithSample(of: anna.id, in: model)
        #expect(afterUndo.isEmpty)
    }

    @Test("unassigning a person drops the sample their speaker gave")
    func unassignForgets() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-unassign")
        fake.hear("Anna", as: VoiceTestSupport.voice(2))
        let entry = try await VoiceTestSupport.seed(model)
        try await VoiceTestSupport.open(model, entry)
        await model.peopleController.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Anna")
        await model.awaitVoiceWork()
        let anna = try #require(model.peopleController.person(named: "Anna"))

        await model.peopleController.unassignSpeaker(label: "Anna")
        await model.awaitVoiceWork()

        let learned = await VoiceTestSupport.entriesWithSample(of: anna.id, in: model)
        #expect(learned.isEmpty)
    }

    @Test("a person whose recognition is off is not learned")
    func recognitionOffIsNotLearned() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-off")
        fake.hear("Anna", as: VoiceTestSupport.voice(2))
        let anna = try await VoiceTestSupport.person(model, "Anna")
        await model.setVoiceRecognition(false, for: anna.id)
        let entry = try await VoiceTestSupport.seed(model)
        try await VoiceTestSupport.open(model, entry)

        await model.peopleController.assignSpeaker(label: "Speaker 2", to: anna)
        await model.awaitVoiceWork()

        #expect(fake.calls.isEmpty)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).isEmpty)
        #expect(model.peopleNotRecognized == [anna.id])
    }

    @Test("the Me side of a two-channel meeting is never learned; the far side is read from the left channel")
    func meSideIsNotLearned() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-me")
        fake.hear("Stefano", as: VoiceTestSupport.voice(1))
        fake.hear("Anna", as: VoiceTestSupport.voice(2))
        let me = try await VoiceTestSupport.person(model, "Stefano")
        await model.peopleController.setMePerson(me.id)
        let entry = try await VoiceTestSupport.seed(
            model, transcript: VoiceTestSupport.transcript(["Stefano", "Speaker 1", "Stefano"]), stereo: true,
            source: .systemAudio
        )
        try await VoiceTestSupport.open(model, entry)

        await model.peopleController.assignSpeaker(label: "Stefano", to: me)
        await model.peopleController.assignSpeaker(label: "Speaker 1", toNewPersonNamed: "Anna")
        await model.awaitVoiceWork()

        #expect(fake.calls == [.init(speaker: "Anna", entryID: entry.id, channel: .left, source: .farSide)])
        #expect(await VoiceTestSupport.entriesWithSample(of: me.id, in: model).isEmpty)
    }

    @Test("with the switch off nothing is sampled")
    func switchOffSamplesNothing() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-switch")
        model.settings.voiceRecognitionEnabled = false
        fake.hear("Anna", as: VoiceTestSupport.voice(2))
        let entry = try await VoiceTestSupport.seed(model)
        try await VoiceTestSupport.open(model, entry)

        await model.peopleController.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Anna")
        await model.awaitVoiceWork()

        #expect(fake.calls.isEmpty)
    }

    @Test("a one-channel Mac-audio take is heard as the far side")
    func monoMacAudioIsFarSide() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-mono-mac")
        fake.hear("Anna", as: VoiceTestSupport.voice(2))
        let entry = try await VoiceTestSupport.seed(model, source: .systemAudio)
        try await VoiceTestSupport.open(model, entry)

        await model.peopleController.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Anna")
        await model.awaitVoiceWork()

        #expect(fake.calls == [.init(speaker: "Anna", entryID: entry.id, channel: .mixed, source: .farSide)])
    }

    @Test("renaming a person keeps the sample their entry gave and hears nothing again")
    func renameKeepsTheSample() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-rename")
        fake.hear("Anna", as: VoiceTestSupport.voice(2))
        let entry = try await VoiceTestSupport.seed(model)
        try await VoiceTestSupport.open(model, entry)
        await model.peopleController.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Anna")
        await model.awaitVoiceWork()
        let anna = try #require(model.peopleController.person(named: "Anna"))

        await model.peopleController.renamePerson(anna.id, to: "Anna Rossi")
        await model.awaitVoiceWork()

        #expect(fake.calls.map(\.speaker) == ["Anna"])
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model) == [entry.id])
    }

    @Test("a sample stays while its entry's audio can't be found")
    func missingAudioKeepsTheSample() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-missing-audio")
        fake.hear("Anna", as: VoiceTestSupport.voice(2))
        let entry = try await VoiceTestSupport.seed(model)
        try await VoiceTestSupport.open(model, entry)
        await model.peopleController.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Anna")
        await model.awaitVoiceWork()
        let anna = try #require(model.peopleController.person(named: "Anna"))
        let stored = try #require(model.libraryEntry(id: entry.id))
        try FileManager.default.removeItem(at: try AppModel.storedAudioURL(of: stored))

        await model.peopleController.assignSpeaker(label: "Speaker 1", toNewPersonNamed: "Bruno")
        await model.awaitVoiceWork()

        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model) == [entry.id])
    }

    @Test("reconciles over many entries hear one entry at a time")
    func reconcilesRunOneAtATime() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-serial")
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        let anna = try await VoiceTestSupport.person(model, "Anna")
        model.settings.voiceRecognitionEnabled = false
        var entries: [LibraryEntry] = []
        for _ in 0..<2 {
            let entry = try await VoiceTestSupport.seed(model, transcript: VoiceTestSupport.transcript(["Anna"]))
            try await VoiceTestSupport.open(model, entry)
            await model.peopleController.assignSpeaker(label: "Anna", to: anna)
            entries.append(entry)
        }
        await model.awaitVoiceWork()
        model.settings.voiceRecognitionEnabled = true
        fake.hold()

        for entry in entries { model.requestVoiceReconcile(entry.id) }
        let started = await waitUntil { !fake.calls.isEmpty }
        #expect(started)
        await settle(for: .milliseconds(300))
        let heardTogether = fake.calls.count
        fake.release()
        await model.awaitVoiceWork()

        #expect(heardTogether == 1)
        #expect(Set(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model)) == Set(entries.map(\.id)))
    }
}

@MainActor
@Suite("Speaker voices: naming", .serialized)
struct SpeakerVoiceNamingTests {

    private func landFile(
        _ model: AppModel, transcript: Transcript = VoiceTestSupport.transcript(), kind: RunLanding.Kind = .file,
        audio: URL? = nil
    ) async throws -> LibraryEntry {
        let source = try audio ?? VoiceTestSupport.audioFile()
        if model.selectedEntryID == nil { model.transcript = transcript }
        let entry = try await model.land(RunLanding(kind: kind, transcript: transcript, audioSource: source)).value
        await model.awaitLandingSteps()
        await model.awaitVoiceWork()
        return entry
    }

    @Test("a landing whose Speaker 1 sounds like Anna lands as Anna, marked, mapped, and not undoable")
    func landingNamesByVoice() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-land")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 2", as: VoiceTestSupport.voice(9))
        fake.hear("Anna", as: VoiceTestSupport.voice(1))

        let entry = try await landFile(model)

        let stored = try await model.library.load(entry.id)
        #expect(stored.document.transcript.segments.map(\.speaker) == ["Anna", "Speaker 2", "Anna"])
        #expect(stored.entry.speakerAssignments == ["Anna": anna.id])
        #expect(model.voiceNames(inEntry: entry.id)[anna.id]?.previousSpeaker == "Speaker 1")
        #expect(model.transcript?.segments.map(\.speaker) == ["Anna", "Speaker 2", "Anna"])
        #expect(undo.canUndo == false)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).isEmpty, "a voice name teaches nothing")
    }

    @Test("a speaker the user named, a person already in the map and Unknown are left alone")
    func namedSpeakersStay() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-stay")
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        _ = try await VoiceTestSupport.person(model, "Bruno", voice: 2)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 2", as: VoiceTestSupport.voice(2))
        fake.hear("Unknown", as: VoiceTestSupport.voice(2))
        let entry = try await VoiceTestSupport.seed(
            model, transcript: VoiceTestSupport.transcript(["Speaker 1", "Carla", "Speaker 2", "Unknown"])
        )
        try await VoiceTestSupport.open(model, entry)
        await model.peopleController.assignSpeaker(label: "Speaker 2", to: anna)
        await model.awaitVoiceWork()

        model.nameSpeakersByVoice(afterDetectingIn: entry.id)
        await model.awaitVoiceWork()

        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Carla", "Anna", "Unknown"])
        #expect(!fake.calls.map(\.speaker).contains("Unknown"))
        #expect(!fake.calls.map(\.speaker).contains("Carla"))
        #expect(model.voiceNames(inEntry: entry.id).isEmpty)
    }

    @Test("a conversation and a subtitle import are never matched")
    func conversationsAndSubtitlesAreNotMatched() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-never")
        _ = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))

        var conversation = RunLanding(
            kind: .file, transcript: VoiceTestSupport.transcript(), audioSource: try VoiceTestSupport.audioFile()
        )
        conversation.conversationSpeakers = ["Speaker 1", "Speaker 2"]
        _ = try await model.land(conversation).value
        await model.awaitLandingSteps()
        _ = try await model.land(RunLanding(kind: .subtitles, transcript: VoiceTestSupport.transcript())).value
        await model.awaitLandingSteps()
        await model.awaitVoiceWork()

        #expect(fake.calls.isEmpty)
    }

    @Test("with the switch off a landing samples nothing")
    func switchOffMatchesNothing() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-off")
        _ = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        model.settings.voiceRecognitionEnabled = false

        let entry = try await landFile(model)

        #expect(fake.calls.isEmpty)
        #expect(try await model.library.load(entry.id).document.transcript.segments.first?.speaker == "Speaker 1")
    }

    @Test("names found within the deadline are in the landing's export; names found after it are written later")
    func deadlineOrdersTheExport() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-deadline")
        model.sweptFolders = { [] }
        model.autoExportRules = [
            AutoExportRule(sourceExtensions: ["wav"], presetIDs: [ExportPreset.builtIn(for: .txt)!.id])
        ]
        _ = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))

        let quick = try VoiceTestSupport.audioFile()
        _ = try await landFile(model, audio: quick)
        let quickExport = try String(contentsOf: quick.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)
        #expect(quickExport.contains("Anna"))
        #expect(!quickExport.contains("Speaker 1"))

        model.speakerVoices.deadline = .milliseconds(50)
        fake.hold()
        let slow = try VoiceTestSupport.audioFile()
        let entry = try await model.land(RunLanding(kind: .file, transcript: VoiceTestSupport.transcript(), audioSource: slow)).value
        await model.awaitLandingSteps()
        let slowExport = try String(contentsOf: slow.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)
        #expect(slowExport.contains("Speaker 1"))
        fake.release()
        await model.awaitVoiceWork()
        #expect(try await model.library.load(entry.id).document.transcript.segments.first?.speaker == "Anna")
    }

    @Test("Detect Speakers Again drops the marks, keeps the rejections and matches again")
    func detectAgainMatchesAgain() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-detect")
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        let bruno = try await VoiceTestSupport.person(model, "Bruno", voice: 2)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 2", as: VoiceTestSupport.voice(2))
        let entry = try await landFile(model)
        try await VoiceTestSupport.open(model, entry)
        #expect(Set(model.voiceNames(inEntry: entry.id).keys) == [anna.id, bruno.id])
        await model.rejectVoiceName(person: bruno.id)
        await model.awaitVoiceWork()

        model.speakerRelabelerOverride = { transcript, _, _ in
            var labelled = transcript
            for index in labelled.segments.indices { labelled.segments[index].speaker = index == 1 ? "Speaker 2" : "Speaker 1" }
            return labelled
        }
        model.detectSpeakersAgain(count: 2)
        await model.relabelTask?.value
        await model.awaitVoiceWork()

        #expect(model.transcript?.segments.map(\.speaker) == ["Anna", "Speaker 2", "Anna"])
        #expect(Set(model.voiceNames(inEntry: entry.id).keys) == [anna.id])
        #expect(await model.withVoiceStore { await $0.state(for: entry.id).rejected } == [bruno.id])
    }

    @Test("Transcribe Again drops the marks, keeps the rejections and matches again")
    func transcribeAgainMatchesAgain() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-rerun")
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        let bruno = try await VoiceTestSupport.person(model, "Bruno", voice: 2)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 2", as: VoiceTestSupport.voice(2))
        let entry = try await landFile(model)
        try await VoiceTestSupport.open(model, entry)
        await model.rejectVoiceName(person: bruno.id)
        await model.awaitVoiceWork()

        _ = try await model.land(.rerun(of: entry.id, transcript: VoiceTestSupport.transcript(), clearingNotes: [:])).value
        await model.awaitLandingSteps()
        await model.awaitVoiceWork()

        let stored = try await model.library.load(entry.id)
        #expect(stored.document.transcript.segments.map(\.speaker) == ["Anna", "Speaker 2", "Anna"])
        #expect(stored.entry.speakerAssignments == ["Anna": anna.id])
        #expect(Set(model.voiceNames(inEntry: entry.id).keys) == [anna.id])
        #expect(await model.withVoiceStore { await $0.state(for: entry.id).rejected } == [bruno.id])
    }

    @Test("a full pass that carries a live name never gives that person to another speaker")
    func carriedLiveNamesStay() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-carry")
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        let bruno = try await VoiceTestSupport.person(model, "Bruno", voice: 2)
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 2", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 3", as: VoiceTestSupport.voice(2))
        let entry = try await VoiceTestSupport.seed(model)
        try await VoiceTestSupport.open(model, entry)

        var pass = RunLanding(
            kind: .livePass, transcript: VoiceTestSupport.transcript(["Anna", "Speaker 2", "Speaker 3"]),
            rerunEntryID: entry.id
        )
        pass.assigning = SpeakerAssignmentEdit(assign: ["Anna": anna.id])
        _ = try await model.land(pass).value
        await model.awaitLandingSteps()
        await model.awaitVoiceWork()

        let stored = try await model.library.load(entry.id)
        #expect(stored.document.transcript.segments.map(\.speaker) == ["Anna", "Speaker 2", "Bruno"])
        #expect(stored.entry.speakerAssignments == ["Anna": anna.id, "Bruno": bruno.id])
        #expect(Set(model.voiceNames(inEntry: entry.id).keys) == [bruno.id])
    }

    @Test("a voice name is in the voices file before the transcript or the map carries it")
    func markIsWrittenFirst() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-atomic")
        model.speakerVoices.deadline = .milliseconds(50)
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 2", as: VoiceTestSupport.voice(9))
        fake.hold()
        model.transcript = VoiceTestSupport.transcript()
        let entry = try await model.land(RunLanding(
            kind: .file, transcript: VoiceTestSupport.transcript(), audioSource: try VoiceTestSupport.audioFile()
        )).value
        await model.awaitLandingSteps()
        let sampling = await waitUntil { !fake.calls.isEmpty }
        #expect(sampling)

        let latch = VoiceTestLatch()
        let holding = OSAllocatedUnfairLock(initialState: false)
        let blocker = Task {
            await model.withVoiceStore { _ in
                holding.withLock { $0 = true }
                await latch.wait()
            }
        }
        await waitUntil { holding.withLock { $0 } }
        fake.release()
        await settle(for: .milliseconds(500))
        let whileHeld = try await model.library.load(entry.id)
        latch.open()
        await blocker.value
        await model.awaitVoiceWork()

        #expect(whileHeld.document.transcript.segments.first?.speaker == "Speaker 1")
        #expect(whileHeld.entry.speakerAssignments.isEmpty)
        let stored = try await model.library.load(entry.id)
        #expect(stored.document.transcript.segments.first?.speaker == "Anna")
        #expect(await model.speakerVoices.store.state(for: entry.id).named[anna.id] != nil)
    }

    @Test("undoing an edit made before a voice name takes the name, its map key and its mark away")
    func undoPastAVoiceName() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-undo-past")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        let entry = try await VoiceTestSupport.seed(model)
        try await VoiceTestSupport.open(model, entry)
        model.editSegment(id: 1, newText: "fixed")
        model.nameSpeakersByVoice(afterDetectingIn: entry.id)
        await model.awaitVoiceWork()
        #expect(model.peopleController.speakerAssignments == ["Anna": anna.id])

        undo.undo()
        await model.awaitVoiceWork()

        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"])
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(model.voiceNames(inEntry: entry.id).isEmpty)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).isEmpty)
    }

    @Test("undoing Detect Speakers Again after a voice name gives back the user's own name, unmarked")
    func undoDetectAgainKeepsTheHandName() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("name-undo-detect")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 2", as: VoiceTestSupport.voice(9))
        let entry = try await VoiceTestSupport.seed(
            model, transcript: VoiceTestSupport.transcript(["Speaker 1", "Speaker 2", "Speaker 1", "Speaker 2"])
        )
        try await VoiceTestSupport.open(model, entry)
        await model.peopleController.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Anna")
        await model.awaitVoiceWork()
        let anna = try #require(model.peopleController.person(named: "Anna"))
        model.speakerRelabelerOverride = { transcript, _, _ in
            var labelled = transcript
            for index in labelled.segments.indices { labelled.segments[index].speaker = index < 2 ? "Speaker 1" : "Speaker 2" }
            return labelled
        }
        model.detectSpeakersAgain(count: 2)
        await model.relabelTask?.value
        await model.awaitVoiceWork()
        #expect(model.transcript?.segments.map(\.speaker) == ["Anna", "Anna", "Speaker 2", "Speaker 2"])
        #expect(model.voiceNames(inEntry: entry.id)[anna.id] != nil)

        undo.undo()
        await model.awaitVoiceWork()

        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Anna", "Speaker 1", "Anna"])
        #expect(model.peopleController.speakerAssignments == ["Anna": anna.id])
        #expect(model.voiceNames(inEntry: entry.id).isEmpty)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model) == [entry.id])
    }
}

@MainActor
@Suite("Speaker voices: answers", .serialized)
struct SpeakerVoiceAnswerTests {

    private func landNamed(_ model: AppModel, _ fake: FakeVoiceSampling, speakers: [String] = ["Speaker 1", "Speaker 2", "Speaker 1"])
        async throws -> (LibraryEntry, Person)
    {
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        model.transcript = VoiceTestSupport.transcript(speakers)
        let entry = try await model.land(RunLanding(
            kind: .file, transcript: VoiceTestSupport.transcript(speakers), audioSource: try VoiceTestSupport.audioFile()
        )).value
        await model.awaitLandingSteps()
        await model.awaitVoiceWork()
        #expect(model.selectedEntryID == entry.id)
        #expect(model.openEntryVoiceNames[anna.id] != nil)
        return (entry, anna)
    }

    @Test("Confirm drops the mark and learns the voice")
    func confirmLearns() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("answer-confirm")
        let (entry, anna) = try await landNamed(model, fake)

        await model.confirmVoiceName(person: anna.id)
        await model.awaitVoiceWork()

        #expect(model.openEntryVoiceNames.isEmpty)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model) == [entry.id])
        #expect(fake.calls.last?.speaker == "Anna")
    }

    @Test("Not Them puts the label back, drops the pair, blocks the person and undoes as one step")
    func notThemRestoresAndUndoes() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("answer-notthem")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let (entry, anna) = try await landNamed(model, fake)

        await model.rejectVoiceName(person: anna.id)
        await model.awaitVoiceWork()

        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"])
        #expect(model.peopleController.speakerAssignments.isEmpty)
        #expect(model.openEntryVoiceNames.isEmpty)
        #expect(await model.withVoiceStore { await $0.state(for: entry.id).rejected } == [anna.id])
        #expect(undo.undoActionName == "Not Them")
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).isEmpty)

        undo.undo()
        await model.awaitVoiceWork()

        #expect(model.transcript?.segments.map(\.speaker) == ["Anna", "Speaker 2", "Anna"])
        #expect(model.peopleController.speakerAssignments == ["Anna": anna.id])
        #expect(model.openEntryVoiceNames[anna.id]?.previousSpeaker == "Speaker 1")
        #expect(await model.withVoiceStore { await $0.state(for: entry.id).rejected }.isEmpty)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).isEmpty, "a voice name teaches nothing")

        undo.redo()
        await model.awaitVoiceWork()
        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"])
    }

    @Test("Not Them never brings back a label that is in use again")
    func notThemPicksAFreeLabel() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("answer-free")
        let (_, anna) = try await landNamed(model, fake)
        model.peopleController.renameSpeakerLabel("Speaker 2", to: "Speaker 1")

        await model.rejectVoiceName(person: anna.id)

        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 2", "Speaker 1", "Speaker 2"])
    }

    @Test("unassigning a voice name drops the mark and learns nothing")
    func unassignVoiceName() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("answer-unassign")
        let (_, anna) = try await landNamed(model, fake)

        await model.peopleController.unassignSpeaker(label: "Anna")
        await model.awaitVoiceWork()

        #expect(model.openEntryVoiceNames.isEmpty)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).isEmpty)
    }

    @Test("undoing Unassign on a voice name brings the mark back and learns nothing")
    func undoUnassignKeepsTheMark() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("answer-unassign-undo")
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let (entry, anna) = try await landNamed(model, fake)
        await model.peopleController.unassignSpeaker(label: "Anna")
        await model.awaitVoiceWork()
        #expect(model.openEntryVoiceNames.isEmpty)

        undo.undo()
        await model.awaitVoiceWork()

        #expect(model.peopleController.speakerAssignments == ["Anna": anna.id])
        #expect(model.openEntryVoiceNames[anna.id]?.previousSpeaker == "Speaker 1")
        #expect(await model.speakerVoices.store.state(for: entry.id).named[anna.id] != nil)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).isEmpty, "a voice name teaches nothing")
    }
}

@MainActor
@Suite("Speaker voices: people and library", .serialized)
struct SpeakerVoiceLibraryTests {

    @Test("Delete Person and Merge reach the voices")
    func deleteAndMerge() async throws {
        let (model, _) = VoiceTestSupport.makeModel("people")
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 1)
        let annaBis = try await VoiceTestSupport.person(model, "Anna B", voice: 2)
        let bruno = try await VoiceTestSupport.person(model, "Bruno", voice: 3)

        await model.peopleController.mergePerson(annaBis.id, into: anna.id)
        await model.peopleController.deletePerson(bruno.id)
        await model.awaitVoiceWork()

        let voices = await model.withVoiceStore { await $0.voices }
        #expect(Set(voices.keys) == [anna.id])
        #expect(voices[anna.id]?.count == 2)
        #expect(model.peopleWithVoice == [anna.id])
    }

    @Test("renaming a person to someone else's name moves their voice and their voice names to that person")
    func renameOntoAnotherMerges() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("rename-fold")
        let ann = try await VoiceTestSupport.person(model, "Ann", voice: 1)
        let anna = try await VoiceTestSupport.person(model, "Anna", voice: 2)
        fake.hear("Speaker 1", as: VoiceTestSupport.voice(1))
        fake.hear("Speaker 2", as: VoiceTestSupport.voice(9))
        fake.hear("Ann", as: VoiceTestSupport.voice(1))
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        model.transcript = VoiceTestSupport.transcript()
        let entry = try await model.land(RunLanding(
            kind: .file, transcript: VoiceTestSupport.transcript(), audioSource: try VoiceTestSupport.audioFile()
        )).value
        await model.awaitLandingSteps()
        await model.awaitVoiceWork()
        #expect(model.voiceNames(inEntry: entry.id)[ann.id] != nil)

        await model.peopleController.renamePerson(ann.id, to: "Anna")
        await model.awaitVoiceWork()

        let voices = await model.withVoiceStore { await $0.voices }
        #expect(Set(voices.keys) == [anna.id])
        #expect(voices[anna.id]?.count == 2)
        #expect(model.voiceNames(inEntry: entry.id)[anna.id] != nil)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).isEmpty, "a voice name teaches nothing")
    }

    @Test("Learn Voices fetches a missing voice model first, then learns")
    func learnVoicesFetchesTheModel() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-fetch")
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        let anna = try await VoiceTestSupport.person(model, "Anna")
        model.settings.voiceRecognitionEnabled = false
        for _ in 0..<2 {
            let entry = try await VoiceTestSupport.seed(model, transcript: VoiceTestSupport.transcript(["Anna"]))
            try await VoiceTestSupport.open(model, entry)
            await model.peopleController.assignSpeaker(label: "Anna", to: anna)
        }
        await model.awaitVoiceWork()
        fake.removeModel()
        model.settings.voiceRecognitionEnabled = true

        model.learnVoicesFromLibrary()
        await model.awaitVoiceLearning()

        #expect(model.voiceLearning == .finished(learned: 2))
        #expect(fake.downloads == 1)
    }

    @Test("Learn Voices says when the voice model can't be fetched, and turning the switch on tries again")
    func learnVoicesWithoutTheModel() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-refused")
        fake.removeModel(refusingDownload: true)

        model.learnVoicesFromLibrary()
        await model.awaitVoiceLearning()

        #expect(model.voiceLearning == .modelUnavailable)
        #expect(model.voiceModelUnavailable)
        #expect(fake.downloads == 1)
        model.settings.voiceRecognitionEnabled = false
        model.settings.voiceRecognitionEnabled = true
        #expect(!model.voiceModelUnavailable)
    }

    @Test("purging an entry and the launch prune drop what belongs to entries that are gone")
    func purgeAndPrune() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("purge")
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        fake.hear("Bruno", as: VoiceTestSupport.voice(2))
        let kept = try await VoiceTestSupport.seed(model)
        let purged = try await VoiceTestSupport.seed(model)
        let deleted = try await VoiceTestSupport.seed(model)
        let anna = try await VoiceTestSupport.person(model, "Anna")
        for entry in [kept, purged, deleted] {
            try await VoiceTestSupport.open(model, entry)
            await model.peopleController.assignSpeaker(label: "Speaker 1", to: anna)
            await model.awaitVoiceWork()
        }
        await model.withVoiceStore { store in
            await store.add(VoiceSample(embedding: VoiceTestSupport.voice(5), seconds: 30, entryID: "gone", speaker: "Anna", source: .farSide), for: anna.id)
        }
        try await model.library.delete(deleted.id)
        try await model.library.delete(purged.id)

        model.purgeEntry(purged.id)
        let purgeReached = await waitUntil { await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).count == 3 }
        #expect(purgeReached)
        await model.pruneVoicesAtLaunch().value

        let left = await model.withVoiceStore { await $0.samples(for: anna.id).map(\.entryID) }
        #expect(Set(left) == [kept.id, deleted.id])
    }

    @Test("Learn Voices learns each named speaker, skips entries without audio, reports progress and does nothing with the switch off")
    func learnVoices() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-library")
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        fake.hear("Bruno", as: VoiceTestSupport.voice(2))
        let anna = try await VoiceTestSupport.person(model, "Anna")
        let bruno = try await VoiceTestSupport.person(model, "Bruno")
        let named = try await VoiceTestSupport.seed(model, transcript: VoiceTestSupport.transcript(["Anna", "Bruno"]))
        let silent = try await VoiceTestSupport.seed(model, transcript: VoiceTestSupport.transcript(["Anna"]), audio: false)
        model.settings.voiceRecognitionEnabled = false
        for entry in [named, silent] {
            try await VoiceTestSupport.open(model, entry)
            for person in [anna, bruno] where model.transcript?.uniqueSpeakers.contains(person.name) == true {
                await model.peopleController.assignSpeaker(label: person.name, to: person)
            }
        }
        await model.awaitVoiceWork()

        model.learnVoicesFromLibrary()
        await model.awaitVoiceLearning()
        #expect(model.voiceLearning == .idle)
        #expect(fake.calls.isEmpty)

        model.settings.voiceRecognitionEnabled = true
        model.learnVoicesFromLibrary()
        await model.awaitVoiceLearning()

        #expect(model.voiceLearning == .finished(learned: 2))
        #expect(Set(fake.calls.map(\.entryID)) == [named.id])
        #expect(fake.batches == 1)
        #expect(model.peopleWithVoice == [anna.id, bruno.id])
    }

    @Test("Learn Voices stops on cancel")
    func learnVoicesCancels() async throws {
        let (model, fake) = VoiceTestSupport.makeModel("learn-cancel")
        fake.hear("Anna", as: VoiceTestSupport.voice(1))
        let anna = try await VoiceTestSupport.person(model, "Anna")
        model.settings.voiceRecognitionEnabled = false
        for _ in 0..<2 {
            let entry = try await VoiceTestSupport.seed(model, transcript: VoiceTestSupport.transcript(["Anna"]))
            try await VoiceTestSupport.open(model, entry)
            await model.peopleController.assignSpeaker(label: "Anna", to: anna)
        }
        await model.awaitVoiceWork()
        model.settings.voiceRecognitionEnabled = true
        fake.hold()

        model.learnVoicesFromLibrary()
        let started = await waitUntil { fake.calls.count == 1 }
        #expect(started)
        #expect(model.voiceLearning == .running(done: 0, total: 2, learned: 0))
        model.cancelLearningVoices()
        fake.release()
        await model.awaitVoiceLearning()

        #expect(model.voiceLearning == .idle)
        #expect(fake.calls.count == 1)
        #expect(await VoiceTestSupport.entriesWithSample(of: anna.id, in: model).isEmpty)
    }

    @Test("forgetting all voices empties the store")
    func forgetAll() async throws {
        let (model, _) = VoiceTestSupport.makeModel("forget")
        _ = try await VoiceTestSupport.person(model, "Anna", voice: 1)

        await model.forgetAllVoices()

        #expect(model.peopleWithVoice.isEmpty)
        #expect(await model.withVoiceStore { await $0.voices }.isEmpty)
    }
}
