import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Labels across the library", .timeLimit(.minutes(1)))
struct LabelsControllerTests {
    let undo = UndoManager()

    private func seeded(_ name: String, labels: [[String]]) async throws -> (AppModel, [LibraryEntry.ID]) {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(name))
        undo.groupsByEvent = false
        model.undoManager = undo
        var ids: [LibraryEntry.ID] = []
        for names in labels {
            let entry = try await model.library.add(
                transcript: Transcript(
                    segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "alpha")], language: "en", modelName: "stub"
                ),
                audioSource: nil, category: .transcription
            )
            try await model.library.setLabels(names, for: entry.id)
            ids.append(entry.id)
        }
        await model.refreshLibraryAndWait()
        return (model, ids)
    }

    private func labelsOnDisk(_ model: AppModel, _ ids: [LibraryEntry.ID]) async throws -> [[String]] {
        var found: [[String]] = []
        for id in ids {
            await model.labels.awaitLabelWrites(for: id)
            found.append(try await model.library.load(id).entry.labels)
        }
        return found
    }

    @Test("a rename reaches every spelling, keeps the other labels and the colour, and undoes in one step")
    func renameAcrossEntries() async throws {
        let before = [["keep", "work"], ["Work", "later"], ["other"]]
        let (model, ids) = try await seeded("labelsrename", labels: before)
        model.labels.setTint(.teal, of: "Work")

        model.labels.rename("Work", to: "Clients")
        #expect(try await labelsOnDisk(model, ids) == [["keep", "Clients"], ["Clients", "later"], ["other"]])
        #expect(model.labels.tint(of: "Clients") == .teal)

        undo.undo()
        #expect(try await labelsOnDisk(model, ids) == before)
        #expect(model.labels.tint(of: "work") == .teal)
        #expect(model.labels.tint(of: "Clients") == nil)
        #expect(undo.undoActionName == "Change Label Color")
    }

    @Test("renaming to a label that exists leaves each entry with it once")
    func mergeLeavesNoDuplicate() async throws {
        let (model, ids) = try await seeded("labelsmerge", labels: [["Work", "Clients"], ["Clients"], ["Work"]])
        #expect(model.labels.labelTaking("clients ", from: "Work") == "Clients")

        model.labels.rename("Work", to: "clients ")

        #expect(try await labelsOnDisk(model, ids) == [["Clients"], ["Clients"], ["Clients"]])
        #expect(model.labels.rows.map(\.name) == ["Clients"])
        #expect(model.labels.rows.map(\.count) == [3])
    }

    @Test("Delete Label takes off that label alone, in Recently Deleted too")
    func deleteReachesRecentlyDeleted() async throws {
        let (model, ids) = try await seeded("labelsdelete", labels: [["Work", "keep"], ["old", "Work"]])
        try await model.library.delete(ids[1])
        await model.refreshLibraryAndWait()
        #expect(model.deletedEntries.map(\.id) == [ids[1]])

        model.labels.delete("Work")
        await model.labels.awaitLabelWrites(for: ids[1])
        try await model.library.restore(ids[1])

        #expect(try await labelsOnDisk(model, ids) == [["keep"], ["old"]])
    }
}
