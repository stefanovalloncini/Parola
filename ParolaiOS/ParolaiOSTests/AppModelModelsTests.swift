import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("AppModel model list")
@MainActor
struct AppModelModelsTests {
    private func makeModel() throws -> AppModel {
        let defaults = temporaryDefaults()
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-appmodel-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return AppModel(libraryURL: tmp, defaults: defaults)
    }

    @Test("refreshModelList mirrors the catalog as every picker lists it")
    func mirrorsListedCatalog() async throws {
        let model = try makeModel()
        model.refreshModelList()
        await model.modelListTask?.value
        #expect(model.availableModels.isEmpty == false)
        #expect(Set(model.availableModels) == Set(ModelStore.shared.listedCatalog()))
        #expect(
            !model.availableModels.contains { $0.name == "nvidia_parakeet-tdt-0.6b-v2" && !$0.isInstalled },
            "the earlier Parakeet is offered only once installed"
        )
    }

    @Test("the iPhone offers Parakeet v3 as before, and Ultra and Cohere only once installed")
    func newerModelsWaitForTheDevice() {
        let unmanaged = ManagedConfiguration(plistOverride: [:])
        let fresh = ModelCatalog.listedVariants(configuration: unmanaged, isInstalled: { _ in false }, added: []).map(\.id)
        #expect(fresh.contains("nvidia_parakeet-tdt-0.6b-v3"))
        #expect(!fresh.contains("moondream_parakeet-ultra"))
        #expect(!fresh.contains("cohere_transcribe-2.0-nano"))
        let installed = ModelCatalog.listedVariants(
            configuration: unmanaged, isInstalled: { $0 == "cohere_transcribe-2.0-nano" }, added: []
        ).map(\.id)
        #expect(installed.contains("cohere_transcribe-2.0-nano"))
    }

    @Test("a phone with 6 GB is offered no model it can't hold")
    func smallPhoneList() {
        func listed(_ gigabytes: Double) -> Set<String> {
            Set(ModelCatalog.listedVariants(
                configuration: ManagedConfiguration(plistOverride: [:]), isInstalled: { _ in false },
                memory: UInt64(gigabytes * Double(1 << 30)), added: []
            ).map(\.id))
        }
        let large: Set = ["openai_whisper-large-v3_turbo", "openai_whisper-large-v3", "distil-whisper_distil-large-v3"]
        #expect(listed(5.7).isDisjoint(with: large))
        #expect(listed(5.7).contains(UserSettings.smallPhoneModelID))
        #expect(listed(7.45).intersection(large) == ["openai_whisper-large-v3_turbo", "distil-whisper_distil-large-v3"])
    }

    @Test("an unknown selected model falls back to the default")
    func coercesUnknownSelection() async throws {
        let model = try makeModel()
        model.settings.modelName = "not-a-real-model"
        model.refreshModelList()
        await model.modelListTask?.value
        #expect(model.availableModels.contains { $0.name == model.settings.modelName })
        #expect(model.settings.modelName == UserSettings.defaultModelID())
    }

    @Test("a selected model that exists in the catalog is left unchanged")
    func keepsKnownSelection() async throws {
        let model = try makeModel()
        let known = try #require(ModelStore.shared.catalog().first?.name)
        model.settings.modelName = known
        model.refreshModelList()
        await model.modelListTask?.value
        #expect(model.settings.modelName == known)
    }

    @Test("a refresh superseded by a newer one never installs its list")
    func supersededRefreshDropped() async throws {
        let model = try makeModel()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("parola-superseded-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let other = ModelStore(modelsDirectory: root)
        let weights = other.installedURL(for: "openai_whisper-tiny").appendingPathComponent("weights.bin")
        try FileManager.default.createDirectory(at: weights.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("weights".utf8).write(to: weights)
        let full = ModelStore.shared.listedCatalog()
        let stale = other.scan()
        try #require(stale.listedCatalog != full)
        model.refreshModelList {
            Thread.sleep(forTimeInterval: 0.1)
            return stale
        }
        model.refreshModelList()
        await model.modelListTask?.value
        try await Task.sleep(for: .milliseconds(300))
        #expect(Set(model.availableModels) == Set(full))
    }
}
