import Foundation
import Testing
@testable import ParolaCore

@Suite("Listed model catalog")
struct ListedCatalogTests {
    private static let v2 = "nvidia_parakeet-tdt-0.6b-v2"
    private static let v3 = "nvidia_parakeet-tdt-0.6b-v3"

    private func scan(installed: Set<String> = []) -> ModelScan {
        let catalog = ModelCatalog.all.map { variant in
            ModelInfo(
                name: variant.id,
                label: variant.displayName,
                approximateSizeBytes: Int(variant.sizeBytes),
                isMultilingual: !(variant.languageScope?.isEnglishOnly ?? false),
                isInstalled: installed.contains(variant.id)
            )
        }
        return ModelScan(catalog: catalog, installed: catalog.filter(\.isInstalled))
    }

    @Test("the earlier Parakeets are listed only once they are installed")
    func earlierParakeetIsHiddenUntilInstalled() {
        let without = scan().listedCatalog.map(\.name)
        #expect(!without.contains(Self.v2))
        #expect(!without.contains(Self.v3))
        #expect(without.count == ModelCatalog.all.count - 2)

        #expect(scan(installed: [Self.v2]).listedCatalog.map(\.name).contains(Self.v2))
        #expect(scan(installed: [Self.v3]).listedCatalog.map(\.name).contains(Self.v3))
    }

    @Test("the listed catalog holds the variants the pickers group")
    func listedCatalogMatchesThePickers() {
        let listed = scan().listedCatalog.map(\.name).sorted()
        let grouped = ModelCatalog.groupedForPicker(configuration: ManagedConfiguration(plistOverride: [:]), isInstalled: { _ in false })
            .flatMap(\.1)
            .map(\.id)
            .sorted()
        #expect(listed == grouped)
    }

    private static let large = "openai_whisper-large-v3"
    private static let unmanaged = ManagedConfiguration(plistOverride: [:])

    private func listed(memory: UInt64?, installed: Set<String> = []) -> [String] {
        ModelCatalog.listedVariants(configuration: Self.unmanaged, isInstalled: { installed.contains($0) }, memory: memory).map(\.id)
    }

    @Test("a model needing more memory than the Mac has is left out, unless it is already downloaded")
    func modelsTheMacCannotRunAreHidden() {
        #expect(!listed(memory: 8 << 30).contains(Self.large))
        #expect(listed(memory: 8 << 30).contains("openai_whisper-large-v3_turbo"))
        #expect(listed(memory: 8 << 30, installed: [Self.large]).contains(Self.large))
        #expect(listed(memory: 16 << 30).contains(Self.large))
        #expect(listed(memory: nil).contains(Self.large))

        let grouped = ModelCatalog.groupedForPicker(configuration: Self.unmanaged, isInstalled: { _ in false }, memory: 8 << 30)
            .flatMap(\.1).map(\.id)
        #expect(!grouped.contains(Self.large))
    }

    @Test("the models left out for memory are the ones a note names")
    func hiddenForMemory() {
        func hidden(_ memory: UInt64, installed: Set<String> = []) -> [String] {
            ModelCatalog.hiddenForMemory(memory, configuration: Self.unmanaged, isInstalled: { installed.contains($0) }).map(\.id)
        }
        #expect(hidden(8 << 30) == [Self.large])
        #expect(hidden(8 << 30, installed: [Self.large]).isEmpty)
        #expect(hidden(32 << 30).isEmpty)
    }

    @Test("a store with nothing installed does not list the earlier Parakeets, and offers Ultra")
    func storeListsWithoutTheEarlierParakeet() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-listed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ModelStore(modelsDirectory: dir, managedConfiguration: ManagedConfiguration(plistOverride: [:]))

        let listed = store.listedCatalog().map(\.name)

        #expect(!listed.contains(Self.v2))
        #expect(!listed.contains(Self.v3))
        #expect(listed.contains("moondream_parakeet-ultra"))
    }
}
