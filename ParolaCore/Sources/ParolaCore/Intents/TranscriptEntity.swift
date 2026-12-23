import AppIntents
import CoreSpotlight
import Foundation

@available(macOS 26.0, iOS 26.0, *)
public struct TranscriptEntity: AppEntity, IndexedEntity {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Transcript")
    public static let defaultQuery = TranscriptEntityQuery()
    #if os(iOS)
    @available(iOS 27.3, *)
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif

    public let id: String

    @Property(title: "Title")
    public var title: String

    @Property(title: "Date")
    public var date: Date

    @Property(title: "Length")
    public var length: Measurement<UnitDuration>?

    @DeferredProperty(title: "Transcript Text")
    public var text: String {
        get async throws { try await TranscriptEntityLookup.text(of: id, in: .current) }
    }

    @DeferredProperty(title: "Summary")
    public var summary: String? {
        get async throws { try await TranscriptEntityLookup.storedSummary(of: id, in: .current) }
    }

    public init(id: String, title: String, date: Date, durationSeconds: Double?) {
        self.id = id
        self.title = title
        self.date = date
        self.length = durationSeconds.map { Measurement(value: $0, unit: .seconds) }
    }

    init(entry: LibraryEntry) {
        let shownTitle = IntentPerformers.entryTitle.withLock { $0 }
        self.init(id: entry.id, title: shownTitle?(entry) ?? entry.title, date: entry.createdAt, durationSeconds: entry.durationSeconds)
    }

    public var displayRepresentation: DisplayRepresentation {
        let when = date.formatted(date: .abbreviated, time: .shortened)
        let subtitle = length.map { "\(when) · \(Self.lengthText($0.value))" } ?? when
        return DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)")
    }

    static func lengthText(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        guard whole >= 60 else {
            return Duration.seconds(whole).formatted(.units(allowed: [.seconds], width: .abbreviated))
        }
        return Duration.seconds((whole + 30) / 60 * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

@available(macOS 26.0, iOS 26.0, *)
public struct TranscriptEntityQuery: EntityStringQuery {
    public init() {}

    public func entities(for identifiers: [String]) async throws -> [TranscriptEntity] {
        await TranscriptEntityLookup.entities(for: identifiers, in: .current)
    }

    public func entities(matching string: String) async throws -> [TranscriptEntity] {
        await TranscriptEntityLookup.search(string, in: .current)
    }

    public func suggestedEntities() async throws -> [TranscriptEntity] {
        await TranscriptEntityLookup.suggested(in: .current)
    }
}

@available(macOS 26.0, iOS 26.0, *)
/// Reads for the entity and its actions. A store the app registered is read as the app sees it; the shared reader store is rescanned because it can't see the app's writes through its caches.
public enum TranscriptEntityLookup {
    public static let suggestedLimit = 10
    public static let searchLimit = 25

    public struct Source: Sendable {
        let store: LibraryStore
        let rescan: Bool

        public init(store: LibraryStore, rescan: Bool) {
            self.store = store
            self.rescan = rescan
        }

        public static var current: Source {
            if let registered = IntentPerformers.library.withLock({ $0 }) {
                return Source(store: registered, rescan: false)
            }
            return Source(store: LibraryStore.shared, rescan: true)
        }

        func prepared() async -> LibraryStore {
            if rescan { await store.dropCaches() }
            return store
        }
    }

    public static func entities(for ids: [String], in source: Source) async -> [TranscriptEntity] {
        let store = await source.prepared()
        let active = Dictionary(await store.list().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { active[$0].map(TranscriptEntity.init(entry:)) }
    }

    public static func suggested(in source: Source) async -> [TranscriptEntity] {
        let store = await source.prepared()
        return await store.list().prefix(suggestedLimit).map(TranscriptEntity.init(entry:))
    }

    public static func search(_ text: String, in source: Source) async -> [TranscriptEntity] {
        let store = await source.prepared()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return await suggested(in: Source(store: store, rescan: false)) }
        let matches = await store.search(query, snippetLimit: 0).prefix(searchLimit)
        let active = Dictionary(await store.list().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return matches.compactMap { active[$0.entryID].map(TranscriptEntity.init(entry:)) }
    }

    public static func text(of id: String, in source: Source) async throws -> String {
        let transcript = try await loaded(id, in: source).document.transcript
        return await outgoing(PersonalDataContent(transcript: transcript)).transcript.text
    }

    /// The hidden copy while the app hides personal data in what leaves it.
    private static func outgoing(_ content: PersonalDataContent) async -> PersonalDataContent {
        guard let finder = await MainActor.run(body: { IntentPerformers.personalDataFinder?() }) else { return content }
        return await finder.search(content).mask().hiding(content)
    }

    public static func storedSummary(of id: String, in source: Source) async throws -> String? {
        let transcript = try await loaded(id, in: source).document.transcript
        let text = await outgoing(PersonalDataContent(transcript: transcript)).transcript.summary?.page()
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    public static func summary(of id: String, in source: Source) async throws -> String {
        let loaded = try await loaded(id, in: source)
        let content = PersonalDataContent(transcript: loaded.document.transcript)
        guard let text = await outgoing(content).transcript.summary?.page(), !text.isEmpty else {
            throw ParolaIntentError.noSummary(title: loaded.entry.title)
        }
        return text
    }

    public static func exportable(_ id: String, in source: Source) async throws -> (title: String, transcript: Transcript, takeNotes: [TakeNote]) {
        let loaded = try await loaded(id, in: source)
        let content = await outgoing(PersonalDataContent(
            transcript: loaded.document.transcript, title: loaded.entry.title, takeNotes: loaded.entry.takeNotes
        ))
        return (content.title ?? "", content.transcript, content.takeNotes)
    }

    /// Adds `text` on a new line of the note on the line spoken at `seconds`, or on the last line when nil, and returns that line's id.
    @discardableResult
    public static func addToNote(_ text: String, at seconds: Double?, of id: String, in source: Source) async throws -> Int {
        let added = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !added.isEmpty else { throw ParolaIntentError.emptyText }
        let loaded = try await loaded(id, in: source)
        guard let line = noteLine(in: loaded.document.transcript.segments, at: seconds) else {
            throw ParolaIntentError.noLines(title: loaded.entry.title)
        }
        let existing = loaded.entry.segmentNotes[String(line.id)] ?? ""
        try await source.store.setSegmentNote(existing.isEmpty ? added : existing + "\n" + added, segmentID: line.id, for: id)
        return line.id
    }

    static func noteLine(in segments: [TranscriptSegment], at seconds: Double?) -> TranscriptSegment? {
        guard let seconds else { return segments.last }
        return segments.last { $0.start <= seconds } ?? segments.first
    }

    private static func loaded(_ id: String, in source: Source) async throws -> LoadedEntry {
        let store = await source.prepared()
        do {
            let loaded = try await store.load(id)
            guard loaded.entry.deletedAt == nil else { throw ParolaIntentError.transcriptNotFound }
            return loaded
        } catch LibraryStore.LibraryError.notFound {
            throw ParolaIntentError.transcriptNotFound
        }
    }
}
