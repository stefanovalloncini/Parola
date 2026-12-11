import Foundation
import ParolaCore

/// The two models the model page shows as cards, both able to record a take: the person's light pick, then the catalog's recommended one.
enum OnboardingModelChoices {
    static func recommended(in catalog: [ModelVariant]) -> ModelVariant? {
        catalog.first { $0.category == .recommended && ModelCatalog.canStream(id: $0.id, for: .take) }
    }

    /// Card one is the selection, else the first-run pick, else the smallest Whisper, whichever can record and isn't the recommended one.
    static func cards(selected: String, firstRunPick: String, catalog: [ModelVariant]) -> [ModelVariant] {
        let recommended = recommended(in: catalog)
        let light = [selected, firstRunPick, ModelCatalog.fallbackModelID]
            .lazy
            .filter { $0 != recommended?.id && ModelCatalog.canStream(id: $0, for: .take) }
            .compactMap { id in catalog.first { $0.id == id } }
            .first
        return [light, recommended].compactMap { $0 }
    }
}
