import Foundation
import ParolaCore

/// The rule for audio that goes by age: the days on offer, what may go at all, and what proves that a transcript can take its audio's place.
enum AudioRetention {
    /// 0 keeps all audio.
    static let dayChoices = [0, 30, 90, 365]
    static let day: TimeInterval = 24 * 60 * 60
    /// How far past a look its forecast reaches, a weekend with the Mac off. Only what it foresaw goes without asking.
    static let foresight: TimeInterval = 3 * day
    /// Two looks further apart than this may mean the clock jumped, so whatever is due is asked about.
    static let longestQuietGap: TimeInterval = 14 * day

    /// An audio file as it is now: how long it runs, and how many of its audio tracks hold sound.
    struct Measured: Equatable, Sendable {
        var seconds: Double
        var audioTracks: Int
    }

    /// Whether the entry's manifest lets its audio go with age. A pin and a favorite each hold on to it.
    static func takes(_ entry: LibraryEntry) -> Bool {
        AppModel.hasStoredAudio(entry) && !AppModel.hasNoWords(entry) && entry.deletedAt == nil && entry.audioDeletedAt == nil
            && !entry.pinned && entry.favoriteSegments.isEmpty
    }

    /// Whether the entry holds proof that a run wrote down all of its audio in the language spoken: the mark its landing left. An entry
    /// without the mark is proved only by a finished file run of an engine that can't translate, and not where a track may have joined later.
    static func isProved(_ transcript: Transcript, of entry: LibraryEntry) -> Bool {
        guard transcript.audioTrack == nil else { return false }
        if entry.manifest.isFullTranscription == true { return true }
        guard let ran = transcript.transcriptionSeconds, ran > 0, entry.manifest.source != .systemAudio,
              entry.manifest.conversationSpeakers == nil, let engine = ModelCatalog.variant(id: transcript.modelName)?.engineID else { return false }
        return enginesThatOnlyTranscribe.contains(engine)
    }

    /// Whisper and the online services can also put the words into English, which a stored transcript doesn't tell.
    private static let enginesThatOnlyTranscribe: Set<EngineID> = [.parakeet, .appleSpeech, .cohere]

    /// Whether the words reach the end of the file's only audio track. A tenth of it may be missing, five minutes at most.
    static func reachesTheEnd(_ transcript: Transcript, of audio: Measured) -> Bool {
        guard audio.audioTracks == 1, let end = transcript.segments.map(\.end).max() else { return false }
        return audio.seconds - end <= min(audio.seconds / 10, 5 * 60)
    }

    /// When the entry's days began: the day it was added. They start anew for one the last look didn't count although it was here, such as one
    /// unpinned since, and for one whose file isn't the one that look saw.
    static func count(for entry: LibraryEntry, file: UInt64, in agreement: AudioRetentionAgreement?, at now: Date) -> AudioRetentionAgreement.Count {
        guard let agreement else { return .init(from: entry.addedAt, file: file) }
        if let known = agreement.counts[entry.id] { return known.file == file ? known : .init(from: now, file: file) }
        return .init(from: entry.addedAt >= agreement.lookedAt ? entry.addedAt : now, file: file)
    }

    /// The entries whose days are over by `moment`, oldest first.
    static func due(_ counts: [LibraryEntry.ID: AudioRetentionAgreement.Count], after days: Int, by moment: Date) -> [LibraryEntry.ID] {
        let latestStart = moment.addingTimeInterval(-Double(days) * day)
        return counts.filter { $0.value.from <= latestStart }
            .sorted { ($0.value.from, $0.key) < ($1.value.from, $1.key) }
            .map(\.key)
    }
}

/// What the person agreed to for this library, kept in the library's folder: the days, the last look, and when each entry's days began.
struct AudioRetentionAgreement: Codable, Equatable, Sendable {
    struct Count: Codable, Equatable, Sendable {
        var from: Date
        /// The number the audio file has on its disk: a copy put back from a backup gets another.
        var file: UInt64
    }

    var days: Int
    var lookedAt: Date
    var counts: [LibraryEntry.ID: Count]
}

/// The recordings whose audio would go, waiting on the sheet that lists them.
struct AudioRetentionAsk: Identifiable, Equatable, Sendable {
    enum Reason: Equatable, Sendable {
        /// The person picked the days in Settings.
        case chosen
        /// A look found audio due that the last one didn't foresee.
        case unforeseen
        /// The setting is on, and this library holds no yes to it, or an old one.
        case notAgreed
    }

    struct Recording: Identifiable, Equatable, Sendable {
        let id: LibraryEntry.ID
        let title: String
        let date: Date
        let bytes: Int64
    }

    let id = UUID()
    let reason: Reason
    let days: Int
    let askedAt: Date
    var counts: [LibraryEntry.ID: AudioRetentionAgreement.Count]
    var recordings: [Recording]

    var bytes: Int64 { recordings.reduce(0) { $0 + $1.bytes } }
}

/// How far a long read or delete is.
struct AudioRetentionProgress: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        case reading, deleting
    }

    let step: Step
    let done: Int
    let total: Int
}
