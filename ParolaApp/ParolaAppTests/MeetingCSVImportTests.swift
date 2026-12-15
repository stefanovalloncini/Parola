import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Meeting CSV import", .serialized)
struct MeetingCSVImportTests {
    @Test("importing the same file twice adds its meetings once, without audio")
    func secondImportAddsNothing() async throws {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("meeting-csv"))
        let csv = MeetingCSVController(model: model)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("parola-meetings-\(UUID().uuidString).csv")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("""
        id,title,created,transcript
        m1,Kickoff,2026-12-01T10:00:00Z,"[0:00] Ana
        Welcome."
        m2,Review,2026-12-02,[0:10] Ben: Looks good.
        """.utf8).write(to: file)

        await csv.read(file, into: nil)
        #expect(csv.preview?.reading.records.count == 2)
        let first = await csv.importPreviewed()?.value
        #expect(first?.imported == 2)
        #expect(csv.stage == .finished(MeetingCSVController.Outcome(imported: 2)))
        csv.close()

        await csv.read(file, into: nil)
        let again = try #require(csv.preview)
        #expect(again.reading.records.isEmpty)
        #expect(again.reading.skipped == [.duplicate: 2])
        #expect(csv.importPreviewed() == nil)

        let entries = await model.library.list()
        #expect(entries.map(\.title).sorted() == ["Kickoff", "Review"])
        #expect(entries.allSatisfy { $0.manifest.audioFilename == nil })
    }
}
