import Foundation
import ParolaCore

/// How long recordings keep their audio in the library: the days on offer, what stays whatever its age, and when a look asks instead of deleting.
enum AudioRetention {
    /// 0 keeps every recording's audio.
    static let dayChoices = [0, 30, 90, 365]
    static let day: TimeInterval = 24 * 60 * 60
    /// How many more recordings than the last look saw coming may go without asking again.
    static let unforeseenLimit = 5
    /// How far past a look its forecast reaches: a weekend with the Mac off.
    static let foresight: TimeInterval = 3 * day
    /// Two looks further apart than this may mean the clock jumped, so whatever is due is asked about.
    static let longestQuietGap: TimeInterval = 14 * day

    /// Whether the entry's audio may go with age, as far as its manifest tells. A pin, a favorite and Keep Audio each hold on to it.
    static func takes(_ entry: LibraryEntry) -> Bool {
        AppModel.hasStoredAudio(entry) && !AppModel.hasNoWords(entry) && entry.deletedAt == nil && entry.audioDeletedAt == nil
            && !entry.keepsAudio && !entry.pinned && entry.favoriteSegments.isEmpty
    }

    /// When the entry's days began: the day it was added. One the last look didn't count although it was made before it, such as audio
    /// put back from a backup or an entry unpinned since, starts now.
    static func countStart(of entry: LibraryEntry, in record: AudioRetentionRecord?, at now: Date) -> Date {
        guard let record else { return entry.addedAt }
        if let known = record.countedFrom[entry.id] { return known }
        return entry.addedAt >= record.lookedAt ? entry.addedAt : now
    }

    /// The entries whose days are over by `moment`, oldest first.
    static func due(_ countedFrom: [LibraryEntry.ID: Date], after days: Int, by moment: Date) -> [LibraryEntry.ID] {
        let latestStart = moment.addingTimeInterval(-Double(days) * day)
        return countedFrom.filter { $0.value <= latestStart }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }
            .map(\.key)
    }
}

/// What the person agreed to for this library, kept in the library's folder: the days, the last look, and when each recording's days began.
struct AudioRetentionRecord: Codable, Equatable, Sendable {
    var agreedDays: Int
    var lookedAt: Date
    var countedFrom: [LibraryEntry.ID: Date]
}

struct AudioFileStamp: Equatable, Sendable {
    let bytes: Int64
    let fileNumber: UInt64
}

/// The recordings whose audio would go, waiting on the sheet that lists them.
struct AudioRetentionAsk: Identifiable, Equatable, Sendable {
    enum Origin: Equatable, Sendable {
        /// The person picked the days.
        case settings
        /// A look found more than it may take by itself, or days nobody agreed to here.
        case look
    }

    struct Recording: Identifiable, Equatable, Sendable {
        let id: LibraryEntry.ID
        let title: String
        let date: Date
        let bytes: Int64
        /// The audio as it was listed: one replaced since then stays.
        let file: AudioFileStamp
    }

    let id = UUID()
    let origin: Origin
    let days: Int
    let askedAt: Date
    var countedFrom: [LibraryEntry.ID: Date]
    var recordings: [Recording]

    var bytes: Int64 { recordings.reduce(0) { $0 + $1.bytes } }
}
