import Foundation
import Testing
@testable import Parola
@testable import ParolaCore

@Suite("Which models have rested for two months")
struct ModelUseTests {
    private static let tiny = "openai_whisper-tiny"
    private static let now = Date()

    private static func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    /// An installed model that came here a hundred days ago.
    private func makeStore() throws -> (ModelStore, URL, ModelInfo) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("model-use-\(UUID().uuidString)")
        let store = ModelStore(modelsDirectory: directory, managedConfiguration: ManagedConfiguration(plistOverride: [:]))
        let folder = store.installedURL(for: Self.tiny)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 64).write(to: folder.appendingPathComponent("weights.bin"))
        try FileManager.default.setAttributes([.creationDate: Self.daysAgo(100)], ofItemAtPath: folder.path)
        return (store, directory, ModelInfo(
            name: Self.tiny, label: "Tiny", approximateSizeBytes: nil, isMultilingual: true, isInstalled: true, installedURL: folder
        ))
    }

    private func resting(_ store: ModelStore, _ info: ModelInfo, keeping: Set<String> = []) -> [String] {
        ModelUse.resting([info], uses: ModelUse.read([], in: store), keeping: keeping, now: Self.now).map(\.name)
    }

    @Test("a model is offered for deletion only when its last use is known and two months old")
    func offeredOnlyWhenItsUseIsKnown() throws {
        let (store, directory, info) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(resting(store, info).isEmpty, "nobody kept count, so it may have dictated yesterday")
        store.startCountingUses(on: Self.now)
        #expect(resting(store, info).isEmpty, "the count has only begun")

        store.noteUse(of: Self.tiny, at: Self.daysAgo(61))
        #expect(resting(store, info) == [Self.tiny])
        #expect(resting(store, info, keeping: [Self.tiny]).isEmpty)

        store.startCountingUses(on: Self.now)
        #expect(resting(store, info) == [Self.tiny], "a later launch doesn't start the count again")
        store.noteUse(of: Self.tiny, at: Self.daysAgo(1))
        #expect(resting(store, info).isEmpty)
    }
}
