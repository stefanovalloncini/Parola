import AVFoundation
import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Bulk library actions", .timeLimit(.minutes(1)))
struct BulkLibraryActionsTests {
    let undo = UndoManager()

    private func makeModel(_ label: String) -> AppModel {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
        undo.groupsByEvent = false
        model.undoManager = undo
        return model
    }

    private func seed(_ model: AppModel, audio: URL?) async throws -> LibraryEntry {
        try await model.library.add(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "alpha")], language: "en", modelName: "stub"
            ),
            audioSource: audio,
            category: .transcription
        )
    }

    @Test("one undo takes a bulk label off every entry that got it, and leaves the one that had it")
    func bulkLabelUndoesAsOneStep() async throws {
        let model = makeModel("bulklabel")
        let first = try await seed(model, audio: nil)
        let second = try await seed(model, audio: nil)
        let third = try await seed(model, audio: nil)
        await model.refreshLibraryAndWait()
        model.labels.addLabel("keep", to: first.id)
        model.labels.addLabel("work", to: third.id)
        for id in [first.id, third.id] { await model.labels.awaitLabelWrites(for: id) }
        undo.removeAllActions()
        let ids = [first.id, second.id, third.id]

        #expect(model.labels.addLabel("Work", to: ids))
        #expect(model.labels.labels(for: first.id) == ["keep", "Work"])
        #expect(model.labels.labels(for: second.id) == ["Work"])
        #expect(model.labels.labels(for: third.id) == ["work"])

        undo.undo()
        #expect(model.labels.labels(for: first.id) == ["keep"])
        #expect(model.labels.labels(for: second.id) == [])
        #expect(model.labels.labels(for: third.id) == ["work"])
        #expect(!undo.canUndo)

        for id in ids { await model.labels.awaitLabelWrites(for: id) }
        for (id, expected) in [(first.id, ["keep"]), (second.id, []), (third.id, ["work"])] {
            #expect(try await model.library.load(id).entry.labels == expected)
        }
    }

    @Test("Transcribe Again queues one job per entry that has audio, in the order given, and skips the rest")
    func transcribeAgainQueuesEntriesWithAudio() async throws {
        let model = makeModel("bulkrerun")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bulkrerun-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = folder.appendingPathComponent("clip.wav")
        try Data("RIFFfakeaudio".utf8).write(to: clip)
        let first = try await seed(model, audio: clip)
        let silent = try await seed(model, audio: nil)
        let third = try await seed(model, audio: clip)
        await model.refreshLibraryAndWait()
        let running = BatchJob(url: URL(fileURLWithPath: "/tmp/bulkrerun-running.wav"), status: .transcribing)
        model.batchJobs = [running]

        model.askToTranscribeEntriesAgain([first.id, silent.id, third.id])
        let ask = try #require(model.pendingBulkRetranscribe)
        #expect(ask.entryIDs == [first.id, third.id])
        #expect(ask.skipped == 1)

        model.confirmTranscribeEntriesAgain()

        #expect(model.pendingBulkRetranscribe == nil)
        let queued = Array(model.batchJobs.dropFirst())
        let urls = [first, third].map { entry in
            model.libraryEntry(id: entry.id).map { $0.bundleURL.appendingPathComponent($0.manifest.audioFilename ?? "") }
        }
        #expect(queued.map(\.url) == urls.compactMap { $0 })
        #expect(queued.map { model.batchReruns[$0.id]?.entryID } == [first.id, third.id])
        #expect(queued.allSatisfy { $0.status == .pending })
    }

    private func writeSilence(channels: AVAudioChannelCount, to url: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: channels))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_600))
        buffer.frameLength = 1_600
        try file.write(from: buffer)
    }

    @Test("a bulk re-run of a meeting gives your side to the person marked as you")
    func bulkRerunAssignsMe() async throws {
        let model = makeModel("bulkrerunme")
        await model.peopleController.addPerson(named: "Stefano")
        let me = try #require(model.peopleController.person(named: "Stefano"))
        await model.peopleController.setMePerson(me.id)
        let entry = try await seed(model, audio: nil)
        await model.refreshLibraryAndWait()
        let job = BatchJob(url: FileManager.default.temporaryDirectory.appendingPathComponent("bulkrerunme.wav"))
        let rerun = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1, text: "Welcome", speaker: "Guest"),
                TranscriptSegment(id: 1, start: 1, end: 2, text: "Thanks", speaker: "Stefano"),
            ],
            language: "en", modelName: "stub"
        )

        await model.landBatchRerun(job, BatchRerun(entryID: entry.id, title: "Call", source: .systemAudio), transcript: rerun, transcribed: true)
        await model.awaitLandingSteps()
        await model.peopleController.awaitSpeakerAssignmentWrites()

        #expect(try await model.library.load(entry.id).entry.speakerAssignments == ["Stefano": me.id])
        let listed = await waitUntil { model.libraryEntry(id: entry.id)?.speakerAssignments["Stefano"] == me.id }
        #expect(listed)
    }

    @Test("a re-run of a meeting's stereo take labels your side; other takes run as the wave does")
    func rerunOfMeetingTakeKeepsMeLabelling() async throws {
        let model = makeModel("bulkmeeting")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bulkmeeting-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stereo = folder.appendingPathComponent("stereo.wav")
        let mono = folder.appendingPathComponent("mono.wav")
        try writeSilence(channels: 2, to: stereo)
        try writeSilence(channels: 1, to: mono)
        let options = TranscriptionOptions(model: "openai_whisper-tiny")

        func input(of url: URL, from source: EntrySource, rerun: Bool = true) async throws -> BatchJobInput {
            let job = BatchJob(url: url)
            if rerun { model.batchReruns[job.id] = BatchRerun(entryID: "entry", title: "Call", source: source) }
            return try await model.batchJobInput(for: job, options: options)
        }

        let meeting = try await input(of: stereo, from: .systemAudio)
        #expect(meeting.options.speakerSides?.stereo == stereo)
        #expect(meeting.options.speakerSides?.meLabel == model.meetingMeLabel)
        #expect(meeting.source == stereo)
        let monoTake = try await input(of: mono, from: .systemAudio)
        let fileTake = try await input(of: stereo, from: .file)
        let plainJob = try await input(of: stereo, from: .systemAudio, rerun: false)
        #expect(monoTake.options.speakerSides == nil)
        #expect(fileTake.options.speakerSides == nil)
        #expect(plainJob.options.speakerSides == nil)
    }
}
