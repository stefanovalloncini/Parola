import Foundation
import ParolaCore

/// The two models the model page shows as cards: the person's own pick, then the catalog's recommended one that can record a take.
enum OnboardingModelChoices {
    static func recommended(in catalog: [ModelVariant]) -> ModelVariant? {
        catalog.first { $0.category == .recommended && ModelCatalog.canStream(id: $0.id, for: .take) }
    }

    /// Card one is the selection whatever its engine, so the page shows what Continue keeps and opening it changes nothing; with the recommended one selected, the earlier pick or the smallest Whisper.
    static func cards(selected: String, firstRunPick: String, catalog: [ModelVariant]) -> [ModelVariant] {
        let recommended = recommended(in: catalog)
        let light = [selected, firstRunPick, ModelCatalog.fallbackModelID]
            .lazy
            .filter { $0 != recommended?.id }
            .compactMap { id in catalog.first { $0.id == id } }
            .first
        return [light, recommended].compactMap { $0 }
    }
}
