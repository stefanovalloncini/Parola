import Foundation

/// A transcript translated into one target language: the translated text of every segment that has
/// one, keyed by segment id. A transcript keeps one per language and shows one of them at a time;
/// translating into a language again replaces that language's value.
public struct TranscriptTranslation: Codable, Hashable, Sendable {
    public var targetLanguage: String
    public var segments: [Int: String]
    public var createdAt: Date
    public var provider: String

    public init(targetLanguage: String, segments: [Int: String], createdAt: Date, provider: String) {
        self.targetLanguage = targetLanguage
        self.segments = segments
        self.createdAt = createdAt
        self.provider = provider
    }

    /// The same join the merged segment's own text gets, applied to a bare id-to-text map.
    static func merging(_ segments: [Int: String], of id: Int, with nextID: Int) -> [Int: String] {
        var out = segments
        let joined = [segments[id], segments[nextID]]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        out.removeValue(forKey: nextID)
        if joined.isEmpty {
            out.removeValue(forKey: id)
        } else {
            out[id] = joined
        }
        return out
    }
}

extension Transcript {
    /// Every translation the transcript keeps, the shown one first.
    public var translations: [TranscriptTranslation] {
        (translation.map { [$0] } ?? []) + (otherTranslations ?? [])
    }

    /// The kept translation into `language`, shown or not.
    public func translation(into language: String) -> TranscriptTranslation? {
        translations.first { $0.targetLanguage == language }
    }

    /// Shows `translation`. The one shown before stays kept when it is in another language; one in the same language is replaced.
    public mutating func showTranslation(_ translation: TranscriptTranslation) {
        let others = translations.filter { $0.targetLanguage != translation.targetLanguage }
        self.translation = translation
        otherTranslations = others.isEmpty ? nil : others
    }

    /// Drops the shown translation and shows the one shown before it, if one is kept.
    @discardableResult
    public mutating func removeShownTranslation() -> TranscriptTranslation? {
        let removed = translation
        var others = otherTranslations ?? []
        translation = others.isEmpty ? nil : others.removeFirst()
        otherTranslations = others.isEmpty ? nil : others
        return removed
    }

    /// Applies one change to every kept translation, so an edit to the segments reaches the ones not shown as well.
    public mutating func updateTranslations(_ change: (TranscriptTranslation) -> TranscriptTranslation) {
        translation = translation.map(change)
        otherTranslations = otherTranslations?.map(change)
    }
}
