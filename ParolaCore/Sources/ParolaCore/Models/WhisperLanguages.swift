import Foundation
import WhisperKit

/// The languages Whisper was trained on, the list a model that takes any language is offered with.
public enum WhisperLanguages {
    public static let codes: Set<String> = Set(Constants.languages.values)

    /// The code Whisper takes for a language someone typed: "en", "EN" and "en-US" all give "en"; nil when Whisper has no such language.
    public static func code(for typed: String) -> String? {
        let lowered = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = lowered.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? lowered
        return codes.contains(base) ? base : nil
    }

    /// Whisper's own English name, for a code the system has no name for ("jw", "haw").
    public static func englishName(for code: String) -> String? {
        Constants.languages
            .filter { $0.value == code }
            .map(\.key)
            .sorted()
            .first?
            .capitalized
    }
}
