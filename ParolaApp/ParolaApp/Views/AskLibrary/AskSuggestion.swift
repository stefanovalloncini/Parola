import Foundation
import ParolaCore

/// A question offered before the first one is asked, about something the library holds. Nothing in it says what was talked about.
struct AskSuggestion: Identifiable, Equatable {
    let question: String
    let scope: AskLibraryModel.ScopeChoice
    let symbol: String

    var id: String { question }

    static let count = 3

    /// With the whole library in scope: the last meeting, someone heard more than once, the folder filed into last. General questions fill up to three.
    static func make(
        entries: [LibraryEntry], people: [Person], folders: LibraryFolderTree, scope: AskLibraryModel.ScopeChoice,
        showsAITitle: AITitles, bundle: Bundle = .main
    ) -> [AskSuggestion] {
        let spoken = entries.filter { !AppModel.hasNoWords($0) }.sorted { $0.createdAt > $1.createdAt }
        guard !spoken.isEmpty else { return [] }
        var found: [AskSuggestion] = []
        if scope == .all {
            if let meeting = spoken.first(where: { $0.category == .meeting }) {
                let title = LibraryEntryDisplay.listTitle(for: meeting, showsAITitle: showsAITitle)
                found.append(AskSuggestion(
                    question: String(localized: "What was decided in “\(title)”?", bundle: bundle),
                    scope: .entries([meeting.id]), symbol: "person.2.wave.2"
                ))
            }
            if let person = lastHeardTwice(in: spoken, people: people) {
                found.append(AskSuggestion(
                    question: String(localized: "What did \(person.name) talk about?", bundle: bundle), scope: .person(person.id), symbol: "person"
                ))
            }
            if let folder = spoken.lazy.compactMap({ folders.folderID(of: $0) }).first, let name = folders.pathComponents(of: folder)?.last {
                found.append(AskSuggestion(
                    question: String(localized: "What are the recordings in “\(name)” about?", bundle: bundle), scope: .folder(folder), symbol: "folder"
                ))
            }
        }
        let general = [
            scope == .all
                ? AskSuggestion(question: String(localized: "What are my latest recordings about?", bundle: bundle), scope: scope, symbol: "waveform")
                : AskSuggestion(question: String(localized: "What was talked about?", bundle: bundle), scope: scope, symbol: "waveform"),
            AskSuggestion(question: String(localized: "What still has to be done?", bundle: bundle), scope: scope, symbol: "checklist"),
            AskSuggestion(question: String(localized: "Which dates came up?", bundle: bundle), scope: scope, symbol: "calendar"),
        ]
        return Array((found + general).prefix(count))
    }

    private static func lastHeardTwice(in entries: [LibraryEntry], people: [Person]) -> Person? {
        let others = Dictionary(people.filter { !$0.isMe }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var heard = Set<UUID>()
        for entry in entries {
            for id in entry.personIDs.sorted(by: { $0.uuidString < $1.uuidString }) where others[id] != nil {
                if !heard.insert(id).inserted { return others[id] }
            }
        }
        return nil
    }
}
