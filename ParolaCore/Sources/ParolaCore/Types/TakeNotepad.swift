import Foundation

/// The lines being written about one recording, and which of them its entry doesn't have yet.
public struct TakeNotepad: Equatable, Sendable {
    public private(set) var lines: [TakeNote]
    private var unsaved: Set<TakeNote.ID> = []
    /// A line's field can still send its text while it closes; a line that is gone stays gone.
    private var gone: Set<TakeNote.ID> = []

    public init(lines: [TakeNote] = []) {
        self.lines = lines
    }

    public func text(of id: TakeNote.ID) -> String? {
        lines.first { $0.id == id }?.text
    }

    /// A line gets its time with its first character and keeps it; one emptied stays until `settle`. False when nothing changed.
    @discardableResult
    public mutating func write(_ id: TakeNote.ID, text: String, at time: @autoclosure () -> Double) -> Bool {
        if let index = lines.firstIndex(where: { $0.id == id }) {
            guard lines[index].text != text else { return false }
            lines[index].text = text
        } else {
            guard !gone.contains(id), text.contains(where: { !$0.isWhitespace }) else { return false }
            lines.append(TakeNote(id: id, time: time(), text: text))
        }
        unsaved.insert(id)
        return true
    }

    /// Makes a line of its own of what follows each line break in a line, with that line's time. The line the caret ends up in, or nil when nothing follows the last break.
    public mutating func splitLine(_ id: TakeNote.ID) -> TakeNote.ID? {
        guard let index = lines.firstIndex(where: { $0.id == id }) else { return nil }
        let pieces = lines[index].text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        guard pieces.count > 1 else { return nil }
        lines[index].text = pieces[0]
        let isWritten = { (piece: String) in piece.contains { !$0.isWhitespace } }
        let added = pieces.dropFirst().filter(isWritten).map { TakeNote(time: lines[index].time, text: $0) }
        lines.insert(contentsOf: added, at: index + 1)
        unsaved.formUnion([id] + added.map(\.id))
        return pieces.last.map(isWritten) == true ? added.last?.id : nil
    }

    public mutating func delete(_ id: TakeNote.ID) {
        guard lines.contains(where: { $0.id == id }) else { return }
        lines.removeAll { $0.id == id }
        unsaved.insert(id)
        gone.insert(id)
    }

    /// The keyboard left a line: the lines go in order of time, and one left empty goes.
    public mutating func settle() {
        let kept = lines.tidied()
        gone.formUnion(Set(lines.map(\.id)).subtracting(kept.map(\.id)))
        lines = kept
    }

    /// Everything worth keeping, for the save that makes the entry; from here on only a later change is unsaved.
    public mutating func handOver() -> [TakeNote] {
        unsaved = []
        return lines.tidied()
    }

    /// What changed since the last save, for `LibraryStore.mergeTakeNotes`: a line that is gone comes as a blank one.
    public mutating func takeUnsaved() -> [TakeNote] {
        let kept = lines.filter { unsaved.contains($0.id) }
        let emptied = unsaved.subtracting(kept.map(\.id)).map { TakeNote(id: $0, time: 0, text: "") }
        unsaved = []
        return kept + emptied
    }

    /// The save of these lines failed.
    public mutating func keepUnsaved(_ lines: [TakeNote]) {
        unsaved.formUnion(lines.map(\.id))
    }

    /// The lines as the entry has them now, unless one here is still on its way there.
    public mutating func adopt(_ stored: [TakeNote]) {
        guard unsaved.isEmpty, lines != stored else { return }
        lines = stored
    }
}
