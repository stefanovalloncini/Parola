import AppKit
import Foundation
import ParolaCore
import ParolaDictation
import SwiftUI
import Testing
@testable import Parola
import ParolaTestSupport

/// VoiceOver's actions on an element are its menu's enabled items, in the menu's order and words.
@MainActor
@Suite("Menus and VoiceOver actions in one order", .serialized)
struct MenuAccessibilityParityTests {
    private func actions(of view: some View, model: AppModel? = nil) -> [String] {
        let probe = view.accessibilityIdentifier("parity.probe")
        let hosted = model.map { HostedWindow(probe.environment($0), width: 400, height: 200) } ?? HostedWindow(probe, width: 400, height: 200)
        defer { hosted.close() }
        return HostedAccessibility.elements(in: hosted.host).first { $0.identifier == "parity.probe" }?.actions ?? []
    }

    private func menuTitles(_ view: some View) -> [String] {
        let menu = NSHostingMenu(rootView: view)
        menu.update()
        return menu.items.filter { !$0.isSeparatorItem && $0.isEnabled }.map(\.title)
    }

    private var element: some View {
        Color.clear.frame(width: 40, height: 20).accessibilityElement().accessibilityLabel(Text(verbatim: "element"))
    }

    private func item(_ title: String, enabled: Bool = true) -> MenuActionItem {
        MenuActionItem(id: title, title: Text(verbatim: title), isEnabled: { enabled })
    }

    @Test("the shared list reaches VoiceOver in the menu's order, without the dimmed items")
    func sharedListKeepsTheOrder() {
        let groups = [
            [item("First"), item("Dimmed", enabled: false), item("Second")],
            [MenuActionItem(id: "sub", title: Text(verbatim: "Submenu"), submenu: AnyView(Button("Inside") {}))],
            [item("Last")],
        ]
        let titles = menuTitles(MenuActionGroups(groups: groups))
        #expect(titles == ["First", "Second", "Submenu", "Last"])
        #expect(actions(of: element.menuAccessibility(groups)) == titles)
    }

    @Test("a queue row's actions are its menu's items", arguments: [BatchJob.Status.done, .pending, .failed])
    func queueRowMatchesItsMenu(_ status: BatchJob.Status) {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("parity-queue"))
        let job = BatchJob(url: URL(fileURLWithPath: "/tmp/MenuAccessibilityParityTests/one.wav"), status: status)
        let other = BatchJob(url: URL(fileURLWithPath: "/tmp/MenuAccessibilityParityTests/two.wav"), status: .pending)
        model.batchJobs = [other, job]
        let menu = menuTitles(QueueRowMenu(model: model, ids: [job.id], cancelAll: {}).environment(model))
        let rotor = actions(of: element.accessibilityActions { QueueRowActionButtons(model: model, jobID: job.id, cancelAll: {}) })
        #expect(menu.count >= 2, "\(status): \(menu)")
        #expect(rotor == menu, "\(status)")
    }

    @Test("a shortcut tile's actions are its menu's items, Move Left left out at the start")
    func shortcutTileMatchesItsMenu() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("parity-shortcut"))
        let first = model.shortcuts.items.first ?? LibraryShortcut.of(.openFiles)
        let menu = menuTitles(ShortcutContextMenu(shortcut: first, place: .libraryPage).environment(model))
        let rotor = actions(of: element.shortcutAccessibility(first, title: "tile", help: "", place: .libraryPage, model: model))
        #expect(!menu.contains("Move Left"))
        #expect(menu.contains("Edit Shortcuts…"))
        #expect(rotor == menu)
    }

    @Test("a dictation's actions are its right-click menu's items, in order")
    func dictationRowMatchesItsMenu() {
        let record = DictationRecord(
            date: Date(), duration: 3, appName: "Notes", rawText: "hello there", finalText: "Hello there.", outcome: .inserted
        )
        let noop = DictationHistoryRowActions(
            copy: {}, copyOriginal: {}, insertAgain: {}, transcribeAgain: {}, cleanUpAgain: {}, saveToLibrary: {}, showInLibrary: {},
            playAudio: {}, exportAudio: {}, delete: {}
        )
        let row = DictationHistoryRow(
            record: record, isSelected: false, isExpanded: false, hasAudio: true, isTranscribing: false, canInsert: false,
            now: Date(), actions: noop
        )
        let hosted = HostedWindow(row, width: 700, height: 120)
        defer { hosted.close() }
        let element = HostedAccessibility.elements(in: hosted.host).first { $0.actions.contains("Delete") }
        #expect(element?.actions == ["Copy", "Play Audio", "Copy Original", "Transcribe Again", "Export Audio…", "Save to Library", "Delete"])
    }

    @Test("a segment card's actions follow its menu: play and read, edit, copy, reshape, assign, delete", .timeLimit(.minutes(1)))
    func segmentCardFollowsItsMenu() async throws {
        let previous = DefaultsStore.current
        let defaults = temporaryDefaults("test-parity-card-")
        DefaultsStore.current = defaults
        defer { DefaultsStore.current = previous }
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("parity-card"))
        model.libraryLoaded = true
        let transcript = Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 2, text: "First line", speaker: "SPEAKER_00"),
                TranscriptSegment(id: 1, start: 2, end: 4, text: "Second line", speaker: "SPEAKER_01"),
            ],
            language: "en", modelName: "stub", durationSeconds: 4
        )
        let entry = try await model.library.add(transcript: transcript, audioSource: nil)
        await model.refreshLibraryAndWait()
        _ = try await model.openEntry(entry.id)
        model.phase = .ready
        model.settings.transcriptDisplayMode = .segments
        let hosted = HostedWindow(SegmentsScroll(host: .main(model)).environment(model), width: 700, height: 600)
        defer { hosted.close() }
        let drawn = await waitUntil { HostedAccessibility.elements(in: hosted.host).contains { $0.actions.contains("Delete Segment") } }
        #expect(drawn)
        let card = try #require(HostedAccessibility.elements(in: hosted.host).first { $0.actions.contains("Delete Segment") })
        let order = [
            "Play from Here", "Read Aloud from Here", "Add Flag Here", "Start Chapter Here", "Edit Segment", "Add Note…", "Favorite", "Unfavorite", "Copy Segment",
            "Copy Timestamp", "Copy Link to This Segment", "Nudge Timing…", "Split Segment", "Merge with Next Segment", "Add Segment Below",
            "Assign This Segment to", "Ignore This Phrase…", "Delete Segment",
        ]
        let positions = card.actions.compactMap { order.firstIndex(of: $0) }
        #expect(positions.count == card.actions.count, "unknown actions in \(card.actions)")
        #expect(positions == positions.sorted(), "\(card.actions)")
        #expect(card.actions.first != "Delete Segment")
        #expect(card.actions.contains("Assign This Segment to"))
        let copies = card.actions.filter { $0.hasPrefix("Copy") }
        #expect(copies == ["Copy Segment", "Copy Timestamp", "Copy Link to This Segment"])
    }
}
