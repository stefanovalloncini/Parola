import CoreGraphics
import SwiftUI
import ParolaCore

extension EnvironmentValues {
    /// Off only in tests that read the page's own rows.
    @Entry var showsRecentShelf = true
}

/// When the Recent shelf shows, which entries it takes and how it moves between its tiles and the list.
enum RecentShelfRules {
    static let maximumTiles = 3
    static let minimumPageCount = 8
    /// Rows the list keeps under the shelf: a page the shelf would leave nearly empty shows no shelf.
    static let minimumListRows = 4
    static let maximumAge: TimeInterval = 14 * 86_400
    static let minimumTileWidth: CGFloat = 200
    static let tileSpacing = DS.Spacing.regular

    /// Three tiles while each keeps its minimum width across the shelf, else two.
    static func tileCount(contentWidth: CGFloat) -> Int {
        let threeFit = (contentWidth - 2 * tileSpacing) / 3 >= minimumTileWidth
        return threeFit ? maximumTiles : maximumTiles - 1
    }

    /// The newest unpinned entries of a page read newest first with no filter, up to `tiles` and none older than two weeks; none on a short page, with a single tile to show, or when the list would be left with too few rows.
    static func entries(
        in rows: [LibraryEntry],
        pageCount: Int,
        sortOrder: LibrarySortOrder,
        filters: LibraryListContent.ActiveFilters,
        tiles: Int,
        now: Date = Date()
    ) -> [LibraryEntry] {
        guard sortOrder == .newest, filters.isEmpty, pageCount >= minimumPageCount else { return [] }
        let oldest = now.addingTimeInterval(-maximumAge)
        var shelf: [LibraryEntry] = []
        for entry in rows where !entry.pinned {
            guard shelf.count < tiles, entry.createdAt >= oldest else { break }
            shelf.append(entry)
        }
        guard shelf.count >= 2, rows.count - shelf.count >= minimumListRows else { return [] }
        return shelf
    }

    enum Key {
        case left
        case right
        case up
        case down
        case `return`
        case optionReturn
        case delete
    }

    enum KeyAction: Equatable {
        case none
        case moveTo(Int)
        case leaveForList
        case open(Int, inNewWindow: Bool)
        case delete(Int)
    }

    /// With the keyboard on a tile the arrows walk the shelf without wrapping and Down leaves for the list; Up from a list whose only selection is its first row climbs onto the first tile.
    static func action(for key: Key, cursor: Int?, tileCount: Int, firstRowIsOnlySelection: Bool) -> KeyAction {
        guard tileCount > 0 else { return .none }
        guard let cursor, cursor < tileCount else {
            return key == .up && firstRowIsOnlySelection ? .moveTo(0) : .none
        }
        switch key {
        case .left: return .moveTo(max(cursor - 1, 0))
        case .right: return .moveTo(min(cursor + 1, tileCount - 1))
        case .up: return .moveTo(cursor)
        case .down: return .leaveForList
        case .return: return .open(cursor, inNewWindow: false)
        case .optionReturn: return .open(cursor, inNewWindow: true)
        case .delete: return .delete(cursor)
        }
    }

    /// A shelf tile that is the whole selection gets the keyboard back when the list regains focus.
    static func cursorToRestore(selection: Set<LibraryEntry.ID>, shelfIDs: [LibraryEntry.ID]) -> LibraryEntry.ID? {
        guard selection.count == 1, let only = selection.first, shelfIDs.contains(only) else { return nil }
        return only
    }

    enum SelectionLook: Equatable {
        case none
        case active
        case inactive
    }

    /// Like a list row: the accent while the shelf holds the keyboard in the key window, grey otherwise.
    static func selectionLook(isSelected: Bool, hasFocus: Bool, windowIsKey: Bool) -> SelectionLook {
        guard isSelected else { return .none }
        return hasFocus && windowIsKey ? .active : .inactive
    }
}
