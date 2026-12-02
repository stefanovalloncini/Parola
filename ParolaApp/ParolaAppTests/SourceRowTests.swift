import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Source in Details", .serialized)
struct SourceRowTests {

    private func entry(_ id: String, link: String?) -> LibraryEntry {
        var manifest = ParolaDocument.Manifest(originalAudioName: "\(id).m4a", modelName: "stub", language: "en")
        manifest.sourceLink = link
        return LibraryEntry(id: id, bundleURL: URL(fileURLWithPath: "/tmp/SourceRowTests/\(id).parola"), manifest: manifest)
    }

    /// The words Details shows, and what VoiceOver reads for the Source menu while the window is up.
    private func details(_ model: AppModel) -> (words: [String], source: String?) {
        let hosted = HostedWindow(
            TranscriptDetails(facts: TranscriptFacts()).environment(model),
            width: MainWindowLayout.inspectorWidth, height: 700
        )
        defer { hosted.close() }
        let elements = HostedAccessibility.elements(in: hosted.host)
        let menu = elements.first { $0.identifier?.hasSuffix("Info.Menu.Source") == true }
        return (elements.flatMap(\.words), spoken(menu))
    }

    /// A menu button carries its name as an attributed title.
    private func spoken(_ element: HostedAccessibility.Element?) -> String? {
        guard let element else { return nil }
        if let name = element.name { return name }
        guard element.object.responds(to: NSSelectorFromString("accessibilityTitle")) else { return nil }
        let title = element.object.value(forKey: "accessibilityTitle")
        return (title as? NSAttributedString)?.string ?? title as? String
    }

    @Test("Details names the site an entry made from a link came from, and leaves the row out for a file")
    func detailsShowsTheSource() {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("source-row"))
        model.libraryEntries = [entry("linked", link: "https://www.example.com/talks/42"), entry("plain", link: nil)]
        model.transcript = Transcript(
            segments: [TranscriptSegment(id: 0, start: 0, end: 1, text: "hello")], language: "en", modelName: "stub"
        )

        model.selectedEntryID = "linked"
        let linked = details(model)
        #expect(linked.words.contains("Source"), "\(linked.words)")
        #expect(linked.source == "example.com", "\(linked.words)")

        model.selectedEntryID = "plain"
        let plain = details(model)
        #expect(!plain.words.contains("Source"), "\(plain.words)")
        #expect(plain.source == nil)
    }
}
