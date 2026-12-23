import Foundation
import ParolaCore

/// What the library and the models folder say about one model: when it last wrote a transcript, when it was last loaded, and how fast
/// it was on this Mac.
struct ModelUse: Equatable, Sendable {
    var lastTranscript: Date?
    /// Dictation and live text count too, which leave no transcript in the library.
    var lastLoad: Date?
    var audioSeconds = 0.0
    var transcriptionSeconds = 0.0

    /// Under ten minutes of measured audio the load weighs more than the work, so nothing is claimed.
    static let measuredSeconds = 600.0
    static let restDays = 60

    var secondsPerHour: Double? {
        guard audioSeconds >= Self.measuredSeconds, transcriptionSeconds > 0 else { return nil }
        return 3600 * transcriptionSeconds / audioSeconds
    }

    static func read(_ entries: [LibraryEntry], in store: ModelStore = .shared) -> [String: ModelUse] {
        var uses = ModelCatalog.all.reduce(into: [String: ModelUse]()) { uses, variant in
            if let date = store.lastUse(of: variant.id) { uses[variant.id] = ModelUse(lastLoad: date) }
        }
        for entry in entries {
            var use = uses[entry.modelName] ?? ModelUse()
            use.lastTranscript = max(use.lastTranscript ?? .distantPast, entry.transcribedAt)
            if let audio = entry.durationSeconds, let taken = entry.transcriptionSeconds, audio > 0, taken > 0 {
                use.audioSeconds += audio
                use.transcriptionSeconds += taken
            }
            uses[entry.modelName] = use
        }
        return uses
    }

    /// The installed models nothing has asked for in two months: none that a choice names, none that came here since, and none whose
    /// last use nobody noted.
    static func resting(
        _ installed: [ModelInfo], uses: [String: ModelUse], keeping chosen: Set<String>, now: Date = Date()
    ) -> [ModelInfo] {
        let since = now.addingTimeInterval(-Double(restDays) * 86_400)
        return installed.filter { info in
            guard info.isInstalled, !chosen.contains(info.name), ModelCatalog.shippedVariant(id: info.name) != nil, let folder = info.installedURL,
                  let came = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate, came < since,
                  let loaded = uses[info.name]?.lastLoad, loaded < since else { return false }
            return uses[info.name]?.lastTranscript.map { $0 < since } ?? true
        }
    }
}
