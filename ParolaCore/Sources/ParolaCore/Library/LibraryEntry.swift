import Foundation

public struct LibraryEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let bundleURL: URL
    public let manifest: ParolaDocument.Manifest

    public init(id: String, bundleURL: URL, manifest: ParolaDocument.Manifest) {
        self.id = id
        self.bundleURL = bundleURL
        self.manifest = manifest
    }

    public var title: String {
        if let title = manifest.title, !title.isEmpty { return title }
        let name = manifest.originalAudioName
        guard !name.isEmpty else { return "Untitled" }
        return (name as NSString).deletingPathExtension
    }

    public var createdAt: Date { manifest.createdAt }
    public var category: EntryCategory { manifest.category }
    public var deletedAt: Date? { manifest.deletedAt }
    public var updatedAt: Date? { manifest.updatedAt }
    public var lastOpenedAt: Date? { manifest.lastOpenedAt }
    public var labels: [String] { manifest.labels }
    public var segmentNotes: [String: String] { manifest.segmentNotes }
    public var favoriteSegments: Set<Int> { Set(manifest.favoriteSegments) }
    public var pinned: Bool { manifest.pinned }
    public var durationSeconds: Double? { manifest.durationSeconds }
    public var language: String { manifest.language }
    public var modelName: String { manifest.modelName }
    public var sourceDigest: String? { manifest.sourceDigest }
    public var transcriptionSeconds: Double? { manifest.transcriptionSeconds }
    public var wordCount: Int? { manifest.wordCount }
    public var sourceAppBundleID: String? { manifest.sourceAppBundleID }
    public var sourceLink: String? { manifest.sourceLink }
    public var folderID: UUID? { manifest.folderID }
    public var aiTitle: String? { manifest.aiTitle }
    public var shortSummary: String? { manifest.shortSummary }
    public var deliveries: [DeliveryReceipt] { manifest.deliveries }
    public var speakerAssignments: [String: UUID] { manifest.speakerAssignments }
    /// The calendar guests offered first when this recording's speakers are named.
    public var speakerCandidates: [SpeakerCandidate] { manifest.speakerCandidates ?? [] }
    /// When the user deleted this entry's audio; nil while it has its audio or never had any.
    public var audioDeletedAt: Date? { manifest.audioDeletedAt }
    /// The moments flagged in this recording, earliest first.
    public var flags: [EntryFlag] { (manifest.flags ?? []).sortedByTime() }
    public var takeNotes: [TakeNote] { (manifest.takeNotes ?? []).sortedByTime() }
    /// Whether a run wrote down all of this entry's audio in the language spoken, and the transcript still holds clearly that much. Fixing
    /// words moves their count by one or two in a hundred; more than a twentieth gone, three minutes of an hour's talk, means lines were cut
    /// that only the audio still holds.
    public var isFullyTranscribed: Bool {
        guard let written = manifest.fullTranscriptionWords, written > 0, let words = manifest.wordCount else { return false }
        return written - words <= written / 20
    }
    /// When this library took the entry in: the moment its id was made, or its own date when that is later. A bundle brought in from elsewhere keeps the older date it was made on.
    public var addedAt: Date { max(createdAt, Self.date(inID: id) ?? createdAt) }
    /// The people this transcript's speakers stand for.
    public var personIDs: Set<UUID> { Set(manifest.speakerAssignments.values) }

    /// Whether one of this transcript's speakers stands for that person, without building the set —
    /// this is the question a list filter asks of every row.
    public func assigns(personID: UUID) -> Bool {
        manifest.speakerAssignments.values.contains(personID)
    }

    public func note(forSegment id: Int) -> String? {
        manifest.segmentNotes[String(id)]
    }

    public func isFavorite(segment id: Int) -> Bool {
        manifest.favoriteSegments.contains(id)
    }

    /// The UTC moment `LibraryStore` starts an id with, such as 20261223T044500-…; nil for an id made any other way.
    static func date(inID id: String) -> Date? {
        let stamp = Array(id.utf8.prefix(16))
        guard stamp.count == 16, stamp[8] == UInt8(ascii: "T"), stamp[15] == UInt8(ascii: "-") else { return nil }
        func number(_ range: Range<Int>) -> Int? { Int(String(decoding: stamp[range], as: UTF8.self)) }
        guard let year = number(0..<4), let month = number(4..<6), let day = number(6..<8),
              let hour = number(9..<11), let minute = number(11..<13), let second = number(13..<15) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }

    public static func == (lhs: LibraryEntry, rhs: LibraryEntry) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

public struct LoadedEntry: Sendable {
    public let entry: LibraryEntry
    public let document: ParolaDocument

    public init(entry: LibraryEntry, document: ParolaDocument) {
        self.entry = entry
        self.document = document
    }
}
