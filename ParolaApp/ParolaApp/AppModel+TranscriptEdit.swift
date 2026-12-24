import AppKit
import Foundation
import ParolaCore

extension AppModel {
    /// The single seam for user edits: installs the new value, persists, remaps the id-keyed side
    /// maps, and registers an inverse edit with the undo manager unless the caller registers its own.
    func applyTranscriptEdit(
        _ new: Transcript,
        actionName: String,
        textChanged: Bool = true,
        favorites: (old: Set<Int>, new: Set<Int>)? = nil,
        notes: (old: [Int: String], new: [Int: String])? = nil,
        assignments: SpeakerAssignmentEdit? = nil,
        undoable: Bool = true
    ) {
        guard let old = transcript, old != new else { return }
        if let id = selectedEntryID, entryTrims.isBusy(id) { return }
        let resolvedFavorites = favorites ?? (favoriteSegmentIDs, favoriteSegmentIDs)
        let resolvedNotes = notes ?? (segmentNotesByID, segmentNotesByID)
        // Read before the edit lands: the inverse has to restore what the map held a moment ago.
        let inverseAssignments = assignments.map { $0.inverse(of: peopleController.speakerAssignments) }
        transcript = new
        if new.actionItems != old.actionItems { actionItems = new.actionItems ?? [] }
        let mapsChanged = resolvedFavorites.new != resolvedFavorites.old || resolvedNotes.new != resolvedNotes.old
        if mapsChanged { patchEntryMaps(favorites: resolvedFavorites.new, notes: resolvedNotes.new) }
        persistCurrentTranscriptIfLoaded(
            textChanged: textChanged,
            carrying: mapsChanged ? (resolvedFavorites.new, resolvedNotes.new) : nil
        )
        if let assignments { peopleController.applySpeakerAssignmentEdit(assignments) }
        guard undoable else { return }
        registerTranscriptUndo(
            restoring: old, after: new, favorites: resolvedFavorites,
            notes: resolvedNotes, actionName: actionName, textChanged: textChanged, assignments: inverseAssignments
        )
    }

    private func registerTranscriptUndo(
        restoring old: Transcript,
        after edited: Transcript,
        favorites: (old: Set<Int>, new: Set<Int>),
        notes: (old: [Int: String], new: [Int: String]),
        actionName: String,
        textChanged: Bool,
        assignments: SpeakerAssignmentEdit?
    ) {
        let entryID = selectedEntryID
        let translationsAfterEdit = edited.translations
        let (tasksAfterEdit, itemsAfterEdit) = (edited.summary?.actionItems, edited.actionItems)
        // From the undo closure's perspective this edit's `new` favorites are current; `old` is the restore target.
        let inverseFavorites = (old: favorites.new, new: favorites.old)
        let inverseNotes = (old: notes.new, new: notes.old)
        registerUndoStep(actionName: actionName) { model in
            guard model.selectedEntryID == entryID, let live = model.transcript else { return }
            model.applyTranscriptEdit(
                old.restoring(
                    generatedIn: live, translationsAfterEdit: translationsAfterEdit,
                    tasksAfterEdit: tasksAfterEdit, itemsAfterEdit: itemsAfterEdit
                ),
                actionName: actionName, textChanged: textChanged, favorites: inverseFavorites,
                notes: inverseNotes, assignments: assignments
            )
        }
    }

    func registerUndoStep(actionName: String, target: AnyObject? = nil, _ revert: @escaping @MainActor @Sendable (AppModel) -> Void) {
        guard let undoManager else { return }
        // Only group explicitly when event grouping is off (tests): nesting inside the window's per-event group would leave that group unnamed, and the Edit menu title reads the top-level group's name.
        let opensGroup = !undoManager.groupsByEvent && !undoManager.isUndoing && !undoManager.isRedoing
            && undoManager.groupingLevel == 0
        if opensGroup { undoManager.beginUndoGrouping() }
        let step = numberUndoStep()
        undoManager.registerUndo(withTarget: target ?? self) { [weak self] _ in
            // Undo always fires on the thread that calls undo()/redo(), which is the main thread here.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.revertUndoStep(step) { revert(self) }
            }
        }
        undoManager.setActionName(actionName)
        if opensGroup { undoManager.endUndoGrouping() }
    }

    func editSegment(id: TranscriptSegment.ID, newText: String) {
        guard let edited = transcript?.rewording(id, to: newText) else { return }
        applyTranscriptEdit(edited, actionName: String(localized: "Edit Segment"))
    }

    /// The line belongs to the transcript its edit was opened on: with another one open by now, the words go to that entry in the library.
    func editSegment(id: TranscriptSegment.ID, newText: String, openedOn opened: OpenTranscriptID) {
        guard !isStillOpen(opened) else {
            editSegment(id: id, newText: newText)
            return
        }
        guard let entryID = opened.entryID, !entryTrims.isBusy(entryID) else { return }
        // A save still waiting holds a copy from before these words and would write over them.
        let waitingSave = pendingTranscriptSaveTask
        Task { [weak self, library] in
            await waitingSave?.value
            do {
                try await library.mutateTranscript(for: entryID) { transcript in
                    if let edited = transcript.rewording(id, to: newText) { transcript = edited }
                }
                self?.refreshLibrary()
            } catch {
                self?.warn(FailureText.message(for: error), title: .libraryNotSaved)
            }
        }
    }

    private var focusedSegment: TranscriptSegment? {
        guard let id = focusedSegmentIDForCommands else { return nil }
        return transcript?.segments.first { $0.id == id }
    }

    func editFocusedSegment() {
        guard let segment = focusedSegment else { return }
        beginEditing(segment)
    }

    /// Only a card can hold the edit field, so from Paragraphs or another pane the segments come forward first.
    func beginEditing(_ segment: TranscriptSegment) {
        if settings.transcriptDisplayMode != .segments || transcriptPaneMode != .transcript {
            showTranscriptLayout(.segments)
        }
        pendingRevealSegmentID = segment.id
        pendingSegmentEditID = segment.id
    }

    func noteFocusedSegment() {
        guard let segment = focusedSegment else { return }
        beginEditingNote(for: segment)
    }

    func deleteFocusedSegment() {
        guard let segment = focusedSegment else { return }
        deleteSegment(id: segment.id)
    }

    func splitFocusedSegment() {
        guard let segment = focusedSegment else { return }
        splitAtPlayingWord(segment)
    }

    func mergeFocusedSegmentWithNext() {
        guard let segment = focusedSegment else { return }
        mergeSegmentWithNext(id: segment.id)
    }

    var focusedSegmentHasNext: Bool {
        transcript != nil && playback.currentSegmentHasNext
    }

    /// The playing word when this is the current segment and it has word times; the middle otherwise.
    func splitAtPlayingWord(_ segment: TranscriptSegment) {
        if segment.id == currentSegmentID,
           let words = segment.words,
           let wordID = currentWordID,
           let index = words.firstIndex(where: { $0.id == wordID }) {
            splitSegment(id: segment.id, atWordIndex: index)
        } else {
            splitSegment(id: segment.id, atFraction: 0.5)
        }
    }

    func deleteSegment(id: TranscriptSegment.ID) {
        guard let segments = transcript?.segments, let deleted = SegmentSurgery.delete(segments: segments, id: id) else { return }
        if currentSegmentID == id { currentSegmentID = nil }
        applySegmentSurgery(deleted, actionName: String(localized: "Delete Segment"))
    }

    /// Split, merge and delete move the stars, notes and translation once, and save them with the transcript in one write.
    private func applySegmentSurgery(_ surgery: SegmentSurgery.Edit, actionName: String) {
        applySegmentSurgery(surgery.segments, remaps: [surgery.remap], actionName: actionName)
    }

    private func applySegmentSurgery(_ segments: [TranscriptSegment], remaps: [SegmentRemap], actionName: String) {
        guard var t = transcript else { return }
        t.segments = segments
        t.updateTranslations { translation in remaps.reduce(translation) { $1.translation($0) ?? $0 } }
        let favorites = favoriteSegmentIDs
        let notes = segmentNotesByID
        applyTranscriptEdit(
            t,
            actionName: actionName,
            favorites: (favorites, remaps.reduce(favorites) { $1.favorites($0) }),
            notes: (notes, remaps.reduce(notes) { $1.notes($0) })
        )
    }

    /// The open entry's row takes the new stars and notes at once; the write that saves them goes with the transcript's.
    private func patchEntryMaps(favorites: Set<Int>, notes: [Int: String]) {
        guard let entryID = selectedEntryID else { return }
        if favorites.isEmpty, favoritesOnly { favoritesOnly = false }
        let stored = Dictionary(notes.map { (String($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        patchLibraryEntry(id: entryID) {
            $0.favoriteSegments = favorites.sorted()
            $0.segmentNotes = stored
        }
    }

    func assignSpeaker(_ name: String?, toSegmentID id: TranscriptSegment.ID) {
        assignSpeaker(name, toSegmentIDs: [id])
    }

    func assignSpeaker(_ name: String?, toSegmentIDs ids: Set<TranscriptSegment.ID>) {
        // Only a name the directory already knows: picking a raw diarizer label off the submenu
        // must not mint a person out of "SPEAKER_01".
        let known = name.flatMap { peopleController.person(named: $0) }
        guard applySegmentSpeaker(name, toSegmentIDs: ids, recording: known) != nil, let known else { return }
        Task { [peopleStore = peopleController.peopleStore] in
            _ = await peopleStore.recordUsage(name: known.name)
            await peopleController.refreshPeople()
        }
    }

    /// Writes the speaker of every segment in `ids`, and of their words, as one edit and one undo step. Returns the
    /// new name when it changed any, so the caller decides what the people directory should make of it.
    @discardableResult
    func applySegmentSpeaker(
        _ name: String?,
        toSegmentIDs ids: Set<TranscriptSegment.ID>,
        recording person: Person? = nil
    ) -> String? {
        guard let transcript else { return nil }
        let previous = transcript.segments.filter { ids.contains($0.id) }.map(\.speaker)
        guard !previous.isEmpty else { return nil }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let speaker = (trimmed?.isEmpty ?? true) ? nil : trimmed
        let t = transcript.assigningSpeaker(speaker, toSegments: ids)
        var assignment: SpeakerAssignmentEdit?
        if let speaker, let person, peopleController.speakerAssignments[speaker] != person.id {
            assignment = SpeakerAssignmentEdit(assign: [speaker: person.id])
        }
        if t == transcript {
            if let assignment { peopleController.applySpeakerAssignmentEdit(assignment) }
        } else {
            applyTranscriptEdit(
                t, actionName: String(localized: "Assign Speaker"), textChanged: false, assignments: assignment
            )
        }
        guard let speaker, previous.contains(where: { $0 != speaker }) else { return nil }
        return speaker
    }

    func splitSegment(id: TranscriptSegment.ID, atWordIndex index: Int) {
        guard let segments = transcript?.segments,
              let split = SegmentSurgery.split(segments: segments, id: id, atWordIndex: index) else { return }
        applySegmentSurgery((split.segments, split.remap), actionName: String(localized: "Split Segment"))
    }

    func splitSegment(id: TranscriptSegment.ID, atFraction fraction: Double) {
        guard let segments = transcript?.segments,
              let split = SegmentSurgery.split(segments: segments, id: id, atFraction: fraction) else { return }
        applySegmentSurgery((split.segments, split.remap), actionName: String(localized: "Split Segment"))
    }

    func mergeSegmentWithNext(id: TranscriptSegment.ID) {
        guard let segments = transcript?.segments,
              let merged = SegmentSurgery.mergeWithNext(segments: segments, id: id) else { return }
        applySegmentSurgery(merged, actionName: String(localized: "Merge Segments"))
    }

    /// Whether `ids` are two or more segments that sit next to each other in the transcript, the only run a merge can join.
    func canMergeSegments(ids: Set<TranscriptSegment.ID>) -> Bool {
        guard ids.count >= 2, let segments = transcript?.segments else { return false }
        let positions = segments.indices.filter { ids.contains(segments[$0].id) }
        guard positions.count == ids.count, let first = positions.first, let last = positions.last else { return false }
        return last - first + 1 == positions.count
    }

    /// Joins an adjacent run of segments into the first of them, as one edit.
    func mergeSegments(ids: Set<TranscriptSegment.ID>) {
        guard canMergeSegments(ids: ids), var segments = transcript?.segments else { return }
        let run = segments.filter { ids.contains($0.id) }
        guard let head = run.first else { return }
        var remaps: [SegmentRemap] = []
        for _ in run.dropFirst() {
            guard let merged = SegmentSurgery.mergeWithNext(segments: segments, id: head.id) else { return }
            segments = merged.segments
            remaps.append(merged.remap)
        }
        if let current = currentSegmentID, ids.contains(current) { currentSegmentID = head.id }
        applySegmentSurgery(segments, remaps: remaps, actionName: String(localized: "Merge Segments"))
    }

    func deleteSegments(ids: Set<TranscriptSegment.ID>) {
        guard let segments = transcript?.segments else { return }
        let doomed = segments.filter { ids.contains($0.id) }
        guard !doomed.isEmpty else { return }
        if let current = currentSegmentID, ids.contains(current) { currentSegmentID = nil }
        applySegmentSurgery(
            segments.filter { !ids.contains($0.id) },
            remaps: doomed.map { .delete(id: $0.id) },
            actionName: doomed.count == 1 ? String(localized: "Delete Segment") : String(localized: "Delete Segments")
        )
    }

    /// A new segment after `id`, in the same voice, that opens for typing; it takes the room before the next one, or up to two seconds before the media ends.
    func addSegment(after id: TranscriptSegment.ID) {
        guard var t = transcript, let position = t.segments.firstIndex(where: { $0.id == id }) else { return }
        let previous = t.segments[position]
        let room = t.segments.indices.contains(position + 1)
            ? t.segments[position + 1].start - previous.end
            : (t.durationSeconds ?? .infinity) - previous.end
        let newID = (t.segments.map(\.id).max() ?? -1) + 1
        let segment = TranscriptSegment(
            id: newID,
            start: previous.end,
            end: previous.end + min(max(room, 0), 2),
            text: String(localized: "New segment"),
            speaker: previous.speaker
        )
        t.segments.insert(segment, at: position + 1)
        applyTranscriptEdit(t, actionName: String(localized: "Add Segment"))
        pendingRevealSegmentID = newID
        pendingSegmentEditID = newID
    }

    func nudgeSegmentStart(id: TranscriptSegment.ID, frames: Int) {
        guard var t = transcript else { return }
        t.segments = SegmentTimingNudge.nudgeStart(
            segments: t.segments, id: id, frameDelta: frames, fps: settings.subtitleFPS
        )
        applyTranscriptEdit(t, actionName: String(localized: "Adjust Timing"), textChanged: false)
    }

    func nudgeSegmentEnd(id: TranscriptSegment.ID, frames: Int) {
        guard var t = transcript else { return }
        t.segments = SegmentTimingNudge.nudgeEnd(
            segments: t.segments, id: id, frameDelta: frames, fps: settings.subtitleFPS
        )
        applyTranscriptEdit(t, actionName: String(localized: "Adjust Timing"), textChanged: false)
    }
}

extension Transcript {
    /// What undo and redo put back: this snapshot's segments, with the AI results, chat and translations made since.
    /// The summary's tasks and the action items go back too, while they are still the ones the edit left: a rename changes whose they are.
    /// Later ones only take the names put back.
    func restoring(
        generatedIn live: Transcript, translationsAfterEdit: [TranscriptTranslation],
        tasksAfterEdit: [String]? = nil, itemsAfterEdit: [ActionItem]? = nil
    ) -> Transcript {
        var restored = self
        let renames = speakerRenames(since: live)
        restored.summary = live.summary?.renamingOwners(renames)
        if let tasks = summary?.actionItems, let tasksAfterEdit, live.summary?.actionItems == tasksAfterEdit {
            restored.summary?.actionItems = tasks
        }
        restored.chapters = live.chapters
        restored.chatHistory = live.chatHistory
        if let itemsAfterEdit, live.actionItems == itemsAfterEdit {
            restored.actionItems = actionItems
        } else {
            restored.actionItems = live.actionItems?.map { $0.renamingAssignee(renames) }
        }
        restored.staleAfterTrim = live.staleAfterTrim
        if live.translations != translationsAfterEdit {
            restored.translation = live.translation
            restored.otherTranslations = live.otherTranslations
            restored.updateTranslations { $0.carried(from: live.segments, onto: segments) }
        }
        return restored
    }
}

extension Transcript {
    /// The transcript with one line reworded, without the translation of its old words; nil when the line is gone or nothing changes.
    func rewording(_ id: TranscriptSegment.ID, to newText: String) -> Transcript? {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return nil }
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != segments[index].text else { return nil }
        var edited = self
        edited.segments[index].retext(trimmed)
        edited.updateTranslations { translation in
            var translation = translation
            translation.segments[id] = nil
            return translation
        }
        return edited
    }

    /// A line whose words changed loses the translation of the old ones; undo brings it back with the words.
    func droppingTranslations(ofLinesChangedFrom old: Transcript) -> Transcript {
        guard translation != nil else { return self }
        let oldText = Dictionary(old.segments.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        let changed = segments.filter { segment in oldText[segment.id].map { $0 != segment.text } == true }.map(\.id)
        var dropped = self
        dropped.updateTranslations { translation in
            var translation = translation
            for id in changed { translation.segments[id] = nil }
            return translation
        }
        return dropped
    }
}

extension TranscriptTranslation {
    /// Carries a translation made after an edit across its undo: shared ids keep their text, and a split's halves rejoin or part again.
    func carried(from liveSegments: [TranscriptSegment], onto restoredSegments: [TranscriptSegment]) -> TranscriptTranslation {
        let restoredIDs = Set(restoredSegments.map(\.id))
        let liveIDs = Set(liveSegments.map(\.id))
        let gone = liveSegments.map(\.id).filter { !restoredIDs.contains($0) }
        let back = restoredSegments.map(\.id).filter { !liveIDs.contains($0) }
        var out = self
        out.segments = segments.filter { restoredIDs.contains($0.key) }
        if back.count == 1, gone.count > 1 {
            let joined = ScriptSpacing.joined(gone.compactMap { segments[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) })
            if !joined.isEmpty { out.segments[back[0]] = joined }
        } else if gone.count == 1, let first = back.first, let text = segments[gone[0]] {
            out.segments[first] = text
        }
        return out
    }
}
