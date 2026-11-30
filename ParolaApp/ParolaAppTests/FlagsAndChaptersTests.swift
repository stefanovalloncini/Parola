import AppKit
import AVFoundation
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Flags and chapters while listening", .serialized)
struct FlagsAndChaptersTests {
    private func openModel(_ label: String, chapters: [Chapter]? = nil) async throws -> (AppModel, UndoManager) {
        let model = EntryWindowTestSupport.makeModel(label)
        var transcript = EntryWindowTestSupport.transcript(
            texts: ["Welcome to the call", "The budget comes first", "Then the launch date"], speakers: [nil, nil, nil]
        )
        transcript.chapters = chapters
        _ = try await EntryWindowTestSupport.store(model).add(transcript: transcript, audioSource: nil, category: .transcription)
        await EntryWindowTestSupport.syncLibrary(model)
        let entry = try #require(model.libraryEntries.first)
        model.openInMainWindow(entry.id) {}
        _ = await waitUntil { model.selectedEntryID == entry.id && model.transcript != nil }
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        return (model, undo)
    }

    private func storedFlags(_ model: AppModel) async throws -> [Double] {
        let id = try #require(model.selectedEntryID)
        return try await EntryWindowTestSupport.store(model).load(id).entry.flags.map(\.time)
    }

    @Test("a flag lands at once, is written to the entry, and undo and redo take it away and back")
    func addFlagUndo() async throws {
        let (model, undo) = try await openModel("flags-add")
        model.addFlag(at: 1.5)
        model.addFlag(at: 0.25)
        #expect(model.selectedEntryFlags.map(\.time) == [0.25, 1.5])
        _ = await waitUntil { model.flagWritesInFlight == 0 }
        #expect(try await storedFlags(model) == [0.25, 1.5])

        undo.undo()
        #expect(model.selectedEntryFlags.map(\.time) == [1.5])
        _ = await waitUntil { model.flagWritesInFlight == 0 }
        #expect(try await storedFlags(model) == [1.5])
        undo.redo()
        #expect(model.selectedEntryFlags.map(\.time) == [0.25, 1.5])
        _ = await waitUntil { model.flagWritesInFlight == 0 }
        #expect(try await storedFlags(model) == [0.25, 1.5])
    }

    @Test("deleting a flag is undone with its label and id")
    func deleteFlagUndo() async throws {
        let (model, undo) = try await openModel("flags-delete")
        model.addFlag(at: 2)
        let flag = try #require(model.selectedEntryFlags.first)
        model.renameFlag(flag.id, to: "  Owner  ")
        #expect(model.selectedEntryFlags.first?.label == "Owner")

        model.deleteFlag(flag.id)
        #expect(model.selectedEntryFlags.isEmpty)
        undo.undo()
        #expect(model.selectedEntryFlags.first?.id == flag.id)
        #expect(model.selectedEntryFlags.first?.label == "Owner")
    }

    @Test("a flag pending on one entry never shows on another, and each entry keeps its own list on disk")
    func pendingFlagsStayWithTheirEntry() async throws {
        let (model, _) = try await openModel("flags-switch")
        let first = try #require(model.selectedEntryID)
        _ = try await EntryWindowTestSupport.store(model).add(
            transcript: EntryWindowTestSupport.transcript(texts: ["other"], speakers: [nil]), audioSource: nil, takeMarkers: [0.5]
        )
        await EntryWindowTestSupport.syncLibrary(model)
        let second = try #require(model.libraryEntries.first { $0.id != first }?.id)

        model.addFlag(at: 2)
        model.openInMainWindow(second) {}
        _ = await waitUntil { model.selectedEntryID == second }
        #expect(model.selectedEntryFlags.map(\.time) == [0.5])
        model.openInMainWindow(first) {}
        _ = await waitUntil { model.selectedEntryID == first }
        #expect(model.selectedEntryFlags.map(\.time) == [2])

        model.addFlag(at: 1)
        _ = await waitUntil { model.flagWritesInFlight == 0 && model.pendingFlags == nil }
        #expect(model.selectedEntryFlags.map(\.time) == [1, 2])
        #expect(try await storedFlags(model) == [1, 2])
        #expect(try await EntryWindowTestSupport.store(model).load(second).entry.flags.map(\.time) == [0.5])
    }

    @Test("a transcript with no library entry offers no flags")
    func unsavedTranscriptHasNoFlags() {
        let model = EntryWindowTestSupport.makeModel("flags-unsaved")
        model.transcript = EntryWindowTestSupport.transcript(texts: ["alpha"], speakers: [nil])
        #expect(!model.canAddFlags)
        model.addFlag(at: 0)
        #expect(model.selectedEntryFlags.isEmpty)
    }

    @Test("Start Chapter Here names the chapter after its line, opens its name field, and undo removes it")
    func startChapterUndo() async throws {
        let (model, undo) = try await openModel("chapters-start")
        let segment = try #require(model.transcript?.segments[1])
        model.startChapter(at: segment)
        let chapter = try #require(model.smartChapters.first)
        #expect(chapter.title == "The budget comes first")
        #expect(chapter.start == segment.start)
        #expect(model.renamingChapterID == chapter.id)
        #expect(model.transcript?.chapters == [chapter])

        undo.undo()
        #expect(model.smartChapters.isEmpty)
        #expect(model.transcript?.chapters == [])
        undo.redo()
        #expect(model.smartChapters == [chapter])
    }

    @Test("AI chapters are the user's to edit: a rename keeps the id, a move re-sorts, a delete undoes, and the save keeps it")
    func aiChaptersAreEditable() async throws {
        let ai = [Chapter(title: "Opening", start: 0), Chapter(title: "Money", start: 1)]
        let (model, undo) = try await openModel("chapters-ai", chapters: ai)
        #expect(model.smartChapters == ai)

        model.renameChapter(ai[1].id, to: "Budget")
        #expect(model.smartChapters.map(\.title) == ["Opening", "Budget"])
        #expect(model.smartChapters[1].id == ai[1].id)

        model.playback.durationSeconds = 3
        model.playback.seek(to: 2.5)
        model.moveChapterStartToPlayhead(ai[0].id)
        #expect(model.smartChapters.map(\.title) == ["Budget", "Opening"])

        model.deleteChapter(ai[1].id)
        #expect(model.smartChapters.map(\.title) == ["Opening"])
        undo.undo()
        #expect(model.smartChapters.map(\.title) == ["Budget", "Opening"])

        let id = try #require(model.selectedEntryID)
        let saved = await waitUntil {
            (try? await EntryWindowTestSupport.store(model).load(id).document.transcript.chapterList.map(\.title)) == ["Budget", "Opening"]
        }
        #expect(saved)
    }

    @Test("YouTube Chapters lists the transcript's own chapters without a model run")
    func youTubeChaptersFromTheList() async throws {
        let (model, _) = try await openModel("chapters-youtube", chapters: [Chapter(title: "Opening", start: 0.5), Chapter(title: "Money", start: 61)])
        model.generateYouTubeChapters()
        #expect(model.promptOutput?.text == "00:00 Opening\n01:01 Money")
    }

    @Test("M flags at the playhead only in the main window, and never while typing; ⌥⌘ arrows step through flags")
    func keys() {
        let m = PlaybackKeyMonitor.action(keyCode: 46, modifiers: [], textInputActive: false, hasPlayer: true, characters: "m", canFlag: true)
        #expect(m == .addFlag)
        #expect(PlaybackKeyMonitor.action(keyCode: 46, modifiers: [], textInputActive: false, hasPlayer: true, characters: "m") == nil)
        #expect(PlaybackKeyMonitor.action(keyCode: 46, modifiers: [], textInputActive: true, hasPlayer: true, characters: "m", canFlag: true) == nil)
        #expect(PlaybackKeyMonitor.action(
            keyCode: 46, modifiers: [], textInputActive: false, hasPlayer: true, stageShowsTake: true, characters: "m", canFlag: true
        ) == nil)
        #expect(PlaybackKeyMonitor.action(keyCode: 123, modifiers: [.command, .option], textInputActive: false, hasPlayer: true) == .previousFlag)
        #expect(PlaybackKeyMonitor.action(keyCode: 124, modifiers: [.command, .option], textInputActive: false, hasPlayer: true) == .nextFlag)
        #expect(PlaybackKeyMonitor.isMenuKey(keyCode: 46, modifiers: [], characters: "m"))
        #expect(PlaybackKeyMonitor.isMenuKey(keyCode: 124, modifiers: [.command, .option]))
    }

    @Test("M typed into a field reaches the field")
    func mReachesAField() async throws {
        let (model, _) = try await openModel("flags-key-field")
        model.player = AVPlayer()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = field
        window.makeFirstResponder(field)
        let m = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46
        ))
        #expect(PlaybackKeyMonitor.route(m, window: window, model: model) == nil)
        #expect(field.string == "m")
        #expect(model.selectedEntryFlags.isEmpty)
    }

    @Test("the Playback menu holds Add Flag on M and the flag steps on ⌥⌘← and ⌥⌘→; Transcript starts a chapter at the playhead")
    func menus() throws {
        let model = EntryWindowTestSupport.makeModel("flags-menus")
        let menu = NSHostingMenu(rootView: PlaybackCommands(model: model))
        menu.update()
        let titles = menu.items.map(\.title)
        let add = try #require(menu.items.first { $0.title == "Add Flag" })
        #expect(add.keyEquivalent == "m")
        #expect(add.keyEquivalentModifierMask == [])
        let next = menu.items.first { $0.title == "Next Flag" }
        #expect(next?.keyEquivalentModifierMask == [.command, .option])
        #expect(titles.contains("Previous Flag"))

        let transcript = NSHostingMenu(rootView: TranscriptCommands(model: model))
        transcript.update()
        #expect(transcript.items.contains { $0.title == "Start Chapter at Playhead" })
    }

    @Test("a chapter splits Paragraphs at its line and carries its heading, without a speaker change")
    func paragraphsSplitAtAChapter() {
        let segments = (0..<4).map { TranscriptSegment(id: $0, start: Double($0), end: Double($0) + 0.9, text: "Line \($0).", speaker: "A") }
        let built = ContinuousChunks.build(
            segments: segments, useSpeakerColor: true, primaryText: .primary, favoriteColor: .yellow, favorites: [],
            translations: [:], translationColor: .secondary, chapterOpenings: [2: ["c"]]
        )
        #expect(built.count == 2)
        #expect(built[1].chapterIDs == ["c"])
        #expect(built[1].firstSegmentID == 2)
        #expect(built[1].heading?.label == "A")
        #expect(built[0].chapterIDs.isEmpty)
    }

    @Test("flag ticks sit on the knob's travel and keep their places as the playhead moves")
    func tickPlaces() {
        let fractions = ScrubberTrack.flagFractions([0, 50, 100], duration: 100, width: 214, inset: 7)
        #expect(fractions.map { ($0 * 214).rounded() } == [7, 107, 207])
        #expect(FlagTicks(ratios: fractions, color: .orange) == FlagTicks(ratios: fractions, color: .orange))
    }

    @Test("the inspector lists chapters and flags by time, a flag at a chapter's start under its heading")
    func inspectorOrder() {
        let flagAtStart = EntryFlag(time: 10)
        let marks = OverviewChapters.marks(
            chapters: [Chapter(id: "b", title: "B", start: 10), Chapter(id: "a", title: "A", start: 0)],
            flags: [flagAtStart, EntryFlag(time: 5)]
        )
        #expect(marks.map(\.start) == [0, 5, 10, 10])
        if case .chapter(let chapter) = marks[2] { #expect(chapter.id == "b") } else { Issue.record("a chapter comes first at 10 s") }
    }
}
