import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

private final class KeyableWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

@MainActor
@Suite("Library grid layout", .serialized)
struct LibraryGridLayoutTests {
    private struct Hosted {
        let model: AppModel
        let host: NSHostingView<AnyView>
        let window: NSWindow
    }

    private func entry(_ index: Int, at date: Date) -> LibraryEntry {
        let manifest = ParolaDocument.Manifest(
            createdAt: date,
            originalAudioName: "take-\(index).m4a",
            title: "Take \(index)",
            modelName: "stub",
            language: "en",
            durationSeconds: 60
        )
        let id = String(format: "%04d-grid", index)
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/LibraryGridLayoutTests/\(id).parola"), manifest: manifest)
    }

    private func entries(_ count: Int, from now: Date = Date()) -> [LibraryEntry] {
        (0..<count).map { entry($0, at: now.addingTimeInterval(-Double($0) * 60)) }
    }

    /// Ordered in, far off screen; 1,040 points wide holds three cards across the reading column. A titled window puts a title bar over the page, as the app's toolbar does.
    private func host(
        _ entries: [LibraryEntry], layout: LibraryLayout = .grid, withShelf: Bool = true, height: CGFloat = 1_200,
        groupsByDate: Bool = false, titled: Bool = false
    ) async -> Hosted {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("grid-layout"))
        await model.libraryRefreshTask?.value
        model.settings.libraryGroupsByDate = groupsByDate
        model.settings.libraryLayout = layout
        model.libraryEntries = entries
        model.route = .transcript
        let host = NSHostingView(rootView: AnyView(
            ContentRoutes().environment(model).environment(\.showsRecentShelf, withShelf)
        ))
        let window = KeyableWindow(
            contentRect: NSRect(x: -12_000, y: -12_000, width: 1_040, height: height),
            styleMask: titled ? [.titled, .fullSizeContentView] : [.borderless],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = titled
        window.contentView = host
        window.orderFront(nil)
        let hosted = Hosted(model: model, host: host, window: window)
        let laidOut = await settled(hosted) {
            layout == .grid ? !cards(hosted).isEmpty : table(hosted).map { $0.numberOfRows > 0 } ?? false
        }
        #expect(laidOut, "the page never laid out")
        return hosted
    }

    private func close(_ hosted: Hosted) {
        hosted.window.orderOut(nil)
        hosted.window.contentView = nil
    }

    private func settled(_ hosted: Hosted, until condition: (() -> Bool)? = nil) async -> Bool {
        for _ in 0..<(condition == nil ? 6 : 400) {
            hosted.host.layoutSubtreeIfNeeded()
            hosted.window.displayIfNeeded()
            if condition?() == true { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition?() ?? true
    }

    private func table(_ hosted: Hosted) -> NSTableView? {
        func walk(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap(walk).first
        }
        return walk(hosted.host)
    }

    private func cards(_ hosted: Hosted) -> [HostedAccessibility.Element] {
        HostedAccessibility.elements(in: hosted.host).filter { $0.identifier?.hasPrefix("library.card.") == true }
    }

    private func selectedCards(_ hosted: Hosted) -> Set<String> {
        Set(cards(hosted).filter(\.isSelected).compactMap { $0.identifier?.replacingOccurrences(of: "library.card.", with: "") })
    }

    private func click(_ id: String, modifiers: NSEvent.ModifierFlags = [], in hosted: Hosted) async throws {
        let card = try #require(cards(hosted).first { $0.identifier == "library.card.\(id)" }, "no card \(id)")
        let point = hosted.window.convertPoint(fromScreen: NSPoint(x: card.frame.midX, y: card.frame.midY))
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: hosted.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
        }
        // Through the app's queue, so the click is the current event while it is handled, as a real one is: the grid reads ⌘ and ⇧ off it.
        NSApp.postEvent(try #require(event(.leftMouseDown)), atStart: false)
        try await Task.sleep(for: .milliseconds(50))
        NSApp.postEvent(try #require(event(.leftMouseUp)), atStart: false)
        try await Task.sleep(for: .milliseconds(100))
    }

    private func press(_ keyCode: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [], in hosted: Hosted) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: hosted.window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
        hosted.window.sendEvent(event)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    private static let down = (code: UInt16(125), characters: String(Character(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!)))
    private static let right = (code: UInt16(124), characters: String(Character(UnicodeScalar(UInt16(NSRightArrowFunctionKey))!)))
    private static let up = (code: UInt16(126), characters: String(Character(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!)))

    @Test("the grid shows every entry as a card, takes no Recent shelf, and keeps the page's header")
    func everyEntryIsACard() async throws {
        let shown = entries(9)
        let hosted = await host(shown)
        defer { close(hosted) }
        #expect(await settled(hosted) { cards(hosted).count == shown.count }, "cards: \(cards(hosted).count)")
        let elements = HostedAccessibility.elements(in: hosted.host)
        #expect(!elements.contains { $0.identifier?.hasPrefix("library.shelf.") == true }, "the grid shows no Recent shelf")
        #expect(table(hosted) == nil, "no list under the grid")
        #expect(elements.contains { $0.identifier?.hasSuffix("Picker.LibraryLayout") == true })
        let frames = cards(hosted).map(\.frame).sorted { ($0.maxY, -$0.minX) > ($1.maxY, -$1.minX) }
        #expect(Set(frames.prefix(3).map(\.maxY)).count == 1, "three cards share the first row")
        #expect(frames[0].width > 220 && frames[0].width < 260, "\(frames[0])")
    }

    @Test("VoiceOver meets each card as one element, read as the row reads, with the row's actions")
    func cardsReadAsOneElement() async throws {
        let shown = entries(3)
        let hosted = await host(shown)
        defer { close(hosted) }
        let card = try #require(cards(hosted).first { $0.identifier == "library.card.\(shown[0].id)" })
        let length = try #require(LibraryRowFormat.spokenDuration(shown[0].durationSeconds))
        #expect(card.label?.hasPrefix("Take 0, ") == true, "\(card.label ?? "")")
        #expect(card.label?.hasSuffix(", \(length)") == true, "\(card.label ?? "")")
        for action in ["Open", "Open in New Window", "Pin", "Rename…", "Reveal in Finder", "Delete"] {
            #expect(card.actions.contains(action), "\(card.actions)")
        }
    }

    @Test("list and grid share one selection: what the list picked shows on the cards, and a click in the grid reaches the list")
    func layoutsShareTheSelection() async throws {
        let shown = entries(6)
        let hosted = await host(shown, layout: .list, withShelf: false)
        defer { close(hosted) }
        let table = try #require(table(hosted))
        let first = table.numberOfRows - shown.count
        table.selectRowIndexes([first + 1, first + 3], byExtendingSelection: false)
        _ = await settled(hosted)

        hosted.model.settings.libraryLayout = .grid
        let picked: Set<String> = [shown[1].id, shown[3].id]
        #expect(await settled(hosted) { selectedCards(hosted) == picked }, "cards selected: \(selectedCards(hosted))")

        hosted.window.makeKey()
        try await click(shown[4].id, in: hosted)
        #expect(await settled(hosted) { selectedCards(hosted) == [shown[4].id] }, "after a click: \(selectedCards(hosted))")
        try await click(shown[2].id, modifiers: .shift, in: hosted)
        let run: Set<String> = [shown[2].id, shown[3].id, shown[4].id]
        #expect(await settled(hosted) { selectedCards(hosted) == run }, "after ⇧-click: \(selectedCards(hosted))")

        hosted.model.settings.libraryLayout = .list
        let back = await settled(hosted) {
            guard let list = self.table(hosted) else { return false }
            let rows = list.numberOfRows - shown.count
            return list.selectedRowIndexes == IndexSet([rows + 2, rows + 3, rows + 4])
        }
        #expect(back, "the list shows the grid's run: \(self.table(hosted)?.selectedRowIndexes.map { $0 } ?? [])")
    }

    @Test("with the keyboard on the grid, arrows move by a card and by a row, ⌘A takes every card and Escape clears")
    func keysMoveTheSelection() async throws {
        let shown = entries(7)
        let hosted = await host(shown)
        defer { close(hosted) }
        hosted.window.makeKey()
        try await click(shown[0].id, in: hosted)
        #expect(await settled(hosted) { selectedCards(hosted) == [shown[0].id] })

        try press(Self.right.code, Self.right.characters, modifiers: [.numericPad, .function], in: hosted)
        #expect(await settled(hosted) { selectedCards(hosted) == [shown[1].id] }, "Right: \(selectedCards(hosted))")
        try press(Self.down.code, Self.down.characters, modifiers: [.numericPad, .function], in: hosted)
        #expect(await settled(hosted) { selectedCards(hosted) == [shown[4].id] }, "Down, three across: \(selectedCards(hosted))")
        try press(Self.down.code, Self.down.characters, modifiers: [.numericPad, .function, .shift], in: hosted)
        let run: Set<String> = [shown[4].id, shown[5].id, shown[6].id]
        #expect(await settled(hosted) { selectedCards(hosted) == run }, "⇧Down to the last card of the short row: \(selectedCards(hosted))")

        try press(0, "a", modifiers: .command, in: hosted)
        #expect(await settled(hosted) { selectedCards(hosted).count == shown.count }, "⌘A: \(selectedCards(hosted))")
        try press(53, "\u{1b}", in: hosted)
        #expect(await settled(hosted) { selectedCards(hosted).isEmpty }, "Escape: \(selectedCards(hosted))")
        try press(17, "t", in: hosted)
        #expect(await settled(hosted) { selectedCards(hosted) == [shown[0].id] }, "type-select \"t\": \(selectedCards(hosted))")
    }

    @Test("the keyboard keeps its card in view: below the title bar and the pinned date title going up, above the bottom edge going down")
    func keyboardKeepsTheCardInView() async throws {
        let shown = entries(60)
        let hosted = await host(shown, height: 700, groupsByDate: true, titled: true)
        defer { close(hosted) }
        hosted.window.makeKey()
        try await click(shown[0].id, in: hosted)
        #expect(await settled(hosted) { selectedCards(hosted) == [shown[0].id] })
        let scroll = try #require(Self.largestScroll(in: hosted.host))
        #expect(hosted.window.contentLayoutRect.height < hosted.window.frame.height, "the window has a title bar")

        func selectedFrame() -> CGRect? {
            cards(hosted).first { $0.isSelected }?.frame
        }
        /// What shows of the scroll view below the title bar, in screen coordinates.
        func visible() -> (top: CGFloat, bottom: CGFloat) {
            let frame = hosted.window.convertToScreen(scroll.convert(scroll.bounds, to: nil))
            let layout = hosted.window.convertToScreen(hosted.window.contentLayoutRect)
            return (min(frame.maxY, layout.maxY), max(frame.minY, layout.minY))
        }
        for step in 1...8 {
            try press(Self.down.code, Self.down.characters, modifiers: [.numericPad, .function], in: hosted)
            let id = shown[3 * step].id
            #expect(await settled(hosted) { selectedCards(hosted) == [id] }, "Down \(step): \(selectedCards(hosted))")
            _ = await settled(hosted)
            let card = try #require(selectedFrame())
            #expect(card.minY >= visible().bottom - 0.5, "Down \(step): \(card) under the bottom edge \(visible())")
        }
        for step in 1...8 {
            try press(Self.up.code, Self.up.characters, modifiers: [.numericPad, .function], in: hosted)
            let id = shown[3 * (8 - step)].id
            #expect(await settled(hosted) { selectedCards(hosted) == [id] }, "Up \(step): \(selectedCards(hosted))")
            _ = await settled(hosted)
            let card = try #require(selectedFrame())
            let pinned: CGFloat = step == 8 ? 0 : 40
            #expect(card.maxY <= visible().top - pinned + 0.5, "Up \(step): \(card) under the title bar or the pinned title \(visible())")
        }
    }

    @Test("Page Down and End scroll the grid and leave the selection; Home comes back to the top")
    func pageKeysScroll() async throws {
        let shown = entries(60)
        let hosted = await host(shown, height: 700)
        defer { close(hosted) }
        hosted.window.makeKey()
        try await click(shown[1].id, in: hosted)
        #expect(await settled(hosted) { selectedCards(hosted) == [shown[1].id] })
        let scroll = try #require(Self.largestScroll(in: hosted.host))
        let start = scroll.contentView.bounds.minY
        try press(121, String(Character(UnicodeScalar(UInt16(NSPageDownFunctionKey))!)), modifiers: [.function], in: hosted)
        _ = await settled(hosted)
        let paged = scroll.contentView.bounds.minY
        #expect(paged - start > 500 && paged - start < 700, "a page of a 700 pt window: \(start) → \(paged)")
        try press(119, String(Character(UnicodeScalar(UInt16(NSEndFunctionKey))!)), modifiers: [.function], in: hosted)
        _ = await settled(hosted)
        #expect(scroll.contentView.bounds.minY > paged + 1_000, "End: \(scroll.contentView.bounds.minY)")
        try press(115, String(Character(UnicodeScalar(UInt16(NSHomeFunctionKey))!)), modifiers: [.function], in: hosted)
        _ = await settled(hosted)
        #expect(abs(scroll.contentView.bounds.minY - start) < 1, "Home: \(scroll.contentView.bounds.minY)")
        #expect(hosted.model.libraryEntries.isEmpty == false)
        #expect(selectedCards(hosted) == [shown[1].id], "the page keys leave the selection")
    }

    private static func largestScroll(in view: NSView) -> NSScrollView? {
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found.max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    @Test("a thousand entries build only the cards near the screen")
    func thousandEntriesStayLazy() async throws {
        let shown = entries(1_000)
        let clock = ContinuousClock()
        let start = clock.now
        let hosted = await host(shown, height: 900)
        defer { close(hosted) }
        let onScreen = clock.now - start
        let built = cards(hosted).count
        print("SCALE 1,000 entries in the grid: \(built) cards built, ready in \(onScreen)")
        #expect(built > 0 && built < 60, "built \(built)")
    }

    @Test("the layout survives a relaunch and a settings reload, and anything unknown reads as List")
    func layoutPersists() {
        let defaults = temporaryDefaults()
        let first = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("grid-persist"))
        #expect(first.settings.libraryLayout == .list)
        first.settings.libraryLayout = .grid
        let relaunched = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("grid-persist"))
        #expect(relaunched.settings.libraryLayout == .grid)
        defaults.set("mosaic", forKey: "libraryLayout")
        relaunched.reloadSettings()
        #expect(relaunched.settings.libraryLayout == .list)
        #expect(UnscopedSettingsKeys.all.contains("libraryLayout"), "a full reset and a backup cover it")
    }

    @Test("View ▸ as List and as Grid set the library's layout, and the header's picker names both")
    func viewMenuSetsTheLayout() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("grid-menu"))
        let menus = PageListMenus.library(model)
        #expect(menus.layout?.wrappedValue == .list)
        menus.layout?.wrappedValue = .grid
        #expect(model.settings.libraryLayout == .grid)
        #expect(PageListMenus.recentlyDeleted(sort: .constant(.deletedEarliest), kind: .constant(.all)).layout == nil)
        #expect(LibraryLayout.allCases.map(\.menuTitle) == ["as List", "as Grid"])
    }
}
