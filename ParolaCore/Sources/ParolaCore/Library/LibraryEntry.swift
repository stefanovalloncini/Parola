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
