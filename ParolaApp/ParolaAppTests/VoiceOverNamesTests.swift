import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("VoiceOver names", .serialized)
struct VoiceOverNamesTests {
    enum Page: String, CaseIterable, Sendable {
        case library, grid, search, folder, meetings, dictations, queue, statistics, recentlyDeleted, transcript, summary, chat, stage
    }

    private func entry(_ index: Int) -> LibraryEntry {
        let manifest = ParolaDocument.Manifest(
            createdAt: Date(timeIntervalSinceNow: -Double(index) * 3_600), originalAudioName: "take-\(index).m4a", title: "Take \(index)",
            modelName: "stub", language: "en", durationSeconds: 60
        )
        return LibraryEntry(id: "names-\(index)", bundleURL: URL(fileURLWithPath: "/tmp/VoiceOverNamesTests/\(index).parola"), manifest: manifest)
    }

    private func show(_ page: Page, in model: AppModel) async {
        model.route = .transcript
        model.libraryEntries = (0..<6).map(entry)
        switch page {
        case .library: break
        case .grid: model.settings.libraryLayout = .grid
        case .search:
            model.searchQuery = "take"
            model.searchMatches = ["names-1": LibrarySearchIndex.Match(entryID: "names-1", score: 1, matchCount: 1, snippet: "a take")]
            model.searchRanking = ["names-1"]
        case .folder:
            if let folder = await model.newFolder(named: "Interviews", editing: false).value { model.browseFolder(folder.id) }
        case .meetings: model.libraryFilter = .meeting
        case .dictations: model.libraryFilter = .dictation
        case .queue: model.route = .queue
        case .statistics: model.route = .statistics
        case .recentlyDeleted:
            model.deletedEntries = [entry(7)]
            model.route = .recentlyDeleted
        case .stage:
            model.installTestTake(source: .microphone)
            model.route = .recording
        case .transcript, .summary, .chat:
            model.transcript = Transcript(
                segments: [TranscriptSegment(id: 0, start: 0, end: 2, text: "Good morning.")], language: "en", modelName: "stub"
            )
            model.phase = .ready
            model.transcriptPaneMode = page == .summary ? .summary : page == .chat ? .chat : .transcript
        }
    }

    /// A SwiftUI menu hands its name over only as attributed text.
    private func menuName(of element: HostedAccessibility.Element) -> String? {
        guard element.role == "AXMenuButton", element.object.responds(to: NSSelectorFromString("accessibilityTitle")) else { return nil }
        return (element.object.value(forKey: "accessibilityTitle") as? NSAttributedString).flatMap { $0.length == 0 ? nil : $0.string }
    }

    /// A picture without words of its own is read by its symbol's name: a folder says "Move".
    @Test("every control on a page has a name, and no decorative picture is read", .timeLimit(.minutes(1)), arguments: Page.allCases)
    func pageReadsWell(page: Page) async {
        let model = AppModel(skipBootstrap: true, defaults: temporaryDefaults(), libraryURL: makeTempLibraryURL("voiceover-names"))
        await model.libraryRefreshTask?.value
        await show(page, in: model)
        defer { if page == .stage { model.endTestTake() } }
        let hosted = HostedWindow(ContentRoutes().environment(model), width: 940, height: 1_200)
        defer { hosted.close() }
        for _ in 0..<10 {
            hosted.host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }

        let elements = HostedAccessibility.elements(in: hosted.host)
        let controls = elements.filter {
            ["AXButton", "AXCheckBox", "AXMenuButton", "AXPopUpButton", "AXRadioButton", "AXSlider", "AXTextField"].contains($0.role)
        }
        #expect(!controls.isEmpty)
        let nameless = controls.filter { $0.name == nil && $0.placeholder == nil && menuName(of: $0) == nil }
        #expect(nameless.isEmpty, "\(nameless.map { "\($0.role ?? "") \($0.identifier ?? "") \($0.frame)" })")
        let pictures = elements.filter { $0.role == "AXImage" }
        #expect(pictures.isEmpty, "\(pictures.map { "\($0.name ?? "") \($0.identifier ?? "") \($0.frame)" })")
    }
}
