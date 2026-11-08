import Foundation
import Testing
@testable import Parola
import ParolaDictation

@MainActor
@Suite("Dictation history on a disk that refuses writes")
struct DictationHistoryUnsavedTests {
    /// A file where the records folder should be, so every record write fails as it does on a full disk.
    private func refusingStore() throws -> (DictationHistoryStore, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("history-unsaved-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not a folder".utf8).write(to: folder.appendingPathComponent("records"))
        return (DictationHistoryStore(folder: folder), folder)
    }

    private func report(_ text: String, outcome: DictationOutcome) -> DictationTakeReport {
        DictationTakeReport(
            endedAt: Date(), duration: 2, target: nil, rawText: text, finalText: text, outcome: outcome,
            details: DictationTakeDetails()
        )
    }

    @Test("a take whose record can't be written stays listed and is marked unsaved, a failed take too")
    func unsavedTakesStay() async throws {
        let (store, folder) = try refusingStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = DictationHistoryModel(store: store)

        let inserted = history.took(report("kept in memory", outcome: .inserted))
        let failed = history.took(report("not inserted", outcome: .notInserted(reason: "No text field")))
        await history.settle()

        let both = Set([inserted, failed].compactMap { $0 })
        #expect(both.count == 2)
        #expect(Set(history.records.map(\.id)) == both)
        #expect(history.unsaved == both)
        #expect(history.hasUnsavedRecords)

        history.sweep()
        await history.settle()
        #expect(history.records.count == 2, "a sweep reads the disk, and an unsaved row isn't there")
    }
}
