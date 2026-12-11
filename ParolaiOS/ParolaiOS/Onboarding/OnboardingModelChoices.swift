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

extension OnboardingModelChoices {
    /// An English-only pick sets English; any other pick puts back the language the page found, so a look at an English-only model leaves nothing behind. A language changed on the page before counts as found anew.
    struct LanguageHold {
        private var found: String??
        private var lastSet: String??

        mutating func arrive(finding current: String?) {
            if lastSet != .some(current) { found = .some(current) }
        }

        mutating func language(afterPicking id: String, current: String?) -> String? {
            let language = OnboardingModelChoices.isEnglishOnly(id) ? "en" : (found ?? current)
            lastSet = .some(language)
            return language
        }
    }

    static func isEnglishOnly(_ id: String) -> Bool {
        guard case .some(.only(let codes)) = ModelCatalog.variant(id: id)?.languageScope else { return false }
        return codes == ["en"]
    }
}
