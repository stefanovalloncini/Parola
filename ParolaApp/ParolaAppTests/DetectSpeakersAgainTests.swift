import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Detect speakers again")
struct DetectSpeakersAgainTests {
    let model = PeopleTestSupport.makeModel("relabel")
    let undo = UndoManager()

    init() {
        undo.groupsByEvent = false
        model.undoManager = undo
    }

    private func openWithAudio() async throws -> LibraryEntry {
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("relabel-\(UUID().uuidString).m4a")
        try Data(repeating: 1, count: 64).write(to: audio)
        defer { try? FileManager.default.removeItem(at: audio) }
        let store = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        let entry = try await store.add(transcript: PeopleTestSupport.transcript(), audioSource: audio, category: .transcription)
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        try await PeopleTestSupport.open(model, entry: entry)
        return entry
    }

    private static func relabeller(text: String? = nil) -> AppModel.SpeakerRelabeler {
        { transcript, _, count in
            var labelled = transcript
            labelled.segments = transcript.segments.enumerated().map { index, segment in
                var copy = segment
                copy.speaker = "Speaker \(index % (count ?? 2) + 1)"
                if let text { copy.text = text }
                return copy
            }
            return labelled
        }
    }

    private func run(count: Int?) async {
        model.detectSpeakersAgain(count: count)
        await model.relabelTask?.value
    }

    @Test("the labels are replaced and the text and timings stay")
    func labelsChangeAndTextStays() async throws {
        _ = try await openWithAudio()
        let before = try #require(model.transcript)
        model.speakerRelabelerOverride = Self.relabeller(text: "not the transcript")
        #expect(model.canDetectSpeakersAgain)

        await run(count: 3)

        let after = try #require(model.transcript)
        #expect(after.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 3"])
        #expect(after.segments.map(\.text) == before.segments.map(\.text))
        #expect(after.segments.map(\.start) == before.segments.map(\.start))
        #expect(after.segments.first?.words?.map(\.speaker) == ["Speaker 1"])
        #expect(model.relabelState == .idle)
    }

    @Test("undo puts back the old labels and the names assigned to them, and the warning shows only with names")
    func undoRestoresLabelsAndAssignments() async throws {
        _ = try await openWithAudio()
        #expect(!model.detectSpeakersClearsNames)
        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let assigned = model.peopleController.speakerAssignments
        let labelled = try #require(model.transcript)
        #expect(model.detectSpeakersClearsNames)
        model.speakerRelabelerOverride = Self.relabeller()

        await run(count: nil)

        #expect(model.transcript?.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"])
        #expect(model.peopleController.speakerAssignments.isEmpty)

        undo.undo()

        #expect(model.transcript == labelled)
        #expect(model.peopleController.speakerAssignments == assigned)
    }

    @Test("a failure leaves the transcript and the names as they were and says why")
    func failureChangesNothing() async throws {
        struct Boom: Error {}
        _ = try await openWithAudio()
        await model.peopleController.assignSpeaker(label: "SPEAKER_00", toNewPersonNamed: "Ada")
        let before = try #require(model.transcript)
        let assigned = model.peopleController.speakerAssignments
        model.speakerRelabelerOverride = { _, _, _ in throw Boom() }

        await run(count: 2)

        #expect(model.transcript == before)
        #expect(model.peopleController.speakerAssignments == assigned)
        guard case .failed = model.relabelState else {
            Issue.record("expected a failure in the sheet, got \(model.relabelState)")
            return
        }
    }

    @Test("cancelling leaves the transcript untouched")
    func cancelChangesNothing() async throws {
        _ = try await openWithAudio()
        let before = try #require(model.transcript)
        model.speakerRelabelerOverride = { transcript, _, _ in
            try await Task.sleep(for: .seconds(3600))
            return transcript
        }
        model.detectSpeakersAgain(count: nil)
        let task = model.relabelTask
        #expect(model.isDetectingSpeakers)

        model.cancelDetectingSpeakers()
        await task?.value

        #expect(model.transcript == before)
        #expect(model.relabelState == .idle)
        #expect(model.canDetectSpeakersAgain)
    }
}
