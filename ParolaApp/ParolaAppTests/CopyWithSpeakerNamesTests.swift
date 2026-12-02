import AppKit
import SwiftUI
import Testing
@testable import Parola
import ParolaCore
import ParolaTestSupport

@MainActor
@Suite("Copy with speaker names", .serialized)
struct CopyWithSpeakerNamesTests {

    private func pasteboard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("CopyWithSpeakerNamesTests-\(UUID().uuidString)"))
        board.clearContents()
        return board
    }

    private func mainModel(_ label: String, texts: [String], speakers: [String?]) async throws -> AppModel {
        let model = EntryWindowTestSupport.makeModel(label)
        let entry = try await EntryWindowTestSupport.seed(model, texts: texts, speakers: speakers, audio: nil)
        model.openInMainWindow(entry.id) {}
        _ = await waitUntil { model.selectedEntryID == entry.id && model.transcript != nil }
        return model
    }

    private func copyFromBar(_ ids: Set<Int>, model: AppModel) -> String? {
        let board = pasteboard()
        let hosted = HostedWindow(
            SegmentSelectionBar(ids: ids, onClear: {}, pasteboard: board).environment(model),
            width: 600, height: 80
        )
        defer { hosted.close() }
        #expect(HostedAccessibility.press(endingWith: "Selection.Button.Copy", in: hosted.host))
        return board.string(forType: .string)
    }

    @Test("Copy in the selection bar takes the picked segments in order, each turn opened by its speaker's name")
    func selectionBarCopiesWithNames() async throws {
        let model = try await mainModel(
            "copy-names-bar", texts: ["Hello there.", "Hi.", "How are you?"], speakers: ["Anna", "Bruno", "Anna"]
        )
        #expect(copyFromBar([1, 0], model: model) == "Anna\nHello there.\n\nBruno\nHi.")
        #expect(copyFromBar([1], model: model) == "Bruno\nHi.")
    }

    private func paragraphMenu(_ model: AppModel, segment: Int, selection: String?, isOneVoice: Bool, board: NSPasteboard) -> ParagraphMenu {
        let host = TranscriptHost.main(model)
        return ParagraphMenu(
            segment: host.transcript?.segments.first { $0.id == segment },
            context: TranscriptTextMenuContext(
                selectedText: selection, link: URL(string: "parola-seek://\(segment)"), lookUp: selection == nil ? nil : {}
            ),
            turnText: "Ada\nalpha one beta two",
            isOneVoice: isOneVoice,
            host: host,
            model: model,
            pasteboard: board
        )
    }

    @Test("a selection inside a named turn copies with the speaker's name on its own line")
    func selectionInATurnCopiesWithTheName() async throws {
        let model = try await mainModel(
            "copy-names-turn", texts: ["alpha one", "beta two", "gamma"], speakers: ["Ada", "Ada", nil]
        )
        let board = pasteboard()
        let items = paragraphMenu(model, segment: 0, selection: "one beta", isOneVoice: false, board: board).copyItems
        #expect(items.map(\.id) == ["copy", "copyWithSpeakerName", "copyLink", "lookUp"])
        items.first { $0.id == "copyWithSpeakerName" }?.perform()
        #expect(board.string(forType: .string) == "Ada\none beta")

        let oneVoice = paragraphMenu(model, segment: 0, selection: "one beta", isOneVoice: true, board: board).copyItems
        #expect(!oneVoice.contains { $0.id == "copyWithSpeakerName" })
        let noSpeaker = paragraphMenu(model, segment: 2, selection: "gamma", isOneVoice: false, board: board).copyItems
        #expect(!noSpeaker.contains { $0.id == "copyWithSpeakerName" })
        let nothingSelected = paragraphMenu(model, segment: 0, selection: nil, isOneVoice: false, board: board).copyItems
        #expect(nothingSelected.map(\.id) == ["copy", "copyLink"])
    }
}
