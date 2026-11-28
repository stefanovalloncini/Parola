import ParolaCore

/// How the library's selection follows the rows on screen.
enum LibrarySelectionRules {
    /// What a change of rows leaves selected: the entries still shown, in the shelf or the list.
    static func kept(_ selection: Set<LibraryEntry.ID>, shown: some Sequence<LibraryEntry.ID>) -> Set<LibraryEntry.ID> {
        selection.intersection(shown)
    }

    /// The row a Mac list selects once rows go: the one after them, else the last one left.
    static func nextAfterRemoving(_ removed: Set<LibraryEntry.ID>, in order: [LibraryEntry.ID]) -> LibraryEntry.ID? {
        guard let last = order.lastIndex(where: removed.contains) else { return nil }
        if let after = order[(last + 1)...].first(where: { !removed.contains($0) }) { return after }
        return order.last { !removed.contains($0) }
    }
}
