import Foundation
import Observation
import ParolaCore

/// The notes being written about one recording: a take's from its start, then its entry's. What is typed is on disk within a second, and at once when a line is left.
@MainActor
@Observable
final class NotesDraft {
    private(set) var pad: TakeNotepad
    /// The entry that holds the notes; nil until the take has one.
    @ObservationIgnored private var entryID: LibraryEntry.ID?
    @ObservationIgnored private var soon: Task<Void, Never>?
    @ObservationIgnored private var lastWrite: Task<Void, Never>?
    @ObservationIgnored private var writesInFlight = 0
    @ObservationIgnored private var needsIndex = false
    @ObservationIgnored private var lastWriteFailed = false
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let checkpoint: TakeCheckpoint?
    /// The moment a new line gets.
    @ObservationIgnored private let now: @MainActor () -> Double
    /// A left line reached the entry, or a write failed.
    @ObservationIgnored private let saved: @MainActor ((any Error)?) -> Void

    init(
        library: LibraryStore, entry: LibraryEntry? = nil, checkpoint: TakeCheckpoint? = nil,
        now: @escaping @MainActor () -> Double = { 0 }, saved: @escaping @MainActor ((any Error)?) -> Void = { _ in }
    ) {
        self.library = library
        self.checkpoint = checkpoint
        self.now = now
        self.saved = saved
        entryID = entry?.id
        pad = TakeNotepad(lines: entry?.takeNotes ?? [])
    }

    var isEmpty: Bool { pad.lines.tidied().isEmpty }

    func write(_ id: TakeNote.ID, text: String) {
        guard pad.write(id, text: text, at: now()) else { return }
        saveSoon()
    }

    /// Return was pressed in a line, or several lines were pasted into it. The line the caret goes to, nil for a new one.
    func breakLine(_ id: TakeNote.ID) -> TakeNote.ID? {
        defer { saveSoon() }
        return pad.splitLine(id)
    }

    func delete(_ id: TakeNote.ID) {
        pad.delete(id)
        save()
    }

    /// The keyboard left a line, or the notepad closed.
    func leave() {
        pad.settle()
        save()
    }

    func handOver() -> [TakeNote] { pad.handOver() }

    /// The save that took the notes made this entry; what was written since follows them into it. False when it could not be written.
    func landed(in id: LibraryEntry.ID) async -> Bool {
        entryID = id
        save()
        await lastWrite?.value
        return !lastWriteFailed
    }

    func adopt(_ stored: [TakeNote]) {
        guard writesInFlight == 0 else { return }
        pad.adopt(stored)
    }

    private func saveSoon() {
        guard soon == nil else { return }
        soon = Task {
            try? await Task.sleep(for: .seconds(1))
            soon = nil
            save(reindex: false)
        }
    }

    func save(reindex: Bool = true) {
        guard let entryID else {
            checkpoint?.saveNotes(pad.lines.tidied())
            return
        }
        let lines = pad.takeUnsaved()
        guard !lines.isEmpty || (reindex && needsIndex) else { return }
        needsIndex = !reindex
        writesInFlight += 1
        let earlier = lastWrite
        lastWrite = Task {
            await earlier?.value
            var failure: (any Error)?
            do {
                try await library.mergeTakeNotes(lines, for: entryID, reindex: reindex)
            } catch {
                pad.keepUnsaved(lines)
                failure = error
                ParolaLog.error(.library, "the notes were not saved", [.error: .error(error)])
            }
            writesInFlight -= 1
            lastWriteFailed = failure != nil
            if reindex || failure != nil { saved(failure) }
        }
    }
}
