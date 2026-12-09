import CoreGraphics
import Foundation
import SwiftUI
import ParolaCore

/// The Library grid's cards in reading order and row by row; each date group starts a row of its own.
struct LibraryGridLayout: Equatable {
    struct Place: Equatable {
        let row: Int
        let column: Int
    }

    let rows: [[LibraryEntry.ID]]
    let order: [LibraryEntry.ID]
    private let places: [LibraryEntry.ID: Place]
    private let indices: [LibraryEntry.ID: Int]

    init(sections: [[LibraryEntry.ID]], columns: Int) {
        var rows: [[LibraryEntry.ID]] = []
        for section in sections {
            rows += LibraryGridRules.chunks(section, columns: columns).map(Array.init)
        }
        var places: [LibraryEntry.ID: Place] = [:]
        var indices: [LibraryEntry.ID: Int] = [:]
        var order: [LibraryEntry.ID] = []
        for (row, ids) in rows.enumerated() {
            for (column, id) in ids.enumerated() {
                places[id] = Place(row: row, column: column)
                indices[id] = order.count
                order.append(id)
            }
        }
        self.rows = rows
        self.order = order
        self.places = places
        self.indices = indices
    }

    func place(of id: LibraryEntry.ID) -> Place? { places[id] }
    func index(of id: LibraryEntry.ID) -> Int? { indices[id] }
    func contains(_ id: LibraryEntry.ID) -> Bool { indices[id] != nil }

    /// The id the grid gives the row a card sits in, so a scroll can reach a card whose row isn't built yet.
    func rowID(containing id: LibraryEntry.ID) -> String? {
        places[id].map { LibraryGridRules.rowID(firstEntry: rows[$0.row][0]) }
    }

    /// The selected entries in reading order.
    func ordered(_ selection: Set<LibraryEntry.ID>) -> [LibraryEntry.ID] {
        order.filter(selection.contains)
    }
}

/// How the Library's grid lays out its cards and moves its selection, which the list's table does for rows by itself.
enum LibraryGridRules {
    static let minimumCardWidth: CGFloat = 220
    static let coordinateSpace = "LibraryGrid"
    static let spacing = RecentShelfRules.tileSpacing
    /// A pause this long starts a new word for type-select.
    static let typeSelectPause: TimeInterval = 1

    /// As many cards across as keep the minimum width, and never fewer than one.
    static func columnCount(contentWidth: CGFloat) -> Int {
        guard contentWidth.isFinite, contentWidth > minimumCardWidth else { return 1 }
        return Int(((contentWidth + spacing) / (minimumCardWidth + spacing)).rounded(.down))
    }

    static func cardWidth(contentWidth: CGFloat, columns: Int) -> CGFloat {
        let columns = max(columns, 1)
        return max(0, (contentWidth - spacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    static func chunks<Item>(_ items: [Item], columns: Int) -> [ArraySlice<Item>] {
        let columns = max(columns, 1)
        return stride(from: 0, to: items.count, by: columns).map { items[$0..<min($0 + columns, items.count)] }
    }

    /// A file name can't hold a slash, so no entry id takes this form.
    static func rowID(firstEntry: LibraryEntry.ID) -> String {
        "row/\(firstEntry)"
    }

    /// The selection with the card the keyboard is on and the card a Shift range starts from.
    struct Selection: Equatable {
        var selected: Set<LibraryEntry.ID> = []
        var cursor: LibraryEntry.ID?
        var anchor: LibraryEntry.ID?
    }

    /// A click chooses the card; ⌘ adds or removes it, ⇧ selects the run from the last card chosen to this one in reading order, ⌘⇧ adds that run.
    static func click(_ id: LibraryEntry.ID, modifiers: EventModifiers, in state: Selection, layout: LibraryGridLayout) -> Selection {
        let command = modifiers.contains(.command)
        if modifiers.contains(.shift), let anchor = state.anchor, layout.contains(anchor) {
            let run = range(from: anchor, to: id, in: layout)
            return Selection(selected: command ? state.selected.union(run) : run, cursor: id, anchor: anchor)
        }
        guard command else { return Selection(selected: [id], cursor: id, anchor: id) }
        var selected = state.selected
        if selected.remove(id) == nil { selected.insert(id) }
        return Selection(selected: selected, cursor: id, anchor: id)
    }

    /// A click on the grid between its cards, as on the empty part of a list.
    static func clickOutside(_ state: Selection) -> Selection {
        Selection(selected: [], cursor: state.cursor, anchor: nil)
    }

    enum Key: Equatable {
        case left, right, up, down
        case home, end, pageUp, pageDown
        case `return`, escape, delete, selectAll
    }

    enum Scroll: Equatable {
        case top, bottom, pageUp, pageDown
    }

    enum Action: Equatable {
        case none
        case select(Selection)
        case open(LibraryEntry.ID, inNewWindow: Bool)
        case delete([LibraryEntry.ID])
        case scroll(Scroll)
    }

    /// What a key does. The arrows walk the cards: Left and Right in reading order, Up and Down to the card above or below, or the last of a shorter row; with ⇧ they stretch the run from the anchor. Home, End and the page keys scroll and leave the selection, as they do in the list.
    static func action(for key: Key, modifiers: EventModifiers, state: Selection, layout: LibraryGridLayout) -> Action {
        let held = modifiers.intersection([.command, .option, .control, .shift])
        switch key {
        case .left, .right, .up, .down:
            guard held.isEmpty || held == .shift else { return .none }
            return move(key, extending: held == .shift, state: state, layout: layout)
        case .home, .end, .pageUp, .pageDown:
            guard held.isEmpty else { return .none }
            let scrolls: [Key: Scroll] = [.home: .top, .end: .bottom, .pageUp: .pageUp, .pageDown: .pageDown]
            return scrolls[key].map(Action.scroll) ?? .none
        case .return:
            guard held.isEmpty || held == .option else { return .none }
            let shown = state.selected.filter(layout.contains)
            guard shown.count == 1, let only = shown.first else { return .none }
            return .open(only, inNewWindow: held == .option)
        case .escape:
            guard held.isEmpty, !state.selected.isEmpty else { return .none }
            return .select(Selection(selected: [], cursor: state.cursor, anchor: state.anchor))
        case .delete:
            guard held.isEmpty else { return .none }
            let ordered = layout.ordered(state.selected)
            return ordered.isEmpty ? .none : .delete(ordered)
        case .selectAll:
            guard let first = layout.order.first else { return .none }
            let cursor = state.cursor.flatMap { layout.contains($0) ? $0 : nil } ?? first
            return .select(Selection(selected: Set(layout.order), cursor: cursor, anchor: first))
        }
    }

    /// With nothing selected an arrow picks the card the keyboard was last on, else the first; it never wraps past either end.
    private static func move(_ key: Key, extending: Bool, state: Selection, layout: LibraryGridLayout) -> Action {
        guard let first = layout.order.first else { return .none }
        let start = state.cursor.flatMap { layout.contains($0) ? $0 : nil }
            ?? layout.ordered(state.selected).first
        guard let start, !state.selected.isEmpty else {
            let id = start ?? first
            return .select(Selection(selected: [id], cursor: id, anchor: id))
        }
        let target = neighbour(of: start, key, in: layout) ?? start
        guard extending else { return .select(Selection(selected: [target], cursor: target, anchor: target)) }
        let anchor = state.anchor.flatMap { layout.contains($0) ? $0 : nil } ?? start
        return .select(Selection(selected: range(from: anchor, to: target, in: layout), cursor: target, anchor: anchor))
    }

    private static func neighbour(of id: LibraryEntry.ID, _ key: Key, in layout: LibraryGridLayout) -> LibraryEntry.ID? {
        guard let index = layout.index(of: id), let place = layout.place(of: id) else { return nil }
        switch key {
        case .left:
            return index > 0 ? layout.order[index - 1] : nil
        case .right:
            return index + 1 < layout.order.count ? layout.order[index + 1] : nil
        case .up, .down:
            let row = place.row + (key == .up ? -1 : 1)
            guard layout.rows.indices.contains(row) else { return nil }
            let cards = layout.rows[row]
            return cards[min(place.column, cards.count - 1)]
        default:
            return nil
        }
    }

    static func range(from anchor: LibraryEntry.ID, to id: LibraryEntry.ID, in layout: LibraryGridLayout) -> Set<LibraryEntry.ID> {
        guard let from = layout.index(of: anchor), let to = layout.index(of: id) else { return [id] }
        return Set(layout.order[min(from, to)...max(from, to)])
    }

    /// A selection changed by the list, a reveal or a delete: the keyboard moves to the first selected card unless it is on one already.
    static func synced(_ state: Selection, to selected: Set<LibraryEntry.ID>, layout: LibraryGridLayout) -> Selection {
        guard selected != state.selected else { return state }
        let kept = state.cursor.flatMap { selected.contains($0) ? $0 : nil }
        let cursor = kept ?? layout.ordered(selected).first ?? state.cursor.flatMap { layout.contains($0) ? $0 : nil }
        let anchor = state.anchor.flatMap { selected.contains($0) ? $0 : nil } ?? cursor
        return Selection(selected: selected, cursor: cursor, anchor: anchor)
    }

    /// Letters typed in quick succession, as a list's type-select reads them.
    struct TypeSelect: Equatable {
        private(set) var typed = ""
        private(set) var last: Date?

        /// The word so far with these characters added; a pause starts a new one.
        mutating func add(_ characters: String, at now: Date) -> String {
            if let last, now.timeIntervalSince(last) > LibraryGridRules.typeSelectPause { typed = "" }
            typed += characters
            last = now
            return typed
        }

        /// A space only counts inside a word, so on its own it is left to the page.
        func takes(_ characters: String, modifiers: EventModifiers) -> Bool {
            guard modifiers.isDisjoint(with: [.command, .option, .control]), !characters.isEmpty else { return false }
            guard characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else {
                return false
            }
            return characters != " " || !typed.isEmpty
        }
    }

    /// The first card in reading order whose title starts with what was typed, ignoring case and accents.
    static func typeSelectMatch(_ typed: String, in layout: LibraryGridLayout, title: (LibraryEntry.ID) -> String) -> LibraryEntry.ID? {
        guard !typed.isEmpty else { return nil }
        return layout.order.first { id in
            title(id).range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// What VoiceOver says once the keyboard moves the selection: the one card's own sentence, or how many are selected.
    static func announcement(count: Int, only: LibraryRowDisplay?, locale: Locale = AppFormat.locale) -> String? {
        switch count {
        case 0: return nil
        case 1: return only.map { LibraryRowFormat.spokenLabel(for: $0, detail: [$0.excerpt ?? ""]) }
        default: return String(localized: "\(count) selected", locale: locale)
        }
    }

    /// How far a scroll moves the page so a row the keyboard went to shows whole: below what is pinned at the top and above the bottom edge. A row taller than the space shows from its top.
    static func revealShift(row: CGRect, visibleTop: CGFloat, visibleBottom: CGFloat) -> CGFloat {
        if row.minY < visibleTop { return row.minY - visibleTop }
        if row.maxY > visibleBottom { return min(row.maxY - visibleBottom, row.minY - visibleTop) }
        return 0
    }

    /// Where Home, End and the page keys leave the top of the visible page, measured from the top of the content; a page keeps `overlap` of the last one in view.
    static func scrollTop(_ target: Scroll, current: CGFloat, visibleHeight: CGFloat, contentHeight: CGFloat, overlap: CGFloat) -> CGFloat {
        let lowest = max(0, contentHeight - visibleHeight)
        let page = max(visibleHeight - overlap, visibleHeight / 2)
        switch target {
        case .top: return 0
        case .bottom: return lowest
        case .pageUp: return max(0, current - page)
        case .pageDown: return min(lowest, current + page)
        }
    }
}
