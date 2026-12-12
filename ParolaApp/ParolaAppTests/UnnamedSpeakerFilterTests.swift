import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Unnamed speakers filter", .serialized)
struct UnnamedSpeakerFilterTests {

    @MainActor
    final class Picked {
        var filter: SpeakerFilter?
    }

    private func row(speakers: [String], unnamed: [String], picked: Picked) -> HostedWindow {
        HostedWindow(
            SpeakerFilterRow(
                speakers: speakers,
                unnamed: unnamed,
                selection: Binding(get: { picked.filter }, set: { picked.filter = $0 }),
                color: { _ in .gray },
                themeRevision: 0
            ),
            width: 600, height: 60
        )
    }

    private func chip(in hosted: HostedWindow) -> HostedAccessibility.Element? {
        HostedAccessibility.elements(in: hosted.host).first { $0.identifier?.hasSuffix("Transcript.Chip.UnnamedSpeakers") == true }
    }

    @Test("unnamed means no person and a label the detection made, the same speakers Jump to Next Unnamed Speaker visits")
    func unnamedFollowsTheJump() async throws {
        let model = EntryWindowTestSupport.makeModel("unnamed-filter")
        let entry = try await EntryWindowTestSupport.seed(
            model, texts: ["one", "two", "three", "four"], speakers: ["Speaker 1", "Speaker 2", "Rachel", "Speaker 1"], audio: nil
        )
        model.openInMainWindow(entry.id) {}
        _ = await waitUntil { model.selectedEntryID == entry.id && model.transcript != nil }
        await model.peopleController.assignSpeaker(label: "Speaker 2", toNewPersonNamed: "Anna")

        let host = TranscriptHost.main(model)
        #expect(host.unnamedSpeakers == ["Speaker 1"])
        let shown = SpeakerFilter.unnamed.shownSpeakers(unnamed: host.unnamedSpeakers)
        let segments = try #require(model.transcript?.segments)
        let visible = SegmentsScroll.visibleSegments(from: segments, shownSpeakers: shown, favorites: [], favoritesOnly: false)
        #expect(visible.map(\.id) == [0, 3])
        #expect(SpeakerFilter.speaker("Rachel").shownSpeakers(unnamed: host.unnamedSpeakers) == ["Rachel"])
    }

    @Test("the Unnamed chip shows while a speaker has no name and picks them all")
    func chipPicksTheUnnamed() throws {
        let picked = Picked()
        let hosted = row(speakers: ["Speaker 1", "Anna"], unnamed: ["Speaker 1"], picked: picked)
        defer { hosted.close() }
        let unnamed = try #require(chip(in: hosted))
        #expect(unnamed.name == "Unnamed")
        #expect(HostedAccessibility.press(endingWith: "Transcript.Chip.UnnamedSpeakers", in: hosted.host))
        #expect(picked.filter == .unnamed)

        let everyoneNamed = row(speakers: ["Anna", "Bruno"], unnamed: [], picked: Picked())
        defer { everyoneNamed.close() }
        #expect(chip(in: everyoneNamed) == nil)
    }

    @Test("a filter whose speakers are gone falls back to All")
    func goneFiltersFallBack() {
        #expect(SpeakerFilter.kept(.unnamed, speakers: ["Anna"], unnamed: []) == nil)
        #expect(SpeakerFilter.kept(.unnamed, speakers: ["Speaker 1"], unnamed: ["Speaker 1"]) == .unnamed)
        #expect(SpeakerFilter.kept(.speaker("Speaker 2"), speakers: ["Speaker 1"], unnamed: ["Speaker 1"]) == nil)
        #expect(SpeakerFilter.kept(.speaker("Anna"), speakers: ["Anna"], unnamed: []) == .speaker("Anna"))
    }
}
