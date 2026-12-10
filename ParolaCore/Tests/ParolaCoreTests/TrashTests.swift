import Foundation
import Testing
@testable import ParolaCore

@Suite("Moving items to the Trash")
struct TrashTests {
    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("parola-trash-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test("an item goes into the folder it is given, and a second of the same name keeps both")
    func movesIntoTheGivenFolder() throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Trash")
        let first = root.appendingPathComponent("a/model")
        let second = root.appendingPathComponent("b/model")
        for item in [first, second] {
            try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
        }

        let one = try #require(try Trash.move(first, into: folder))
        let two = try #require(try Trash.move(second, into: folder))

        #expect(one.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(one != two)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }
}
