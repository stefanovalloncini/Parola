import Foundation
import Testing
@testable import Parola
import ParolaCore

@Suite("Introduction pages")
@MainActor
struct OnboardingPagesTests {
    private let unmanaged = ManagedConfiguration(plistOverride: [:])

    private func offered(installed: Bool) -> [(ModelCategory, [ModelVariant])] {
        let grouped = ModelCatalog.groupedForPicker(configuration: unmanaged, isInstalled: { _ in installed }, added: [])
        return ModelPickScreen.offeredGroups(from: grouped)
    }

    @Test("the model page offers only models that can record a take, installed or not", arguments: [false, true])
    func offersRecordableModelsOnly(installed: Bool) {
        let variants = offered(installed: installed).flatMap(\.1)
        let engines = Set(variants.map(\.engineID))
        let ids = variants.map(\.id)
        #expect(!variants.isEmpty)
        #expect(engines == [.whisperKit])
        #expect(!ids.contains("apple-speech-analyzer"))
        #expect(!ids.contains("nvidia_parakeet-tdt-0.6b-v3"))
    }

    @Test("both first-run picks are on the model page")
    func firstRunPicksAreOffered() {
        let ids = Set(offered(installed: false).flatMap(\.1).map(\.id))
        let fallback = UserSettings.defaultModelID(configuration: unmanaged, isInstalled: { _ in false })
        #expect(ids.contains(fallback))
        #expect(ids.contains(UserSettings.smallPhoneModelID))
    }
}
