import Foundation

/// Everything a destination may put in a note, rendered once so every destination that runs for
/// the same entry sends the same bytes.
public struct DeliveryPayload: Codable, Sendable, Equatable {
    public var entryID: LibraryEntry.ID
    public var title: String
    public var aiTitle: String?
    public var shortSummary: String?
    public var createdAt: Date
    public var duration: Double?
    public var language: String
    public var modelName: String
    public var sourceURL: URL?
    public var sourceAppBundleID: String?
    public var speakers: [String]
    public var labels: [String]
    public var category: EntryCategory
    public var transcript: Transcript
    public var summary: Summary?
    public var favorites: [Int]
    /// The lines written about the recording, earliest first; nil when there are none. A destination sends them only with its Notes switch on, and `markdown` leaves them out.
    public var takeNotes: [TakeNote]?
    public var markdown: String
    /// Personal data was hidden in the title, so another recording's can read the same.
    public private(set) var titleIsHidden: Bool?

    public init(
        entryID: LibraryEntry.ID,
        title: String,
        aiTitle: String? = nil,
        shortSummary: String? = nil,
        createdAt: Date,
        duration: Double? = nil,
        language: String,
        modelName: String,
        sourceURL: URL? = nil,
        sourceAppBundleID: String? = nil,
        speakers: [String] = [],
        labels: [String] = [],
        category: EntryCategory = .transcription,
        transcript: Transcript,
        summary: Summary? = nil,
        favorites: [Int] = [],
        takeNotes: [TakeNote] = [],
        markdown: String
    ) {
        self.entryID = entryID
        self.title = title
        self.aiTitle = aiTitle
        self.shortSummary = shortSummary
        self.createdAt = createdAt
        self.duration = duration
        self.language = language
        self.modelName = modelName
        self.sourceURL = sourceURL
        self.sourceAppBundleID = sourceAppBundleID
        self.speakers = speakers
        self.labels = labels
        self.category = category
        self.transcript = transcript
        self.summary = summary
        self.favorites = favorites
        self.takeNotes = takeNotes.isEmpty ? nil : takeNotes
        self.markdown = markdown
    }

    /// The payload for a library entry. The Markdown comes from the standard `.md` export with
    /// speaker labels on, so a note reads the way an exported transcript does.
    public init(entry: LibraryEntry, document: ParolaDocument) throws {
        let markdown = try Self.markdown(of: document.transcript, title: entry.title)
        self.init(
            entryID: entry.id,
            title: entry.title,
            aiTitle: entry.aiTitle,
            shortSummary: entry.shortSummary,
            createdAt: entry.createdAt,
            duration: entry.durationSeconds ?? document.transcript.durationSeconds,
            language: entry.language,
            modelName: entry.modelName,
            sourceURL: document.transcript.sourceURL,
            sourceAppBundleID: entry.sourceAppBundleID,
            speakers: document.transcript.uniqueSpeakers,
            labels: entry.labels,
            category: entry.category,
            transcript: document.transcript,
            summary: document.transcript.summary,
            favorites: entry.favoriteSegments.sorted(),
            takeNotes: entry.takeNotes.tidied(),
            markdown: markdown
        )
    }

    private static func markdown(of transcript: Transcript, title: String) throws -> String {
        var spec = ExportSpec.standard(for: .md)
        spec.options.speakers = true
        spec.options.documentTitle = title
        return try Exporters.exporter(for: spec).renderText(transcript)
    }

    /// The hidden copy of the payload and how much is hidden in it. Every field that can carry words goes through the search, and the Markdown
    /// is written again from the hidden transcript.
    public func hidingPersonalData(with finder: PersonalDataFinder) async throws -> (payload: DeliveryPayload, count: PersonalDataCount) {
        var carried = transcript
        carried.summary = summary ?? transcript.summary
        let content = PersonalDataContent(
            transcript: carried, title: title, aiTitle: aiTitle, shortSummary: shortSummary, labels: labels, takeNotes: takeNotes ?? []
        )
        let search = await finder.search(content)
        let hidden = search.mask().hiding(content)
        var out = self
        out.transcript = hidden.transcript
        out.title = hidden.title ?? ""
        out.titleIsHidden = out.title != title
        out.aiTitle = hidden.aiTitle
        out.shortSummary = hidden.shortSummary
        out.summary = hidden.transcript.summary
        out.labels = hidden.labels
        out.takeNotes = hidden.takeNotes.isEmpty ? nil : hidden.takeNotes
        out.speakers = hidden.transcript.uniqueSpeakers
        out.sourceURL = hidden.transcript.sourceURL
        out.markdown = try Self.markdown(of: hidden.transcript, title: out.title)
        return (out, search.count())
    }

    /// The starred segments, in transcript order.
    public var favoriteSegments: [TranscriptSegment] {
        let starred = Set(favorites)
        return transcript.segments.filter { starred.contains($0.id) }
    }
}

/// Why there is no payload to build, now or on any later retry.
public enum DeliveryPayloadError: Error, LocalizedError, Equatable {
    case entryGone(LibraryEntry.ID)

    public var errorDescription: String? {
        switch self {
        case .entryGone: return "That transcript was deleted, so there is nothing to send."
        }
    }
}

public extension DeliveryPayload {
    /// The payload for a library entry. One in Recently Deleted, or purged, throws `DeliveryPayloadError.entryGone`.
    static func load(_ entryID: LibraryEntry.ID, from library: LibraryStore) async throws -> DeliveryPayload {
        let loaded: LoadedEntry
        do {
            loaded = try await library.load(entryID)
        } catch let error as LibraryStore.LibraryError {
            guard case .notFound = error else { throw error }
            throw DeliveryPayloadError.entryGone(entryID)
        }
        guard loaded.entry.deletedAt == nil else { throw DeliveryPayloadError.entryGone(entryID) }
        return try DeliveryPayload(entry: loaded.entry, document: loaded.document)
    }
}

extension DeliveryPayload {
    /// The transcript's own chapter list, or the summary's for a transcript that never had one of its own.
    var chapters: [Chapter] {
        (transcript.chapters ?? (summary ?? transcript.summary)?.chapters ?? []).sorted { $0.start < $1.start }
    }
}
