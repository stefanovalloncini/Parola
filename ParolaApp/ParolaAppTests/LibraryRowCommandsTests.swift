import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Library rows from the keyboard and the menus")
struct LibraryRowCommandsTests {

    private func makeModel(_ label: String) -> AppModel {
        AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL(label))
    }

    private func add(_ text: String, to model: AppModel, from link: URL? = nil) async throws -> LibraryEntry {
        try await model.library.add(
            transcript: Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: text)],
                language: "en",
                modelName: "stub",
                sourceURL: link
            ),
            audioSource: nil
        )
    }

    private func entry(_ id: String, pinned: Bool = false, link: String? = nil) -> LibraryEntry {
        var manifest = ParolaDocument.Manifest(originalAudioName: "\(id).m4a", modelName: "stub", language: "en")
        manifest.pinned = pinned
        manifest.sourceLink = link
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/LibraryRowCommandsTests/\(id).parola"), manifest: manifest)
    }

    private func row(_ entry: LibraryEntry) -> LibraryListItem {
        .entry(LibraryRowDisplay(entry: entry))
    }

    private static func source(_ name: String) throws -> String {
        let path = #filePath.replacingOccurrences(
            of: "ParolaAppTests/LibraryRowCommandsTests.swift",
            with: "ParolaApp/\(name).swift"
        )
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    @Test("the menu acts on the selected entries in list order, never on a date title")
    func targetTakesTheSelectedEntries() {
        let items: [LibraryListItem] = [
            .header(id: "today", title: "Today"), row(entry("a")), row(entry("b")), row(entry("c")),
        ]

        let picked = LibraryRowsTarget.selectedEntries(["c", "a", "header/today"], in: items)

        #expect(picked.map(\.id) == ["a", "c"])
    }

    @Test("a pass that leaves the selection alone hands the menu an equal target")
    func targetIgnoresItsClosures() {
        func target(_ entries: [LibraryEntry], rename: @escaping (LibraryEntry) -> Void = { _ in }) -> LibraryRowsTarget {
            LibraryRowsTarget(entries: entries, rename: rename, delete: { _ in })
        }

        #expect(target([entry("a"), entry("b")]) == target([entry("a"), entry("b")], rename: { _ in print("other") }))
        #expect(target([entry("a")]) != target([entry("b")]))
        #expect(target([entry("a"), entry("b")]) != target([entry("a")]))
        #expect(target([entry("a"), entry("b")]) != target([entry("a", pinned: true), entry("b", pinned: true)]))
    }

    @Test("Pin pins a mixed selection, Unpin needs every row pinned, Rename needs one row")
    func targetNamesItsCommands() {
        func target(_ entries: [LibraryEntry]) -> LibraryRowsTarget {
            LibraryRowsTarget(entries: entries, rename: { _ in }, delete: { _ in })
        }

        let mixed = target([entry("a", pinned: true), entry("b")])
        let pinned = target([entry("a", pinned: true), entry("b", pinned: true)])
        let one = target([entry("a")])

        #expect(mixed.pins)
        #expect(!pinned.pins)
        #expect(mixed.renameTargetID == nil)
        #expect(one.renameTargetID == "a")
    }

    @Test("Delete takes one row at once and asks first for several")
    func deleteAsksOnlyForSeveral() {
        #expect(LibraryDeleteRequest.forSelection(count: 0) == .none)
        #expect(LibraryDeleteRequest.forSelection(count: 1) == .now)
        #expect(LibraryDeleteRequest.forSelection(count: 3) == .confirm)
    }

    @Test("Pin from the menu pins every selected row", .timeLimit(.minutes(1)))
    func pinActsOnTheSelection() async throws {
        let model = makeModel("rowcommands-pin")
        let first = try await add("first", to: model)
        let second = try await add("second", to: model)
        await model.refreshLibraryAndWait()

        model.setPinned(true, for: [first.id, second.id])

        let pinned = await waitUntil {
            model.libraryEntry(id: first.id)?.pinned == true && model.libraryEntry(id: second.id)?.pinned == true
        }
        #expect(pinned)
    }

    @Test("Move to offers every category but the one all the rows already share")
    func moveOffersOtherCategories() {
        func entry(_ id: String, _ category: EntryCategory) -> LibraryEntry {
            let manifest = ParolaDocument.Manifest(originalAudioName: "\(id).m4a", modelName: "stub", language: "en", category: category)
            return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/LibraryRowCommandsTests/\(id).parola"), manifest: manifest)
        }

        let all = FeatureSet.all
        #expect(LibraryRowMenu.moveTargets(for: [entry("a", .meeting)], features: all) == [.transcription, .dictation])
        #expect(LibraryRowMenu.moveTargets(for: [entry("a", .meeting), entry("b", .meeting)], features: all) == [.transcription, .dictation])
        #expect(LibraryRowMenu.moveTargets(for: [entry("a", .meeting), entry("b", .dictation)], features: all) == EntryCategory.allCases)

        let gated = FeatureSet(enabled: [.meetings])
        #expect(LibraryRowMenu.moveTargets(for: [entry("a", .transcription)], features: gated) == [.meeting])
        #expect(LibraryRowMenu.moveTargets(for: [entry("a", .meeting)], features: gated) == [.transcription])
        #expect(LibraryRowMenu.moveTargets(for: [entry("a", .transcription)], features: FeatureSet(enabled: [])) == [])
    }

    @Test("a row's Export… opens it with the export sheet over it", .timeLimit(.minutes(1)))
    func exportOpensTheSheet() async throws {
        let model = makeModel("rowcommands-export")
        let entry = try await add("export me", to: model)
        await model.refreshLibraryAndWait()

        model.exportEntryFromLibrary(entry.id)

        let opened = await waitUntil { model.selectedEntryID == entry.id && model.exportSheetOpen }
        #expect(opened)
    }

    @Test("right-click builds one menu from the clicked rows, grouped: open, organise, send out, run again, ask, delete")
    func rowMenuIsGroupedForTheSelection() throws {
        let list = try Self.source("Views/LibraryRowList").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(list.contains("contextMenu(forSelectionType: LibraryEntry.ID.self) { ids in LibraryRowMenu("))
        #expect(!list.contains(".contextMenu {"), "no row carries a menu of its own")
        let model = AppModel(
            skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("rowcommands-groups"),
            features: [.batch, .ai, .meetings]
        )
        let one = LibraryRowItem.groups(for: [entry("a")], model: model)
        #expect(one == [
            [.open, .openInNewWindow, .reveal], [.rename, .pin, .labels, .moveToFolder, .category],
            [.export, .exportAudio, .share], [.transcribeAgain, .generateCards], [.askAbout, .runPrompt], [.trimAudio, .deleteAudio, .delete],
        ])
        let two = LibraryRowItem.groups(for: [entry("a"), entry("b")], model: model)
        #expect(two == [
            [.reveal], [.pin, .labels, .moveToFolder, .category], [.exportFormats, .share], [.transcribeAgain, .generateCards],
            [.askAbout, .runPrompt], [.deleteAudio, .delete],
        ])
    }

    @Test("VoiceOver's actions on a row are its menu's items, in the same order and words", .timeLimit(.minutes(1)))
    func rowActionsMatchTheMenu() async throws {
        let model = makeModel("rowcommands-parity")
        let entry = try await add("parity", to: model, from: URL(string: "https://example.com/talks/parity"))
        await model.refreshLibraryAndWait()
        let shown = try #require(model.libraryEntry(id: entry.id))

        let menu = NSHostingMenu(rootView: LibraryRowMenu(model: model, entries: [shown], rename: { _ in }, delete: { _ in }).environment(model))
        menu.update()
        let menuTitles = menu.items.filter { !$0.isSeparatorItem && $0.isEnabled }.map(\.title)

        let probe = Color.clear.frame(width: 40, height: 20)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "row"))
            .accessibilityActions { LibraryRowActionButtons(model: model, entry: shown, rename: { _ in }, delete: { _ in }) }
            .accessibilityIdentifier("parity.row")
        let hosted = HostedWindow(probe.environment(model), width: 200, height: 100)
        defer { hosted.close() }
        let row = try #require(HostedAccessibility.elements(in: hosted.host).first { $0.identifier == "parity.row" })

        #expect(menuTitles.count >= 10, "the menu built \(menuTitles)")
        #expect(menuTitles.prefix(4) == ["Open", "Open in New Window", "Reveal in Finder", "Copy Source Link"], "\(menuTitles)")
        #expect(row.actions == menuTitles)
    }

    @Test("an entry made from a link offers Copy Source Link beside Reveal in Finder, and it copies the address")
    func copySourceLinkSitsWithReveal() {
        let model = AppModel(
            skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("rowcommands-source-link"),
            features: [.batch, .ai, .meetings]
        )
        let linked = entry("a", link: "https://www.example.com/talks/42")
        #expect(LibraryRowItem.groups(for: [linked], model: model).first == [.open, .openInNewWindow, .reveal, .copySourceLink])
        #expect(LibraryRowItem.groups(for: [entry("b")], model: model).first == [.open, .openInNewWindow, .reveal])
        #expect(LibraryRowItem.groups(for: [linked, entry("c", link: "https://example.com/c")], model: model).first == [.reveal])
        #expect(LibraryRowItem.copySourceLink.title(for: [linked]) == "Copy Source Link")

        model.libraryEntries = [linked, entry("b")]
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.copySourceLink(of: "a", to: board)
        #expect(board.string(forType: .string) == "https://www.example.com/talks/42")
        #expect(board.string(forType: .URL) == "https://www.example.com/talks/42")

        board.clearContents()
        model.copySourceLink(of: "b", to: board)
        #expect(board.string(forType: .string) == nil)
    }

    @Test("the row menu's submenus keep their words, and a source guard finds no LocalizedStringKey title in its menu types", .timeLimit(.minutes(1)))
    func rowMenuTitlesComeLocalized() async throws {
        let model = makeModel("rowcommands-titles")
        let entry = try await add("titles", to: model)
        await model.refreshLibraryAndWait()
        let shown = try #require(model.libraryEntry(id: entry.id))

        let menu = NSHostingMenu(rootView: LibraryRowMenu(model: model, entries: [shown], rename: { _ in }, delete: { _ in }).environment(model))
        menu.update()
        func submenu(_ title: String) -> [String] {
            guard let sub = menu.items.first(where: { $0.title == title })?.submenu else { return [] }
            sub.update()
            return sub.items.map(\.title)
        }
        #expect(submenu("Labels").last == "New Label…", "\(submenu("Labels"))")
        #expect(submenu("Move to Folder").contains("New Folder…"), "\(submenu("Move to Folder"))")

        // A LocalizedStringKey title re-reads the whole strings file each time the menu is built.
        func body(of type: String, in file: String) throws -> String {
            let source = try Self.source(file)
            let start = try #require(source.range(of: "struct \(type):"))
            let rest = source[start.upperBound...]
            return String(rest[..<(rest.range(of: "\n}")?.lowerBound ?? rest.endIndex)])
        }
        let menuTypes = [
            ("LibraryRowItemView", "Views/Library/LibraryRowItems"), ("LibraryRowSubmenu", "Views/Library/LibraryRowItems"),
            ("LibraryLabelItems", "Views/Library/LibraryRowItems"), ("LibraryCategoryItems", "Views/Library/LibraryRowItems"),
            ("EntryFolderMenuItems", "Views/Sidebar/FolderSidebarSection"), ("SendToItems", "Views/SendToMenu"),
        ]
        for (type, file) in menuTypes {
            let text = try body(of: type, in: file)
            for literal in ["Button(\"", "Text(\"", "Label(\"", "Toggle(\"", "Menu(\""] {
                #expect(!text.contains(literal), "\(type) has \(literal)…")
            }
        }
    }

    @Test("the Export submenu of several rows names each format in the app's language", .timeLimit(.minutes(1)))
    func exportSubmenuNamesFormatsInTheAppsLanguage() async throws {
        let model = makeModel("rowcommands-export")
        let first = try await add("first", to: model)
        let second = try await add("second", to: model)
        await model.refreshLibraryAndWait()
        let shown = try [first, second].map { try #require(model.libraryEntry(id: $0.id)) }

        let menu = NSHostingMenu(rootView: LibraryRowMenu(model: model, entries: shown, rename: { _ in }, delete: { _ in }).environment(model))
        menu.update()
        let export = try #require(menu.items.first { $0.title == "Export" }?.submenu)
        export.update()
        #expect(export.items.map(\.title) == ExportFormat.allCases.map { $0.menuTitle() })
        #expect(export.items.first?.title == "Plain Text (.txt)")

        let italian = try #require(Bundle.main.path(forResource: "it", ofType: "lproj").flatMap(Bundle.init(path:)))
        #expect(ExportFormat.txt.menuTitle(bundle: italian) == "Testo semplice (.txt)")
        #expect(ExportFormat.docx.menuTitle(bundle: italian) == "Documento Word (.docx)")
        #expect(ExportFormat.json.menuTitle(bundle: italian) == "JSON (.json)")
    }

    @Test("both lists take Delete, the library list hands its rows to the File menu")
    func listsWireTheKeyboard() throws {
        let rows = try Self.source("Views/LibraryRowList")
        let trash = try Self.source("Views/MacRecentlyDeletedView")
        let app = try Self.source("ParolaApp")

        #expect(rows.contains(".onDeleteCommand(perform: deleteSelection)"))
        #expect(rows.contains(".focusedValue(\\.libraryRows, LibraryRowsTarget("))
        #expect(trash.contains(".onDeleteCommand(perform: confirmPurgeSelection)"))
        #expect(app.contains("CommandGroup(after: .newItem) {\n                MeetingCSVCommands(model: model, csv: meetingCSV)\n                LibraryRowCommands(model: model)"))
    }
}
