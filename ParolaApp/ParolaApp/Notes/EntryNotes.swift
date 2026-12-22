import Foundation
import Observation
import ParolaCore

/// One entry's notes as its Notes tab edits them: every keystroke goes to disk, and leaving a line makes one undo step of what changed.
@MainActor
@Observable
final class EntryNotes {
    let entryID: LibraryEntry.ID
    private(set) var lines: [TakeNote]
    /// The list undo goes back to while a line is being written; nil between edits.
    @ObservationIgnored private var before: [TakeNote]?
    @ObservationIgnored private var unsaved: (notes: [TakeNote], reindex: Bool)?
    @ObservationIgnored private var isSaving = false
    @ObservationIgnored private weak var model: AppModel?

    init(entryID: LibraryEntry.ID, model: AppModel) {
        self.entryID = entryID
        self.model = model
        lines = model.libraryEntry(id: entryID)?.takeNotes ?? []
    }

    /// A new line takes the playhead's time with its first character. A line gone from the list stays gone, whatever its closing field still sends.
    func write(_ id: TakeNote.ID, text: String, isNew: Bool) {
        guard let model, !model.entryTrims.isBusy(entryID) else { return }
        if let index = lines.firstIndex(where: { $0.id == id }) {
            guard lines[index].text != text else { return }
            before = before ?? lines
            lines[index].text = text
        } else {
            guard isNew, text.contains(where: { !$0.isWhitespace }) else { return }
            before = before ?? lines
            lines.append(TakeNote(id: id, time: model.playback.playerTime, text: text))
            if lines.count == 1 { patchEntry(lines) }
        }
        save(reindex: false)
    }

    /// The keyboard left the line, or the tab closed: a line left empty goes, and what changed can be undone.
    func settle() {
        guard let before else { return }
        self.before = nil
        // A trim is rewriting the entry from the disk, which has every keystroke already.
        guard let model, !model.entryTrims.isBusy(entryID) else { return }
        put(lines.tidied(), over: before)
    }

    func delete(_ id: TakeNote.ID) {
        settle()
        put(lines.filter { $0.id != id }, over: lines)
    }

    /// The entry's list changed elsewhere, as an undo or a trim changes it; never while a line is being written.
    func adopt(_ stored: [TakeNote]) {
        guard before == nil, lines != stored else { return }
        lines = stored
    }

    private func put(_ notes: [TakeNote], over old: [TakeNote]) {
        guard let model else { return }
        lines = notes
        save(reindex: true)
        patchEntry(notes)
        guard notes != old else { return }
        guard model.selectedEntryID == entryID else { return }
        model.registerUndoStep(actionName: Self.actionName(from: old, to: notes)) { [self] model in
            guard model.selectedEntryID == entryID else { return }
            before = nil
            put(old, over: notes)
        }
    }

    private func patchEntry(_ notes: [TakeNote]) {
        model?.patchLibraryEntry(id: entryID) { $0.takeNotes = notes.isEmpty ? nil : notes }
    }

    private static func actionName(from old: [TakeNote], to new: [TakeNote]) -> String {
        if new.count > old.count { return String(localized: "Add Note") }
        return new.count < old.count ? String(localized: "Delete Note") : String(localized: "Edit Note")
    }

    /// One write at a time, always of the newest list, so fast typing costs no more than the disk can take.
    private func save(reindex: Bool) {
        unsaved = (lines, reindex || unsaved?.reindex == true)
        guard !isSaving, let model else { return }
        isSaving = true
        model.segmentMarkWritesInFlight += 1
        Task {
            while let next = unsaved {
                unsaved = nil
                do {
                    try await model.library.setTakeNotes(next.notes, for: entryID, reindex: next.reindex)
                } catch {
                    model.warn(FailureText.message(for: error), title: .libraryNotSaved)
                }
            }
            isSaving = false
            model.segmentMarkWritesInFlight -= 1
        }
    }
}
