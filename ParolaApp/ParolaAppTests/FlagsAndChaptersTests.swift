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

    @Test("a flag the library can't write goes off the screen again, with a warning")
    func failedFlagWriteRollsBack() async throws {
        let (model, undo) = try await openModel("flags-write-fails")
        let id = try #require(model.selectedEntryID)
        let bundle = model.library.libraryURL.appendingPathComponent("\(id).parola", isDirectory: true)
        let manifest = bundle.appendingPathComponent("manifest.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: manifest.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: bundle.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundle.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: manifest.path)
        }
        model.addFlag(at: 1)
        #expect(model.selectedEntryFlags.map(\.time) == [1])
        await model.flagWrites?.value
        #expect(model.nonFatalWarning != nil)
        #expect(model.nonFatalWarningTitle == .flagNotSaved)
        #expect(model.selectedEntryFlags.isEmpty)
        #expect(!undo.canUndo, "the flag never landed, so there is nothing to undo")
    }

    @Test("M and Add Flag leave an entry alone while the Queue covers it")
    func noFlagOnACoveredEntry() async throws {
        let (model, _) = try await openModel("flags-covered")
        model.player = AVPlayer()
        #expect(model.mainTranscriptCommandsEnabled)
        model.route = .queue
        #expect(model.canAddFlags)
        let used = PlaybackKeyMonitor.handle(keyCode: 46, modifiers: [], characters: "m", firstResponder: nil, inMainWindow: true, model: model)
        #expect(!used)
        #expect(model.selectedEntryFlags.isEmpty)

        let menu = NSHostingMenu(rootView: PlaybackCommands(model: model))
        menu.update()
        let add = try #require(menu.items.first { $0.title == "Add Flag" })
        #expect(!add.isEnabled)
    }

    @Test("M in full screen adds a flag and a badge with its time that fades on its own; a held M adds and shows nothing more")
    func fullScreenFlagBadge() async throws {
        let (model, _) = try await openModel("flags-fullscreen-badge")
        model.player = AVPlayer()
        model.hasVideo = true
        model.enterFullscreenVideo()
        defer { model.exitFullscreenVideo() }
        let window = try #require(model.fullscreenVideo.window)
        let press = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: false, keyCode: 46
        ))
        let held = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "m", charactersIgnoringModifiers: "m", isARepeat: true, keyCode: 46
        ))
        model.fullscreenVideo.badgeDuration = .milliseconds(80)

        #expect(PlaybackKeyMonitor.route(press, window: window, model: model) == nil)
        #expect(model.selectedEntryFlags.count == 1)
        let badge = try #require(model.fullscreenVideo.badge)
        #expect(badge.kind == .flagAdded)
        #expect(badge.text() == "Flag added · 00:00")

        let faded = await waitUntil { model.fullscreenVideo.badge == nil }
        #expect(faded)
        #expect(PlaybackKeyMonitor.route(held, window: window, model: model) == nil)
        #expect(model.selectedEntryFlags.count == 1)
        #expect(model.fullscreenVideo.badge == nil)
    }

    @Test("Copy Time writes the playhead as the time label reads it: 00:00, 12:34, 1:02:03; a viewer's copy shows no full-screen badge")
    func copyTime() throws {
        let model = EntryWindowTestSupport.makeModel("copy-time")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("parola-copy-time-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let playback = TranscriptPlayback()
        for (seconds, text) in [(0.0, "00:00"), (754.4, "12:34"), (3722.6, "1:02:03")] {
            playback.currentTime = seconds
            model.copyTime(of: playback, pasteboard: pasteboard)
            let copied = pasteboard.string(forType: .string)
            #expect(copied == text)
        }
        #expect(model.fullscreenVideo.badge == nil)
    }

    @Test("the media bar's scrubber offers Copy Time to VoiceOver")
    func scrubberOffersCopyTime() throws {
        let model = EntryWindowTestSupport.makeModel("copy-time-action")
        let playback = TranscriptPlayback()
        playback.durationSeconds = 100
        let hosted = HostedWindow(VStack(spacing: 0) { MediaBar(playback: playback); Spacer() }.environment(model), width: 900, height: 160)
        defer { hosted.close() }
        let scrubber = try #require(
            HostedAccessibility.elements(in: hosted.host).first { $0.identifier?.hasSuffix("transcript.player.scrub") == true }
        )
        #expect(scrubber.actions.contains("Copy Time"))
    }

    @Test("Copy Flags as Timestamps is off with no flags, then copies a line per flag: its time, then the chapter it falls in or the words there")
    func copyFlags() async throws {
        let (model, _) = try await openModel("flags-copy", chapters: [Chapter(title: "Launch", start: 2)])
        model.player = AVPlayer()
        func item() throws -> NSMenuItem {
            let menu = NSHostingMenu(rootView: PlaybackCommands(model: model))
            menu.update()
            return try #require(menu.items.first { $0.title == "Copy Flags as Timestamps" })
        }
        let off = try item()
        #expect(!off.isEnabled)

        model.addFlag(at: 2.5)
        model.addFlag(at: 0.5)
        let first = try #require(model.selectedEntryFlags.first?.id)
        model.renameFlag(first, to: "Hello")
        model.addFlag(at: 1.5)
        let on = try item()
        #expect(on.isEnabled)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("parola-copy-flags-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        model.copyFlagsAsTimestamps(pasteboard: pasteboard)
        let copied = pasteboard.string(forType: .string)
        #expect(copied == "00:00 Hello\n00:01 The budget comes first\n00:02 Launch")
    }

    @Test("the bridge adds a flag at the playhead and copies the playhead, the flags and a line's time from a pasteboard of its own")
    func bridgeFlagsAndCopies() async throws {
        let (model, _) = try await openModel("flags-bridge")
        model.player = AVPlayer()
        let server = try ParolaAutomationServer(model: model)
        let context = AutomationContext(model: model, server: server)
        let commands = Dictionary(uniqueKeysWithValues: server.windowCommands().map { ($0.name, $0) })
        func run(_ name: String, _ args: [String: AutomationValue] = [:]) async throws -> [String: AutomationValue] {
            let command = try #require(commands[name])
            guard case .object(let fields) = try await command.handler(try command.validate(AutomationArgs(args)), context) else {
                throw AutomationError.precondition("\(name) did not reply with an object")
            }
            return fields
        }

        let none = try await run("copyTimestamp", ["what": .string("flags")])
        #expect(none["text"] == .null)
        let flagged = try await run("addFlagAtPlayhead")
        #expect(flagged["flags"] == .array([.double(0)]))
        let flags = try await run("copyTimestamp", ["what": .string("flags")])
        #expect(flags["text"] == .string("00:00 Welcome to the call"))
        let line = try await run("copyTimestamp", ["what": .string("segment"), "segmentID": .int(1)])
        #expect(line["text"] == .string("00:01"))
        let playhead = try await run("copyTimestamp", ["what": .string("playhead")])
        #expect(playhead["text"] == .string("00:00"))
        withExtendedLifetime(server) {}
    }

    @Test("holding M adds one flag: its repeats are swallowed")
    func mRepeatIsSwallowed() {
        let held = PlaybackKeyMonitor.action(
            keyCode: 46, modifiers: [], textInputActive: false, hasPlayer: true, isRepeat: true, characters: "m", canFlag: true
        )
        #expect(held == .swallowRepeat)
    }

    @Test("a chapter started past the last line is added, and no name field waits for a heading that never shows")
    func chapterPastTheLastLine() async throws {
        let previous = DefaultsStore.current
        DefaultsStore.current = temporaryDefaults("test-chapters-past-end-")
        defer { DefaultsStore.current = previous }
        let (model, _) = try await openModel("chapters-past-end")
        model.startChapter(at: 30, title: "Outro")
        #expect(model.smartChapters.map(\.title) == ["Outro"])
        #expect(model.renamingChapterID == nil)
        #expect(model.pendingRevealSegmentID == nil)
        #expect(model.inspectorReveal == .chapters)
    }

    @Test("the inspector keeps the playhead's chapter highlighted when a flag lands above it")
    func inspectorHighlightFollowsInsertions() async throws {
        let (model, _) = try await openModel("chapters-highlight")
        model.currentSegmentID = 2
        let probe = FollowProbe(starts: [0, 1, 2])
        let host = NSHostingView(rootView: FollowHost(probe: probe).environment(model))
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        func settle() { host.layoutSubtreeIfNeeded() }
        let first = await waitUntil { settle(); return probe.current == 2 }
        #expect(first, "the chapter at 2 s holds the line at 2 s")

        probe.starts = [0, 0.5, 1, 2]
        let followed = await waitUntil { settle(); return probe.current == 3 }
        #expect(followed, "a flag at 0.5 s moves the chapter at 2 s to row 3; got \(String(describing: probe.current))")
    }
}

@MainActor
@Observable
private final class FollowProbe {
    var starts: [Double]
    var current: Int?

    init(starts: [Double]) { self.starts = starts }
}

private struct FollowHost: View {
    let probe: FollowProbe

    var body: some View {
        ChapterFollower(starts: probe.starts, current: Binding(get: { probe.current }, set: { probe.current = $0 }))
    }
}
