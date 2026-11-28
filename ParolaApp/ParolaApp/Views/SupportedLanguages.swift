import Foundation
import ParolaCore

/// The short list: what the summary language and the translation fallbacks offer, and what Apple Speech takes until its locales load.
enum SupportedLanguages {
    static let codes: [String] = [
        "en", "it", "es", "fr", "de", "pt", "nl", "ja", "zh", "ko", "ar", "ru", "hi",
    ]

    private static let fallbackNames: [String: String] = [
        "en": "English",
        "it": "Italian",
        "es": "Spanish",
        "fr": "French",
        "de": "German",
        "pt": "Portuguese",
        "nl": "Dutch",
        "ja": "Japanese",
        "zh": "Chinese",
        "ko": "Korean",
        "ar": "Arabic",
        "ru": "Russian",
        "hi": "Hindi",
    ]

    static func displayName(for code: String) -> String {
        let fallback = fallbackNames[code] ?? WhisperLanguages.englishName(for: code) ?? code
        guard let localized = Locale.current.localizedString(forLanguageCode: code) else {
            return fallback
        }
        return localized.capitalized(with: Locale.current)
    }

    /// The name in English whatever the UI language, for a prompt to a model.
    static func englishName(for code: String) -> String {
        fallbackNames[code] ?? WhisperLanguages.englishName(for: code)
            ?? Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
    }

    /// The language's name in itself, or nil when it would only repeat the localized one.
    static func endonym(for code: String) -> String? {
        let locale = Locale(identifier: code)
        guard let name = locale.localizedString(forLanguageCode: code), let first = name.first else { return nil }
        let endonym = String(first).uppercased(with: locale) + name.dropFirst()
        return endonym == displayName(for: code) ? nil : endonym
    }
}
