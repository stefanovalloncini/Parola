import AppKit
import Foundation
import Observation
import ParolaCore
import SwiftUI

/// One library entry open in a window of its own: its document, its own player and clock, its own search.
@MainActor
@Observable
final class EntryWindowSession {
    let entryID: LibraryEntry.ID

    private(set) var document: ParolaDocument?
    private(set) var title: String
    private(set) var isLoading = true
    private(set) var loadFailed = false
    var showsInfo = false

    let playback = TranscriptPlayback()
    let find: TranscriptFinder

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?
    @ObservationIgnored private(set) var appliedUpdatedAt: Date?
    private var appliedDurationSeconds: Double?
    /// Counts the bundle reads, so a test can tell a skipped reload from a silent one.
    @ObservationIgnored private(set) var loadGeneration = 0

    init(entryID: LibraryEntry.ID, model: AppModel) {
        self.entryID = entryID
        self.model = model
        self.find = TranscriptFinder(clock: model.clock)
        // The title the main window's header and the bridge's displayTitle use, so a driver finds it by name.
        self.title = model.libraryEntry(id: entryID)
            .map { LibraryEntryDisplay.listTitle(for: $0, showsAITitle: model.showAITitles) }
            ?? String(localized: "Transcript")
        playback.adoptRate(model.playbackRate)
        playback.skipsSilences = { [weak model] in model?.skipSilences ?? false }
        playback.onStartedPlaying = { [weak model] in model?.readAloud.mediaStartedPlaying() }
        find.onSelect = { [weak self] id in self?.playback.currentSegmentID = id }
        load()
    }

    // MARK: - What the window shows

    var transcript: Transcript? { document?.transcript }

    /// The rows the window draws: every segment that has something to say, built once per load.
    private(set) var visibleSegments: [TranscriptSegment] = []

    var entry: LibraryEntry? { model.libraryEntry(id: entryID) }

    /// Rebuilt when the document lands, not per row: every visible row reads it.
    private(set) var favorites: Set<Int> = []

    var translations: [Int: String] { document?.transcript.translation?.segments ?? [:] }

    var translationLanguage: String? { document?.transcript.translation?.targetLanguage }

    private(set) var speakers: [String] = []

    /// The library's count when it has one: `LibraryStore` keeps it with every transcript write.
    private(set) var wordCount = 0

    /// What the flowing view rebuilds on, taken once per load instead of hashed on every body pass.
    private(set) var contentSignature = 0

    /// The library's length first: a correction measured from the media lands there, never in transcript.json.
    var durationSeconds: Double {
        appliedDurationSeconds ?? document?.transcript.durationSeconds ?? 0
    }

    /// The colour each speaker label wears in this window, read from this entry's own map.
    /// Cached with the document: rebuilding it cost a person lookup per assignment per row.
    private(set) var speakerColorIndices: [String: Int] = [:]

    private func rebuildSideMaps() {
        favorites = Set(document?.manifest.favoriteSegments ?? [])
        var indices: [String: Int] = [:]
        for (label, personID) in document?.manifest.speakerAssignments ?? [:] {
            guard let person = model.person(id: personID) else { continue }
            indices[label] = person.colorIndex
        }
        speakerColorIndices = indices
    }

    private func rebuildDerivations(storedWordCount: Int?) {
        let transcript = transcript
        let uniqueSpeakers = transcript?.uniqueSpeakers ?? []
        if uniqueSpeakers != speakers { speakers = uniqueSpeakers }
        let words = storedWordCount ?? transcript?.wordCount ?? 0
        if words != wordCount { wordCount = words }
        let signature = ContinuousChunks.contentSignature(
            segments: transcript?.segments ?? [],
            useSpeakerColor: uniqueSpeakers.count >= 2,
            favoritesOnly: false,
            favorites: favorites,
            translations: translations,
            speakerColorIndices: speakerColorIndices
        )
        if signature != contentSignature { contentSignature = signature }
    }

    func isFavorite(_ segmentID: TranscriptSegment.ID) -> Bool {
        favorites.contains(segmentID)
    }

    // MARK: - Loading

    private func load() {
        startLoad(keepingPlace: false)
    }

    /// Re-reads the bundle after the library changed, keeping the window where the reader left it.
    func reload() {
        startLoad(keepingPlace: true)
    }

    /// What a library bump calls: any entry's change bumps the counter, only this one's is worth a read.
    func reloadIfEntryChanged() {
        guard let entry = model.libraryEntry(id: entryID) else {
            if !loadFailed { reload() }
            return
        }
        let shown = LibraryEntryDisplay.listTitle(for: entry, showsAITitle: model.showAITitles)
        if shown != title { title = shown }
        guard entry.updatedAt != appliedUpdatedAt else { return }
        reload()
    }

    private func startLoad(keepingPlace: Bool) {
        loadGeneration += 1
        loadTask?.cancel()
        loadTask = Task { [model, entryID] in
            do {
                let loaded = try await model.library.load(entryID)
                guard !Task.isCancelled else { return }
                // A trashed entry stops here: showing it would reload the bundle on every library change and edit it in the trash.
                guard loaded.entry.deletedAt == nil else { markUnavailable(); return }
                apply(loaded, keepingPlace: keepingPlace)
            } catch {
                guard !Task.isCancelled else { return }
                markUnavailable()
            }
        }
    }

    private func apply(_ loaded: LoadedEntry, keepingPlace: Bool) {
        document = loaded.document
        title = LibraryEntryDisplay.listTitle(for: loaded.entry, showsAITitle: model.showAITitles)
        appliedUpdatedAt = loaded.entry.updatedAt
        appliedDurationSeconds = loaded.entry.durationSeconds
        isLoading = false
        loadFailed = false
        rebuildSegmentIndex()
        rebuildSideMaps()
        rebuildDerivations(storedWordCount: loaded.entry.wordCount)
        playback.segments = transcript?.segments ?? []
        playback.durationSeconds = durationSeconds
        find.transcript = transcript
        let audioURL = loaded.document.audioURL
        if let audioURL, playback.player == nil || !keepingPlace || audioURL != playback.installedURL {
            playback.install(url: audioURL)
        } else if audioURL == nil {
            playback.tearDown()
        }
        // A reload can move the segment under a standing clock, unless the reader's selection still names one; a first load has no clock to honour.
        if keepingPlace, !playback.segments.contains(where: { $0.id == playback.currentSegmentID }) {
            playback.updateCurrentSegment(time: playback.currentTime)
        }
    }

    private func markUnavailable() {
        document = nil
        appliedUpdatedAt = nil
        appliedDurationSeconds = nil
        isLoading = false
        loadFailed = true
        rebuildSegmentIndex()
        rebuildSideMaps()
        rebuildDerivations(storedWordCount: nil)
        playback.segments = []
        playback.durationSeconds = 0
        find.transcript = nil
        playback.tearDown()
    }

    private func rebuildSegmentIndex() {
        let segments = transcript?.segments ?? []
        visibleSegments = segments.filter {
            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Frees the window's player and its observers. The registry calls this when the window closes.
    func release() {
        loadTask?.cancel()
        loadTask = nil
        find.cancelPendingScan()
        playback.tearDown()
    }

    // MARK: - Copying

    func copyTranscript(to pasteboard: NSPasteboard = .general) async {
        guard let transcript, !transcript.segments.isEmpty else { return }
        await model.copyTranscriptAsPlainText(transcript, to: pasteboard)
    }
}
