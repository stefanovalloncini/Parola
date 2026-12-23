import AppKit
import CoreTransferable
import ParolaCore
import UniformTypeIdentifiers

/// What was found in the transcript someone works on, so that a part of it that goes out alone, or a question about it, is hidden with what
/// the whole of it says. Dropped when the open transcript changes.
@MainActor
final class PersonalDataFindings {
    private struct Key: Equatable {
        let content: PersonalDataContent
        let rules: PersonalDataRules
        let people: [String]
    }

    private var held: [(key: Key, mask: Task<PersonalDataMask, Never>)] = []
    private var copied: (board: NSPasteboard.Name, count: Int, text: String)?

    /// The mask a search of `content` makes; a search is made once however many ask for it.
    func mask(of content: PersonalDataContent, rules: PersonalDataRules, people: [String]) async -> PersonalDataMask {
        let key = Key(content: content, rules: rules, people: people)
        if let known = held.first(where: { $0.key == key }) { return await known.mask.value }
        let search = Task { await PersonalDataFinder(rules: rules, people: people).search(content).mask() }
        held = Array(held.suffix(2)) + [(key, search)]
        return await search.value
    }

    func forget() { held = [] }

    // MARK: - Pasting back

    /// Keeps the words behind a hidden copy, in this app alone.
    func keep(_ text: String, behind pasteboard: NSPasteboard) {
        copied = (pasteboard.name, pasteboard.changeCount, text)
    }

    /// The words behind what the pasteboard holds, for a paste into the transcript they came from: a placeholder there would replace them.
    func original(on pasteboard: NSPasteboard) -> String? {
        copied.flatMap { $0.board == pasteboard.name && $0.count == pasteboard.changeCount ? $0.text : nil }
    }
}

/// A line dragged out of the transcript, hidden like its copy while personal data is hidden.
struct TranscriptLineDragItem: Transferable {
    let text: String
    let hiding: (@Sendable () async -> String)?

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { item in Data((await item.hiding?() ?? item.text).utf8) }
    }
}

/// How words selected in the transcript's text leave it: ⌘C hides them as Copy does. A drag and the Services menu take the text at once,
/// before it can be hidden, so they aren't offered meanwhile.
@MainActor
struct TranscriptCopying {
    let hides: () -> Bool
    let copy: (String, NSPasteboard) -> Void
    /// The words behind a hidden copy, for a paste into the transcript.
    let original: (NSPasteboard) -> String?

    static func hiding(of transcript: @escaping () -> Transcript?, from model: AppModel) -> TranscriptCopying {
        TranscriptCopying(
            hides: { [weak model] in model.map { PersonalDataHider($0).isOn } ?? false },
            copy: { [weak model] text, pasteboard in
                if let model { PersonalDataHider.copy(text, of: transcript(), from: model, to: pasteboard) }
            },
            original: { [weak model] in model?.personalDataFindings.original(on: $0) }
        )
    }
}
