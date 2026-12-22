import Foundation
import ParolaCore

/// One side of Compare with Previous: a transcript and what it was made with, and when.
struct TranscriptVersion: Equatable, Sendable {
    let transcript: Transcript
    let modelName: String
    let language: String
    let transcribedAt: Date
}

/// The open entry's transcript and the one its last Transcribe Again replaced.
struct TranscriptPair: Equatable, Sendable {
    let entryID: LibraryEntry.ID
    let previous: TranscriptVersion
    let current: TranscriptVersion
}

/// What an entry held before Keep This One put the previous transcript back, for Undo.
struct ReplacedByKeeping: Sendable {
    let transcript: Transcript
    let transcribedAt: Date
    let favorites: Set<Int>
    let notes: [Int: String]
    let assignments: [String: UUID]
    let aiTitle: String?
    let shortSummary: String?
}

/// Something made on the newer transcript that Keep This One on the previous one would delete.
enum KeepPreviousLoss: CaseIterable, Sendable {
    case summary, chapters, actionItems, chat, translation, notes, favorites, speakerNames

    var name: String {
        switch self {
        case .summary: String(localized: "summary")
        case .chapters: String(localized: "chapters")
        case .actionItems: String(localized: "action items")
        case .chat: String(localized: "chat")
        case .translation: String(localized: "translation")
        case .notes: String(localized: "segment notes")
        case .favorites: String(localized: "favorites")
        case .speakerNames: String(localized: "speaker names")
        }
    }
}

extension AppModel {
    func lossesOfKeepingPrevious(_ previous: Transcript) -> [KeepPreviousLoss] {
        guard let current = transcript, let entry = selectedEntryID.flatMap({ libraryEntry(id: $0) }) else { return [] }
        let fromMarkers = TakeMarkers.favoriteSegmentIDs(markers: entry.manifest.takeMarkers ?? [], segments: current.segments)
        let me = peopleController.mePerson
        let linked = peopleController.speakerAssignments.values.contains { $0 != me?.id }
        let renamed = Set(current.uniqueSpeakers)
            .subtracting(previous.uniqueSpeakers)
            .subtracting(entry.manifest.conversationSpeakers ?? [])
            .subtracting([meetingMeLabel, me?.name].compactMap { $0 })
            .contains { $0.wholeMatch(of: /Speaker \d+/) == nil }
        return KeepPreviousLoss.allCases.filter { loss in
            switch loss {
            case .summary: current.summary != nil
            case .chapters: current.chapters?.isEmpty == false
            case .actionItems: current.actionItems?.isEmpty == false
            case .chat: current.chatHistory?.isEmpty == false
            case .translation: !current.translations.isEmpty
            case .notes: !segmentNotesByID.isEmpty
            case .favorites: !favoriteSegmentIDs.subtracting(fromMarkers).isEmpty
            case .speakerNames: linked || renamed
            }
        }
    }

    /// The stamp of the transcript the open entry's last Transcribe Again replaced, while it is kept.
    var openEntryPreviousTranscript: PreviousTranscriptStamp? {
        selectedEntryID.flatMap { libraryEntry(id: $0) }?.previousTranscript
    }

    var canCompareWithPrevious: Bool {
        mainTranscriptCommandsEnabled && openEntryPreviousTranscript != nil && retranscribeRequest == nil && !isEditingTranscriptText
    }

    nonisolated static func keepPreviousActionName(bundle: Bundle = .main) -> String {
        String(localized: "Keep Previous Transcript", bundle: bundle)
    }

    nonisolated static func keepCurrentActionName(bundle: Bundle = .main) -> String {
        String(localized: "Keep Current Transcript", bundle: bundle)
    }

    /// The open entry's two transcripts, the current one as it shows, an edit not yet written included.
    func transcriptPair() async -> TranscriptPair? {
        guard let entryID = selectedEntryID, let entry = libraryEntry(id: entryID), let stamp = entry.previousTranscript,
              let current = transcript else { return nil }
        guard let previous = try? await library.previousTranscript(of: entryID), selectedEntryID == entryID else { return nil }
        return TranscriptPair(
            entryID: entryID,
            previous: TranscriptVersion(
                transcript: previous, modelName: stamp.modelName, language: stamp.language, transcribedAt: stamp.transcribedAt
            ),
            current: TranscriptVersion(
                transcript: current, modelName: entry.modelName, language: entry.language, transcribedAt: entry.transcribedAt
            )
        )
    }

    // MARK: - Keep This One

    /// The current transcript stays and the previous one is no longer kept. Undo keeps it again.
    @discardableResult
    func keepCurrentTranscript() async -> Bool {
        guard let entryID = selectedEntryID else { return false }
        do {
            guard let dropped = try await library.discardPreviousTranscript(of: entryID) else { return false }
            await refreshLibraryAndWait()
            registerUndoOfKeepingCurrent(dropped.transcript, stamp: dropped.stamp, entryID: entryID)
            return true
        } catch {
            warn(FailureText.message(for: error), title: .transcriptNotKept)
            return false
        }
    }

    /// The previous transcript comes back as the entry's, as a Transcribe Again that made it would land: hand edits made to it
    /// come back with it; favorites go back to the take's markers, notes and the speaker map are cleared, flags stay, and the
    /// AI title is written again. Undo puts back the current one with its favorites, notes, speakers and summary.
    @discardableResult
    func keepPreviousTranscript() async -> Bool {
        guard let entryID = selectedEntryID, let entry = libraryEntry(id: entryID), entry.previousTranscript != nil else { return false }
        await flushPendingTranscriptSave()
        let maps = (favorites: favoriteSegmentIDs, notes: segmentNotesByID, assignments: peopleController.speakerAssignments)
        do {
            guard let swap = try await restorePrevious(of: entryID, keepingUndo: false) else { return false }
            let replaced = ReplacedByKeeping(
                transcript: swap.replaced, transcribedAt: swap.transcribedAt, favorites: maps.favorites, notes: maps.notes,
                assignments: maps.assignments, aiTitle: entry.aiTitle, shortSummary: entry.shortSummary
            )
            registerUndoOfKeepingPrevious(replaced, entryID: entryID)
            return true
        } catch {
            warn(FailureText.message(for: error), title: .previousNotKept)
            return false
        }
    }

    private func restorePrevious(of entryID: LibraryEntry.ID, keepingUndo: Bool) async throws -> (replaced: Transcript, transcribedAt: Date)? {
        aiJobs.cancelAll(for: entryID)
        voiceTranscriptReplacing(entryID)
        let notes = libraryEntry(id: entryID)?.segmentNotes ?? [:]
        guard let swap = try await library.restorePreviousTranscript(of: entryID) else { return nil }
        let restored = try await library.load(entryID).document.transcript
        try await library.replaceFavoritesWithTakeMarkers(in: restored.segments, for: entryID)
        for segmentID in notes.keys.compactMap(Int.init) {
            try await library.setSegmentNote(nil, segmentID: segmentID, for: entryID)
        }
        let me = peopleController.meAssignment(in: restored)
        try await library.mutateSpeakerAssignments(for: entryID) { map in
            map = [:]
            me?.apply(to: &map)
        }
        try await library.mutateSpeakerNameSuggestions(for: entryID) { $0.dismissed = [] }
        _ = try await library.setCardMetadata(aiTitle: nil, shortSummary: nil, for: entryID)
        await installKept(restored, in: entryID, keepingUndo: keepingUndo)
        enqueueCardMetadata(for: entryID, transcript: restored)
        return swap
    }

    private func putBack(_ replaced: ReplacedByKeeping, in entryID: LibraryEntry.ID) async {
        guard !entryTrims.isBusy(entryID) else {
            warn(Self.trimBusyNote(), title: .undoFailed)
            return
        }
        aiJobs.cancelAll(for: entryID)
        voiceTranscriptReplacing(entryID)
        do {
            try await library.replaceTranscriptKeepingPrevious(replaced.transcript, for: entryID, transcribedAt: replaced.transcribedAt)
            try await library.updateTranscript(
                replaced.transcript, for: entryID, reindex: false, favorites: replaced.favorites, notes: replaced.notes
            )
            try await library.mutateSpeakerAssignments(for: entryID) { $0 = replaced.assignments }
            _ = try await library.setCardMetadata(aiTitle: replaced.aiTitle, shortSummary: replaced.shortSummary, for: entryID)
        } catch {
            warn(FailureText.message(for: error), title: .undoFailed)
        }
        await installKept(replaced.transcript, in: entryID, keepingUndo: true)
    }

    /// The kept transcript shows if its entry is open, and goes out again where the auto-export rules sent the one it replaced.
    /// Keep This One drops the edit history of the transcript it replaces, as any other one installing does; its own undo
    /// and redo keep theirs.
    private func installKept(_ kept: Transcript, in entryID: LibraryEntry.ID, keepingUndo: Bool) async {
        await refreshLibraryAndWait()
        if selectedEntryID == entryID {
            installStoredTranscript(kept, keepingUndo: keepingUndo)
            adoptLoadedMediaDuration()
        }
        guard let loaded = try? await library.load(entryID) else { return }
        let landing = RunLanding.rerun(of: loaded, transcript: loaded.document.transcript, library: library.libraryURL)
        _ = exportTranscript(
            landing.transcript, audioSource: landing.audioSource, source: landing.source, entry: loaded.entry,
            title: landing.title, folderOptions: nil
        )
        _ = exportDocument(of: loaded.entry)
    }

    // MARK: - Undo

    private func registerUndoOfKeepingCurrent(_ previous: Transcript, stamp: PreviousTranscriptStamp, entryID: LibraryEntry.ID) {
        registerUndoStep(actionName: Self.keepCurrentActionName()) { model in
            model.registerRedoOfKeepingCurrent(previous, stamp: stamp, entryID: entryID)
            Task {
                do {
                    try await model.library.keepPreviousTranscript(previous, stamp: stamp, for: entryID)
                } catch {
                    model.warn(FailureText.message(for: error), title: .undoFailed)
                }
                await model.refreshLibraryAndWait()
            }
        }
    }

    private func registerRedoOfKeepingCurrent(_ previous: Transcript, stamp: PreviousTranscriptStamp, entryID: LibraryEntry.ID) {
        registerUndoStep(actionName: Self.keepCurrentActionName()) { model in
            model.registerUndoOfKeepingCurrent(previous, stamp: stamp, entryID: entryID)
            Task {
                _ = try? await model.library.discardPreviousTranscript(of: entryID)
                await model.refreshLibraryAndWait()
            }
        }
    }

    private func registerUndoOfKeepingPrevious(_ replaced: ReplacedByKeeping, entryID: LibraryEntry.ID) {
        registerUndoStep(actionName: Self.keepPreviousActionName()) { model in
            model.registerRedoOfKeepingPrevious(replaced, entryID: entryID)
            Task { await model.putBack(replaced, in: entryID) }
        }
    }

    private func registerRedoOfKeepingPrevious(_ replaced: ReplacedByKeeping, entryID: LibraryEntry.ID) {
        registerUndoStep(actionName: Self.keepPreviousActionName()) { model in
            model.registerUndoOfKeepingPrevious(replaced, entryID: entryID)
            Task {
                do {
                    _ = try await model.restorePrevious(of: entryID, keepingUndo: true)
                } catch {
                    model.warn(FailureText.message(for: error), title: .previousNotKept)
                }
            }
        }
    }
}
