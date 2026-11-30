import Foundation
import Testing
import ParolaCore
@testable import parola

@Suite("parola library marks")
struct LibraryMarksTests {
    @Test("reads a bundle's chapters and flags by its path")
    func readsABundle() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-cli-marks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 30, text: "Hello")],
            language: "en", modelName: "m", chapters: [Chapter(id: "c", title: "Opening", start: 0)]
        )
        let bundle = try ParolaDocument.write(
            transcript: transcript, audioURL: nil, to: folder.appendingPathComponent("take"), takeMarkers: [7]
        )

        let command = try Library.Marks.parse([bundle.path, "--json"])
        let marks = EntryMarks(document: try await command.document())

        #expect(marks.chapters.map(\.title) == ["Opening"])
        #expect(marks.flags.map(\.time) == [7])
        #expect(command.json)
    }
}
