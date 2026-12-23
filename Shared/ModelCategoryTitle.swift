import Foundation
import ParolaCore

extension ModelCategory {
    /// The heading a model list shows over the category, in the interface language.
    var title: String {
        switch self {
        case .recommended: return String(localized: "Recommended")
        case .fastest: return String(localized: "Fastest")
        case .mostAccurate: return String(localized: "Highest accuracy")
        case .compact: return String(localized: "Smallest")
        case .specialized: return String(localized: "Specialized")
        case .added: return String(localized: "Added by you")
        }
    }
}

extension ModelVariant {
    /// The catalog writes its taglines in English; the apps' string catalogs hold them in the other languages.
    var localizedTagline: String { String(localized: String.LocalizationValue(tagline)) }
}
