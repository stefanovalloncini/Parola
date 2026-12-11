import AppKit
import SwiftUI
import ParolaCore

/// What the grid's cards and handlers read at the moment they run, kept out of observation so writing it redraws nothing.
@MainActor
final class LibraryGridLive {
    private var sections: [LibraryListSection] = []
    private var columns = 1
    private var built: LibraryGridLayout?
    /// The selection the grid wrote itself, so the change it causes isn't taken for one from the list.
    var applied: Set<LibraryEntry.ID>?
    /// The row the keyboard last moved to, scrolled into view once its frame is known.
    var pendingReveal: String?
    weak var scrollView: NSScrollView?
    var pinnedTitleHeight: CGFloat = 0

    /// Rows behind `.equatable()` keep handlers from an older pass; they read the newest rows through this.
    func update(sections: [LibraryListSection], columns: Int) {
        if columns != self.columns || sections != self.sections { built = nil }
        self.sections = sections
        self.columns = columns
    }

    var layout: LibraryGridLayout {
        if let built { return built }
        let layout = LibraryGridLayout(sections: sections.map { $0.rows.map(\.id) }, columns: columns)
        built = layout
        return layout
    }

    func display(of id: LibraryEntry.ID) -> LibraryRowDisplay? {
        for section in sections {
            if let row = section.rows.first(where: { $0.id == id }) { return row }
        }
        return nil
    }

    func titlesByID() -> [LibraryEntry.ID: String] {
        var titles: [LibraryEntry.ID: String] = [:]
        for section in sections {
            for row in section.rows { titles[row.id] = row.displayTitle }
        }
        return titles
    }

    /// The page's top, measured down from the content's top, and how much of the page shows below the toolbar.
    var visiblePage: (top: CGFloat, height: CGFloat, contentHeight: CGFloat)? {
        guard let scrollView, let document = scrollView.documentView else { return nil }
        let clip = scrollView.contentView.bounds
        let insets = scrollView.contentInsets
        let fromTop = document.isFlipped ? clip.minY : document.frame.height - clip.maxY
        return (fromTop + insets.top, clip.height - insets.top - insets.bottom, document.frame.height)
    }

    /// Moves the page so its visible top sits `top` points under the content's top.
    func scroll(toVisibleTop top: CGFloat) {
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        let fromTop = top - insets.top
        let y = document.isFlipped ? fromTop : document.frame.height - fromTop - clip.bounds.height
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// The browse page's entries as cards in rows under the list's date titles. Clicks, keys, the menu and drags act on the page's one selection, the same one the list shows.
struct LibraryGrid<Top: View>: View {
    @Environment(AppModel.self) private var model
    let items: [LibraryListItem]
    private let sections: [LibraryListSection]
    @Binding var selection: Set<LibraryEntry.ID>
    let rename: (LibraryEntry) -> Void
    @Binding var pendingBulkDelete: Bool
    let focus: FocusState<LibraryListFocus?>.Binding
    let title: String
    var titleScrolledAway: Binding<Bool>?
    var drivesBand: Bool
    @Binding var revealTarget: LibraryEntry.ID?
    var afterPinned: AnyView?
    let top: Top

    @State private var contentWidth: CGFloat = 0
    @State private var cursor: LibraryEntry.ID?
    @State private var anchor: LibraryEntry.ID?
    @State private var typed = LibraryGridRules.TypeSelect()
    @State private var live = LibraryGridLive()

    private static var titleScrollThreshold: CGFloat { 56 }

    init(
        items: [LibraryListItem],
        selection: Binding<Set<LibraryEntry.ID>>,
        rename: @escaping (LibraryEntry) -> Void,
        pendingBulkDelete: Binding<Bool>,
        focus: FocusState<LibraryListFocus?>.Binding,
        title: String,
        titleScrolledAway: Binding<Bool>? = nil,
        drivesBand: Bool = true,
        revealTarget: Binding<LibraryEntry.ID?>,
        afterPinned: AnyView? = nil,
        top: Top
    ) {
        self.items = items
        sections = LibraryListSection.sections(for: items)
        _selection = selection
        self.rename = rename
        _pendingBulkDelete = pendingBulkDelete
        self.focus = focus
        self.title = title
        self.titleScrolledAway = titleScrolledAway
        self.drivesBand = drivesBand
        _revealTarget = revealTarget
        self.afterPinned = afterPinned
        self.top = top
    }

    private var current: LibraryGridRules.Selection {
        LibraryGridRules.Selection(selected: selection, cursor: cursor, anchor: anchor)
    }

    private var hasFocus: Bool { focus.wrappedValue == .browse }

    var body: some View {
        let columns = LibraryGridRules.columnCount(contentWidth: contentWidth)
        let cardWidth = LibraryGridRules.cardWidth(contentWidth: contentWidth, columns: columns)
        let _ = live.update(sections: sections, columns: columns)
        ScrollViewReader { proxy in
            ScrollView {
                cards(columns: columns, cardWidth: cardWidth)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        let firstLayout = contentWidth == 0
                        contentWidth = width
                        // A selection carried over from the list is brought into view once the rows have their width.
                        if firstLayout, let first = live.layout.ordered(selection).first {
                            DispatchQueue.main.async { revealTarget = first }
                        }
                    }
                    .padding(.horizontal, DS.Spacing.large)
                    .padding(.top, DS.Library.listTopInset)
                    .padding(.bottom, DS.Spacing.large)
                    .frame(maxWidth: DS.Layout.listColumn)
                    .frame(maxWidth: .infinity)
                    .background {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { clickOutside() }
                    }
                    .background { EnclosingScrollView(live: live) }
                    .coordinateSpace(.named(LibraryGridRules.coordinateSpace))
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > Self.titleScrollThreshold
            } action: { _, scrolledAway in
                titleScrolledAway?.wrappedValue = scrolledAway
            }
            .headerBandSource(isActive: drivesBand)
            .focusable(interactions: .edit)
            .focusEffectDisabled()
            .focused(focus, equals: .browse)
            .onKeyPress(phases: .down) { press in handle(press, proxy: proxy) }
            .onCommand(#selector(NSText.selectAll(_:))) { _ = perform(.selectAll, modifiers: [], proxy: proxy) }
            .onDeleteCommand { deleteSelection() }
            .focusedValue(\.libraryRows, LibraryRowsTarget(
                entries: LibraryRowsTarget.selectedEntries(selection, in: items), rename: rename, delete: delete
            ))
            .dragContainer(for: LibraryEntryDragItem.self) { ids in
                LibraryRowsTarget.selectedEntries(Set(ids), in: items).map {
                    LibraryEntryDragItem(entry: $0, showsAITitle: model.settings.showAITitles)
                }
            }
            .dragContainerSelection(Array(selection))
            .onChange(of: selection) { old, new in
                if new != live.applied {
                    let before = LibraryGridRules.Selection(selected: old, cursor: cursor, anchor: anchor)
                    let synced = LibraryGridRules.synced(before, to: new, layout: live.layout)
                    cursor = synced.cursor
                    anchor = synced.anchor
                }
                live.applied = nil
            }
            .onChange(of: revealTarget) { _, id in
                guard let id else { return }
                if id == LibraryListItem.pageTopID {
                    proxy.scrollTo(id, anchor: .top)
                } else if let row = live.layout.rowID(containing: id) {
                    proxy.scrollTo(row, anchor: .center)
                }
                revealTarget = nil
            }
        }
    }

    @ViewBuilder
    private func cards(columns: Int, cardWidth: CGFloat) -> some View {
        let leadsWithPinned = sections.first?.id == LibraryListSection.pinnedID
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            // A click on the page's own top leaves the selection, as it does over the list.
            top
                .background { Color.clear.contentShape(Rectangle()).onTapGesture {} }
                .id(LibraryListItem.pageTopID)
            if !leadsWithPinned { afterPinnedRow }
            if contentWidth > 0 {
                ForEach(sections) { section in
                    if let title = section.title {
                        Section {
                            rows(of: section, columns: columns, cardWidth: cardWidth)
                        } header: {
                            LibraryGroupHeader(title: title, leading: 0, bottom: DS.Spacing.small)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { live.pinnedTitleHeight = $0 }
                        }
                    } else {
                        rows(of: section, columns: columns, cardWidth: cardWidth)
                    }
                    if leadsWithPinned, section.id == LibraryListSection.pinnedID { afterPinnedRow }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: title))
    }

    @ViewBuilder
    private var afterPinnedRow: some View {
        if let afterPinned {
            afterPinned
                .id(LibraryListItem.afterPinnedID)
        }
    }

    private func rows(of section: LibraryListSection, columns: Int, cardWidth: CGFloat) -> some View {
        let cursorRow = cursor.flatMap { live.layout.rowID(containing: $0) }
        return ForEach(LibraryGridRules.chunks(section.rows, columns: columns).map(LibraryGridCardRow.init)) { row in
            LibraryGridCards(
                cells: row.cells,
                selected: Set(row.cells.lazy.map(\.id).filter(selection.contains)),
                hasFocus: hasFocus,
                cardWidth: cardWidth,
                tracksFrame: row.id == cursorRow,
                selection: $selection,
                rename: rename,
                delete: delete,
                click: click,
                framed: { frame in rowFramed(row.id, frame) }
            )
            .equatable()
            .padding(.bottom, LibraryGridRules.spacing)
            .id(row.id)
        }
    }

    // MARK: - Selection

    private func apply(_ next: LibraryGridRules.Selection) {
        if selection != next.selected {
            live.applied = next.selected
            selection = next.selected
        }
        cursor = next.cursor
        anchor = next.anchor
    }

    private func click(_ id: LibraryEntry.ID) {
        focus.wrappedValue = .browse
        apply(LibraryGridRules.click(id, modifiers: Self.clickModifiers, in: current, layout: live.layout))
    }

    /// The click's own keys, read off the event being handled; the keyboard's state now is the fallback.
    private static var clickModifiers: EventModifiers {
        let event = NSApp.currentEvent.flatMap { [.leftMouseDown, .leftMouseUp].contains($0.type) ? $0 : nil }
        return modifiers(event?.modifierFlags ?? NSEvent.modifierFlags)
    }

    private func clickOutside() {
        focus.wrappedValue = .browse
        apply(LibraryGridRules.clickOutside(current))
    }

    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> EventModifiers {
        var modifiers: EventModifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        return modifiers
    }

    // MARK: - Keys

    private func handle(_ press: KeyPress, proxy: ScrollViewProxy) -> KeyPress.Result {
        let modifiers = press.modifiers.intersection([.command, .option, .control, .shift])
        if let key = LibraryGridRules.Key(press.key) {
            return perform(key, modifiers: modifiers, proxy: proxy)
        }
        if modifiers == .command, press.characters.lowercased() == "a" {
            return perform(.selectAll, modifiers: [], proxy: proxy)
        }
        guard typed.takes(press.characters, modifiers: modifiers) else { return .ignored }
        let word = typed.add(press.characters, at: Date())
        let titles = live.titlesByID()
        if let match = LibraryGridRules.typeSelectMatch(word, in: live.layout, title: { titles[$0] ?? "" }) {
            moveSelection(to: LibraryGridRules.Selection(selected: [match], cursor: match, anchor: match), proxy: proxy)
        }
        return .handled
    }

    private func perform(_ key: LibraryGridRules.Key, modifiers: EventModifiers, proxy: ScrollViewProxy) -> KeyPress.Result {
        switch LibraryGridRules.action(for: key, modifiers: modifiers, state: current, layout: live.layout) {
        case .none:
            return .ignored
        case .select(let next):
            moveSelection(to: next, proxy: proxy)
        case .open(let id, let inNewWindow):
            model.openEntryFromLibrary(id, inNewWindow: inNewWindow)
        case .delete(let ids):
            delete(Set(ids))
        case .scroll(let target):
            guard let page = live.visiblePage else { return .ignored }
            live.scroll(toVisibleTop: LibraryGridRules.scrollTop(
                target, current: page.top, visibleHeight: page.height, contentHeight: page.contentHeight,
                overlap: max(live.pinnedTitleHeight, LibraryGridRules.spacing)
            ))
        }
        return .handled
    }

    private func moveSelection(to next: LibraryGridRules.Selection, proxy: ScrollViewProxy) {
        let moved = next.cursor != cursor
        apply(next)
        if moved, let cursor = next.cursor, let row = live.layout.rowID(containing: cursor) {
            live.pendingReveal = row
            // A row not built yet reports no frame by then; the proxy brings it in, and its frame then finishes the job.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                guard live.pendingReveal == row else { return }
                proxy.scrollTo(row, anchor: .center)
            }
        }
        announce(next.selected)
    }

    /// The row the keyboard moved to has its frame; the page scrolls just enough to show it whole below the pinned date title.
    private func rowFramed(_ row: String, _ frame: CGRect) {
        guard live.pendingReveal == row, let page = live.visiblePage else { return }
        live.pendingReveal = nil
        let shift = LibraryGridRules.revealShift(
            row: frame, visibleTop: page.top + live.pinnedTitleHeight, visibleBottom: page.top + page.height
        )
        if shift != 0 { live.scroll(toVisibleTop: page.top + shift) }
    }

    private func announce(_ selected: Set<LibraryEntry.ID>) {
        guard model.voiceOverIsRunning else { return }
        let only = selected.count == 1 ? selected.first.flatMap(live.display(of:)) : nil
        guard let text = LibraryGridRules.announcement(count: selected.count, only: only) else { return }
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: - Delete

    private func deleteSelection() {
        delete(Set(live.layout.ordered(selection)))
    }

    private func delete(_ ids: Set<LibraryEntry.ID>) {
        let deletion = LibraryRowDeletion(model: model, selection: $selection, pendingBulkDelete: $pendingBulkDelete) {
            live.layout.order
        }
        deletion(ids)
    }
}

extension LibraryGridRules.Key {
    private static let byCharacter: [Character: Self] = [
        KeyEquivalent.leftArrow.character: .left,
        KeyEquivalent.rightArrow.character: .right,
        KeyEquivalent.upArrow.character: .up,
        KeyEquivalent.downArrow.character: .down,
        KeyEquivalent.home.character: .home,
        KeyEquivalent.end.character: .end,
        KeyEquivalent.pageUp.character: .pageUp,
        KeyEquivalent.pageDown.character: .pageDown,
        KeyEquivalent.return.character: .return,
        "\u{3}": .return,
        KeyEquivalent.escape.character: .escape,
        KeyEquivalent.delete.character: .delete,
        KeyEquivalent.deleteForward.character: .delete,
    ]

    /// The grid's own keys; Return counts from the keypad's Enter too.
    init?(_ key: KeyEquivalent) {
        guard let found = Self.byCharacter[key.character] else { return nil }
        self = found
    }
}

/// A row of the grid: up to as many cards as there are columns, named after its first.
private struct LibraryGridCardRow: Identifiable {
    let cells: [LibraryRowDisplay]
    let id: String

    init(_ cells: ArraySlice<LibraryRowDisplay>) {
        self.cells = Array(cells)
        id = LibraryGridRules.rowID(firstEntry: cells.first?.id ?? "")
    }
}

/// One row of cards. Equatable, so a click redraws the rows whose selection moved and not every row on screen.
private struct LibraryGridCards: View, Equatable {
    let cells: [LibraryRowDisplay]
    let selected: Set<LibraryEntry.ID>
    let hasFocus: Bool
    let cardWidth: CGFloat
    /// Only the row the keyboard is on reports where it sits, and only when the layout moves it, never on a scroll.
    let tracksFrame: Bool
    let selection: Binding<Set<LibraryEntry.ID>>
    let rename: (LibraryEntry) -> Void
    let delete: (Set<LibraryEntry.ID>) -> Void
    let click: (LibraryEntry.ID) -> Void
    let framed: (CGRect) -> Void

    nonisolated static func == (lhs: LibraryGridCards, rhs: LibraryGridCards) -> Bool {
        lhs.cells == rhs.cells && lhs.selected == rhs.selected && lhs.cardWidth == rhs.cardWidth
            && lhs.tracksFrame == rhs.tracksFrame && (lhs.selected.isEmpty || lhs.hasFocus == rhs.hasFocus)
    }

    var body: some View {
        let row = HStack(alignment: .top, spacing: LibraryGridRules.spacing) {
            ForEach(cells) { cell in
                RecentTile(
                    row: cell,
                    isSelected: selected.contains(cell.id),
                    hasFocus: hasFocus,
                    rename: rename,
                    delete: delete,
                    select: { click(cell.id) },
                    selection: selection,
                    identifierPrefix: "library.card."
                )
                .frame(width: cardWidth)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        if tracksFrame {
            row.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(LibraryGridRules.coordinateSpace)) } action: { framed($0) }
        } else {
            row
        }
    }
}

/// Finds the scroll view the grid sits in, for the keys that scroll by a page and the reveal that corrects for a pinned title.
private struct EnclosingScrollView: NSViewRepresentable {
    let live: LibraryGridLive

    func makeNSView(context: Context) -> Finder {
        let view = Finder()
        view.live = live
        return view
    }

    func updateNSView(_ view: Finder, context: Context) {
        view.live = live
        view.attach()
    }

    final class Finder: NSView {
        weak var live: LibraryGridLive?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        func attach() {
            guard let scrollView = enclosingScrollView else { return }
            live?.scrollView = scrollView
        }
    }
}
