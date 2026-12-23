import Foundation
import ParolaCore

/// What the library says about one model: when it last wrote a transcript, and how fast it was on this Mac.
struct ModelUse: Equatable, Sendable {
    var lastTranscript: Date?
    var audioSeconds = 0.0
    var transcriptionSeconds = 0.0

    /// Under ten minutes of measured audio the load weighs more than the work, so nothing is claimed.
    static let measuredSeconds = 600.0
    static let restDays = 60

    var secondsPerHour: Double? {
        guard audioSeconds >= Self.measuredSeconds, transcriptionSeconds > 0 else { return nil }
        return 3600 * transcriptionSeconds / audioSeconds
    }

    static func read(_ entries: [LibraryEntry]) -> [String: ModelUse] {
        entries.reduce(into: [:]) { uses, entry in
            var use = uses[entry.modelName] ?? ModelUse()
            use.lastTranscript = max(use.lastTranscript ?? .distantPast, entry.transcribedAt)
            if let audio = entry.durationSeconds, let taken = entry.transcriptionSeconds, audio > 0, taken > 0 {
                use.audioSeconds += audio
                use.transcriptionSeconds += taken
            }
            uses[entry.modelName] = use
        }
    }

    /// The installed models nothing has asked for in two months: none that a choice names, and none that came here since.
    static func resting(
        _ installed: [ModelInfo], uses: [String: ModelUse], keeping chosen: Set<String>, now: Date = Date()
    ) -> [ModelInfo] {
        let since = now.addingTimeInterval(-Double(restDays) * 86_400)
        return installed.filter { info in
            guard info.isInstalled, !chosen.contains(info.name), ModelCatalog.shippedVariant(id: info.name) != nil, let folder = info.installedURL,
                  let came = try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate, came < since else { return false }
            return uses[info.name]?.lastTranscript.map { $0 < since } ?? true
        }
    }
}
