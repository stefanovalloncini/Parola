import Foundation
import ParolaCore

/// The two models the model page shows as cards: the person's own pick, then the recommended one.
enum OnboardingModelChoices {
    /// The catalog's recommended model that can record a take, or Whisper Small on a phone without the memory for it.
    static func recommended(in catalog: [ModelVariant], memory: UInt64? = ModelCatalog.deviceMemory) -> ModelVariant? {
        catalog.first {
            $0.category == .recommended && ModelCatalog.canStream(id: $0.id, for: .take) && $0.runs(withMemory: memory ?? .max)
        } ?? catalog.first { $0.id == UserSettings.firstModelID }
    }

    /// Card one is the selection whatever its engine, so the page shows what Continue keeps and opening it changes nothing; with the recommended one selected, the earlier pick, Whisper Small or the smallest one.
    static func cards(
        selected: String, firstRunPick: String, catalog: [ModelVariant], memory: UInt64? = ModelCatalog.deviceMemory
    ) -> [ModelVariant] {
        let recommended = recommended(in: catalog, memory: memory)
        let light = [selected, firstRunPick, UserSettings.firstModelID, ModelCatalog.fallbackModelID]
            .lazy
            .filter { $0 != recommended?.id }
            .compactMap { id in catalog.first { $0.id == id } }
            .first
        return [light, recommended].compactMap { $0 }
    }
}
