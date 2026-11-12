import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Transcript scroll across entries", .serialized)
struct TranscriptEntryScrollTests {
    private static func talk(_ topic: String) -> Transcript {
        Transcript(
            segments: (0..<40).map { index in
                TranscriptSegment(
                    id: index,
                    start: Double(index * 4),
                    end: Double(index * 4) + 3.5,
                    text: "Turn \(index) about the \(topic), with enough words to wrap onto a second line of the card.",
                    speaker: index.isMultiple(of: 2) ? "SPEAKER_00" : "SPEAKER_01"
                )
            },
            language: "en",
            modelName: "stub",
            durationSeconds: 160
        )
    }

    private func add(_ transcript: Transcript, to model: AppModel) async throws -> LibraryEntry {
        let store = LibraryStore(libraryURL: model.library.libraryURL, extraIndexer: nil)
        return try await store.add(transcript: transcript, audioSource: nil, category: .transcription)
    }

    private func open(_ entry: LibraryEntry, in model: AppModel) async throws {
        try await awaitGuarded("opening \(entry.id)") { _ = try await model.openEntry(entry.id) }
        await awaitGuarded("the open's library refresh") { await model.libraryRefreshTask?.value }
        model.phase = .ready
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, let height = scroll.documentView?.frame.height, height > 2_000 { return scroll }
        return view.subviews.lazy.compactMap(scrollView(in:)).first
    }

    private func distanceFromTop(_ scroll: NSScrollView) -> CGFloat {
        let visible = scroll.contentView.bounds
        guard let document = scroll.documentView, !document.isFlipped else { return visible.minY }
        return document.frame.height - visible.maxY
    }

    @Test("another entry opens at its top instead of where the last one was left", arguments: [false, true])
    func anotherEntryOpensAtTop(continuous: Bool) async throws {
        let previous = DefaultsStore.current
        let defaults = temporaryDefaults("test-entry-scroll-")
        DefaultsStore.current = defaults
        defer { DefaultsStore.current = previous }
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("entry-scroll"))
        model.libraryLoaded = true
        let first = try await add(Self.talk("budget"), to: model)
        let second = try await add(Self.talk("launch"), to: model)
        await model.library.dropCaches()
        await model.refreshLibraryAndWait()
        try await open(first, in: model)

        let view = continuous
            ? AnyView(ContinuousTranscriptView(host: .main(model)).environment(model))
            : AnyView(SegmentsScroll(host: .main(model)).environment(model))
        let hosted = HostedWindow(view, width: 700, height: 600)
        defer { hosted.close() }
        var found: NSScrollView?
        await waitUntil {
            hosted.host.layoutSubtreeIfNeeded()
            found = scrollView(in: hosted.host)
            return found != nil
        }
        let scroll = try #require(found)

        scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.documentView?.isFlipped == false ? 300 : 1_500))
        scroll.reflectScrolledClipView(scroll.contentView)
        await waitUntil { distanceFromTop(scroll) > 1_000 }

        try await open(second, in: model)
        await waitUntil { model.selectedEntryID == second.id }
        await waitUntil { distanceFromTop(scroll) < 1 }
    }
}
