import Foundation
import Testing
@testable import ParolaCore

@Suite("Library label store", .tags(.fileSystem))
struct LibraryLabelStoreTests {
    @Test("two stores on one library keep both edits, and the stale one picks up the other's change")
    func twoProcessesLoseNothing() async throws {
        let library = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-labels-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: library) }
        let first = LibraryLabelStore(libraryURL: library)
        try await first.set([LibraryLabel(name: "Work", color: "blue"), LibraryLabel(name: "Home", color: "red")])
        let second = LibraryLabelStore(libraryURL: library)
        #expect(second.initialLabels.count == 2)

        try await first.set([LibraryLabel(name: "Urgent", color: "orange")])
        try await second.set([LibraryLabel(name: "WORK "), LibraryLabel(name: "Clients", color: "green")])

        let onDisk = LibraryLabelStore(libraryURL: library, role: .reader).initialLabels
        #expect(onDisk == [
            LibraryLabel(name: "Clients", color: "green"),
            LibraryLabel(name: "Home", color: "red"),
            LibraryLabel(name: "Urgent", color: "orange"),
        ])
        #expect(await first.reloadIfChangedElsewhere())
        #expect(await first.labels == onDisk)
    }
}
