import Foundation

/// The short list of names a marker can be given while a take records, as Settings keeps it.
enum MarkerLabels {
    static let maxCount = 6
    static let maxLength = 24

    /// The list a first launch starts with, in the interface language; it is saved as plain text from then on.
    static func defaults(bundle: Bundle = .main) -> [String] {
        [
            String(localized: "Decision", bundle: bundle),
            String(localized: "Action item", bundle: bundle),
            String(localized: "Question", bundle: bundle),
        ]
    }

    /// What a typed label is saved as: one line of at most `maxLength` characters.
    static func typed(_ text: String) -> String {
        String(text.replacing(/[\r\n]+/, with: " ").prefix(maxLength))
    }

    /// A label as a marker keeps it: trimmed, on one line, at most `maxLength` characters; nil when nothing is left.
    static func cleaned(_ label: String?) -> String? {
        guard let label else { return nil }
        let trimmed = typed(label.trimmingCharacters(in: .whitespacesAndNewlines)).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The labels the menus offer: the saved ones that aren't blank, in their order, at most `maxCount`.
    static func offered(_ saved: [String]) -> [String] {
        Array(saved.compactMap(cleaned).prefix(maxCount))
    }
}
