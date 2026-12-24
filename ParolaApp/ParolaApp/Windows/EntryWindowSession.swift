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
    var speakerFilter: SpeakerFilter?
    /// Counts the double clicks on text this window can't edit; the window flashes its hint on each.
    private(set) var editHintRequests = 0
    /// Moves with each load, so the shared transcript views know the text changed.
    private(set) var transcriptVersion = 0

    let playback = TranscriptPlayback()
    let find: TranscriptFinder
    @ObservationIgnored weak var window: NSWindow?

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?
    @ObservationIgnored private var pendingHit: LibrarySearchHit?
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
            .map { LibraryEntryDisplay.listTitle(for: $0, showsAITitle: model.settings.showAITitles) }
            ?? String(localized: "Transcript")
        playback.adoptRate(model.settings.playbackRate)
        playback.skipsSilences = { [weak model] in model?.settings.skipSilences ?? false }
        playback.onStartedPlaying = { [weak model] in model?.readAloud.mediaStartedPlaying() }
        playback.publishNowPlaying(to: model.nowPlayingOwner.lane()) { [weak self] in self?.title ?? "" }
        playback.refusesRemoteCommands = { [weak model] in model?.readAloud.nowPlayingRefused ?? false }
        find.onSelect = { [weak self] id in self?.playback.currentSegmentID = id }
        load()
    }

    // MARK: - What the window shows

    var transcript: Transcript? { document?.transcript }

    var entry: LibraryEntry? { model.libraryEntry(id: entryID) }

    /// Copied out of the library row on every library change, each only when it differs, so a star, a note or a person set in the main window shows here at once.
    private(set) var favorites: Set<Int> = []
    private(set) var notes: [String: String] = [:]
    private(set) var speakerAssignments: [String: UUID] = [:]
    private(set) var flags: [EntryFlag] = []

    var translationLanguage: String? { document?.transcript.translation?.targetLanguage }

    private(set) var speakers: [String] = []

    /// The library's count when it has one: `LibraryStore` keeps it with every transcript write.
    private(set) var wordCount = 0

    /// The library's length first: a correction measured from the media lands there, never in transcript.json.
    var durationSeconds: Double {
        appliedDurationSeconds ?? document?.transcript.durationSeconds ?? 0
    }

    /// The colour index of the person a speaker label is assigned to, read through the people directory when drawn.
    func colorIndex(forSpeaker label: String) -> Int? {
        speakerAssignments[label].flatMap { model.peopleController.person(id: $0)?.colorIndex }
    }

    var speakerColorIndices: [String: Int] {
        SpeakerColorSlots.indices(
            labels: speakers,
            assigned: speakerAssignments.compactMapValues { model.peopleController.person(id: $0)?.colorIndex }
        )
    }

    func requestEditHint() {
        editHintRequests &+= 1
    }

    private func refreshMirrors(favorites: Set<Int>, notes: [String: String], assignments: [String: UUID], flags: [EntryFlag]) {
        if self.flags != flags { self.flags = flags }
        if self.favorites != favorites { self.favorites = favorites }
        if self.notes != notes { self.notes = notes }
        if speakerAssignments != assignments { speakerAssignments = assignments }
    }

    private func rebuildDerivations(storedWordCount: Int?) {
        let transcript = transcript
        let uniqueSpeakers = transcript?.uniqueSpeakers ?? []
        if uniqueSpeakers != speakers { speakers = uniqueSpeakers }
        let words = storedWordCount ?? transcript?.wordCount ?? 0
        if words != wordCount { wordCount = words }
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
        let shown = LibraryEntryDisplay.listTitle(for: entry, showsAITitle: model.settings.showAITitles)
        if shown != title { title = shown }
        refreshMirrors(favorites: entry.favoriteSegments, notes: entry.segmentNotes, assignments: entry.speakerAssignments, flags: entry.flags)
        // An entry back from Recently Deleted is the one it was, date included.
        guard loadFailed || entry.updatedAt != appliedUpdatedAt else { return }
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
        title = LibraryEntryDisplay.listTitle(for: loaded.entry, showsAITitle: model.settings.showAITitles)
        appliedUpdatedAt = loaded.entry.updatedAt
        appliedDurationSeconds = loaded.entry.durationSeconds
        isLoading = false
        loadFailed = false
        transcriptVersion &+= 1
        refreshMirrors(
            favorites: Set(loaded.document.manifest.favoriteSegments),
            notes: loaded.document.manifest.segmentNotes,
            assignments: loaded.document.manifest.speakerAssignments,
            flags: loaded.entry.flags
        )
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
        applyPendingHit()
    }

    /// Opens Find on a search hit, as soon as the transcript is here to hold it.
    func open(at hit: LibrarySearchHit) {
        pendingHit = hit
        applyPendingHit()
    }

    private func applyPendingHit() {
        guard let hit = pendingHit, let transcript else { return }
        pendingHit = nil
        let position = LibrarySearchIndex.Match.FirstHit(seconds: hit.seconds, segmentIndex: hit.segmentIndex, textOffset: hit.textOffset)
        if let id = AppModel.revealTarget(for: position, in: transcript.segments) {
            playback.currentSegmentID = id
            playback.pendingRevealSegmentID = id
        }
        guard AppModel.transcriptHasMatch(hit.word, caseSensitive: find.caseSensitive, wholeWords: find.wholeWords, in: transcript.segments) else { return }
        find.open(at: FindTarget(query: hit.word, segmentIndex: hit.segmentIndex, seconds: hit.seconds))
    }

    private func markUnavailable() {
        document = nil
        appliedUpdatedAt = nil
        appliedDurationSeconds = nil
        isLoading = false
        loadFailed = true
        transcriptVersion &+= 1
        refreshMirrors(favorites: [], notes: [:], assignments: [:], flags: [])
        rebuildDerivations(storedWordCount: nil)
        playback.segments = []
        playback.durationSeconds = 0
        find.transcript = nil
        playback.tearDown()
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
